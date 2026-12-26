import XCTest

final class PreviewCaptureTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview", scenario, "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        return app
    }

    @MainActor private func wait(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), "Expected element: \(element)")
    }

    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Preview-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func row(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        if button.waitForExistence(timeout: 5) { return button }
        return app.staticTexts[name].firstMatch
    }

    @MainActor func testLogin() {
        let app = launch("login")
        wait(app.staticTexts["Вход в MAX"])
        wait(app.buttons["Получить код"])
        capture("01-Login")
    }

    @MainActor func testChatListAndConversation() {
        let app = launch("chats")
        let alice = row(app, "Алиса (демо)")
        wait(alice)
        capture("02-ChatList")
        alice.tap()
        wait(app.navigationBars["Алиса (демо)"])
        wait(app.staticTexts["Все сообщения здесь вымышленные."])
        capture("03-Conversation")
    }

    @MainActor func testIncomingCall() {
        let app = launch("incomingCall")
        let alert = app.alerts["Входящий звонок MAX"]
        wait(alert)
        wait(alert.buttons["Закрыть"])
        capture("04-IncomingCall")
    }

    @MainActor func testOfflineAndError() {
        let app = launch("offline")
        let alert = app.alerts["ProMax"]
        wait(alert)
        wait(alert.buttons["Закрыть"])
        capture("05-OfflineError")
        alert.buttons["Закрыть"].tap()
        wait(app.staticTexts["Нет соединения"])
        wait(app.buttons["Повторить подключение"])
        capture("06-Offline")
    }

    @MainActor func testContacts() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Контакты"]
        wait(tab)
        tab.tap()
        wait(app.navigationBars["Контакты"])
        wait(row(app, "Алиса (демо)"))
        capture("07-Contacts")
    }

    @MainActor func testSettingsAndLocalProfile() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Настройки"]
        wait(tab)
        tab.tap()
        wait(app.navigationBars["Настройки"])
        let profile = row(app, "Мой профиль")
        wait(profile)
        capture("08-Settings")
        profile.tap()
        wait(app.staticTexts["Демо Пользователь"])
        wait(app.staticTexts["Локальный профиль"])
        capture("09-Profile")
    }
}
