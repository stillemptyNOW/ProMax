import XCTest
@testable import ProMax

final class NativeProMaxToolsTests: XCTestCase {
    typealias Tools = NativeProMaxTools
    func testPeerInputCommandBoundaryAndNoImplicitPermission() {
        XCTAssertNil(Tools.command(in:"Hello /pmfix ghbdtn"))
        XCTAssertNil(Tools.command(in:" /pmfix ghbdtn"))
        XCTAssertNil(Tools.command(in:"/pmfixx x"))
        XCTAssertNil(Tools.command(in:"/рmfix x"))
        XCTAssertNil(Tools.command(in:"/arbitrary"))
        XCTAssertEqual(Tools.command(in:"/PMFIX\tx"),.fix)
        XCTAssertEqual(Tools.preview("/promax"),.help)
    }
    func testLegacyLayoutAndUnicode() {
        XCTAssertEqual(Tools.preview("/pmfix Ghbdtn, vbh!"),.text("Приветб мир!"))
        XCTAssertEqual(Tools.preview("/pmfix Руддщ"),.text("Hello"))
        XCTAssertEqual(Tools.preview("/pmfix ghbdtn 🦊"),.text("привет 🦊"))
    }
    func testCleanAndChecklist() {
        XCTAssertEqual(Tools.preview("/pmclean a\u{200b}\t  b \r\n\n\n c"),.text("a b\n\nc"))
        XCTAssertEqual(Tools.preview("/pmchecklist a|| b\n c"),.text("☐ a\n☐ b\n☐ c"))
        if case .problem = Tools.preview("/pmclean \u{200b}") {} else { XCTFail() }
    }
    func testChoosePicksOnlySuppliedOption() {
        XCTAssertEqual(Tools.preview("/pmchoose яблоко | груша",chooseIndex:{ _ in 1 }),.text("Выбор: груша"))
        if case .problem = Tools.preview("/pmchoose a|b",chooseIndex:{ _ in 8 }) {} else { XCTFail() }
    }
    func testBoundsFailClosed() {
        let tooManyChoices = Array(repeating:"x",count:31).joined(separator:"|")
        let tooManyChecklistItems = Array(repeating:"x",count:51).joined(separator:"|")
        let oversizedFix = String(repeating:"🦊",count:4000)
        let longChecklistItem = String(repeating:"a",count:198)
        let oversizedChecklist = Array(repeating:longChecklistItem,count:40).joined(separator:"|")
        let inputs: [String] = ["/pmfix", "/pmchoose one", "/pmchoose " + tooManyChoices,
                                "/pmchecklist " + tooManyChecklistItems, "/pmfix " + oversizedFix,
                                "/pmchecklist " + oversizedChecklist]
        for input in inputs {
            XCTAssertNotNil(Tools.command(in:input))
            if case .problem = Tools.preview(input) {} else { XCTFail("Expected bounded rejection") }
        }
        XCTAssertEqual(Tools.preview("/pmchecklist a"),.text("☐ a"))
    }
    func testExplicitReviewAndDraftTransactionScope() throws {
        let input="/pmchecklist a|b"
        var ledger=NativeDraftSendLedger()
        ledger.ready(account:1,generation:1)
        let a = try XCTUnwrap(ledger.open(chat:3,restored:input))
        let b = try XCTUnwrap(ledger.open(chat:4,restored:input))
        XCTAssertNil(Tools.Review.open(draft:input,room:a,ledger:ledger,enabled:false,active:true))
        XCTAssertNil(Tools.Review.open(draft:input,room:a,ledger:ledger,enabled:true,active:false))
        let review=try XCTUnwrap(Tools.Review.open(draft:input,room:a,ledger:ledger,enabled:true,active:true))
        XCTAssertEqual(ledger.text(in:a),input)
        XCTAssertEqual(ledger.status(in:a),.editing) // Preview made no wire claim.
        XCTAssertTrue(review.isCurrent(room:a,ledger:ledger,enabled:true,active:true))
        XCTAssertFalse(review.isCurrent(room:b,ledger:ledger,enabled:true,active:true))
        XCTAssertFalse(review.isCurrent(room:a,ledger:ledger,enabled:false,active:true))
        _=ledger.edit("newer",in:a)
        XCTAssertFalse(review.isCurrent(room:a,ledger:ledger,enabled:true,active:true))
    }
    func testStaleGenerationAccountAndPending() throws {
        let input="/pmclean a  b"
        var ledger=NativeDraftSendLedger()
        ledger.ready(account:19,generation:1)
        let a=try XCTUnwrap(ledger.open(chat:7,restored:input))
        let review=try XCTUnwrap(Tools.Review.open(draft:input,room:a,ledger:ledger,enabled:true,active:true))
        let claim=try XCTUnwrap(ledger.claim(a))
        XCTAssertFalse(review.isCurrent(room:a,ledger:ledger,enabled:true,active:true))
        XCTAssertTrue(ledger.beginTransmission(claim))
        ledger.notConfirmed(claim)
        XCTAssertNil(Tools.Review.open(draft:input,room:a,ledger:ledger,enabled:true,active:true))
        ledger.ready(account:20,generation:2)
        let b=try XCTUnwrap(ledger.open(chat:7,restored:input))
        XCTAssertFalse(review.isCurrent(room:b,ledger:ledger,enabled:true,active:true))
        ledger.ready(account:19,generation:3)
        let aa=try XCTUnwrap(ledger.open(chat:7,restored:input))
        XCTAssertFalse(review.isCurrent(room:aa,ledger:ledger,enabled:true,active:true))
    }
}
