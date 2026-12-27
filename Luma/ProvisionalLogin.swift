import Foundation

/// A verified challenge's login token may be retried after a short network failure.
/// This state is intentionally in memory only, independent of the persistent session.
@MainActor
final class ProvisionalLogin {
    enum FailureDisposition: Equatable {
        case notPending
        case retry
        case restart
    }

    private struct Entry {
        let token: String
        let expectedOwner: Int?
        let deadline: ContinuousClock.Instant
        let identity: UUID
    }

    // Application policy, not a claim about the server's token lifetime.
    static let lifetime: Duration = .seconds(120)
    private let now: @MainActor () -> ContinuousClock.Instant
    private var entry: Entry?
    private var expiration: Task<Void, Never>?

    init(now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
    }

    /// Call only upon receiving a fresh nonempty LOGIN token from verification.
    func begin(_ token: String, expectedOwner:Int? = nil) {
        clear()
        guard !token.isEmpty else { return }
        let deadline = now().advanced(by: Self.lifetime)
        let identity = UUID()
        entry = Entry(token: token, expectedOwner:expectedOwner, deadline: deadline, identity: identity)
        // The timer captures only the deadline and identity, never the secret.
        expiration = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline, tolerance: nil) }
            catch { return }
            guard let self, self.entry?.identity == identity else { return }
            self.entry = nil
            self.expiration = nil
        }
    }

    var expectedOwner: Int? { entry?.expectedOwner }

    /// Check the monotonic deadline again when the app resumes from suspension.
    func validToken() -> String? {
        guard let entry else { return nil }
        guard now() < entry.deadline else {
            clear()
            return nil
        }
        return entry.token
    }

    /// Do not extend the deadline on retries. Unknown or terminal errors discard it.
    func failed(with error: Error) -> FailureDisposition {
        guard entry != nil else { return .notPending }
        if let wire = error as? WireError, case .disconnected = wire, validToken() != nil {
            return .retry
        }
        clear()
        return .restart
    }

    /// Call after the normal session has been stored, or when the user starts over.
    func clear() {
        entry = nil
        expiration?.cancel()
        expiration = nil
    }

    deinit {
        expiration?.cancel()
    }
}
