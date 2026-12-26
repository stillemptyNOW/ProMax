import Foundation
import XCTest
@testable import ProMax

@MainActor
final class LocalSessionRemovalTests: XCTestCase {
    private final class Storage {
        var token: String? = "synthetic"
        var reads = 0
        var writes = 0
        var failErase = false
        var failMarker = false
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var marker: URL { root.appendingPathComponent("blocked") }

        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
        deinit { try? FileManager.default.removeItem(at: root) }

        @MainActor func make() -> LocalSessionRemoval {
            LocalSessionRemoval(barrier: {
                if self.failMarker { throw WireError.missing }
                return SessionResumeBarrier(url: self.marker)
            }, read: {
                self.reads += 1
                return self.token
            }, write: { value in
                if value == nil && self.failErase { throw WireError.missing }
                self.writes += 1
                self.token = value
            })
        }
    }

    func testRestartBlocksReadAndWriteUntilSuccessfulRetry() async throws {
        let store = try Storage()
        let first = store.make()
        XCTAssertEqual(try first.candidate(), "synthetic")
        store.failErase = true
        XCTAssertEqual(first.forget(), .pending)
        XCTAssertEqual(try Data(contentsOf: store.marker).count, 0)
        let restart = store.make()
        XCTAssertThrowsError(try restart.candidate())
        XCTAssertThrowsError(try restart.saveVerified("late"))
        XCTAssertEqual(store.reads, 1)
        XCTAssertEqual(store.token, "synthetic")
        store.failErase = false
        XCTAssertNil(restart.forget())
        XCTAssertNil(try restart.candidate())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.marker.path))
        try restart.saveVerified("new")
        XCTAssertEqual(try store.make().candidate(), "new")
    }

    func testDoubleFailureStaysDeniedEvenWhenFilesystemReturns() async throws {
        let store = try Storage()
        store.failErase = true
        store.failMarker = true
        let gate = store.make()
        XCTAssertEqual(gate.forget(), .notDurable)
        store.failMarker = false
        XCTAssertThrowsError(try gate.candidate())
        XCTAssertThrowsError(try gate.saveVerified("late"))
        XCTAssertEqual(store.reads, 0)
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(gate.forget(), .pending)
        XCTAssertThrowsError(try store.make().candidate())
    }

    func testMarkerUnavailableStillAttemptsEraseAndReadFailsClosed() async throws {
        let store = try Storage()
        store.failMarker = true
        let gate = store.make()
        XCTAssertThrowsError(try gate.candidate())
        XCTAssertEqual(gate.failure, .unavailable)
        XCTAssertEqual(store.reads, 0)
        XCTAssertNil(gate.forget())
        XCTAssertNil(store.token)
        store.failMarker = false
        XCTAssertNil(try gate.candidate())
    }

    func testUnexpectedDirectoryIsNeverRemovedRecursively() async throws {
        let store = try Storage()
        try FileManager.default.createDirectory(at: store.marker, withIntermediateDirectories: false)
        let untouched = store.marker.appendingPathComponent("untouched")
        try Data([42]).write(to: untouched)
        let gate = store.make()
        XCTAssertThrowsError(try gate.candidate())
        XCTAssertEqual(gate.forget(), .cleanup)
        XCTAssertNil(store.token)
        XCTAssertEqual(try Data(contentsOf: untouched), Data([42]))
        XCTAssertThrowsError(try gate.candidate())
    }

    func testClearHidesDataAndAccessTaskCannotResumeAfterEraseFailure() async throws {
        let store = try Storage()
        let session = MaxSession()
        session.fixtureLogin = store.make()
        var ops: [Int] = []
        session.fixture = { op, _ in
            ops.append(op)
            switch op {
            case 19: return ["profile":["contact":["id":7]], "contacts":[Fields](),
                             "chats":[["id":22,"title":"Synthetic"] as Fields]]
            case 49: return ["messages":[["id":45,"time":120,"sender":8,"text":"synthetic"] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate()
        await session.history(22)
        XCTAssertEqual(session.account, 7)
        XCTAssertEqual(session.messages[22]?.count, 1)
        session.names[8] = "synthetic"
        let room = try XCTUnwrap(session.openDraft(22))
        session.editDraft("keep synthetic draft", in: room)
        XCTAssertEqual(session.draftLedger.text(in: room), "keep synthetic draft")
        session.callInbox.current = MaxCallInvite(id:"synthetic", caller:8)
        store.failErase = true
        session.clear()
        XCTAssertEqual(session.removalFailure, .pending)
        XCTAssertEqual(session.account, 0)
        XCTAssertEqual(session.stage, .initial)
        XCTAssertNil(session.callInbox.current)
        XCTAssertTrue(session.chats.isEmpty && session.names.isEmpty && session.messages.isEmpty)
        XCTAssertTrue(session.exhausted.isEmpty && session.loading.isEmpty)
        XCTAssertNil(session.draftLedger.text(in: room))
        XCTAssertNil(session.options(in: room))
        await session.authenticate()
        await session.authenticate("0000000")
        let restarted = MaxSession()
        restarted.fixtureLogin = store.make()
        restarted.fixture = session.fixture
        await restarted.authenticate()
        XCTAssertEqual(restarted.removalFailure, .pending)
        XCTAssertEqual(ops, [19,49])
        XCTAssertEqual(store.reads, 1)
        store.failErase = false
        restarted.clear()
        XCTAssertNil(restarted.removalFailure)
        await restarted.authenticate()
        XCTAssertEqual(restarted.stage, .initial)
        XCTAssertEqual(ops, [19,49])
    }

    func testClearWhileChallengeIsInFlightCannotIssueLogin() async throws {
        for stop in [17, 18, 115] {
            let store = try Storage()
            store.token = nil
            let session = MaxSession()
            session.fixtureLogin = store.make()
            var operations: [Int] = []
            session.fixture = { [weak session] op, _ in
                operations.append(op)
                if op == stop { session?.clear() }
                switch op {
                case 17: return ["token":"synthetic"]
                case 18: return ["passwordChallenge":["trackId":"temporary"]]
                case 115: return ["tokenAttrs":["LOGIN":["token":"late"]]]
                default: throw WireError.malformed
                }
            }
            await session.authenticate("0000000")
            if stop != 17 { await session.authenticate("test-code") }
            if stop == 115 { await session.authenticate("test-password") }
            await session.authenticate()
            XCTAssertEqual(operations.last, stop)
            XCTAssertEqual(session.stage, .initial)
            XCTAssertNil(session.issue)
            XCTAssertNil(store.token)
        }
    }

    func testUnavailableMarkerRequiresRecheckWithoutErasingKey() async throws {
        let store = try Storage()
        store.failMarker = true
        let session = MaxSession()
        session.fixtureLogin = store.make()
        session.fixture = { op, _ in
            XCTAssertEqual(op, 19)
            return ["profile":["contact":["id":7]], "contacts":[Fields](), "chats":[Fields]()]
        }
        await session.authenticate()
        XCTAssertEqual(session.removalFailure, .unavailable)
        XCTAssertEqual(store.reads, 0)
        XCTAssertEqual(store.writes, 0)
        store.failMarker = false
        await session.authenticate()
        XCTAssertNil(session.removalFailure)
        XCTAssertEqual(session.stage, .ready)
        XCTAssertEqual(session.account, 7)
    }

    func testLogoutDuringLoginOrPageNeverResurrectsState() async throws {
        for stop in [19,8,53] {
            let store = try Storage()
            let session = MaxSession()
            session.fixtureLogin = store.make()
            var operations: [Int] = []
            session.fixture = { [weak session] op, _ in
                operations.append(op)
                if op == stop { session?.clear() }
                switch op {
                case 19: return ["profile":["contact":["id":7]], "token":"late", "chatMarker":12]
                case 8: return ["contacts":[["id":8,"names":[["name":"late"]]] as Fields]]
                case 53: return ["chats":[["id":9,"title":"late"] as Fields]]
                default: throw WireError.malformed
                }
            }
            await session.authenticate()
            XCTAssertEqual(operations.last, stop)
            XCTAssertNil(store.token)
            XCTAssertEqual(session.account, 0)
            XCTAssertTrue(session.chats.isEmpty && session.names.isEmpty)
            XCTAssertEqual(session.stage, .initial)
            XCTAssertNil(session.issue)
            XCTAssertFalse(session.busy)
        }
    }

    func testMalformedLoginNeverStoresNewCredentialsOrMarksReady() async throws {
        for invalid in [true as Any, -7, 0, "7", 7.0] {
            let store = try Storage()
            let session = MaxSession()
            session.fixtureLogin = store.make()
            session.fixture = { _, _ in
                ["profile":["contact":["id":invalid]],"token":"late","contacts":[Fields]()]
            }
            await session.authenticate()
            XCTAssertEqual(store.token, "synthetic")
            XCTAssertEqual(store.writes, 0)
            XCTAssertEqual(session.account, 0)
            XCTAssertNotEqual(session.stage, .ready)
        }
        for error in [false as Any, 0, ["detail":"failed"], "rejected"] {
            let store = try Storage()
            let session = MaxSession()
            session.fixtureLogin = store.make()
            session.fixture = { _, _ in
                ["profile":["contact":["id":7]],"token":"late","contacts":[Fields](),"error":error]
            }
            await session.authenticate()
            XCTAssertEqual(store.token, "synthetic")
            XCTAssertEqual(store.writes, 0)
            XCTAssertEqual(session.account, 0)
            XCTAssertNotEqual(session.stage, .ready)
        }
    }

    func testInvalidSyncResponseNeverInstallsReadyOrErroredRows() async throws {
        for stop in [8,53] {
            let store = try Storage()
            let session = MaxSession()
            session.fixtureLogin = store.make()
            session.fixture = { op, _ in
                switch op {
                case 19:
                    var reply: Fields = ["profile":["contact":["id":7]],"token":"verified","error":NSNull()]
                    if stop == 53 { reply["contacts"] = [Fields](); reply["chatMarker"] = 12 }
                    return reply
                case 8:
                    return ["error":false,"contacts":[["id":8,"names":[["name":"unverified"]]]]]
                case 53:
                    return ["error":["detail":"rejected"],"chats":[["id":9,"title":"unverified"]]]
                default: throw WireError.malformed
                }
            }
            await session.authenticate()
            // The op19 login was valid; only the subsequent sync failed.
            XCTAssertEqual(store.token, "verified")
            XCTAssertEqual(session.stage, .offline)
            XCTAssertTrue(session.chats.isEmpty && session.names.isEmpty)
            XCTAssertNil(session.draftLedger.room(chat:9))
        }
    }

}
