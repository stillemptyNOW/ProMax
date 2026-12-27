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
    func testPreferenceIsPerVerifiedOwnerAndOldConnectionCannotReadOrWrite() async throws {
        let session = MaxSession()
        let legacy = "promax.messageTap.v1"
        var disk = [legacy:MessageTapPreferences(doubleTap:.edit).encoded]
        var reads:[String] = [], writes:[String] = []
        let read:(String)->String? = { key in reads.append(key);return disk[key] }
        let write:(String,String)->Void = { value,key in writes.append(key);disk[key]=value }
        _ = try await enter(session)
        let first = try XCTUnwrap(session.chatListConnectionScope)
        let firstKey = try XCTUnwrap(MessageTapPreferences.storageKey(owner:first.owner))
        XCTAssertEqual(session.editorTapPreferences(for:first,read:read).doubleTap,.off)
        XCTAssertTrue(session.setEditorTapEnabled(true,for:first,read:read,write:write))
        XCTAssertEqual(session.editorTapPreferences(for:first,read:read).doubleTap,.edit)
        XCTAssertEqual(writes,[firstKey])
        XCTAssertFalse(reads.contains(legacy))

        session.disconnectFixture()
        let count = reads.count
        XCTAssertEqual(session.editorTapPreferences(for:first,read:read).doubleTap,.off)
        XCTAssertFalse(session.setEditorTapEnabled(false,for:first,read:read,write:write))
        XCTAssertEqual(reads.count,count)
        XCTAssertEqual(writes,[firstKey])

        _ = try await enter(session)
        let fresh = try XCTUnwrap(session.chatListConnectionScope)
        XCTAssertEqual(fresh.owner,first.owner)
        XCTAssertNotEqual(fresh.generation,first.generation)
        XCTAssertFalse(session.setEditorTapEnabled(false,for:first,read:read,write:write))
        XCTAssertEqual(session.editorTapPreferences(for:fresh,read:read).doubleTap,.edit)
        XCTAssertEqual(writes,[firstKey])

        session.disconnectFixture()
        _ = try await enter(session,owner:22,sender:22)
        let second = try XCTUnwrap(session.chatListConnectionScope)
        let secondKey = try XCTUnwrap(MessageTapPreferences.storageKey(owner:second.owner))
        XCTAssertNotEqual(firstKey,secondKey)
        XCTAssertEqual(session.editorTapPreferences(for:second,read:read).doubleTap,.off)
        XCTAssertFalse(session.setEditorTapEnabled(false,for:fresh,read:read,write:write))
        XCTAssertTrue(session.setEditorTapEnabled(true,for:second,read:read,write:write))
        XCTAssertTrue(session.setEditorTapEnabled(false,for:second,read:read,write:write))
        XCTAssertEqual(session.editorTapPreferences(for:second,read:read).doubleTap,.off)
        XCTAssertEqual(MessageTapPreferences(restoring:disk[firstKey]).doubleTap,.edit)
        XCTAssertEqual(writes,[firstKey,secondKey,secondKey])
        XCTAssertEqual(disk[legacy],MessageTapPreferences(doubleTap:.edit).encoded)
        XCTAssertFalse(reads.contains(legacy))
        XCTAssertNil(MessageTapPreferences.storageKey(owner:0))
    }

}
