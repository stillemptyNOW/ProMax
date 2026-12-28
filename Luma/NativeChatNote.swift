import Foundation

/// A note belongs to a verified MAX room, but is never a MAX message.
/// The presentation nonce is not the storage identity.
struct NativeChatNoteRoute: Identifiable, Equatable {
    let room: NativeDraftSendLedger.Room
    let id = UUID()

    var valid: Bool { room.account > 0 && room.generation >= 0 && room.chat != 0 }
}

enum NativeChatNoteError: Error, Equatable {
    case unavailable, invalid, corrupt, stale, unconfirmed

    var message: String {
        switch self {
        case .unavailable: return "Этот чат больше недоступен. Откройте его заново."
        case .invalid: return "Введите непустую заметку до 16 КБ."
        case .corrupt: return "Сохранённая заметка недоступна. Она не изменена."
        case .stale: return "Заметка изменилась. Перечитайте сохранённый текст."
        case .unconfirmed: return "Не удалось подтвердить сохранение. Перечитайте заметку."
        }
    }
}

struct NativeChatNoteSnapshot: Equatable {
    fileprivate let route: NativeChatNoteRoute
    fileprivate let raw: String?
    let text: String?

    fileprivate init(route:NativeChatNoteRoute,raw:String?,text:String?) {
        self.route=route; self.raw=raw; self.text=text
    }
}

/// Single main-actor, synchronous local transaction. Callers must revalidate
/// the exact mounted, admitted chat route before every operation. No transport,
/// draft, clipboard, search, archive or settings export dependency.
@MainActor
struct NativeChatNoteStore {
    static let maxTextBytes = 16 * 1024
    static let maxStoredBytes = 128 * 1024

    private let read: (String) throws -> String?
    // Deletion replaces the record with a content-free, revisioned marker;
    // this store never writes nil. Absence and a prior deletion differ.
    private let write: (String, String) throws -> Void

    init(read:@escaping (String)throws -> String?,write:@escaping (String,String)throws -> Void) {
        self.read=read; self.write=write
    }

    private struct Record: Codable, Equatable {
        let version: Int
        let owner: Int
        let chat: Int
        let revision: UUID
        // Version 1 stores a note. Version 2 is a tombstone; text must be
        // absent. A fresh revision fences an otherwise invisible nil ABA.
        let text: String?
    }

    /// Reject malformed byte sequences rather than accepting a replacement
    /// character from a lossy decode. Check the original bytes, not a JSON
    /// string normalized by a generic Keychain getter.
    static func strictRawUTF8(_ bytes:Data) throws -> String {
        guard bytes.count <= maxStoredBytes,
              let value=String(data:bytes,encoding:.utf8),
              Data(value.utf8) == bytes else { throw NativeChatNoteError.corrupt }
        return value
    }

    static func validText(_ text:String) -> Bool {
        text.utf8.count <= maxTextBytes &&
            !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }

    private func key(_ route:NativeChatNoteRoute) -> String {
        "chat-note.v1.account.\(route.room.account).chat.\(route.room.chat)"
    }

    private func require(_ route:NativeChatNoteRoute,allowed:()->Bool) throws {
        guard route.valid,allowed() else { throw NativeChatNoteError.unavailable }
    }

    private func encode(_ record:Record) throws -> String {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let data=try encoder.encode(record)
        guard data.count <= Self.maxStoredBytes else { throw NativeChatNoteError.invalid }
        return String(decoding:data,as:UTF8.self)
    }

    func load(_ route:NativeChatNoteRoute,allowed:()->Bool) throws -> NativeChatNoteSnapshot {
        try require(route,allowed:allowed)
        let raw=try read(key(route))
        try require(route,allowed:allowed)
        let owner=route.room.account,chat=route.room.chat
        guard let raw else { return .init(route:route,raw:nil,text:nil) }
        guard raw.utf8.count <= Self.maxStoredBytes,
              let record=try? JSONDecoder().decode(Record.self,from:Data(raw.utf8)),
              record.owner == owner,record.chat == chat,
              (record.version == 1 && record.text.map({ Self.validText($0) }) == true ||
               record.version == 2 && record.text == nil),
              (try? encode(record)) == raw else { throw NativeChatNoteError.corrupt }
        try require(route,allowed:allowed)
        return .init(route:route,raw:raw,text:record.text)
    }

    private func checkCurrent(_ expected:NativeChatNoteSnapshot,route:NativeChatNoteRoute,
                              allowed:()->Bool) throws {
        try require(route,allowed:allowed)
        guard expected.route == route else {
            throw NativeChatNoteError.stale
        }
        let fresh=try load(route,allowed:allowed)
        guard fresh == expected else { throw NativeChatNoteError.stale }
    }

    /// Save a nonempty authored note only after an explicit user action. A
    /// stale editor cannot replace a newer revision even if the text matches.
    func save(_ text:String,expected:NativeChatNoteSnapshot,route:NativeChatNoteRoute,
              allowed:()->Bool) throws -> NativeChatNoteSnapshot {
        guard Self.validText(text) else { throw NativeChatNoteError.invalid }
        try checkCurrent(expected,route:route,allowed:allowed)
        if expected.text == text { return expected }
        let record=Record(version:1,owner:route.room.account,chat:route.room.chat,revision:UUID(),text:text)
        let raw=try encode(record)
        try require(route,allowed:allowed)
        try commit(raw,route:route,allowed:allowed)
        return .init(route:route,raw:raw,text:text)
    }

    /// Empty typing is not deletion. Only the separately confirmed action can
    /// remove the exact previously displayed record.
    func delete(expected:NativeChatNoteSnapshot,route:NativeChatNoteRoute,
                confirmed:Bool,allowed:()->Bool) throws -> NativeChatNoteSnapshot {
        guard confirmed,expected.text != nil else { throw NativeChatNoteError.invalid }
        try checkCurrent(expected,route:route,allowed:allowed)
        // Preserve only scope/revision, never the note's old text. A stale
        // empty editor cannot mistake create/delete for untouched absence.
        let tombstone=Record(version:2,owner:route.room.account,chat:route.room.chat,revision:UUID(),text:nil)
        let raw=try encode(tombstone)
        try require(route,allowed:allowed)
        try commit(raw,route:route,allowed:allowed)
        return .init(route:route,raw:raw,text:nil)
    }

    private func commit(_ raw:String,route:NativeChatNoteRoute,allowed:()->Bool) throws {
        let storageKey=key(route)
        // No suspension between admission and the local Keychain mutation.
        do { try write(storageKey,raw) }
        catch { throw NativeChatNoteError.unconfirmed }
        try require(route,allowed:allowed)
        let confirmed:String?
        do { confirmed=try read(storageKey) }
        catch { throw NativeChatNoteError.unconfirmed }
        try require(route,allowed:allowed)
        guard confirmed == raw else { throw NativeChatNoteError.unconfirmed }
    }
}
