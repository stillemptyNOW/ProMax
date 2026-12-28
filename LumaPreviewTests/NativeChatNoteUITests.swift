#if DEBUG && targetEnvironment(simulator)
import XCTest

final class NativeChatNoteUITests:XCTestCase {
    @MainActor func testLocalNoteSavedEditedAndRemovedWithoutSendingOrCrossChatSharing() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--promax-preview","chats","--promax-preview-theme","oled",
                             "-AppleLanguages","(ru)","-AppleLocale","ru_RU"]
        app.launch()

        func element(_ id:String)->XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        func enter(_ id:String) {
            let row=element(id)
            XCTAssertTrue(row.waitForExistence(timeout:15))
            row.tap()
            XCTAssertTrue(element("composer-input").waitForExistence(timeout:10))
        }
        func openNote() {
            element("composer-attachments").tap()
            let open=app.buttons["Личная заметка"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout:5)); XCTAssertTrue(open.isEnabled)
            open.tap()
            XCTAssertTrue(app.navigationBars["Личная заметка"].waitForExistence(timeout:8))
            XCTAssertTrue(element("chat-note-editor").waitForExistence(timeout:8))
        }
        func closeNote() {
            app.navigationBars["Личная заметка"].buttons["Закрыть"].tap()
            XCTAssertTrue(element("composer-input").waitForExistence(timeout:8))
        }
        func backToChats() {
            let back=app.navigationBars.firstMatch.buttons.firstMatch
            XCTAssertTrue(back.isHittable); back.tap()
            XCTAssertTrue(element("native-chat-row-41").waitForExistence(timeout:10))
        }
        let editor=element("chat-note-editor")
        // Address the actual button in the note navigation bar rather than
        // the first arbitrary AX node (which may be a toolbar wrapper).
        let save=app.navigationBars["Личная заметка"].buttons["chat-note-save"].firstMatch
        func assertSaveEnabled(_ expected:Bool,file:StaticString=#filePath,line:UInt=#line) {
            let predicate=NSPredicate(format:"exists == true AND enabled == %@",NSNumber(value:expected))
            let state=XCTNSPredicateExpectation(predicate:predicate,object:save)
            XCTAssertEqual(XCTWaiter.wait(for:[state],timeout:5),.completed,
                           "Expected actual note Save button enabled=\(expected); \(save.debugDescription); \(app.debugDescription)",file:file,line:line)
            XCTAssertEqual(save.isEnabled,expected,file:file,line:line)
        }
        enter("native-chat-row-41")
        let draft=element("composer-input")
        let initial=draft.value as? String
        openNote()
        XCTAssertFalse(element("chat-note-delete").exists)
        assertSaveEnabled(false)
        editor.tap(); editor.typeText("Only local")
        assertSaveEnabled(true); save.tap()
        XCTAssertTrue(element("chat-note-status").waitForExistence(timeout:5))
        assertSaveEnabled(false)
        closeNote()
        XCTAssertEqual(draft.value as? String,initial)
        openNote()
        XCTAssertEqual(editor.value as? String,"Only local")
        editor.tap(); editor.typeText("!")
        let edited=editor.value as? String
        XCTAssertNotNil(edited)
        XCTAssertNotEqual(edited,"Only local")
        XCTAssertTrue(edited?.contains("!") == true)
        assertSaveEnabled(true); save.tap()
        closeNote()
        backToChats()
        enter("native-chat-row-42")
        openNote()
        assertSaveEnabled(false)
        XCTAssertFalse(element("chat-note-delete").exists)
        XCTAssertNotEqual(editor.value as? String,edited)
        closeNote()
        backToChats()
        enter("native-chat-row-41")
        openNote()
        XCTAssertEqual(editor.value as? String,edited)
        let remove=element("chat-note-delete")
        if !remove.isHittable { app.swipeUp() }
        XCTAssertTrue(remove.isHittable); remove.tap()
        let alert=app.alerts["Удалить личную заметку?"]
        XCTAssertTrue(alert.waitForExistence(timeout:5))
        alert.buttons["Отмена"].tap()
        XCTAssertEqual(editor.value as? String,edited)
        remove.tap(); alert.buttons["Удалить"].tap()
        XCTAssertTrue(element("chat-note-status").waitForExistence(timeout:5))
        XCTAssertFalse(element("chat-note-delete").exists)
        closeNote()
        XCTAssertEqual(draft.value as? String,initial)
    }
}
#endif
