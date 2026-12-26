package io.github.stillemptynow.promax

import java.util.UUID

/**
 * Account-switching policy only. The session adapter authenticates the server,
 * stores tokens in protected per-account storage, cancels old work, clears old
 * navigation/caches, and serializes events. No token is stored here.
 */
internal class AccountScopePolicy(known: Set<Long>) {
    sealed class LoginKind {
        object Add : LoginKind()
        data class Resume(val expectedAccountId: Long) : LoginKind()
        object MigrateLegacy : LoginKind()
    }

    data class Attempt internal constructor(val kind: LoginKind, internal val nonce: UUID)
    data class OfflineAttempt internal constructor(val accountId: Long, internal val nonce: UUID)
    data class VerifiedLogin internal constructor(val attempt: Attempt, val accountId: Long)
    enum class Access { ONLINE, OFFLINE_CACHE }
    data class Scope internal constructor(val accountId: Long, val access: Access, internal val epoch: UUID)

    enum class StorageDomain(val key: String) {
        HISTORY("history"), DRAFT("draft"), ARCHIVE("archive"),
        LOCKS("locks"), ENCRYPTION("encryption"), PUSH("push")
    }

    private val accounts = known.toMutableSet()
    val knownAccounts: Set<Long> get() = accounts.toSet()
    @Volatile var activeScope: Scope? = null
        private set
    private var pending: Attempt? = null
    private var pendingOffline: OfflineAttempt? = null
    private var verified: VerifiedLogin? = null

    init { require(known.all { it > 0L }) }

    /** Hide account UI and cancel old operations before a new account is loaded. */
    fun begin(kind: LoginKind): Attempt? {
        if (pending != null || pendingOffline != null) return null
        when (kind) {
            LoginKind.Add -> Unit
            is LoginKind.Resume -> if (kind.expectedAccountId !in accounts) return null
            LoginKind.MigrateLegacy -> if (accounts.isNotEmpty() || activeScope != null) return null
        }
        activeScope = null
        verified = null
        return Attempt(kind, UUID.randomUUID()).also { pending = it }
    }

    /** Use only the account ID established by an authenticated server login. */
    fun validate(attempt: Attempt, serverAccountId: Long): VerifiedLogin? {
        if (pending != attempt) return null
        val matches = when (val kind = attempt.kind) {
            LoginKind.Add -> serverAccountId !in accounts
            is LoginKind.Resume -> serverAccountId == kind.expectedAccountId
            LoginKind.MigrateLegacy -> accounts.isEmpty()
        }
        // Treat identity mismatch as terminal for the live attempt. The adapter
        // must close that connection and never commit its token.
        if (serverAccountId <= 0L || !matches) {
            fail(attempt)
            return null
        }
        val result = VerifiedLogin(attempt, serverAccountId)
        if (verified != null && verified != result) {
            fail(attempt)
            return null
        }
        verified = result
        return result
    }

    /** The sole eligible token target for this current verified attempt. */
    fun tokenTarget(result: VerifiedLogin): Long? =
        result.accountId.takeIf { pending == result.attempt && verified == result }

    /** Call only after successful protected per-account storage and registry commit. */
    fun activate(result: VerifiedLogin, persistedAccountId: Long): Scope? {
        val target = tokenTarget(result) ?: return null
        if (target != persistedAccountId) {
            fail(result.attempt)
            return null
        }
        accounts.add(target)
        pending = null
        verified = null
        return Scope(target, Access.ONLINE, UUID.randomUUID()).also { activeScope = it }
    }

    /** Failure preserves every previous account. Resume one explicitly. */
    fun fail(attempt: Attempt) {
        if (pending != attempt) return
        pending = null
        verified = null
        activeScope = null
    }

    fun admits(scope: Scope): Boolean = activeScope == scope
    fun admitsNetwork(scope: Scope): Boolean = admits(scope) && scope.access == Access.ONLINE

    /** Begin a new account-bound local authentication before accessing cache. */
    fun beginOfflineCache(accountId: Long): OfflineAttempt? {
        if (pending != null || pendingOffline != null || accountId !in accounts) return null
        activeScope = null
        return OfflineAttempt(accountId, UUID.randomUUID()).also { pendingOffline = it }
    }

    /**
     * Call only after trusted local OS authentication and validation of the
     * protected, previously server-verified registry/cache for this exact
     * attempt. This is offline cache access, not an authenticated network session.
     */
    fun activateLocallyAuthenticatedOfflineCache(attempt: OfflineAttempt): Scope? {
        if (pendingOffline != attempt || attempt.accountId !in accounts) return null
        pendingOffline = null
        return Scope(attempt.accountId, Access.OFFLINE_CACHE, UUID.randomUUID()).also { activeScope = it }
    }

    fun failOfflineCache(attempt: OfflineAttempt) {
        if (pendingOffline != attempt) return
        pendingOffline = null
        activeScope = null
    }

    /**
     * Stable cache namespace across session renewals, but only eligible from
     * the exact active scope. Encrypt caches and bind AAD to this name; check
     * chat access and local locks separately. Never use an arbitrary filename.
     */
    fun storageNamespace(scope: Scope, domain: StorageDomain, chatId: Long? = null): String? {
        if (!admits(scope) || chatId == 0L) return null
        if (scope.access == Access.OFFLINE_CACHE && (domain == StorageDomain.PUSH || domain == StorageDomain.ENCRYPTION)) return null
        val base = "account." + scope.accountId + "." + domain.key
        return if (chatId == null) base else "$base.$chatId"
    }

    fun deactivate() {
        activeScope = null
        pending = null
        pendingOffline = null
        verified = null
    }

    /** Call only after user-approved removal of this exact persisted account. */
    fun recordRemoval(accountId: Long): Boolean {
        if (pending != null || pendingOffline != null || !accounts.remove(accountId)) return false
        if (activeScope?.accountId == accountId) activeScope = null
        return true
    }
}
