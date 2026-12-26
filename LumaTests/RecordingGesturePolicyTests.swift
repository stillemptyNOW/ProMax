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

    func testUnevenWaveformBucketsKeepEverySamplePeak() {
        var wave = RecordingWaveform()
        for decibels in [-60.0, -30.0, -60.0, 0.0, -15.0] {
            wave.add(decibels: decibels)
        }
        XCTAssertEqual(wave.bars(count: 3), [0, 0.5, 1])
        XCTAssertEqual(wave.bars(count: 2), [0.5, 1])
        XCTAssertEqual(wave.bars(count: 1), [1])
        XCTAssertEqual(wave.bars(count: 5), [0, 0.5, 0, 1, 0.75])
        XCTAssertEqual(wave.bars(count: 160), [0, 0.5, 0, 1, 0.75])
        XCTAssertTrue(wave.bars(count: 0).isEmpty)
        XCTAssertTrue(wave.bars(count: 161).isEmpty)
    }

    func testWaveformSampleBudgetAndFiniteClamping() {
        var wave = RecordingWaveform()
        wave.add(decibels: -120)
        wave.add(decibels: 10)
        wave.add(decibels: .infinity)
        XCTAssertEqual(wave.samples, [0, 1])
        for _ in 2..<2400 { wave.add(decibels: -60) }
        wave.add(decibels: 0)
        XCTAssertEqual(wave.samples.count, 2400)
        XCTAssertEqual(wave.samples.last, 0)
        XCTAssertEqual(wave.bars(count: 160).count, 160)
        XCTAssertEqual(wave.bars(count: 160).max(), 1)
    }
}
