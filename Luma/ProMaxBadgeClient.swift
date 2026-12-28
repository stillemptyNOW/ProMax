import Foundation

/// Every identifier is from the separate ProMax contract. No MAX account,
/// chats, contacts, phone, message, device profile or credentials accepted.
enum ProMaxBadgeRoute: String, Equatable {
    case challenge = "/v1/auth/challenge", prove = "/v1/auth/prove", logout = "/v1/auth/logout"
    case consent = "/v1/badge/consent", invite = "/v1/badge/invite", redeem = "/v1/badge/redeem"
    case lookup = "/v1/badge/lookup", revoke = "/v1/badge/revoke-recipient", leave = "/v1/badge/leave"
}

enum ProMaxBadgeClientError: Error { case unavailable, denied, malformed, stale, uncertain }

struct ProMaxBadgeWireResponse: CustomDebugStringConvertible {
    let status: Int
    let body: Data
    var debugDescription: String { "ProMaxBadgeWireResponse(<redacted>)" }
}

@MainActor protocol ProMaxBadgeTransport: AnyObject {
    var audience: String { get }
    func post(_ route: ProMaxBadgeRoute, body: Data, bearer: String?) async throws -> ProMaxBadgeWireResponse
}

protocol ProMaxBadgeSigner {
    var publicKey: String { get }
    func sign(_ proof: ProMaxAuthChallengeGate.Proof) throws -> String
}

/// The exact reviewed service emits flat ASCII JSON with no escaped values.
/// Reject duplicates, extra keys, wrong lexical number type, non-ASCII and
/// malformed strings before interpreting them. Never parse generic server text.
enum ProMaxBadgeWire {
    enum Atom: Equatable { case string(String), integer(Int), boolean(Bool), null }
    static func object(_ data: Data, keys: Set<String>) -> [String:Atom]? {
        guard data.count <= 1024, data.allSatisfy({ $0 < 128 }),
              let parsed = try? JSONSerialization.jsonObject(with:data) as? [String:Any], Set(parsed.keys) == keys,
              let raw = String(data:data,encoding:.ascii) else { return nil }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.first == "{", text.last == "}" else { return nil }
        let inner = text.dropFirst().dropLast()
        var values: [String:Atom] = [:]
        if !inner.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            for field in inner.split(separator:",",omittingEmptySubsequences:false) {
                let parts = field.split(separator:":",omittingEmptySubsequences:false)
                guard parts.count == 2, let key = string(parts[0]), values[key] == nil else { return nil }
                let value = parts[1].trimmingCharacters(in:.whitespacesAndNewlines)
                if let string = string(parts[1]) { values[key] = .string(string) }
                else if value == "true" { values[key] = .boolean(true) }
                else if value == "false" { values[key] = .boolean(false) }
                else if value == "null" { values[key] = .null }
                else if let n = Int(value), n >= 0, String(n) == value { values[key] = .integer(n) }
                else { return nil }
            }
        }
        return Set(values.keys) == keys ? values : nil
    }
    private static func string(_ value: Substring) -> String? {
        let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.first == "\"", text.last == "\"", text.count >= 2 else { return nil }
        let unquoted = String(text.dropFirst().dropLast())
        guard !unquoted.isEmpty, unquoted.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0)
        }) else { return nil }
        return unquoted
    }
    static func body(_ fields: [String:Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys])
    }
    static func string(_ object: [String:Atom], _ key: String) -> String? {
        if case .string(let value)? = object[key] { return value }; return nil
    }
    static func invite(_ value: String) -> Bool { ProMaxBadgeContract.decode(value,count:24) != nil }
    static func bearer(_ value: String) -> Bool { ProMaxBadgeContract.decode(value,count:32) != nil }
}

/// Single interactive possession/session owner. All async responses carry an
/// exact local epoch/nonce, and never automatically retry mutations. Tokens,
/// raw challenge and signatures never persist or appear in status strings.
@MainActor final class ProMaxBadgeClient {
    private struct Session: CustomStringConvertible, CustomDebugStringConvertible {
        var description: String { "ProMaxBadgeSession(<redacted>)" }
        var debugDescription: String { description }
        let identity: String
        let bearer: String
        let issued: TimeInterval
        let expires: TimeInterval
    }
    private let transport: any ProMaxBadgeTransport
    private let now: () -> TimeInterval
    private var scope: UUID?
    private var pending: UUID?
    private var session: Session?
    private var gate = ProMaxAuthChallengeGate()
    private var policy = ProMaxBadgePolicy()
    private var relationships = Set<String>()
    private(set) var enrolledIdentity: String?
    var consent: Bool {
        guard let scope, (try? liveSession(scope)) != nil else { return false }
        return policy.consent
    }

    init(transport: any ProMaxBadgeTransport, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport; self.now = now
    }
    /// Scope is a new local enrollment/UI epoch. Never an actual MAX ID.
    func bindIndependentScope(_ next: UUID?) {
        guard next != scope else { return }
        reset(); scope = next
    }
    private func reset() {
        pending = nil; session = nil; gate.invalidate(); policy.reset()
        relationships.removeAll(); enrolledIdentity = nil
    }
    func connectionLost(current: UUID) {
        guard scope == current else { return }
        reset()
    }
    private func begin(_ current: UUID) throws -> UUID {
        guard !Task.isCancelled, scope == current, pending == nil else { throw ProMaxBadgeClientError.stale }
        let id = UUID(); pending = id; return id
    }
    private func finish(_ id: UUID) { if pending == id { pending = nil } }
    private func check(_ id: UUID, _ current: UUID) throws {
        guard !Task.isCancelled, pending == id, scope == current else { throw ProMaxBadgeClientError.stale }
    }
    private func liveSession(_ current: UUID) throws -> Session {
        guard scope == current, let session, now().isFinite, now() >= session.issued, now() < session.expires else { throw ProMaxBadgeClientError.denied }
        return session
    }
    private func send(_ route: ProMaxBadgeRoute, _ fields: [String:Any], bearer: String?,
                      id:UUID, current:UUID, status:Int) async throws -> Data {
        try check(id,current)
        let data = try ProMaxBadgeWire.body(fields)
        let limit = route.rawValue.hasPrefix("/v1/auth/") ? 1024 : 256
        guard data.count <= limit, bearer.map(ProMaxBadgeWire.bearer) ?? true else { throw ProMaxBadgeClientError.malformed }
        let reply: ProMaxBadgeWireResponse
        do { reply = try await transport.post(route,body:data,bearer:bearer) }
        catch { if scope == current && pending == id { connectionLost(current:current) }; throw ProMaxBadgeClientError.uncertain }
        // A cancelled request may already have mutated the service. Invalidate
        // only its own still-current session, never a later enrollment.
        if Task.isCancelled, scope == current, pending == id {
            connectionLost(current:current); throw ProMaxBadgeClientError.uncertain
        }
        try check(id,current)
        guard reply.status == status, reply.body.count <= limit, status != 204 || reply.body.isEmpty else {
            if scope == current && pending == id { connectionLost(current:current) }
            throw ProMaxBadgeClientError.denied
        }
        return reply.body
    }
    /// Explicit new/returning independent identity; never automatic login on
    /// MAX authentication. Caller must separately request key creation.
    func authenticateExplicitly(_ purpose: ProMaxBadgeContract.Purpose, identity: String?,
                                signer: any ProMaxBadgeSigner, current: UUID) async throws -> String? {
        if scope == current && purpose != .delete && session != nil && (try? liveSession(current)) == nil {
            connectionLost(current:current)
        }
        let id = try begin(current); defer { finish(id) }
        let started = now()
        let bearer = purpose == .delete ? try liveSession(current).bearer : nil
        if purpose == .delete, identity != session?.identity { throw ProMaxBadgeClientError.denied }
        if purpose != .delete && session != nil { throw ProMaxBadgeClientError.denied }
        guard let attempt = gate.begin(scope:current,purpose:purpose,identity:identity,publicKey:signer.publicKey,now:started) else { throw ProMaxBadgeClientError.malformed }
        defer { if pending == id { gate.invalidate() } }
        let fields: [String:Any] = ["purpose":purpose.rawValue,"identity":identity.map { $0 as Any } ?? NSNull(),"public_key":signer.publicKey]
        let raw = try await send(.challenge,fields,bearer:bearer,id:id,current:current,status:200)
        guard let obj = ProMaxBadgeWire.object(raw,keys:["challenge","audience","ttl"]),
              let challenge = ProMaxBadgeWire.string(obj,"challenge"), let audience = ProMaxBadgeWire.string(obj,"audience"),
              obj["ttl"] == .integer(120),
              let proof = gate.consume(attempt,currentScope:current,challenge:challenge,audience:audience,ttl:120,now:now(),expectedAudience:transport.audience) else { throw ProMaxBadgeClientError.malformed }
        try check(id,current)
        let signature = try signer.sign(proof)
        let signatureSize = signature.utf8.count * 6 / 8
        guard (8...72).contains(signatureSize),ProMaxBadgeContract.decode(signature,count:signatureSize) != nil else { throw ProMaxBadgeClientError.malformed }
        var signed = fields; signed["challenge"] = challenge; signed["signature"] = signature
        // For deletion always hide locally before any remotely uncertain action.
        if purpose == .delete { policy.reset(); relationships.removeAll(); session = nil; enrolledIdentity = nil }
        let result = try await send(.prove,signed,bearer:bearer,id:id,current:current,status:purpose == .delete ? 204 : 200)
        if purpose == .delete { return nil }
        guard let obj = ProMaxBadgeWire.object(result,keys:["identity","session","ttl","scope"]),
              let owner = ProMaxBadgeWire.string(obj,"identity"), ProMaxBadgeContract.identity(owner),
              purpose == .register || owner == identity, let token = ProMaxBadgeWire.string(obj,"session"),ProMaxBadgeWire.bearer(token),
              obj["ttl"] == .integer(900), obj["scope"] == .string("promax.badge.v1"), now() >= started, now() < started + 900 else { throw ProMaxBadgeClientError.malformed }
        try check(id,current)
        session = Session(identity:owner,bearer:token,issued:started,expires:started+900); enrolledIdentity = owner
        policy.bind(.init(viewer:owner,epoch:current)); relationships.removeAll()
        return owner
    }
    func confirmConsent(_ value: Bool,current: UUID) async throws {
        // Local opt-out must hide immediately, even during an uncertain prior
        // mutation. In that case do not race a second remote mutation: require
        // fresh login and an explicit retry of the remote consent change.
        guard scope == current else { throw ProMaxBadgeClientError.stale }
        if !value && pending != nil { connectionLost(current:current); throw ProMaxBadgeClientError.uncertain }
        let id = try begin(current); defer { finish(id) }
        let s = try liveSession(current), binding = ProMaxBadgePolicy.Scope(viewer:s.identity,epoch:current)
        if !value { policy.confirmedConsent(false,scope:binding); relationships.removeAll() }
        _ = try await send(.consent,["enabled":value],bearer:s.bearer,id:id,current:current,status:204)
        try check(id,current); policy.confirmedConsent(value,scope:binding)
    }
    /// Explicit independent ProMax recipient, never contact discovery.
    func inviteExplicitly(_ recipient:String,current:UUID) async throws -> String {
        let id = try begin(current); defer { finish(id) }
        let s = try liveSession(current)
        guard consent, ProMaxBadgeContract.identity(recipient), recipient != s.identity else { throw ProMaxBadgeClientError.denied }
        let raw = try await send(.invite,["recipient":recipient],bearer:s.bearer,id:id,current:current,status:200)
        guard let obj=ProMaxBadgeWire.object(raw,keys:["token"]),let token=ProMaxBadgeWire.string(obj,"token"),ProMaxBadgeWire.invite(token) else { throw ProMaxBadgeClientError.malformed }
        return token
    }
    func redeemExplicitly(_ token:String,current:UUID) async throws -> String {
        let id = try begin(current); defer { finish(id) }
        let s = try liveSession(current)
        guard consent, ProMaxBadgeWire.invite(token) else { throw ProMaxBadgeClientError.denied }
        let raw = try await send(.redeem,["token":token],bearer:s.bearer,id:id,current:current,status:200)
        guard let obj=ProMaxBadgeWire.object(raw,keys:["owner"]),let owner=ProMaxBadgeWire.string(obj,"owner"),ProMaxBadgeContract.identity(owner),owner != s.identity else { throw ProMaxBadgeClientError.malformed }
        try check(id,current); relationships.insert(owner); return owner
    }
    func lookupRedeemed(_ owner:String,current:UUID) async throws {
        let id = try begin(current); defer { finish(id) }
        let s = try liveSession(current), binding = ProMaxBadgePolicy.Scope(viewer:s.identity,epoch:current)
        guard relationships.contains(owner),let ticket=policy.begin(owner:owner,scope:binding,online:true,now:now()) else { throw ProMaxBadgeClientError.denied }
        let raw = try await send(.lookup,["owner":owner],bearer:s.bearer,id:id,current:current,status:200)
        try check(id,current); policy.accept(ticket,json:raw,online:true,now:now())
        guard policy.visible(owner:owner,scope:binding,online:true,now:now()) else { throw ProMaxBadgeClientError.malformed }
    }
    func visibleForRedeemedIdentity(_ owner:String,current:UUID,online:Bool) -> Bool {
        guard scope == current else { return false }
        guard online else { connectionLost(current:current); return false }
        guard let s = try? liveSession(current),relationships.contains(owner) else { return false }
        return policy.visible(owner:owner,scope:.init(viewer:s.identity,epoch:current),online:true,now:now())
    }
    func revokeExplicitly(_ recipient:String,current:UUID) async throws {
        let id=try begin(current); defer { finish(id) };let s=try liveSession(current)
        guard ProMaxBadgeContract.identity(recipient),recipient != s.identity else { throw ProMaxBadgeClientError.denied }
        _ = try await send(.revoke,["recipient":recipient],bearer:s.bearer,id:id,current:current,status:204)
    }
    func leaveExplicitly(_ owner:String,current:UUID) async throws {
        let id=try begin(current);defer { finish(id) };let s=try liveSession(current)
        guard relationships.remove(owner) != nil else { throw ProMaxBadgeClientError.denied }
        policy.invalidateLease(); _ = try await send(.leave,["owner":owner],bearer:s.bearer,id:id,current:current,status:204)
    }
    func logoutExplicitly(current:UUID) async throws {
        guard scope == current else { throw ProMaxBadgeClientError.stale }
        if pending != nil { connectionLost(current:current); throw ProMaxBadgeClientError.uncertain }
        let id=try begin(current);defer { finish(id) };let s=try liveSession(current)
        policy.reset();relationships.removeAll();session=nil;enrolledIdentity=nil
        _ = try await send(.logout,[:],bearer:s.bearer,id:id,current:current,status:204)
    }
}
