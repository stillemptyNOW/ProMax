import XCTest
@testable import ProMax

final class MaxReadReceiptPolicyTests: XCTestCase {
    private let time = 1767268800000

    func testOnlyOwnConfirmedServerRowsHaveChecks() {
        let own = RemoteMessage(["id":10,"sender":1,"time":time,"text":"Проверка"])!
        let incoming = RemoteMessage(["id":11,"sender":2,"time":time,"text":"Проверка"])!
        let temporary = RemoteMessage(["id":-5,"sender":1,"time":time,"text":"Проверка"])!
        var chat = RemoteChat(id:5,peer:2,title:"Тест",preview:"",time:time,unread:0,muted:false)
        XCTAssertEqual(MaxReadReceiptPolicy.status(own,in:chat,owner:1),.sent)
        XCTAssertNil(MaxReadReceiptPolicy.status(incoming,in:chat,owner:1))
        XCTAssertNil(MaxReadReceiptPolicy.status(temporary,in:chat,owner:1))
        chat.peerReadMark = time-1
        XCTAssertEqual(MaxReadReceiptPolicy.status(own,in:chat,owner:1),.sent)
        chat.peerReadMark = time
        XCTAssertEqual(MaxReadReceiptPolicy.status(own,in:chat,owner:1),.read)
        chat.peer = nil
        XCTAssertEqual(MaxReadReceiptPolicy.status(own,in:chat,owner:1),.sent)
        XCTAssertNil(MaxReadReceiptPolicy.mark(true))
        XCTAssertNil(MaxReadReceiptPolicy.mark("1767268800000"))
        XCTAssertNil(MaxReadReceiptPolicy.mark(Int.max))
        XCTAssertNil(MaxReadReceiptPolicy.mark(0))
        let invalidSender = RemoteMessage(["id":12,"sender":true,"time":time,"text":"Проверка"])!
        XCTAssertNil(MaxReadReceiptPolicy.status(invalidSender,in:chat,owner:1))
        XCTAssertNil(RemoteMessage(["id":true,"sender":1,"time":time,"text":"Проверка"]))
        XCTAssertNil(RemoteMessage(["id":12,"sender":1,"time":true,"text":"Проверка"]))
    }

    func testInitialsNeverUsePunctuationFromLabels() {
        XCTAssertEqual(ContactDisplayInitials.make("Алиса (демо)"),"А")
        XCTAssertEqual(ContactDisplayInitials.make("Саша · Медиа"),"СМ")
        XCTAssertEqual(ContactDisplayInitials.make("!!!"),"")
        XCTAssertEqual(ContactDisplayInitials.make("Алекс"),"А")
    }

    func testReplyAuthorRequiresExplicitServerReply() {
        let linked:Fields = ["type":"REPLY","message":["sender":2,"text":"Встреча"] as Fields]
        let reply = RemoteMessage(["id":10,"sender":1,"time":time,"text":"Да","link":linked])!
        XCTAssertEqual(reply.quote,"Встреча")
        XCTAssertEqual(reply.quoteSender,2)
        let forward:Fields = ["type":"FORWARD","message":["sender":2,"text":"Встреча"] as Fields]
        XCTAssertNil(RemoteMessage(["id":11,"sender":1,"time":time,"text":"Да","link":forward])?.quoteSender)
        let malformed:Fields = ["type":"REPLY","message":["sender":true,"text":"Встреча"] as Fields]
        XCTAssertNil(RemoteMessage(["id":12,"sender":1,"time":time,"text":"Да","link":malformed])?.quoteSender)
    }

    @MainActor func testExactPeerMarkEventCannotBeReplacedByOwnUnreadOrOlderMark() async {
        let session = MaxSession()
        let t = time
        session.fixture = { opcode,_ in
            switch opcode {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]],"contacts":[Fields](),
                             "chats":[["id":5,"type":"DIALOG","participants":["1":t,"2":t-100] as Fields] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("test")
        XCTAssertEqual(session.chats[5]?.peerReadMark,t-100)
        func notify(_ reader:Any,_ mark:Any,unread:Bool = false,chatID:Any = 5) {
            session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:130,
                fields:["chatId":chatID,"userId":reader,"mark":mark,"setAsUnread":unread]))
        }
        func snapshot(_ chat:Fields) {
            session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:["chat":chat]))
        }
        notify(1,t+100)
        notify(99,t+100)
        notify(2,true)
        notify(2,t+100,unread:true)
        XCTAssertEqual(session.chats[5]?.peerReadMark,t-100)
        notify(2,t)
        notify(2,t-200)
        XCTAssertEqual(session.chats[5]?.peerReadMark,t)
        // Bad or absent read data must not replace the proven watermark.
        snapshot(["id":5,"type":"DIALOG","participants":["1":t,"2":true] as Fields])
        XCTAssertEqual(session.chats[5]?.peerReadMark,t)
        snapshot(["id":5,"type":"DIALOG","participants":["2":t-200] as Fields])
        XCTAssertEqual(session.chats[5]?.peerReadMark,t)
        // A new incomplete room never establishes a peer or a read mark.
        snapshot(["id":6,"type":"DIALOG","participants":["2":t] as Fields])
        notify(2,t+100,chatID:6)
        XCTAssertNil(session.chats[6]?.peer)
        XCTAssertNil(session.chats[6]?.peerReadMark)
        // A valid replacement DIALOG must not inherit the previous peer's mark.
        snapshot(["id":5,"type":"DIALOG","participants":["1":t,"3":0] as Fields])
        XCTAssertEqual(session.chats[5]?.peer,3)
        XCTAssertNil(session.chats[5]?.peerReadMark)
        notify(2,t+100)
        notify(true,t+100)
        XCTAssertNil(session.chats[5]?.peerReadMark)
        notify(3,t+100)
        XCTAssertEqual(session.chats[5]?.peerReadMark,t+100)
        snapshot(["id":5,"type":"CHAT"])
        XCTAssertNil(session.chats[5]?.peer)
        XCTAssertNil(session.chats[5]?.peerReadMark)
    }
}
