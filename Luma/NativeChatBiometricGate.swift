import Foundation

enum NativeChatBiometricResult: Equatable, Sendable {
    case verified, cancelled, unavailable, failed
}

/// One fresh platform authentication attempt per instance. No reusable OS
/// credential or biometric data is returned to the caller.
@MainActor protocol NativeChatBiometricAuthenticator: AnyObject {
    func authenticate() async -> NativeChatBiometricResult
    func cancel()
}

/// Local-only bridge between trusted OS authentication and ChatLockPolicy.
/// No production caller is wired yet. Do not select an unverified connection,
/// manufacture an empty configuration, or substitute a stored account label.
@MainActor final class NativeChatBiometricGate {
    struct Connection: Equatable, Sendable {
        let owner: Int64
        let generation: Int
        init?(owner: Int64, generation: Int) {
            guard owner > 0, generation >= 0 else { return nil }
            self.owner = owner; self.generation = generation
        }
    }

    struct Room: Equatable, Sendable {
        let connection: Connection
        let chat: Int64
        init?(connection: Connection, chat: Int64) {
            guard chat != 0 else { return nil }
            self.connection = connection; self.chat = chat
        }
    }

    struct Load: Equatable {
        let connection: Connection
        fileprivate let ticket: ChatLockPolicy.LoadTicket
    }

    struct Route: Equatable {
        let room: Room
        fileprivate let nonce: UUID
        fileprivate var chat: ChatLockPolicy.Chat {
            // Room validates both values at construction.
            ChatLockPolicy.Chat(accountID:room.connection.owner,chatID:room.chat)!
        }
    }

    enum UnlockOutcome: Equatable {
        case approved, awaitingForeground, denied, cancelled, unavailable, failed
    }

    private struct Operation {
        let id: UUID
        let route: Route
        let ticket: ChatLockPolicy.AuthTicket
        let auth: any NativeChatBiometricAuthenticator
    }

    private struct Approval {
        let route: Route
        let ticket: ChatLockPolicy.AuthTicket
    }

    private var policy = ChatLockPolicy()
    private var connection: Connection?
    private var route: Route?
    private var operation: Operation?
    private var approval: Approval?
    private let makeAuthenticator: @MainActor () -> any NativeChatBiometricAuthenticator

    init(makeAuthenticator: @escaping @MainActor () -> any NativeChatBiometricAuthenticator) {
        self.makeAuthenticator = makeAuthenticator
    }

    var requiresSnapshotCover: Bool { policy.requiresSnapshotCover }
    var settingsReady: Bool { policy.settingsReady }

    /// Call synchronously when the verified session/generation is lost or
    /// replaced. Intentional reload also revokes all old grants, even for the
    /// same owner. The load ticket must accompany the exact protected read.
    func selectConnection(_ next: Connection?) -> Load? {
        closeCurrentRoute()
        connection = next
        guard let next, let ticket = policy.selectAccount(next.owner) else {
            policy.selectAccount(nil)
            return nil
        }
        return Load(connection:next,ticket:ticket)
    }

    /// Only call after a trusted owner-tagged durable configuration read.
    /// A proven missing record may mean []; a failed/ambiguous read may not.
    @discardableResult
    func loadSucceeded(_ load: Load, locked: Set<Int64>) -> Bool {
        guard connection == load.connection else { return false }
        return policy.loadSucceeded(load.ticket,locked:locked)
    }

    func loadFailed(_ load: Load) {
        guard connection == load.connection else { return }
        policy.loadFailed(load.ticket)
    }

    func setScene(_ scene: ChatLockPolicy.Scene) {
        policy.setScene(scene)
        // Inactive may be the Face ID system sheet itself. Keep the pending
        // request, but cover all content and never consume while inactive.
        if scene == .background { revokeRequest() }
    }

    /// An actual current view or authorized deep-link destination supplies
    /// the verified room. Every new presentation gets a fresh route nonce.
    func open(_ room: Room, verifiedCurrent: Room?) -> Route? {
        guard room == verifiedCurrent, room.connection == connection,
              policy.scene == .active, policy.settingsReady else { return nil }
        closeCurrentRoute()
        let selected = Route(room:room,nonce:UUID())
        route = selected
        return selected
    }

    func close(_ selected: Route) {
        guard route == selected else { return }
        closeCurrentRoute()
    }

    private func closeCurrentRoute() {
        if let route { policy.closeConversation(route.chat) }
        route = nil
        revokeRequest()
    }

    private func revokeRequest() {
        if let operation { cancelOperation(operation.id) }
        if let approval { policy.cancelAuthentication(approval.ticket) }
        approval = nil
    }

    private func cancelOperation(_ id: UUID) {
        guard let pending = operation, pending.id == id else { return }
        // Revoke the exact ticket before invalidating LAContext, because an
        // old provider may still deliver its callback after cancellation.
        operation = nil
        policy.cancelAuthentication(pending.ticket)
        pending.auth.cancel()
    }

    private func accepts(_ selected: Route, verifiedCurrent: Room?) -> Bool {
        route == selected && selected.room == verifiedCurrent && selected.room.connection == connection
    }

    /// UI must use this before constructing protected conversation content.
    /// Re-check the actual verified owner/generation/chat, never only route ID.
    func mayDisplayConversation(_ selected: Route, verifiedCurrent: Room?) -> Bool {
        accepts(selected,verifiedCurrent:verifiedCurrent) && policy.mayDisplayConversation(selected.chat)
    }

    /// Use for list rows and search before materializing any preview. Unlocking
    /// one conversation does not grant previews, notifications or other chats.
    func mayDisplayOrSearchPreview(_ room: Room, verifiedConnection: Connection?) -> Bool {
        guard connection == room.connection, verifiedConnection == room.connection,
              let chat = ChatLockPolicy.Chat(accountID:room.connection.owner,chatID:room.chat) else { return false }
        return policy.mayDisplayOrSearchPreview(chat)
    }

    /// Call only from an explicit unlock control. The witness reads the actual
    /// authenticated session and live destination when invoked (not a captured
    /// old room). Authentication never itself reveals any conversation.
    func requestUnlock(_ selected: Route,
                       currentRoom: @MainActor () -> Room?) async -> UnlockOutcome {
        guard !Task.isCancelled, accepts(selected,verifiedCurrent:currentRoom()),
              operation == nil, approval == nil,
              let ticket = policy.beginAuthentication(selected.chat,purpose:.unlock) else { return .denied }
        let id = UUID(), auth = makeAuthenticator()
        operation = Operation(id:id,route:selected,ticket:ticket,auth:auth)
        let outcome = await withTaskCancellationHandler(operation: {
            if Task.isCancelled { return NativeChatBiometricResult.cancelled }
            return await auth.authenticate()
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in self?.cancelOperation(id) }
        })
        guard operation?.id == id else { return .cancelled }
        guard !Task.isCancelled, accepts(selected,verifiedCurrent:currentRoom()) else {
            cancelOperation(id)
            return .cancelled
        }
        operation = nil
        auth.cancel()
        guard outcome == .verified else {
            _ = policy.recordAuthentication(ticket,succeeded:false)
            switch outcome {
            case .cancelled: return .cancelled
            case .unavailable: return .unavailable
            case .failed, .verified: return .failed
            }
        }
        guard policy.recordAuthentication(ticket,succeeded:true) else { return .denied }
        approval = Approval(route:selected,ticket:ticket)
        return policy.approvedRequest == ticket ? .approved : .awaitingForeground
    }

    /// Explicit second-scoped consumption after the prompt and active scene.
    /// If still inactive, the valid approval stays pending, hidden until active.
    @discardableResult
    func consumeUnlock(_ selected: Route, verifiedCurrent: Room?) -> Bool {
        guard let accepted = approval, accepted.route == selected else { return false }
        guard !Task.isCancelled, accepts(selected,verifiedCurrent:verifiedCurrent) else {
            policy.cancelAuthentication(accepted.ticket)
            approval = nil
            return false
        }
        guard policy.consumeConversationApproval(accepted.ticket) else { return false }
        approval = nil
        return true
    }

    /// Explicit cancellation (not logout, not removal of the persistent lock).
    func cancelUnlock(_ selected: Route) {
        guard route == selected else { return }
        revokeRequest()
    }
}
