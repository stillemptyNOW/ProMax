import Foundation

enum NativeVoiceSessionError: Error, Equatable {
    case unavailable
    case microphonePermission
    case badState
    case disconnected
    case timeout
    case rejected
    case malformed
    case unsupportedTopology
    case negotiation
    case limit
}

// No redirect may carry WS2 call credentials to a different endpoint.
// Standard system TLS verification remains enabled (no trust overrides).
private final class NativeVoiceNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor protocol NativeVoiceSignalDriving: AnyObject {
    var onFrame: ((NativeVoiceSignalFrame) -> Void)? { get set }
    var onDisconnect: (() -> Void)? { get set }
    var isOpen: Bool { get }
    func open(url: URL, allowedOrigins: Set<NativeVoiceTLSOrigin>) throws
    func send(_ command: NativeVoiceCommand) async throws -> Fields
    func close()
}

// Actual single-call WS2 transport. Uses the tested NativeVoiceWire codec for
// response correlation; no URL/token/SDP logging, no auth/session changes.
// A transport object is scoped to one call and one socket. It is not a
// substitute for a server-issued, authorized endpoint.
@MainActor final class NativeVoiceSocket: NativeVoiceSignalDriving {
    var onFrame: ((NativeVoiceSignalFrame) -> Void)?
    var onDisconnect: (() -> Void)?
    var isOpen: Bool { socket != nil }

    private struct Waiter {
        let continuation: CheckedContinuation<Fields, Error>
        let timeout: Task<Void, Never>
    }

    private let redirectPolicy = NativeVoiceNoRedirect()
    private var network: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var reading: Task<Void, Never>?
    private var requests = NativeVoiceRequests()
    private var pending: [Int64: Waiter] = [:]
    private var used = false
    private let timeout: Duration

    init(timeout: Duration = .seconds(10)) { self.timeout = timeout }

    func open(url: URL, allowedOrigins: Set<NativeVoiceTLSOrigin>) throws {
        guard socket == nil, !used else { throw NativeVoiceSessionError.badState }
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "wss", c.user == nil, c.password == nil, c.fragment == nil,
              let host = c.host, (1...65535).contains(c.port ?? 443),
              allowedOrigins.contains(.init(host: host, port: c.port ?? 443)) else {
            throw NativeVoiceSessionError.malformed
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: redirectPolicy, delegateQueue: nil)
        network = session
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = NativeVoiceWire.maxSignalBytes
        used = true
        socket = task
        task.resume()
        reading = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let packet = try await task.receive()
                    guard let self, self.socket === task, !Task.isCancelled else { return }
                    let text: String
                    switch packet {
                    case .string(let value): text = value
                    case .data(let value):
                        guard let decoded = String(data: value, encoding: .utf8) else {
                            throw NativeVoiceSessionError.malformed
                        }
                        text = decoded
                    @unknown default: throw NativeVoiceSessionError.malformed
                    }
                    try await self.route(text, task: task)
                }
            } catch {
                if let self, self.socket === task { self.terminate(notify: true) }
            }
        }
    }

    func send(_ command: NativeVoiceCommand) async throws -> Fields {
        try Task.checkCancellation()
        guard let task = socket else { throw NativeVoiceSessionError.disconnected }
        let packet = try requests.make(command)
        let id = packet.sequence
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Fields, Error>) in
                guard socket === task, !Task.isCancelled else {
                    requests.cancel(sequence: id)
                    continuation.resume(throwing: NativeVoiceSessionError.disconnected)
                    return
                }
                let timer = Task { [weak self, timeout = self.timeout] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.settle(id, result: .failure(NativeVoiceSessionError.timeout))
                }
                pending[id] = .init(continuation: continuation, timeout: timer)
                Task { [weak self] in
                    guard let self, self.socket === task, self.pending[id] != nil else { return }
                    do { try await task.send(.string(packet.text)) }
                    catch { if self.socket === task { self.terminate(notify: true) } }
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                self?.settle(id, result: .failure(CancellationError()))
            }
        })
    }

    private func settle(_ id: Int64, result: Result<Fields, Error>) {
        requests.cancel(sequence: id)
        guard let waiter = pending.removeValue(forKey: id) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(with: result)
    }

    private func route(_ text: String, task: URLSessionWebSocketTask) async throws {
        guard socket === task else { return }
        let frame = try NativeVoiceWire.frame(text)
        switch frame {
        case .ping:
            try await task.send(.string("pong"))
        case .response(let response):
            switch requests.complete(response) {
            case .success: settle(response.sequence, result: .success(response.payload))
            case .failure: settle(response.sequence, result: .failure(NativeVoiceSessionError.rejected))
            case .ignored: break
            }
        case .notification, .serverError:
            onFrame?(frame)
        case .ignored: break
        }
    }

    func close() { terminate(notify: false) }

    deinit {
        reading?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        network?.invalidateAndCancel()
    }

    private func terminate(notify: Bool) {
        let active = socket
        socket = nil
        reading?.cancel(); reading = nil
        active?.cancel(with: .normalClosure, reason: nil)
        network?.invalidateAndCancel(); network = nil
        requests.reset()
        let waiters = pending
        pending.removeAll()
        for waiter in waiters.values {
            waiter.timeout.cancel()
            waiter.continuation.resume(throwing: NativeVoiceSessionError.disconnected)
        }
        if notify && active != nil { onDisconnect?() }
    }
}
