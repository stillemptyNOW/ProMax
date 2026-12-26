import XCTest

final class NativeSettingsNavigationTests: XCTestCase {
    @MainActor private func settings() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","chats","--promax-preview-theme","oled",
                               "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let tab = app.tabBars.buttons["Настройки"]
        XCTAssertTrue(tab.waitForExistence(timeout:20))
        tab.tap()
        XCTAssertTrue(app.buttons["settings-open-search"].waitForExistence(timeout:8))
        return app
    }

    @MainActor func testSearchOpensRealAppearanceRouteWithoutPermanentSearchBar() {
        let app = settings()
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        app.buttons["settings-open-search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:8))
        field.tap()
        field.typeText("OLED")
        let hits = app.buttons.matching(NSPredicate(format:"label == %@", "Оформление"))
        XCTAssertTrue(hits.firstMatch.waitForExistence(timeout:8))
        XCTAssertFalse(app.buttons["Архив историй"].exists)
        hits.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Оформление"].waitForExistence(timeout:8))
    }

    @MainActor func testScrolledHeroPinsWithoutCoveringLastAction() {
        let app = settings()
        let scroll = app.scrollViews.firstMatch
        scroll.swipeUp()
        let pinned = app.descendants(matching:.any).matching(identifier:"settings-compact-title").firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout:8))
        let transfer = app.buttons["Настройки по ссылке"]
        XCTAssertTrue(transfer.isHittable)
        XCTAssertLessThanOrEqual(transfer.frame.maxY,app.tabBars.firstMatch.frame.minY)
        scroll.swipeDown()
        XCTAssertTrue(app.buttons["Мой профиль"].isHittable)
    }

    @MainActor func testBrandRowLinksToRealTools() {
        let app = settings()
        let brand = app.descendants(matching:.any).matching(identifier:"preview-settings-appearance").firstMatch
        XCTAssertTrue(brand.isHittable)
        brand.tap()
        XCTAssertTrue(app.navigationBars["ProMax"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["Обновления"].exists)
        app.buttons["Настройки по ссылке"].tap()
        XCTAssertTrue(app.navigationBars["Настройки по ссылке"].waitForExistence(timeout:8))
    }
}
