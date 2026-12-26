import Foundation
import XCTest
@testable import ProMax

final class NativeVoiceWireTests: XCTestCase {
    // Standards-compliant LZ4 block containing only one final literal run.
    // The payload is entirely synthetic; no service credentials or calls.
    private func invite(_ payload: Fields) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: payload)
        var bytes = Data([UInt8(min(json.count, 15) << 4)])
        if json.count >= 15 {
            var extra = json.count - 15
            while extra >= 255 { bytes.append(255); extra -= 255 }
            bytes.append(UInt8(extra))
        }
        bytes.append(json)
        return "\(json.count):\(bytes.base64EncodedString())"
    }

    func testInviteDecodeValidatesExpiryAndEndpoint() throws {
        let fields: Fields = ["tkn":"fake+token", "wse":"wss://calls.example.invalid/ws2",
                              "stne":"stun:stun.example.invalid:3478",
                              "trne":"turn:a.example.invalid:3478, turn:b.example.invalid:3478",
                              "trnu":"ignored:42", "trnp":"fake-password", "iv":false, "et":2000]
        let encoded = try invite(fields)
        let params = try NativeVoiceInvite.decode(encoded, now: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(params.callsUserID, 42)
        XCTAssertEqual(params.iceServers.count, 2)
        XCTAssertEqual(params.iceServers.last?.urls.count, 2)
        XCTAssertEqual(params.iceServers.last?.username, "ignored:42")
        XCTAssertFalse(params.isVideo)
        XCTAssertFalse(String(reflecting: params).contains("fake+token"))
        let profile = NativeVoiceClientInfo(capabilities:"test", device:"Native test", platform:"TEST",
                                            clientType:"TEST", appVersion:"test", osVersion:"test")
        let origin: Set<NativeVoiceTLSOrigin> = [.init(host: "calls.example.invalid")]
        let url = try params.wsURL(conversationID:"id with spaces", client:profile, allowedOrigins:origin,
                                   now:Date(timeIntervalSince1970:1000))
        XCTAssertTrue(url.absoluteString.contains("token=fake%2Btoken"))
        XCTAssertTrue(url.absoluteString.contains("conversationId=id%20with%20spaces"))
        XCTAssertThrowsError(try params.wsURL(conversationID:"test", client:profile, allowedOrigins:[],
                                              now:Date(timeIntervalSince1970:1000)))
        var differentPort = fields
        differentPort["wse"] = "wss://calls.example.invalid:8443/ws2"
        let portInvite = try NativeVoiceInvite.decode(invite(differentPort), now: Date(timeIntervalSince1970:1000))
        XCTAssertThrowsError(try portInvite.wsURL(conversationID:"test", client:profile, allowedOrigins:origin,
                                                  now:Date(timeIntervalSince1970:1000)))
        XCTAssertNoThrow(try portInvite.wsURL(conversationID:"test", client:profile,
                                              allowedOrigins:[.init(host:"calls.example.invalid",port:8443)],
                                              now:Date(timeIntervalSince1970:1000)))
        XCTAssertThrowsError(try NativeVoiceInvite.decode(encoded, now: Date(timeIntervalSince1970: 1995))) {
            XCTAssertEqual($0 as? NativeVoiceWireError, .expired)
        }

        for endpoint in ["ws://example.invalid/ws2", "wss://user@example.invalid/ws2", "https://example.invalid/ws2"] {
            var invalid = fields
            invalid["wse"] = endpoint
            XCTAssertThrowsError(try NativeVoiceInvite.decode(invite(invalid), now: Date(timeIntervalSince1970: 1000))) {
                XCTAssertEqual($0 as? NativeVoiceWireError, .unsupportedEndpoint)
            }
        }
    }

    func testIceEndpointsRequireValidOpaqueSTUNOrTURNURIs() throws {
        let base: Fields = ["tkn":"fake", "wse":"wss://example.invalid/ws2"]
        for invalid in ["https://example.invalid", "turn:example.invalid", "stun://example.invalid",
                        "stun:127.0.0.1:0", "stun:example.invalid:65536", "stun:user@example.invalid",
                        "stun:example.invalid?transport=tcp", "stun:[bad]:3478"] {
            var fields = base; fields["stne"] = invalid
            XCTAssertThrowsError(try NativeVoiceInvite.decode(invite(fields)))
        }
        for invalid in ["stun:example.invalid", "turn:example.invalid/abc",
                        "turn:example.invalid?transport=invalid", "turns:example.invalid?transport=udp",
                        "turn:example.invalid:", "turn:127.0.0.999:3478"] {
            var fields = base; fields["trne"] = invalid
            XCTAssertThrowsError(try NativeVoiceInvite.decode(invite(fields)))
        }
        var good = base; good["stne"] = "stuns:example.invalid:5349"
        good["trne"] = "turn:[2001:db8::1]:3478?transport=udp, turns:example.invalid:5349?transport=tcp"
        XCTAssertEqual(try NativeVoiceInvite.decode(invite(good)).iceServers.count,2)
    }

    func testInvalidCompressedLengthsAreRejected() throws {
        let valid = try invite(["tkn":"test", "wse":"wss://example.invalid/ws2"])
        let pieces = valid.split(separator: ":", maxSplits: 1)
        let rawLength = try XCTUnwrap(Int(pieces[0]))
        XCTAssertThrowsError(try NativeVoiceInvite.decode("\(rawLength-1):\(pieces[1])"))
        XCTAssertThrowsError(try NativeVoiceInvite.decode("\(rawLength+1):\(pieces[1])"))
        XCTAssertThrowsError(try NativeVoiceInvite.decode("9999999:AAAA")) {
            XCTAssertEqual($0 as? NativeVoiceWireError, .limit)
        }
        XCTAssertThrowsError(try NativeVoiceInvite.decode("100:not-base64"))
    }

    func testOutgoingUsesCallServerIdentityAndPreservesEndpoint() throws {
        let payload = """
        {"endpoint":"wss://example.invalid/ws2?token=synthetic","id":{"internal":42,"external":"77"}}
        """
        let start = try NativeVoiceOutgoing.decode(["internalCallerParams":payload], requestedConversationID: "test")
        XCTAssertEqual(start.callsUserID, 42)
        XCTAssertEqual(start.externalUserID, 77)
        XCTAssertEqual(start.conversationID, "test")
        XCTAssertEqual(start.endpoint.query, "token=synthetic")
        let profile = NativeVoiceClientInfo(capabilities:"test", device:"Native", platform:"TEST",
                                            clientType:"TEST", appVersion:"test", osVersion:"test")
        let url = try start.wsURL(client:profile, allowedOrigins:[.init(host:"example.invalid")])
        let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        XCTAssertEqual(query.first(where: { $0.name == "tgt" })?.value,"start")
        XCTAssertEqual(query.first(where: { $0.name == "token" })?.value,"synthetic")
        XCTAssertThrowsError(try start.wsURL(client:profile, allowedOrigins:[.init(host:"example.invalid",port:8443)]))
        XCTAssertThrowsError(try NativeVoiceOutgoing.decode(["internalCallerParams":"{}"], requestedConversationID: "test"))
    }

    func testConnectionDistinguishesDirectAndServerRouting() throws {
        var conversation: Fields = ["topology":"DIRECT","participants":[
            ["id":42], ["id":99,"responderTypes":["USER"],"responderDeviceIdxs":[3]]
        ] as [Fields]]
        var payload: Fields = ["notification":"connection", "conversation":conversation,
                               "conversationParams":["stun":["urls":"stun:s.example.invalid"],
                                                     "turn":["urls":["turn:t.example.invalid"],"username":"fake","credential":"fake"]]]
        let direct = try XCTUnwrap(NativeVoiceWire.connection(payload))
        XCTAssertEqual(direct.singleDirectPeer(ownID:42), NativeVoicePeer(id:99,type:"USER",deviceIndex:3))
        XCTAssertEqual(direct.iceServers?.count,2)
        XCTAssertFalse(direct.isServerRouted)
        XCTAssertNil(direct.singleDirectPeer(ownID:1))
        conversation["topology"] = "SERVER"; payload["conversation"] = conversation
        let server = try XCTUnwrap(NativeVoiceWire.connection(payload))
        XCTAssertTrue(server.isServerRouted)
        XCTAssertNil(server.singleDirectPeer(ownID:42))
        conversation["participants"] = [["id":42],["id":true]] as [Fields]
        payload["conversation"] = conversation
        XCTAssertNil(NativeVoiceWire.connection(payload))
        let invalidResponders: [Any] = [true, "3", [true], [1.5], [-1], [3,"bad"] as [Any]]
        for value in invalidResponders {
            conversation["participants"] = [["id":42],["id":99,"responderDeviceIdxs":value]] as [Fields]
            payload["conversation"] = conversation
            XCTAssertNil(NativeVoiceWire.connection(payload))
        }
        conversation["participants"] = [["id":42],["id":99,"responderDeviceIdxs":[] as [Int]]] as [Fields]
        payload["conversation"] = conversation
        XCTAssertNotNil(NativeVoiceWire.connection(payload))
        payload["conversationParams"] = ["turn":["urls":["turn:example.invalid","https://example.invalid"]]]
        XCTAssertNil(NativeVoiceWire.connection(payload))
    }

    func testTransmittedOfferAndCandidate() {
        let offer: Fields = ["notification":"transmitted-data","data":["sdp":["type":"offer","sdp":"v=0"]]]
        XCTAssertEqual(NativeVoiceWire.transmitted(offer), .description(type:.offer,sdp:"v=0"))
        let ice: Fields = ["notification":"transmitted-data","data":["candidate":["candidate":"candidate:test","sdpMid":"0","sdpMLineIndex":0] as Fields]]
        XCTAssertEqual(NativeVoiceWire.transmitted(ice), .candidate(sdp:"candidate:test",mid:"0",lineIndex:0))
        let malformed: Fields = ["notification":"transmitted-data","data":["candidate":["candidate":"candidate:test","sdpMLineIndex":-1] as Fields]]
        XCTAssertNil(NativeVoiceWire.transmitted(malformed))
        let invalidIndexes: [Any] = [true, "0", 1.5, -1, NSNull()]
        for invalid in invalidIndexes {
            let bad: Fields = ["notification":"transmitted-data","data":["candidate":[
                "candidate":"candidate:test","sdpMid":"0","sdpMLineIndex":invalid] as Fields]]
            XCTAssertNil(NativeVoiceWire.transmitted(bad))
        }
        let midOnly: Fields = ["notification":"transmitted-data","data":["candidate":[
            "candidate":"candidate:test","sdpMid":"0"]]]
        XCTAssertEqual(NativeVoiceWire.transmitted(midOnly), .candidate(sdp:"candidate:test",mid:"0",lineIndex:nil))
    }

    func testCommandEnvelopeAndCorrelation() throws {
        var requests = NativeVoiceRequests()
        let accept = try requests.make(.accept())
        let peer = NativeVoicePeer(id:42,type:"USER",deviceIndex:3)
        let sdp = try requests.make(.description(peer:peer,type:.offer,sdp:"v=0",capabilities:"test"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sdp.text.utf8)) as? Fields)
        XCTAssertEqual(object["command"] as? String,"transmit-data")
        XCTAssertEqual(object["participantId"] as? Int,42)
        XCTAssertEqual(object["deviceIdx"] as? Int,3)
        XCTAssertEqual(((object["data"] as? Fields)?["sdp"] as? Fields)?["type"] as? String,"offer")
        XCTAssertEqual(requests.pendingCount,2)
        if case .ping = try NativeVoiceWire.frame("ping") {} else { XCTFail("Expected ping") }
        let wrong = """
        {"type":"response","sequence":\(accept.sequence),"response":"hangup"}
        """
        if case .response(let result) = try NativeVoiceWire.frame(wrong) {
            XCTAssertEqual(requests.complete(result),.ignored)
        } else { XCTFail("Expected response") }
        let success = """
        {"type":"response","sequence":\(sdp.sequence),"response":"transmit-data"}
        """
        if case .response(let result) = try NativeVoiceWire.frame(success) {
            XCTAssertEqual(requests.complete(result),.success)
            XCTAssertEqual(requests.complete(result),.ignored)
        } else { XCTFail("Expected response") }
        let failure = """
        {"type":"error","sequence":\(accept.sequence),"error":"fake"}
        """
        if case .response(let result) = try NativeVoiceWire.frame(failure) {
            XCTAssertEqual(requests.complete(result),.failure)
        } else { XCTFail("Expected response") }
        XCTAssertEqual(requests.pendingCount,0)
        let pending = try requests.make(.hangup())
        requests.cancel(sequence:pending.sequence)
        XCTAssertEqual(requests.pendingCount,0)
        XCTAssertThrowsError(try NativeVoiceWire.frame(#"{"type":"response","sequence":true}"#))
    }
}
