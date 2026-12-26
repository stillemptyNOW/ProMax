import Foundation
import Compression
import CoreFoundation
import Network

// The wire shapes below are based on the Kolibri-net call protocol in the
// existing ProMax-source dependency (dart-v0.1.4) and its call-session
// implementation. This is a dependency-free codec, not a WebRTC media engine.

enum NativeVoiceWireError: Error, Equatable {
    case malformed
    case unsupportedEndpoint
    case expired
    case limit
}

struct NativeVoiceIceServer: Equatable, CustomDebugStringConvertible {
    let urls: [String]
    let username: String?
    let credential: String?

    var debugDescription: String { "NativeVoiceIceServer(<redacted>)" }
}

// An exact WSS origin, not merely a DNS suffix or hostname. TLS validation
// still belongs to the future transport; this set does not authorize ICE IPs.
struct NativeVoiceTLSOrigin: Hashable {
    let host: String
    let port: Int

    init(host: String, port: Int = 443) {
        self.host = host.lowercased()
        self.port = port
    }
}

// STUN/TURN use opaque URIs (RFC 7064/7065), not http(s):// URLs. Check
// syntax, not trust: only the authenticated call service supplies these, and
// the media transport must enforce its own network/privacy policy.
private func voiceIceURI(_ value: String, turn: Bool) -> Bool {
    guard !value.isEmpty, value.utf8.count <= 1024,
          value.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }),
          let separator = value.firstIndex(of: ":") else { return false }
    let scheme = value[..<separator].lowercased()
    guard (turn ? (scheme == "turn" || scheme == "turns") : (scheme == "stun" || scheme == "stuns")) else {
        return false
    }
    let pieces = value[value.index(after: separator)...].split(separator: "?", maxSplits: 1,
                                                                omittingEmptySubsequences: false)
    guard let authority = pieces.first, !authority.isEmpty else { return false }
    if pieces.count == 2 {
        guard turn, pieces[1] == "transport=tcp" ||
                (scheme == "turn" && pieces[1] == "transport=udp") else { return false }
    }

    var port: Substring?
    if authority.first == "[" {
        guard let closing = authority.firstIndex(of: "]") else { return false }
        let address = String(authority[authority.index(after: authority.startIndex)..<closing])
        guard !address.contains("%"), IPv6Address(address) != nil else { return false }
        let rest = authority[authority.index(after: closing)...]
        if !rest.isEmpty {
            guard rest.first == ":" else { return false }
            port = rest.dropFirst()
        }
    } else {
        let segments = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(segments.count) else { return false }
        let host = String(segments[0])
        if IPv4Address(host) == nil {
            let dns = host.hasSuffix(".") ? String(host.dropLast()) : host
            guard dns.utf8.count <= 253, !dns.isEmpty,
                  !dns.allSatisfy({ $0.isNumber || $0 == "." }) else { return false }
            let labels = dns.split(separator: ".", omittingEmptySubsequences: false)
            let alnum = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
            let labelChars = alnum.union(CharacterSet(charactersIn: "-"))
            guard labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) &&
                label.first != "-" && label.last != "-" &&
                label.unicodeScalars.allSatisfy { labelChars.contains($0) }
            }) else { return false }
        }
        if segments.count == 2 { port = segments[1] }
    }
    if let port {
        guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(port), (1...65535).contains(number) else { return false }
    }
    return true
}

private func voiceWsEndpoint(_ string: String) throws -> URL {
    guard let parts = URLComponents(string: string),
          parts.scheme?.lowercased() == "wss",
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.fragment == nil,
          (1...65535).contains(parts.port ?? 443),
          let url = parts.url else { throw NativeVoiceWireError.unsupportedEndpoint }
    return url
}

struct NativeVoiceInvite: CustomDebugStringConvertible {
    // The credentials are scoped to one call and must never be logged.
    let token: String
    let endpoint: URL
    let callsUserID: Int64?
    let expiresAt: Int64?
    let isVideo: Bool
    let iceServers: [NativeVoiceIceServer]

    var debugDescription: String { "NativeVoiceInvite(<redacted>)" }

    private struct Payload: Decodable {
        let tkn: String
        let wse: String
        let stne: String?
        let trne: String?
        let trnu: String?
        let trnp: String?
        let et: Int64?
        let iv: Bool?
    }

    // Incoming opcode 137's vcp is <raw length>:<base64(raw LZ4 block)>.
    static func decode(_ encoded: String, now: Date = Date()) throws -> NativeVoiceInvite {
        // A vcp only carries credentials and endpoint metadata, not media.
        let limit = 256 * 1024
        guard encoded.utf8.count <= limit * 2 else { throw NativeVoiceWireError.limit }
        let pieces = encoded.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2, !pieces[0].isEmpty,
              pieces[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              let length = Int(pieces[0]), length > 0 else { throw NativeVoiceWireError.malformed }
        guard length <= limit else { throw NativeVoiceWireError.limit }
        guard let compressed = Data(base64Encoded: String(pieces[1])),
              !compressed.isEmpty else { throw NativeVoiceWireError.malformed }
        // Extra byte detects an oversized output rather than accepting a prefix.
        var output = [UInt8](repeating: 0, count: length + 1)
        let count = compressed.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBufferPointer { destination in
                guard let src = source.bindMemory(to: UInt8.self).baseAddress,
                      let dst = destination.baseAddress else { return 0 }
                return compression_decode_buffer(dst, destination.count, src, source.count,
                                                 nil, COMPRESSION_LZ4_RAW)
            }
        }
        guard count == length,
              let value = try? JSONDecoder().decode(Payload.self, from: Data(output.prefix(count))),
              !value.tkn.isEmpty else { throw NativeVoiceWireError.malformed }
        if let expires = value.et, Double(expires) <= now.timeIntervalSince1970 + 5 {
            throw NativeVoiceWireError.expired
        }

        var ice: [NativeVoiceIceServer] = []
        if let stun = value.stne, !stun.isEmpty {
            guard voiceIceURI(stun, turn: false) else { throw NativeVoiceWireError.unsupportedEndpoint }
            ice.append(.init(urls: [stun], username: nil, credential: nil))
        }
        let turn = value.trne?.split(separator: ",").map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty } ?? []
        if !turn.isEmpty {
            guard turn.allSatisfy({ voiceIceURI($0, turn: true) }) else {
                throw NativeVoiceWireError.unsupportedEndpoint
            }
            ice.append(.init(urls: turn, username: value.trnu, credential: value.trnp))
        }
        let userID: Int64? = value.trnu
            .flatMap { $0.split(separator: ":", omittingEmptySubsequences: false).last }
            .flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
        return try NativeVoiceInvite(token: value.tkn, endpoint: voiceWsEndpoint(value.wse),
                                     callsUserID: userID, expiresAt: value.et,
                                     isVideo: value.iv ?? false, iceServers: ice)
    }
}

struct NativeVoiceOutgoing: CustomDebugStringConvertible {
    let conversationID: String
    let endpoint: URL
    let callsUserID: Int64
    let externalUserID: Int64?
    var debugDescription: String { "NativeVoiceOutgoing(<redacted>)" }

    private struct CallerPayload: Decodable {
        struct Identity: Decodable {
            let internalID: Int64
            let externalID: Int64?

            enum CodingKeys: String, CodingKey {
                case internalID = "internal"
                case externalID = "external"
            }
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: CodingKeys.self)
                internalID = try box.decode(Int64.self, forKey: .internalID)
                if let value = try? box.decode(Int64.self, forKey: .externalID) {
                    externalID = value
                } else if let value = try? box.decode(String.self, forKey: .externalID) {
                    externalID = Int64(value)
                } else { externalID = nil }
            }
        }
        let endpoint: String
        let id: Identity
    }

    // Opcode 78's internalCallerParams is a JSON string, not a dictionary.
    static func decode(_ reply: Fields, requestedConversationID: String) throws -> NativeVoiceOutgoing {
        guard let raw = reply["internalCallerParams"] as? String,
              raw.utf8.count <= 256 * 1024,
              let value = try? JSONDecoder().decode(CallerPayload.self, from: Data(raw.utf8)),
              value.id.internalID > 0 else { throw NativeVoiceWireError.malformed }
        let id = (reply["conversationId"] as? String) ?? requestedConversationID
        guard !id.isEmpty else { throw NativeVoiceWireError.malformed }
        return try NativeVoiceOutgoing(conversationID: id, endpoint: voiceWsEndpoint(value.endpoint),
                                        callsUserID: value.id.internalID, externalUserID: value.id.externalID)
    }
}

// WS2 URL construction from the SDK, with explicit deployment policy.
// The future native adapter supplies its real, tested media capabilities and
// client identity; these values are deliberately not guessed here.
struct NativeVoiceClientInfo {
    let capabilities: String
    let device: String
    let platform: String
    let clientType: String
    let appVersion: String
    let osVersion: String

    fileprivate var query: [(String, String)] {
        [("version", "5"), ("capabilities", capabilities), ("device", device),
         ("platform", platform), ("clientType", clientType),
         ("appVersion", appVersion), ("osVersion", osVersion)]
    }
}

private func voiceWsURL(_ endpoint: URL, allowedOrigins: Set<NativeVoiceTLSOrigin>,
                        replacements: [(String, String)], preserve: Bool) throws -> URL {
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "wss", parts.user == nil,
          parts.password == nil, parts.fragment == nil,
          let host = parts.host, !host.isEmpty, (1...65535).contains(parts.port ?? 443),
          allowedOrigins.contains(.init(host: host, port: parts.port ?? 443)),
          !replacements.contains(where: { $0.1.isEmpty }) else {
        throw NativeVoiceWireError.unsupportedEndpoint
    }
    let names = Set(replacements.map { $0.0 })
    var pairs: [(String, String)] = []
    if preserve {
        for item in parts.queryItems ?? [] where !names.contains(item.name) {
            // Duplicate authentication fields are ambiguous, reject instead of
            // silently choosing a value.
            guard !pairs.contains(where: { $0.0 == item.name }) else { throw NativeVoiceWireError.malformed }
            pairs.append((item.name, item.value ?? ""))
        }
        guard pairs.contains(where: { $0.0 == "token" && !$0.1.isEmpty }) else {
            throw NativeVoiceWireError.malformed
        }
    }
    pairs.append(contentsOf: replacements)
    let chars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    parts.percentEncodedQuery = try pairs.map { key, value in
        guard let k = key.addingPercentEncoding(withAllowedCharacters: chars),
              let v = value.addingPercentEncoding(withAllowedCharacters: chars) else {
            throw NativeVoiceWireError.malformed
        }
        return "\(k)=\(v)"
    }.joined(separator: "&")
    guard let url = parts.url else { throw NativeVoiceWireError.malformed }
    return url
}

extension NativeVoiceInvite {
    func wsURL(conversationID: String, client: NativeVoiceClientInfo,
               allowedOrigins: Set<NativeVoiceTLSOrigin>, now: Date = Date()) throws -> URL {
        if let expiresAt, Double(expiresAt) <= now.timeIntervalSince1970 + 5 {
            throw NativeVoiceWireError.expired
        }
        guard let ownID = callsUserID, ownID > 0, !conversationID.isEmpty else { throw NativeVoiceWireError.malformed }
        let params = [("userId", String(ownID)), ("entityType", "USER"),
                      ("conversationId", conversationID), ("token", token)] + client.query
        return try voiceWsURL(endpoint, allowedOrigins: allowedOrigins, replacements: params, preserve: false)
    }
}

extension NativeVoiceOutgoing {
    func wsURL(client: NativeVoiceClientInfo, allowedOrigins: Set<NativeVoiceTLSOrigin>) throws -> URL {
        try voiceWsURL(endpoint, allowedOrigins: allowedOrigins,
                       replacements: client.query + [("tgt", "start")], preserve: true)
    }
}

// WS2 IDs refer to the call server's participants, not MAX contact IDs.
struct NativeVoicePeer: Equatable {
    let id: Int64
    let type: String
    let deviceIndex: Int64
}

struct NativeVoiceConnection: Equatable, CustomDebugStringConvertible {
    let topology: String?
    let participants: [NativeVoicePeer]
    let iceServers: [NativeVoiceIceServer]?
    var debugDescription: String { "NativeVoiceConnection(<redacted>)" }

    var isServerRouted: Bool { topology == "SERVER" }
    // A media adapter must not silently treat an SFU/group as a direct 1:1 call.
    func singleDirectPeer(ownID: Int64) -> NativeVoicePeer? {
        guard topology == "DIRECT" || topology == "P2P",
              participants.count == 2, participants.contains(where: { $0.id == ownID }) else { return nil }
        return participants.first(where: { $0.id != ownID })
    }
}

enum NativeVoiceSDPType: String, Equatable { case offer, answer }

enum NativeVoiceTransmission: Equatable, CustomDebugStringConvertible {
    case description(type: NativeVoiceSDPType, sdp: String)
    case candidate(sdp: String, mid: String?, lineIndex: Int64?)
    var debugDescription: String { "NativeVoiceTransmission(<redacted>)" }
}

struct NativeVoiceSignalResponse: CustomDebugStringConvertible {
    let sequence: Int64
    let command: String?
    let isFailure: Bool
    let payload: Fields
    var debugDescription: String { "NativeVoiceSignalResponse(<redacted>)" }
}

enum NativeVoiceSignalFrame: CustomDebugStringConvertible {
    case ping
    case response(NativeVoiceSignalResponse)
    case notification(name: String, payload: Fields)
    case serverError(payload: Fields)
    case ignored
    var debugDescription: String { "NativeVoiceSignalFrame(<redacted>)" }
}

enum NativeVoiceWire {
    static let maxSignalBytes = 1024 * 1024

    // Reject booleans and non-integral IDs/indexes rather than converting them.
    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: number.objCType)) else { return nil }
        return Int64(number.stringValue)
    }

    static func frame(_ text: String) throws -> NativeVoiceSignalFrame {
        guard text.utf8.count <= maxSignalBytes else { throw NativeVoiceWireError.limit }
        if text == "ping" { return .ping }
        if text == "pong" { return .ignored }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let value = object as? Fields else { throw NativeVoiceWireError.malformed }
        switch value["type"] as? String {
        case "response", "error":
            let failure = value["type"] as? String == "error" || value["error"] != nil
            if let seq = integer(value["sequence"]), seq > 0 {
                return .response(.init(sequence: seq, command: value["response"] as? String,
                                       isFailure: failure, payload: value))
            }
            if failure { return .serverError(payload: value) }
            throw NativeVoiceWireError.malformed
        default:
            if let name = value["notification"] as? String, !name.isEmpty {
                return .notification(name: name, payload: value)
            }
            return .ignored
        }
    }

    static func connection(_ value: Fields) -> NativeVoiceConnection? {
        guard value["notification"] as? String == "connection",
              let conversation = value["conversation"] as? Fields,
              let entries = conversation["participants"] as? [Fields] else { return nil }
        let peers = entries.compactMap { row -> NativeVoicePeer? in
            guard let id = integer(row["id"]), id > 0 else { return nil }
            // An absent or empty array means no explicit responder was specified.
            // A present, ill-typed or invalid array must not silently target device 0.
            var type = "USER"
            if let raw = row["responderTypes"] {
                guard let types = raw as? [String], types.allSatisfy({ !$0.isEmpty }) else { return nil }
                if let first = types.first { type = first }
            }
            var index: Int64 = 0
            if let raw = row["responderDeviceIdxs"] {
                guard let values = raw as? [Any] else { return nil }
                let indexes = values.compactMap { integer($0) }
                guard indexes.count == values.count, indexes.allSatisfy({ $0 >= 0 }) else { return nil }
                if let first = indexes.first { index = first }
            }
            return NativeVoicePeer(id: id, type: type, deviceIndex: index)
        }
        // Do not infer direct contact if part of the participant list is corrupt.
        guard peers.count == entries.count, Set(peers.map(\.id)).count == peers.count else { return nil }
        var servers: [NativeVoiceIceServer] = []
        if let raw = value["conversationParams"] {
            guard let params = raw as? Fields else { return nil }
            for key in ["stun", "turn"] {
                guard let entryValue = params[key] else { continue }
                guard let entry = entryValue as? Fields, let rawURLs = entry["urls"] else { return nil }
                let urls: [String]
                if let array = rawURLs as? [String] { urls = array }
                else if let single = rawURLs as? String { urls = [single] }
                else { return nil }
                guard urls.allSatisfy({ voiceIceURI($0, turn: key == "turn") }) else { return nil }
                // An absent/empty advertised set falls back to invitation ICE.
                if !urls.isEmpty {
                    if let username = entry["username"], !(username is String) { return nil }
                    if let credential = entry["credential"], !(credential is String) { return nil }
                    servers.append(.init(urls: urls, username: entry["username"] as? String,
                                         credential: entry["credential"] as? String))
                }
            }
        }
        return .init(topology: conversation["topology"] as? String, participants: peers,
                     iceServers: servers.isEmpty ? nil : servers)
    }

    static func transmitted(_ value: Fields) -> NativeVoiceTransmission? {
        guard value["notification"] as? String == "transmitted-data",
              let body = value["data"] as? Fields else { return nil }
        if let description = body["sdp"] as? Fields {
            guard let raw = description["type"] as? String,
                  let type = NativeVoiceSDPType(rawValue: raw),
                  let sdp = description["sdp"] as? String, !sdp.isEmpty else { return nil }
            return .description(type: type, sdp: sdp)
        }
        if let candidate = body["candidate"] as? Fields {
            guard let line = candidate["candidate"] as? String, !line.isEmpty else { return nil }
            var mid: String?
            if let raw = candidate["sdpMid"] {
                guard let value = raw as? String, !value.isEmpty else { return nil }
                mid = value
            }
            var index: Int64?
            if let raw = candidate["sdpMLineIndex"] {
                guard let value = integer(raw), value >= 0 else { return nil }
                index = value
            }
            guard mid != nil || index != nil else { return nil }
            return .candidate(sdp: line, mid: mid, lineIndex: index)
        }
        return nil
    }
}

// Commands mirror the proven Dart client. Capabilities are supplied by the
// actual media adapter; do not advertise features a native build lacks.
struct NativeVoiceCommand: CustomDebugStringConvertible {
    let name: String
    let extra: Fields
    var debugDescription: String { "NativeVoiceCommand(<redacted>)" }

    static func media(_ name: String, audio: Bool) -> Self {
        .init(name: name, extra: ["mediaSettings": [
            "isAudioEnabled": audio, "isVideoEnabled": false,
            "isScreenSharingEnabled": false, "isAnimojiEnabled": false
        ] as Fields])
    }
    static func accept(audio: Bool = true) -> Self { media("accept-call", audio: audio) }
    static func changeMedia(audio: Bool) -> Self { media("change-media-settings", audio: audio) }
    static func hangup(reason: String = "HUNGUP") -> Self {
        .init(name: "hangup", extra: ["reason": reason])
    }
    static func description(peer: NativeVoicePeer, type: NativeVoiceSDPType,
                            sdp: String, capabilities: String) -> Self {
        .init(name: "transmit-data", extra: [
            "participantId": peer.id, "participantType": peer.type, "deviceIdx": peer.deviceIndex,
            "capabilities": capabilities, "data": ["sdp": ["type": type.rawValue, "sdp": sdp]]
        ])
    }
    static func candidate(peer: NativeVoicePeer, line: String, mid: String, index: Int64) -> Self {
        .init(name: "transmit-data", extra: [
            "participantId": peer.id, "participantType": peer.type, "deviceIdx": peer.deviceIndex,
            "data": ["candidate": ["candidate": line, "sdpMid": mid, "sdpMLineIndex": index] as Fields]
        ])
    }
}

// Own this value inside one signaling actor. The transport must call cancel()
// when a request times out and reset on disconnect. Responses cannot settle an
// unrelated request or settle the same request twice.
struct NativeVoiceRequests {
    private var next: Int64 = 0
    private var pending: [Int64: String] = [:]
    var pendingCount: Int { pending.count }

    mutating func make(_ command: NativeVoiceCommand) throws -> (sequence: Int64, text: String) {
        guard pending.count < 128, next < Int64.max else { throw NativeVoiceWireError.limit }
        guard !command.name.isEmpty else { throw NativeVoiceWireError.malformed }
        var packet = command.extra
        let sequence = next + 1
        packet["command"] = command.name
        packet["sequence"] = sequence
        guard JSONSerialization.isValidJSONObject(packet) else { throw NativeVoiceWireError.malformed }
        let data = try JSONSerialization.data(withJSONObject: packet)
        guard data.count <= NativeVoiceWire.maxSignalBytes else { throw NativeVoiceWireError.limit }
        next = sequence
        pending[sequence] = command.name
        return (sequence, String(decoding: data, as: UTF8.self))
    }

    enum Completion: Equatable { case ignored, success, failure }
    mutating func complete(_ response: NativeVoiceSignalResponse) -> Completion {
        guard let expected = pending[response.sequence] else { return .ignored }
        if let actual = response.command, actual != expected { return .ignored }
        guard response.isFailure || response.command != nil else { return .ignored }
        pending.removeValue(forKey: response.sequence)
        return response.isFailure ? .failure : .success
    }
    mutating func cancel(sequence: Int64) { pending.removeValue(forKey: sequence) }
    mutating func reset() { pending.removeAll() }
}
