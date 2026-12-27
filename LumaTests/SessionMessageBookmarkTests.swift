#if DEBUG
import XCTest
@testable import ProMax

@MainActor final class SessionMessageBookmarkTests: XCTestCase {
    private func open(_ session:MaxSession,owner:Int) async throws -> MaxSession.MessageAction {
        session.fixture = { op,_ in
            switch op {
            case 17: return ["token":"test-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test-login"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":7] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("test")
        let room=try XCTUnwrap(session.openDraft(7))
        let row=try XCTUnwrap(RemoteMessage(["id":10,"sender":3,"time":700,"text":"not retained"]))
        session.messages[7]=[row]
        return try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))
    }
    func testContextMenuWritesOnlyRefAndRejectsRemovalAndAccountSwitch() async throws {
        let session=MaxSession()
        let old=try await open(session,owner:11)
        let lease=try XCTUnwrap(session.bookmarkLease)
        try session.saveBookmark(old)
        let payload=try XCTUnwrap(session.bookmarkFixture[11])
        XCTAssertFalse(String(decoding:payload,as:UTF8.self).contains("not retained"))
        let ref=MessageBookmark(chat:7,message:10,time:700)
        XCTAssertEqual(try session.savedBookmarks(lease),[ref])
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:142,fields:["chatId":7,"messageIds":[10]]))
        XCTAssertThrowsError(try session.saveBookmark(old))
        XCTAssertTrue(session.visibleRemoteMessages(session.messages[7] ?? [],in:7).isEmpty)
        session.disconnectFixture()
        let other=try await open(session,owner:22)
        let otherLease=try XCTUnwrap(session.bookmarkLease)
        XCTAssertThrowsError(try session.saveBookmark(old))
        XCTAssertThrowsError(try session.clearBookmarks(lease))
        XCTAssertEqual(try session.savedBookmarks(otherLease),[])
        try session.saveBookmark(other)
        try session.forgetBookmark(ref,lease:otherLease)
        XCTAssertEqual(session.bookmarkFixture[11],payload)
    }
}
#endif
