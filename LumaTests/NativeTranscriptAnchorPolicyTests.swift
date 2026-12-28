import XCTest
@testable import ProMax

final class NativeTranscriptAnchorPolicyTests: XCTestCase {
    typealias Policy = NativeTranscriptAnchorPolicy<String, Int>
    typealias Snapshot = Policy.Snapshot
    private func snapshot(_ latest: Int? = 10, scope: String = "a:1:chat", suspended: Bool = false,
                          admitted: Bool = true) -> Snapshot {
        .init(scope: scope, latest: latest, suspended: suspended, admitted: admitted)
    }
    private func measurement(_ snapshot: Snapshot, distance: CGFloat, height: CGFloat = 600) -> Policy.Measurement {
        .init(snapshot: snapshot, contentBottom: 1000, visibleBottom: 1000 - distance, viewportHeight: height)
    }

    func testInitialEmptyThenFirstHistoryAndRepeatedUpdate() {
        var policy = Policy()
        XCTAssertNil(policy.update(snapshot(nil)))
        XCTAssertEqual(policy.update(snapshot()), 10)
        XCTAssertNil(policy.update(snapshot()))
        XCTAssertTrue(policy.followsLatest)
    }

    func testIncomingFollowsNearButNeverWhenReadingOldRows() {
        var policy = Policy()
        let first = snapshot()
        XCTAssertEqual(policy.update(first), 10)
        XCTAssertNil(policy.observe(measurement(first, distance: 48)))
        let next = snapshot(11)
        XCTAssertEqual(policy.update(next), 11)
        XCTAssertNil(policy.observe(measurement(next, distance: 49)))
        XCTAssertTrue(policy.offersJump)
        XCTAssertNil(policy.update(snapshot(12)))
        XCTAssertTrue(policy.offersJump)
    }

    func testOlderPaginationDoesNotRequestAnotherJump() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 500))
        XCTAssertNil(policy.update(first))
        XCTAssertNil(policy.observe(measurement(first, distance: 800)))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertTrue(policy.offersJump)
    }

    func testKeyboardResizeFollowsOnlyPreviouslyNear() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 0))
        XCTAssertEqual(policy.observe(measurement(first, distance: 200, height: 400)), 10)
        XCTAssertEqual(policy.observe(measurement(first, distance: 300, height: 380)), 10)
        _ = policy.observe(measurement(first, distance: 0, height: 400))
        _ = policy.observe(measurement(first, distance: 400, height: 400))
        XCTAssertNil(policy.observe(measurement(first, distance: 600, height: 200)))
        XCTAssertFalse(policy.followsLatest)
    }

    func testScopeSwitchResetsAndRejectsLateGeometryAndExplicitJump() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 600))
        let second = snapshot(10, scope: "a:2:newchat")
        XCTAssertEqual(policy.update(second), 10)
        XCTAssertFalse(policy.measured)
        XCTAssertNil(policy.observe(measurement(first, distance: 900)))
        XCTAssertNil(policy.jump(scope: first.scope))
        XCTAssertTrue(policy.followsLatest)
        let third = snapshot(10, scope: "b:2:newchat")
        XCTAssertEqual(policy.update(third), 10)
    }

    func testSearchAndBookmarkOwnTheirScrollAndDoNotFollowOnExit() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        let searching = snapshot(nil, suspended: true)
        XCTAssertNil(policy.update(searching))
        XCTAssertNil(policy.jump(scope: searching.scope))
        XCTAssertNil(policy.observe(measurement(searching, distance: 0)))
        XCTAssertNil(policy.update(snapshot(12)))
        XCTAssertNil(policy.update(snapshot(13)))
        XCTAssertFalse(policy.followsLatest)
    }

    func testOwnAcknowledgedSendOrExplicitJumpRestoresFollow() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 500))
        let next = snapshot(11)
        XCTAssertNil(policy.update(next))
        XCTAssertEqual(policy.jump(scope: next.scope), 11)
        XCTAssertFalse(policy.offersJump)
        XCTAssertEqual(policy.update(snapshot(12)), 12)
    }

    func testStaleGeometryFromPriorNewestDoesNotOverrideAwayReader() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 500))
        let next = snapshot(11)
        XCTAssertNil(policy.update(next))
        XCTAssertNil(policy.observe(measurement(first, distance: 0)))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertTrue(policy.offersJump)
    }

    func testInitialBookmarkDoesNotJumpToNewestWhenHistoryArrives() {
        var policy = Policy()
        XCTAssertNil(policy.update(snapshot(nil, suspended: true)))
        XCTAssertNil(policy.update(snapshot(suspended: true)))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertNil(policy.jump(scope: snapshot().scope))
        XCTAssertNil(policy.update(snapshot()))
    }

    func testInitialHiddenPreAuthWaitsForFirstValidAdmission() {
        var policy = Policy()
        let hidden = snapshot(admitted: false)
        XCTAssertNil(policy.update(hidden))
        XCTAssertNil(policy.observe(measurement(hidden, distance: 0)))
        XCTAssertNil(policy.jump(scope: hidden.scope))
        XCTAssertFalse(policy.measured)
        XCTAssertFalse(policy.followsLatest)
        XCTAssertEqual(policy.update(snapshot(12)), 12)
        XCTAssertNil(policy.update(snapshot(12)))
    }

    func testHiddenIncomingDoesNotMoveOrChangeAwayIntentOnResume() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 500))
        let hidden = snapshot(11, admitted: false)
        XCTAssertNil(policy.update(hidden))
        XCTAssertNil(policy.observe(measurement(hidden, distance: 0)))
        XCTAssertNil(policy.observe(measurement(first, distance: 0)))
        XCTAssertNil(policy.jump(scope: hidden.scope))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertNil(policy.update(snapshot(12)))
        XCTAssertFalse(policy.measured)
        XCTAssertFalse(policy.followsLatest)
        XCTAssertNil(policy.update(snapshot(13)))
    }

    func testHiddenWhileFollowingResumesWithoutUnsolicitedCatchup() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 0))
        let hidden = snapshot(11, admitted: false)
        XCTAssertNil(policy.update(hidden))
        XCTAssertTrue(policy.followsLatest)
        XCTAssertNil(policy.observe(measurement(hidden, distance: 700)))
        XCTAssertNil(policy.update(snapshot(12)))
        XCTAssertFalse(policy.measured)
        XCTAssertNil(policy.update(snapshot(13))) // no new viewport sample yet
        _ = policy.observe(measurement(snapshot(13), distance: 700))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertNil(policy.update(snapshot(14)))
    }

    func testHiddenNewScopeOnlyInitializesWhenActuallyAdmitted() {
        var policy = Policy()
        _ = policy.update(snapshot())
        let hidden = snapshot(11, scope: "b:2:newchat", admitted: false)
        XCTAssertNil(policy.update(hidden))
        XCTAssertNil(policy.observe(measurement(hidden, distance: 0)))
        XCTAssertNil(policy.jump(scope: hidden.scope))
        XCTAssertEqual(policy.update(snapshot(12, scope: hidden.scope)), 12)
    }

    func testInvalidMeasurementsNeverInventVisibility() {
        var policy = Policy()
        let first = snapshot()
        _ = policy.update(first)
        _ = policy.observe(measurement(first, distance: 600))
        XCTAssertNil(policy.observe(measurement(first, distance: -.infinity)))
        XCTAssertNil(policy.observe(measurement(first, distance: 0, height: 0)))
        XCTAssertFalse(policy.followsLatest)
        XCTAssertTrue(policy.offersJump)
    }
}
