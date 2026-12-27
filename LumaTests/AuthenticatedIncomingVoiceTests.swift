import Foundation
import XCTest
@testable import ProMax

final class AuthenticatedIncomingVoiceTests: XCTestCase {
    private let a = MaxCallInbox.Connection(account: 11, generation: 3)!
    private let profile = NativeVoiceClientInfo(capabilities: "fixture", device: "Test", platform: "TEST",
                                                 clientType: "TEST", appVersion: "1", osVersion: "test")
    private let origins: Set<NativeVoiceTLSOrigin> = [.init(host: "calls.example.invalid")]

    private func event(expiry: Int? = nil, video: Bool = false) throws -> Fields {
        var payload: Fields = ["wse": "wss://calls.example.invalid/ws2", "tkn": "fixture",
                                "trnu": "fixture:41", "iv": video]
        if let expiry { payload["et"] = expiry }
        let json = try JSONSerialization.data(withJSONObject: payload)
        var compressed = Data([UInt8(min(json.count, 15) << 4)])
        if json.count >= 15 {
            var n = json.count - 15
            while n >= 255 { compressed.append(255); n -= 255 }
            compressed.append(UInt8(n))
        }
        compressed.append(json)
        return ["callerId": 22, "conversationId": "c1", "vcp": "\(json.count):\(compressed.base64EncodedString())"]
    }

    private func take(_ box: inout MaxCallInbox, scope: MaxCallInbox.Connection? = nil,
                      id: String = "c1", caller: Int = 22,
                      origins: Set<NativeVoiceTLSOrigin>? = nil, now: Date = Date(),
                      instant: ContinuousClock.Instant = ContinuousClock().now) throws -> NativeVoiceDirectBootstrap {
        try box.takeForAnswer(id: id, caller: caller, connection: scope ?? a, profile: profile,
                              origins: origins ?? self.origins, relayOnly: true, now: now, instant: instant)
    }

    func testRealVCPDecoderWithSyntheticInviteAndScopedOneShotAnswer() throws {
        var box = MaxCallInbox()
        var data = try event()
        data["type"] = "AUDIO"
        data["iv"] = false
        XCTAssertTrue(box.start(data, authenticated: a))
        var snapshot = box
        XCTAssertThrowsError(try take(&box, scope: .init(account: 99, generation: 3)))
        XCTAssertThrowsError(try take(&box, scope: .init(account: 11, generation: 4)))
        XCTAssertThrowsError(try take(&box, id: "c2"))
        XCTAssertThrowsError(try take(&box, caller: 23))
        let boot = try take(&box)
        XCTAssertEqual(boot.role, .callee)
        XCTAssertEqual(boot.callsUserID, 41) // Calls identity is NOT the MAX caller or account.
        XCTAssertEqual(boot.endpoint.host, "calls.example.invalid")
        XCTAssertTrue(boot.relayOnly)
        XCTAssertThrowsError(try take(&snapshot))
        XCTAssertThrowsError(try take(&box))
    }

    func testTerminalAndDismissalRevokeAllCopies() throws {
        for terminal in [true, false] {
            var box = MaxCallInbox()
            XCTAssertTrue(box.start(try event(), authenticated: a))
            var snapshot = box
            if terminal {
                box.finish(["sender":22,"attaches": [["_type": "CALL", "conversationId": "c1", "hangupType": "CANCELED"] as Fields]],
                           authenticated:a)
            } else {
                box.current = nil
            }
            XCTAssertNil(box.current)
            XCTAssertThrowsError(try take(&snapshot))
            XCTAssertThrowsError(try take(&box))
        }
    }

    func testMetadataOnlyIsNeverAnswerable() throws {
        let v = try event()
        var unsupported = v; unsupported["type"] = "VIDEO"
        var malformed = v; malformed["vcp"] = "123:BAD"
        var iv = v; iv["iv"] = true
        var stringIV = v; stringIV["iv"] = "true"
        var unknownType = v; unknownType["type"] = "GROUP"
        var numericIV = v; numericIV["iv"] = 0
        var floatIV = v; floatIV["iv"] = 0.0
        var nullIV = v; nullIV["iv"] = NSNull()
        let cases: [(Fields, MaxCallInbox.Connection?)] = [
            (v, nil), (unsupported, a), (malformed, a), (try event(video: true), a),
            (iv, a), (stringIV, a), (unknownType, a), (numericIV, a), (floatIV, a), (nullIV, a),
            (["callerId": 22, "conversationId": "c1"], a)
        ]
        for (frame, scope) in cases {
            var box = MaxCallInbox()
            XCTAssertTrue(box.start(frame, authenticated: scope))
            XCTAssertNotNil(box.current)
            XCTAssertThrowsError(try take(&box, caller: frame["callerId"] as! Int))
        }
    }

    func testInvalidCallerAndDuplicateNeverBecomeAnInvitation() throws {
        for value in [11, -1, 0] {
            var box = MaxCallInbox()
            var data = try event()
            data["callerId"] = value
            XCTAssertFalse(box.start(data, authenticated:a))
            XCTAssertNil(box.current)
        }
        var box = MaxCallInbox()
        var data = try event()
        data["callerId"] = true
        XCTAssertFalse(box.start(data, authenticated:a))
        XCTAssertNil(box.current)
        XCTAssertTrue(box.start(try event(), authenticated:a))
        XCTAssertFalse(box.start(try event(), authenticated:a))
        box.current = nil
        XCTAssertFalse(box.start(try event(), authenticated:a))
    }

    func testMalformedNativeCallerAndExplicitErrorDoNotPoisonReplay() throws {
        for invalid in [22.0 as Any, Float(22), "22", true, NSNull()] {
            var box = MaxCallInbox()
            var data = try event()
            data["callerId"] = invalid
            XCTAssertFalse(box.start(data,authenticated:a))
            XCTAssertNil(box.current)
            XCTAssertTrue(box.start(try event(),authenticated:a))
        }
        for error in [false as Any, 0, "rejected", ["detail":"invalid"]] {
            var box = MaxCallInbox()
            var data = try event()
            data["error"] = error
            XCTAssertFalse(box.start(data,authenticated:a))
            XCTAssertNil(box.current)
            XCTAssertTrue(box.start(try event(),authenticated:a))
            box.finish(["sender":22,"error":error,"attaches":[["_type":"CALL","conversationId":"c1","hangupType":"CANCELED"]]], authenticated:a)
            XCTAssertNotNil(box.current)
            XCTAssertNoThrow(try take(&box))
        }
    }

    func testTerminalIdentityIsScopedAndUnknownPeerCannotPoisonReplay() throws {
        func terminal(sender: Any? = nil, contacts: [Any]? = nil) -> Fields {
            var attach: Fields = ["_type":"CALL","conversationId":"c1","hangupType":"MISSED"]
            if let contacts { attach["contactIds"] = contacts }
            var m: Fields = ["status":"SENT","attaches":[attach]]
            if let sender { m["sender"] = sender }
            return m
        }
        let effects: [Fields] = [terminal(),terminal(sender:99),terminal(sender:11),
                                  terminal(sender:11,contacts:[true]),
                                  terminal(sender:11,contacts:[22,99])]
        for m in effects {
            var box = MaxCallInbox()
            // Out-of-order unknown/incorrect terminal record cannot suppress a
            // legitimate invitation from caller 22 in this account.
            box.finish(m,authenticated:a)
            XCTAssertTrue(box.start(try event(),authenticated:a))
            box.finish(m,authenticated:a)
            box.finish(terminal(sender:22)) // no verified connection
            box.finish(terminal(sender:22),authenticated:.init(account:11,generation:4))
            XCTAssertNotNil(box.current)
            XCTAssertNoThrow(try take(&box))
        }
        for m in [terminal(sender:22),terminal(sender:11,contacts:[22])] {
            var box = MaxCallInbox()
            XCTAssertTrue(box.start(try event(),authenticated:a))
            box.finish(m,authenticated:a)
            XCTAssertNil(box.current)
            XCTAssertThrowsError(try take(&box))
            XCTAssertFalse(box.start(try event(),authenticated:a))
        }
    }

    func testExpiryAndAllowlistCheckedAgainWhenAnswering() throws {
        var expired = MaxCallInbox()
        let t = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(expired.start(try event(expiry: 1010), authenticated: a, now: t))
        XCTAssertThrowsError(try take(&expired, now: t.addingTimeInterval(6)))
        var noExpiry = MaxCallInbox()
        let start = ContinuousClock().now
        XCTAssertTrue(noExpiry.start(try event(), authenticated: a, received: start))
        XCTAssertThrowsError(try take(&noExpiry, instant: start.advanced(by: .seconds(60))))
        var rejected = MaxCallInbox()
        XCTAssertTrue(rejected.start(try event(), authenticated: a))
        XCTAssertThrowsError(try take(&rejected, origins: []))
        XCTAssertThrowsError(try take(&rejected))
    }

    func testConsumedBootstrapIsRevokedWhenInboxClosesOrTerminalMatches() throws {
        for terminal in [true,false] {
            var box = MaxCallInbox()
            XCTAssertTrue(box.start(try event(),authenticated:a))
            let first = try take(&box)
            XCTAssertTrue(first.authorization.valid)
            XCTAssertTrue(first.authorization.permitsSystemPresentation(role:.callee,conversation:"c1",handle:"22"))
            // Calls service user ID 41 is not MAX caller handle 22.
            XCTAssertFalse(first.authorization.permitsSystemPresentation(role:.callee,conversation:"c1",handle:"41"))
            XCTAssertFalse(first.authorization.permitsSystemPresentation(role:.callee,conversation:"other",handle:"22"))
            XCTAssertFalse(first.authorization.permitsSystemPresentation(role:.caller,conversation:"c1",handle:"22"))
            XCTAssertThrowsError(try take(&box))
            if terminal {
                box.finish(["sender":99,"attaches":[["_type":"CALL","conversationId":"c1","hangupType":"MISSED"] as Fields]],authenticated:a)
                XCTAssertTrue(first.authorization.valid)
                box.finish(["sender":22,"attaches":[["_type":"CALL","conversationId":"c1","hangupType":"MISSED"] as Fields]],authenticated:a)
            } else { box.current = nil }
            XCTAssertFalse(first.authorization.valid)
            XCTAssertFalse(first.valid())
            XCTAssertNil(box.current)
        }
    }

    func testExpiredNoticeCannotClearConsumedOrDifferentOwnerCallWithReusedID() throws {
        var box = MaxCallInbox()
        XCTAssertTrue(box.start(try event(),authenticated:a))
        let oldNotice = try XCTUnwrap(box.current?.noticeID)
        let active = try take(&box)
        box.expireUnclaimedNotice(oldNotice)
        XCTAssertEqual(box.current?.noticeID,oldNotice)
        XCTAssertTrue(active.authorization.valid,"Fallback notice timer must not revoke consumed authorization")

        box.current = nil
        XCTAssertFalse(active.authorization.valid)
        let b = try XCTUnwrap(MaxCallInbox.Connection(account:33,generation:4))
        XCTAssertTrue(box.start(try event(),authenticated:b))
        let newNotice = try XCTUnwrap(box.current?.noticeID)
        XCTAssertNotEqual(oldNotice,newNotice)
        box.expireUnclaimedNotice(oldNotice)
        XCTAssertEqual(box.current?.noticeID,newNotice)
        box.expireUnclaimedNotice(newNotice)
        XCTAssertNil(box.current)
    }

    func testRingWindowRespectsMonotonicAndVCPExpiry() throws {
        var box = MaxCallInbox()
        let received = ContinuousClock().now
        let now = Date(timeIntervalSince1970:1000)
        XCTAssertTrue(box.start(try event(expiry:1035),authenticated:a,received:received,now:now))
        let boot = try take(&box,now:now,instant:received)
        XCTAssertEqual(boot.ringWindow(now:now,instant:received),.seconds(30))
        XCTAssertEqual(boot.ringWindow(now:now,instant:received.advanced(by:.seconds(55))),.seconds(5))
        XCTAssertEqual(boot.ringWindow(now:now.addingTimeInterval(31),instant:received),.zero)
        XCTAssertEqual(boot.ringWindow(now:now,instant:received.advanced(by:.seconds(60))),.zero)
        box.current = nil
        XCTAssertEqual(boot.ringWindow(now:now,instant:received),.zero)
    }

    @MainActor func testOpcode137ThroughAuthenticatedMaxSessionWithoutNetwork() async throws {
        let session = MaxSession()
        session.fixture = { opcode, _ in
            switch opcode {
            case 17: return ["token": "fixture-challenge"]
            case 18: return ["tokenAttrs": ["LOGIN": ["token": "fixture-login"]]]
            case 19: return ["profile": ["contact": ["id": 11]], "contacts": [Fields](), "chats": [Fields]()]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("1234")
        XCTAssertEqual(session.account, 11)
        var rejected = try event()
        rejected["error"] = false
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:137,fields:rejected))
        XCTAssertNil(session.callInbox.current)
        session.receiveFixture(MaxFrame(cmd: 0, sequence: 0, opcode: 137, fields: try event()))
        XCTAssertEqual(session.callInbox.current?.id, "c1")
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:128,fields:[
            "error":0, "message":["sender":22,"attaches":[["_type":"CALL","conversationId":"c1","hangupType":"CANCELED"]]]
        ]))
        XCTAssertNotNil(session.callInbox.current)
        let handoff = try session.takeIncomingVoiceForAnswer(id: "c1", caller: 22,
            profile: profile, origins: origins, relayOnly: true)
        XCTAssertEqual(handoff.role, .callee)
        XCTAssertEqual(handoff.callsUserID, 41)
        XCTAssertThrowsError(try session.takeIncomingVoiceForAnswer(id: "c1", caller: 22,
            profile: profile, origins: origins, relayOnly: true))
    }

    @MainActor func testAlreadyConsumedBootstrapDiesOnActualFixtureDisconnectAndReauth() async throws {
        let session = MaxSession()
        let frame = MaxFrame(cmd:0,sequence:0,opcode:137,fields:try event())
        var owner = 11
        session.fixture = { opcode,_ in
            switch opcode {
            case 17: return ["token":"fixture-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[Fields]()]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("1234")
        session.receiveFixture(frame)
        let before = try session.takeIncomingVoiceForAnswer(id:"c1",caller:22,
            profile:profile,origins:origins,relayOnly:true)
        XCTAssertTrue(before.authorization.valid)
        session.disconnectFixture()
        XCTAssertFalse(before.authorization.valid)
        owner = 33
        await session.authenticate("0000000")
        await session.authenticate("1234")
        session.receiveFixture(frame)
        let after = try session.takeIncomingVoiceForAnswer(id:"c1",caller:22,
            profile:profile,origins:origins,relayOnly:true)
        XCTAssertTrue(after.authorization.valid)
        XCTAssertFalse(before.authorization.valid,"Another authenticated account never revives old credentials")
        session.clear()
        XCTAssertFalse(after.authorization.valid)
    }

    @MainActor func testUnverifiedAndDisconnectedEventsCannotPrepareNativeCall() async throws {
        let session = MaxSession()
        let frame = MaxFrame(cmd:0,sequence:0,opcode:137,fields:try event())
        var owner = 11
        session.fixture = { [weak session] opcode, _ in
            switch opcode {
            case 17:
                // The old .ready stage may still be visible on a replacement
                // transport. Scope was already revoked by close().
                session?.receiveFixture(frame)
                XCTAssertNil(session?.callInbox.current)
                return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19:
                // This notification arrives before this account was verified.
                session?.receiveFixture(frame)
                XCTAssertNil(session?.callInbox.current)
                return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[Fields]()]
            default: throw WireError.malformed
            }
        }
        session.receiveFixture(frame)
        XCTAssertNil(session.callInbox.current)
        await session.authenticate("0000000")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
        session.receiveFixture(MaxFrame(cmd:1,sequence:0,opcode:137,fields:frame.fields))
        XCTAssertNil(session.callInbox.current)
        session.receiveFixture(frame)
        XCTAssertEqual(session.callInbox.current?.id,"c1")
        var stale = session.callInbox
        session.disconnectFixture()
        XCTAssertNil(session.callInbox.current)
        // The outstanding VCP is also revoked in a previously copied inbox.
        XCTAssertThrowsError(try take(&stale))
        XCTAssertThrowsError(try session.takeIncomingVoiceForAnswer(id:"c1",caller:22,
            profile:profile,origins:origins,relayOnly:true))
        session.receiveFixture(frame)
        XCTAssertNil(session.callInbox.current)
        owner = 33
        await session.authenticate("0000000")
        await session.authenticate("1234")
        XCTAssertEqual(session.account,33)
        session.receiveFixture(frame)
        XCTAssertEqual(session.callInbox.current?.id,"c1")
        XCTAssertNoThrow(try session.takeIncomingVoiceForAnswer(id:"c1",caller:22,
            profile:profile,origins:origins,relayOnly:true))
    }

    @MainActor func testReauthenticateWhileStageReadyRevokesPendingCallImmediately() async throws {
        let session = MaxSession()
        let frame = MaxFrame(cmd:0,sequence:0,opcode:137,fields:try event())
        var requests = 0
        session.fixture = { [weak session] opcode,_ in
            switch opcode {
            case 17:
                requests += 1
                if requests > 1 {
                    session?.receiveFixture(frame)
                    XCTAssertNil(session?.callInbox.current)
                }
                return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":11]],"contacts":[Fields](),"chats":[Fields]()]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("1234")
        session.receiveFixture(frame)
        XCTAssertNotNil(session.callInbox.current)
        // authenticate while .ready runs connect -> close -> new challenge.
        await session.authenticate("0000000")
        XCTAssertNil(session.callInbox.current)
        XCTAssertThrowsError(try session.takeIncomingVoiceForAnswer(id:"c1",caller:22,
            profile:profile,origins:origins,relayOnly:true))
    }

}
