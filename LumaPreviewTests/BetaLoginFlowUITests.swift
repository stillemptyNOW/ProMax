import XCTest

// Exercises the shipping Access controls and MaxSession stages; only the
// server replies are scripted. This is not a live OTP or transport test.
final class BetaLoginFlowUITests: XCTestCase {
    @MainActor func testRefusalCorrectionAndSyncRecoveryFromLoginScreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--promax-preview","loginRecovery","--promax-preview-theme","oled",
                               "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()
        let phone = app.textFields["login-phone"]
        let send = app.buttons["Получить код"]
        let confirmation = app.buttons["Запросить код"]
        let code = app.textFields["Код"]
        let next = app.buttons["Продолжить"]
        let chat = app.buttons["native-chat-row-41"]
        let alert = app.alerts["ProMax"]

        func tapFormButton(_ button: XCUIElement) {
            XCTAssertTrue(button.waitForExistence(timeout:10))
            let scroll = app.scrollViews.firstMatch
            for _ in 0..<3 where !button.isHittable && scroll.exists { scroll.swipeUp() }
            XCTAssertTrue(button.isHittable)
            button.tap()
        }
        func confirmCodeRequest() {
            tapFormButton(send)
            XCTAssertTrue(confirmation.waitForExistence(timeout:10))
            confirmation.tap()
        }
        func dismissError(containing fragment: String? = nil) {
            XCTAssertTrue(alert.waitForExistence(timeout:15))
            if let fragment {
                let match = alert.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@",fragment))
                XCTAssertTrue(match.firstMatch.exists)
            }
            XCTAssertFalse(alert.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "private-fixture-marker")).firstMatch.exists)
            XCTAssertFalse(chat.exists)
            alert.buttons["Закрыть"].tap()
        }

        XCTAssertTrue(phone.waitForExistence(timeout:20))
        phone.tap()
        phone.typeText("0000000000")

        // Cancel before any request: the first actual request must still be refused.
        tapFormButton(send)
        XCTAssertTrue(confirmation.waitForExistence(timeout:10))
        let modal = app.alerts["Запросить код MAX?"]
        XCTAssertTrue(modal.waitForExistence(timeout:10))
        let cancel = modal.buttons["Отмена"]
        XCTAssertTrue(cancel.waitForExistence(timeout:10) && cancel.isHittable)
        cancel.tap()
        let dismissed=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),
                                                object:confirmation)
        XCTAssertEqual(XCTWaiter.wait(for:[dismissed],timeout:8),.completed)
        XCTAssertTrue(send.waitForExistence(timeout:10))
        XCTAssertFalse(code.exists)

        confirmCodeRequest()
        dismissError(containing:"отклонил запрос кода")
        XCTAssertTrue(phone.waitForExistence(timeout:10))
        XCTAssertFalse(code.exists)
        XCTAssertTrue(send.isEnabled)
        confirmCodeRequest()

        XCTAssertTrue(code.waitForExistence(timeout:15))
        XCTAssertFalse(chat.exists)
        code.tap()
        code.typeText("111111")
        tapFormButton(next)
        dismissError()
        XCTAssertTrue(code.waitForExistence(timeout:10))
        XCTAssertFalse(next.isEnabled)

        code.tap()
        code.typeText("222222")
        tapFormButton(next)
        // The code was accepted but the first sync was interrupted: no chat yet.
        dismissError(containing:"без нового кода")
        let retry = app.buttons["Повторить подключение"]
        XCTAssertTrue(retry.waitForExistence(timeout:10))
        XCTAssertFalse(chat.exists)
        tapFormButton(retry)

        // Only a second, explicit sync for the same verified token returns rows.
        XCTAssertTrue(chat.waitForExistence(timeout:20))
        XCTAssertFalse(phone.exists)
        XCTAssertFalse(code.exists)
    }
}
