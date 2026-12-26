import XCTest
@testable import ProMax

final class ProvisionalLoginTests: XCTestCase {
    @MainActor
    func testTransientFailureDoesNotExtendOriginalDeadline() async {
        var instant = ContinuousClock().now
        let pending = ProvisionalLogin(now: { instant })
        defer { pending.clear() }

        pending.begin("fixture-login-token")
        instant = instant.advanced(by: .seconds(119))
        XCTAssertEqual(pending.failed(with: WireError.disconnected), .retry)
        XCTAssertEqual(pending.validToken(), "fixture-login-token")

        instant = instant.advanced(by: .seconds(1))
        XCTAssertNil(pending.validToken())
        XCTAssertEqual(pending.failed(with: WireError.disconnected), .notPending)
    }

    @MainActor
    func testTerminalFailuresDiscardToken() async {
        let pending = ProvisionalLogin()
        defer { pending.clear() }
        let errors: [WireError] = [.rejected, .expired, .malformed, .missing, .limit]
        for error in errors {
            pending.begin("fixture-login-token")
            XCTAssertEqual(pending.failed(with: error), .restart)
            XCTAssertNil(pending.validToken())
        }
        pending.begin("fixture-login-token")
        XCTAssertEqual(pending.failed(with: CancellationError()), .restart)
        XCTAssertNil(pending.validToken())
    }

    @MainActor
    func testClearAndFreshVerificationReplaceToken() async {
        let pending = ProvisionalLogin()
        defer { pending.clear() }

        XCTAssertNil(pending.validToken())
        pending.begin("first-fixture")
        pending.begin("second-fixture")
        XCTAssertEqual(pending.validToken(), "second-fixture")
        pending.clear()
        XCTAssertNil(pending.validToken())

        pending.begin("third-fixture")
        pending.begin("")
        XCTAssertNil(pending.validToken())
    }

    @MainActor
    func testTransientOp19RetryKeepsVerifiedChallenge() async {
        let session = MaxSession()
        var ops: [Int] = []
        var attempts = 0
        session.fixture = { op, body in
            ops.append(op)
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19:
                XCTAssertEqual(body?["token"] as? String,"fixture-login")
                attempts += 1
                if attempts == 1 { throw WireError.disconnected }
                return ["profile":["contact":["id":1]],"contacts":[Fields](),"chats":[Fields]()]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.offline)
        XCTAssertEqual(ops,[17,18,19])
        await session.authenticate()
        XCTAssertEqual(session.stage,.ready)
        XCTAssertEqual(ops,[17,18,19,19])
    }

    @MainActor
    func testRejectedProvisionalDoesNotRetry() async {
        let session = MaxSession()
        var ops: [Int] = []
        session.fixture = { op, _ in
            ops.append(op)
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19: throw WireError.rejected
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.initial)
        await session.authenticate()
        XCTAssertEqual(session.stage,.initial)
        XCTAssertEqual(ops,[17,18,19])
    }

    @MainActor
    func testPostLoginSyncFailureDoesNotRetryProvisionalToken() async {
        let session = MaxSession()
        var ops: [Int] = []
        session.fixture = { op, _ in
            ops.append(op)
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19:
                return ["profile":["contact":["id":1]],"contacts":[Fields](),
                        "chats":[Fields](),"chatMarker":10]
            case 53: throw WireError.disconnected
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.offline)
        // The fixture deliberately bypasses Keychain. A real established login
        // is stored after op19; this tests only that provisional state is gone.
        await session.authenticate()
        XCTAssertEqual(session.stage,.initial)
        XCTAssertEqual(ops,[17,18,19,53])
    }
}
