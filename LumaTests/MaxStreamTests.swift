import XCTest
@testable import ProMax

final class MaxTransportConfigurationTests: XCTestCase {
    @MainActor func testSingleEndpointIsSecureWebSocket() async {
        // Constructing the request does not open a socket.
        let request = MaxTransport.connectionRequest()
        XCTAssertEqual(request.url?.absoluteString, "wss://api.oneme.ru/websocket")
        XCTAssertEqual(request.value(forHTTPHeaderField:"Origin"), "https://web.max.ru")
        XCTAssertEqual(request.value(forHTTPHeaderField:"User-Agent"), MaxConnectionPrivacy.agent)
    }
}
