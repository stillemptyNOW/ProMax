import XCTest
import CryptoKit
@testable import ProMax

@MainActor final class WebPushAcknowledgementTests: XCTestCase {
    let endpoint = "https://web.push.apple.com/synthetic-device"
    private func ready(_ reply: @escaping (MaxSession, Fields) throws -> Fields) async -> MaxSession {
        let session = MaxSession()
        session.fixture = { [weak session] op, data in
            switch op {
            case 17: return ["token":"fixture-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-token"]]]
            case 19: return ["profile":["contact":["id":42]],"contacts":[Fields](),"chats":[Fields]()]
            case 22: return try reply(XCTUnwrap(session),XCTUnwrap(data))
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+70000000000")
        await session.authenticate("12345")
        XCTAssertEqual(session.stage,.ready)
        return session
    }

    func testFailedUnsubscribeKeepsEndpointAndMakesNoFalseSuccess() async throws {
        for ack:Fields in [["error":["code":"denied"]],["error":false],["error":5],["success":false],["unexpected":true]] {
            let session = await ready { s,payload in
                XCTAssertEqual(payload["subscribe"] as? Bool,false)
                XCTAssertEqual(payload["pushToken"] as? String,self.endpoint)
                XCTAssertTrue(s.pushPending)
                return ack
            }
            session.fixturePushRecords = ["push.42":endpoint,"push.7":"untouched"]
            do { try await session.bindPush(nil); XCTFail("Unconfirmed removal") } catch { }
            let saved = try XCTUnwrap(PushSubscriptionJournal.decode(session.fixturePushRecords["push.42"]))
            XCTAssertEqual(saved.endpoint,endpoint)
            XCTAssertEqual(saved.phase,.unsubscribePending)
            XCTAssertTrue(session.hasPush)
            XCTAssertEqual(session.fixturePushRecords["push.7"],"untouched")
        }
    }

    func testRetryAfterTimeoutClearsOnlyOnExactEmptyOrNullErrorAcknowledgement() async throws {
        for success:Fields in [[:],["error":NSNull()]] {
            var attempts = 0
            let session = await ready { s,_ in
                attempts += 1
                XCTAssertTrue(s.pushPending)
                if attempts == 1 { throw WireError.disconnected }
                return success
            }
            session.fixturePushRecords["push.42"] = endpoint
            do { try await session.bindPush(nil); XCTFail("Timeout is not removal") } catch {}
            XCTAssertTrue(session.hasPush); XCTAssertTrue(session.pushPending)
            try await session.bindPush(nil)
            XCTAssertFalse(session.hasPush); XCTAssertFalse(session.pushPending)
            XCTAssertEqual(attempts,2)
        }
    }

    func testScopeChangeOrChangedOperationCannotClearStorage() async throws {
        for replaceOperation in [true,false] {
            var replacement: String?
            let session = await ready { session,_ in
                if replaceOperation {
                    let old = try PushSubscriptionJournal.decode(session.fixturePushRecords["push.42"])
                    let newer = try PushSubscriptionJournal.beginUnsubscribe(current:old)
                    replacement = try PushSubscriptionJournal.encode(newer)
                    session.fixturePushRecords["push.42"] = replacement
                } else {
                    session.disconnectFixture()
                }
                return [:]
            }
            session.fixturePushRecords["push.42"] = endpoint
            do { try await session.bindPush(nil); XCTFail("Stale completion") } catch {}
            let saved = try XCTUnwrap(PushSubscriptionJournal.decode(session.fixturePushRecords["push.42"]))
            XCTAssertEqual(saved.phase,.unsubscribePending)
            if let replacement { XCTAssertEqual(session.fixturePushRecords["push.42"],replacement) }
        }
    }

    func testUnconfirmedSubscribeCanBeRemovedWithoutSavingKeys() async throws {
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        let auth = Data(repeating:1,count:16).base64EncodedString()
        let link = "promax://webpush?endpoint=https%3A%2F%2Fweb.push.apple.com%2Fsynthetic-device&p256dh=" + key + "&auth=" + auth
        let binding = try XCTUnwrap(PushBinding(link))
        for success in [true,false] {
            var ops = [Bool]()
            let session = await ready { s,payload in
                let subscribe = try XCTUnwrap(payload["subscribe"] as? Bool)
                ops.append(subscribe)
                XCTAssertTrue(s.pushPending)
                let stored = try XCTUnwrap(s.fixturePushRecords["push.42"])
                XCTAssertFalse(stored.contains(key)); XCTAssertFalse(stored.contains(auth))
                if subscribe && !success { throw WireError.disconnected }
                return [:]
            }
            do { try await session.bindPush(binding); XCTAssertTrue(success) } catch { XCTAssertFalse(success) }
            XCTAssertTrue(session.hasPush)
            XCTAssertEqual(session.pushPending,!success)
            try await session.bindPush(nil)
            XCTAssertFalse(session.hasPush); XCTAssertEqual(ops,[true,false])
        }
    }

    func testDuplicateErrorFieldsAreNotDecodedAsSuccess() {
        // A syntactically valid reply with conflicting error fields must not
        // collapse to the last value (nil) before the operation sees it.
        let result = Data([10,1,0,9,0,22,0,0,0,15,0x82,0xa5] + Array("error".utf8) + [0xc2,0xa5] + Array("error".utf8) + [0xc0])
        XCTAssertThrowsError(try MaxFrame.parse(result))
    }

    func testInvalidStoredEndpointDoesNotGoOnTheWire() async throws {
        let session = await ready { _,_ in XCTFail("Invalid stored endpoint"); return [:] }
        let record = try PushSubscriptionJournal.beginSubscribe(endpoint:"https://another.invalid/example",current:nil)
        let saved = try PushSubscriptionJournal.encode(record)
        session.fixturePushRecords["push.42"] = saved
        do { try await session.bindPush(nil); XCTFail("Invalid endpoint") } catch {}
        XCTAssertEqual(session.fixturePushRecords["push.42"],saved)
        XCTAssertFalse(PushBinding.validAppleEndpoint(endpoint+"\n"))
    }
}
