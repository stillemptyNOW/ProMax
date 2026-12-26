import Foundation

/// Value type owned by one main-actor session, *not* by a conversation view.
/// Session-only state: an app/process restart requires a durable outbox to reconcile.
struct NativeDraftSendLedger {
    struct Room: Hashable {
        let account: Int
        let generation: Int
        let chat: Int
    }

    struct Attempt: Equatable {
        let room: Room
        let text: String
        fileprivate let version: UUID
        fileprivate let id: UUID
    }

    enum Result: Equatable {
        case ignored, preserved, cleared
    }

    enum Status: Equatable { case editing, sending, unconfirmed }

    private struct Entry {
        var text: String
        var version = UUID()
        var pending: Attempt?
        var uncertain = false
        var started = false
    }

    private var account: Int?
    private var generation: Int?
    private var lastGeneration: Int?
    private var entries: [Int: Entry] = [:]

    /// Called only after login/sync really completed. A different owner cannot
    /// see the previous owner's in-memory drafts even if both users share a chat ID.
    mutating func ready(account: Int, generation: Int) {
        guard account > 0 else { return }
        if self.account == account, self.generation == generation { return }
        // MaxSession increments its generation on each close/new transport.
        if let lastGeneration, generation <= lastGeneration { return }
        if self.account != account { signOut() } else { invalidateConnection() }
        self.account = account
        self.generation = generation
        self.lastGeneration = generation
    }

    mutating func disconnected(generation: Int) {
        guard generation == self.generation else { return }
        invalidateConnection()
    }

    private mutating func invalidateConnection() {
        generation = nil
        for id in Array(entries.keys) where entries[id]?.pending != nil {
            // A claim made before the task started never reached the wire.
            if entries[id]?.started == true { entries[id]?.uncertain = true }
            else { entries[id]?.pending = nil }
        }
    }

    mutating func signOut() { account = nil; generation = nil; entries.removeAll() }

    /// Keychain is read by the caller using *this owner's* draft key only.
    /// Opening a second view never restores an old value over newer edits.
    mutating func open(chat: Int, restored: String) -> Room? {
        guard let account, let generation else { return nil }
        if entries[chat] == nil { entries[chat] = Entry(text: restored) }
        return Room(account: account, generation: generation, chat: chat)
    }

    private func current(_ room: Room) -> Bool {
        room.account == account && room.generation == generation
    }

    func room(chat: Int) -> Room? {
        guard let account, let generation, entries[chat] != nil else { return nil }
        return Room(account: account, generation: generation, chat: chat)
    }

    func text(in room: Room) -> String? { current(room) ? entries[room.chat]?.text : nil }

    func status(in room: Room) -> Status? {
        guard current(room), let e = entries[room.chat] else { return nil }
        if e.pending == nil { return .editing }
        return e.uncertain ? .unconfirmed : .sending
    }

    /// Use for each semantic compose edit. bump also when the reply target,
    /// formatting, schedule, or attachments change but text does not.
    @discardableResult
    mutating func edit(_ text: String, in room: Room, metadataChanged: Bool = false) -> Bool {
        guard current(room), var e = entries[room.chat] else { return false }
        if e.text != text || metadataChanged {
            e.text = text; e.version = UUID(); entries[room.chat] = e
        }
        return true
    }

    /// Claim synchronously before creating a Task or awaiting the wire.
    mutating func claim(_ room: Room) -> Attempt? {
        guard current(room), var e = entries[room.chat], e.pending == nil,
              !e.text.isEmpty else { return nil }
        let attempt = Attempt(room: room, text: e.text, version: e.version, id: UUID())
        e.pending = attempt; e.uncertain = false; e.started = false; entries[room.chat] = e
        return attempt
    }

    /// Each claim has one possible wire start, even if a caller invokes it twice.
    func canBeginTransmission(_ attempt: Attempt) -> Bool {
        guard current(attempt.room), let e = entries[attempt.room.chat] else { return false }
        return e.pending == attempt && !e.started && !e.uncertain
    }

    mutating func beginTransmission(_ attempt: Attempt) -> Bool {
        guard canBeginTransmission(attempt), var e = entries[attempt.room.chat] else { return false }
        e.started = true; entries[attempt.room.chat] = e
        return true
    }

    mutating func cancelBeforeTransmission(_ attempt: Attempt) {
        guard current(attempt.room), let e = entries[attempt.room.chat],
              e.pending == attempt, !e.started else { return }
        _ = settle(attempt, delivered: false)
    }

    /// A timeout/disconnect is ambiguous, not evidence that MAX discarded a write.
    mutating func notConfirmed(_ attempt: Attempt) {
        guard current(attempt.room), entries[attempt.room.chat]?.pending == attempt,
              entries[attempt.room.chat]?.started == true else { return }
        entries[attempt.room.chat]?.uncertain = true
    }

    mutating func acknowledged(_ attempt: Attempt) -> Result {
        guard current(attempt.room), entries[attempt.room.chat]?.started == true else { return .ignored }
        return settle(attempt, delivered: true)
    }

    /// Exposed to the *current* account only. The caller must reconcile history
    /// using definitive operation evidence, or ask for an explicit retry decision.
    /// Merely reconnecting or failing to find matching text proves nothing.
    func unresolved(_ room: Room) -> Attempt? {
        guard current(room), let e = entries[room.chat], e.uncertain else { return nil }
        return e.pending
    }

    @discardableResult
    mutating func resolve(_ attempt: Attempt, in room: Room, verifiedDelivered: Bool) -> Result {
        guard unresolved(room) == attempt else { return .ignored }
        return settle(attempt, delivered: verifiedDelivered)
    }

    private mutating func settle(_ attempt: Attempt, delivered: Bool) -> Result {
        let chat = attempt.room.chat
        guard var e = entries[chat], e.pending == attempt else { return .ignored }
        e.pending = nil; e.uncertain = false; e.started = false
        let cleared = delivered && e.version == attempt.version
        if cleared { e.text = ""; e.version = UUID() }
        entries[chat] = e
        return cleared ? .cleared : .preserved
    }
}
