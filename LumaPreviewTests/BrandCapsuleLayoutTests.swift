import XCTest

/// Real simulator layout regression. The mark is independent of page title
/// or controls and stays compact, in the app's safe content area.
final class BrandCapsuleLayoutTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview",scenario,"--promax-preview-theme","oled",
                               "-AppleLanguages","(ru)","-AppleLocale","ru_RU",
                               "-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryM"]
        app.launch()
        return app
    }

    @MainActor private func element(_ identifier: String,on app: XCUIApplication) -> XCUIElement {
        app.descendants(matching:.any).matching(identifier:identifier).firstMatch
    }

    @MainActor private func wait(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout:20),"Missing actual element: \(item)")
    }

    @MainActor private func waitForTitle(_ item:XCUIElement,_ label:String) {
        wait(item)
        let title=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",label),object:item)
        XCTAssertEqual(XCTWaiter.wait(for:[title],timeout:6),.completed)
    }

    @MainActor private func waitHidden(_ mark:XCUIElement) {
        let hidden=XCTNSPredicateExpectation(predicate:NSPredicate { object,_ in
            guard let element=object as? XCUIElement else { return false }
            return !element.exists
        },object:mark)
        XCTAssertEqual(XCTWaiter.wait(for:[hidden],timeout:6),.completed)
    }

    @MainActor private func assertCompact(_ mark: XCUIElement,on app: XCUIApplication) {
        wait(mark)
        let bounds = mark.frame
        XCTAssertFalse(bounds.isEmpty)
        XCTAssertTrue(app.frame.contains(bounds))
        XCTAssertEqual(mark.label,"ProMax")
        XCTAssertEqual(bounds.width,108,accuracy:4,"The branding mark must not expand into a hero badge")
        XCTAssertEqual(bounds.height,26,accuracy:3,"The actual mark must remain compact")
        XCTAssertEqual(bounds.midX,app.frame.midX,accuracy:8,"Centered independently of navigation controls")
        // This capture target is a notched / Island iPhone simulator. The
        // mark is an app-owned sibling inside its safe content region.
        XCTAssertGreaterThan(bounds.minY,app.frame.minY+44,"Never draw the mark into the system status bar")
        let systemStatus=app.statusBars.firstMatch
        if systemStatus.exists { XCTAssertFalse(bounds.intersects(systemStatus.frame)) }
    }

    @MainActor func testLoginBrandIsCompactAndSeparateFromPhone() {
        let app = launch("login")
        let mark=element("promax-brand-capsule",on:app)
        let headline=app.staticTexts["Вход в MAX"]
        let phone=element("login-phone",on:app)
        wait(headline); wait(phone)
        assertCompact(mark,on:app)
        XCTAssertLessThanOrEqual(mark.frame.maxY,headline.frame.minY)
        XCTAssertFalse(mark.frame.intersects(phone.frame))
        XCTAssertTrue(phone.isHittable)
    }

    @MainActor func testChatTitleAndBrandHaveSeparateSafeFrames() {
        let app = launch("chats")
        let mark=element("promax-brand-capsule",on:app)
        let title=element("native-chat-list-title",on:app)
        let search=element("native-chat-search",on:app)
        let edit=element("native-chat-list-edit",on:app)
        let compose=element("native-chat-compose",on:app)
        let archive=element("native-chat-archive",on:app)
        wait(title); wait(search); wait(edit); wait(compose); wait(archive)
        assertCompact(mark,on:app)
        XCTAssertEqual(title.label,"Чаты","Branding must not replace the real page title")
        XCTAssertLessThanOrEqual(mark.frame.maxY,title.frame.minY+1,"Brand must be ABOVE the actual native title")
        XCTAssertLessThanOrEqual(mark.frame.maxY,search.frame.minY+1)
        for control in [title,search,edit,compose] {
            XCTAssertFalse(mark.frame.intersects(control.frame),"Brand must not collide with navigation or search")
        }
        XCTAssertTrue(search.isHittable && edit.isHittable && compose.isHittable)

        edit.tap()
        waitHidden(mark)
        waitForTitle(title,"Чаты")
        wait(edit); edit.tap()
        assertCompact(mark,on:app)
        XCTAssertLessThanOrEqual(mark.frame.maxY,title.frame.minY+1)

        wait(archive); archive.tap()
        waitForTitle(title,"Архив чатов")
        waitHidden(mark)
        let back=element("native-chat-list-back",on:app)
        wait(back); back.tap()
        waitForTitle(title,"Чаты")
        assertCompact(mark,on:app)
        XCTAssertLessThanOrEqual(mark.frame.maxY,title.frame.minY+1)

        let alice=element("native-chat-row-41",on:app)
        wait(alice); alice.tap()
        let conversation=element("conversation-header-title",on:app)
        waitForTitle(conversation,"Алиса")
        waitHidden(mark)
        let nav=app.navigationBars.firstMatch
        wait(nav)
        guard let nativeBack=nav.buttons.allElementsBoundByIndex.first(where:{
            $0.isHittable && $0.frame.midX<app.frame.minX+app.frame.width*0.23
        }) else { return XCTFail("The native back stack must still work") }
        nativeBack.tap()
        waitForTitle(title,"Чаты")
        assertCompact(mark,on:app)
        XCTAssertLessThanOrEqual(mark.frame.maxY,title.frame.minY+1)
    }
}
