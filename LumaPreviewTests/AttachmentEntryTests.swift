#if DEBUG && targetEnvironment(simulator)
import XCTest

final class AttachmentEntryTests: XCTestCase {
    @MainActor func testOpenAndCloseWithoutChangingDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview", "chats", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алиса")).firstMatch
        let alice = button.waitForExistence(timeout:5) ? button : app.staticTexts["Алиса"].firstMatch
        XCTAssertTrue(alice.waitForExistence(timeout: 15))
        alice.tap()
        let header = app.descendants(matching:.any).matching(identifier:"conversation-header-title").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout:20))
        XCTAssertEqual(header.label,"Алиса")
        let input = app.descendants(matching:.any).matching(identifier:"composer-input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Черновик")
        app.descendants(matching:.any).matching(identifier:"composer-attachments").firstMatch.tap()
        let review = app.buttons["Фото, файл или вставка"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(review.isHittable && review.isEnabled)
        review.tap()
        XCTAssertTrue(app.buttons["Файл"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Фото"].exists)
        XCTAssertFalse(app.buttons["Фото"].isEnabled)
        XCTAssertFalse(app.buttons["Файл"].isEnabled)
        XCTAssertTrue(app.buttons["Вставить"].exists)
        XCTAssertFalse(app.buttons["Вставить"].isEnabled)
        app.buttons["Закрыть"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue((input.value as? String)?.contains("Черновик") == true)
    }
}
#endif
