import Foundation
import CoreFoundation

/// ProMax-owned identities only. Nothing from MAX may enter this contract.
enum ProMaxBadgeContract {
    static func identity(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 35 && bytes.prefix(3).elementsEqual("pm_".utf8)
            && bytes.dropFirst(3).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func decode(_ value:String, count:Int) -> Data? {
        guard value.utf8.count == (count*8+5)/6, value.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        let standard = value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        guard let data = Data(base64Encoded:standard + String(repeating:"=",count:(4-standard.count%4)%4)),
              data.count == count, encode(data) == value else { return nil }
        return data
    }
    enum Purpose: String { case register, login, delete }
    static let audience = "promax.badge.local-v1"
    /// Exact ASCII transcript of the separately reviewed challenge protocol.
    static func transcript(purpose:Purpose, identity id:String?, publicKey:String, challenge:String,
                           audience value:String, ttl:Int, expectedAudience:String = ProMaxBadgeContract.audience) -> Data? {
        guard value == expectedAudience, validAudience(expectedAudience), ttl == 120,
              let key = decode(publicKey,count:65), key.first == 4,
              decode(challenge,count:32) != nil else { return nil }
        if purpose == .register { guard id == nil else { return nil } }
        else { guard let id, identity(id) else { return nil } }
        return Data(["ProMax-Auth-v1",expectedAudience,purpose.rawValue,id ?? "-",publicKey,challenge].joined(separator:"\n").utf8)
    }
    static func validAudience(_ value:String) -> Bool {
        !value.isEmpty && value.utf8.count <= 120 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0)
        }
    }
    /// Exact schema, no unknown fields, wrong variants or numeric/boolean confusion.
    static func supportedLease(_ json: Data) -> Bool {
        guard json.count <= 256, let object = try? JSONSerialization.jsonObject(with:json) as? [String:Any],
              Set(object.keys) == Set(["kind","color","max_mapping_verified","ttl"]),
              object["kind"] as? String == "promax-fox", object["color"] as? String == "white",
              let mapped = object["max_mapping_verified"] as? NSNumber,
              CFGetTypeID(mapped) == CFBooleanGetTypeID(), !mapped.boolValue,
              let ttl = object["ttl"] as? NSNumber, CFGetTypeID(ttl) != CFBooleanGetTypeID(),
              ["i","s","l","q","I","S","L","Q"].contains(String(cString:ttl.objCType)),
              ttl.intValue == 30 else { return false }
        // JSONSerialization can normalize 30.0 to an integer NSNumber and duplicate
        // keys to one field. Validate the original lexical schema too; the server's
        // fixed response has no escapes/extra fields; accept any order/whitespace.
        let text = String(decoding:json,as:UTF8.self).filter { !$0.isWhitespace }
        let pairs = text.dropFirst().dropLast().split(separator:",",omittingEmptySubsequences:false)
        return text.first == "{" && text.last == "}" && pairs.count == 4
            && Set(pairs.map(String.init)) == Set([
                "\"kind\":\"promax-fox\"","\"color\":\"white\"",
                "\"max_mapping_verified\":false","\"ttl\":30"])
    }
}

/// Pure request/lease policy. UUID is local view/account epoch, never sent.
struct ProMaxBadgePolicy {
    struct Scope: Equatable { let viewer: String; let epoch: UUID }
    struct Ticket: Equatable { fileprivate let nonce: UUID; fileprivate let scope: Scope; fileprivate let owner: String; fileprivate let deadline: TimeInterval }
    private(set) var scope: Scope?
    private(set) var consent = false
    private var pending: Ticket?
    private var lease: Ticket?
    mutating func bind(_ next: Scope?) {
        guard next != scope else { return }
        reset()
        scope = next.flatMap { ProMaxBadgeContract.identity($0.viewer) ? $0 : nil }
    }
    mutating func confirmedConsent(_ enabled:Bool,scope expected:Scope) {
        guard expected == scope else { return }
        consent = enabled
        if !enabled { invalidateLease() }
    }
    mutating func begin(owner:String,scope expected:Scope,online:Bool,now:TimeInterval) -> Ticket? {
        invalidateLease()
        guard online, consent, expected == scope, ProMaxBadgeContract.identity(owner),
              owner != expected.viewer, now.isFinite, now >= 0 else { return nil }
        let new = Ticket(nonce:UUID(),scope:expected,owner:owner,deadline:now+30)
        pending = new
        return new
    }
    mutating func accept(_ ticket:Ticket,json:Data,online:Bool,now:TimeInterval) {
        guard pending == ticket else { return }
        pending = nil
        guard online, consent, scope == ticket.scope, now.isFinite, now >= ticket.deadline-30,
              now < ticket.deadline, ProMaxBadgeContract.supportedLease(json) else { lease = nil; return }
        lease = ticket
    }
    func visible(owner:String,scope expected:Scope,online:Bool,now:TimeInterval) -> Bool {
        guard online, consent, scope == expected, let lease, lease.scope == expected,
              lease.owner == owner, now.isFinite, now >= lease.deadline-30 else { return false }
        return now < lease.deadline
    }
    /// Native adapter must call on each connectivity failure, not merely hide a badge.
    mutating func connectionLost() { invalidateLease() }
    mutating func invalidateLease() { pending = nil; lease = nil }
    mutating func reset() { invalidateLease(); consent = false; scope = nil }
}

/// Client challenge lifecycle. It creates no key, session, or network request.
/// Each attempt is bound to the local UI/account epoch and single use; a
/// malformed response consumes the attempt instead of becoming a retry.
struct ProMaxAuthChallengeGate {
    struct Attempt:Equatable {
        fileprivate let nonce:UUID
        let scope:UUID
        let purpose:ProMaxBadgeContract.Purpose
        let identity:String?
        let publicKey:String
        fileprivate let started:TimeInterval
    }
    struct Proof {
        let publicKey:String
        let transcript:Data
        fileprivate init(publicKey:String,transcript:Data) { self.publicKey=publicKey; self.transcript=transcript }
    }
    private var active:Attempt?
    mutating func begin(scope:UUID,purpose:ProMaxBadgeContract.Purpose,identity:String?,
                        publicKey:String,now:TimeInterval) -> Attempt? {
        invalidate()
        guard now.isFinite,now >= 0, let key=ProMaxBadgeContract.decode(publicKey,count:65),key.first == 4 else { return nil }
        if purpose == .register { guard identity == nil else { return nil } }
        else { guard let identity,ProMaxBadgeContract.identity(identity) else { return nil } }
        let attempt=Attempt(nonce:UUID(),scope:scope,purpose:purpose,identity:identity,publicKey:publicKey,started:now)
        active=attempt
        return attempt
    }
    mutating func consume(_ attempt:Attempt,currentScope:UUID,challenge:String,audience:String,
                          ttl:Int,now:TimeInterval,expectedAudience:String = ProMaxBadgeContract.audience) -> Proof? {
        guard active == attempt else { return nil }
        invalidate()
        guard currentScope == attempt.scope,now.isFinite,now>=attempt.started,now-attempt.started<120,
              let data=ProMaxBadgeContract.transcript(purpose:attempt.purpose,identity:attempt.identity,
                     publicKey:attempt.publicKey,challenge:challenge,audience:audience,ttl:ttl,expectedAudience:expectedAudience) else { return nil }
        return Proof(publicKey:attempt.publicKey,transcript:data)
    }
    mutating func invalidate() { active=nil }
}
