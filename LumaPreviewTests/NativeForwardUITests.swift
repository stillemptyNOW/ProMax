import XCTest

final class NativeForwardUITests: XCTestCase {
    @MainActor func testMenuTwoRecipientsAndCancel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","chats","--promax-preview-theme","oled",
                               "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        @MainActor func element(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        let chat = element("native-chat-row-41")
        XCTAssertTrue(chat.waitForExistence(timeout:20))
        chat.tap()
        let bubble = element("message-115")
        if !bubble.waitForExistence(timeout:8) || !bubble.isHittable {
            app.scrollViews["conversation-scroll"].swipeUp()
        }
        XCTAssertTrue(bubble.waitForExistence(timeout:8))
        bubble.press(forDuration:1.0)
        let open = app.buttons["Переслать"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:5))
        open.tap()
        let review = element("forward-review")
        XCTAssertTrue(review.waitForExistence(timeout:5))
        XCTAssertFalse(review.isEnabled)
        XCTAssertFalse(element("forward-recipient-41").exists)
        XCTAssertFalse(element("forward-recipient-47").exists)
        XCTAssertFalse(element("forward-recipient-45").exists)
        element("forward-recipient-42").tap()
        element("forward-recipient-44").tap()
        XCTAssertTrue(review.isEnabled)
        XCTAssertTrue(review.label.contains("2"))
        let image = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        image.name = "Forward-Selected"
        image.lifetime = .keepAlways
        add(image)
        review.tap()
        let confirmation = app.alerts["Переслать сообщение?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout:5))
        let send = confirmation.buttons["Переслать сейчас"]
        let cancel = confirmation.buttons["Отмена"]
        XCTAssertTrue(send.waitForExistence(timeout:5))
        XCTAssertTrue(cancel.waitForExistence(timeout:5) && cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout:5))
        XCTAssertTrue(review.isEnabled && review.isHittable)
        XCTAssertTrue(review.label.contains("2"))
        XCTAssertFalse(send.exists)
        let close = element("forward-close")
        XCTAssertTrue(close.waitForExistence(timeout:5) && close.isHittable)
        close.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout:5))
        XCTAssertTrue(element("conversation-contact-profile").waitForExistence(timeout:5))
    }
}
