#if DEBUG
import Foundation
import XCTest
@testable import ProMax

@MainActor final class SessionMessageReminderIntegrationTests: XCTestCase {
    // Real MaxSession auth and delete event handlers; no MAX, SMS, credentials,
    // device notification prompt or actual local notification is used.
    private func ready(_ session: MaxSession, owner: Int) async throws -> MaxSession.MessageAction {
        session.fixture = { op,_ in
            switch op {
            case 17: return ["token":"qa-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"qa-login"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":7] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("000000")
        XCTAssertEqual(session.stage,.ready)
        let room = try XCTUnwrap(session.openDraft(7))
        let message = try XCTUnwrap(RemoteMessage(["id":10,"sender":3,"time":700,"text":"fictional private message"]))
        session.messages[7] = [message]
        return try XCTUnwrap(MaxSession.MessageAction(message,chat:7,room:room))
    }

    func testSessionBindsRemindersOnlyToVerifiedOwnerAndInvalidatesDeletionAndSignOut() async throws {
        let session = MaxSession()
        let old = try await ready(session,owner:11)
        let oldScope = try XCTUnwrap(session.chatListConnectionScope)
        let allowed = { session.chatListConnectionScope == oldScope && session.accepts(old) }
        let visible = { session.chatListConnectionScope == oldScope }
        try await session.messageReminders.schedule(account:11,chat:7,message:10,
            date:Date().addingTimeInterval(3600),allowed:allowed)
        let scheduled = try await session.messageReminders.list(account:11,allowed:visible)
        XCTAssertEqual(scheduled.map(\.message),[10])
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:142,
            fields:["chatId":7,"messageIds":[10]]))
        XCTAssertFalse(allowed())
        // The actual coordinator serializes asynchronously. Yield while waiting
        // for its in-memory center, but never schedule a second notification.
        var remaining = scheduled
        for _ in 0..<40 {
            remaining = try await session.messageReminders.list(account:11,allowed:visible)
            if remaining.isEmpty { break }
            await Task.yield()
        }
        XCTAssertTrue(remaining.isEmpty,"Authenticated delete must clear its exact reminder")

        session.clear()
        do {
            _ = try await session.messageReminders.list(account:11,allowed:{ true })
            XCTFail("Signing out must revoke even an explicitly forged old scope")
        } catch { XCTAssertEqual(error as? MessageReminders.Failure,.stale) }
        let next = try await ready(session,owner:22)
        let scope = try XCTUnwrap(session.chatListConnectionScope)
        XCTAssertNotEqual(scope,oldScope)
        let fresh = try await session.messageReminders.list(account:22,allowed:{ session.accepts(next) })
        XCTAssertTrue(fresh.isEmpty)
        XCTAssertFalse(allowed())
    }
}
#endif
