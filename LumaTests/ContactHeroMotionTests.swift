import XCTest
@testable import ProMax

final class ContactHeroMotionTests: XCTestCase {
    func testExpansionProgressIsContinuousAndBounded() {
        let collapsed = ContactHeroMotion.expansion(expanded:false,drag:0,pull:0,instant:false)
        let middle = ContactHeroMotion.expansion(expanded:false,drag:75,pull:0,instant:false)
        let expanded = ContactHeroMotion.expansion(expanded:false,drag:900,pull:0,instant:false)
        XCTAssertEqual(collapsed,0)
        XCTAssertEqual(middle,0.5)
        XCTAssertEqual(expanded,1)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:false,drag:0,pull:60,instant:false),0.5)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-75,pull:0,instant:false),0.5)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-900,pull:0,instant:false),0)
    }

    func testReleaseThresholdSupportsReverseGesture() {
        XCTAssertTrue(ContactHeroMotion.settle(expanded:false,drag:90,predicted:110))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:15,predicted:20))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:true,drag:-90,predicted:-110))
        XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:-15,predicted:-20))
    }

    func testReduceMotionUsesDiscreteStatesAndTitleClamps() {
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:false,drag:150,pull:120,instant:true),0)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-150,pull:0,instant:true),1)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:100,headerHeight:250,instant:false),0)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:false),1)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-110,headerHeight:250,instant:true),0)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:true),1)
        XCTAssertEqual(ContactHeroMotion.mix(106,400,0.5),253)
    }
}
