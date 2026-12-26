import XCTest
@testable import ProMax

final class AccountScopePolicyTests: XCTestCase {
    private func activate(_ policy: inout AccountScopePolicy, _ attempt: AccountScopePolicy.Attempt, id: Int64) -> AccountScopePolicy.Scope {
        let verified = policy.validate(attempt, serverAccountID: id)!
        return policy.activate(verified, persistedAccountID: id)!
    }
    func testResumeMustMatchServerAccountBeforeTokenTargetIsAvailable() {
        var policy = AccountScopePolicy(knownAccounts: [1, 2])!
        let wrong = policy.begin(.resume(expectedAccountID: 1))!
        XCTAssertNil(policy.validate(wrong, serverAccountID: 2))
        XCTAssertNil(policy.validate(wrong, serverAccountID: 1))
        let invalid = policy.begin(.resume(expectedAccountID: 1))!
        XCTAssertNil(policy.validate(invalid, serverAccountID: 0))
        XCTAssertNil(policy.activeScope)
        let a = policy.begin(.resume(expectedAccountID: 1))!
        let verified = policy.validate(a, serverAccountID: 1)!
        XCTAssertEqual(policy.tokenTarget(for: verified), 1)
        XCTAssertNil(policy.activate(verified, persistedAccountID: 2))
        XCTAssertNil(policy.tokenTarget(for: verified))
        let retry = policy.begin(.resume(expectedAccountID: 1))!
        let scope = activate(&policy, retry, id: 1)
        XCTAssertTrue(policy.admits(scope))
    }

    func testAddingFailurePreservesExistingAccountsButDiscardsStaleScope() {
        var policy = AccountScopePolicy(knownAccounts: [1])!
        let a = policy.begin(.resume(expectedAccountID: 1))!
        let active = activate(&policy, a, id: 1)
        let duplicate = policy.begin(.add)!
        XCTAssertFalse(policy.admits(active))
        XCTAssertNil(policy.activeScope)
        XCTAssertNil(policy.validate(duplicate, serverAccountID: 1))
        XCTAssertNil(policy.validate(duplicate, serverAccountID: 2))
        let add = policy.begin(.add)!
        let b = policy.validate(add, serverAccountID: 2)!
        XCTAssertEqual(policy.tokenTarget(for: b), 2)
        policy.fail(add)
        XCTAssertEqual(policy.knownAccounts, Set<Int64>([1]))
        XCTAssertNil(policy.activate(b, persistedAccountID: 2))
    }

    func testAccountSwitchRejectsAllPreviousAsyncWorkEvenWhenSwitchingBack() {
        var policy = AccountScopePolicy(knownAccounts: [1, 2])!
        let a = policy.begin(.resume(expectedAccountID: 1))!
        let first = activate(&policy, a, id: 1)
        let namespaceA = policy.storageNamespace(first, domain: .history, chatID: -7)
        XCTAssertNotNil(namespaceA)
        XCTAssertNotEqual(namespaceA, policy.storageNamespace(first, domain: .draft, chatID: -7))
        XCTAssertNil(policy.storageNamespace(first, domain: .history, chatID: 0))
        let b = policy.begin(.resume(expectedAccountID: 2))!
        XCTAssertFalse(policy.admits(first))
        let second = activate(&policy, b, id: 2)
        XCTAssertTrue(policy.admits(second))
        XCTAssertNil(policy.storageNamespace(first, domain: .history, chatID: -7))
        XCTAssertNotEqual(namespaceA, policy.storageNamespace(second, domain: .history, chatID: -7))
        let again = policy.begin(.resume(expectedAccountID: 1))!
        let fresh = activate(&policy, again, id: 1)
        XCTAssertFalse(policy.admits(first))
        XCTAssertFalse(policy.admits(second))
        XCTAssertTrue(policy.admits(fresh))
        XCTAssertEqual(namespaceA, policy.storageNamespace(fresh, domain: .history, chatID: -7))
    }

    func testLegacyMigrationRequiresEmptyRegistryAndVerifiedServerIdentity() {
        var policy = AccountScopePolicy(knownAccounts: [])!
        let wrong = policy.begin(.migrateLegacy)!
        XCTAssertNil(policy.validate(wrong, serverAccountID: -1))
        let migration = policy.begin(.migrateLegacy)!
        let verified = policy.validate(migration, serverAccountID: 5)!
        XCTAssertNotNil(policy.activate(verified, persistedAccountID: 5))
        XCTAssertEqual(policy.knownAccounts, Set<Int64>([5]))
        XCTAssertNil(policy.begin(.migrateLegacy))
        XCTAssertNil(AccountScopePolicy(knownAccounts: [0]))
    }

    func testOfflineCacheScopeNeverAuthorizesNetworkAndCannotCrossAccount() {
        var policy = AccountScopePolicy(knownAccounts: [1, 2])!
        XCTAssertNil(policy.beginOfflineCache(3))
        let staleAttempt = policy.beginOfflineCache(1)!
        policy.failOfflineCache(staleAttempt)
        let newAttempt = policy.beginOfflineCache(1)!
        XCTAssertNil(policy.activateLocallyAuthenticatedOfflineCache(staleAttempt))
        let a = policy.activateLocallyAuthenticatedOfflineCache(newAttempt)!
        XCTAssertTrue(policy.admits(a))
        XCTAssertFalse(policy.admitsNetwork(a))
        XCTAssertNil(policy.storageNamespace(a, domain: .push))
        XCTAssertNil(policy.storageNamespace(a, domain: .encryption))
        let namespaceA = policy.storageNamespace(a, domain: .history, chatID: -7)
        let attemptB = policy.beginOfflineCache(2)!
        XCTAssertNil(policy.begin(.resume(expectedAccountID: 1)))
        let b = policy.activateLocallyAuthenticatedOfflineCache(attemptB)!
        XCTAssertFalse(policy.admits(a))
        XCTAssertFalse(policy.admitsNetwork(b))
        XCTAssertNotEqual(namespaceA, policy.storageNamespace(b, domain: .history, chatID: -7))
        let login = policy.begin(.resume(expectedAccountID: 1))!
        XCTAssertFalse(policy.admits(b))
        XCTAssertNil(policy.beginOfflineCache(2))
        let online = activate(&policy, login, id: 1)
        XCTAssertTrue(policy.admitsNetwork(online))
        XCTAssertEqual(namespaceA, policy.storageNamespace(online, domain: .history, chatID: -7))
    }

    func testConcurrentAttemptAndAccountRemovalDoNotAffectOtherAccount() {
        var policy = AccountScopePolicy(knownAccounts: [1, 2])!
        let a = policy.begin(.resume(expectedAccountID: 1))!
        XCTAssertNil(policy.begin(.add))
        XCTAssertFalse(policy.recordRemoval(2))
        let active = activate(&policy, a, id: 1)
        XCTAssertTrue(policy.recordRemoval(2))
        XCTAssertTrue(policy.admits(active))
        XCTAssertEqual(policy.knownAccounts, Set<Int64>([1]))
        XCTAssertTrue(policy.recordRemoval(1))
        XCTAssertFalse(policy.admits(active))
        XCTAssertTrue(policy.knownAccounts.isEmpty)
    }
}
