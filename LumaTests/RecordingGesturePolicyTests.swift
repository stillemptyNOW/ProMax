import XCTest
@testable import ProMax

final class RecordingGesturePolicyTests: XCTestCase {
    func testReleaseBeforePermissionCannotStartCamera() {
        var policy = RecordingGesturePolicy()
        guard case let .requestPermission(id) = policy.begin() else { return XCTFail() }
        XCTAssertEqual(policy.release(), .cancel)
        XCTAssertEqual(policy.permission(id, granted: true), .none)
        XCTAssertEqual(policy.phase, .idle)
    }
    func testLockThenReviewRequiresExplicitStop() {
        var policy = RecordingGesturePolicy()
        guard case let .requestPermission(id) = policy.begin() else { return XCTFail() }
        XCTAssertEqual(policy.permission(id, granted: true), .startCapture)
        _ = policy.drag(x: -10, y: -70)
        XCTAssertEqual(policy.phase, .locked)
        XCTAssertEqual(policy.release(), .none)
        XCTAssertEqual(policy.finish(), .finishForReview)
        _ = policy.finished(id, valid: true)
        XCTAssertEqual(policy.phase, .review)
        XCTAssertEqual(policy.cancel(), .cancel)
    }
    func testSlideCancelAndMetering() {
        var policy = RecordingGesturePolicy()
        guard case let .requestPermission(id) = policy.begin() else { return XCTFail() }
        _ = policy.permission(id, granted: true)
        XCTAssertEqual(policy.drag(x: -90, y: -20), .cancel)
        var wave = RecordingWaveform()
        XCTAssertTrue(wave.bars().isEmpty)
        wave.add(decibels: -60); wave.add(decibels: 0); wave.add(decibels: .nan)
        XCTAssertEqual(wave.bars(count: 2), [0, 1])
    }
}
