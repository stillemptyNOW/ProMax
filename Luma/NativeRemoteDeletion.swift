import Foundation

/// Remove-only parsing for legacy NOTIF_MSG_DELETE 142 and REMOVED
/// NOTIF_MESSAGE/history rows. Wire integers originate as Swift Int from
/// MaxFrame.Reader. Reject bridged booleans, doubles and ambiguous strings.
enum NativeRemoteDeletionWire {
    enum Source { case notification, history, snapshot, search, sendResponse }

    enum Notice: Equatable {
        case removed(chat: Int, ids: Set<Int>)
        case oversized(chat: Int)
    }

    static func chatID(_ raw: Any?) -> Int? {
        guard let raw, type(of:raw) == Int.self, let id = raw as? Int, id != 0 else { return nil }
        return id
    }

    static func messageID(_ raw: Any?) -> Int? {
        if let n = chatID(raw), n > 0 { return n }
        guard let text = raw as? String, let n = Int(text), n > 0, String(n) == text else { return nil }
        return n
    }

    static func isRemoved(_ row: Fields) -> Bool { (row["status"] as? String) == "REMOVED" }

    /// The chat is already established by a trusted envelope, or the exact
    /// correlated history/search request. Optional explicit echoes must agree.
    static func matches(_ data: Fields, chat: Int) -> Bool {
        guard chat != 0, data["error"] == nil || data["error"] is NSNull else { return false }
        if let value = data["chatId"], chatID(value) != chat { return false }
        if let nested = data["chat"] {
            guard let nested = nested as? Fields, chatID(nested["id"]) == chat,
                  nested["error"] == nil || nested["error"] is NSNull else { return false }
        }
        return true
    }

    private static func regular(_ data: Fields) -> Bool {
        // A non-null delayed attribute is evidence of a separate item type,
        // even if the server does not repeat itemType in this wrapper/row.
        guard data["delayedAttributes"] == nil || data["delayedAttributes"] is NSNull else { return false }
        guard let item = data["itemType"] else { return true }
        return (item as? String) == "REGULAR"
    }

    /// One authoritative wrapper can rule out a REGULAR item even if its
    /// nested row doesn't repeat the item's type (e.g. delayed history).
    static func matchesRegular(_ data: Fields, chat: Int) -> Bool {
        matches(data,chat:chat) && regular(data)
    }

    static func notification(_ data: Fields) -> Notice? {
        guard let chat = chatID(data["chatId"]) ?? chatID((data["chat"] as? Fields)?["id"]),
              matches(data,chat:chat), regular(data), let raw = data["messageIds"] as? [Any],
              !raw.isEmpty, raw.count <= 400_000 else { return nil }
        // MaxFrame already bounds decoded items. Validate the entire list;
        // never apply a partial deletion from a malformed/duplicate batch.
        var ids = Set<Int>()
        for item in raw {
            guard let id = messageID(item), ids.insert(id).inserted else { return nil }
        }
        if ids.count > 4096 { return .oversized(chat:chat) }
        return .removed(chat:chat,ids:ids)
    }

    static func removedRow(_ row: Fields, chat: Int, source: Source) -> Int? {
        guard source != .sendResponse, isRemoved(row), matches(row,chat:chat), regular(row) else { return nil }
        return messageID(row["id"])
    }

    static func removedMessage(_ data: Fields) -> Notice? {
        guard let chat = chatID(data["chatId"]), matches(data,chat:chat), regular(data),
              let row = data["message"] as? Fields,
              let id = removedRow(row,chat:chat,source:.notification) else { return nil }
        return .removed(chat:chat,ids:[id])
    }
}

/// Main-actor value state. Only numeric IDs, never removed message bodies.
/// Same-owner reconnect retains tombstones; logout/owner changes erase them.
/// Capacity failure quarantines the affected known chat for this session
/// rather than evicting IDs and allowing an older page to restore content.
struct NativeRemoteDeletionLedger {
    struct Scope: Equatable {
        let owner: Int
        let generation: Int
        let chat: Int
    }

    private var owner = 0
    private var generation: Int?
    private var lastGeneration: Int?
    private var removed: [Int: Set<Int>] = [:]
    private var quarantined = Set<Int>()
    private var count = 0
    private(set) var revision: UInt64 = 0
    private let capacity: Int

    init(capacity: Int = 8192) { self.capacity = min(max(capacity,1),8192) }

    mutating func bind(owner: Int, generation: Int) {
        guard owner > 0 else { return }
        if self.owner == owner, self.generation == generation { return }
        if let lastGeneration, generation <= lastGeneration { return }
        if self.owner != owner { forget() }
        self.owner = owner; self.generation = generation; lastGeneration = generation; revision &+= 1
    }

    mutating func disconnect(generation: Int) {
        if self.generation == generation { self.generation = nil; revision &+= 1 }
    }

    mutating func forget() {
        owner = 0; generation = nil; removed.removeAll(); quarantined.removeAll(); count = 0; revision &+= 1
    }

    func scope(owner: Int, generation: Int, chat: Int) -> Scope? {
        guard owner > 0, self.owner == owner, self.generation == generation, chat != 0 else { return nil }
        return Scope(owner:owner,generation:generation,chat:chat)
    }

    private func accepts(_ scope: Scope) -> Bool {
        self.scope(owner:scope.owner,generation:scope.generation,chat:scope.chat) == scope
    }

    func visible(_ scope: Scope, id: Int?) -> Bool {
        guard accepts(scope), !quarantined.contains(scope.chat) else { return false }
        guard let ids = removed[scope.chat] else { return true }
        // Once a deletion is known, content without an exact identity can no
        // longer prove it is not the deleted row (e.g. old preview metadata).
        guard let id, id > 0 else { return false }
        return !ids.contains(id)
    }

    func isQuarantined(_ scope: Scope) -> Bool {
        accepts(scope) && quarantined.contains(scope.chat)
    }

    @discardableResult
    mutating func observe(_ scope: Scope, ids: Set<Int>) -> Bool {
        guard accepts(scope), !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { return false }
        if quarantined.contains(scope.chat) { return true }
        let current = removed[scope.chat] ?? []
        let delta = ids.subtracting(current)
        // No partial install on overflow: suppress this chat until a future
        // independently verified/resolved session, not a stale snapshot.
        guard delta.count <= capacity-count else {
            quarantined.insert(scope.chat); revision &+= 1
            return true
        }
        if !delta.isEmpty {
            removed[scope.chat] = current.union(delta); count += delta.count
            revision &+= 1
        }
        return true
    }

    @discardableResult
    mutating func quarantine(_ scope: Scope) -> Bool {
        guard accepts(scope) else { return false }
        if quarantined.insert(scope.chat).inserted { revision &+= 1 }
        return true
    }
}
