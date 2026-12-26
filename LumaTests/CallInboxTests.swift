import XCTest
@testable import ProMax

final class CallInboxTests: XCTestCase {
    let invite: Fields = ["conversationId": "a", "callerId": 2]
    func end(_ id: String, removed: Bool = false) -> Fields {
        ["status": removed ? "REMOVED" : "SENT",
         "attaches": [["_type": "CALL", "conversationId": id, "hangupType": "CANCELED"] as Fields]]
    }

    func testDuplicateDeliveriesAfterDismissalDoNotRingAgain() {
        var box = MaxCallInbox()
        XCTAssertTrue(box.start(invite))
        XCTAssertEqual(box.current?.caller, 2)
        box.current = nil
        XCTAssertFalse(box.start(invite))
        XCTAssertNil(box.current)
    }

    func testOnlyMatchingFinishedRecordClearsPendingCall() {
        var box = MaxCallInbox()
        XCTAssertTrue(box.start(invite))
        box.finish(end("b"))
        box.finish(end("a", removed: true))
        XCTAssertEqual(box.current?.id, "a")
        box.finish(end("a"))
        XCTAssertNil(box.current)
    }

    func testOutOfOrderCancelAndInvalidInvites() {
        var box = MaxCallInbox()
        box.finish(end("a"))
        XCTAssertFalse(box.start(invite))
        XCTAssertFalse(box.start(["conversationId": "", "callerId": 4]))
        XCTAssertFalse(box.start(["conversationId": "b"]))
    }
}
