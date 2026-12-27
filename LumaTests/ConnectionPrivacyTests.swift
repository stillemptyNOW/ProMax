import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ProMax

final class ConnectionPrivacyTests: XCTestCase {
    func testNeutralHandshakeAndExplicitProfiles() {
        let profile = MaxConnectionPrivacy.profile(.standard)
        XCTAssertEqual(profile["osVersion"] as? String,"iOS")
        XCTAssertEqual(profile["timezone"] as? String,"UTC")
        XCTAssertEqual(profile["screen"] as? String,"844x390 3.0x")
        XCTAssertEqual(profile["headerUserAgent"] as? String,"ProMax/0.1.0")
        XCTAssertEqual(Set(profile.keys),Set(["deviceType","pushDeviceType","locale","deviceLocale","osVersion","deviceName","headerUserAgent","isPwa","appVersion","screen","timezone"]))
        for model in LoginDevice.presets {
            let custom = MaxConnectionPrivacy.profile(model)
            XCTAssertEqual(custom["deviceName"] as? String,model.name)
            XCTAssertEqual(custom["osVersion"] as? String,model.os)
            XCTAssertEqual(custom["screen"] as? String,model.screen)
            XCTAssertEqual(custom["timezone"] as? String,"UTC")
            XCTAssertEqual(custom["deviceType"] as? String,"WEB")
        }
    }

    func testNoCookiesCredentialsOrCache() {
        let config = MaxConnectionPrivacy.configuration()
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertEqual(config.httpCookieAcceptPolicy,.never)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertEqual(config.requestCachePolicy,.reloadIgnoringLocalCacheData)
    }

    #if canImport(UIKit)
    @MainActor func testInactiveAndCancelledSearchNeverTransmits() async throws {
        let session = MaxSession()
        var ops = [Int]()
        session.fixture = { opcode,body in
            ops.append(opcode)
            switch opcode {
            case 17: return ["token":"fixture"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19:
                XCTAssertEqual(body?["interactive"] as? Bool,false)
                return ["profile":["contact":["id":3]],"contacts":[Fields](),"chats":[["id":123,"title":"Fixture"] as Fields]]
            case 49:
                XCTAssertEqual(body?["interactive"] as? Bool,false)
                return ["messages":[Fields]()]
            default: XCTFail("Unexpected network operation"); throw WireError.missing
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("test")
        XCTAssertEqual(session.stage,.ready)
        _ = try await session.delayed(123)
        var checked = false
        do {
            _ = try await session.searchMessages("private fixture",in:123) { checked = true; return false }
            XCTFail("Search without admission")
        } catch { XCTAssertTrue(checked) }
        XCTAssertEqual(ops,[17,18,19,49])
    }
    #endif
}
