import Foundation

/// Local chat-access policy. The UI adapter must serialize events, load durable
/// lock preferences per verified account, and call authentication callbacks only
/// after the actual platform LocalAuthentication result. This layer does not
/// encrypt messages and must not be used as evidence of E2EE or at-rest protection.
struct ChatLockPolicy {
    struct Chat: Equatable, Hashable {
        let accountID: Int64
        let chatID: Int64

        init?(accountID: Int64, chatID: Int64) {
            guard accountID > 0, chatID != 0 else { return nil }
            self.accountID = accountID
            self.chatID = chatID
        }
    }

    enum Scene: Equatable { case active, inactive, background }
    enum Purpose: Equatable { case unlock, enable, disable }

    struct LoadTicket: Equatable {
        let accountID: Int64
        fileprivate let nonce: UUID
    }

    struct AuthTicket: Equatable {
        let chat: Chat
        let purpose: Purpose
        fileprivate let nonce: UUID
        fileprivate let epoch: UUID
    }

    private(set) var scene: Scene = .inactive
    private(set) var accountID: Int64?
    private var lockedIDs: Set<Int64>?
    private var loading: LoadTicket?
    private var epoch = UUID()
    private var pending: AuthTicket?
    private var approved: AuthTicket?
    private var grant: Chat?
    private(set) var notificationPreviewsHidden = true

    /// Apply to the window/root while inactive and backgrounded, even if an
    /// already-open chat still has a temporary foreground grant.
    var requiresSnapshotCover: Bool { scene != .active }

    /// Keep a signed-in chat UI behind a loading/error state until lock
    /// preferences have been read successfully. A read error is not an empty set.
    var settingsReady: Bool { accountID != nil && lockedIDs != nil }

    /// Successful authentication can return while the system prompt has made the
    /// app inactive. A caller may use the approval only after the scene is active.
    var approvedRequest: AuthTicket? { scene == .active ? approved : nil }

    /// Call on verified-account change or an intentional preferences reload.
    /// Calling with nil signs the local policy out without deleting lock settings.
    @discardableResult
    mutating func selectAccount(_ account: Int64?) -> LoadTicket? {
        revokeTransientAccess()
        // A preview opt-in belongs to the previous account. A fresh selection
        // is private until this exact account explicitly opts in.
        notificationPreviewsHidden = true
        accountID = account.flatMap { $0 > 0 ? $0 : nil }
        lockedIDs = nil
        loading = nil
        guard let accountID else { return nil }
        let ticket = LoadTicket(accountID: accountID, nonce: UUID())
        loading = ticket
        return ticket
    }

    /// Absence of a saved record may be represented as an empty set only after
    /// the protected storage adapter has established that no record exists.
    @discardableResult
    mutating func loadSucceeded(_ ticket: LoadTicket, locked: Set<Int64>) -> Bool {
        guard ticket == loading, ticket.accountID == accountID else { return false }
        loading = nil
        guard !locked.contains(0) else {
            lockedIDs = nil
            revokeTransientAccess()
            return false
        }
        lockedIDs = locked
        return true
    }

    mutating func loadFailed(_ ticket: LoadTicket) {
        guard ticket == loading, ticket.accountID == accountID else { return }
        loading = nil
        lockedIDs = nil
        revokeTransientAccess()
    }

    mutating func setScene(_ value: Scene) {
        scene = value
        // .inactive also occurs during the OS authentication sheet. Cover the
        // UI immediately but do not invalidate the in-flight system prompt yet.
        if value == .background { revokeTransientAccess() }
    }

    /// Unknown/mismatched account or configuration is treated as protected.
    func isProtected(_ chat: Chat) -> Bool {
        guard chat.accountID == accountID, let lockedIDs else { return true }
        return lockedIDs.contains(chat.chatID)
    }

    func mayDisplayConversation(_ chat: Chat) -> Bool {
        guard scene == .active, chat.accountID == accountID, let lockedIDs else { return false }
        return !lockedIDs.contains(chat.chatID) || grant == chat
    }

    /// Use before reading preview text or using it to match a list search. A
    /// foreground grant is only for the open conversation, not other surfaces.
    func mayDisplayOrSearchPreview(_ chat: Chat) -> Bool {
        scene == .active && !isProtected(chat)
    }

    /// New native installs keep notification content generic by default.
    /// Even an explicit future choice to show ordinary previews must never show
    /// content from locked/unknown chats or a temporarily unlocked conversation.
    mutating func setNotificationPreviewsHidden(_ value: Bool) {
        // The adapter must bind an explicit opt-in to the current account;
        // never allow it while account settings are unknown or unavailable.
        guard value || settingsReady else { return }
        notificationPreviewsHidden = value
    }

    func mayIncludeNotificationBody(_ chat: Chat) -> Bool {
        !notificationPreviewsHidden && !isProtected(chat)
    }

    /// Both enabling and disabling a lock require fresh system authentication,
    /// not a previous conversation grant. No overlapping authentication requests.
    mutating func beginAuthentication(_ chat: Chat, purpose: Purpose) -> AuthTicket? {
        guard scene == .active, chat.accountID == accountID,
              let lockedIDs, pending == nil, approved == nil else { return nil }
        switch purpose {
        case .enable:
            guard !lockedIDs.contains(chat.chatID) else { return nil }
        case .unlock, .disable:
            guard lockedIDs.contains(chat.chatID) else { return nil }
        }
        grant = nil
        let ticket = AuthTicket(chat: chat, purpose: purpose, nonce: UUID(), epoch: epoch)
        pending = ticket
        return ticket
    }

    /// Only call from the trusted OS authentication completion (never from an
    /// ordinary PIN field, app network response, or UI state). Cancel/error
    /// clears the request. Stale callbacks cannot create new authorization.
    @discardableResult
    mutating func recordAuthentication(_ ticket: AuthTicket, succeeded: Bool) -> Bool {
        guard pending == ticket, ticket.epoch == epoch,
              ticket.chat.accountID == accountID else { return false }
        pending = nil
        guard succeeded, scene != .background, settingsReady else { return false }
        approved = ticket
        return true
    }

    @discardableResult
    mutating func consumeConversationApproval(_ ticket: AuthTicket) -> Bool {
        guard canConsume(ticket), ticket.purpose == .unlock,
              lockedIDs?.contains(ticket.chat.chatID) == true else { return false }
        approved = nil
        grant = ticket.chat
        return true
    }

    /// The caller must persist exactly this entire set for the authenticated
    /// account, within the same serialized operation, before committing it.
    /// Do not write a stale request's settings after account or scene changes.
    func proposedLockSettings(_ ticket: AuthTicket) -> Set<Int64>? {
        guard canConsume(ticket), var ids = lockedIDs else { return nil }
        switch ticket.purpose {
        case .unlock: return nil
        case .enable:
            guard ids.insert(ticket.chat.chatID).inserted else { return nil }
        case .disable:
            guard ids.remove(ticket.chat.chatID) != nil else { return nil }
        }
        return ids
    }

    /// Call only after verified successful durable persistence. A mismatch or
    /// uncertain storage write is a configuration error, and must fail closed.
    @discardableResult
    mutating func commitLockSettings(_ ticket: AuthTicket, persisted: Set<Int64>) -> Bool {
        guard let expected = proposedLockSettings(ticket) else { return false }
        guard expected == persisted else {
            configurationWriteFailed(ticket)
            return false
        }
        lockedIDs = persisted
        approved = nil
        grant = nil
        return true
    }

    /// A partial/failed write must be reconciled by a new protected-storage read;
    /// neither removing nor enabling a lock is claimed until then.
    mutating func configurationWriteFailed(_ ticket: AuthTicket) {
        guard canConsume(ticket), ticket.purpose != .unlock else { return }
        lockedIDs = nil
        revokeTransientAccess()
    }

    mutating func cancelAuthentication(_ ticket: AuthTicket) {
        if pending == ticket { pending = nil }
        if approved == ticket { approved = nil }
    }

    /// Call when leaving a conversation, including navigation changes and deep
    /// links to other screens. A later callback from the closed view is stale.
    mutating func closeConversation(_ chat: Chat) {
        if grant == chat { grant = nil }
        if pending?.chat == chat { pending = nil }
        if approved?.chat == chat { approved = nil }
    }

    private func canConsume(_ ticket: AuthTicket) -> Bool {
        scene == .active && approved == ticket && ticket.epoch == epoch &&
            ticket.chat.accountID == accountID && settingsReady
    }

    private mutating func revokeTransientAccess() {
        epoch = UUID()
        pending = nil
        approved = nil
        grant = nil
    }
}
