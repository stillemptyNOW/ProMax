#if DEBUG
import XCTest
@testable import ProMax

final class ReviewedTextDraftTests: XCTestCase {
    @MainActor private func open(_ s:MaxSession, owner:Int=1) async throws -> NativeDraftSendLedger.Room {
        s.fixture = { op,_ in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":7] as Fields]]
            default: XCTFail("Unexpected request"); throw WireError.malformed
            }
        }
        await s.authenticate("+0 000 000 00 00")
        await s.authenticate("1234")
        return try XCTUnwrap(s.openDraft(7))
    }

    @MainActor func testPreviewThenAppendWithoutSending() async throws {
        let s=MaxSession(), r=try await open(s)
        let item=try ReviewedAttachment(Data("строка".utf8),as:.text)
        s.editDraft("A",in:r)
        XCTAssertEqual(s.reviewedTextDraft(item,in:r),"A\nстрока")
        XCTAssertEqual(s.draftLedger.text(in:r),"A")
        s.editDraft("B",in:r)
        XCTAssertTrue(s.appendReviewedText(item,in:r))
        XCTAssertEqual(s.fixtureDrafts["draft.1.7"],"B\nстрока")
        XCTAssertEqual(s.draftLedger.status(in:r),.editing)
        XCTAssertNil(s.messages[7])
    }

    @MainActor func testRejectStaleFormattedOrBusyDraft() async throws {
        let s=MaxSession(), r=try await open(s)
        let item=try ReviewedAttachment(Data("txt".utf8),as:.text)
        s.disconnectFixture()
        let fresh=try await open(s)
        XCTAssertFalse(s.appendReviewedText(item,in:r))
        s.updateDraftOptions(in:fresh) { $0.formatted=true }
        XCTAssertFalse(s.appendReviewedText(item,in:fresh))
        s.updateDraftOptions(in:fresh) { $0.formatted=false }
        s.editDraft("pending",in:fresh)
        XCTAssertNotNil(s.claimDraft(fresh))
        XCTAssertFalse(s.appendReviewedText(item,in:fresh))
        s.clear()
        let other=try await open(s,owner:3)
        XCTAssertFalse(s.appendReviewedText(item,in:fresh))
        XCTAssertEqual(s.draftLedger.text(in:other),"")
    }

    @MainActor func testBoundariesNoTruncation() async throws {
        let s=MaxSession(), r=try await open(s)
        let item=try ReviewedAttachment(Data("🍀".utf8),as:.text)
        XCTAssertFalse(s.appendReviewedText(try ReviewedAttachment(Data(" \n".utf8),as:.text),in:r))
        XCTAssertFalse(s.appendReviewedText(try ReviewedAttachment(Data([255,216,255,217]),as:.jpeg),in:r))
        XCTAssertThrowsError(try ReviewedAttachment(Data([0]),as:.text))
        s.editDraft(String(repeating:"x",count:4094),in:r)
        XCTAssertFalse(s.appendReviewedText(item,in:r))
        XCTAssertEqual(s.draftLedger.text(in:r)?.count,4094)
        s.editDraft(String(repeating:"x",count:4093),in:r)
        XCTAssertTrue(s.appendReviewedText(item,in:r))
        XCTAssertEqual(s.draftLedger.text(in:r)?.utf16.count,4096)
    }
}
#endif
