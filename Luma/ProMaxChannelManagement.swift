import Foundation

// Offline channel administration wire contract for ProMax. Shapes are based on
// the existing backend/modules/chats.dart, chat_admin.dart, messages.dart,
// comments.dart and models/admin_rights.dart. A future session adapter must
// refresh authority from the server and honor its response/error. This file
// never sends a request and does not invent public-channel or analytics APIs.

enum ProMaxChannelError: Error, Equatable {
    case malformed
    case denied
    case stale
    case confirmationRequired
    case unsupported
    case limit
}

enum ProMaxChannelRight: Int, CaseIterable, Hashable {
    case editInfo = 8
    case createPosts = 288 // 32 | 256, both required
    case editPosts = 512
    case deletePosts = 1024
    case pinPosts = 16
    case manageFollowers = 130 // 2 | 128, both required
    case viewStats = 2048
    case manageAdmins = 4

    static var knownMask: Int { allCases.reduce(0) { $0 | $1.rawValue } }

    static func bits(_ rights: Set<Self>) -> Int {
        rights.reduce(0) { $0 | $1.rawValue }
    }
}

enum ProMaxChannelAccess: String, Equatable {
    case publicChannel = "PUBLIC"
    case privateChannel = "PRIVATE"
}

enum ProMaxChannelStatus: Equatable {
    case active, inactive, unknown
    init(_ raw: Any?) {
        switch raw as? String {
        case "ACTIVE": self = .active
        case "CLOSED", "REMOVED", "LEFT", "HIDDEN": self = .inactive
        default: self = .unknown
        }
    }
}

/// Construct only from the actual authenticated transport. A revision belongs
/// to singleton CHAT_INFO; invalidate it on NOTIF_CHAT, a new authoritative
/// snapshot, scope changes, or any consequential mutation. No inference from
/// CHANNEL or a locally displayed chat is an authentication proof.
struct ProMaxChannelSessionScope: Hashable {
    let accountID: Int
    let generation: Int
    init?(accountID: Int, generation: Int) {
        guard accountID > 0, generation > 0 else { return nil }
        self.accountID = accountID
        self.generation = generation
    }
}
struct ProMaxChannelAuthorityScope: Hashable {
    let session: ProMaxChannelSessionScope
    let chatID: Int
    let revision: UUID
    init?(session: ProMaxChannelSessionScope, chatID: Int, revision: UUID = UUID()) {
        guard chatID != 0 else { return nil }
        self.session = session
        self.chatID = chatID
        self.revision = revision
    }
}
/// Assembled by the transport from its exact pending request and actual frame,
/// never from untrusted response JSON. The adapter must independently verify it.
struct ProMaxChannelReplyContext {
    let requestID: UUID
    let session: ProMaxChannelSessionScope
    let authority: ProMaxChannelAuthorityScope?
    let expectedSequence: Int
    let receivedSequence: Int
    let receivedOpcode: Int
    let receivedCommand: Int
}

private func channelInteger(_ value: Any?) -> Int? {
    guard let value, type(of: value) == Int.self else { return nil }
    return value as? Int // MaxFrame.Reader yields Swift Int, not NSNumber/Bool
}
private func channelValidateReply(_ reply: Fields) throws {
    if let error = reply["error"], !(error is NSNull) { throw ProMaxChannelError.denied }
}
private func channelValidateChat(_ reply: Fields, expectedID: Int) throws {
    try channelValidateReply(reply)
    if let echo = reply["chatId"], channelInteger(echo) != expectedID { throw ProMaxChannelError.malformed }
    if let raw = reply["chat"] {
        guard let chat = raw as? Fields, channelInteger(chat["id"]) == expectedID,
              chat["type"] == nil || chat["type"] as? String == "CHANNEL" else { throw ProMaxChannelError.malformed }
        try channelValidateReply(chat)
    }
}
private func channelBool(_ value: Any?) -> Bool? {
    guard let value, type(of: value) == Bool.self else { return nil }
    return value as? Bool
}
private func channelPositiveID(_ raw: Any?) -> Int? {
    if let id = channelInteger(raw), id > 0 { return id }
    guard let text = raw as? String, let id = Int(text), id > 0, String(id) == text else { return nil }
    return id
}
private func channelCount(_ raw: Any?) -> Int? {
    if let n = channelInteger(raw), n >= 0 { return n }
    guard let text = raw as? String, let n = Int(text), n >= 0, String(n) == text else { return nil }
    return n
}
private func channelRegular(_ raw: Fields) -> Bool {
    raw["itemType"] == nil || raw["itemType"] as? String == "REGULAR"
}
/// Correlated regular replies can omit status. An explicit status is an
/// additional assertion, not an optional hint. Reject every unknown, failed,
/// null or non-string value. Scheduling is proven by delayedAttributes and
/// exact timeToFire, not by guessing a message status for the delayed family.
private func channelSent(_ raw: Fields) -> Bool {
    raw["status"] == nil || raw["status"] as? String == "SENT"
}
private func channelNotDelayed(_ raw: Fields) -> Bool {
    raw["delayedAttributes"] == nil || raw["delayedAttributes"] is NSNull
}
private func channelLink(_ raw: String, access: ProMaxChannelAccess) -> String? {
    guard raw.utf8.count <= 1024, let c = URLComponents(string: raw),
          c.scheme?.lowercased() == "https",
          ["max.ru", "www.max.ru"].contains(c.host?.lowercased() ?? ""),
          c.user == nil, c.password == nil, c.port == nil,
          c.query == nil, c.fragment == nil else { return nil }
    let path = c.percentEncodedPath
    let pattern = access == .privateChannel ? "^/join/[a-zA-Z0-9_-]{1,512}$" : "^/@?[a-zA-Z0-9_]{1,128}$"
    guard let range = path.range(of: pattern, options: .regularExpression),
          range == (path.startIndex..<path.endIndex) else { return nil }
    return "https://max.ru" + path
}

enum ProMaxChannelMessageID: Hashable {
    case number(Int)
    case text(String)

    static func decode(_ raw: Any?) -> Self? { channelPositiveID(raw).map(Self.number) }

    var numeric: Int? {
        if case .number(let n) = self, n > 0 { return n }
        return nil
    }
    // Opaque fallback existed in Flutter but lacks a canonical authenticated
    // fixture. Keep enum case display-only; never expose an outbound sentinel.
}

struct ProMaxChannelSnapshot: CustomDebugStringConvertible {
    let chatID: Int
    let authority: ProMaxChannelAuthorityScope? // nil means display-only
    let status: ProMaxChannelStatus
    let title: String?
    let description: String?
    let access: ProMaxChannelAccess?
    let ownerID: Int?
    let adminPermissions: [Int: Int]? // explicit mask only; absence is unknown
    let adminIDs: Set<Int> // union of map and list roles, protect all known admins
    let rolesConsistent: Bool
    let pinnedPostID: Int?
    let memberIDs: Set<Int>
    let participantsCount: Int?
    let pendingRequestsCount: Int?
    let commentsEnabled: Bool?
    let joinRequestsEnabled: Bool?
    private let membersCanSeePrivateLink: Bool
    fileprivate let link: String?
    var debugDescription: String { "ProMaxChannelSnapshot(<redacted>)" }

    static func decode(_ raw: Fields) throws -> Self { try decode(raw, authority: nil) }

    fileprivate static func decode(_ raw: Fields, authority: ProMaxChannelAuthorityScope?) throws -> Self {
        try channelValidateReply(raw)
        guard raw["type"] as? String == "CHANNEL", let id = channelInteger(raw["id"]), id != 0,
              authority == nil || authority?.chatID == id else {
            throw ProMaxChannelError.malformed
        }
        try channelValidateChat(raw, expectedID: id)
        let owner: Int?
        if let value = raw["owner"], !(value is NSNull) {
            guard let n = channelCount(value) else { throw ProMaxChannelError.malformed }
            owner = n == 0 ? nil : n
        } else { owner = nil }

        var admins: [Int: Int]?
        var mapIDs = Set<Int>()
        if let value = raw["adminParticipants"], !(value is NSNull) {
            guard let map = value as? Fields, map.count <= 4096 else { throw ProMaxChannelError.malformed }
            var entries: [Int: Int] = [:]
            for (key, entryRaw) in map {
                guard let user = channelPositiveID(key), mapIDs.insert(user).inserted,
                      let entry = entryRaw as? Fields else { throw ProMaxChannelError.malformed }
                if let p = entry["permissions"], !(p is NSNull) {
                    guard let bits = channelInteger(p), bits >= 0 else { throw ProMaxChannelError.malformed }
                    entries[user] = bits
                } // Role is known but absent mask is not zero rights.
            }
            admins = entries
        }
        // Komet Android supports a separate admins list; a target named there
        // is an admin even when its permissions are absent from the map.
        var listed: Set<Int>?
        if let value = raw["admins"], !(value is NSNull) {
            guard let rows = value as? [Any], rows.count <= 4096 else { throw ProMaxChannelError.malformed }
            var parsed = Set<Int>()
            for value in rows {
                guard let id = channelPositiveID(value), parsed.insert(id).inserted else { throw ProMaxChannelError.malformed }
            }
            listed = parsed
        }
        let ownerSet = Set([owner].compactMap { $0 })
        let consistent = listed.map { mapIDs.subtracting(ownerSet).isSubset(of: $0.subtracting(ownerSet)) } ?? true
        var members = Set<Int>()
        if let value = raw["participants"], !(value is NSNull) {
            guard let map = value as? Fields, map.count <= 100_000 else { throw ProMaxChannelError.malformed }
            for (key, mark) in map {
                guard let user = channelPositiveID(key), channelCount(mark) != nil,
                      members.insert(user).inserted else { throw ProMaxChannelError.malformed }
            }
        }
        let options: Fields
        if let rawOptions = raw["options"], !(rawOptions is NSNull) {
            guard let map = rawOptions as? Fields else { throw ProMaxChannelError.malformed }
            options = map
        } else { options = [:] }
        let access = (raw["access"] as? String).flatMap(ProMaxChannelAccess.init(rawValue:))
        let count = channelCount(raw["participantsCount"])
        let pending = channelCount(raw["pendingJoinRequestsCount"])
        let pinned = (raw["pinnedMessage"] as? Fields).flatMap { row -> Int? in
            guard (try? channelValidateChat(row, expectedID: id)) != nil,
                  channelRegular(row), channelSent(row), channelNotDelayed(row),
                  let postID = channelPositiveID(row["id"]) else { return nil }
            // An omitted status is accepted only with the existing regular
            // message shape (canonical positive ID and valid captured time).
            // A present, invalid timestamp is likewise contradictory.
            if let rawTime = row["time"] {
                guard let time = channelInteger(rawTime),
                      (1...253_402_300_799_999).contains(time) else { return nil }
            } else if row["status"] == nil {
                return nil
            }
            return postID
        }
        let link = access.flatMap { access in (raw["link"] as? String).flatMap { channelLink($0, access: access) } }
        return .init(chatID: id, authority: authority, status: .init(raw["status"]),
                     title: raw["title"] as? String, description: raw["description"] as? String,
                     access: access, ownerID: owner, adminPermissions: admins, adminIDs: mapIDs.union(listed ?? []),
                     rolesConsistent: consistent, pinnedPostID: pinned, memberIDs: members,
                     participantsCount: count, pendingRequestsCount: pending,
                     commentsEnabled: channelBool(options["COMMENTS"]),
                     joinRequestsEnabled: channelBool(options["JOIN_REQUEST"]),
                     membersCanSeePrivateLink: channelBool(options["MEMBERS_CAN_SEE_PRIVATE_LINK"]) == true,
                     link: link)
    }

    /// Only the exact correlated singleton op48 reply may mint authority.
    static func info(_ response: Fields, request: ProMaxChannelRequest,
                     correlation: ProMaxChannelReplyContext,
                     current: ProMaxChannelAuthorityScope) throws -> Self {
        try request.validate(response, correlation: correlation, current: current)
        guard request.opcode == 48, request.action == nil,
              let rows = response["chats"] as? [Fields], rows.count == 1,
              let info = rows.first, channelInteger(info["id"]) == current.chatID else {
            throw ProMaxChannelError.malformed
        }
        return try decode(info, authority: current)
    }

    /// The op64 CONTROL creation result is display-only until fresh op48.
    static func created(_ response: Fields, request: ProMaxChannelRequest,
                        correlation: ProMaxChannelReplyContext,
                        current: ProMaxChannelSessionScope) throws -> Self {
        try request.validate(response, correlation: correlation, session: current, authority: nil)
        guard request.opcode == 64, request.action == nil, request.authority == nil,
              let raw = response["chat"] as? Fields else { throw ProMaxChannelError.malformed }
        let info = try decode(raw)
        try channelValidateChat(response, expectedID: info.chatID)
        guard info.status == .active, info.isOwner(current.accountID),
              let attach = ((request.body["message"] as? Fields)?["attaches"] as? [Fields])?.first,
              let title = attach["title"] as? String, info.title == title else { throw ProMaxChannelError.malformed }
        let cid = channelInteger((request.body["message"] as? Fields)?["cid"])
        var echoes = [response]
        if let value = response["message"] {
            guard let row = value as? Fields else { throw ProMaxChannelError.malformed }
            echoes.append(row)
        }
        for row in echoes {
            try channelValidateChat(row, expectedID: info.chatID)
            if let value = row["cid"], channelInteger(value) != cid { throw ProMaxChannelError.malformed }
            if let value = row["sender"], channelInteger(value) != current.accountID { throw ProMaxChannelError.malformed }
        }
        return info
    }

    // Display-only snapshot from a correlated mutation. Missing chat is not
    // confirmation; never mint new authority from a potentially partial reply.
    fileprivate static func mutation(_ response: Fields, expectedID: Int) throws -> Self? {
        try channelValidateChat(response, expectedID: expectedID)
        guard let raw = response["chat"] else { return nil }
        guard let info = raw as? Fields else { throw ProMaxChannelError.malformed }
        let result = try decode(info)
        guard result.chatID == expectedID else { throw ProMaxChannelError.malformed }
        return result
    }
    func isOwner(_ actor: Int) -> Bool { actor > 0 && ownerID == actor }
    func isAdmin(_ actor: Int) -> Bool { actor > 0 && adminIDs.contains(actor) }
    func isKnownMember(_ actor: Int) -> Bool {
        status == .active && rolesConsistent && actor > 0 &&
            (memberIDs.contains(actor) || isOwner(actor) || isAdmin(actor))
    }

    func has(_ right: ProMaxChannelRight, current: ProMaxChannelAuthorityScope) -> Bool {
        guard authority == current, status == .active, rolesConsistent else { return false }
        let actor = current.session.accountID
        if isOwner(actor) { return true }
        guard let bits = adminPermissions?[actor], isAdmin(actor) else { return false }
        return bits & right.rawValue == right.rawValue
    }

    func visibleInviteLink(current: ProMaxChannelAuthorityScope) -> String? {
        guard authority == current else { return nil }
        let actor = current.session.accountID
        switch access {
        case .some(.publicChannel): return link
        case .some(.privateChannel):
            guard status == .active, rolesConsistent else { return nil }
            return isOwner(actor) || isAdmin(actor) || (membersCanSeePrivateLink && memberIDs.contains(actor))
                ? link : nil
        case nil: return nil
        }
    }
}

enum ProMaxChannelRosterKind: String, Equatable {
    case subscriber = "MEMBER"
    case joinRequest = "JOIN_REQUEST"
}

// Bound to a request context. No phone numbers or presence data retained here.
struct ProMaxChannelRoster: CustomStringConvertible, CustomDebugStringConvertible {
    struct Member {
        let id: Int
        let name: String?
    }
    let authority: ProMaxChannelAuthorityScope
    let kind: ProMaxChannelRosterKind
    let members: [Member]
    let requestedMarker: Int?
    let nextMarker: Int?
    var description: String { debugDescription }
    var debugDescription: String { "ProMaxChannelRoster(<redacted>)" }

    private init(authority: ProMaxChannelAuthorityScope, kind: ProMaxChannelRosterKind,
                 members: [Member], requestedMarker: Int?, nextMarker: Int?) {
        self.authority = authority
        self.kind = kind
        self.members = members
        self.requestedMarker = requestedMarker
        self.nextMarker = nextMarker
    }

    static func decode(_ response: Fields, request: ProMaxChannelRequest,
                       correlation: ProMaxChannelReplyContext, current: ProMaxChannelAuthorityScope) throws -> Self {
        try request.validate(response, correlation: correlation, current: current)
        guard request.opcode == 59 else { throw ProMaxChannelError.malformed }
        let kind: ProMaxChannelRosterKind, requestedMarker: Int?, count: Int
        switch request.action {
        case .subscribers(let marker, let limit)?: kind = .subscriber; requestedMarker = marker; count = limit
        case .joinRequests(let limit)?: kind = .joinRequest; requestedMarker = nil; count = limit
        default: throw ProMaxChannelError.malformed
        }
        if let type = response["type"], type as? String != kind.rawValue { throw ProMaxChannelError.malformed }
        guard let rows = response["members"] as? [Fields], rows.count <= count else { throw ProMaxChannelError.malformed }
        var found = Set<Int>()
        var members: [Member] = []
        for row in rows {
            try channelValidateReply(row)
            guard let contact = row["contact"] as? Fields, let id = channelPositiveID(contact["id"]),
                  found.insert(id).inserted else { throw ProMaxChannelError.malformed }
            try channelValidateReply(contact)
            let names = contact["names"] as? [Fields] ?? []
            let ordered = names.filter { $0["type"] as? String == "ONEME" } +
                          names.filter { $0["type"] as? String != "ONEME" }
            let label = ordered.compactMap { name -> String? in
                let full = ["firstName", "lastName"].compactMap { name[$0] as? String }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.joined(separator: " ")
                if !full.isEmpty { return full }
                let fallback = (name["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return fallback?.isEmpty == false ? fallback : nil
            }.first
            members.append(.init(id: id, name: label))
        }
        let marker = channelCount(response["marker"])
        if let raw = response["marker"], !(raw is NSNull), marker == nil { throw ProMaxChannelError.malformed }
        let next = marker.flatMap { $0 == requestedMarker || $0 == 0 ? nil : $0 }
        return .init(authority: current, kind: kind, members: members,
                     requestedMarker: requestedMarker, nextMarker: next)
    }
}

/// Exact authenticated history evidence, not arbitrary chosen IDs or cached
/// preview rows. Scoped to one authority revision and optional comment post.
/// Removed rows invalidate earlier IDs in this pure page collection.
struct ProMaxChannelPostEvidence {
    let authority: ProMaxChannelAuthorityScope
    let postID: Int?
    let ids: Set<Int>
    let removed: Set<Int>

    private init(authority: ProMaxChannelAuthorityScope, postID: Int?, ids: Set<Int>, removed: Set<Int>) {
        self.authority = authority; self.postID = postID; self.ids = ids; self.removed = removed
    }
    fileprivate static func checkThread(_ row: Fields, post: Int?) throws {
        if let raw = row["postId"] {
            guard let post, channelPositiveID(raw) == post else { throw ProMaxChannelError.malformed }
        }
        if let raw = (row["link"] as? Fields)?["postId"] {
            guard let post, channelPositiveID(raw) == post else { throw ProMaxChannelError.malformed }
        }
    }
    static func decode(_ response: Fields, request: ProMaxChannelRequest,
                       correlation: ProMaxChannelReplyContext, current: ProMaxChannelAuthorityScope) throws -> Self {
        try request.validate(response, correlation: correlation, current: current)
        guard request.opcode == 49, channelRegular(response), channelSent(response),
              channelNotDelayed(response) else { throw ProMaxChannelError.malformed }
        let post: Int?, count: Int
        switch request.action {
        case .postsHistory(_, let f, let b)?: post = nil; count = f + b + 1
        case .commentHistory(let id, _, let f, let b)?:
            guard let n = id.numeric else { throw ProMaxChannelError.malformed }
            post = n; count = f + b + 1
        default: throw ProMaxChannelError.malformed
        }
        try checkThread(response, post: post)
        guard let rows = response["messages"] as? [Fields], rows.count <= count else {
            throw ProMaxChannelError.malformed
        }
        var ids = Set<Int>(), removed = Set<Int>()
        for row in rows {
            try channelValidateChat(row, expectedID: current.chatID)
            try checkThread(row, post: post)
            guard channelRegular(row), let id = channelPositiveID(row["id"]) else { throw ProMaxChannelError.malformed }
            guard channelNotDelayed(row) else { throw ProMaxChannelError.malformed }
            if row["status"] as? String == "REMOVED" { removed.insert(id); continue }
            guard channelSent(row), let time = channelInteger(row["time"]),
                  (1...253_402_300_799_999).contains(time)
            else { throw ProMaxChannelError.malformed }
            if let raw = row["attaches"] {
                guard let attaches = raw as? [Fields] else { throw ProMaxChannelError.malformed }
                if attaches.contains(where: { $0["_type"] as? String == "CONTROL" }) { continue }
            }
            guard ids.insert(id).inserted else { throw ProMaxChannelError.malformed }
        }
        return .init(authority: current, postID: post, ids: ids.subtracting(removed), removed: removed)
    }
}

struct ProMaxChannelReactionSettings {
    let enabled: Bool
    let count: Int?
    let included: Bool?
    let reactionIDs: [String]?

    fileprivate static func decode(_ raw: Fields) throws -> Self {
        try channelValidateReply(raw)
        guard let enabled = channelBool(raw["isActive"]) else { throw ProMaxChannelError.malformed }
        let count = channelInteger(raw["count"])
        if let count, !(1...8).contains(count) { throw ProMaxChannelError.malformed }
        if raw["count"] != nil && count == nil { throw ProMaxChannelError.malformed }
        let included = channelBool(raw["included"])
        if raw["included"] != nil && included == nil { throw ProMaxChannelError.malformed }
        let ids = raw["reactionIds"] as? [String]
        if raw["reactionIds"] != nil && ids == nil { throw ProMaxChannelError.malformed }
        if let ids, ids.count > 512 || Set(ids).count != ids.count {
            throw ProMaxChannelError.malformed
        }
        return .init(enabled: enabled, count: count, included: included, reactionIDs: ids)
    }

    static func info(_ response: Fields, request: ProMaxChannelRequest,
                     correlation: ProMaxChannelReplyContext, current: ProMaxChannelAuthorityScope) throws -> Self {
        try request.validate(response, correlation: correlation, current: current)
        guard request.opcode == 258, case .reactionSettings? = request.action,
              let rows = response["chatReactionsSettings"] as? [Fields], rows.count == 1,
              let raw = rows.first, channelInteger(raw["chatId"]) == current.chatID else {
            throw ProMaxChannelError.malformed
        }
        return try decode(raw)
    }
}

struct ProMaxChannelCommentCount {
    let postID: ProMaxChannelMessageID
    let count: Int?

    static func decode(_ response: Fields, request: ProMaxChannelRequest,
                       correlation: ProMaxChannelReplyContext, current: ProMaxChannelAuthorityScope) throws -> [Self] {
        try request.validate(response, correlation: correlation, current: current)
        guard request.opcode == 91, case .commentCounts(let requested)? = request.action,
              let rows = response["commentsInfoUpdates"] as? [Fields], rows.count <= requested.count
        else { throw ProMaxChannelError.malformed }
        let expected = Set(requested)
        var seen = Set<ProMaxChannelMessageID>()
        return try rows.map { row in
            try channelValidateChat(row, expectedID: current.chatID)
            guard let id = ProMaxChannelMessageID.decode(row["postId"]), expected.contains(id),
                  seen.insert(id).inserted, let info = row["commentsInfo"] as? Fields else {
                throw ProMaxChannelError.malformed
            }
            try channelValidateChat(info, expectedID: current.chatID)
            if let echo = info["postId"], channelPositiveID(echo) != id.numeric { throw ProMaxChannelError.malformed }
            let raw = info["totalCount"]
            let count = channelCount(raw)
            if let raw, !(raw is NSNull), count == nil { throw ProMaxChannelError.malformed }
            return .init(postID: id, count: count)
        }
    }
}

// Request descriptions are deliberately redacted: invite links, media tokens,
// and message text may be sensitive.
enum ProMaxChannelMutationReceipt: Equatable {
    case requiresRefresh
    case echoedChange
    case deleted(Set<Int>)
    case sent(id: Int)
    case scheduled(time: Int)
}
struct ProMaxChannelRequest: CustomStringConvertible, CustomDebugStringConvertible {
    let id = UUID()
    let opcode: Int
    let body: Fields
    let isMutation: Bool
    let session: ProMaxChannelSessionScope
    let authority: ProMaxChannelAuthorityScope?
    fileprivate let action: ProMaxChannelAction?
    fileprivate let previousLink: String?
    var channelID: Int? { authority?.chatID }
    var description: String { debugDescription }
    var debugDescription: String { "ProMaxChannelRequest(opcode: \(opcode), payload: <redacted>)" }

    /// The future session must repeat this exact check at queued wire admission.
    func requireCurrent(session current: ProMaxChannelSessionScope,
                        authority currentAuthority: ProMaxChannelAuthorityScope?) throws {
        guard session == current, authority == currentAuthority,
              authority == nil || authority?.session == current else { throw ProMaxChannelError.stale }
    }

    fileprivate func validate(_ response: Fields, correlation: ProMaxChannelReplyContext,
                              session current: ProMaxChannelSessionScope,
                              authority currentAuthority: ProMaxChannelAuthorityScope?) throws {
        try requireCurrent(session: current, authority: currentAuthority)
        guard correlation.requestID == id, correlation.session == session, correlation.authority == authority,
              (1...65535).contains(correlation.expectedSequence),
              correlation.receivedSequence == correlation.expectedSequence,
              correlation.receivedOpcode == opcode, correlation.receivedCommand == 1 else {
            throw ProMaxChannelError.stale
        }
        try channelValidateReply(response)
        if let channelID { try channelValidateChat(response, expectedID: channelID) }
        if let row = response["message"] as? Fields {
            try channelValidateReply(row)
            if let channelID { try channelValidateChat(row, expectedID: channelID) }
        }
    }
    fileprivate func validate(_ response: Fields, correlation: ProMaxChannelReplyContext,
                              current: ProMaxChannelAuthorityScope) throws {
        try validate(response, correlation: correlation, session: current.session, authority: current)
    }

    /// Exact native-compatible send ACK. Optional chat/CID/sender/thread echoes
    /// must agree; a scheduled receipt may contain only exact delayed time.
    private func sent(_ response: Fields, current: ProMaxChannelAuthorityScope,
                      cid: Int, scheduled: Int?, post: Int?) throws -> ProMaxChannelMutationReceipt {
        let row: Fields
        if let raw = response["message"] {
            guard let wrapped = raw as? Fields else { throw ProMaxChannelError.malformed }
            row = wrapped
        } else { row = response }
        for item in [response, row] {
            try channelValidateChat(item, expectedID: current.chatID)
            try ProMaxChannelPostEvidence.checkThread(item, post: post)
            guard channelRegular(item), channelSent(item) else { throw ProMaxChannelError.malformed }
            if let echo = item["cid"], channelInteger(echo) != cid { throw ProMaxChannelError.malformed }
            if let echo = item["sender"], channelInteger(echo) != current.session.accountID {
                throw ProMaxChannelError.malformed
            }
            if let raw = item["delayedAttributes"], !(raw is NSNull) {
                guard let scheduled, let attrs = raw as? Fields,
                      channelInteger(attrs["timeToFire"]) == scheduled else { throw ProMaxChannelError.malformed }
            }
        }
        if let scheduled {
            guard let attrs = row["delayedAttributes"] as? Fields,
                  channelInteger(attrs["timeToFire"]) == scheduled else { throw ProMaxChannelError.malformed }
            if let id = row["id"], channelPositiveID(id) == nil { throw ProMaxChannelError.malformed }
            return .scheduled(time: scheduled)
        }
        guard channelInteger(row["sender"]) == current.session.accountID,
              let id = channelPositiveID(row["id"]), let time = channelInteger(row["time"]),
              (1...253_402_300_799_999).contains(time) else { throw ProMaxChannelError.malformed }
        return .sent(id: id)
    }

    /// An empty/partial success is not confirmation. Refresh the actual state;
    /// never replay an ambiguous write. No reply mints fresh channel authority.
    func mutationReceipt(_ response: Fields, correlation: ProMaxChannelReplyContext,
                         current: ProMaxChannelAuthorityScope) throws -> ProMaxChannelMutationReceipt {
        try validate(response, correlation: correlation, current: current)
        guard isMutation, let action else { throw ProMaxChannelError.malformed }
        switch action {
        case .publish(_, let cid, _, let schedule):
            return try sent(response, current: current, cid: cid, scheduled: schedule, post: nil)
        case .sendComment(let post, _, let cid, _, _):
            guard let id = post.numeric else { throw ProMaxChannelError.malformed }
            return try sent(response, current: current, cid: cid, scheduled: nil, post: id)
        case .deletePosts(let ids):
            guard channelRegular(response) else { throw ProMaxChannelError.malformed }
            // The documented deletion ACK confirms explicit IDs; no positive
            // status vocabulary is established for op66. A status-bearing ACK
            // needs authoritative refresh even when the IDs match.
            let status = response["status"]
            if let status, !(status is String) { throw ProMaxChannelError.malformed }
            guard let raw = response["messageIds"] else { return .requiresRefresh }
            guard let items = raw as? [Any], items.count <= ids.count else { throw ProMaxChannelError.malformed }
            let expected = Set(ids.compactMap(\.numeric))
            var confirmed = Set<Int>()
            for item in items {
                guard let id = channelPositiveID(item), expected.contains(id), confirmed.insert(id).inserted
                else { throw ProMaxChannelError.malformed }
            }
            return status != nil || confirmed.isEmpty ? .requiresRefresh : .deleted(confirmed)
        case .editPost, .photoUploadURL, .setPhoto:
            // No proven exact edit-row/returned icon equality. Op80 allocates
            // an upload; it doesn't commit a photo. Refresh, don't claim success.
            return .requiresRefresh
        case .disableReactions, .configureReactions:
            guard let raw = response["chatReactionsSettings"] else { return .requiresRefresh }
            guard let fields = raw as? Fields else { throw ProMaxChannelError.malformed }
            try channelValidateChat(fields, expectedID: current.chatID)
            let settings = try ProMaxChannelReactionSettings.decode(fields)
            switch action {
            case .disableReactions:
                guard !settings.enabled else { throw ProMaxChannelError.malformed }
            case .configureReactions(let count, let forbidden):
                guard settings.enabled else { throw ProMaxChannelError.malformed }
                guard let actual = settings.count, let included = settings.included,
                      let ids = settings.reactionIDs else { return .requiresRefresh }
                guard actual == count, !included, Set(ids) == Set(forbidden)
                else { throw ProMaxChannelError.malformed }
            default: throw ProMaxChannelError.malformed
            }
            return .echoedChange
        default: break
        }
        guard let updated = try ProMaxChannelSnapshot.mutation(response, expectedID: current.chatID)
        else { return .requiresRefresh }
        switch action {
        case .updateInfo(let title, let description):
            guard let t = updated.title, let d = updated.description else { return .requiresRefresh }
            guard t == title.trimmingCharacters(in: .whitespacesAndNewlines), d == description
            else { throw ProMaxChannelError.malformed }
        case .setComments(let value):
            guard let actual = updated.commentsEnabled else { return .requiresRefresh }
            guard actual == value else { throw ProMaxChannelError.malformed }
        case .setJoinRequests(let value):
            guard let actual = updated.joinRequestsEnabled else { return .requiresRefresh }
            guard actual == value else { throw ProMaxChannelError.malformed }
        case .revokePrivateLink:
            guard updated.access == .privateChannel, let prior = previousLink,
                  let link = updated.link else { return .requiresRefresh }
            guard prior != link else { throw ProMaxChannelError.malformed }
        case .addSubscribers(let ids, _), .approveRequests(let ids, _):
            guard updated.status == .active, Set(ids).isSubset(of: updated.memberIDs)
            else { return .requiresRefresh }
        case .removeSubscriber, .declineRequests, .removeAdmin:
            // Absence from a partial map cannot prove deletion/demotion.
            return .requiresRefresh
        case .setAdmin(let id, let rights):
            guard updated.status == .active, updated.rolesConsistent,
                  updated.adminIDs.contains(id), let actual = updated.adminPermissions?[id]
            else { return .requiresRefresh }
            guard actual == ProMaxChannelRight.bits(rights) else { throw ProMaxChannelError.malformed }
        case .transferOwner(let id):
            guard let owner = updated.ownerID else { return .requiresRefresh }
            guard owner == id, updated.status == .active else { throw ProMaxChannelError.malformed }
        case .pinPost(let message, _):
            if let message {
                guard let pinned = updated.pinnedPostID else { return .requiresRefresh }
                guard pinned == message.numeric else { throw ProMaxChannelError.malformed }
            } else {
                guard let raw = (response["chat"] as? Fields)?["pinnedMessage"] else { return .requiresRefresh }
                guard raw is NSNull else { throw ProMaxChannelError.malformed }
            }
        case .leave:
            guard (response["chat"] as? Fields)?["status"] as? String == "LEFT" else { return .requiresRefresh }
        default: throw ProMaxChannelError.malformed
        }
        return .echoedChange
    }

    /// Public Komet Flutter per-post counters, readOnly:true; not general analytics.
    func views(_ response: Fields, correlation: ProMaxChannelReplyContext,
               current: ProMaxChannelAuthorityScope) throws -> [Int: Int] {
        try validate(response, correlation: correlation, current: current)
        guard opcode == 74, case .postViews(let ids)? = action, channelBool(body["readOnly"]) == true,
              let rows = response["stats"] as? Fields, rows.count <= ids.count else { throw ProMaxChannelError.malformed }
        let expected = Set(ids.compactMap(\.numeric))
        var seen = Set<Int>(), values: [Int: Int] = [:]
        for (key, raw) in rows {
            guard let id = channelPositiveID(key), expected.contains(id), seen.insert(id).inserted,
                  let stat = raw as? Fields else { throw ProMaxChannelError.malformed }
            try channelValidateChat(stat, expectedID: current.chatID)
            if let raw = stat["views"] {
                guard let count = channelInteger(raw), count >= 0 else { throw ProMaxChannelError.malformed }
                values[id] = count
            }
        }
        return values
    }
}
enum ProMaxChannelRequests {
    // Published control message, not guessed opcode 63. Native Komet's SDK
    // creates a channel without invitations; add followers separately.
    static func create(title: String, session: ProMaxChannelSessionScope, clientID: Int,
                       notify: Bool = true, confirmed: Bool = false) throws -> ProMaxChannelRequest {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 64 * 1024, clientID > 0 else {
            throw ProMaxChannelError.malformed
        }
        guard confirmed else { throw ProMaxChannelError.confirmationRequired }
        let control: Fields = ["_type": "CONTROL", "event": "new", "chatType": "CHANNEL",
                               "title": clean, "userIds": [Int]()]
        return .init(opcode: 64, body: ["message": ["cid": clientID, "attaches": [control]] as Fields, "notify": notify],
                     isMutation: true, session: session, authority: nil, action: nil, previousLink: nil)
    }

    static func info(authority: ProMaxChannelAuthorityScope) -> ProMaxChannelRequest {
        .init(opcode: 48, body: ["chatIds": [authority.chatID]], isMutation: false,
              session: authority.session, authority: authority, action: nil, previousLink: nil)
    }
}
enum ProMaxChannelAction {
    case updateInfo(title: String, description: String)
    case photoUploadURL
    case setPhoto(token: String)
    case subscribers(marker: Int, count: Int)
    case joinRequests(count: Int)
    case addSubscribers(ids: [Int], showHistory: Bool)
    case removeSubscriber(id: Int)
    case approveRequests(ids: [Int], showHistory: Bool)
    case declineRequests(ids: [Int])
    case setAdmin(id: Int, rights: Set<ProMaxChannelRight>)
    case removeAdmin(id: Int)
    case transferOwner(id: Int)
    case revokePrivateLink
    case setComments(Bool)
    case setJoinRequests(Bool)
    case reactionSettings
    case disableReactions
    case configureReactions(count: Int, forbidden: [String])
    case postsHistory(from: Int, forward: Int, backward: Int)
    case publish(text: String, clientID: Int, notify: Bool, scheduledTime: Int?)
    case editPost(id: ProMaxChannelMessageID, text: String)
    case deletePosts(ids: [ProMaxChannelMessageID])
    case pinPost(id: ProMaxChannelMessageID?, notify: Bool)
    case postViews(posts: [ProMaxChannelMessageID])
    case commentCounts(posts: [ProMaxChannelMessageID])
    case commentHistory(post: ProMaxChannelMessageID, from: Int, forward: Int, backward: Int)
    case sendComment(post: ProMaxChannelMessageID, text: String, clientID: Int,
                     notify: Bool, replyTo: ProMaxChannelMessageID?)
    case leave
}

// Construct only after a fresh server snapshot for this actor. Client-side
// checks are conservative UI protection, never a substitute for server ACLs.
struct ProMaxChannelPlanner {
    let snapshot: ProMaxChannelSnapshot
    let rosters: [ProMaxChannelRoster]
    let evidence: [ProMaxChannelPostEvidence]
    private var actorID: Int { snapshot.authority?.session.accountID ?? 0 }

    init(snapshot: ProMaxChannelSnapshot, rosters: [ProMaxChannelRoster] = [],
         evidence: [ProMaxChannelPostEvidence] = []) {
        self.snapshot = snapshot
        self.rosters = rosters.filter { $0.authority == snapshot.authority }
        self.evidence = evidence.filter { $0.authority == snapshot.authority }
    }

    private var posts: Set<Int> {
        let pages = evidence.filter { $0.postID == nil }
        return Set(pages.flatMap(\.ids)).subtracting(pages.flatMap(\.removed))
    }
    private func comments(for post: Int) -> Set<Int> {
        let pages = evidence.filter { $0.postID == post }
        return Set(pages.flatMap(\.ids)).subtracting(pages.flatMap(\.removed))
    }
    private func knownPost(_ id: ProMaxChannelMessageID) throws -> Int {
        guard let n = id.numeric else { throw ProMaxChannelError.malformed }
        guard posts.contains(n) else { throw ProMaxChannelError.denied }
        return n
    }
    private func knownPosts(_ values: [ProMaxChannelMessageID], limit: Int) throws -> [Int] {
        guard !values.isEmpty, values.count <= limit, Set(values).count == values.count
        else { throw ProMaxChannelError.malformed }
        return try values.map(knownPost)
    }

    private var subscribers: Set<Int> {
        snapshot.memberIDs.union(rosters.filter { $0.kind == .subscriber }.flatMap { $0.members.map(\.id) })
    }

    private var pending: Set<Int> {
        Set(rosters.filter { $0.kind == .joinRequest }.flatMap { $0.members.map(\.id) })
    }

    private var admin: Bool {
        snapshot.status == .active && snapshot.rolesConsistent &&
            (snapshot.isOwner(actorID) || snapshot.isAdmin(actorID))
    }
    private var member: Bool {
        snapshot.status == .active && snapshot.rolesConsistent &&
            (snapshot.isKnownMember(actorID) || subscribers.contains(actorID))
    }
    private func require(_ right: ProMaxChannelRight) throws {
        guard let current = snapshot.authority, snapshot.has(right, current: current)
        else { throw ProMaxChannelError.denied }
    }

    private func confirm(_ confirmed: Bool) throws {
        guard confirmed else { throw ProMaxChannelError.confirmationRequired }
    }

    private func validateTargets(_ ids: [Int]) throws {
        guard let owner = snapshot.ownerID else { throw ProMaxChannelError.denied }
        guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count,
              ids.allSatisfy({ $0 > 0 && $0 != actorID && $0 != owner }) else {
            throw ProMaxChannelError.malformed
        }
    }

    private func targetAdminMayChange(_ id: Int, existing: Bool) throws {
        try require(.manageAdmins)
        try validateTargets([id])
        guard snapshot.ownerID != nil, let admins = snapshot.adminPermissions else { throw ProMaxChannelError.denied }
        if snapshot.adminIDs.contains(id) {
            guard let current = admins[id] else { throw ProMaxChannelError.denied }
            // Do not overwrite or strip unknown/partial rights on an admin.
            let complete = ProMaxChannelRight.allCases.filter { current & $0.rawValue == $0.rawValue }
                .reduce(0) { $0 | $1.rawValue }
            guard current == complete, snapshot.isOwner(actorID) ||
                    (current & ~(admins[actorID] ?? 0)) == 0 else { throw ProMaxChannelError.denied }
        } else {
            guard !existing, subscribers.contains(id) else { throw ProMaxChannelError.denied }
        }
    }

    private func commentAccess(write: Bool) throws {
        guard actorID > 0, snapshot.commentsEnabled == true,
              (write ? member : (member || snapshot.access == .publicChannel)) else { throw ProMaxChannelError.denied }
    }

    private func bodyText(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 64 * 1024 else { throw ProMaxChannelError.malformed }
    }

    private func message(text: String, clientID: Int) throws -> Fields {
        try bodyText(text)
        guard clientID < 0 else { throw ProMaxChannelError.malformed }
        return ["text": text, "cid": clientID, "elements": [Any](), "attaches": [Any]()]
    }

    // Requires explicit confirmation for publishing, inviting, revoking links,
    // admin changes, removal, moderation and other consequential mutations.
    // The bool is not transmitted; the future UI must solicit it per operation.
    func make(_ action: ProMaxChannelAction, current: ProMaxChannelAuthorityScope,
              confirmed: Bool = false,
              nowMillis: Int = Int(Date().timeIntervalSince1970 * 1000)) throws -> ProMaxChannelRequest {
        guard snapshot.authority == current else { throw ProMaxChannelError.stale }
        func packet(_ opcode: Int, _ fields: Fields = [:], mutation: Bool = true,
                    addChatID: Bool = true) -> ProMaxChannelRequest {
            var payload = fields
            if addChatID { payload["chatId"] = snapshot.chatID }
            let previous: String?
            if case .revokePrivateLink = action { previous = snapshot.visibleInviteLink(current: current) }
            else { previous = nil }
            return .init(opcode: opcode, body: payload, isMutation: mutation, session: current.session,
                         authority: current, action: action, previousLink: previous)
        }
        switch action {
        case .updateInfo(let title, let description):
            try require(.editInfo); try bodyText(title); try confirm(confirmed)
            guard snapshot.title != nil, snapshot.description != nil else { throw ProMaxChannelError.denied }
            guard description.utf8.count <= 64 * 1024 else { throw ProMaxChannelError.limit }
            return packet(55, ["theme": title.trimmingCharacters(in: .whitespacesAndNewlines),
                               "description": description])
        case .photoUploadURL:
            try require(.editInfo); try confirm(confirmed)
            return packet(80, ["count": 1], mutation: true, addChatID: false)
        case .setPhoto(let token):
            // Only a future verified same-scope upload may supply this token;
            // current native outgoing upload origins aren't verified.
            try require(.editInfo); try confirm(confirmed)
            guard !token.isEmpty, token.utf8.count <= 16 * 1024 else { throw ProMaxChannelError.malformed }
            return packet(55, ["photoToken": token])
        case .subscribers(let marker, let count):
            guard admin else { throw ProMaxChannelError.denied }
            guard marker >= 0, (1...100).contains(count) else { throw ProMaxChannelError.limit }
            if marker != 0 {
                guard rosters.contains(where: { $0.kind == .subscriber && $0.nextMarker == marker }),
                      !rosters.contains(where: { $0.kind == .subscriber && $0.requestedMarker == marker })
                else { throw ProMaxChannelError.denied }
            }
            return packet(59, ["type": "MEMBER", "marker": marker, "count": count], mutation: false)
        case .joinRequests(let count):
            try require(.manageFollowers)
            guard (1...100).contains(count) else { throw ProMaxChannelError.limit }
            return packet(59, ["type": "JOIN_REQUEST", "count": count], mutation: false)
        case .addSubscribers(let ids, let showHistory):
            try require(.manageFollowers); try validateTargets(ids)
            guard ids.allSatisfy({ !subscribers.contains($0) && !snapshot.adminIDs.contains($0) })
            else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": ids, "showHistory": showHistory, "operation": "add"])
        case .removeSubscriber(let id):
            try require(.manageFollowers); try validateTargets([id])
            guard snapshot.ownerID != nil, snapshot.adminPermissions != nil,
                  !snapshot.adminIDs.contains(id), subscribers.contains(id) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": [id], "operation": "remove", "cleanMsgPeriod": 0])
        case .approveRequests(let ids, let showHistory):
            try require(.manageFollowers); try validateTargets(ids)
            guard Set(ids).isSubset(of: pending),
                  ids.allSatisfy({ !subscribers.contains($0) && !snapshot.adminIDs.contains($0) })
            else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": ids, "type": "JOIN_REQUEST", "operation": "add", "showHistory": showHistory])
        case .declineRequests(let ids):
            try require(.manageFollowers); try validateTargets(ids)
            guard Set(ids).isSubset(of: pending),
                  ids.allSatisfy({ !subscribers.contains($0) && !snapshot.adminIDs.contains($0) })
            else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": ids, "type": "JOIN_REQUEST", "operation": "remove"])
        case .setAdmin(let id, let rights):
            try targetAdminMayChange(id, existing: false)
            guard !rights.isEmpty, rights.allSatisfy({ snapshot.has($0, current: current) }) else {
                throw ProMaxChannelError.denied
            }
            try confirm(confirmed)
            return packet(77, ["userIds": [id], "type": "ADMIN", "operation": "add",
                               "permissions": ProMaxChannelRight.bits(rights)])
        case .removeAdmin(let id):
            try targetAdminMayChange(id, existing: true); try confirm(confirmed)
            return packet(77, ["userIds": [id], "type": "ADMIN", "operation": "remove"])
        case .transferOwner(let id):
            guard snapshot.status == .active, snapshot.rolesConsistent,
                  snapshot.isOwner(actorID), snapshot.isAdmin(id), snapshot.adminPermissions?[id] != nil,
                  subscribers.contains(id) else { throw ProMaxChannelError.denied }
            try validateTargets([id]); try confirm(confirmed)
            return packet(55, ["changeOwnerId": id])
        case .revokePrivateLink:
            try require(.manageFollowers)
            guard snapshot.access == .privateChannel,
                  snapshot.visibleInviteLink(current: current) != nil else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(55, ["revokePrivateLink": true])
        case .setComments(let enabled):
            try require(.editInfo); try confirm(confirmed)
            guard snapshot.commentsEnabled != nil else { throw ProMaxChannelError.denied }
            return packet(55, ["options": ["COMMENTS": enabled]])
        case .setJoinRequests(let enabled):
            try require(.manageFollowers); try confirm(confirmed)
            guard snapshot.joinRequestsEnabled != nil else { throw ProMaxChannelError.denied }
            return packet(55, ["options": ["JOIN_REQUEST": enabled]])
        case .reactionSettings:
            guard admin else { throw ProMaxChannelError.denied }
            return packet(258, ["chatIds": [snapshot.chatID]], mutation: false, addChatID: false)
        case .disableReactions:
            try require(.editInfo); try confirm(confirmed)
            return packet(257, ["value": false])
        case .configureReactions(let count, let forbidden):
            try require(.editInfo); try confirm(confirmed)
            guard (1...8).contains(count), forbidden.count <= 512,
                  Set(forbidden).count == forbidden.count,
                  forbidden.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else {
                throw ProMaxChannelError.malformed
            }
            return packet(257, ["value": true, "count": count, "reactionIds": forbidden, "included": false])
        case .postsHistory(let from, let forward, let backward):
            guard member || snapshot.access == .publicChannel else { throw ProMaxChannelError.denied }
            guard from >= 0, (0...100).contains(forward), (0...100).contains(backward),
                  forward + backward > 0 else { throw ProMaxChannelError.malformed }
            return packet(49, ["from": from, "forward": forward, "backward": backward, "getMessages": true], mutation: false)
        case .publish(let text, let clientID, let notify, let scheduledTime):
            try require(.createPosts); try confirm(confirmed)
            var content = try message(text: text, clientID: clientID)
            if let scheduledTime {
                guard scheduledTime > nowMillis, scheduledTime <= 253_402_300_799_999 else { throw ProMaxChannelError.malformed }
                content["delayedAttributes"] = ["timeToFire": scheduledTime, "notifySender": true] as Fields
            }
            return packet(64, ["message": content, "notify": notify])
        case .editPost(let id, let text):
            try require(.editPosts); try bodyText(text); try confirm(confirmed)
            return packet(67, ["messageId": try knownPost(id), "text": text, "elements": [Any]()])
        case .deletePosts(let ids):
            try require(.deletePosts); try confirm(confirmed)
            return packet(66, ["messageIds": try knownPosts(ids, limit: 100), "forMe": false, "itemType": "REGULAR"])
        case .pinPost(let id, let notify):
            try require(.pinPosts); try confirm(confirmed)
            let value: Int
            if let id { value = try knownPost(id) }
            else {
                guard let pinned = snapshot.pinnedPostID, posts.contains(pinned) else { throw ProMaxChannelError.denied }
                value = 0
            }
            return packet(55, ["pinMessageId": value, "notifyPin": notify])
        case .postViews(let ids):
            guard member || snapshot.access == .publicChannel else { throw ProMaxChannelError.denied }
            return packet(74, ["messageIds": try knownPosts(ids, limit: 100), "readOnly": true], mutation: false)
        case .commentCounts(let ids):
            try commentAccess(write: false)
            return packet(91, ["postIds": try knownPosts(ids, limit: 50)], mutation: false)
        case .commentHistory(let post, let from, let forward, let backward):
            try commentAccess(write: false)
            guard from >= 0, (0...100).contains(forward), (0...100).contains(backward),
                  forward + backward > 0 else { throw ProMaxChannelError.malformed }
            return packet(49, ["postId": try knownPost(post), "from": from, "forward": forward,
                               "backward": backward, "getMessages": true], mutation: false)
        case .sendComment(let post, let text, let clientID, let notify, let reply):
            try commentAccess(write: true); try confirm(confirmed)
            let postID = try knownPost(post)
            var content = try message(text: text, clientID: clientID)
            if let reply {
                guard let numeric = reply.numeric, comments(for: postID).contains(numeric)
                else { throw ProMaxChannelError.denied }
                content["link"] = ["type": "REPLY", "chatId": snapshot.chatID, "postId": postID,
                                   "messageId": numeric] as Fields
            }
            return packet(64, ["postId": postID, "message": content, "notify": notify])
        case .leave:
            guard member, snapshot.ownerID != nil, !snapshot.isOwner(actorID) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(58)
        }
    }
}
