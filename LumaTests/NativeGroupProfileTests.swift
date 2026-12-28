import XCTest
@testable import ProMax

final class NativeGroupProfileTests: XCTestCase {
    func testRequiresVerifiedKindAndTitleOfExactAuthenticatedRoom() {
        let room = NativeDraftSendLedger.Room(account:1,generation:2,chat:42)
        let connection = NativeChatListConnectionScope(owner:1,generation:2)
        var group = RemoteChat(id:42,title:"Команда",preview:"",time:0,unread:0,muted:false)
        group.kind = .group; group.knownMetadata = [.kind,.title]
        // A list title flag alone does not establish server provenance.
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:connection))
        group.verifiedGroupTitle = .init(scope:connection,kind:.group,title:"Команда")
        let accepted = NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:connection)
        XCTAssertEqual(accepted?.title,"Группа MAX")
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:nil,current:group,connection:connection))
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:.init(owner:1,generation:3)))
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:.init(owner:2,generation:2)))
        var invalid = group
        invalid.verifiedGroupTitle = .init(scope:.init(owner:1,generation:1),kind:.group,title:"Старый")
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid.verifiedGroupTitle = .init(scope:.init(owner:2,generation:2),kind:.group,title:"Чужой")
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid = group; invalid.knownMetadata.remove(.title)
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid = group; invalid.peer = 5
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid = group; invalid.kind = .channel
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:invalid,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid.verifiedGroupTitle = .init(scope:connection,kind:.channel,title:"Канал")
        XCTAssertEqual(NativeGroupProfileRoute.authorized(visible:invalid,room:room,currentRoom:room,current:invalid,connection:connection)?.title,"Канал MAX")
        invalid = group; invalid.kind = .dialog
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:invalid,room:room,currentRoom:room,current:invalid,connection:connection))
    }
}

#if DEBUG
extension NativeGroupProfileTests {
    @MainActor private func login(_ session:MaxSession, owner:Int=1) async {
        session.fixture = { opcode,_ in
            switch opcode {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19:
                // The server provides a real participant name but NO group
                // title. Existing list projection may use that fallback.
                let contact:Fields = ["id":2,"names":[["type":"ONEME","name":"Участник"] as Fields]]
                let group:Fields = ["id":42,"type":"GROUP","participants":[String(owner):true,"2":true]]
                let channel:Fields = ["id":43,"type":"CHANNEL","participants":[String(owner):true,"2":true]]
                return ["profile":["contact":["id":owner]],"contacts":[contact],"chats":[group,channel]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
    }

    @MainActor private func route(_ session:MaxSession, _ id:Int) -> NativeGroupProfileRoute? {
        guard let chat = session.chats[id], let room = session.openDraft(id) else { return nil }
        return NativeGroupProfileRoute.authorized(visible:chat,room:room,
            currentRoom:session.draftLedger.room(chat:id),current:chat,connection:session.chatListConnectionScope)
    }

    @MainActor func testRealSessionDoesNotPromoteParticipantFallbackToGroupOrChannelTitle() async throws {
        let session = MaxSession()
        await login(session)
        let first = try XCTUnwrap(session.chatListConnectionScope)
        for id in [42,43] {
            let chat = try XCTUnwrap(session.chats[id])
            XCTAssertEqual(chat.title,"Участник")
            XCTAssertTrue(chat.knownMetadata.contains(.title))
            XCTAssertNil(chat.verifiedGroupTitle)
            XCTAssertNil(route(session,id))
        }

        // Real authenticated live updates with explicit type+title mint proof.
        for (id,kind,title) in [(42,"GROUP","Команда"),(43,"CHANNEL","Новости")] {
            session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:[
                "chat":["id":id,"type":kind,"title":title] as Fields
            ]))
            XCTAssertNotNil(route(session,id))
            XCTAssertEqual(session.chats[id]?.verifiedGroupTitle?.title,title)
            XCTAssertEqual(session.chats[id]?.verifiedGroupTitle?.scope,first)
        }
        // A partial update can retain the exact proof, not promote its fallback.
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:[
            "chat":["id":42,"newMessages":1] as Fields
        ]))
        XCTAssertEqual(session.chats[42]?.verifiedGroupTitle?.title,"Команда")
        // A kind replacement without its own title cannot inherit prior proof.
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:[
            "chat":["id":42,"type":"CHANNEL"] as Fields
        ]))
        XCTAssertNil(session.chats[42]?.verifiedGroupTitle)
        XCTAssertNil(route(session,42))
        // Malformed explicit title also fails closed, not the old value.
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:[
            "chat":["id":43,"title":" "] as Fields
        ]))
        XCTAssertNil(route(session,43))

        // Put back a real proof, then disconnect: it must be retired immediately.
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:[
            "chat":["id":43,"type":"CHANNEL","title":"Новости"] as Fields
        ]))
        XCTAssertNotNil(route(session,43))
        session.disconnectFixture()
        XCTAssertNil(session.chats[43]?.verifiedGroupTitle)
        XCTAssertNil(route(session,43))
        await login(session)
        XCTAssertNotEqual(session.chatListConnectionScope,first)
        XCTAssertNil(route(session,42)); XCTAssertNil(route(session,43))
        session.clear()
        await login(session,owner:3)
        XCTAssertNil(route(session,42)); XCTAssertNil(route(session,43))
    }
}
#endif
