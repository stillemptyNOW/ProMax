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

    @MainActor private func conversationViewport(_ scroll:XCUIElement,on app:XCUIApplication) -> CGRect {
        let bounds = scroll.frame.intersection(app.frame)
        guard !bounds.isNull && !bounds.isEmpty else { return .zero }
        let nav = app.navigationBars.firstMatch
        let search = app.searchFields.firstMatch
        let send = app.buttons["Отправить в MAX"].firstMatch
        var top = bounds.minY + 8
        var bottom = bounds.maxY - 8
        if nav.exists && nav.frame.intersects(bounds) { top = max(top,nav.frame.maxY+8) }
        if search.exists && search.frame.intersects(bounds) && search.frame.minY < bounds.minY+100 {
            top = max(top,search.frame.maxY+8)
        }
        if send.exists && send.frame.intersects(bounds) && send.frame.midY > bounds.midY {
            bottom = min(bottom,send.frame.minY-8)
        }
        return CGRect(x:bounds.minX+2,y:top,width:max(0,bounds.width-4),height:max(0,bottom-top))
    }

    @MainActor private func revealOlder(_ title:String,cardID:String? = nil,on app:XCUIApplication) {
        let target = cardID.map { app.descendants(matching:.any).matching(identifier:$0).firstMatch }
            ?? app.staticTexts[title].firstMatch
        let scroll = app.scrollViews.firstMatch
        wait(scroll)
        var previousMid:CGFloat?
        for _ in 0..<12 {
            let viewport = conversationViewport(scroll,on:app)
            if target.exists && !target.frame.isEmpty && viewport.height > 100 {
                let frame = target.frame
                let visible = viewport.contains(frame)
                let delta = viewport.midY-frame.midY
                // Center each card where possible, not just its first hittable
                // child. At the end of the history stop if the full card fits.
                if visible && (abs(delta) < 34 || previousMid.map { abs($0-frame.midY) < 2 } == true) { return }
                let step = max(-viewport.height*0.36,min(viewport.height*0.36,delta))
                if visible && abs(step) < 12 { return }
                previousMid = frame.midY
                let center = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
                center.press(forDuration:0.08,thenDragTo:center.withOffset(CGVector(dx:0,dy:step)))
            } else {
                // Older messages are above the starting latest-message anchor.
                scroll.swipeDown()
            }
        }
        let viewport = conversationViewport(scroll,on:app)
        XCTAssertTrue(target.exists && !target.frame.isEmpty && viewport.contains(target.frame),
                      "Whole card not visible: \(title)")
    }

    @MainActor func testRichMediaConversation() {
        let app = launch("chats")
        let rich = row(app, "Саша · медиа (демо)")
        wait(rich)
        rich.tap()
        waitForConversation("Саша · медиа (демо)",on:app)
        revealOlder("E2EE · запрос согласия",cardID:"rich-card-consent",on:app)
        capture("10-RichChat-Consent")
        revealOlder("Пропущенный звонок · макет",cardID:"rich-card-missedCall",on:app)
        capture("11-RichChat-MissedCall")
        revealOlder("example.invalid",on:app)
        capture("12-RichChat-Link")
        revealOlder("Файл · макет",cardID:"rich-card-file",on:app)
        capture("13-RichChat-File")
        revealOlder("Видео · макет",cardID:"rich-card-video",on:app)
        capture("14-RichChat-Video")
        revealOlder("Стикер · макет",cardID:"rich-card-sticker",on:app)
        capture("15-RichChat-Sticker")
        revealOlder("Голосовое · макет",cardID:"rich-card-voice",on:app)
        capture("16-RichChat-Voice")
        revealOlder("Фото · макет",cardID:"rich-card-photo",on:app)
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
        let hero = app.descendants(matching:.any).matching(identifier:"profile-hero-toggle").firstMatch
        wait(hero)
        hero.tap()
        let expanded = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Развёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[expanded],timeout:5),.completed)
        hero.tap()
        let compact = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Свёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[compact],timeout:5),.completed)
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
        wait(app.descendants(matching:.any).matching(identifier:"profile-contact-name").firstMatch)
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
