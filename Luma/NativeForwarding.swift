import Foundation
import CoreFoundation

// The legacy ProMax wire contract uses CHAT_INFO (48) and MSG_SEND (64).
// This path forwards a verified server message ID, not copied/recreated content.
struct NativeForwardScope: Equatable {
    let accountID: Int
    let generation: Int
}

private func forwardInteger(_ raw: Any?) -> Int? {
    guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: value.objCType)) else { return nil }
    return Int(value.stringValue)
}

private func forwardMessageID(_ raw: Any?) -> Int? {
    if let id = forwardInteger(raw), id > 0 { return id }
    if let text = raw as? String, let id = Int(text), id > 0, String(id) == text { return id }
    return nil
}

private func forwardBool(_ value: Any?) -> Bool? {
    guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
}

private func forwardText(_ value: Any?) -> String? {
    guard let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return s
}

private func forwardEncryptedFlag(_ raw: Fields) -> Bool {
    ["encrypted", "isEncrypted", "e2ee"].contains { key in
        guard let value = raw[key], !(value is NSNull) else { return false }
        if let flag = forwardBool(value) { return flag }
        if let flag = forwardInteger(value) { return flag != 0 }
        return true // Explicit but malformed protection metadata is unsafe.
    }
}

private func forwardProtectionFlagsClear(_ raw: Fields) -> Bool {
    guard !NativeRemoteDeletionWire.isRemoved(raw),
          raw["itemType"] == nil || raw["itemType"] as? String == "REGULAR",
          raw["error"] == nil || raw["error"] is NSNull else { return false }
    return ["deleted", "isDeleted", "isControl", "encrypted", "isEncrypted", "DISABLE_FORWARD"].allSatisfy { key in
        guard let value = raw[key], !(value is NSNull) else { return true }
        if let flag = forwardBool(value) { return !flag }
        return forwardInteger(value) == 0
    }
}


/// Conservative *suspicion* checks only; this deliberately does not decipher or
/// claim to authenticate ProMax's old wire protocol. Its C classifier uses a
/// Cyrillic alphabet, v1 header 4B/01, v3 handshake length 138 and v3 envelope
/// lengths 56 + 32n (minimum 88); G1 has the PMXG1: prefix. Reject matching or
/// highly opaque carriers rather than risk forwarding an encrypted/control item.
/// The future crypto adapter must replace this with authoritative classification.
private enum NativeForwardOpaqueText {
    static func suspected(_ text: String?) -> Bool {
        guard let text else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [trimmed] + trimmed.split(whereSeparator: \.isNewline).map(String.init)
        for candidate in candidates {
            let value = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.uppercased().contains("E2EE") || value.uppercased().hasPrefix("PMXG1:") || value.hasPrefix("🔐 ProMax:") {
                return true
            }
            if resemblesCyrillicEnvelope(value) { return true }
            // Unexplained long, single encoded tokens are not a proven normal
            // message. This may conservatively reject legitimate long tokens.
            if value.utf8.count >= 64 && value.utf8.allSatisfy(opaqueTokenByte) { return true }
        }
        return false
    }

    private static func opaqueTokenByte(_ byte: UInt8) -> Bool {
        if (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) { return true }
        return byte == 43 || byte == 47 || byte == 45 || byte == 95 || byte == 61
    }

    private static func letter(_ code: UInt32) -> Int? {
        if (0x410...0x42F).contains(code) { return Int(code - 0x410) }
        if (0x430...0x44F).contains(code) { return Int(code - 0x430) }
        return nil
    }

    private static func resemblesCyrillicEnvelope(_ text: String) -> Bool {
        var count = 0
        var prefix = [Int]()
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            guard let item = letter(scalar.value) else { return false }
            if prefix.count < 4 { prefix.append(item) }
            count += 1
        }
        guard count >= 48, prefix.count == 4 else { return false }
        let byteCount = count * 5 / 8
        // Inspect only the first two marker bytes, not any cryptographic content.
        let first = (prefix[0] << 3) | (prefix[1] >> 2)
        let second = ((prefix[1] & 3) << 6) | (prefix[2] << 1) | (prefix[3] >> 4)
        if byteCount >= 30 && first == 0x4B && second == 1 { return true }
        if byteCount == 138 && first == 3 && (second == 1 || second == 2) { return true }
        if byteCount >= 88 && (byteCount - 56) % 32 == 0 { return true }

        // Even a truncated/corrupted old ciphertext can retain the original
        // pseudo-word formatting. Fail closed if that pattern is present.
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 6, words.first?.unicodeScalars.count == 4 else { return false }
        for (index, word) in words.enumerated().dropFirst() {
            guard let initial = word.unicodeScalars.first, let item = letter(initial.value) else { return false }
            let expected = 4 + item % 5
            let length = word.unicodeScalars.count
            if index == words.count - 1 {
                guard length > 0, length <= expected else { return false }
            } else if length != expected { return false }
        }
        return true
    }
}

struct NativeForwardAttribution: Equatable {
    let originalChatID: Int?
    let originalMessageID: Int?
    let originalSenderID: Int?
    let originalChatName: String?
    let originalText: String?
    let originalKinds: [String]

    static func decode(_ raw: Fields) -> Self? {
        guard let link = raw["link"] as? Fields,
              (link["type"] as? String)?.uppercased() == "FORWARD" else { return nil }
        let original = link["message"] as? Fields
        return .init(originalChatID: forwardInteger(link["chatId"]),
                     originalMessageID: forwardMessageID(link["messageId"]),
                     originalSenderID: forwardInteger(original?["sender"]).flatMap { $0 > 0 ? $0 : nil },
                     originalChatName: forwardText(link["chatName"]),
                     originalText: forwardText(original?["text"]),
                     originalKinds: (original?["attaches"] as? [Fields] ?? []).compactMap {
                        ($0["_type"] as? String)?.uppercased()
                     })
    }

    var summary: String {
        originalText ?? NativeForwardRecord.mediaSummary(originalKinds)
    }
}

/// Keep only the original server record reference and benign preview metadata.
/// A local edit, optimistic row, service event or scheduled message cannot be
/// converted to a forward merely by providing display text.
struct NativeForwardRecord: Equatable, Identifiable {
    let id: Int
    let senderID: Int
    let time: Int
    let text: String?
    let kinds: [String]
    let attribution: NativeForwardAttribution?

    /// PHOTO/FILE can carry encrypted legacy media indistinguishable from an
    /// ordinary attachment in server metadata. Until the native crypto layer
    /// confirms plaintext eligibility locally, fail closed for those carriers.
    // The live menu admits only ordinary unformatted text from known wire fields.
    static func plainSource(_ raw: Fields) -> Self? {
        let known: Set<String> = ["id","sender","time","chatId","cid","text","status","itemType",
                                  "elements","attaches","encrypted","isEncrypted","e2ee","type"]
        guard raw.keys.allSatisfy(known.contains),
              raw["status"] == nil || raw["status"] as? String == "SENT",
              raw["type"] == nil || raw["type"] as? String == "TEXT",
              ["elements","attaches"].allSatisfy({ raw[$0] == nil || (raw[$0] as? [Any])?.isEmpty == true })
        else { return nil }
        return decode(raw)
    }

    static func decode(_ raw: Fields, verifiedPlaintextMedia: Bool = false) -> Self? {
        guard let id = forwardMessageID(raw["id"]),
              let sender = forwardInteger(raw["sender"]), sender > 0,
              let time = forwardInteger(raw["time"]), time > 0,
              raw["delayedAttributes"] == nil || raw["delayedAttributes"] is NSNull,
              forwardProtectionFlagsClear(raw),
              !forwardEncryptedFlag(raw) else { return nil }
        let text = forwardText(raw["text"])
        guard !NativeForwardOpaqueText.suspected(text),
              let kinds = eligibleAttachmentKinds(raw, verifiedPlaintextMedia: verifiedPlaintextMedia),
              (raw["type"] as? String)?.uppercased() != "CONTROL" else { return nil }
        let attribution = NativeForwardAttribution.decode(raw)
        if let value = raw["link"], !(value is NSNull) {
            guard let link = value as? Fields, let type = (link["type"] as? String)?.uppercased(),
                  ["REPLY", "FORWARD"].contains(type) else { return nil }
            // A server forward can include nested quote/original contents.
            // Refuse unknown or protected nested records instead of treating
            // only the visible outer text as permission to forward.
            guard let nested = link["message"] as? Fields,
                  nestedRecordSafe(nested, verifiedPlaintextMedia: false, depth: 1) else { return nil }
        }
        guard text != nil || !kinds.isEmpty || attribution != nil else { return nil }
        return .init(id: id, senderID: sender, time: time, text: text,
                     kinds: kinds, attribution: attribution)
    }

    private static func nestedRecordSafe(_ raw: Fields, verifiedPlaintextMedia: Bool, depth: Int) -> Bool {
        guard depth <= 4, forwardProtectionFlagsClear(raw),
              raw["delayedAttributes"] == nil || raw["delayedAttributes"] is NSNull,
              !forwardEncryptedFlag(raw),
              (raw["type"] as? String)?.uppercased() != "CONTROL",
              !NativeForwardOpaqueText.suspected(forwardText(raw["text"])),
              let kinds = eligibleAttachmentKinds(raw, verifiedPlaintextMedia: verifiedPlaintextMedia) else { return false }
        if let value = raw["link"], !(value is NSNull) {
            guard let link = value as? Fields, let type = (link["type"] as? String)?.uppercased(),
                  type == "REPLY" || type == "FORWARD",
                  let nested = link["message"] as? Fields,
                  nestedRecordSafe(nested, verifiedPlaintextMedia: verifiedPlaintextMedia, depth: depth + 1) else { return false }
            return true
        }
        return forwardText(raw["text"]) != nil || !kinds.isEmpty
    }

    private static func eligibleAttachmentKinds(_ raw: Fields, verifiedPlaintextMedia: Bool) -> [String]? {
        guard let value = raw["attaches"], !(value is NSNull) else { return [] }
        guard let list = value as? [Fields] else { return nil }
        let kinds = list.compactMap { ($0["_type"] as? String)?.uppercased() }
        let ordinary: Set<String> = ["VIDEO", "AUDIO", "STICKER", "CONTACT", "LOCATION", "POLL", "SHARE"]
        let carriers: Set<String> = ["PHOTO", "FILE"]
        guard kinds.count == list.count, kinds.allSatisfy({
            ordinary.contains($0) || (verifiedPlaintextMedia && carriers.contains($0))
        }) else { return nil }
        return kinds
    }

    // A conservative indication for an adapter that has no legacy C classifier
    // wired yet. False positives may deny sending; false negatives are not a
    // guarantee of a plaintext chat.
    static func suspectedOpaqueText(_ value: String?) -> Bool { NativeForwardOpaqueText.suspected(value) }

    static func suspectedProtection(_ raw: Fields, depth: Int = 0) -> Bool {
        if let options = raw["options"] as? Fields,
           forwardEncryptedFlag(options) || !forwardProtectionFlagsClear(options) { return true }
        if let flag = raw["DISABLE_FORWARD"], forwardBool(flag) != false { return true }
        if forwardEncryptedFlag(raw) || suspectedOpaqueText(forwardText(raw["text"])) { return true }
        guard depth < 4, let link = raw["link"] as? Fields,
              let nested = link["message"] as? Fields else { return false }
        return suspectedProtection(nested, depth: depth + 1)
    }

    var summary: String { text ?? attribution?.summary ?? Self.mediaSummary(kinds) }

    static func mediaSummary(_ kinds: [String]) -> String {
        if kinds.count > 1 { return "Вложения (\(kinds.count))" }
        switch kinds.first {
        case "PHOTO": return "Фотография"
        case "VIDEO": return "Видео"
        case "AUDIO": return "Аудиозапись"
        case "FILE": return "Файл"
        case "STICKER": return "Стикер"
        case "CONTACT": return "Контакт"
        case "LOCATION": return "Местоположение"
        case "POLL": return "Опрос"
        default: return "Пересланное сообщение"
        }
    }
}

struct NativeForwardSource: Equatable {
    let scope: NativeForwardScope
    let chatID: Int
    let title: String
    let author: String
    let records: [NativeForwardRecord]

    init?(scope: NativeForwardScope, chatID: Int, title: String, author: String,
          records: [NativeForwardRecord]) {
        guard scope.accountID > 0, chatID != 0,
              !records.isEmpty, records.count <= 20,
              Set(records.map(\.id)).count == records.count else { return nil }
        self.scope = scope
        self.chatID = chatID
        self.title = title
        self.author = author
        self.records = records.sorted { $0.time == $1.time ? $0.id < $1.id : $0.time < $1.time }
    }

    var summary: String {
        records.count == 1 ? records[0].summary : "Сообщений: \(records.count)"
    }
}

struct NativeForwardRecipient: Identifiable, Equatable {
    let id: Int
    let title: String
    let preview: String
    let isContact: Bool
    let peer: Int?
    let kind: NativeListChatKind
}

enum NativeForwardProblem: Error, Equatable {
    case confirmationRequired, invalidSelection, scopeChanged, restricted
    case metadataUnavailable, notMember, readOnly, stoppedAfterFailure
    case previousUncertain, busy

    var explanation: String {
        switch self {
        case .confirmationRequired: return "Подтвердите получателей"
        case .invalidSelection: return "Чат недоступен"
        case .scopeChanged: return "Сессия изменилась"
        case .restricted: return "Пересылка запрещена или чат защищён"
        case .metadataUnavailable: return "Не удалось проверить разрешения MAX"
        case .notMember: return "Нет доступа к чату"
        case .readOnly: return "У вас нет права отправлять сообщения"
        case .stoppedAfterFailure: return "Не отправлено после ошибки"
        case .previousUncertain: return "Предыдущая пересылка не подтверждена. Проверьте историю"
        case .busy: return "Уже выполняется другая пересылка"
        }
    }
}

private struct NativeForwardPermission {
    let kind: String
    let restriction: Bool
    let member: Bool
    let publicChannel: Bool
    let canPost: Bool
    let dialogPeer: Int?

    static func decode(_ response: Fields, chatID: Int, accountID: Int) throws -> Self {
        guard response["error"] == nil || response["error"] is NSNull,
              let rows = response["chats"] as? [Fields] else { throw NativeForwardProblem.metadataUnavailable }
        let matching = rows.filter { forwardInteger($0["id"]) == chatID }
        guard matching.count == 1, let row = matching.first,
              let kind = (row["type"] as? String)?.uppercased(),
              ["DIALOG", "CHAT", "GROUP", "CHANNEL"].contains(kind) else {
            throw NativeForwardProblem.metadataUnavailable
        }
        guard !forwardEncryptedFlag(row), forwardProtectionFlagsClear(row) else { throw NativeForwardProblem.restricted }
        let options: Fields
        if let raw = row["options"], !(raw is NSNull) {
            guard let parsed = raw as? Fields else { throw NativeForwardProblem.metadataUnavailable }
            options = parsed
        } else if kind == "DIALOG" {
            // Legacy DIALOG protection options live on the peer contact.
            // An absent chat map is acceptable only after exact op32 evidence.
            options = [:]
        } else { throw NativeForwardProblem.metadataUnavailable }
        if let option = options["DISABLE_FORWARD"], forwardBool(option) == nil {
            throw NativeForwardProblem.metadataUnavailable
        }
        guard !forwardEncryptedFlag(options) else { throw NativeForwardProblem.restricted }
        let owner = forwardInteger(row["owner"]) == accountID
        let participants = row["participants"] as? Fields
        let ownMark = forwardInteger(participants?[String(accountID)])
        let member = ownMark.map { $0 >= 0 } ?? false
        let dialogPeer: Int?
        if kind == "DIALOG" {
            guard accountID > 0, member, let participants, participants.count == 2,
                  let peerKey = participants.keys.first(where: { $0 != String(accountID) }),
                  let peer = Int(peerKey), peer > 0, String(peer) == peerKey,
                  let peerMark = forwardInteger(participants[peerKey]), peerMark >= 0 else {
                throw NativeForwardProblem.metadataUnavailable
            }
            dialogPeer = peer
        } else { dialogPeer = nil }
        let admin = ((row["adminParticipants"] as? Fields)?[String(accountID)] as? Fields)
        let rights = forwardInteger(admin?["permissions"]).flatMap { $0 >= 0 ? $0 : nil } ?? 0
        let publicChannel = kind == "CHANNEL" && (row["access"] as? String) == "PUBLIC"
        // Channel post rights come from the legacy createPosts mask (32 | 256).
        let canPost = kind == "CHANNEL" ? owner || ((rights & 288) == 288) : member || owner
        return .init(kind: kind, restriction: forwardBool(options["DISABLE_FORWARD"]) == true,
                     member: member || owner || admin != nil, publicChannel: publicChannel, canPost: canPost,
                     dialogPeer: dialogPeer)
    }

    func requiringPeerOptions(_ response: Fields, peer: Int) throws -> Self {
        guard dialogPeer == peer, response["error"] == nil || response["error"] is NSNull,
              let rows = response["contacts"] as? [Fields] else { throw NativeForwardProblem.metadataUnavailable }
        let matching = rows.filter { forwardInteger($0["id"]) == peer }
        guard matching.count == 1, let contact = matching.first,
              !forwardEncryptedFlag(contact), forwardProtectionFlagsClear(contact), let options = contact["options"] as? [String] else { throw NativeForwardProblem.metadataUnavailable }
        // chat_parsing.dart takes DIALOG options from contact.options, whereas
        // group/channel options are on the chat itself. Missing is not false.
        let peerRestricted = options.contains { $0.uppercased() == "DISABLE_FORWARD" }
        return .init(kind: kind, restriction: restriction || peerRestricted, member: member,
                     publicChannel: publicChannel, canPost: canPost, dialogPeer: dialogPeer)
    }

    func requireSourceAllowed() throws {
        if restriction { throw NativeForwardProblem.restricted }
        guard member || publicChannel else { throw NativeForwardProblem.notMember }
    }

    func requireDestinationAllowed() throws {
        if restriction { throw NativeForwardProblem.restricted }
        guard member else { throw NativeForwardProblem.notMember }
        guard canPost else { throw NativeForwardProblem.readOnly }
    }
}

struct NativeForwardUnitResult: Identifiable, Equatable {
    enum Status: Equatable {
        case confirmed(serverID: Int)
        case notSent(NativeForwardProblem)
        case rejected
        case uncertain
    }
    let destination: Int
    let sourceMessage: Int
    let cid: Int?
    let status: Status
    var id: String { "\(destination)/\(sourceMessage)" }
    var confirmed: Bool {
        if case .confirmed = status { return true }
        return false
    }
}

struct NativeForwardReport: Equatable {
    let units: [NativeForwardUnitResult]
    var allConfirmed: Bool { !units.isEmpty && units.allSatisfy(\.confirmed) }
    var confirmedDestinations: Set<Int> {
        var confirmed = Set<Int>()
        let grouped = Dictionary(grouping: units, by: \.destination)
        for (destination, values) in grouped where values.allSatisfy(\.confirmed) {
            confirmed.insert(destination)
        }
        return confirmed
    }
}

struct NativeForwardReference: Hashable {
    let accountID: Int
    let sourceChat: Int
    let sourceMessage: Int
    let destination: Int
}

struct NativeForwardPending: Equatable {
    let reference: NativeForwardReference
    let cid: Int
    let originalChat: Int?
    let originalMessage: Int?

    func matches(accountID: Int, destination: Int, proof: NativeForwardProof) -> Bool {
        guard reference.accountID == accountID, reference.destination == destination,
              proof.senderID == accountID, proof.serverID > 0, proof.cid == cid, cid < 0 else { return false }
        let selected = reference.sourceChat == proof.sourceChat && reference.sourceMessage == proof.sourceMessage
        let original = originalChat == proof.sourceChat && originalMessage == proof.sourceMessage
        return selected || original
    }
}

/// An authoritative server history/event row, not a local optimistic preview.
/// Only the exact returned cid, sender, target and forward link can settle an
/// unresolved operation. A matching message text or timestamp is insufficient.
struct NativeForwardProof: Equatable {
    let serverID: Int
    let cid: Int
    let senderID: Int
    let sourceChat: Int
    let sourceMessage: Int

    static func decode(_ raw: Fields) -> Self? {
        guard forwardProtectionFlagsClear(raw), !forwardEncryptedFlag(raw),
              raw["delayedAttributes"] == nil || raw["delayedAttributes"] is NSNull,
              let serverID = forwardMessageID(raw["id"]),
              let cid = forwardInteger(raw["cid"]), cid < 0,
              let sender = forwardInteger(raw["sender"]), sender > 0,
              let link = raw["link"] as? Fields,
              (link["type"] as? String)?.uppercased() == "FORWARD",
              let chat = forwardInteger(link["chatId"]), chat != 0,
              let message = forwardMessageID(link["messageId"]) else { return nil }
        return .init(serverID: serverID, cid: cid, senderID: sender, sourceChat: chat, sourceMessage: message)
    }
}

/// Process-memory-only ledger; never logs message contents or credentials.
/// A reconnect does not clear it. A process restart cannot be claimed safe
/// without a separately protected persistent ledger.
struct NativeForwardLedger {
    private var unresolved: [NativeForwardReference: NativeForwardPending] = [:]

    func blocks(_ reference: NativeForwardReference) -> Bool { unresolved[reference] != nil }

    mutating func mark(_ attempt: NativeForwardPending) {
        if unresolved[attempt.reference] == nil { unresolved[attempt.reference] = attempt }
    }

    @discardableResult
    mutating func resolve(accountID: Int, destination: Int, proof: NativeForwardProof) -> Bool {
        let matches = unresolved.values.filter {
            $0.matches(accountID: accountID, destination: destination, proof: proof)
        }
        guard matches.count == 1, let attempt = matches.first else { return false }
        unresolved.removeValue(forKey: attempt.reference)
        return true
    }
}

/// The real adapter must serialize the session, check opcode/sequence/command
/// and use the exact verified account/generation. It should reject protected
/// local source/destination contexts, and must never use a fixture on release.
@MainActor
struct NativeForwardTransport {
    let currentScope: @MainActor () -> NativeForwardScope?
    let chatAvailable: @MainActor (Int) -> Bool
    let locallyProtected: @MainActor (Int) -> Bool
    let request: @MainActor (Int, Fields) async throws -> Fields
    let acknowledge: @MainActor (Int, Fields) -> Void
    var identityMatches: @MainActor (Int, String, Int?) -> Bool = { _,_,_ in true }
    var previouslyUncertain: @MainActor (NativeForwardReference) -> Bool = { _ in false }
    var recordUncertain: @MainActor (NativeForwardPending) -> Void = { _ in }
}

@MainActor
enum NativeForwardService {
    nonisolated static let recipientLimit = 50

    static func payload(sourceChat: Int, sourceID: Int, destination: Int, cid: Int) -> Fields? {
        guard sourceChat != 0, sourceID > 0, destination != 0, cid < 0 else { return nil }
        return ["chatId": destination, "notify": true,
                "message": ["cid": cid, "isLive": false, "detectShare": false,
                            "elements": [Any](), "attaches": [Any](),
                            "link": ["type": "FORWARD", "chatId": sourceChat,
                                     "messageId": sourceID] as Fields] as Fields]
    }

    static func notSent(_ source: NativeForwardSource, destinations: [Int],
                        problem: NativeForwardProblem) -> NativeForwardReport {
        let ids = destinations.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        return .init(units: ids.flatMap { target in
            source.records.map { NativeForwardUnitResult(destination: target, sourceMessage: $0.id,
                                                         cid: nil, status: .notSent(problem)) }
        })
    }

    static func send(_ source: NativeForwardSource, destinations: [Int],
                     confirmed: Bool, transport: NativeForwardTransport,
                     nextCID: () -> Int = { -Int.random(in: 1...Int.max/2) }) async -> NativeForwardReport {
        let ids = destinations.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        func failAll(_ problem: NativeForwardProblem) -> NativeForwardReport {
            notSent(source, destinations: ids, problem: problem)
        }
        guard confirmed else { return failAll(.confirmationRequired) }
        guard !ids.isEmpty, ids.count <= recipientLimit, ids.allSatisfy({ $0 != 0 }) else {
            return failAll(.invalidSelection)
        }
        guard transport.currentScope() == source.scope else { return failAll(.scopeChanged) }

        var results = [NativeForwardUnitResult]()
        var issuedCIDs = Set<Int>()
        for target in ids {
            let problem: NativeForwardProblem?
            do {
                try requireCurrent(source, target, transport)
                let sourceInfo = try await permission(source.chatID, source, transport)
                try sourceInfo.requireSourceAllowed()
                if target == source.chatID {
                    try sourceInfo.requireDestinationAllowed()
                } else {
                    let targetInfo = try await permission(target, source, transport)
                    try targetInfo.requireDestinationAllowed()
                }
                try requireCurrent(source, target, transport)
                problem = nil
            } catch let failure as NativeForwardProblem { problem = failure }
            catch { problem = .metadataUnavailable }
            if let problem {
                results += source.records.map { NativeForwardUnitResult(destination: target, sourceMessage: $0.id,
                                                                         cid: nil, status: .notSent(problem)) }
                continue
            }
            var stop = false
            for record in source.records {
                if stop {
                    results.append(.init(destination: target, sourceMessage: record.id,
                                         cid: nil, status: .notSent(.stoppedAfterFailure)))
                    continue
                }
                do { try requireCurrent(source, target, transport) }
                catch let failure as NativeForwardProblem {
                    results.append(.init(destination: target, sourceMessage: record.id,
                                         cid: nil, status: .notSent(failure)))
                    stop = true
                    continue
                } catch {
                    results.append(.init(destination: target, sourceMessage: record.id,
                                         cid: nil, status: .notSent(.scopeChanged)))
                    stop = true
                    continue
                }
                let reference = NativeForwardReference(accountID: source.scope.accountID, sourceChat: source.chatID,
                                                       sourceMessage: record.id, destination: target)
                if transport.previouslyUncertain(reference) {
                    results.append(.init(destination: target, sourceMessage: record.id,
                                         cid: nil, status: .notSent(.previousUncertain)))
                    stop = true
                    continue
                }
                let cid = nextCID()
                guard issuedCIDs.insert(cid).inserted,
                      let body = payload(sourceChat: source.chatID, sourceID: record.id,
                                         destination: target, cid: cid) else {
                    results.append(.init(destination: target, sourceMessage: record.id,
                                         cid: nil, status: .notSent(.invalidSelection)))
                    stop = true
                    continue
                }
                let status: NativeForwardUnitResult.Status
                do {
                    let reply = try await transport.request(64, body)
                    if Task.isCancelled || transport.currentScope() != source.scope {
                        status = .uncertain
                    } else if let error = reply["error"], !(error is NSNull) {
                        status = error is String && reply["message"] == nil ? .rejected : .uncertain
                    } else if let ack = validatedAcknowledgement(reply, source: source,
                                                                record: record, target: target, cid: cid) {
                        // Only the confirmed server payload may update the local history.
                        transport.acknowledge(target, ack.message)
                        status = .confirmed(serverID: ack.id)
                    } else { status = .uncertain }
                } catch NativeForwardProblem.scopeChanged {
                    status = .notSent(.scopeChanged)
                } catch {
                    // A packet may have reached MAX before a timeout/disconnect.
                    // Never automatically retry this unit or claim it was not sent.
                    status = .uncertain
                }
                let unit = NativeForwardUnitResult(destination: target, sourceMessage: record.id,
                                                   cid: cid, status: status)
                results.append(unit)
                if status == .uncertain {
                    transport.recordUncertain(NativeForwardPending(reference: reference, cid: cid,
                        originalChat: record.attribution?.originalChatID,
                        originalMessage: record.attribution?.originalMessageID))
                }
                if !unit.confirmed { stop = true }
            }
        }
        return .init(units: results)
    }

    private static func requireCurrent(_ source: NativeForwardSource, _ target: Int,
                                       _ transport: NativeForwardTransport) throws {
        try Task.checkCancellation()
        guard transport.currentScope() == source.scope else { throw NativeForwardProblem.scopeChanged }
        guard transport.chatAvailable(source.chatID), transport.chatAvailable(target) else {
            throw NativeForwardProblem.invalidSelection
        }
        guard !transport.locallyProtected(source.chatID), !transport.locallyProtected(target) else {
            throw NativeForwardProblem.restricted
        }
    }

    private static func permission(_ chatID: Int, _ source: NativeForwardSource,
                                   _ transport: NativeForwardTransport) async throws -> NativeForwardPermission {
        guard transport.currentScope() == source.scope else { throw NativeForwardProblem.scopeChanged }
        let reply = try await transport.request(48, ["chatIds": [chatID]])
        guard transport.currentScope() == source.scope else { throw NativeForwardProblem.scopeChanged }
        let info = try NativeForwardPermission.decode(reply, chatID: chatID, accountID: source.scope.accountID)
        guard transport.identityMatches(chatID,info.kind,info.dialogPeer) else {
            throw NativeForwardProblem.scopeChanged
        }
        if let peer = info.dialogPeer {
            // Do not infer this restriction from a stale chat-list preview.
            let contact = try await transport.request(32, ["contactIds": [peer]])
            guard transport.currentScope() == source.scope else { throw NativeForwardProblem.scopeChanged }
            return try info.requiringPeerOptions(contact, peer: peer)
        }
        return info
    }

    private static func validatedAcknowledgement(_ reply: Fields, source: NativeForwardSource,
                                                 record: NativeForwardRecord, target: Int, cid: Int)
      -> (id: Int, message: Fields)? {
        guard let message = reply["message"] as? Fields,
              let id = forwardMessageID(message["id"]) else { return nil }
        for fields in [reply,message] {
            guard NativeRemoteDeletionWire.matchesRegular(fields,chat:target),
                  forwardProtectionFlagsClear(fields), !forwardEncryptedFlag(fields) else { return nil }
            if let value = fields["cid"], forwardInteger(value) != cid { return nil }
            if let value = fields["sender"], forwardInteger(value) != source.scope.accountID { return nil }
            if let value = fields["messageId"], forwardMessageID(value) != id { return nil }
        }
        for raw in [reply["link"],message["link"]].compactMap({ $0 }) {
            guard let link = raw as? Fields, (link["type"] as? String)?.uppercased() == "FORWARD" else { return nil }
            if link["chatId"] != nil || link["messageId"] != nil {
                let chat = forwardInteger(link["chatId"]), msg = forwardMessageID(link["messageId"])
                let selected = chat == source.chatID && msg == record.id
                let original = record.attribution.map {
                    chat != nil && msg != nil && chat == $0.originalChatID && msg == $0.originalMessageID
                } ?? false
                guard selected || original else { return nil }
            }
        }
        return (id, message)
    }
}
