import XCTest
@testable import ProMax

final class ConversationRowIdentityTests:XCTestCase {
    func testEveryMessageAndAuthenticatedRoomHasUniqueIdentity() throws {
        var ledger=NativeDraftSendLedger()
        ledger.ready(account:1,generation:7)
        let room=try XCTUnwrap(ledger.open(chat:41,restored:""))
        let identities=(96...115).map { ConversationRowIdentity(room:room,message:String($0)) }
        XCTAssertEqual(Set(identities).count,20)
        XCTAssertEqual(identities.last,ConversationRowIdentity(room:room,message:"115"))
        let old=try XCTUnwrap(identities.last)
        XCTAssertNotEqual(old,ConversationRowIdentity(room:nil,message:"115"))
        ledger.disconnected(generation:7)
        ledger.ready(account:1,generation:8)
        let reconnected=try XCTUnwrap(ledger.open(chat:41,restored:""))
        XCTAssertNotEqual(old,ConversationRowIdentity(room:reconnected,message:"115"))
        let differentChat=try XCTUnwrap(ledger.open(chat:45,restored:""))
        XCTAssertNotEqual(ConversationRowIdentity(room:reconnected,message:"115"),ConversationRowIdentity(room:differentChat,message:"115"))
    }
}

#if DEBUG && targetEnvironment(simulator)
// Exact app screenshot fixture over the real synthetic auth/history path.
// This tests message construction/visibility, not a bypass around them.
@MainActor final class NativeScreenshotHistoryTests:XCTestCase {
    func testScreenshotThreadsLoadAllActualScopedRowsAndReceipts() async throws {
        let session=MaxSession()
        session.fixture=ScreenshotFixture.response
        await session.authenticate("0000000")
        await session.authenticate("preview")
        XCTAssertEqual(session.stage,.ready)
        XCTAssertEqual(session.account,1)
        let aliceRoom=try XCTUnwrap(session.openDraft(41))
        await session.history(41)
        let alice=session.visibleRemoteMessages(session.messages[41] ?? [],in:41)
        XCTAssertEqual(alice.map(\.id),(96...115).map(String.init))
        XCTAssertEqual(alice.last?.text,"До встречи!")
        let read=try XCTUnwrap(alice.first(where:{$0.id=="111"}))
        let sent=try XCTUnwrap(alice.last)
        XCTAssertEqual(MaxReadReceiptPolicy.status(read,in:session.chats[41],owner:session.account),.read)
        XCTAssertEqual(MaxReadReceiptPolicy.status(sent,in:session.chats[41],owner:session.account),.sent)
        XCTAssertEqual(Set(alice.map { ConversationRowIdentity(room:aliceRoom,message:$0.id) }).count,20)
        let richRoom=try XCTUnwrap(session.openDraft(45))
        await session.history(45)
        let rich=session.visibleRemoteMessages(session.messages[45] ?? [],in:45)
        XCTAssertEqual(rich.map(\.id),(201...208).map(String.init))
        XCTAssertEqual(rich.last?.text,"Запрос E2EE")
        XCTAssertEqual(Set(rich.map { ConversationRowIdentity(room:richRoom,message:$0.id) }).count,8)
        // Negative control: ordinary history still respects real deletion
        // tombstones and cannot be rendered after an authenticated disconnect.
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:142,fields:["chatId":45,"messageIds":[208]]))
        await session.history(45,older:true)
        XCTAssertFalse(session.visibleRemoteMessages(session.messages[45] ?? [],in:45).contains{ $0.id=="208" })
        let oldScope=try XCTUnwrap(session.remoteMessageScope(41))
        session.disconnectFixture()
        XCTAssertTrue(session.visibleRemoteMessages(alice,in:oldScope).isEmpty)
    }
}
#endif
