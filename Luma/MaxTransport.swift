import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// No transport preference or alternate endpoint: even installations that
/// previously enabled the beta's raw socket use this TLS-protected WebSocket.
@MainActor final class MaxTransport {
    private let task: URLSessionWebSocketTask

    static func connectionRequest() -> URLRequest {
        var request = URLRequest(url: URL(string: "wss://api.oneme.ru/websocket")!)
        request.setValue("https://web.max.ru", forHTTPHeaderField: "Origin")
        request.setValue(MaxConnectionPrivacy.agent, forHTTPHeaderField: "User-Agent")
        return request
    }

    init(network: URLSession) {
        task = network.webSocketTask(with: Self.connectionRequest())
        task.maximumMessageSize = MaxFrame.limit + 10
        task.resume()
    }

    func cancel() { task.cancel(with: .goingAway, reason: nil) }

    func send(_ packet: Data) async throws { try await task.send(.data(packet)) }

    func receive() async throws -> Data {
        guard case .data(let data) = try await task.receive() else { throw WireError.malformed }
        return data
    }

    func ping() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { done.resume(throwing: error) }
                else { done.resume() }
            }
        }
    }
}
