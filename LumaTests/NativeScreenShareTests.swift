import XCTest
@testable import ProMax

final class NativeScreenShareTests: XCTestCase {
    func testCapsNeverPromoteUserPreference() {
        XCTAssertEqual(ShareFrameLimit.smooth.effective(networkLimited: true, thermallyLimited: false), .standard)
        XCTAssertEqual(ShareFrameLimit.standard.effective(networkLimited: false, thermallyLimited: true), .economy)
        XCTAssertEqual(ShareFrameLimit.economy.effective(networkLimited: false, thermallyLimited: false), .economy)
    }

    func testTimestampsAndStop() {
        let gate = ShareVideoFrameGate(limit: .standard)
        XCTAssertFalse(gate.admit(seconds: .nan))
        XCTAssertTrue(gate.admit(seconds: 0))
        XCTAssertFalse(gate.admit(seconds: 0))
        XCTAssertFalse(gate.admit(seconds: 1.0 / 60))
        XCTAssertTrue(gate.admit(seconds: 2.0 / 60))
        XCTAssertFalse(gate.admit(seconds: 1.0 / 60))
        XCTAssertTrue(gate.admit(seconds: 10))
        XCTAssertFalse(gate.admit(seconds: 10.001))
        gate.end()
        XCTAssertFalse(gate.admit(seconds: 11))
    }

    func testSizeWithoutUpscale() {
        let hd = ShareSizeLimit.hd
        XCTAssertEqual(hd.dimensions(width: 1080, height: 1920)?.0, 720)
        XCTAssertEqual(hd.dimensions(width: 1920, height: 1080)?.1, 720)
        XCTAssertEqual(hd.dimensions(width: 641, height: 359)?.0, 640)
        XCTAssertNil(hd.dimensions(width: 0, height: 1080))
    }

    func testFrameCapsAt120Hz() {
        for limit in ShareFrameLimit.allCases {
            let gate = ShareVideoFrameGate(limit: limit)
            let accepted = (0..<120).filter { gate.admit(seconds: Double($0) / 120) }.count
            XCTAssertEqual(accepted, limit.rawValue)
        }
    }
}
