import XCTest
import CryptoKit
@testable import ProMax

final class PushRelayContractTests: XCTestCase {
    private let exampleOrigin = "https://relay.example"
    private let subscriptionID = String(repeating: "a", count: 43)
    private let enrollmentSecret = String(repeating: "x", count: 32)

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func registration(endpoint: String? = nil, id: String? = nil,
                              key: String? = nil, auth: String? = nil) throws -> Data {
        // An ephemeral fixture public key, not any user key.
        let ephemeral = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        return try JSONSerialization.data(withJSONObject: [
            "id": id ?? subscriptionID,
            "endpoint": endpoint ?? exampleOrigin + "/webpush/" + subscriptionID,
            "p256dh": key ?? base64URL(ephemeral),
            "auth": auth ?? base64URL(Data(repeating: 1, count: 16))
        ])
    }

    func testExactRequestsWithoutRealNetwork() throws {
        let relay = try PushRelayContract(origin: "https://relay.example:443/")
        let health = relay.healthRequest()
        XCTAssertEqual(health.url?.absoluteString, exampleOrigin + "/health")
        XCTAssertEqual(health.httpMethod, "GET")
        XCTAssertNil(health.value(forHTTPHeaderField: "Authorization"))

        let register = try relay.registrationRequest(deviceToken: Data(repeating: 0xab, count: 32),
                                                     environment: .sandbox, enrollmentSecret: enrollmentSecret)
        XCTAssertEqual(register.url?.absoluteString, exampleOrigin + "/v1/subscriptions")
        XCTAssertEqual(register.httpMethod, "POST")
        XCTAssertFalse(register.httpShouldHandleCookies)
        XCTAssertEqual(register.value(forHTTPHeaderField: "Authorization"), "Bearer " + enrollmentSecret)
        let body = try XCTUnwrap(register.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json["apnsToken"], String(repeating: "ab", count: 32))
        XCTAssertEqual(json["environment"], "sandbox")

        let unregister = try relay.unregisterRequest(subscriptionID: subscriptionID,
                                                    enrollmentSecret: enrollmentSecret)
        XCTAssertEqual(unregister.url?.absoluteString, exampleOrigin + "/v1/subscriptions/" + subscriptionID)
        XCTAssertEqual(unregister.httpMethod, "DELETE")
        XCTAssertThrowsError(try relay.unregisterRequest(subscriptionID: "../health", enrollmentSecret: enrollmentSecret))
        XCTAssertNoThrow(try relay.confirmUnregistered(statusCode: 204))
        XCTAssertThrowsError(try relay.confirmUnregistered(statusCode: 200))
    }

    func testRejectsUnsafeInputAndUnknownEntitlements() throws {
        for origin in ["http://relay.example", "https://relay.example/extra",
                       "https://relay.example?x=1", "https://relay.example#x",
                       "https://owner:password@relay.example"] {
            XCTAssertThrowsError(try PushRelayContract(origin: origin), origin)
        }
        let relay = try PushRelayContract(origin: exampleOrigin)
        XCTAssertThrowsError(try relay.registrationRequest(deviceToken: Data(repeating: 0, count: 31),
                                                            environment: .production, enrollmentSecret: enrollmentSecret))
        XCTAssertThrowsError(try relay.registrationRequest(deviceToken: Data(repeating: 0, count: 32),
                                                            environment: .production, enrollmentSecret: "short"))
        XCTAssertThrowsError(try relay.registrationRequest(deviceToken: Data(repeating: 0, count: 32),
                                                            environment: .production, enrollmentSecret: enrollmentSecret + "\r\nX: y"))
        XCTAssertEqual(PushAPNSEnvironment(entitlement: "development"), .sandbox)
        XCTAssertEqual(PushAPNSEnvironment(entitlement: "production"), .production)
        XCTAssertNil(PushAPNSEnvironment(entitlement: ""))
    }

    func testHealthConfiguredIsNotDeliveryProof() throws {
        let relay = try PushRelayContract(origin: exampleOrigin)
        func data(_ ready: Bool, _ status: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["service": "ProMax push", "deliveryReady": ready, "status": status])
        }
        XCTAssertEqual(try relay.parseHealth(data(true, "configured"), statusCode: 200), .configured)
        XCTAssertEqual(try relay.parseHealth(data(false, "awaiting_apns"), statusCode: 200), .awaitingAPNs)
        XCTAssertThrowsError(try relay.parseHealth(data(false, "configured"), statusCode: 200))
        XCTAssertThrowsError(try relay.parseHealth(data(true, "configured"), statusCode: 503))
        XCTAssertThrowsError(try relay.parseHealth(Data(repeating: 0, count: 16_385), statusCode: 200))
    }

    func testRegistrationOnlyAcceptsTrustedOriginPathAndKeys() throws {
        let relay = try PushRelayContract(origin: exampleOrigin)
        let good = try relay.parseRegistration(registration(), statusCode: 200)
        XCTAssertEqual(good.id, subscriptionID)
        XCTAssertEqual(good.endpoint, exampleOrigin + "/webpush/" + subscriptionID)
        for representation in [String(describing: good), String(reflecting: good)] {
            for sensitive in [good.endpoint, good.id, good.authKey, good.publicKey] {
                XCTAssertFalse(representation.contains(sensitive))
            }
        }
        for endpoint in ["https://untrusted.example/webpush/" + subscriptionID,
                         "https://relay.example.evil.example/webpush/" + subscriptionID,
                         "https://relay.example:8443/webpush/" + subscriptionID,
                         "https://owner@relay.example/webpush/" + subscriptionID,
                         exampleOrigin + "/webpush/" + String(repeating: "b", count: 43),
                         exampleOrigin + "/webpush/" + subscriptionID + "?q=1"] {
            XCTAssertThrowsError(try relay.parseRegistration(registration(endpoint: endpoint), statusCode: 200), endpoint)
        }
        XCTAssertThrowsError(try relay.parseRegistration(registration(key: "abc"), statusCode: 200))
        XCTAssertThrowsError(try relay.parseRegistration(registration(key: base64URL(Data(repeating: 0, count: 65))), statusCode: 200))
        XCTAssertThrowsError(try relay.parseRegistration(registration(auth: base64URL(Data(repeating: 0, count: 15))), statusCode: 200))
        XCTAssertThrowsError(try relay.parseRegistration(registration(auth: base64URL(Data(repeating: 0, count: 16)) + "="), statusCode: 200))
    }
}

final class PushSubscriptionJournalTests: XCTestCase {
    private let appleEndpoint = "https://web.push.apple.com/abcdefghijklmn"

    func testLegacyRecordAndConfirmedSubscription() throws {
        let legacy = try XCTUnwrap(PushSubscriptionJournal.decode(appleEndpoint))
        XCTAssertEqual(legacy.phase, .active)
        XCTAssertEqual(legacy.endpoint, appleEndpoint)
        XCTAssertNil(legacy.operationID)

        let pending = try PushSubscriptionJournal.beginSubscribe(endpoint: appleEndpoint, current: nil)
        let stored = try PushSubscriptionJournal.encode(pending)
        let restored = try XCTUnwrap(PushSubscriptionJournal.decode(stored))
        XCTAssertEqual(restored, pending)
        XCTAssertEqual(restored.phase, .subscribePending)
        XCTAssertFalse(String(describing: restored).contains(appleEndpoint))
        XCTAssertFalse(String(reflecting: restored).contains(appleEndpoint))
        let active = try PushSubscriptionJournal.acknowledgeSubscribe(pending, current: restored)
        XCTAssertEqual(active.phase, .active)
        XCTAssertEqual(active.endpoint, appleEndpoint)
        XCTAssertNil(active.operationID)
    }

    func testTimeoutAndRetryRetainRecoverableEndpoint() throws {
        let pending = try PushSubscriptionJournal.beginSubscribe(endpoint: appleEndpoint, current: nil)
        // No server acknowledgement; the app restarts, using the pending Keychain value.
        let restored = try XCTUnwrap(PushSubscriptionJournal.decode(PushSubscriptionJournal.encode(pending)))
        XCTAssertThrowsError(try PushSubscriptionJournal.beginSubscribe(endpoint: appleEndpoint, current: restored))

        let removing = try PushSubscriptionJournal.beginUnsubscribe(current: restored)
        XCTAssertEqual(removing.phase, .unsubscribePending)
        let retry = try PushSubscriptionJournal.beginUnsubscribe(current: removing)
        XCTAssertEqual(retry.endpoint, appleEndpoint)
        XCTAssertNotEqual(retry.operationID, removing.operationID)
        XCTAssertThrowsError(try PushSubscriptionJournal.acknowledgeSubscribe(pending, current: retry))
        XCTAssertThrowsError(try PushSubscriptionJournal.acknowledgeUnsubscribe(removing, current: retry))
        XCTAssertNil(try PushSubscriptionJournal.acknowledgeUnsubscribe(retry, current: retry))
    }

    func testCorruptOrUnknownStorageDoesNotLookLikeAbsentSubscription() throws {
        XCTAssertNil(try PushSubscriptionJournal.decode(nil))
        XCTAssertThrowsError(try PushSubscriptionJournal.decode("corrupt"))
        XCTAssertThrowsError(try PushSubscriptionJournal.decode(appleEndpoint + "\n"))
        XCTAssertThrowsError(try PushSubscriptionJournal.decode("https://untrusted.example/webpush/example"))
        XCTAssertThrowsError(try PushSubscriptionJournal.beginSubscribe(endpoint: "http://example.org/a", current: nil))
        XCTAssertThrowsError(try PushSubscriptionJournal.beginUnsubscribe(current: nil))
        let malformed = """
        {"version":1,"endpoint":"https://web.push.apple.com/abcdefghijklmn","phase":"subscribePending"}
        """
        XCTAssertThrowsError(try PushSubscriptionJournal.decode(malformed))
    }
}
