import XCTest
@testable import ProMax

final class OutlineBubbleGroupingTests: XCTestCase {
    private let time = 1767268800000

    private func message(sender:Int,time:Int,id:Int = 1) -> RemoteMessage {
        RemoteMessage(["id":id,"sender":sender,"time":time,"text":"Синтетическое сообщение"])!
    }

    func testOnlySameKnownSenderInShortOrderedRun() {
        let first = message(sender:7,time:time)
        XCTAssertTrue(OutlineBubbleGrouping.canJoin(first,message(sender:7,time:time+10_000,id:2)))
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(first,message(sender:8,time:time+10_000,id:2)))
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(first,message(sender:7,time:time+180_001,id:2)))
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(first,message(sender:7,time:time-1,id:2)))
        let missing = message(sender:0,time:time)
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(missing,message(sender:0,time:time+1,id:2)))
    }

    func testInvalidTimestampsNeverRenderOrJoin() {
        XCTAssertNil(OutlineBubbleGrouping.messageDate(0))
        XCTAssertNil(OutlineBubbleGrouping.messageDate(-1))
        XCTAssertNil(OutlineBubbleGrouping.messageDate(Int.max))
        XCTAssertNotNil(OutlineBubbleGrouping.messageDate(time))
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(message(sender:7,time:0),message(sender:7,time:1,id:2)))
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(message(sender:7,time:Int.max-1),message(sender:7,time:Int.max,id:2)))
    }

    func testMidnightBreaksGroupEvenWhenGapIsShort() throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT:0))
        let midnight = try XCTUnwrap(calendar.date(from:DateComponents(year:2026,month:12,day:25)))
        let ms = Int(midnight.timeIntervalSince1970*1000)
        XCTAssertFalse(OutlineBubbleGrouping.canJoin(message(sender:7,time:ms-1000),
                       message(sender:7,time:ms+1000,id:2),calendar:calendar))
    }
}
