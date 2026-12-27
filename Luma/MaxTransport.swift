import Foundation
#if canImport(Network)
import Network
#endif

// Kolibri v10 uses the same packets on TLS, but TCP has no message boundaries.
enum MaxStream {
    static func packet(read: (Int) async throws -> Data) async throws -> Data {
        var data = Data()
        var end = 10
        while data.count < end {
            let remaining = end - data.count
            let part = try await read(min(remaining, 64 * 1024))
            guard !part.isEmpty, part.count <= remaining else { throw WireError.disconnected }
            data.append(part)
            if data.count == 10 {
                guard data[0] == 10 else { throw WireError.malformed }
                // Byte 6 is the compression flag, not part of the length.
                end += data[7...9].reduce(0) { ($0 << 8) | Int($1) }
                guard end <= MaxFrame.limit else { throw WireError.limit }
            }
        }
        return data
    }
}

#if canImport(Network)
@MainActor final class MaxTransport {
    private enum Channel {
        case web(URLSessionWebSocketTask)
        case direct(NWConnection)
    }
    private let channel: Channel
    var direct: Bool {
        if case .direct = channel { return true }
        return false
    }

    init(network: URLSession, direct: Bool) {
        if direct {
            // Fixed legacy ProMax endpoint. Use iOS trust and hostname verification.
            let connection = NWConnection(host: "api2.oneme.ru", port: 443, using: .tls)
            channel = .direct(connection)
            connection.start(queue: DispatchQueue(label: "ProMax.TLS"))
        } else {
            var req = URLRequest(url: URL(string: "wss://api.oneme.ru/websocket")!)
            req.setValue("https://web.max.ru", forHTTPHeaderField: "Origin")
            req.setValue(MaxConnectionPrivacy.agent, forHTTPHeaderField: "User-Agent")
            let task = network.webSocketTask(with: req)
            channel = .web(task)
            task.maximumMessageSize = MaxFrame.limit + 10
            task.resume()
        }
    }

    func cancel() {
        switch channel {
        case .web(let task): task.cancel(with: .goingAway, reason: nil)
        case .direct(let connection): connection.cancel()
        }
    }

    func send(_ packet: Data) async throws {
        switch channel {
        case .web(let task): try await task.send(.data(packet))
        case .direct(let connection):
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                connection.send(content: packet, completion: .contentProcessed { error in
                    if let error { done.resume(throwing: error) }
                    else { done.resume() }
                })
            }
        }
    }

    func receive() async throws -> Data {
        switch channel {
        case .web(let task):
            guard case .data(let data) = try await task.receive() else { throw WireError.malformed }
            return data
        case .direct(let connection):
            return try await MaxStream.packet { count in
                try await withCheckedThrowingContinuation { done in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: count) { data, _, _, error in
                        if let error { done.resume(throwing: error) }
                        else { done.resume(returning: data ?? Data()) }
                    }
                }
            }
        }
    }

    func ping(sequence: Int) async throws {
        switch channel {
        case .web(let task):
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                task.sendPing { error in
                    if let error { done.resume(throwing: error) }
                    else { done.resume() }
                }
            }
        case .direct:
            try await send(MaxFrame.pack(1,sequence,["interactive":false]))
        }
    }
}
#endif
