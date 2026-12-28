import XCTest
import CryptoKit
@testable import ProMax

final class ProMaxBadgeClientTests: XCTestCase {
    private static let viewer = "pm_" + String(repeating:"1",count:32)
    private static let owner = "pm_" + String(repeating:"2",count:32)
    private static let challenge = ProMaxBadgeContract.encode(Data(repeating:1,count:32))
    private static let token = ProMaxBadgeContract.encode(Data(repeating:2,count:32))
    private static let invite = ProMaxBadgeContract.encode(Data(repeating:3,count:24))

    @MainActor private final class Fake: ProMaxBadgeTransport {
        let audience = ProMaxBadgeContract.audience
        var routes: [ProMaxBadgeRoute] = []
        var beforeReply: (() -> Void)?
        var beforeMutationReply: (() -> Void)?
        var wrongAudience = false
        var wrongTTL = false
        var lookupInvalid = false
        func post(_ route: ProMaxBadgeRoute, body: Data, bearer: String?) async throws -> ProMaxBadgeWireResponse {
            routes.append(route)
            let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with:body) as? [String:Any])
            switch route {
            case .challenge:
                XCTAssertEqual(Set(fields.keys),["purpose","identity","public_key"])
                XCTAssertNil(bearer)
                beforeReply?()
                return .init(status:200,body:try ProMaxBadgeWire.body(["challenge":ProMaxBadgeClientTests.challenge,"audience":wrongAudience ? "foreign" : audience,"ttl":wrongTTL ? (true as Any) : (120 as Any)]))
            case .prove:
                XCTAssertEqual(Set(fields.keys),["purpose","identity","public_key","challenge","signature"])
                let keyText = try XCTUnwrap(fields["public_key"] as? String)
                let keyBytes = try XCTUnwrap(ProMaxBadgeContract.decode(keyText,count:65))
                let key = try P256.Signing.PublicKey(x963Representation:keyBytes)
                let text = try XCTUnwrap(fields["signature"] as? String)
                let sigData = try XCTUnwrap(ProMaxBadgeContract.decode(text,count:text.utf8.count*6/8))
                let sig = try P256.Signing.ECDSASignature(derRepresentation:sigData)
                let transcript = try XCTUnwrap(ProMaxBadgeContract.transcript(purpose:.register,identity:nil,publicKey:keyText,challenge:ProMaxBadgeClientTests.challenge,audience:audience,ttl:120))
                XCTAssertTrue(key.isValidSignature(sig,for:transcript))
                return .init(status:200,body:try ProMaxBadgeWire.body(["identity":ProMaxBadgeClientTests.viewer,"session":ProMaxBadgeClientTests.token,"scope":"promax.badge.v1","ttl":900]))
            case .consent,.leave,.logout,.revoke:
                XCTAssertEqual(bearer,ProMaxBadgeClientTests.token); beforeMutationReply?(); return .init(status:204,body:Data())
            case .invite:
                XCTAssertEqual(bearer,ProMaxBadgeClientTests.token); return .init(status:200,body:try ProMaxBadgeWire.body(["token":ProMaxBadgeClientTests.invite]))
            case .redeem:
                XCTAssertEqual(bearer,ProMaxBadgeClientTests.token); return .init(status:200,body:try ProMaxBadgeWire.body(["owner":ProMaxBadgeClientTests.owner]))
            case .lookup:
                XCTAssertEqual(bearer,ProMaxBadgeClientTests.token);XCTAssertEqual(fields["owner"] as? String,ProMaxBadgeClientTests.owner)
                return .init(status:200,body:try ProMaxBadgeWire.body(["kind":"promax-fox","color":"white","max_mapping_verified":lookupInvalid,"ttl":30]))
            }
        }
    }

    func testStrictResponseAndHTTPSOrigin() throws {
        let good = Data("{\"challenge\":\"abc\",\"ttl\":120}".utf8)
        XCTAssertNotNil(ProMaxBadgeWire.object(good,keys:["challenge","ttl"]))
        for malformed in ["{\"challenge\":\"abc\",\"ttl\":120,\"ttl\":120}","{\"challenge\":\"abc\",\"ttl\":120.0}", "{\"challenge\":\"a b c\",\"ttl\":120}","{\"challenge\":\"abc\",\"ttl\":1 20}"] {
            XCTAssertNil(ProMaxBadgeWire.object(Data(malformed.utf8),keys:["challenge","ttl"]))
        }
        let typed = ProMaxBadgeWire.object(Data("{\"challenge\":\"abc\",\"ttl\":true}".utf8),keys:["challenge","ttl"])
        XCTAssertEqual(typed?["ttl"],.boolean(true))
        XCTAssertNotEqual(typed?["ttl"],.integer(120))
        let origin = try XCTUnwrap(ProMaxBadgeHTTPSOrigin(host:"example.com"))
        XCTAssertTrue(origin.matches(origin.url(.prove)))
        XCTAssertFalse(origin.matches(URL(string:"http://example.com/v1/auth/prove")))
        XCTAssertFalse(origin.matches(URL(string:"https://example.com.evil.example/v1/auth/prove")))
        XCTAssertFalse(origin.matches(URL(string:"https://example.com:444/v1/auth/prove")))
        XCTAssertFalse(origin.matches(URL(string:"https://example.com/v1/auth/prove?identity=anything")))
        XCTAssertNil(ProMaxBadgeHTTPSOrigin(host:"x.invalid"))
    }
    @MainActor func testRealSignatureAndExplicitRelationshipConsent() async throws {
        let transport = Fake(), scope = UUID(), client = ProMaxBadgeClient(transport:transport,now:{10})
        let signer = ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey())
        client.bindIndependentScope(scope)
        let id = try await client.authenticateExplicitly(.register,identity:nil,signer:signer,current:scope)
        XCTAssertEqual(id,Self.viewer);XCTAssertFalse(client.consent)
        do { try await client.lookupRedeemed(Self.owner,current:scope);XCTFail("No relationship") } catch {}
        try await client.confirmConsent(true,current:scope)
        do { try await client.lookupRedeemed(Self.owner,current:scope);XCTFail("No redeemed relation") } catch {}
        let other = try await client.redeemExplicitly(Self.invite,current:scope)
        XCTAssertEqual(other,Self.owner)
        try await client.lookupRedeemed(Self.owner,current:scope)
        XCTAssertTrue(client.visibleForRedeemedIdentity(Self.owner,current:scope,online:true))
        try await client.confirmConsent(false,current:scope)
        XCTAssertFalse(client.visibleForRedeemedIdentity(Self.owner,current:scope,online:true))
        XCTAssertEqual(transport.routes,[.challenge,.prove,.consent,.redeem,.lookup,.consent])
    }
    @MainActor func testWrongAudienceAndStaleScopeNeverSubmitProof() async throws {
        let signer=ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey())
        for stale in [false,true] {
            let t=Fake(), scope=UUID(), c=ProMaxBadgeClient(transport:t,now:{10})
            c.bindIndependentScope(scope)
            t.wrongAudience = !stale
            if stale { t.beforeReply = { c.bindIndependentScope(UUID()) } }
            do { _ = try await c.authenticateExplicitly(.register,identity:nil,signer:signer,current:scope);XCTFail("must refuse") } catch {}
            XCTAssertEqual(t.routes,[.challenge]);XCTAssertNil(c.enrolledIdentity)
        }
    }
    @MainActor func testBooleanTTLNeverSubmitsProof() async throws {
        let t=Fake(), scope=UUID(), c=ProMaxBadgeClient(transport:t,now:{10})
        c.bindIndependentScope(scope); t.wrongTTL=true
        do { _ = try await c.authenticateExplicitly(.register,identity:nil,signer:ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey()),current:scope);XCTFail("boolean TTL must reject") } catch {}
        XCTAssertEqual(t.routes,[.challenge]);XCTAssertNil(c.enrolledIdentity)
    }
    @MainActor func testStaleOfflineAndDisconnectCannotEraseNewScope() async throws {
        let t=Fake(), old=UUID(), fresh=UUID(), c=ProMaxBadgeClient(transport:t,now:{10})
        c.bindIndependentScope(old); c.bindIndependentScope(fresh)
        _ = try await c.authenticateExplicitly(.register,identity:nil,signer:ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey()),current:fresh)
        try await c.confirmConsent(true,current:fresh)
        _ = try await c.redeemExplicitly(Self.invite,current:fresh)
        try await c.lookupRedeemed(Self.owner,current:fresh)
        XCTAssertFalse(c.visibleForRedeemedIdentity(Self.owner,current:old,online:false))
        c.connectionLost(current:old)
        XCTAssertEqual(c.enrolledIdentity,Self.viewer)
        XCTAssertTrue(c.visibleForRedeemedIdentity(Self.owner,current:fresh,online:true))
        c.connectionLost(current:fresh)
        XCTAssertNil(c.enrolledIdentity)
        XCTAssertFalse(c.visibleForRedeemedIdentity(Self.owner,current:fresh,online:true))
    }
    @MainActor func testCancelledMutationReplyInvalidatesOnlyCurrentSession() async throws {
        let t=Fake(), scope=UUID(), c=ProMaxBadgeClient(transport:t,now:{10})
        c.bindIndependentScope(scope)
        _ = try await c.authenticateExplicitly(.register,identity:nil,signer:ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey()),current:scope)
        t.beforeMutationReply = { withUnsafeCurrentTask { $0?.cancel() } }
        let mutation = Task { @MainActor in try await c.confirmConsent(true,current:scope) }
        do { try await mutation.value; XCTFail("cancelled mutation is uncertain") }
        catch ProMaxBadgeClientError.uncertain {} catch { XCTFail("expected uncertain") }
        XCTAssertNil(c.enrolledIdentity);XCTAssertFalse(c.consent)
        XCTAssertEqual(t.routes,[.challenge,.prove,.consent])
    }
    @MainActor func testMappingClaimAndOfflineNeverVisible() async throws {
        let t=Fake(), scope=UUID(), c=ProMaxBadgeClient(transport:t,now:{10})
        c.bindIndependentScope(scope)
        _ = try await c.authenticateExplicitly(.register,identity:nil,signer:ProMaxBadgeCredential(signingKey:P256.Signing.PrivateKey()),current:scope)
        try await c.confirmConsent(true,current:scope)
        _ = try await c.redeemExplicitly(Self.invite,current:scope)
        t.lookupInvalid=true
        do { try await c.lookupRedeemed(Self.owner,current:scope);XCTFail("must reject mapping") } catch {}
        XCTAssertFalse(c.visibleForRedeemedIdentity(Self.owner,current:scope,online:true))
        t.lookupInvalid=false;try await c.lookupRedeemed(Self.owner,current:scope)
        XCTAssertFalse(c.visibleForRedeemedIdentity(Self.owner,current:scope,online:false))
        XCTAssertFalse(c.visibleForRedeemedIdentity(Self.owner,current:scope,online:true))
    }
}
