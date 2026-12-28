#if DEBUG
import XCTest
@testable import ProMax

final class DialogAlertTests: XCTestCase {
    @MainActor private func login(_ session:MaxSession, owner:Int=1, muted:Bool=false, duplicate:Bool=false) async {
        session.fixture = { op,_ in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19:
                let dialog:Fields = ["id":7,"type":"DIALOG","participants":[String(owner):true,"2":true],"muted":muted]
                var other = dialog
                other["id"] = 8
                if !duplicate { other["type"] = "GROUP" }
                return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[dialog,other]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
    }

    @MainActor func testToggleAndStaleMenu() async throws {
        let s=MaxSession()
        await login(s)
        let a=try XCTUnwrap(s.dialogAlertAction(peer:2))
        XCTAssertTrue(s.allowsLocalMessageAlert(chat:7))
        s.toggleDialogAlerts(a)
        s.toggleDialogAlerts(a)
        XCTAssertFalse(s.allowsLocalMessageAlert(chat:7))
        XCTAssertTrue(s.allowsLocalMessageAlert(chat:8))
        XCTAssertEqual(s.chats[7]?.muted,false)
        let b=try XCTUnwrap(s.dialogAlertAction(peer:2))
        s.disconnectFixture()
        XCTAssertNil(s.dialogAlertAction(peer:2))
        await login(s)
        s.toggleDialogAlerts(b)
        XCTAssertFalse(s.allowsLocalMessageAlert(chat:7))
        s.toggleDialogAlerts(try XCTUnwrap(s.dialogAlertAction(peer:2)))
        XCTAssertTrue(s.allowsLocalMessageAlert(chat:7))
    }

    @MainActor func testOwnerAndServerPrecedence() async throws {
        let s=MaxSession()
        await login(s)
        let a=try XCTUnwrap(s.dialogAlertAction(peer:2))
        s.toggleDialogAlerts(a)
        s.clear()
        await login(s,owner:3)
        s.toggleDialogAlerts(a)
        XCTAssertTrue(s.allowsLocalMessageAlert(chat:7))
        s.clear()
        await login(s,muted:true)
        for _ in 0..<2 { s.toggleDialogAlerts(try XCTUnwrap(s.dialogAlertAction(peer:2))) }
        XCTAssertFalse(s.allowsLocalMessageAlert(chat:7))
    }

    @MainActor func testAmbiguousOrUnknownPeer() async {
        let s=MaxSession()
        await login(s,duplicate:true)
        XCTAssertNil(s.dialogAlertAction(peer:2))
        XCTAssertNil(s.dialogAlertAction(peer:9))
        XCTAssertNil(s.dialogAlertAction(peer:1))
    }
}
#endif
