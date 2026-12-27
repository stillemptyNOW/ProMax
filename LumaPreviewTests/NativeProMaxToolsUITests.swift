#if DEBUG && targetEnvironment(simulator)
import XCTest

final class NativeProMaxToolsUITests:XCTestCase {
    @MainActor func testPreviewDoesNotSendAndApplyLeavesOrdinaryDraft() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--promax-preview","chats","-AppleLanguages","(ru)","-AppleLocale","ru_RU",
                             "-promax.native.toolbox.v1.enabled","YES"]
        app.launch()
        let alice=app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Алиса")).firstMatch
        XCTAssertTrue(alice.waitForExistence(timeout:15)); alice.tap()
        let input=app.descendants(matching:.any).matching(identifier:"composer-input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout:10))
        input.tap(); input.typeText("/pmfix ghbdtn")
        let preview=app.buttons["toolbox-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["composer-send"].exists)
        preview.tap()
        XCTAssertTrue(app.staticTexts["привет"].waitForExistence(timeout:5))
        app.buttons["Закрыть"].tap()
        XCTAssertEqual(input.value as? String,"/pmfix ghbdtn")
        preview.tap(); app.buttons["toolbox-apply"].tap()
        XCTAssertEqual(input.value as? String,"привет")
        XCTAssertTrue(app.buttons["composer-send"].exists)
    }
}
#endif
