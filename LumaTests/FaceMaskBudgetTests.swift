#if DEBUG
import XCTest
@testable import ProMax

final class FaceMaskBudgetTests: XCTestCase {
    func testCaptureAndThermalLimits() {
        XCTAssertEqual(FaceMaskBudget(captureFPS:30,thermal:.nominal,lowPower:false).tier,.balanced)
        XCTAssertEqual(FaceMaskBudget(captureFPS:60,thermal:.nominal,lowPower:true).tier,.balanced)
        XCTAssertEqual(FaceMaskBudget(captureFPS:60,thermal:.serious,lowPower:false).tier,.economy)
        XCTAssertEqual(FaceMaskBudget(captureFPS:60,thermal:.critical,lowPower:false).tier,.stopped)
    }

    func testTwoSlowWindowsAndNoOscillation() {
        var policy = FaceMaskBudget(captureFPS:60,thermal:.nominal,lowPower:false)
        XCTAssertEqual(policy.tier,.high)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:42),.high)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:60),.high)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:42),.high)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:42),.balanced)
        for _ in 0..<6 {
            XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:30),.balanced)
        }
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:15),.balanced)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:15),.economy)
        XCTAssertFalse(policy.tier.whiskers)
        XCTAssertFalse(policy.tier.expression)
    }

    func testHeatAndPowerCeilingsNeverResumeAutomatically() {
        var policy = FaceMaskBudget(captureFPS:60,thermal:.nominal,lowPower:false)
        XCTAssertEqual(policy.update(thermal:.fair,lowPower:false,renderedFPS:nil),.balanced)
        XCTAssertEqual(policy.update(thermal:.serious,lowPower:false,renderedFPS:nil),.economy)
        XCTAssertEqual(policy.update(thermal:.critical,lowPower:false,renderedFPS:nil),.stopped)
        XCTAssertEqual(policy.update(thermal:.nominal,lowPower:false,renderedFPS:60),.stopped)
    }
}
#endif
