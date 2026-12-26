import Foundation
import CryptoKit

// Wire contract for the existing owner-run Web Push -> APNs relay.
// The caller must supply its trusted HTTPS origin and enrollment secret.
// This layer performs no network requests and contains no credentials.
// A future transport must deny redirects before sending any authorization header,
// use ephemeral storage, and enforce the response-size limit while reading.
enum PushRelayContractError: Error, Equatable {
    case invalidOrigin
    case invalidToken
    case invalidSecret
    case invalidSubscription
    case malformedResponse
    case unexpectedStatus(Int)
}

enum PushAPNSEnvironment: String, Codable {
    case sandbox
    case production

    init?(entitlement: String) {
        switch entitlement {
        case "development": self = .sandbox
        case "production": self = .production
        default: return nil
        }
    }
}

struct PushRelayContract {
    enum Readiness: Equatable {
        case configured
        case awaitingAPNs
    }

    struct Registration: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        let id: String
        let endpoint: String
        let publicKey: String
        let authKey: String
        var description: String { "PushRelayRegistration(<redacted>)" }
        var debugDescription: String { description }
    }

    private struct HealthResponse: Decodable {
        let service: String
        let deliveryReady: Bool
        let status: String
    }

    private struct RegisterBody: Encodable {
        let apnsToken: String
        let environment: PushAPNSEnvironment
    }

    private struct RegisterResponse: Decodable {
        let id: String
        let endpoint: String
        let p256dh: String
        let auth: String
    }

    let origin: URL
    private static let maximumResponseBytes = 16_384

    init(origin text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 2048,
              let parts = URLComponents(string: trimmed),
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              let normalized = Self.normalizedOrigin(parts) else {
            throw PushRelayContractError.invalidOrigin
        }
        origin = normalized
    }

    func healthRequest() -> URLRequest {
        makeRequest(path: ["health"], method: "GET")
    }

    func registrationRequest(deviceToken: Data, environment: PushAPNSEnvironment,
                             enrollmentSecret: String) throws -> URLRequest {
        // The relay accepts 64...512 hexadecimal characters. APNs token lengths can vary.
        guard (32...256).contains(deviceToken.count) else { throw PushRelayContractError.invalidToken }
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        var request = makeRequest(path: ["v1", "subscriptions"], method: "POST")
        try Self.authorize(&request, secret: enrollmentSecret)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(RegisterBody(apnsToken: hex, environment: environment))
        return request
    }

    func unregisterRequest(subscriptionID: String, enrollmentSecret: String) throws -> URLRequest {
        guard Self.validID(subscriptionID) else { throw PushRelayContractError.invalidSubscription }
        var request = makeRequest(path: ["v1", "subscriptions", subscriptionID], method: "DELETE")
        try Self.authorize(&request, secret: enrollmentSecret)
        return request
    }

    func parseHealth(_ data: Data, statusCode: Int) throws -> Readiness {
        let response: HealthResponse = try Self.parse(data, statusCode: statusCode)
        guard response.service == "ProMax push" else { throw PushRelayContractError.malformedResponse }
        if response.deliveryReady && response.status == "configured" { return .configured }
        if !response.deliveryReady && response.status == "awaiting_apns" { return .awaitingAPNs }
        throw PushRelayContractError.malformedResponse
    }

    func parseRegistration(_ data: Data, statusCode: Int) throws -> Registration {
        let response: RegisterResponse = try Self.parse(data, statusCode: statusCode)
        // The server creates a 43-character base64url id and /webpush/{id} URL.
        // Never allow an arbitrary supplied endpoint or forward enrollment credentials to it.
        guard Self.validID(response.id),
              response.endpoint.utf8.count <= 4096,
              let parts = URLComponents(string: response.endpoint),
              Self.normalizedOrigin(parts) == origin,
              parts.percentEncodedPath == "/webpush/\(response.id)",
              let key = Self.decodeCanonicalBase64URL(response.p256dh), key.count == 65,
              (try? P256.KeyAgreement.PublicKey(x963Representation: key)) != nil,
              let auth = Self.decodeCanonicalBase64URL(response.auth), auth.count == 16 else {
            throw PushRelayContractError.invalidSubscription
        }
        return Registration(id: response.id, endpoint: response.endpoint,
                            publicKey: response.p256dh, authKey: response.auth)
    }

    func confirmUnregistered(statusCode: Int) throws {
        guard statusCode == 204 else { throw PushRelayContractError.unexpectedStatus(statusCode) }
    }

    private func makeRequest(path: [String], method: String) -> URLRequest {
        let url = path.reduce(origin) { $0.appendingPathComponent($1) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    private static func authorize(_ request: inout URLRequest, secret: String) throws {
        let bytes = secret.utf8
        // Prevent header injection and accidental transmission of whitespace-delimited tokens.
        guard (32...1024).contains(bytes.count), bytes.allSatisfy({ (33...126).contains($0) }) else {
            throw PushRelayContractError.invalidSecret
        }
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
    }

    private static func normalizedOrigin(_ parts: URLComponents) -> URL? {
        guard parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = host.lowercased()
        origin.port = parts.port == 443 ? nil : parts.port
        return origin.url
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 43 && value.utf8.allSatisfy(isBase64URLByte)
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) ||
        (48...57).contains(byte) || byte == 45 || byte == 95
    }

    private static func decodeCanonicalBase64URL(_ value: String) -> Data? {
        guard !value.isEmpty, value.utf8.allSatisfy(isBase64URLByte) else { return nil }
        let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let decoded = Data(base64Encoded: padded),
              decoded.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == value else { return nil }
        return decoded
    }

    private static func parse<T: Decodable>(_ data: Data, statusCode: Int) throws -> T {
        guard statusCode == 200 else { throw PushRelayContractError.unexpectedStatus(statusCode) }
        guard data.count <= maximumResponseBytes,
              let response = try? JSONDecoder().decode(T.self, from: data) else {
            throw PushRelayContractError.malformedResponse
        }
        return response
    }
}

// Save the pending record to the account's Keychain entry BEFORE a network request.
// On timeout keep it (the server may have applied the operation). Persist the
// acknowledged state only after the matching response and session-generation check.
// This journal never receives the enrollment secret, APNs token or Web Push keys.
enum PushSubscriptionJournal {
    enum JournalError: Error, Equatable {
        case malformedRecord
        case alreadyBound
        case notBound
        case staleOperation
    }

    enum Phase: String, Codable {
        case subscribePending
        case active
        case unsubscribePending
    }

    struct Record: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        let version: Int
        let endpoint: String
        let phase: Phase
        let operationID: UUID?
        var description: String { "PushSubscriptionRecord(<redacted>)" }
        var debugDescription: String { description }

        fileprivate init(endpoint: String, phase: Phase, operationID: UUID? = nil) {
            version = 1
            self.endpoint = endpoint
            self.phase = phase
            self.operationID = operationID
        }
    }

    static func decode(_ stored: String?) throws -> Record? {
        guard let stored else { return nil }
        guard stored.utf8.count <= 8192 else { throw JournalError.malformedRecord }
        // Older versions only saved an Apple Web Push endpoint after successful registration.
        if stored.range(of: "^https://web\\.push\\.apple\\.com/[a-zA-Z0-9_/-]{12,2048}$",
                        options: .regularExpression) != nil {
            let legacy = Record(endpoint: stored, phase: .active)
            guard isValid(legacy) else { throw JournalError.malformedRecord }
            return legacy
        }
        guard let record = try? JSONDecoder().decode(Record.self, from: Data(stored.utf8)),
              isValid(record) else { throw JournalError.malformedRecord }
        return record
    }

    static func encode(_ record: Record?) throws -> String? {
        guard let record else { return nil }
        guard isValid(record) else { throw JournalError.malformedRecord }
        return String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
    }

    // The caller must first validate the endpoint against the chosen push channel's policy.
    static func beginSubscribe(endpoint: String, current: Record?) throws -> Record {
        guard current == nil else { throw JournalError.alreadyBound }
        let record = Record(endpoint: endpoint, phase: .subscribePending, operationID: UUID())
        guard isValid(record) else { throw JournalError.malformedRecord }
        return record
    }

    static func acknowledgeSubscribe(_ operation: Record, current: Record?) throws -> Record {
        guard isValid(operation), operation.phase == .subscribePending, current == operation else {
            throw JournalError.staleOperation
        }
        return Record(endpoint: operation.endpoint, phase: .active)
    }

    // Pending subscribe is also removable; retrying removal retains the same endpoint.
    static func beginUnsubscribe(current: Record?) throws -> Record {
        guard let current else { throw JournalError.notBound }
        guard isValid(current) else { throw JournalError.malformedRecord }
        return Record(endpoint: current.endpoint, phase: .unsubscribePending, operationID: UUID())
    }

    static func acknowledgeUnsubscribe(_ operation: Record, current: Record?) throws -> Record? {
        guard isValid(operation), operation.phase == .unsubscribePending, current == operation else {
            throw JournalError.staleOperation
        }
        return nil
    }

    private static func isValid(_ record: Record) -> Bool {
        guard record.version == 1, record.endpoint.utf8.count <= 4096,
              !record.endpoint.utf8.contains(where: { $0 <= 32 || $0 == 127 }),
              let parts = URLComponents(string: record.endpoint),
              parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.percentEncodedPath.isEmpty else { return false }
        return (record.phase == .active) == (record.operationID == nil)
    }
}
