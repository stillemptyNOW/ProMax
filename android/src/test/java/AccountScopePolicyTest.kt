package io.github.stillemptynow.promax

import org.junit.Assert.*
import org.junit.Test

class AccountScopePolicyTest {
    private fun activate(policy: AccountScopePolicy, attempt: AccountScopePolicy.Attempt, id: Long): AccountScopePolicy.Scope {
        val verified = policy.validate(attempt, id)!!
        return policy.activate(verified, id)!!
    }

    @Test fun resumeRejectsWrongServerIdentityAndWrongStorageAccount() {
        val policy = AccountScopePolicy(setOf(1, 2))
        val wrong = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        assertNull(policy.validate(wrong, 2))
        assertNull(policy.validate(wrong, 1))
        val invalid = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        assertNull(policy.validate(invalid, 0))
        assertNull(policy.activeScope)
        val a = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        val verified = policy.validate(a, 1)!!
        assertEquals(1L, policy.tokenTarget(verified))
        assertNull(policy.activate(verified, 2))
        assertNull(policy.tokenTarget(verified))
        val retry = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        assertTrue(policy.admits(activate(policy, retry, 1)))
    }

    @Test fun addFailurePreservesRegistryAndNeverUsesOldScope() {
        val policy = AccountScopePolicy(setOf(1))
        val a = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        val active = activate(policy, a, 1)
        val duplicate = policy.begin(AccountScopePolicy.LoginKind.Add)!!
        assertFalse(policy.admits(active))
        assertNull(policy.activeScope)
        assertNull(policy.validate(duplicate, 1))
        assertNull(policy.validate(duplicate, 2))
        val add = policy.begin(AccountScopePolicy.LoginKind.Add)!!
        val b = policy.validate(add, 2)!!
        assertEquals(2L, policy.tokenTarget(b))
        policy.fail(add)
        assertEquals(setOf(1L), policy.knownAccounts)
        assertNull(policy.activate(b, 2))
    }

    @Test fun cacheNamespacesSeparateAccountsWhileSwitchingInvalidatesFormerEpoch() {
        val policy = AccountScopePolicy(setOf(1, 2))
        val a = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        val first = activate(policy, a, 1)
        val nsA = policy.storageNamespace(first, AccountScopePolicy.StorageDomain.HISTORY, -7)
        assertNotNull(nsA)
        assertNotEquals(nsA, policy.storageNamespace(first, AccountScopePolicy.StorageDomain.DRAFT, -7))
        assertNull(policy.storageNamespace(first, AccountScopePolicy.StorageDomain.HISTORY, 0))
        val b = policy.begin(AccountScopePolicy.LoginKind.Resume(2))!!
        assertFalse(policy.admits(first))
        val second = activate(policy, b, 2)
        assertTrue(policy.admits(second))
        assertNull(policy.storageNamespace(first, AccountScopePolicy.StorageDomain.HISTORY, -7))
        assertNotEquals(nsA, policy.storageNamespace(second, AccountScopePolicy.StorageDomain.HISTORY, -7))
        val again = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        val fresh = activate(policy, again, 1)
        assertFalse(policy.admits(first))
        assertFalse(policy.admits(second))
        assertTrue(policy.admits(fresh))
        assertEquals(nsA, policy.storageNamespace(fresh, AccountScopePolicy.StorageDomain.HISTORY, -7))
    }

    @Test fun legacyMigrationOnlyAfterVerifiedIdentityInEmptyRegistry() {
        val policy = AccountScopePolicy(emptySet())
        val wrong = policy.begin(AccountScopePolicy.LoginKind.MigrateLegacy)!!
        assertNull(policy.validate(wrong, -1))
        val migration = policy.begin(AccountScopePolicy.LoginKind.MigrateLegacy)!!
        val verified = policy.validate(migration, 5)!!
        assertNotNull(policy.activate(verified, 5))
        assertEquals(setOf(5L), policy.knownAccounts)
        assertNull(policy.begin(AccountScopePolicy.LoginKind.MigrateLegacy))
        assertThrows(IllegalArgumentException::class.java) { AccountScopePolicy(setOf(0)) }
    }

    @Test fun offlineCacheScopeNeverAuthorizesNetwork() {
        val policy = AccountScopePolicy(setOf(1, 2))
        assertNull(policy.beginOfflineCache(3))
        val staleAttempt = policy.beginOfflineCache(1)!!
        policy.failOfflineCache(staleAttempt)
        val newAttempt = policy.beginOfflineCache(1)!!
        assertNull(policy.activateLocallyAuthenticatedOfflineCache(staleAttempt))
        val a = policy.activateLocallyAuthenticatedOfflineCache(newAttempt)!!
        assertTrue(policy.admits(a))
        assertFalse(policy.admitsNetwork(a))
        assertNull(policy.storageNamespace(a, AccountScopePolicy.StorageDomain.PUSH))
        assertNull(policy.storageNamespace(a, AccountScopePolicy.StorageDomain.ENCRYPTION))
        val nsA = policy.storageNamespace(a, AccountScopePolicy.StorageDomain.HISTORY, -7)
        val attemptB = policy.beginOfflineCache(2)!!
        assertNull(policy.begin(AccountScopePolicy.LoginKind.Resume(1)))
        val b = policy.activateLocallyAuthenticatedOfflineCache(attemptB)!!
        assertFalse(policy.admits(a))
        assertFalse(policy.admitsNetwork(b))
        assertNotEquals(nsA, policy.storageNamespace(b, AccountScopePolicy.StorageDomain.HISTORY, -7))
        val login = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        assertFalse(policy.admits(b))
        assertNull(policy.beginOfflineCache(2))
        val online = activate(policy, login, 1)
        assertTrue(policy.admitsNetwork(online))
        assertEquals(nsA, policy.storageNamespace(online, AccountScopePolicy.StorageDomain.HISTORY, -7))
    }

    @Test fun concurrentAttemptAndRemovalAreScoped() {
        val policy = AccountScopePolicy(setOf(1, 2))
        val a = policy.begin(AccountScopePolicy.LoginKind.Resume(1))!!
        assertNull(policy.begin(AccountScopePolicy.LoginKind.Add))
        assertFalse(policy.recordRemoval(2))
        val active = activate(policy, a, 1)
        assertTrue(policy.recordRemoval(2))
        assertTrue(policy.admits(active))
        assertEquals(setOf(1L), policy.knownAccounts)
        assertTrue(policy.recordRemoval(1))
        assertFalse(policy.admits(active))
        assertTrue(policy.knownAccounts.isEmpty())
    }
}
