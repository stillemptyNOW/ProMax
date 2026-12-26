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

    @MainActor private func element(_ identifier:String,on app:XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:identifier).firstMatch
    }

    @MainActor private func scrollViewport(_ scroll:XCUIElement,on app:XCUIApplication,composer:Bool) -> CGRect {
        let bounds = scroll.frame.intersection(app.frame)
        guard !bounds.isNull && !bounds.isEmpty else { return .zero }
        let nav = app.navigationBars.firstMatch
        let tab = app.tabBars.firstMatch
        var top = bounds.minY + 4
        var bottom = bounds.maxY - 4
        if nav.exists && nav.frame.intersects(bounds) { top = max(top,nav.frame.maxY+4) }
        if tab.exists && tab.isHittable && tab.frame.intersects(bounds) { bottom = min(bottom,tab.frame.minY-4) }
        if composer {
            let search = app.searchFields.firstMatch
            if search.exists && search.isHittable && search.frame.intersects(bounds) && search.frame.minY < bounds.minY+100 {
                top = max(top,search.frame.maxY+4)
            }
            // Measure actual interactive composer controls; never rely on the
            // send button in an empty draft or an AX layout container.
            for id in ["composer-input","composer-attachments"] {
                let control = element(id,on:app)
                if control.exists && control.frame.intersects(bounds) && control.frame.midY > bounds.midY {
                    bottom = min(bottom,control.frame.minY-4)
                }
            }
        }
        return CGRect(x:bounds.minX+1,y:top,width:max(0,bounds.width-2),height:max(0,bottom-top))
    }

    @MainActor private func fullFrame(_ element:XCUIElement,in viewport:CGRect) -> Bool {
        guard element.exists, !viewport.isNull, !viewport.isEmpty else { return false }
        let frame = element.frame
        return !frame.isNull && !frame.isEmpty && viewport.contains(frame)
    }

    @MainActor private func revealCard(_ title:String,messageID:Int,cardID:String,on app:XCUIApplication) -> Bool {
        let bubble = element("message-\(messageID)",on:app)
        let card = element(cardID,on:app)
        let scroll = app.scrollViews.matching(identifier:"conversation-scroll").firstMatch
        guard scroll.waitForExistence(timeout:10) else { XCTFail("Conversation scroll missing for \(title)"); return false }
        var previousMid:CGFloat?
        for attempt in 0..<8 {
            let viewport = scrollViewport(scroll,on:app,composer:true)
            if bubble.exists && !bubble.frame.isEmpty && viewport.height > 100 {
                let frame = bubble.frame
                let visible = viewport.contains(frame)
                if frame.height > viewport.height || frame.width > viewport.width {
                    XCTFail("Bubble cannot fit whole in viewport: \(title), \(frame), \(viewport)")
                    return false
                }
                if visible {
                    // A real, separately identifiable card must be inside the
                    // actual bubble, entirely visible and semantically correct.
                    guard card.waitForExistence(timeout:3) else {
                        XCTFail("Visible bubble has no media element \(cardID): \(title)")
                        return false
                    }
                    guard card.label.contains(title), fullFrame(card,in:viewport),
                          frame.insetBy(dx:-1,dy:-1).contains(card.frame),
                          bubble.isHittable || card.isHittable else {
                        XCTFail("Card label/geometry/hit check failed: \(title), \(card.label), \(card.frame), \(viewport)")
                        return false
                    }
                    if messageID == 208 {
                        let accept = app.buttons["Принять"].firstMatch
                        let decline = app.buttons["Отклонить"].firstMatch
                        guard accept.exists,decline.exists,!accept.isEnabled,!decline.isEnabled else {
                            XCTFail("Synthetic E2EE consent must remain visibly disabled")
                            return false
                        }
                    }
                    // Distinct framing where possible; at a fully visible
                    // scroll edge an unchanged midpoint is acceptable.
                    if abs(viewport.midY-frame.midY) < 34 || previousMid.map({ abs($0-frame.midY) < 2 }) == true || attempt == 7 {
                        return true
                    }
                }
                let delta = viewport.midY-frame.midY
                let step = max(-viewport.height*0.36,min(viewport.height*0.36,delta))
                if visible && abs(step) < 12 { return true }
                previousMid = frame.midY
                let start = app.coordinate(withNormalizedOffset:.zero).withOffset(
                    CGVector(dx:viewport.midX-app.frame.minX,dy:viewport.midY-app.frame.minY))
                start.press(forDuration:0.08,thenDragTo:start.withOffset(CGVector(dx:0,dy:step)))
            } else {
                // Older messages are above the initial bottom anchor.
                // For the newest card, first approach the bottom instead.
                if messageID == 208 { scroll.swipeUp() } else { scroll.swipeDown() }
            }
        }
        XCTFail("Whole card not visible: \(title), bubble exists: \(bubble.exists), card exists: \(card.exists)")
        return false
    }

    @MainActor func testRichMediaConversation() {
        let app = launch("chats")
        let rich = row(app, "Саша")
        wait(rich)
        rich.tap()
        waitForConversation("Саша",on:app)
        wait(element("composer-attachments",on:app))
        // Preserve meaningful independent captures when another card fails;
        // every failed card still fails this XCTest and never gets a PNG.
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        if revealCard("Запрос E2EE",messageID:208,cardID:"rich-card-consent",on:app) { capture("10-RichChat-Consent") }
        if revealCard("Пропущенный звонок",messageID:207,cardID:"rich-card-missedCall",on:app) { capture("11-RichChat-MissedCall") }
        if revealCard("example.invalid",messageID:206,cardID:"message-link-206",on:app) { capture("12-RichChat-Link") }
        if revealCard("Планы_на_неделю.pdf",messageID:205,cardID:"rich-card-file",on:app) { capture("13-RichChat-File") }
        if revealCard("Видеокружок",messageID:204,cardID:"rich-card-video",on:app) { capture("14-RichChat-Video") }
        if revealCard("Стикер лисы",messageID:203,cardID:"rich-card-sticker",on:app) { capture("15-RichChat-Sticker") }
        if revealCard("Голосовое сообщение",messageID:202,cardID:"rich-card-voice",on:app) { capture("16-RichChat-Voice") }
        if revealCard("Иллюстрация гор и озера",messageID:201,cardID:"rich-card-photo",on:app) { capture("17-RichChat-Photo") }
    }

    @MainActor private func registration(on app:XCUIApplication,id:Int,scroll:XCUIElement) -> XCUIElement {
        let date = element("profile-registration-date",on:app)
        wait(date)
        XCTAssertEqual(date.label,"Дата регистрации")
        // The fixture's exact server response (1750000000000), not an
        // inferred date or placeholder. The capture locale is Russian/UTC.
        XCTAssertEqual(date.value as? String,"15.06.2025")
        let copy = element("profile-id-copy",on:app)
        wait(copy)
        XCTAssertEqual(copy.label,"Скопировать ID MAX \(id)")
        for _ in 0..<4 {
            if fullFrame(date,in:scrollViewport(scroll,on:app,composer:false)) && date.isHittable { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(fullFrame(date,in:scrollViewport(scroll,on:app,composer:false)) && date.isHittable,
                      "Real registration-date row must be reachable and not covered by a toolbar")
        let tab = app.tabBars.firstMatch
        if tab.exists { XCTAssertFalse(tab.isHittable,"Pushed profile must not overlap the tab bar") }
        return date
    }

    @MainActor func testArchiveMock() {
        let app = launch("chats")
        let archive = row(app,"Архив чатов")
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
        let person = row(app,"Саша")
        wait(person)
        person.tap()
        wait(app.staticTexts["Тестовая сцена"])
        let scroll = app.scrollViews.matching(identifier:"profile-scroll").firstMatch
        wait(scroll)
        _ = registration(on:app,id:4,scroll:scroll)
        let hero = element("profile-hero-toggle",on:app)
        wait(hero)
        XCTAssertTrue(fullFrame(hero,in:scrollViewport(scroll,on:app,composer:false)) && hero.isHittable)
        capture("19-ContactProfile")
        hero.tap()
        let expanded = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Развёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[expanded],timeout:5),.completed)
        let expandedWidth = app.frame.width * 0.82
        let geometry = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element = object as? XCUIElement else { return false }
            return element.frame.width > expandedWidth && element.frame.height > 180
        },object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[geometry],timeout:5),.completed)
        _ = registration(on:app,id:4,scroll:scroll)
        // The expanded hero is a real interactive scroll surface. Return to
        // its top if reaching the date required scrolling.
        for _ in 0..<3 {
            if fullFrame(hero,in:scrollViewport(scroll,on:app,composer:false)) && hero.isHittable { break }
            scroll.swipeDown()
        }
        XCTAssertTrue(fullFrame(hero,in:scrollViewport(scroll,on:app,composer:false)) && hero.isHittable)
        capture("21-ContactProfileExpanded")
        // The lower edge intentionally overlaps the details; tap the visible
        // upper cover, not the overlapped center of the button's frame.
        hero.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.2)).tap()
        let compact = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Свёрнуто"),object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[compact],timeout:5),.completed)
        let compactWidth = app.frame.width * 0.55
        let compactGeometry = XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element = object as? XCUIElement else { return false }
            return element.frame.width < compactWidth
        },object:hero)
        XCTAssertEqual(XCTWaiter.wait(for:[compactGeometry],timeout:5),.completed)
        let start = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.83))
        let end = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.24))
        start.press(forDuration:0.08,thenDragTo:end)
        let title = app.descendants(matching:.any).matching(identifier:"profile-collapsed-title").firstMatch
        wait(title)
        _ = registration(on:app,id:4,scroll:scroll)
        XCTAssertTrue(title.isHittable)
        capture("22-ContactProfileCollapsed")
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
        let alice = row(app, "Алиса")
        wait(alice)
        capture("02-ChatList")
        alice.tap()
        waitForConversation("Алиса",on:app)
        let last = app.descendants(matching:.any).matching(identifier:"message-115").firstMatch
        wait(last)
        let header = element("conversation-header-title",on:app)
        XCTAssertLessThan(abs(header.frame.midX-app.frame.midX),18,"Conversation title should be centered")
        XCTAssertGreaterThanOrEqual(header.frame.width,app.frame.width*0.37)
        XCTAssertLessThanOrEqual(header.frame.width,app.frame.width*0.63)
        let chatTab = app.tabBars.firstMatch
        if chatTab.exists { XCTAssertFalse(chatTab.isHittable,"Conversation must not overlap the tab bar") }
        wait(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Прочитано собеседником")).firstMatch)
        wait(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Отправлено, подтверждено MAX")).firstMatch)
        let contact = app.descendants(matching:.any).matching(identifier:"conversation-contact-profile").firstMatch
        wait(contact)
        XCTAssertLessThan(contact.frame.width,60,"Avatar toolbar label must not become a wide double capsule")
        XCTAssertLessThan(abs(contact.frame.height-contact.frame.width),16)
        XCTAssertTrue(contact.label.contains("Профиль пользователя"))
        XCTAssertTrue(contact.isHittable)
        let input = element("composer-input",on:app)
        let attachments = element("composer-attachments",on:app)
        wait(input)
        wait(attachments)
        XCTAssertTrue(input.isHittable && attachments.isHittable)
        capture("03-Conversation")
        contact.tap()
        wait(element("profile-contact-name",on:app))
        let scroll = app.scrollViews.matching(identifier:"profile-scroll").firstMatch
        wait(scroll)
        _ = registration(on:app,id:2,scroll:scroll)
    }

    @MainActor func testComposerKeyboardKeepsControlsVisible() {
        let app = launch("chats")
        let alice = row(app,"Алиса")
        wait(alice)
        alice.tap()
        waitForConversation("Алиса",on:app)
        let input = element("composer-input",on:app)
        let attachments = element("composer-attachments",on:app)
        wait(input)
        wait(attachments)
        XCTAssertTrue(input.isHittable && input.isEnabled)
        input.tap()
        input.typeText("Уже почти на месте")
        XCTAssertTrue((input.value as? String)?.contains("Уже почти на месте") == true)
        let send = element("composer-send",on:app)
        wait(send)
        let keyboard = app.keyboards.firstMatch
        wait(keyboard)
        for control in [send,input,attachments] {
            XCTAssertTrue(control.isHittable)
            XCTAssertLessThanOrEqual(control.frame.maxY,keyboard.frame.minY+6)
        }
        capture("23-ComposerKeyboard")
        // Do not send: this is a fixture-only typing and safe-area check.
    }

    @MainActor private func nativeControl(_ app: XCUIApplication, _ suffix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "promax.nativeCall." + suffix).firstMatch
    }

    @MainActor func testNativeCallIncomingSurface() {
        let app = launch("nativeCallIncoming")
        let identity = nativeControl(app, "identity")
        wait(identity)
        XCTAssertEqual(identity.label, "Алекс Мельников")
        let answer = nativeControl(app, "answer")
        let decline = nativeControl(app, "decline")
        wait(answer); wait(decline)
        XCTAssertTrue(answer.isHittable && decline.isHittable)
        XCTAssertFalse(nativeControl(app, "elapsed").exists)
        XCTAssertFalse(nativeControl(app, "mic").exists)
        capture("24-NativeCallIncoming")
    }

    @MainActor func testNativeCallOutgoingSurface() {
        let app = launch("nativeCallOutgoing")
        wait(nativeControl(app, "identity"))
        let cancel = nativeControl(app, "cancel")
        wait(cancel)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(nativeControl(app, "answer").exists)
        XCTAssertFalse(nativeControl(app, "elapsed").exists)
        capture("25-NativeCallOutgoing")
    }

    @MainActor func testNativeCallActiveSurface() {
        let app = launch("nativeCallActive")
        wait(nativeControl(app, "identity"))
        wait(nativeControl(app, "elapsed"))
        let mic = nativeControl(app, "mic")
        let speaker = nativeControl(app, "speaker")
        let end = nativeControl(app, "end")
        wait(mic); wait(speaker); wait(end)
        XCTAssertTrue(mic.isHittable && speaker.isHittable && end.isHittable)
        XCTAssertFalse(nativeControl(app, "answer").exists)
        capture("26-NativeCallActive")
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
        wait(row(app, "Алиса"))
        capture("07-Contacts")
    }

    @MainActor func testSettingsAndLocalProfile() {
        let app = launch("chats")
        let tab = app.tabBars.buttons["Настройки"]
        wait(tab)
        tab.tap()
        wait(element("settings-open-search",on:app))
        let profile = row(app, "Мой профиль")
        wait(profile)
        let marker = element("preview-settings-appearance",on:app)
        wait(marker)
        XCTAssertEqual(marker.value as? String,"OLED Black (#000000)")
        XCTAssertFalse(app.staticTexts["Снимок: OLED Black (#000000)"].exists)
        let appearanceRow = row(app,"Оформление")
        wait(appearanceRow)
        XCTAssertTrue(appearanceRow.isHittable)
        let tabBar = app.tabBars.firstMatch
        wait(tabBar)
        XCTAssertLessThanOrEqual(appearanceRow.frame.maxY,tabBar.frame.minY+2,
                                 "First settings group must fit above the tab bar")
        capture("08-Settings")
        profile.tap()
        wait(app.navigationBars["Мой профиль MAX"])
        wait(app.staticTexts["Алекс"])
        let date = element("profile-registration-date",on:app)
        wait(date)
        XCTAssertEqual(date.label,"Дата регистрации")
        XCTAssertEqual(date.value as? String,"15.06.2025")
        let copy = element("profile-id-copy",on:app)
        wait(copy)
        XCTAssertEqual(copy.label,"Скопировать ID MAX 1")
        let profileNav = app.navigationBars["Мой профиль MAX"]
        XCTAssertTrue(date.isHittable && app.frame.contains(date.frame))
        XCTAssertGreaterThanOrEqual(date.frame.minY,profileNav.frame.maxY)
        let pushedTab = app.tabBars.firstMatch
        if pushedTab.exists { XCTAssertFalse(pushedTab.isHittable,"MAX profile must not overlap the tab bar") }
        XCTAssertFalse(app.staticTexts["Локальная подпись"].exists)
        XCTAssertFalse(app.staticTexts["Имя пользователя"].exists)
        let local = row(app,"Локальный профиль iPhone")
        wait(local)
        capture("09-Profile")
        local.tap()
        wait(app.staticTexts["Локальный профиль iPhone"])
        wait(app.staticTexts["Только на этом iPhone, не аккаунт MAX."])
        XCTAssertFalse(element("profile-registration-date",on:app).exists)
        XCTAssertFalse(element("profile-id-copy",on:app).exists)
    }
}
