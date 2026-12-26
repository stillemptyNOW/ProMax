import XCTest

final class PreviewCaptureTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview", scenario, "--promax-preview-theme", "oled", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        return app
    }

    @MainActor private func wait(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), "Expected element: \(element)")
    }

    @MainActor private func waitForConversation(_ name: String,on app: XCUIApplication) {
        let header = app.descendants(matching:.any).matching(identifier:"conversation-header-title").firstMatch
        wait(header)
        XCTAssertEqual(header.label,name)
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

    @MainActor private func revealOlder(_ title: String, on app: XCUIApplication) {
        let target = app.staticTexts[title].firstMatch
        let scroll = app.scrollViews.firstMatch
        wait(scroll)
        for _ in 0..<5 {
            if target.exists && target.isHittable { return }
            scroll.swipeDown()
        }
        // If a gesture overshot the intended card, move back towards newer rows.
        for _ in 0..<5 {
            if target.exists && target.isHittable { return }
            scroll.swipeUp()
        }
        XCTAssertTrue(target.exists && target.isHittable, "Card not visible: \(title)")
    }

    @MainActor func testRichMediaConversation() {
        let app = launch("chats")
        let rich = row(app, "Саша · медиа (демо)")
        wait(rich)
        rich.tap()
        waitForConversation("Саша · медиа (демо)",on:app)
        revealOlder("E2EE · запрос согласия",on:app)
        capture("10-RichChat-Consent")
        revealOlder("Пропущенный звонок · макет",on:app)
        capture("11-RichChat-MissedCall")
        revealOlder("example.invalid",on:app)
        capture("12-RichChat-Link")
        revealOlder("Файл · макет",on:app)
        capture("13-RichChat-File")
        revealOlder("Видео · макет",on:app)
        capture("14-RichChat-Video")
        revealOlder("Стикер · макет",on:app)
        capture("15-RichChat-Sticker")
        revealOlder("Голосовое · макет",on:app)
        capture("16-RichChat-Voice")
        revealOlder("Фото · макет",on:app)
        capture("17-RichChat-Photo")
    }

    @MainActor func testArchiveMock() {
        let app = launch("chats")
        let archive = row(app,"Архив чатов · макет")
        wait(archive)
        archive.tap()
        wait(app.navigationBars["Архив чатов"])
        wait(app.staticTexts["Старые проекты"])
        capture("18-ArchiveMock")
    }

    @MainActor func testRichContactProfile() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Контакты"]
        wait(tab)
        tab.tap()
        let person = row(app,"Саша (демо)")
        wait(person)
        person.tap()
        wait(app.staticTexts["Аватар и история · макет"])
        wait(app.staticTexts["Дата регистрации"])
        capture("19-ContactProfile")
    }

    @MainActor func testCallHistory() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Звонки"]
        wait(tab)
        tab.tap()
        wait(app.staticTexts["Пропущенный"])
        capture("20-CallHistory")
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
        waitForConversation("Алиса (демо)",on:app)
        wait(app.staticTexts["Все сообщения здесь вымышленные."].firstMatch)
        wait(app.staticTexts["До встречи!"].firstMatch)
        capture("03-Conversation")
        let contact = app.descendants(matching:.any).matching(identifier:"conversation-contact-profile").firstMatch
        wait(contact)
        contact.tap()
        wait(app.navigationBars["Профиль MAX"])
        wait(app.staticTexts["Дата регистрации"])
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
        wait(app.staticTexts["Снимок: OLED Black (#000000)"])
        capture("08-Settings")
        profile.tap()
        wait(app.navigationBars["Мой профиль MAX"])
        wait(app.staticTexts["Демо Пользователь"])
        wait(app.staticTexts["Дата регистрации"])
        XCTAssertFalse(app.staticTexts["Локальная подпись"].exists)
        XCTAssertFalse(app.staticTexts["Имя пользователя"].exists)
        let local = row(app,"Локальный профиль iPhone")
        wait(local)
        capture("09-Profile")
        local.tap()
        wait(app.staticTexts["Локальный профиль iPhone"])
        wait(app.staticTexts["Только на этом iPhone, не аккаунт MAX."])
        XCTAssertFalse(app.staticTexts["Дата регистрации"].exists)
    }
}
