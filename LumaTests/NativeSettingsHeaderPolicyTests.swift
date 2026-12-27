import XCTest
@testable import ProMax

final class NativeSettingsHeaderPolicyTests: XCTestCase {
    func testMissingIdentityStaysMissing() {
        XCTAssertNil(NativeSettingsIdentity.trimmed(nil))
        XCTAssertNil(NativeSettingsIdentity.trimmed(" \n\t"))
        XCTAssertEqual(NativeSettingsIdentity.initials(nil),"")
    }
    func testInitialsUseAtMostTwoGraphemes() {
        XCTAssertEqual(NativeSettingsIdentity.trimmed("  Алекс Р. \n"),"Алекс Р.")
        XCTAssertEqual(NativeSettingsIdentity.initials("  алекс   романов тест "),"АР")
        XCTAssertEqual(NativeSettingsIdentity.initials("👩🏽‍💻 Про"),"👩🏽‍💻П")
        XCTAssertEqual(NativeSettingsIdentity.initials("Ю"),"Ю")
    }
    func testScrollRoundTripAvoidsFlicker() {
        var pinned = false
        let actual = [170,14,0,3,1,17,18,16,23].map { y in
            pinned = NativeSettingsHeaderMotion.compact(current:pinned,heroBottomInScroll:CGFloat(y))
            return pinned
        }
        XCTAssertEqual(actual,[false,false,true,true,true,true,false,false,false])
    }
    func testReservedHeaderKeepsFullControlInsideAndScrollBoundaryExact() {
        XCTAssertEqual(NativeSettingsHeaderMotion.controlSize,44)
        XCTAssertGreaterThanOrEqual(NativeSettingsHeaderMotion.headerHeight,NativeSettingsHeaderMotion.controlSize)
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:false,heroBottomInScroll:1))
        XCTAssertTrue(NativeSettingsHeaderMotion.compact(current:false,heroBottomInScroll:0))
        XCTAssertTrue(NativeSettingsHeaderMotion.compact(current:true,heroBottomInScroll:17.99))
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:true,heroBottomInScroll:18))
    }
    func testPullToStretchNeverClaimsACollapsedHeader() {
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:false,heroBottomInScroll:350))
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:true,heroBottomInScroll:350))
        XCTAssertTrue(NativeSettingsHeaderMotion.compact(current:true,heroBottomInScroll:.nan))
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:false,heroBottomInScroll:.infinity))
    }
}
