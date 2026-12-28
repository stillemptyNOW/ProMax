import XCTest
import CryptoKit
@testable import ProMax

final class ProMaxBadgePolicyTests:XCTestCase {
    let viewer = "pm_11111111111111111111111111111111"
    let owner = "pm_22222222222222222222222222222222"
    let exact = Data(#"{"kind":"promax-fox","color":"white","max_mapping_verified":false,"ttl":30}"#.utf8)
    func testCanonicalChallengeContract() {
        let key = ProMaxBadgeContract.encode(Data([4])+Data(repeating:1,count:64))
        let nonce = ProMaxBadgeContract.encode(Data(repeating:2,count:32))
        XCTAssertEqual(key.count,87)
        XCTAssertEqual(nonce.count,43)
        let expected = ["ProMax-Auth-v1","promax.badge.local-v1","register","-",key,nonce].joined(separator:"\n")
        XCTAssertEqual(ProMaxBadgeContract.transcript(purpose:.register,identity:nil,publicKey:key,
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120),Data(expected.utf8))
        XCTAssertNil(ProMaxBadgeContract.transcript(purpose:.register,identity:viewer,publicKey:key,
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120))
        XCTAssertNil(ProMaxBadgeContract.transcript(purpose:.login,identity:"902",publicKey:key,
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120))
        XCTAssertNil(ProMaxBadgeContract.transcript(purpose:.login,identity:viewer,publicKey:key+"=",
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120))
        XCTAssertNil(ProMaxBadgeContract.transcript(purpose:.login,identity:viewer,publicKey:key,
            challenge:nonce,audience:"untrusted",ttl:120))
        XCTAssertNil(ProMaxBadgeContract.transcript(purpose:.login,identity:viewer,publicKey:key,
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:121))
        XCTAssertNotNil(ProMaxBadgeContract.transcript(purpose:.delete,identity:viewer,publicKey:key,
            challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120))
    }
    func testOfficialCryptoKitProofEphemeralNoKeychain() throws {
        let key = P256.Signing.PrivateKey()
        let signer = ProMaxBadgeCredential(signingKey:key)
        let nonce = ProMaxBadgeContract.encode(Data(repeating:9,count:32))
        var gate=ProMaxAuthChallengeGate()
        let scope=UUID()
        let attempt=try XCTUnwrap(gate.begin(scope:scope,purpose:.register,identity:nil,publicKey:signer.publicKey,now:0))
        let proof=try XCTUnwrap(gate.consume(attempt,currentScope:scope,challenge:nonce,
                                               audience:ProMaxBadgeContract.audience,ttl:120,now:1))
        let encoded = try signer.sign(proof)
        let padded = encoded.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        let der = try XCTUnwrap(Data(base64Encoded:padded + String(repeating:"=",count:(4-padded.count%4)%4)))
        XCTAssertEqual(ProMaxBadgeContract.encode(der),encoded)
        let signature = try P256.Signing.ECDSASignature(derRepresentation:der)
        let transcript = try XCTUnwrap(ProMaxBadgeContract.transcript(purpose:.register,identity:nil,
            publicKey:signer.publicKey,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120))
        XCTAssertTrue(key.publicKey.isValidSignature(signature,for:transcript))
        XCTAssertFalse(key.publicKey.isValidSignature(signature,for:transcript + Data([10])))
        XCTAssertThrowsError(try ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey()).sign(proof))
    }
    func testChallengeLifecycleNoReplaysOrStaleScope() throws {
        var gate=ProMaxAuthChallengeGate()
        let key=ProMaxBadgeContract.encode(Data([4])+Data(repeating:1,count:64))
        let nonce=ProMaxBadgeContract.encode(Data(repeating:2,count:32))
        let a=UUID(), b=UUID(), a2=UUID()
        let old=try XCTUnwrap(gate.begin(scope:a,purpose:.register,identity:nil,publicKey:key,now:0))
        gate.invalidate()
        let fresh=try XCTUnwrap(gate.begin(scope:a2,purpose:.login,identity:viewer,publicKey:key,now:2))
        XCTAssertNil(gate.consume(old,currentScope:a2,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:3))
        XCTAssertNil(gate.consume(fresh,currentScope:b,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:3))
        XCTAssertNil(gate.consume(fresh,currentScope:a2,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:4))
        let expired=try XCTUnwrap(gate.begin(scope:a,purpose:.delete,identity:viewer,publicKey:key,now:10))
        XCTAssertNil(gate.consume(expired,currentScope:a,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:130))
        let valid=try XCTUnwrap(gate.begin(scope:a,purpose:.delete,identity:viewer,publicKey:key,now:140))
        XCTAssertNotNil(gate.consume(valid,currentScope:a,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:141))
        XCTAssertNil(gate.consume(valid,currentScope:a,challenge:nonce,audience:ProMaxBadgeContract.audience,ttl:120,now:141))
        XCTAssertNil(gate.begin(scope:a,purpose:.delete,identity:nil,publicKey:key,now:140))
    }
    func testLeaseSchemaCannotMintTrustOrMapping() {
        XCTAssertTrue(ProMaxBadgeContract.supportedLease(exact))
        let plain=String(decoding:exact,as:UTF8.self)
        for bad in [
            plain.replacingOccurrences(of:"promax-fox",with:"verified"),
            plain.replacingOccurrences(of:"white",with:"blue"),
            plain.replacingOccurrences(of:"false",with:"true"),
            plain.replacingOccurrences(of:"false",with:"0"),
            plain.replacingOccurrences(of:"false",with:"null"),
            plain.replacingOccurrences(of:"30",with:"30.0"),
            plain.replacingOccurrences(of:"30",with:"31"),
            plain.replacingOccurrences(of:"\"ttl\":30",with:"\"ttl\":30,\"ttl\":30"),
            plain.replacingOccurrences(of:"\"ttl\":30",with:"\"ttl\":30,\"max_id\":902")
        ] { XCTAssertFalse(ProMaxBadgeContract.supportedLease(Data(bad.utf8)),bad) }
    }
    func testOptInEpochExpiryRevocation() throws {
        var p=ProMaxBadgePolicy()
        let a=ProMaxBadgePolicy.Scope(viewer:viewer,epoch:UUID())
        let b=ProMaxBadgePolicy.Scope(viewer:owner,epoch:UUID())
        let a2=ProMaxBadgePolicy.Scope(viewer:viewer,epoch:UUID())
        p.bind(a)
        XCTAssertFalse(p.consent)
        XCTAssertNil(p.begin(owner:owner,scope:a,online:true,now:0))
        p.confirmedConsent(true,scope:a)
        XCTAssertNil(p.begin(owner:"902",scope:a,online:true,now:0))
        XCTAssertNil(p.begin(owner:viewer,scope:a,online:true,now:0))
        let t=try XCTUnwrap(p.begin(owner:owner,scope:a,online:true,now:0))
        p.accept(t,json:exact,online:true,now:5)
        XCTAssertTrue(p.visible(owner:owner,scope:a,online:true,now:29.9))
        XCTAssertFalse(p.visible(owner:owner,scope:a,online:false,now:5))
        XCTAssertFalse(p.visible(owner:owner,scope:a,online:true,now:30))
        p.connectionLost()
        XCTAssertFalse(p.visible(owner:owner,scope:a,online:true,now:5))
        XCTAssertFalse(p.visible(owner:owner,scope:a,online:true,now:-1))
        let stale=try XCTUnwrap(p.begin(owner:owner,scope:a,online:true,now:40))
        p.bind(b); p.bind(a2)
        XCTAssertFalse(p.consent)
        p.confirmedConsent(true,scope:a)
        XCTAssertFalse(p.consent)
        p.confirmedConsent(true,scope:a2)
        p.accept(stale,json:exact,online:true,now:41)
        XCTAssertFalse(p.visible(owner:owner,scope:a2,online:true,now:41))
        let t2=try XCTUnwrap(p.begin(owner:owner,scope:a2,online:true,now:42))
        p.accept(t2,json:exact,online:true,now:43)
        XCTAssertTrue(p.visible(owner:owner,scope:a2,online:true,now:43))
        p.confirmedConsent(false,scope:a2)
        XCTAssertFalse(p.visible(owner:owner,scope:a2,online:true,now:44))
        p.accept(t2,json:exact,online:true,now:44)
        XCTAssertFalse(p.visible(owner:owner,scope:a2,online:true,now:44))
    }
    func testSupersededAndInvalidatedRequests() throws {
        var p=ProMaxBadgePolicy()
        let s=ProMaxBadgePolicy.Scope(viewer:viewer,epoch:UUID())
        p.bind(s); p.confirmedConsent(true,scope:s)
        let invalid=try XCTUnwrap(p.begin(owner:owner,scope:s,online:true,now:0))
        p.accept(invalid,json:Data(#"{"kind":"fake-trust","color":"blue","max_mapping_verified":false,"ttl":30}"#.utf8),online:true,now:0)
        XCTAssertFalse(p.visible(owner:owner,scope:s,online:true,now:0))
        let t=try XCTUnwrap(p.begin(owner:owner,scope:s,online:true,now:1))
        let newer=try XCTUnwrap(p.begin(owner:owner,scope:s,online:true,now:2))
        p.accept(t,json:exact,online:true,now:2)
        XCTAssertFalse(p.visible(owner:owner,scope:s,online:true,now:2))
        p.invalidateLease()
        p.accept(newer,json:exact,online:true,now:3)
        XCTAssertFalse(p.visible(owner:owner,scope:s,online:true,now:3))
    }
}
