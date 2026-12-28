#if DEBUG && targetEnvironment(simulator)
import XCTest

final class NativeQuickReplyEntryTests: XCTestCase {
    @MainActor func testCreateEditInsertAndRemoveWithoutSending() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview", "chats", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let alice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алиса")).firstMatch
        XCTAssertTrue(alice.waitForExistence(timeout: 20))
        alice.tap()
        let input = app.descendants(matching: .any)["composer-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        input.typeText("draft")
        func openReplies() {
            app.descendants(matching: .any)["composer-attachments"].firstMatch.tap()
            let menu = app.buttons["Быстрые ответы"]
            XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(menu.isEnabled, app.debugDescription)
            menu.tap()
            XCTAssertTrue(app.navigationBars["Быстрые ответы"].waitForExistence(timeout: 5), app.debugDescription)
            let add = app.buttons["quick-reply-add"]
            XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(add.isEnabled)
        }
        openReplies()
        app.buttons["quick-reply-add"].tap()
        let title = app.descendants(matching: .any)["quick-reply-title"].firstMatch
        let text = app.descendants(matching: .any)["quick-reply-text"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText("Status")
        text.tap(); text.typeText("Later")
        let save = app.buttons["quick-reply-save"]
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let edit = app.buttons["Изменить шаблон Status"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Status", app.debugDescription)
        XCTAssertEqual(text.value as? String, "Later", app.debugDescription)
        // Focusing must preserve the existing value. A tap does not guarantee
        // an insertion point: the native field may select an existing word.
        let word = title.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
        word.tap()
        XCTAssertEqual(title.value as? String, "Status", app.debugDescription)
        XCTAssertEqual(text.value as? String, "Later", app.debugDescription)
        // Deliberately select the single-word title and erase it with the
        // native keyboard before entering the complete replacement. Check
        // both the real field and validation; there is no conditional retry.
        word.doubleTap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Status".count))
        let erased = title.value as? String
        XCTAssertTrue(erased == "" || erased == "Название", app.debugDescription)
        XCTAssertTrue(save.exists, app.debugDescription)
        XCTAssertFalse(save.isEnabled, app.debugDescription)
        XCTAssertEqual(text.value as? String, "Later", app.debugDescription)
        title.typeText("Status update")
        XCTAssertEqual(title.value as? String, "Status update", app.debugDescription)
        XCTAssertEqual(text.value as? String, "Later", app.debugDescription)
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isEnabled, app.debugDescription)
        save.tap()
        let select = app.buttons["quick-reply-insert-Status update"]
        XCTAssertTrue(select.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["quick-reply-insert-Status"].exists, app.debugDescription)
        select.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "draft\nLater")
        XCTAssertTrue(app.buttons["composer-send"].exists)
        // The text remains editable and has not triggered a send.
        let draftEnd = input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.85))
        draftEnd.tap()
        XCTAssertEqual(input.value as? String, "draft\nLater", app.debugDescription)
        // Position the caret on the last line after focus, rather than assuming
        // the initial focus gesture collapsed any native selection.
        draftEnd.tap()
        input.typeText("!")
        XCTAssertEqual(input.value as? String, "draft\nLater!", app.debugDescription)
        openReplies()
        app.buttons["Удалить шаблон Status update"].tap()
        let remove = app.alerts.buttons["Удалить"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5)); remove.tap()
        XCTAssertFalse(select.exists)
        app.buttons["Закрыть"].tap()
        XCTAssertEqual(input.value as? String, "draft\nLater!")
    }
}
#endif
