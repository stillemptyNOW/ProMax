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

    @MainActor func testExpandedHeroAndSearchAreDistinctUsableControls() {
        let app = settings()
        let search = app.buttons["settings-open-search"]
        let title = app.staticTexts.matching(identifier:"settings-expanded-title").firstMatch
        let hero = app.buttons.matching(identifier:"settings-open-profile").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:8))
        XCTAssertTrue(hero.waitForExistence(timeout:8))
        XCTAssertTrue(hero.isHittable && hero.isEnabled && search.isHittable)
        XCTAssertEqual(title.label,"Настройки")
        XCTAssertLessThan(abs(title.frame.midX-app.frame.midX),18)
        XCTAssertGreaterThanOrEqual(search.frame.width,44)
        XCTAssertGreaterThanOrEqual(search.frame.height,44)
        XCTAssertLessThanOrEqual(search.frame.maxY,hero.frame.minY+1,
                                 "Profile and search must not overlap")
        XCTAssertLessThan(hero.frame.height,app.frame.height*0.24,
                          "The actionable profile hero should not consume the screen")
        XCTAssertTrue((hero.value as? String)?.contains("Алекс") == true)
        XCTAssertTrue((hero.value as? String)?.contains("ID 1") == true)
        hero.tap()
        XCTAssertTrue(app.navigationBars["Мой профиль MAX"].waitForExistence(timeout:8))
        let copy = app.descendants(matching:.any).matching(identifier:"profile-id-copy").firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout:12))
        XCTAssertEqual(copy.label,"Скопировать ID MAX 1")
        let date = app.descendants(matching:.any).matching(identifier:"profile-registration-date").firstMatch
        XCTAssertTrue(date.waitForExistence(timeout:12))
        XCTAssertEqual(date.value as? String,"15.06.2025")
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
        let pinned = app.buttons.matching(identifier:"settings-compact-title").firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout:8))
        XCTAssertTrue(pinned.isHittable && pinned.isEnabled)
        let expanded = app.buttons.matching(identifier:"settings-open-profile").firstMatch
        if expanded.exists {
            XCTAssertFalse(expanded.isHittable || expanded.isEnabled,
                           "The offscroll expanded link must not remain active behind the pinned header")
        }
        XCTAssertTrue((pinned.value as? String)?.contains("ID 1") == true)
        XCTAssertLessThan(abs(pinned.frame.midX-app.frame.midX),18)
        let search = app.buttons["settings-open-search"]
        XCTAssertLessThan(pinned.frame.maxX,search.frame.minX,
                          "Pinned profile must not cover search")
        let transfer = app.buttons["Настройки по ссылке"]
        XCTAssertTrue(transfer.isHittable)
        XCTAssertLessThanOrEqual(transfer.frame.maxY,app.tabBars.firstMatch.frame.minY)
        pinned.tap()
        let profileNav = app.navigationBars["Мой профиль MAX"]
        XCTAssertTrue(profileNav.waitForExistence(timeout:8))
        let back = profileNav.buttons.firstMatch
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(search.waitForExistence(timeout:8))
        app.scrollViews.firstMatch.swipeDown()
        XCTAssertTrue(app.buttons["Мой профиль"].isHittable)
        XCTAssertTrue(app.buttons.matching(identifier:"settings-open-profile").firstMatch.isHittable)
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
