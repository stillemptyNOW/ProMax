import XCTest

final class NativeThemePresetUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func openThemeList(_ app:XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons["Настройки"]
        XCTAssertTrue(tab.waitForExistence(timeout:20))
        tab.tap()
        let appearance = app.buttons["Оформление"]
        if !appearance.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(appearance.waitForExistence(timeout:15))
        appearance.tap()
        XCTAssertTrue(app.navigationBars["Оформление"].waitForExistence(timeout:12))
        let route = app.buttons["native-theme-presets-open"]
        if !route.isHittable {
            let scroll = app.collectionViews.firstMatch
            if scroll.exists { scroll.swipeUp() } else { app.scrollViews.firstMatch.swipeUp() }
        }
        XCTAssertTrue(route.waitForExistence(timeout:15))
        XCTAssertTrue(route.isHittable)
        return route
    }

    @MainActor func testPresetChangesActualSettingsRouteAndFixtureResetsOnRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","chats","--promax-preview-theme","oled","-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let route = openThemeList(app)
        XCTAssertEqual(route.value as? String,"Системная")
        route.tap()
        let list = app.navigationBars["Цветовая тема"]
        XCTAssertTrue(list.waitForExistence(timeout:15))
        let aurora = app.buttons["native-theme-preset-aurora"]
        XCTAssertTrue(aurora.waitForExistence(timeout:10))
        aurora.tap()
        XCTAssertEqual(aurora.value as? String,"Выбрана")
        XCTAssertEqual(app.buttons["native-theme-preset-system"].value as? String,"Не выбрана")
        let screenshot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        screenshot.name = "NativeThemePreset-Aurora"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        list.buttons.firstMatch.tap()
        XCTAssertTrue(route.waitForExistence(timeout:10))
        XCTAssertEqual(route.value as? String,"Аврора")
        app.terminate()
        app.launch()
        let reset = openThemeList(app)
        XCTAssertEqual(reset.value as? String,"Системная")
    }
}
