import Foundation

/// Account-switching policy only. The session adapter must authenticate the
/// server, store tokens in protected per-account storage, cancel the old socket,
/// clear old navigation/caches, and serialize events. No token is stored here.
struct AccountScopePolicy {
    enum LoginKind: Equatable {
        case add
        case resume(expectedAccountID: Int64)
        case migrateLegacy
    }

    struct Attempt: Equatable {
        let kind: LoginKind
        fileprivate let nonce: UUID
    }

    struct OfflineAttempt: Equatable {
        let accountID: Int64
        fileprivate let nonce: UUID
    }

    struct VerifiedLogin: Equatable {
        let attempt: Attempt
        let accountID: Int64
    }

    enum Access: Equatable { case online, offlineCache }

    struct Scope: Equatable {
        let accountID: Int64
        let access: Access
        fileprivate let epoch: UUID
    }

    enum StorageDomain: String, Equatable {
        case history, draft, archive, locks, encryption, push
    }

    private(set) var knownAccounts: Set<Int64>
    private(set) var activeScope: Scope?
    private var pending: Attempt?
    private var pendingOffline: OfflineAttempt?
    private var verified: VerifiedLogin?

    /// A corrupt/unavailable registry must not be interpreted as no accounts.
    init?(knownAccounts: Set<Int64>) {
        guard knownAccounts.allSatisfy({ $0 > 0 }) else { return nil }
        self.knownAccounts = knownAccounts
    }

    /// The caller hides account-specific UI and cancels all old operations before
    /// selecting another account. Previous protected credentials are not deleted.
    mutating func begin(_ kind: LoginKind) -> Attempt? {
        guard pending == nil, pendingOffline == nil else { return nil }
        switch kind {
        case .add: break
        case let .resume(expected):
            guard knownAccounts.contains(expected) else { return nil }
        case .migrateLegacy:
            guard knownAccounts.isEmpty, activeScope == nil else { return nil }
        }
        activeScope = nil
        verified = nil
        let attempt = Attempt(kind: kind, nonce: UUID())
        pending = attempt
        return attempt
    }

    /// Use only the account identifier returned by a successful authenticated
    /// server login, not a local label, selected contact, or user-entered ID.
    mutating func validate(_ attempt: Attempt, serverAccountID: Int64) -> VerifiedLogin? {
        guard pending == attempt else { return nil }
        let matches: Bool
        switch attempt.kind {
        case .add:
            // A duplicate add must not silently overwrite an existing account.
            matches = !knownAccounts.contains(serverAccountID)
        case let .resume(expected):
            matches = serverAccountID == expected
        case .migrateLegacy:
            matches = knownAccounts.isEmpty
        }
        // A live authenticated response with a wrong identity is terminal.
        // The adapter must close that connection and never commit its token.
        guard serverAccountID > 0, matches else {
            fail(attempt)
            return nil
        }
        let result = VerifiedLogin(attempt: attempt, accountID: serverAccountID)
        if let verified, verified != result {
            fail(attempt)
            return nil
        }
        verified = result
        return result
    }

    /// The sole eligible token-storage target for this live verified attempt.
    func tokenTarget(for result: VerifiedLogin) -> Int64? {
        guard pending == result.attempt, verified == result else { return nil }
        return result.accountID
    }

    /// Call only after protected token/metadata storage and registry commit for
    /// this exact account succeeds. The adapter may then load ONLY its records.
    @discardableResult
    mutating func activate(_ result: VerifiedLogin, persistedAccountID: Int64) -> Scope? {
        guard let target = tokenTarget(for: result) else { return nil }
        guard target == persistedAccountID else {
            fail(result.attempt)
            return nil
        }
        knownAccounts.insert(target)
        pending = nil
        verified = nil
        let scope = Scope(accountID: target, access: .online, epoch: UUID())
        activeScope = scope
        return scope
    }

    /// An auth/storage failure preserves all previously saved account identities.
    /// No account UI is restored automatically; select a saved account explicitly.
    mutating func fail(_ attempt: Attempt) {
        guard pending == attempt else { return }
        pending = nil
        verified = nil
        activeScope = nil
    }

    /// Check before every asynchronous UI/cache update, notification, or action.
    func admits(_ scope: Scope) -> Bool { activeScope == scope }

    // Offline access is never authorization for sending, network/push activity,
    // or updating server state.
    func admitsNetwork(_ scope: Scope) -> Bool { admits(scope) && scope.access == .online }

    /// Begin a fresh, scoped local authentication attempt before reading cache.
    /// It cannot overlap another account switch or local authentication request.
    mutating func beginOfflineCache(_ accountID: Int64) -> OfflineAttempt? {
        guard pending == nil, pendingOffline == nil, knownAccounts.contains(accountID) else { return nil }
        activeScope = nil
        let attempt = OfflineAttempt(accountID: accountID, nonce: UUID())
        pendingOffline = attempt
        return attempt
    }

    /// The caller must have verified the actual OS authentication and protected,
    /// previously server-verified registry/cache for this exact offline attempt.
    /// This grants cache access only, never a new network session.
    mutating func activateLocallyAuthenticatedOfflineCache(_ attempt: OfflineAttempt) -> Scope? {
        guard pendingOffline == attempt, knownAccounts.contains(attempt.accountID) else { return nil }
        pendingOffline = nil
        let scope = Scope(accountID: attempt.accountID, access: .offlineCache, epoch: UUID())
        activeScope = scope
        return scope
    }

    mutating func failOfflineCache(_ attempt: OfflineAttempt) {
        guard pendingOffline == attempt else { return }
        pendingOffline = nil
        activeScope = nil
    }

    /// Stable account namespace, independent of temporary session epoch. The
    /// storage adapter must still encrypt each account's cache, bind associated
    /// data to this namespace, and check chat access/lock state separately.
    func storageNamespace(_ scope: Scope, domain: StorageDomain, chatID: Int64? = nil) -> String? {
        guard admits(scope), chatID != 0 else { return nil }
        if scope.access == .offlineCache && (domain == .push || domain == .encryption) { return nil }
        let base = "account.\(scope.accountID).\(domain.rawValue)"
        return chatID.map { base + ".\($0)" } ?? base
    }

    mutating func deactivate() {
        activeScope = nil
        pending = nil
        pendingOffline = nil
        verified = nil
    }

    /// Call only after user-approved removal of this exact account has completed
    /// in protected storage. Other accounts and their tokens are unaffected.
    @discardableResult
    mutating func recordRemoval(_ accountID: Int64) -> Bool {
        guard pending == nil, pendingOffline == nil, knownAccounts.remove(accountID) != nil else { return false }
        if activeScope?.accountID == accountID { activeScope = nil }
        return true
    }
}
