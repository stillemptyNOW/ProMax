import XCTest
@testable import ProMax

@MainActor final class NativeMessageShortcutTests: XCTestCase {
    private func enter(_ session: MaxSession, owner: Int = 11, sender: Int = 11) async throws -> MaxSession.MessageAction {
        session.fixture = { op,_ in
            switch op {
            case 17: return ["token":"fixture"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"synthetic"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":7] as Fields]]
            case 49: return ["messages":[["id":9,"time":100,"sender":sender,"text":"sample","type":"USER"] as Fields]]
            default: XCTFail("A tap must never transmit"); throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("code")
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("preserve",in:room)
        await session.history(7)
        let row = try XCTUnwrap(session.messages[7]?.first)
        return try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))
    }

    func testDefaultOptInExclusiveAndBlockedStates() async throws {
        let session = MaxSession(), action = try await enter(session)
        var settings = MessageTapPreferences(restoring:nil)
        func opens(_ count: MessageTapCount, local: Bool = false, busy: Bool = false) -> Bool {
            session.permitsEditorTap(count,preferences:settings,captured:action,localOverride:local,occupied:busy)
        }
        XCTAssertFalse(opens(.double))
        settings.enableDoubleEdit(true)
        settings = MessageTapPreferences(restoring:settings.encoded)
        XCTAssertTrue(opens(.double))
        XCTAssertFalse(opens(.double,local:true))
        XCTAssertFalse(opens(.double,busy:true))
        for other in MessageTapAction.allCases {
            settings.tripleTap = other
            XCTAssertFalse(opens(.triple))
        }
        settings.enableDoubleEdit(false)
        XCTAssertFalse(opens(.double))
        settings.enableDoubleEdit(true)
        session.messages[7] = []
        XCTAssertFalse(opens(.double))
        XCTAssertEqual(session.draftLedger.text(in:action.room),"preserve")
    }

    func testWrongSenderOwnerGenerationAndDeletion() async throws {
        let session = MaxSession()
        func opens(_ action: MaxSession.MessageAction) -> Bool {
            session.permitsEditorTap(.double,preferences:.init(doubleTap:.edit),captured:action,
                                     localOverride:false,occupied:false)
        }
        let incoming = try await enter(session,sender:22)
        XCTAssertFalse(opens(incoming))
        session.disconnectFixture()
        let old = try await enter(session)
        XCTAssertTrue(opens(old))
        session.disconnectFixture()
        XCTAssertFalse(opens(old))
        let fresh = try await enter(session)
        XCTAssertFalse(opens(old))
        XCTAssertTrue(opens(fresh))
        session.disconnectFixture()
        let next = try await enter(session,owner:22,sender:22)
        XCTAssertFalse(opens(fresh))
        XCTAssertTrue(opens(next))
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:142,fields:["chatId":7,"messageIds":[9]]))
        XCTAssertFalse(opens(next))
    }
}
