import XCTest

/// The app receives the existing synthetic session, plus an explicit
/// DEBUG-simulator-only in-memory layout flag. No user account/defaults
/// or network request is used by this test; the real tab host/editor run.
final class NativeTabEditorNavigationTests:XCTestCase {
    @MainActor private func waitUsable(_ element:XCUIElement,file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertTrue(element.waitForExistence(timeout:20),file:file,line:line)
        if !element.isHittable || !element.isEnabled {
            let ready=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND hittable == true AND enabled == true"),object:element)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:10),.completed,
                           "Control did not become usable: \(element)",file:file,line:line)
        }
        XCTAssertTrue(element.isHittable && element.isEnabled,"Expected usable control: \(element), frame \(element.frame)",file:file,line:line)
    }

    @MainActor private func hiddenTabs(_ app:XCUIApplication,file:StaticString=#filePath,line:UInt=#line) {
        let tabs=app.tabBars.firstMatch
        if tabs.exists { XCTAssertFalse(tabs.isHittable,"Pushed page must not overlap the tab bar",file:file,line:line) }
    }

    @MainActor private func back(_ app:XCUIApplication,from title:String?=nil) {
        let nav=title.map { app.navigationBars[$0] } ?? app.navigationBars.firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout:12))
        guard let control=nav.buttons.allElementsBoundByIndex.first(where:{
            $0.isHittable && $0.frame.midX < app.frame.minX+app.frame.width*0.23
        }) else { return XCTFail("No actual native back control") }
        control.tap()
    }

    @MainActor private func defaultTabs(_ app:XCUIApplication) {
        let tabs=app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout:20))
        XCTAssertTrue(tabs.isHittable)
        let labels=["Чаты","Контакты","Звонки","Настройки"]
        let elements=labels.map { tabs.buttons[$0] }
        for element in elements { waitUsable(element) }
        let x=elements.map { $0.frame.midX }
        XCTAssertTrue(zip(x,x.dropFirst()).allSatisfy { $0.0 < $0.1 },"Default tabs must be distinct and in visible order")
    }

    @MainActor private func customizedTabs(_ app:XCUIApplication) {
        let tabs=app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout:20))
        XCTAssertTrue(tabs.isHittable)
        let settings=tabs.buttons["Настройки"]
        let chats=tabs.buttons["Чаты"]
        waitUsable(settings)
        waitUsable(chats)
        XCTAssertLessThan(settings.frame.midX,chats.frame.midX,"Actual moved tab order must be visible")
        XCTAssertFalse(tabs.buttons["Контакты"].exists)
        XCTAssertFalse(tabs.buttons["Звонки"].exists)
    }

    @MainActor func testRealEditorOrderVisibilityAndNestedNavigation() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--promax-preview","chats","--promax-preview-theme","oled",
                             "--promax-test-primary-tabs","-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        defaultTabs(app)
        waitUsable(app.buttons["native-folder-all"])
        app.tabBars.buttons["Настройки"].tap()
        let search=app.buttons["settings-open-search"]
        waitUsable(search)
        XCTAssertEqual(app.buttons.matching(identifier:"settings-open-search").count,1)
        XCTAssertGreaterThanOrEqual(search.frame.width,44)
        XCTAssertGreaterThanOrEqual(search.frame.height,44)
        let appearance=app.buttons["Оформление"]
        if !appearance.isHittable { app.scrollViews.firstMatch.swipeUp() }
        waitUsable(appearance)
        appearance.tap()
        XCTAssertTrue(app.navigationBars["Оформление"].waitForExistence(timeout:12))
        let open=app.buttons["native-tab-editor-open"]
        if !open.isHittable {
            let scroll=app.collectionViews.firstMatch
            if scroll.exists { scroll.swipeUp() } else { app.scrollViews.firstMatch.swipeUp() }
        }
        waitUsable(open)
        open.tap()
        XCTAssertTrue(app.navigationBars["Панель вкладок"].waitForExistence(timeout:12))
        hiddenTabs(app)

        // Remove optional tabs through the actual SwiftUI Toggle controls.
        // Chat/settings must not have a removal switch.
        for id in ["contacts","calls"] {
            let toggle=app.switches["native-tab-visible-\(id)"]
            waitUsable(toggle)
            XCTAssertEqual(toggle.value as? String,"1")
            // iOS 26 exposes a full-width accessibility row containing
            // the actual UISwitch. Its center is outside the thumb.
            let control = toggle.descendants(matching:.switch).firstMatch
            let target = control.exists ? control : toggle
            waitUsable(target)
            XCTAssertTrue(toggle.frame.contains(CGPoint(x:target.frame.midX,y:target.frame.midY)))
            target.tap()
            let off=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@","0"),object:toggle)
            XCTAssertEqual(XCTWaiter.wait(for:[off],timeout:6),.completed,app.debugDescription)
            XCTAssertTrue(app.navigationBars["Панель вкладок"].exists && toggle.isHittable,
                          "Editing must keep the actual settings navigation stack")
        }
        XCTAssertFalse(app.switches["native-tab-visible-chats"].exists)
        XCTAssertFalse(app.switches["native-tab-visible-settings"].exists)
        let up=app.buttons["native-tab-move-settings-up"]
        waitUsable(up)
        up.tap()
        let first=XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == false"),object:up)
        XCTAssertEqual(XCTWaiter.wait(for:[first],timeout:6),.completed,app.debugDescription)
        XCTAssertTrue(up.exists)
        XCTAssertFalse(up.isEnabled,"Settings is now first, so it cannot be moved further")
        hiddenTabs(app)

        back(app,from:"Панель вкладок")
        XCTAssertTrue(app.navigationBars["Оформление"].waitForExistence(timeout:12))
        hiddenTabs(app)
        back(app,from:"Оформление")
        waitUsable(search)
        XCTAssertGreaterThanOrEqual(search.frame.width,44)
        XCTAssertGreaterThanOrEqual(search.frame.height,44)
        customizedTabs(app)
        XCTAssertTrue(app.tabBars.buttons["Настройки"].isSelected,
                      "Stable selected tab ID must survive reordering")

        // Use the real customized TabView -> real chat -> actual profile.
        app.tabBars.buttons["Чаты"].tap()
        let alice=app.buttons["native-chat-row-41"]
        waitUsable(alice)
        alice.tap()
        let header=app.descendants(matching:.any).matching(identifier:"conversation-header-title").firstMatch
        XCTAssertTrue(header.waitForExistence(timeout:20))
        XCTAssertEqual(header.label,"Алиса")
        hiddenTabs(app)
        let profile=app.descendants(matching:.any).matching(identifier:"conversation-contact-profile").firstMatch
        waitUsable(profile)
        profile.tap()
        let name=app.descendants(matching:.any).matching(identifier:"profile-contact-name").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout:12))
        XCTAssertEqual(name.label,"Алиса")
        hiddenTabs(app)
        back(app)
        XCTAssertTrue(header.waitForExistence(timeout:12))
        hiddenTabs(app)
        back(app)
        waitUsable(alice)
        customizedTabs(app)
        XCTAssertTrue(app.tabBars.buttons["Чаты"].isSelected)

        // The isolated fixture is deliberately non-persistent. A new
        // process must start with its default in-memory layout. The app
        // storage wrapper is not instantiated in this fixture path.
        app.terminate()
        app.launch()
        defaultTabs(app)
        XCTAssertTrue(app.tabBars.buttons["Чаты"].isSelected)
    }
}
