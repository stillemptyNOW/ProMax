import Foundation
import XCTest
@testable import ProMax

@MainActor private final class FakeLocalCenter: MessageReminderCenter {
    var ids = [String](), past = [String]()
    var permission = true, silentlyDrop = false
    var authorizeCount = 0, adds = 0
    var onAuthorize: (() -> Void)?, onAdd: (() -> Void)?
    func authorize() async throws -> Bool { authorizeCount += 1; onAuthorize?(); return permission }
    func pending() async -> [String] { ids }
    func delivered() async -> [String] { past }
    func add(_ reminder: MessageReminder) async throws {
        adds += 1; if !silentlyDrop { ids.append(reminder.id) }; onAdd?()
    }
    func erase(_ keys:[String]) { ids.removeAll { keys.contains($0) }; past.removeAll { keys.contains($0) } }
}

@MainActor final class MessageReminderTests: XCTestCase {
    let now = Date(timeIntervalSince1970:1_800_000_000)
    private func rig() -> (MessageReminders,FakeLocalCenter) {
        let c = FakeLocalCenter(); var state:MessageReminders.Owner?
        let n = now
        let s = MessageReminders(center:c,read:{state},write:{state=$0},now:{n})
        s.bind(12)
        return (s,c)
    }
    private func add(_ s:MessageReminders, _ message:Int=18, _ owner:Int=12, _ chat:Int = -7,
                     allowed:()->Bool = {true}) async throws {
        try await s.schedule(account:owner,chat:chat,message:message,date:now.addingTimeInterval(3600),allowed:allowed)
    }
    private func fails(_ reason:MessageReminders.Failure,_ body:() async throws -> Void) async {
        do { try await body(); XCTFail("Expected failure") }
        catch { XCTAssertEqual(error as? MessageReminders.Failure,reason) }
    }
    private func settle() async { for _ in 0..<12 { await Task.yield() } }

    func testExplicitSaveListRoundTripAndRemove() async throws {
        let (s,c) = rig()
        XCTAssertEqual(c.authorizeCount,0); XCTAssertEqual(c.adds,0)
        try await add(s)
        let rows = try await s.list(account:12,allowed:{true})
        XCTAssertEqual(rows.count,1); let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.chat,-7); XCTAssertEqual(row.message,18); XCTAssertEqual(row.date,now.addingTimeInterval(3600))
        XCTAssertEqual(MessageReminder(identifier:row.id),row)
        try s.remove(row,account:12,allowed:{true}); XCTAssertTrue(c.ids.isEmpty)
    }

    func testPermissionDeniedAndNoFakeConfirmation() async {
        let (s,c)=rig(); c.permission=false
        await fails(.denied) { try await self.add(s) }
        XCTAssertEqual(c.adds,0)
        c.permission = true; c.silentlyDrop = true
        await fails(.unconfirmed) { try await self.add(s) }
        XCTAssertTrue(c.ids.isEmpty)
    }

    func testDatesAndPointersRejectedBeforePermission() async {
        let (s,c)=rig()
        for d in [Double.nan,-1,30,31_622_401.0] {
            await fails(.invalidDate) { try await s.schedule(account:12,chat:3,message:4,
                date:self.now.addingTimeInterval(d),allowed:{true}) }
        }
        await fails(.stale) { try await self.add(s,0) }
        await fails(.stale) { try await self.add(s,1,13) }
        await fails(.stale) { try await self.add(s,1,12,0) }
        XCTAssertEqual(c.authorizeCount,0)
    }

    func testDuplicateAndPendingBudgetWithoutEviction() async throws {
        let(s,c)=rig(); try await add(s)
        await fails(.duplicate) { try await self.add(s) }
        let fixtureIDs=(0..<60).map{"unrelated-\($0)"}
        c.ids.append(contentsOf:fixtureIDs)
        await fails(.full) { try await self.add(s,19) }
        XCTAssertEqual(c.adds,1); XCTAssertTrue(Set(fixtureIDs).isSubset(of:Set(c.ids)))
    }

    func testPermissionReturnAfterScopeLossIsNotAdmission() async {
        let(s,c)=rig(); var valid=true
        c.onAuthorize={ valid=false }
        await fails(.stale) { try await self.add(s,allowed:{valid}) }
        XCTAssertEqual(c.adds,0)
    }

    func testLateOSAddAfterLogoutAndABACannotResurrect() async throws {
        let(s,c)=rig()
        c.onAdd={ s.signOut(); s.bind(13); s.bind(12) }
        await fails(.stale) { try await self.add(s) }
        await settle(); XCTAssertTrue(c.ids.isEmpty)
        c.onAdd=nil; try await add(s); await settle()
        XCTAssertEqual(c.ids.count,1)
    }

    func testABAFiltersOldDeliveredAndPendingButKeepsOtherAppAlerts() async throws {
        let (s,c)=rig(); try await add(s)
        let original = try XCTUnwrap(c.ids.first); c.past=[original,"foreground-max"]
        c.ids.append("different-feature")
        let oldRows = try await s.list(account:12,allowed:{true}); let old = try XCTUnwrap(oldRows.first)
        s.bind(13)
        await fails(.stale) { try s.remove(old,account:12,allowed:{true}) }
        let b = try await s.list(account:13,allowed:{true}); XCTAssertTrue(b.isEmpty)
        s.bind(12); try await add(s); await settle()
        XCTAssertFalse(c.ids.contains(original)); XCTAssertEqual(c.past,["foreground-max"])
        XCTAssertTrue(c.ids.contains("different-feature"))
        let a = try await s.list(account:12,allowed:{true}); XCTAssertEqual(a.count,1); XCTAssertNotEqual(a.first,old)
    }

    func testColdBootSameOwnerRetainsSchedule() async throws {
        let c=FakeLocalCenter(); var persisted:MessageReminders.Owner?
        func restart() -> MessageReminders {
            let device=MessageReminders(center:c,read:{persisted},write:{persisted=$0},now:{self.now})
            device.bind(12); return device
        }
        let before=restart(); try await add(before)
        let after=restart(); await settle()
        let rows=try await after.list(account:12,allowed:{true})
        XCTAssertEqual(rows.count,1); XCTAssertEqual(c.adds,1)
    }

    func testDeletionAndQuarantineOnlyCancelExactScope() async throws {
        let(s,c)=rig(); try await add(s); try await add(s,19); try await add(s,18,12,2)
        s.deleted(account:13,chat:-7,messages:nil)
        s.deleted(account:12,chat:-7,messages:[18])
        await settle()
        var rows=try await s.list(account:12,allowed:{true})
        XCTAssertEqual(rows.count,2); XCTAssertFalse(rows.contains{$0.chat == -7 && $0.message == 18})
        s.deleted(account:12,chat:-7,messages:nil); await settle()
        rows=try await s.list(account:12,allowed:{true}); XCTAssertEqual(rows.map(\.chat),[2])
        XCTAssertEqual(c.adds,3)
    }

    func testCanonicalNamespaceOnlyAndNoTextInPayloadType() async throws {
        let(s,c)=rig(); try await add(s)
        let r=try XCTUnwrap(c.ids.first); XCTAssertNotNil(MessageReminder(identifier:r))
        for bad in [r.replacingOccurrences(of:"/-7/",with:"/-07/"),r.replacingOccurrences(of:"/18/",with:"/0/"),
                    r+" ", "max.foo",r.replacingOccurrences(of:"pm.rem.1",with:"other")] {
            XCTAssertNil(MessageReminder(identifier:bad))
        }
        XCTAssertEqual(Set(Mirror(reflecting:try XCTUnwrap(MessageReminder(identifier:r))).children.compactMap(\.label)),
                       Set(["namespace","chat","message","second","nonce"]))
    }
}

#if canImport(UserNotifications)
import UserNotifications
@MainActor final class IOSMessageReminderPayloadTests: XCTestCase {
    // Builds the real system request, never contacts the center or schedules it.
    func testGenericNotificationOneTimeFixedUTCTimeWithoutTextOrDeepLink() async throws {
        let when = Int(Date().addingTimeInterval(86_400).timeIntervalSince1970)
        let entry = MessageReminder(namespace:UUID(),chat:-41,message:115,second:when)
        let request = IOSMessageReminderCenter.request(entry)
        XCTAssertEqual(request.identifier,entry.id)
        XCTAssertTrue(request.content.userInfo.isEmpty)
        XCTAssertEqual(request.content.body,"Вы просили напомнить о сообщении.")
        XCTAssertEqual(request.content.title,"ProMax")
        XCTAssertTrue(request.content.subtitle.isEmpty && request.content.threadIdentifier.isEmpty)
        XCTAssertTrue(request.content.attachments.isEmpty)
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(),0)
        let scheduled = try XCTUnwrap(trigger.nextTriggerDate())
        XCTAssertEqual(scheduled.timeIntervalSince1970,entry.date.timeIntervalSince1970,accuracy:1)
    }
}
#endif
