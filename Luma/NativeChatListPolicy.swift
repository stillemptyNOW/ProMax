import SwiftUI
import Foundation

// UI projection: callers must provide only verified metadata. Protected rows
// discard preview text and preview-search data before any SwiftUI construction.
enum NativeListChatKind: String, Equatable {
    case dialog, group, channel
    static func parse(_ raw:String?) -> Self? {
        switch raw {
        case "DIALOG": return .dialog
        case "CHAT","GROUP": return .group
        case "CHANNEL": return .channel
        default: return nil
        }
    }
}

struct NativeListChatRow: Identifiable, Equatable {
    let id:Int
    let title:String
    let peerID:Int?
    let preview:String?
    let time:Date?
    let unread:Int?
    let muted:Bool?
    let kind:NativeListChatKind?
    let protected:Bool

    init(id:Int,title:String,peerID:Int? = nil,preview:String?,time:Date?,unread:Int?,muted:Bool?,kind:NativeListChatKind?,protected:Bool) {
        self.id = id
        self.title = title
        self.peerID = protected ? nil : peerID
        self.preview = protected ? nil : preview
        self.time = protected ? nil : time
        self.unread = protected ? nil : unread
        self.muted = protected ? nil : muted
        self.kind = kind
        self.protected = protected
    }

    func matches(_ text:String) -> Bool {
        let q = text.trimmingCharacters(in:.whitespacesAndNewlines)
        return q.isEmpty || title.localizedCaseInsensitiveContains(q) ||
               (!protected && (preview?.localizedCaseInsensitiveContains(q) == true ||
                (MaxContactMetadata.parseID(q).map { $0 == peerID } ?? false)))
    }
}

// A connected session supplies its verified account and socket generation.
// Merely having a saved login or a previous chat list is not a live scope.
struct NativeChatListConnectionScope: Hashable {
    let owner:Int
    let generation:Int
}

enum NativeListStoryMotion {
    static func collapse(offset:CGFloat,reduceMotion:Bool) -> CGFloat {
        guard offset.isFinite else { return 0 }
        let value = min(1,max(0,-offset/78))
        return reduceMotion ? (value >= 0.9 ? 1:0) : value
    }
}

enum NativeFolderMatch: Equatable { case included, excluded, unknown }

// From legacy lib/backend/models/chat_folder.dart and modules/folders.dart.
// Numeric codes are preserved; unknown restrictions never broaden a folder.
struct NativeServerFolder: Identifiable, Equatable {
    static let allID = "all.chat.folder"
    let id:String
    let title:String
    let include:[Int]
    let filters:[Int]
    let options:[Int]
    let favorites:[Int]
    let completeMutableFields:Bool
    let hasOpaqueRules:Bool

    var isAll:Bool { id == Self.allID }
    // Aliases are used only to prohibit destructive edits, not as evidence
    // of a server identity or all-chats capability.
    private var isSystemLike:Bool {
        isAll || ["все","все чаты","all","all chats"].contains(title.trimmingCharacters(in:.whitespacesAndNewlines).lowercased())
    }
    var hideEmpty:Bool { options.contains(0) }
    var canRename:Bool { !isSystemLike && completeMutableFields && !options.contains(2) }
    var canEditMembership:Bool { !isSystemLike && completeMutableFields && !options.contains(3) }
    var canRemove:Bool { !isSystemLike && completeMutableFields && !options.contains(1) }

    private static let filterNames:[String:Int] = [
        "UNREAD":0,"READ":1,"CHANNEL":2,"CHAT":3,"GROUP":3,"DIALOG":4,
        "OWNER":5,"ADMIN":6,"MUTED":7,"CONTACT":8,"NOT_CONTACT":9,"BOT":10,
        "NOT_MUTED":11,"MARKED_UNREAD":12,"ORG":13
    ]
    private static let optionNames:[String:Int] = [
        "HIDE_EMPTY":0,"NO_DELETE":1,"NO_TITLE_EDIT":2,"NO_FILTERS_EDIT":3,"CHAT_SUGGEST":4
    ]

    private static func list(_ value:Any?, codes:[String:Int]? = nil) -> [Int]? {
        guard let value else { return [] }
        guard let rows = value as? [Any], rows.count <= 2000 else { return nil }
        var result:[Int] = []
        for raw in rows {
            guard !(raw is Bool) else { return nil }
            let number:Int?
            if let val = raw as? Int { number = val }
            else if let val = raw as? String { number = Int(val) ?? codes?[val.uppercased()] }
            else { return nil }
            guard let number else { return nil }
            if codes == nil && number == 0 { return nil }
            result.append(number)
        }
        guard Set(result).count == result.count else { return nil }
        return result
    }

    init?(_ raw:Fields) {
        let idValue:String
        if let string = raw["id"] as? String { idValue = string }
        else if let num = raw["id"] as? Int, !(raw["id"] is Bool) { idValue = String(num) }
        else { return nil }
        guard !idValue.isEmpty,idValue.utf8.count <= 128,
              let name = raw["title"] as? String, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              name.count <= 256,let included = Self.list(raw["include"]),
              let filters = Self.list(raw["filters"],codes:Self.filterNames),
              var options = Self.list(raw["options"],codes:Self.optionNames),
              let favorites = Self.list(raw["favorites"]) else { return nil }
        if raw["hideEmpty"] as? Bool == true && !options.contains(0) { options.append(0) }
        let subjects = raw["filterSubjects"] as? Fields
        let opaqueSubjects = raw["filterSubjects"] != nil && !(raw["filterSubjects"] is NSNull) && subjects?.isEmpty != true
        let opaqueFilters = filters.contains { !(0...13).contains($0) }
        let opaqueOptions = options.contains { !(0...4).contains($0) }
        let hasWidgets = raw["widgets"] != nil && !(raw["widgets"] is NSNull) && (raw["widgets"] as? [Any])?.isEmpty != true
        // Unknown top-level fields could be additional membership restrictions.
        // Only the verified metadata keys can be ignored without broadening
        // a folder; imported/subject/widget definitions remain conservative.
        let knownKeys:Set<String> = ["id","title","include","filters","options","favorites","hideEmpty",
                                     "widgets","filterSubjects","updateTime","sourceId","emoji"]
        let unfamiliarRule = !Set(raw.keys).isSubset(of:knownKeys)
        let malformedHideEmpty = raw["hideEmpty"].map { !($0 is NSNull) && type(of:$0) != Bool.self } ?? false
        let importedRules = raw["sourceId"] != nil && !(raw["sourceId"] is NSNull)
        self.id = idValue; title = name; include = included; self.filters = filters
        self.options = options; self.favorites = favorites
        hasOpaqueRules = opaqueSubjects || opaqueFilters || opaqueOptions || unfamiliarRule ||
                         malformedHideEmpty || hasWidgets || importedRules
        // Do not edit imported/opaque definitions or omit metadata a native
        // implementation cannot preserve. Reading them is still harmless.
        completeMutableFields = ["include","filters","options","favorites"].allSatisfy { raw[$0] != nil } &&
                                !opaqueSubjects && !opaqueFilters && !opaqueOptions && !hasWidgets &&
                                raw["sourceId"] == nil && raw["emoji"] == nil &&
                                Set(raw.keys).isSubset(of:["id","title","include","filters","options","favorites","hideEmpty","widgets","filterSubjects","updateTime"])
    }

    func matches(_ row:NativeListChatRow,archived:Bool) -> NativeFolderMatch {
        // The archive is a device-local visibility decision. It wins over
        // every server folder, including explicit server membership.
        if archived { return .excluded }
        if isAll { return .included }
        if hasOpaqueRules { return .unknown }

        let manual = include.contains(row.id)
        let typeRules = Set(filters).intersection([2,3,4,8,9,10,13])
        let roleRules = Set(filters).intersection([5,6])
        let restrictions = Set(filters).intersection([0,1,7,11,12])
        if !manual {
            if typeRules.isEmpty {
                // A restriction-only server filter narrows all chats only if
                // the explicit include list is empty (legacy folder logic).
                if !include.isEmpty || (roleRules.isEmpty && restrictions.isEmpty) { return .excluded }
            } else {
                let explicit = (row.kind == .channel && typeRules.contains(2)) ||
                               (row.kind == .group && typeRules.contains(3)) ||
                               (row.kind == .dialog && typeRules.contains(4))
                if !explicit {
                    if row.kind == nil || !typeRules.isSubset(of:[2,3,4]) { return .unknown }
                    return .excluded
                }
            }
        }
        // Native model does not verify owner/admin/contact/bot/org or manual
        // unread state. Never invent them from titles or phone numbers.
        if !roleRules.isEmpty || restrictions.contains(12) { return .unknown }
        for restriction in restrictions {
            switch restriction {
            case 0,1:
                guard let unread = row.unread,unread >= 0 else { return .unknown }
                if restriction == 0 && unread == 0 || restriction == 1 && unread > 0 { return .excluded }
            case 7,11:
                guard let muted = row.muted else { return .unknown }
                if restriction == 7 && !muted || restriction == 11 && muted { return .excluded }
            default: return .unknown
            }
        }
        return .included
    }


}

struct NativeFolderSnapshot: Equatable {
    let folders:[NativeServerFolder]
    let completeOrder:Bool

    init?(_ response:Fields) {
        guard response["error"] == nil || response["error"] is NSNull,
              let rows = response["folders"] as? [Fields],rows.count <= 200 else { return nil }
        let parsed = rows.compactMap(NativeServerFolder.init)
        guard parsed.count == rows.count,Set(parsed.map(\.id)).count == parsed.count else { return nil }
        guard response["foldersOrder"] == nil || response["foldersOrder"] is [String] else { return nil }
        let order = response["foldersOrder"] as? [String] ?? parsed.map(\.id)
        guard Set(order).count == order.count else { return nil }
        var sorted:[NativeServerFolder] = []
        for id in order {
            if let folder = parsed.first(where:{ $0.id == id }) { sorted.append(folder) }
        }
        let ordered = Set(sorted.map(\.id))
        sorted.append(contentsOf:parsed.filter { !ordered.contains($0.id) })
        folders = sorted
        completeOrder = response["foldersOrder"] != nil && Set(order) == Set(parsed.map(\.id))
    }

    func folder(_ id:String) -> NativeServerFolder? { folders.first { $0.id == id } }
}

enum NativeFolderWire {
    // Read-only integration. Do not send folder writes until server ACK,
    // revision/conflict behavior and edit permissions are independently proven.
    static let get = 272
    static let notification = 277
    static var getPayload:Fields { ["folderSync":0] }

    static func validRequest(_ opcode:Int,payload:Fields) -> Bool {
        guard opcode == get,Set(payload.keys) == ["folderSync"],
              let value=payload["folderSync"],type(of:value) == Int.self else { return false }
        return value as? Int == 0
    }

    static func matchesNotification(cmd:Int,opcode:Int,fields:Fields) -> Bool {
        cmd == 0 && opcode == notification &&
        (fields["error"] == nil || fields["error"] is NSNull)
    }
}

@MainActor
struct NativeArchivePersistence {
    let read:(Int) throws -> Set<Int>
    let write:(Int,Set<Int>) throws -> Void

    static var device:Self {
        Self(read:{ account in
            guard account > 0 else { throw WireError.missing }
            let key = "chat.archive.v1.\(account)"
            guard let json = try SessionKey.get(key) else { return [] }
            let values = try JSONDecoder().decode([Int].self,from:Data(json.utf8))
            guard values.count <= 4000,!values.contains(0),Set(values).count == values.count else { throw WireError.malformed }
            return Set(values)
        },write:{ account,ids in
            guard account > 0,ids.count <= 4000,!ids.contains(0) else { throw WireError.malformed }
            let data = try JSONEncoder().encode(ids.sorted())
            guard let text = String(data:data,encoding:.utf8) else { throw WireError.malformed }
            try SessionKey.set(text,"chat.archive.v1.\(account)")
        })
    }
}

// One account-bound store for the real local archive and verified folder
// mutations. A host must inject a ready-session transport that guards the
// MAX account and connection generation. No optimistic remote mutations.
@MainActor
final class NativeChatListStore:ObservableObject {
    typealias Transport = @MainActor (Int,Fields) async throws -> Fields
    typealias ConnectionCheck = @MainActor () -> Bool
    typealias KnownChatIDs = @MainActor () -> Set<Int>
    struct Scope:Hashable { let owner:Int; fileprivate let nonce:UUID }

    @Published private(set) var owner:Int?
    @Published private(set) var archived:Set<Int> = []
    @Published private(set) var archiveReady = false
    @Published private(set) var snapshot:NativeFolderSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var foldersVerified = false
    @Published private var archiveIssue:String?
    @Published private var folderIssue:String?
    var issue:String? { archiveIssue ?? folderIssue }

    private var epoch = UUID()
    private var transport:Transport?
    private var connectionCurrent:ConnectionCheck?
    private var currentChatIDs:KnownChatIDs?
    private var pendingRefresh = false
    private let archiveDisk:NativeArchivePersistence

    // A changed socket can invalidate this before SwiftUI reconfigures its
    // StateObject. Every read/write and delayed completion uses this check.
    var scope:Scope? {
        guard let owner,connectionCurrent?() == true else { return nil }
        return Scope(owner:owner,nonce:epoch)
    }

    init(archiveDisk:NativeArchivePersistence? = nil) { self.archiveDisk = archiveDisk ?? .device }

    func configure(owner:Int?,transport:Transport?,fixtureArchive:Set<Int> = [],
                   current:ConnectionCheck? = nil,knownChatIDs:KnownChatIDs? = nil) {
        epoch = UUID()
        self.owner = owner.flatMap { $0 > 0 ? $0 : nil }
        self.transport = transport
        connectionCurrent = current
        currentChatIDs = knownChatIDs
        archived = []; archiveReady = false
        snapshot = nil; foldersVerified = false; busy = false; pendingRefresh = false
        archiveIssue = nil; folderIssue = nil
        guard let scope else { return }
        if ScreenshotFixture.active {
            archived = fixtureArchive
            archiveReady = true
            return
        }
        do {
            archived = try archiveDisk.read(scope.owner)
            archiveReady = true
        } catch { archiveIssue = "Не удалось открыть локальный архив. Повторите после разблокировки устройства." }
    }

    @discardableResult
    func setArchived(_ ids:Set<Int>,value:Bool,known:Set<Int>,scope:Scope) -> Bool {
        guard self.scope == scope,archiveReady,!ids.isEmpty,!ids.contains(0),
              ids.isSubset(of:known),let liveIDs=currentChatIDs?(),ids.isSubset(of:liveIDs) else { return false }
        var result = archived
        if value { result.formUnion(ids) } else { result.subtract(ids) }
        guard result.count <= 4000 else { return false }
        do {
            if !ScreenshotFixture.active {
                try archiveDisk.write(scope.owner,result)
                guard try archiveDisk.read(scope.owner) == result else { throw WireError.malformed }
            }
            archived = result
            archiveIssue = nil
            return true
        } catch {
            // An uncertain write is never shown as success or empty archive.
            archiveReady = false
            archiveIssue = "Не удалось подтвердить изменение локального архива."
            return false
        }
    }

    func clearIssue(scope:Scope) {
        guard self.scope == scope else { return }
        archiveIssue = nil; folderIssue = nil
    }

    func retryArchive(scope:Scope) {
        guard self.scope == scope,!archiveReady,!ScreenshotFixture.active else { return }
        do {
            archived = try archiveDisk.read(scope.owner)
            archiveReady = true
            archiveIssue = nil
        } catch { archiveIssue = "Не удалось прочитать локальный архив. Повторите после разблокировки iPhone." }
    }

    // A notification arriving during a suspended GET invalidates its result.
    // Coalesce all notices into one fresh read. Never apply unchecked deltas.
    private func finishRequest(_ captured:Scope) {
        guard scope == captured else { return }
        busy = false
        if pendingRefresh {
            pendingRefresh = false
            foldersVerified = false
            Task { @MainActor [weak self] in await self?.refresh(scope:captured) }
        }
    }

    func refresh(scope:Scope) async {
        guard self.scope == scope,let transport,!Task.isCancelled else { return }
        if busy { pendingRefresh = true; foldersVerified = false; return }
        pendingRefresh = false
        busy = true; folderIssue = nil; foldersVerified = false
        defer { finishRequest(scope) }
        do {
            let response = try await transport(NativeFolderWire.get,NativeFolderWire.getPayload)
            guard self.scope == scope,!Task.isCancelled else { return }
            guard let parsed = NativeFolderSnapshot(response) else { throw WireError.malformed }
            // Never install a snapshot known to be superseded. The next
            // confirmed GET will replace it; no optimistic folder state.
            guard !pendingRefresh else { return }
            snapshot = parsed
            foldersVerified = true
        } catch {
            if self.scope == scope && !Task.isCancelled {
                foldersVerified = false
                folderIssue = "Не удалось подтвердить список папок MAX."
            }
        }
    }
}
