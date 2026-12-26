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
        let actual = [170,60,46,49,47,63,64,62,69].map { y in
            pinned = NativeSettingsHeaderMotion.compact(current:pinned,heroBottom:CGFloat(y))
            return pinned
        }
        XCTAssertEqual(actual,[false,false,true,true,true,true,false,false,false])
    }
    func testPullToStretchNeverClaimsACollapsedHeader() {
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:false,heroBottom:350))
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:true,heroBottom:350))
        XCTAssertTrue(NativeSettingsHeaderMotion.compact(current:true,heroBottom:.nan))
        XCTAssertFalse(NativeSettingsHeaderMotion.compact(current:false,heroBottom:.infinity))
    }
}
