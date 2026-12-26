import Foundation

// UI confirmations and authoritative completions stay separate. A removal
// animation is never permission to delete or evidence of a server ACK.
enum ConfirmedDeletionScope: Hashable {
    case localNotes(thread: UUID)
    case max(account: Int, chat: Int, generation: Int)
}

struct ConfirmedDeletionTicket<ID: Hashable>: Equatable {
    fileprivate let nonce: UUID
    let scope: ConfirmedDeletionScope
    let requested: Set<ID>
}

enum DeletionFailure: Equatable { case notAcknowledged, invalidAcknowledgement }

struct ConfirmedDeletionOutcome<ID: Hashable> {
    let removed: Set<ID>
    let failed: [ID: DeletionFailure]
    let animate: Set<ID>
}

struct ConfirmedDeletionBatch<ID: Hashable> {
    private var pending: ConfirmedDeletionTicket<ID>?

    // Called only by the explicit confirmation action, not by opening a menu.
    mutating func confirm(scope: ConfirmedDeletionScope, requested: Set<ID>,
                          eligibleOwnRows: Set<ID>) -> ConfirmedDeletionTicket<ID>? {
        guard pending == nil, !requested.isEmpty, requested.isSubset(of: eligibleOwnRows) else { return nil }
        if case let .max(account, chat, _) = scope, account <= 0 || chat == 0 { return nil }
        let ticket = ConfirmedDeletionTicket(nonce: UUID(), scope: scope, requested: requested)
        pending = ticket
        return ticket
    }

    // successful must come from the atomic local save or exact server ACK.
    // The view can disappear while a request is pending; apply the ACK to
    // authoritative state, but never animate while obscured/disconnected.
    mutating func finish(_ ticket: ConfirmedDeletionTicket<ID>, successful: Set<ID>,
                         currentScope: ConfirmedDeletionScope, visible: Bool) -> ConfirmedDeletionOutcome<ID>? {
        guard pending == ticket else { return nil }
        pending = nil
        guard ticket.scope == currentScope else { return nil }
        guard successful.isSubset(of: ticket.requested) else {
            return ConfirmedDeletionOutcome(removed: [],
                failed: Dictionary(uniqueKeysWithValues: ticket.requested.map { ($0, .invalidAcknowledgement) }),
                animate: [])
        }
        let failed = Dictionary(uniqueKeysWithValues: ticket.requested.subtracting(successful).map { ($0, DeletionFailure.notAcknowledged) })
        return ConfirmedDeletionOutcome(removed: successful, failed: failed, animate: visible ? successful : [])
    }

    mutating func cancel() { pending = nil }
}

// The protocol is documented by the existing ProMax legacy implementation
// v1.3.0+124. 66 is the request; 142 is the server notification, never a request.
enum MaxDeletionWire {
    static let requestOpcode = 66
    static let notificationOpcode = 142
    static let maximumBatch = 100

    static func messageID(_ raw: Any?) -> Int? {
        guard let raw, !(raw is Bool) else { return nil }
        if type(of: raw) == Int.self, let integer = raw as? Int, integer > 0 { return integer }
        guard let value = raw as? String, !value.isEmpty,
              value.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int(value), id > 0 else { return nil }
        return id
    }

    // The caller must pass the exact currently verified own, regular,
    // unprotected server rows, never offline cache, guesses, or temp IDs.
    static func payload(account: Int, chat: Int, requested: Set<Int>,
                        eligibleOwnRows: Set<Int>, forEveryone: Bool) -> [String: Any]? {
        guard account > 0, chat != 0, !requested.isEmpty, requested.count <= maximumBatch,
              requested.allSatisfy({ $0 > 0 }), requested.isSubset(of: eligibleOwnRows) else { return nil }
        return ["messageIds": requested.sorted(), "chatId": chat,
                "forMe": !forEveryone, "itemType": "REGULAR"]
    }

    // A generic OK, missing list or malformed list confirms zero messages.
    // The transport must already have matched opcode, sequence and generation.
    static func confirmed(_ fields: [String: Any], chat: Int, requested: Set<Int>) -> Set<Int> {
        if let error = fields["error"], !(error is NSNull) { return [] }
        if let rawChat = fields["chatId"], strictChatID(rawChat) != chat { return [] }
        // Missing IDs are not success. A partial response may confirm a subset,
        // but duplicate/foreign IDs make the acknowledgement unreliable.
        guard chat != 0, !requested.isEmpty, requested.count <= maximumBatch,
              requested.allSatisfy({ $0 > 0 }),
              let list = fields["messageIds"] as? [Any], list.count <= maximumBatch else { return [] }
        let parsed = list.compactMap(messageID)
        let accepted = Set(parsed)
        guard parsed.count == list.count, accepted.count == parsed.count,
              accepted.isSubset(of:requested) else { return [] }
        return accepted
    }

    private static func strictChatID(_ raw: Any?) -> Int? {
        guard let raw, type(of: raw) == Int.self, let chat = raw as? Int, chat != 0 else { return nil }
        return chat
    }

    // Legacy notifications supply either chat.id or chatId. Conflicting
    // identities are rejected, and an absent or malformed list isn't deletion.
    static func notification(_ fields: [String: Any]) -> (chat: Int, ids: Set<Int>)? {
        let direct = strictChatID(fields["chatId"])
        let nested = strictChatID((fields["chat"] as? [String: Any])?["id"])
        if fields["chatId"] != nil && direct == nil { return nil }
        if let chatPayload = fields["chat"], !(chatPayload is [String: Any]) || nested == nil { return nil }
        if let direct, let nested, direct != nested { return nil }
        guard let chat = direct ?? nested, let list = fields["messageIds"] as? [Any],
              !list.isEmpty, list.count <= 4096 else { return nil }
        let parsed = list.compactMap(messageID)
        guard parsed.count == list.count else { return nil }
        return (chat, Set(parsed))
    }
}

// This state contains IDs only. The caller can retain an already-present
// incoming plaintext row with a deleted badge; it must never reconstruct it
// from a tombstone/history or forward/react/edit a retained deleted row.
struct DeletionTimelineScope: Equatable {
    let account: Int
    let generation: Int
}

struct DeletionTimelineKey: Hashable {
    let account: Int
    let chat: Int
    let message: Int
}

enum DeletedRowDisposition: Equatable { case remove, retainIncoming }
enum DeletionHistoryDecision: Equatable { case accept, omit, keepExistingDeletedOnly, requireResync }

struct DeletionTimelineTombstones {
    private(set) var scope: DeletionTimelineScope?
    private var entries: [DeletionTimelineKey: DeletedRowDisposition] = [:]
    private let capacity: Int
    private(set) var requiresResync = false

    init(capacity: Int = 8192) { self.capacity = min(8192, max(1, capacity)) }

    // Same-account reconnect preserves deletion knowledge. Logout or account
    // replacement removes all account-specific in-memory state.
    mutating func select(_ value: DeletionTimelineScope?) {
        let valid: DeletionTimelineScope? = value.flatMap { $0.account > 0 ? $0 : nil }
        if valid?.account != scope?.account || valid == nil {
            entries.removeAll()
            requiresResync = false
        }
        scope = valid
    }

    @discardableResult
    mutating func removed(scope current: DeletionTimelineScope, chat: Int, message: Int,
                          knownSender: Int?, reportedSender: Int? = nil,
                          retentionOptIn: Bool, existingUnprotectedPlaintext: Bool) -> DeletedRowDisposition? {
        guard scope == current, chat != 0, message > 0 else { return nil }
        let key = DeletionTimelineKey(account: current.account, chat: chat, message: message)
        let retained = retentionOptIn && existingUnprotectedPlaintext &&
            knownSender.map { $0 > 0 && $0 != current.account && (reportedSender == nil || reportedSender == $0) } == true
        // Once hidden, stale content must not turn it into a retained row.
        let disposition: DeletedRowDisposition = retained && entries[key] != .remove ? .retainIncoming : .remove
        guard entries[key] != nil || entries.count < capacity else {
            // Eviction would resurrect stale history. Fail closed instead until
            // an authoritative cache/reset policy explicitly re-establishes state.
            requiresResync = true
            return .remove
        }
        entries[key] = disposition
        return disposition
    }

    mutating func disableRetention() -> Set<DeletionTimelineKey> {
        let retained = Set(entries.compactMap { $0.value == .retainIncoming ? $0.key : nil })
        for key in retained { entries[key] = .remove }
        return retained
    }

    func history(scope current: DeletionTimelineScope, chat: Int, message: Int) -> DeletionHistoryDecision {
        guard scope == current, chat != 0, message > 0 else { return .requireResync }
        let key = DeletionTimelineKey(account: current.account, chat: chat, message: message)
        switch entries[key] {
        case .remove: return .omit
        case .retainIncoming: return .keepExistingDeletedOnly
        case nil: return requiresResync ? .requireResync : .accept
        }
    }
}
