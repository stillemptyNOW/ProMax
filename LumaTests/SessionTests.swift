import XCTest
import CryptoKit
@testable import ProMax

final class SessionTests: XCTestCase {
    @MainActor func testLoginTwoFactorSyncAndHistory() async throws {
        let session = MaxSession()
        var operations: [Int] = []
        session.fixture = { op, body in
            operations.append(op)
            switch op {
            case 17:
                XCTAssertEqual(body?["phone"] as? String,"+00000000000")
                return ["token":"challenge"]
            case 18: return ["passwordChallenge":["trackId":"test"]]
            case 115: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]],"contacts":[Fields](),"chats":[["id":123,"title":"First"] as Fields],"chatMarker":99]
            case 53: return ["chats":[["id":456,"title":"Second"] as Fields],"marker":99]
            case 49: return ["messages":[["id":"1","time":200,"sender":2,"text":"ok"] as Fields]]
            case 73: return ["result":[["message":["id":"1","sender":2,"text":"ok","time":200]]]]
            case 178:
                XCTAssertEqual(body?["messageId"] as? Int,1)
                return [:]
            case 64:
                let link = (body?["message"] as? Fields)?["link"] as? Fields
                XCTAssertEqual(link?["messageId"] as? Int,1)
                return ["message":["id":2,"time":201,"sender":1,"text":"reply"] as Fields]
            case 67: return [:]
            case 76: return ["conversationId":"test"]
            case 84: return ["joinLink":"joincall/example"]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        XCTAssertEqual(session.stage,.code)
        await session.authenticate("code")
        XCTAssertEqual(session.stage,.password)
        await session.authenticate("password")
        XCTAssertEqual(session.stage,.ready)
        XCTAssertEqual(session.chats.count,2)
        await session.history(123)
        await session.history(123)
        XCTAssertEqual(session.messages[123]?.count,1)
        let found = try await session.searchMessages("ok",in:123)
        let received = try XCTUnwrap(found.first)
        let room = try XCTUnwrap(session.openDraft(123))
        try await session.react(XCTUnwrap(MaxSession.MessageAction(received,chat:123,room:room)),emoji:"👍")
        let sent = await session.send("reply",to:123,reply:received)
        XCTAssertTrue(sent)
        let own = try XCTUnwrap(session.messages[123]?.last)
        try await session.edit(XCTUnwrap(MaxSession.MessageAction(own,chat:123,room:room)),text:"updated")
        XCTAssertEqual(session.messages[123]?.last?.text,"updated")
        let url = try await session.conference()
        XCTAssertEqual(url.absoluteString,"https://max.ru/joincall/example")
        XCTAssertEqual(operations,[17,18,115,19,53,49,49,73,178,64,67,76,84])
    }

    func testFormatting() {
        let value = MessageFormat("🦊 **Привет** и __ты__",enabled:true)
        XCTAssertEqual(value.text,"🦊 Привет и ты")
        XCTAssertEqual(value.spans.first?["from"] as? Int,3)
        XCTAssertEqual(value.spans.first?["length"] as? Int,6)
        XCTAssertEqual(value.spans.last?["type"] as? String,"EMPHASIZED")
        XCTAssertEqual(MessageFormat("**test**",enabled:false).text,"**test**")
        XCTAssertEqual(MessageFormat.link("https://example.org/a")?.host,"example.org")
        XCTAssertNil(MessageFormat.link("file:///etc/hosts"))
        XCTAssertEqual(String(MessageFormat.render(value.text,value.spans).characters),value.text)
    }

    func testAppleSubscription() {
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        let auth = Data(repeating:1,count:16).base64EncodedString()
        let link = "promax://webpush?endpoint=https%3A%2F%2Fweb.push.apple.com%2Fabcdefghijklmn&p256dh=" + key + "&auth=" + auth
        XCTAssertNotNil(PushBinding(link))
        XCTAssertNil(PushBinding(link + "&auth=duplicate"))
        XCTAssertNil(PushBinding(link.replacingOccurrences(of:"apple.com",with:"apple.com.example.org")))
        XCTAssertNil(PushBinding(link.replacingOccurrences(of:key,with:"abc")))
    }
}
