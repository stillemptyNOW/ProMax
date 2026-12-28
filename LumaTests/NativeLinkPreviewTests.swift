import XCTest
@testable import ProMax

final class NativeLinkPreviewTests:XCTestCase {
    func testRequestGate() throws {
        let url = try XCTUnwrap(URL(string:"https://example.invalid/test"))
        XCTAssertTrue(NativeLinkPreview.defaultValue)
        XCTAssertTrue(NativeLinkPreview.canRequest(url,enabled:true,active:true,fixture:false))
        XCTAssertFalse(NativeLinkPreview.canRequest(url,enabled:false,active:true,fixture:false))
        XCTAssertFalse(NativeLinkPreview.canRequest(url,enabled:true,active:false,fixture:false))
        XCTAssertFalse(NativeLinkPreview.canRequest(url,enabled:true,active:true,fixture:true))
    }
    func testInvalidSources() throws {
        for value in ["http://example.invalid","file:///synthetic","https://test@example.invalid"] {
            let url = try XCTUnwrap(URL(string:value))
            XCTAssertFalse(NativeLinkPreview.canRequest(url,enabled:true,active:true,fixture:false))
        }
    }
}
