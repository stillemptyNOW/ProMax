import Foundation
import CoreFoundation

// Offline channel administration wire contract for ProMax. Shapes are based on
// the existing backend/modules/chats.dart, chat_admin.dart, messages.dart,
// comments.dart and models/admin_rights.dart. A future session adapter must
// refresh authority from the server and honor its response/error. This file
// never sends a request and does not invent public-channel or analytics APIs.

enum ProMaxChannelError: Error, Equatable {
    case malformed
    case denied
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

private func channelInteger(_ value: Any?) -> Int? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: n.objCType)) else { return nil }
    return Int(n.stringValue)
}

private func channelValidateReply(_ reply: Fields) throws {
    // The session must still verify packet command/opcode/sequence; never
    // consider a payload explicitly marked with an error to be a success.
    if let error = reply["error"], !(error is NSNull) { throw ProMaxChannelError.denied }
}

private func channelBool(_ value: Any?) -> Bool? {
    guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
}

private func channelID(_ text: String) -> Int? {
    guard let id = Int(text), id > 0 else { return nil }
    return id
}

enum ProMaxChannelMessageID: Hashable {
    case number(Int)
    case text(String)

    static func decode(_ raw: Any?) -> Self? {
        if let n = channelInteger(raw), n != 0 { return .number(n) }
        if let s = raw as? String, !s.isEmpty, s.utf8.count <= 512 {
            if let n = Int(s) { return n != 0 ? .number(n) : nil }
            return .text(s)
        }
        return nil
    }

    var wire: Any {
        switch self {
        case .number(let n): return n
        case .text(let s): return s
        }
    }

    var valid: Bool {
        switch self {
        case .number(let n): return n != 0
        case .text(let s): return !s.isEmpty && s.utf8.count <= 512 && Int(s) == nil
        }
    }

    // Legacy edit/delete/pin use numeric message IDs, unlike comment post IDs.
    var numeric: Int? {
        if case .number(let n) = self, n != 0 { return n }
        return nil
    }
}

struct ProMaxChannelSnapshot: CustomDebugStringConvertible {
    let chatID: Int
    let title: String?
    let description: String?
    let access: ProMaxChannelAccess?
    let ownerID: Int?
    let adminPermissions: [Int: Int]? // absent ≠ known empty
    let memberIDs: Set<Int>
    let participantsCount: Int?
    let pendingRequestsCount: Int?
    let commentsEnabled: Bool?
    let joinRequestsEnabled: Bool?
    private let membersCanSeePrivateLink: Bool
    private let link: String?
    var debugDescription: String { "ProMaxChannelSnapshot(<redacted>)" }

    static func decode(_ raw: Fields) throws -> Self {
        guard raw["type"] as? String == "CHANNEL", let id = channelInteger(raw["id"]), id != 0 else {
            throw ProMaxChannelError.malformed
        }
        let owner: Int?
        if let value = raw["owner"], !(value is NSNull) {
            guard let n = channelInteger(value), n >= 0 else { throw ProMaxChannelError.malformed }
            owner = n == 0 ? nil : n
        } else { owner = nil }

        var admins: [Int: Int]?
        if let value = raw["adminParticipants"], !(value is NSNull) {
            guard let map = value as? Fields else { throw ProMaxChannelError.malformed }
            var entries: [Int: Int] = [:]
            for (key, entryRaw) in map {
                guard let user = channelID(key), entries[user] == nil,
                      let entry = entryRaw as? Fields else { throw ProMaxChannelError.malformed }
                if let p = entry["permissions"] {
                    guard let bits = channelInteger(p), bits >= 0 else { throw ProMaxChannelError.malformed }
                    entries[user] = bits
                } else { entries[user] = 0 } // Admin role known; no rights granted by omission.
            }
            admins = entries
        }
        var members = Set<Int>()
        if let value = raw["participants"], !(value is NSNull) {
            guard let map = value as? Fields else { throw ProMaxChannelError.malformed }
            for key in map.keys {
                guard let user = channelID(key) else { throw ProMaxChannelError.malformed }
                members.insert(user)
            }
        }
        let options: Fields
        if let rawOptions = raw["options"], !(rawOptions is NSNull) {
            guard let map = rawOptions as? Fields else { throw ProMaxChannelError.malformed }
            options = map
        } else { options = [:] }
        let access = (raw["access"] as? String).flatMap(ProMaxChannelAccess.init(rawValue:))
        let count = channelInteger(raw["participantsCount"]).flatMap { $0 >= 0 ? $0 : nil }
        let pending = channelInteger(raw["pendingJoinRequestsCount"]).flatMap { $0 >= 0 ? $0 : nil }
        return .init(chatID: id, title: raw["title"] as? String, description: raw["description"] as? String,
                     access: access, ownerID: owner, adminPermissions: admins, memberIDs: members,
                     participantsCount: count, pendingRequestsCount: pending,
                     commentsEnabled: channelBool(options["COMMENTS"]),
                     joinRequestsEnabled: channelBool(options["JOIN_REQUEST"]),
                     membersCanSeePrivateLink: channelBool(options["MEMBERS_CAN_SEE_PRIVATE_LINK"]) == true,
                     link: (raw["link"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    static func info(_ response: Fields, expectedID: Int) throws -> Self {
        try channelValidateReply(response)
        guard let chats = response["chats"] as? [Fields] else { throw ProMaxChannelError.malformed }
        let matching = chats.filter { channelInteger($0["id"]) == expectedID }
        guard matching.count == 1, let info = matching.first else { throw ProMaxChannelError.malformed }
        return try decode(info)
    }

    static func created(_ response: Fields) throws -> Self {
        try channelValidateReply(response)
        guard let chat = response["chat"] as? Fields else { throw ProMaxChannelError.malformed }
        return try decode(chat)
    }

    // A successful update may omit a chat. Never fabricate a new local state.
    static func mutation(_ response: Fields, expectedID: Int) throws -> Self? {
        try channelValidateReply(response)
        guard let raw = response["chat"] else { return nil }
        guard let info = raw as? Fields else { throw ProMaxChannelError.malformed }
        let result = try decode(info)
        guard result.chatID == expectedID else { throw ProMaxChannelError.malformed }
        return result
    }

    func isOwner(_ actor: Int) -> Bool { actor > 0 && ownerID == actor }
    func isAdmin(_ actor: Int) -> Bool { actor > 0 && adminPermissions?[actor] != nil }
    func isKnownMember(_ actor: Int) -> Bool {
        actor > 0 && (memberIDs.contains(actor) || isOwner(actor) || isAdmin(actor))
    }

    func has(_ right: ProMaxChannelRight, actor: Int) -> Bool {
        if isOwner(actor) { return true }
        guard let bits = adminPermissions?[actor], actor > 0 else { return false }
        return bits & right.rawValue == right.rawValue
    }

    // Do not leak a private link to a nonmember or when access is unknown.
    // The future UI must additionally validate destination/URL before opening.
    func visibleInviteLink(to actor: Int) -> String? {
        guard actor > 0 else { return nil }
        switch access {
        case .some(.publicChannel): return link
        case .some(.privateChannel):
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
struct ProMaxChannelRoster: CustomDebugStringConvertible {
    struct Member {
        let id: Int
        let name: String?
    }
    let chatID: Int
    let kind: ProMaxChannelRosterKind
    let members: [Member]
    let nextMarker: Int?
    var debugDescription: String { "ProMaxChannelRoster(<redacted>)" }

    static func decode(_ response: Fields, chatID: Int, kind: ProMaxChannelRosterKind) throws -> Self {
        try channelValidateReply(response)
        guard chatID != 0, let rows = response["members"] as? [Fields] else { throw ProMaxChannelError.malformed }
        var found = Set<Int>()
        var members: [Member] = []
        for row in rows {
            guard let contact = row["contact"] as? Fields, let id = channelInteger(contact["id"]),
                  id > 0, found.insert(id).inserted else { throw ProMaxChannelError.malformed }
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
        let marker = channelInteger(response["marker"])
        if response["marker"] != nil && marker == nil { throw ProMaxChannelError.malformed }
        return .init(chatID: chatID, kind: kind, members: members, nextMarker: marker)
    }
}

struct ProMaxChannelReactionSettings {
    let enabled: Bool
    let count: Int?
    let included: Bool?
    let reactionIDs: [String]?

    static func decode(_ raw: Fields) throws -> Self {
        guard let enabled = channelBool(raw["isActive"]) else { throw ProMaxChannelError.malformed }
        let count = channelInteger(raw["count"])
        if let count, !(1...8).contains(count) { throw ProMaxChannelError.malformed }
        if raw["count"] != nil && count == nil { throw ProMaxChannelError.malformed }
        let included = channelBool(raw["included"])
        if raw["included"] != nil && included == nil { throw ProMaxChannelError.malformed }
        let ids = raw["reactionIds"] as? [String]
        if raw["reactionIds"] != nil && ids == nil { throw ProMaxChannelError.malformed }
        return .init(enabled: enabled, count: count, included: included, reactionIDs: ids)
    }

    static func info(_ response: Fields, chatID: Int) throws -> Self {
        try channelValidateReply(response)
        guard let rows = response["chatReactionsSettings"] as? [Fields] else { throw ProMaxChannelError.malformed }
        let matching = rows.filter { channelInteger($0["chatId"]) == chatID }
        guard matching.count == 1, let raw = matching.first else { throw ProMaxChannelError.malformed }
        return try decode(raw)
    }
}

struct ProMaxChannelCommentCount {
    let postID: ProMaxChannelMessageID
    let count: Int?

    static func decode(_ response: Fields, expected: Set<ProMaxChannelMessageID>) throws -> [Self] {
        try channelValidateReply(response)
        guard let rows = response["commentsInfoUpdates"] as? [Fields] else { throw ProMaxChannelError.malformed }
        var seen = Set<ProMaxChannelMessageID>()
        return try rows.map { row in
            guard let id = ProMaxChannelMessageID.decode(row["postId"]), expected.contains(id),
                  seen.insert(id).inserted, let info = row["commentsInfo"] as? Fields else {
                throw ProMaxChannelError.malformed
            }
            let raw = info["totalCount"]
            let count = channelInteger(raw) ?? (raw as? String).flatMap { Int($0) }
            guard count.map({ $0 >= 0 }) ?? (raw == nil) else { throw ProMaxChannelError.malformed }
            return .init(postID: id, count: count)
        }
    }
}

// Request descriptions are deliberately redacted: invite links, media tokens,
// and message text may be sensitive.
struct ProMaxChannelRequest: CustomDebugStringConvertible {
    let opcode: Int
    let body: Fields
    let isMutation: Bool
    let channelID: Int?
    var debugDescription: String { "ProMaxChannelRequest(opcode: \(opcode), payload: <redacted>)" }

    // On successful publication a real server message receipt is mandatory.
    static func sentMessageID(_ response: Fields) throws -> ProMaxChannelMessageID {
        try channelValidateReply(response)
        guard let message = response["message"] as? Fields,
              let id = ProMaxChannelMessageID.decode(message["id"]) else { throw ProMaxChannelError.malformed }
        return id
    }
}

enum ProMaxChannelRequests {
    private static func packet(_ op: Int, _ fields: Fields, mutation: Bool,
                               chatID: Int?) -> ProMaxChannelRequest {
        .init(opcode: op, body: fields, isMutation: mutation, channelID: chatID)
    }

    // Control message, not guessed opcode 63. Invitations need explicit
    // confirmation before submitting to the live service.
    static func create(title: String, creatorID: Int, clientID: Int, invitees: [Int] = [],
                       notify: Bool = true, confirmed: Bool = false) throws -> ProMaxChannelRequest {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 64 * 1024, creatorID > 0, clientID > 0 else {
            throw ProMaxChannelError.malformed
        }
        guard invitees.count <= 100, invitees.allSatisfy({ $0 > 0 && $0 != creatorID }),
              Set(invitees).count == invitees.count else { throw ProMaxChannelError.malformed }
        guard confirmed else { throw ProMaxChannelError.confirmationRequired }
        let control: Fields = ["_type": "CONTROL", "event": "new", "chatType": "CHANNEL",
                               "title": clean, "userIds": invitees]
        return packet(64, ["message": ["cid": clientID, "attaches": [control]] as Fields, "notify": notify],
                      mutation: true, chatID: nil)
    }

    static func info(chatID: Int) throws -> ProMaxChannelRequest {
        guard chatID != 0 else { throw ProMaxChannelError.malformed }
        return packet(48, ["chatIds": [chatID]], mutation: false, chatID: chatID)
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
    case publish(text: String, clientID: Int, notify: Bool, scheduledTime: Int?)
    case editPost(id: ProMaxChannelMessageID, text: String)
    case deletePosts(ids: [ProMaxChannelMessageID])
    case pinPost(id: ProMaxChannelMessageID?, notify: Bool)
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
    let actorID: Int
    let rosters: [ProMaxChannelRoster]

    init(snapshot: ProMaxChannelSnapshot, actorID: Int, rosters: [ProMaxChannelRoster] = []) {
        self.snapshot = snapshot
        self.actorID = actorID
        self.rosters = rosters.filter { $0.chatID == snapshot.chatID }
    }

    private var subscribers: Set<Int> {
        snapshot.memberIDs.union(rosters.filter { $0.kind == .subscriber }.flatMap { $0.members.map(\.id) })
    }

    private var pending: Set<Int> {
        Set(rosters.filter { $0.kind == .joinRequest }.flatMap { $0.members.map(\.id) })
    }

    private var admin: Bool { snapshot.isOwner(actorID) || snapshot.isAdmin(actorID) }
    private var member: Bool { snapshot.isKnownMember(actorID) || subscribers.contains(actorID) }

    private func require(_ right: ProMaxChannelRight) throws {
        guard actorID > 0, snapshot.has(right, actor: actorID) else { throw ProMaxChannelError.denied }
    }

    private func confirm(_ confirmed: Bool) throws {
        guard confirmed else { throw ProMaxChannelError.confirmationRequired }
    }

    private func validateTargets(_ ids: [Int]) throws {
        guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count,
              ids.allSatisfy({ $0 > 0 && $0 != actorID && $0 != snapshot.ownerID }) else {
            throw ProMaxChannelError.malformed
        }
    }

    private func targetAdminMayChange(_ id: Int, existing: Bool) throws {
        try require(.manageAdmins)
        try validateTargets([id])
        guard snapshot.ownerID != nil, let admins = snapshot.adminPermissions else { throw ProMaxChannelError.denied }
        if let current = admins[id] {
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

    private func packet(_ opcode: Int, _ fields: Fields = [:], mutation: Bool = true,
                        addChatID: Bool = true) -> ProMaxChannelRequest {
        var payload = fields
        if addChatID { payload["chatId"] = snapshot.chatID }
        return .init(opcode: opcode, body: payload, isMutation: mutation, channelID: snapshot.chatID)
    }

    private func message(text: String, clientID: Int) throws -> Fields {
        try bodyText(text)
        guard clientID < 0 else { throw ProMaxChannelError.malformed }
        return ["text": text, "cid": clientID, "elements": [Any](), "attaches": [Any]()]
    }

    // Requires explicit confirmation for publishing, inviting, revoking links,
    // admin changes, removal, moderation and other consequential mutations.
    // The bool is not transmitted; the future UI must solicit it per operation.
    func make(_ action: ProMaxChannelAction, confirmed: Bool = false,
              nowMillis: Int = Int(Date().timeIntervalSince1970 * 1000)) throws -> ProMaxChannelRequest {
        guard actorID > 0 else { throw ProMaxChannelError.denied }
        switch action {
        case .updateInfo(let title, let description):
            try require(.editInfo); try bodyText(title)
            guard description.utf8.count <= 64 * 1024 else { throw ProMaxChannelError.limit }
            return packet(55, ["theme": title.trimmingCharacters(in: .whitespacesAndNewlines),
                               "description": description])
        case .photoUploadURL:
            try require(.editInfo)
            return packet(80, ["count": 1], mutation: true, addChatID: false)
        case .setPhoto(let token):
            try require(.editInfo)
            guard !token.isEmpty, token.utf8.count <= 16 * 1024 else { throw ProMaxChannelError.malformed }
            return packet(55, ["photoToken": token])
        case .subscribers(let marker, let count):
            guard admin else { throw ProMaxChannelError.denied }
            guard (1...100).contains(count) else { throw ProMaxChannelError.limit }
            return packet(59, ["type": "MEMBER", "marker": marker, "count": count], mutation: false)
        case .joinRequests(let count):
            try require(.manageFollowers)
            guard (1...100).contains(count) else { throw ProMaxChannelError.limit }
            return packet(59, ["type": "JOIN_REQUEST", "count": count], mutation: false)
        case .addSubscribers(let ids, let showHistory):
            try require(.manageFollowers); try validateTargets(ids); try confirm(confirmed)
            return packet(77, ["userIds": ids, "showHistory": showHistory, "operation": "add"])
        case .removeSubscriber(let id):
            try require(.manageFollowers); try validateTargets([id])
            guard snapshot.ownerID != nil, let admins = snapshot.adminPermissions,
                  admins[id] == nil, subscribers.contains(id) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": [id], "operation": "remove", "cleanMsgPeriod": 0])
        case .approveRequests(let ids, let showHistory):
            try require(.manageFollowers); try validateTargets(ids)
            guard Set(ids).isSubset(of: pending) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": ids, "type": "JOIN_REQUEST", "operation": "add", "showHistory": showHistory])
        case .declineRequests(let ids):
            try require(.manageFollowers); try validateTargets(ids)
            guard Set(ids).isSubset(of: pending) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(77, ["userIds": ids, "type": "JOIN_REQUEST", "operation": "remove"])
        case .setAdmin(let id, let rights):
            try targetAdminMayChange(id, existing: false)
            guard !rights.isEmpty, rights.allSatisfy({ snapshot.has($0, actor: actorID) }) else {
                throw ProMaxChannelError.denied
            }
            try confirm(confirmed)
            return packet(77, ["userIds": [id], "type": "ADMIN", "operation": "add",
                               "permissions": ProMaxChannelRight.bits(rights)])
        case .removeAdmin(let id):
            try targetAdminMayChange(id, existing: true); try confirm(confirmed)
            return packet(77, ["userIds": [id], "type": "ADMIN", "operation": "remove"])
        case .transferOwner(let id):
            guard snapshot.isOwner(actorID), snapshot.isAdmin(id) else { throw ProMaxChannelError.denied }
            try validateTargets([id]); try confirm(confirmed)
            return packet(55, ["changeOwnerId": id])
        case .revokePrivateLink:
            try require(.manageFollowers)
            guard snapshot.access == .privateChannel else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(55, ["revokePrivateLink": true])
        case .setComments(let enabled):
            try require(.editInfo); try confirm(confirmed)
            return packet(55, ["options": ["COMMENTS": enabled]])
        case .setJoinRequests(let enabled):
            try require(.manageFollowers); try confirm(confirmed)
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
        case .publish(let text, let clientID, let notify, let scheduledTime):
            try require(.createPosts); try confirm(confirmed)
            var content = try message(text: text, clientID: clientID)
            if let scheduledTime {
                guard scheduledTime > nowMillis else { throw ProMaxChannelError.malformed }
                content["delayedAttributes"] = ["timeToFire": scheduledTime, "notifySender": true] as Fields
            }
            return packet(64, ["message": content, "notify": notify])
        case .editPost(let id, let text):
            try require(.editPosts); try bodyText(text); try confirm(confirmed)
            guard let numeric = id.numeric else { throw ProMaxChannelError.unsupported }
            return packet(67, ["messageId": numeric, "text": text, "elements": [Any]()])
        case .deletePosts(let ids):
            try require(.deletePosts); try confirm(confirmed)
            let numeric = ids.compactMap(\.numeric)
            guard !ids.isEmpty, ids.count <= 100, numeric.count == ids.count,
                  Set(numeric).count == numeric.count else { throw ProMaxChannelError.malformed }
            return packet(66, ["messageIds": numeric, "forMe": false, "itemType": "REGULAR"])
        case .pinPost(let id, let notify):
            try require(.pinPosts); try confirm(confirmed)
            if let id, id.numeric == nil { throw ProMaxChannelError.unsupported }
            return packet(55, ["pinMessageId": id?.numeric ?? 0, "notifyPin": notify])
        case .commentCounts(let posts):
            try commentAccess(write: false)
            guard !posts.isEmpty, posts.count <= 50, Set(posts).count == posts.count,
                  posts.allSatisfy(\.valid) else { throw ProMaxChannelError.malformed }
            return packet(91, ["postIds": posts.map(\.wire)], mutation: false)
        case .commentHistory(let post, let from, let forward, let backward):
            try commentAccess(write: false)
            guard post.valid, from >= 0, (0...100).contains(forward), (0...100).contains(backward),
                  forward + backward > 0 else { throw ProMaxChannelError.malformed }
            return packet(49, ["postId": post.wire, "from": from, "forward": forward,
                               "backward": backward, "getMessages": true], mutation: false)
        case .sendComment(let post, let text, let clientID, let notify, let reply):
            try commentAccess(write: true); try confirm(confirmed)
            guard post.valid else { throw ProMaxChannelError.malformed }
            var content = try message(text: text, clientID: clientID)
            if let reply {
                guard let numeric = reply.numeric else { throw ProMaxChannelError.unsupported }
                content["link"] = ["type": "REPLY", "chatId": snapshot.chatID, "postId": post.wire,
                                   "messageId": numeric] as Fields
            }
            return packet(64, ["postId": post.wire, "message": content, "notify": notify])
        case .leave:
            guard member, snapshot.ownerID != nil, !snapshot.isOwner(actorID) else { throw ProMaxChannelError.denied }
            try confirm(confirmed)
            return packet(58)
        }
    }
}
