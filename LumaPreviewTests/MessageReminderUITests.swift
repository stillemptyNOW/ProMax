#if DEBUG && targetEnvironment(simulator)
import XCTest

final class MessageReminderUITests: XCTestCase {
    // The --promax-preview chats session uses exactly the production screen
    // and coordinator, with an in-memory notification center and no OS prompt.
    @MainActor func testCancelThenExplicitSaveAndList() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","chats","--promax-preview-theme","oled",
                               "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let alice = app.descendants(matching:.any).matching(identifier:"native-chat-row-41").firstMatch
        XCTAssertTrue(alice.waitForExistence(timeout:20)); alice.tap()
        let bubble = app.descendants(matching:.any).matching(identifier:"message-115").firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout:20))
        func open() {
            bubble.press(forDuration:0.8)
            let cmd = app.buttons["message-reminder-open"].firstMatch
            XCTAssertTrue(cmd.waitForExistence(timeout:5)); cmd.tap()
            XCTAssertTrue(app.buttons["reminder-confirm"].waitForExistence(timeout:5))
        }
        open(); app.buttons["Отмена"].tap()
        open(); app.buttons["reminder-confirm"].tap()
        let closed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),
                                                object:app.buttons["reminder-confirm"])
        XCTAssertEqual(XCTWaiter.wait(for:[closed],timeout:6),.completed)
        app.navigationBars.buttons.firstMatch.tap()
        let settings = app.tabBars.buttons["Настройки"]
        XCTAssertTrue(settings.waitForExistence(timeout:5)); settings.tap()
        let notifications = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Уведомления")).firstMatch
        XCTAssertTrue(notifications.waitForExistence(timeout:5))
        if !notifications.isHittable { app.swipeUp() }
        notifications.tap()
        let list = app.descendants(matching:.any).matching(identifier:"message-reminder-list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout:5)); list.tap()
        let message = app.descendants(matching:.any).matching(identifier:"message-reminder-row").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout:5))
        XCTAssertTrue(message.label.contains("Напоминание о сообщении"))
        XCTAssertFalse(message.label.contains("Алиса"))
        XCTAssertFalse(message.label.contains("Сообщение №"))
        XCTAssertFalse(message.label.contains("Чат "))
        XCTAssertFalse(app.staticTexts["Алиса"].exists)
        XCTAssertFalse(app.staticTexts["Сообщение №115"].exists)
        message.swipeLeft()
        let remove = app.buttons["Удалить"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout:5)); remove.tap()
        XCTAssertTrue(app.staticTexts["Напоминаний пока нет"].waitForExistence(timeout:5))
    }
}
#endif
