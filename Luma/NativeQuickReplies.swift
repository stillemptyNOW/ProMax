import Foundation

struct NativeQuickReply: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let text: String

    static let maxTitleBytes = 120
    static let maxTextBytes = 2048

    static func make(id: UUID = UUID(), title: String, text: String) throws -> Self {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= maxTitleBytes,
              !title.contains(where: { $0.isNewline }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= maxTextBytes else { throw NativeQuickReplyError.invalid }
        return Self(id: id, title: title, text: text)
    }

    var isValid: Bool {
        (try? Self.make(id: id, title: title, text: text)) == self
    }
}

enum NativeQuickReplyError: Error, Equatable {
    case unavailable, invalid, corrupt, stale, full

    var message: String {
        switch self {
        case .unavailable: return "Этот чат больше недоступен. Откройте его заново."
        case .invalid: return "Введите короткое название и непустой текст шаблона."
        case .corrupt: return "Не удалось проверить сохранённые шаблоны. Они не изменены."
        case .stale: return "Шаблоны изменились. Обновите список."
        case .full: return "Можно сохранить до 24 шаблонов."
        }
    }
}

struct NativeQuickReplyRoute: Identifiable, Hashable {
    let room: NativeDraftSendLedger.Room
    let id = UUID()

    // A pending or ambiguous send must not be changed by this chooser.
    static func allowed(_ room: NativeDraftSendLedger.Room, ledger: NativeDraftSendLedger) -> Bool {
        room.account > 0 && ledger.room(chat: room.chat) == room && ledger.status(in: room) == .editing
    }
}

// One editing session is not the stored template. A late field or button
// callback from a previous edit must not acquire the next edit of the same item.
struct NativeQuickReplyEditingDraft: Identifiable {
    let id = UUID()
    let itemID: UUID
    let isNew: Bool
    var title: String
    var text: String
    init(item: NativeQuickReply? = nil) {
        itemID = item?.id ?? UUID()
        isNew = item == nil
        title = item?.title ?? ""
        text = item?.text ?? ""
    }
    func makeItem() throws -> NativeQuickReply {
        try NativeQuickReply.make(id: itemID, title: title, text: text)
    }
}

// Used only for screenshot fixtures. This reference does not invalidate the
// presenting chat view as each local fixture transaction commits.
@MainActor final class NativeQuickReplyPreviewStorage {
    private var records: [String: String] = [:]
    var store: NativeQuickReplyStore {
        NativeQuickReplyStore(read: { [self] key in records[key] },
                              write: { [self] key, value in records[key] = value })
    }
}

struct NativeQuickReplySnapshot: Equatable, Codable {
    let version: Int
    let owner: Int
    var items: [NativeQuickReply]
}

/// Synchronous local transactions. The live caller supplies a current
/// chat-generation lease and isolated protected storage. Nothing is sent.
@MainActor struct NativeQuickReplyStore {
    static let maxItems = 24
    static let maxStoredBytes = 128 * 1024
    let read: (String) throws -> String?
    let write: (String, String) throws -> Void

    private func key(_ owner: Int) -> String { "quick-replies.v1.account.\(owner)" }

    private func validate(_ value: NativeQuickReplySnapshot, owner: Int) throws {
        guard owner > 0, value.version == 1, value.owner == owner,
              value.items.count <= Self.maxItems, value.items.allSatisfy(\.isValid),
              Set(value.items.map(\.id)).count == value.items.count else { throw NativeQuickReplyError.corrupt }
    }

    func load(_ route: NativeQuickReplyRoute, allowed: () -> Bool) throws -> NativeQuickReplySnapshot {
        guard route.room.account > 0, allowed() else { throw NativeQuickReplyError.unavailable }
        let owner = route.room.account
        let stored = try read(key(owner))
        guard allowed() else { throw NativeQuickReplyError.unavailable }
        guard let raw = stored else { return .init(version: 1, owner: owner, items: []) }
        guard raw.utf8.count <= Self.maxStoredBytes,
              let value = try? JSONDecoder().decode(NativeQuickReplySnapshot.self, from: Data(raw.utf8)) else {
            throw NativeQuickReplyError.corrupt
        }
        try validate(value, owner: owner)
        guard allowed() else { throw NativeQuickReplyError.unavailable }
        return value
    }

    enum Change {
        case save(NativeQuickReply, new: Bool)
        case remove(UUID)
    }

    func change(_ change: Change, expected: NativeQuickReplySnapshot,
                route: NativeQuickReplyRoute, allowed: () -> Bool) throws -> NativeQuickReplySnapshot {
        var value = try load(route, allowed: allowed)
        guard expected == value else { throw NativeQuickReplyError.stale }
        switch change {
        case .save(let item, let new):
            guard item.isValid else { throw NativeQuickReplyError.invalid }
            let index = value.items.firstIndex { $0.id == item.id }
            if new {
                guard index == nil else { throw NativeQuickReplyError.stale }
                guard value.items.count < Self.maxItems else { throw NativeQuickReplyError.full }
                value.items.append(item)
            } else {
                guard let index else { throw NativeQuickReplyError.stale }
                value.items[index] = item
            }
        case .remove(let id):
            guard let index = value.items.firstIndex(where: { $0.id == id }) else {
                throw NativeQuickReplyError.stale
            }
            value.items.remove(at: index)
        }
        try validate(value, owner: route.room.account)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        guard bytes.count <= Self.maxStoredBytes else { throw NativeQuickReplyError.full }
        guard allowed() else { throw NativeQuickReplyError.unavailable }
        try write(key(value.owner), String(decoding: bytes, as: UTF8.self))
        return value
    }

    func selected(_ item: NativeQuickReply, expected: NativeQuickReplySnapshot,
                  route: NativeQuickReplyRoute, allowed: () -> Bool) throws -> String {
        let fresh = try load(route, allowed: allowed)
        guard expected == fresh, fresh.items.contains(item), allowed() else { throw NativeQuickReplyError.stale }
        return item.text
    }

    static func appended(_ template: String, to draft: String) -> String {
        // Preserve the complete pre-existing draft. Never replace typed text.
        if draft.isEmpty { return template }
        return draft + (draft.last?.isNewline == true ? "" : "\n") + template
    }
}
