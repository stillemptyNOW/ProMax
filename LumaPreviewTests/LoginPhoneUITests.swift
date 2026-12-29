import XCTest

final class LoginPhoneUITests: XCTestCase {
    @MainActor func testDefaultPhoneReachesCodeWhenServerListsHomeSeparately() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","login","--promax-preview-theme","oled","-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launchArguments += ["-max.directTLS","YES"] // stale beta preference cannot enable removed transport
        app.launch()
        let field = app.textFields["login-phone"]
        XCTAssertTrue(field.waitForExistence(timeout:20))
        XCTAssertFalse(app.switches["login-direct-tls"].exists)
        field.tap()
        field.typeText("0000000000")
        let send = app.buttons["Получить код"]
        if !send.isHittable { app.swipeUp() }
        send.tap()
        let confirm = app.buttons["Запросить код"]
        XCTAssertTrue(confirm.waitForExistence(timeout:10))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Код подтверждения"].waitForExistence(timeout:15))
    }

    @MainActor func testMaskedPhoneAndCountryChange() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","login","--promax-preview-theme","oled","-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let field = app.textFields["login-phone"]
        XCTAssertTrue(field.waitForExistence(timeout:20))
        let send = app.buttons["Получить код"]
        XCTAssertFalse(send.isEnabled)
        field.tap()
        field.typeText("123456789")
        XCTAssertFalse(send.isEnabled)
        field.typeText("0")
        XCTAssertEqual(field.value as? String,"123 456-78-90")
        XCTAssertTrue(send.isEnabled)
        field.typeText("12345")
        XCTAssertEqual(field.value as? String,"123 456-78-90")
        XCTAssertTrue(send.isEnabled)
        app.buttons["login-country"].tap()
        let by = app.buttons["login-country-BY"]
        XCTAssertTrue(by.waitForExistence(timeout:10))
        by.tap()
        XCTAssertTrue(field.waitForExistence(timeout:10))
        XCTAssertFalse(send.isEnabled)
        field.tap()
        field.typeText("123456789")
        XCTAssertEqual(field.value as? String,"12 345-67-89")
        XCTAssertTrue(send.isEnabled)
        field.typeText("0")
        XCTAssertEqual(field.value as? String,"12 345-67-89")
        XCTAssertTrue(send.isEnabled)
    }
}
