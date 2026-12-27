#if DEBUG && targetEnvironment(simulator)
import XCTest

final class MessageBookmarkNavigationTests:XCTestCase {
    @MainActor func testFromRealBubbleToGlobalListAndBackToTheExactEarlyMessage() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--promax-preview","chats","--promax-preview-theme","oled",
                             "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let alice=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","Алиса")).firstMatch
        XCTAssertTrue(alice.waitForExistence(timeout:20));alice.tap()
        let scroll=app.descendants(matching:.any).matching(identifier:"conversation-scroll").firstMatch
        let target=app.descendants(matching:.any).matching(identifier:"message-99").firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout:15))
        for _ in 0..<12 where !target.exists || !target.isHittable { scroll.swipeDown() }
        XCTAssertTrue(target.isHittable)
        target.press(forDuration:0.9)
        app.buttons["В закладки"].tap()
        XCTAssertTrue(app.alerts["Закладки"].waitForExistence(timeout:5))
        app.alerts["Закладки"].buttons["Закрыть"].tap()
        let nav=app.navigationBars.firstMatch
        let back=nav.buttons.allElementsBoundByIndex.first { $0.isHittable && $0.frame.midX < app.frame.width*0.23 }
        XCTAssertNotNil(back);back?.tap()
        let menu=nav.buttons["Меню"]
        XCTAssertTrue(menu.waitForExistence(timeout:5));menu.tap()
        app.buttons["open-message-bookmarks"].tap()
        let entry=app.buttons["bookmark-41-99"]
        XCTAssertTrue(entry.waitForExistence(timeout:5));entry.tap()
        XCTAssertTrue(app.staticTexts["Сообщение из закладки"].waitForExistence(timeout:10))
        let actuallyShown=XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            target.exists && target.isHittable && scroll.frame.contains(CGPoint(x:target.frame.midX,y:target.frame.midY))
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[actuallyShown],timeout:6),.completed)
    }
}
#endif
