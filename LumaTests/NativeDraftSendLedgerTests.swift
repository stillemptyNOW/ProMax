import XCTest
@testable import ProMax

final class NativeDraftSendLedgerTests: XCTestCase {
    typealias Ledger = NativeDraftSendLedger

    /// A deterministic synthetic transport. Every accepted send is retained by
    /// value until the test explicitly delivers its callback (no sleeps, network,
    /// or assumptions about scheduling).
    private struct Wire {
        var requests: [Ledger.Attempt] = []
        mutating func tap(_ room: Ledger.Room, _ ledger: inout Ledger) {
            if let attempt = ledger.claim(room), ledger.beginTransmission(attempt) { requests.append(attempt) }
        }
        func ack(_ index: Int, _ ledger: inout Ledger) -> Ledger.Result {
            ledger.acknowledged(requests[index])
        }
    }

    func testReopenedViewCannotSendTwiceAndLateAckPreservesDraft() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 1)
        let first = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        w.tap(first, &l)
        let reopened = try XCTUnwrap(l.open(chat: 7, restored: "stale disk"))
        XCTAssertEqual(l.text(in: reopened), "A")
        w.tap(reopened, &l)
        XCTAssertEqual(w.requests.count, 1)
        XCTAssertTrue(l.edit("B", in: reopened))
        XCTAssertEqual(w.ack(0, &l), .preserved)
        XCTAssertEqual(l.text(in: reopened), "B")
        w.tap(reopened, &l)
        XCTAssertEqual(w.requests.map(\.text), ["A", "B"])
        XCTAssertEqual(w.ack(0, &l), .ignored)
        XCTAssertEqual(w.ack(1, &l), .cleared)
        XCTAssertEqual(l.text(in: reopened), "")
    }

    func testSameTextRetypedAfterEditIsANewDraft() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 3)
        let r = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        w.tap(r, &l)
        l.edit("B", in: r); l.edit("A", in: r)
        XCTAssertEqual(w.ack(0, &l), .preserved)
        XCTAssertEqual(l.text(in: r), "A")
    }

    func testReplyTargetChangeWithoutTextEditPreservesDraft() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 1)
        let r = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        w.tap(r, &l)
        l.edit("A", in: r, metadataChanged: true)
        XCTAssertEqual(w.ack(0, &l), .preserved)
    }

    func testGenerationChangeBlocksOldCallbacksAndBlindRetry() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 1)
        let r1 = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        w.tap(r1, &l)
        l.disconnected(generation: 1)
        XCTAssertNil(l.open(chat: 7, restored: "A"))
        XCTAssertEqual(w.ack(0, &l), .ignored)
        l.ready(account: 1, generation: 2)
        let r2 = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        l.disconnected(generation: 1) // Old socket must not invalidate new one.
        l.ready(account: 9, generation: 1) // Old sync completion must not install an owner.
        XCTAssertEqual(l.text(in: r2), "A")
        XCTAssertFalse(l.edit("stale edit", in: r1))
        w.tap(r2, &l)
        XCTAssertEqual(w.requests.count, 1)
        let pending = try XCTUnwrap(l.unresolved(r2))
        XCTAssertEqual(w.ack(0, &l), .ignored)
        l.edit("B", in: r2)
        XCTAssertEqual(l.resolve(pending, in: r2, verifiedDelivered: true), .preserved)
        XCTAssertEqual(l.text(in: r2), "B")
    }

    func testAccountChangeAndLogoutInvalidateOldViewAndOldAck() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 1)
        let a = try XCTUnwrap(l.open(chat: 7, restored: "owner one"))
        w.tap(a, &l)
        l.ready(account: 2, generation: 2)
        let b = try XCTUnwrap(l.open(chat: 7, restored: "owner two"))
        XCTAssertNil(l.text(in: a)); XCTAssertFalse(l.edit("wrong owner", in: a))
        w.tap(b, &l)
        XCTAssertEqual(w.ack(0, &l), .ignored)
        XCTAssertEqual(l.text(in: b), "owner two")
        l.signOut()
        XCTAssertEqual(w.ack(1, &l), .ignored)
        XCTAssertNil(l.text(in: b))
    }

    func testClaimCannotStartTwiceAndPreflightCancelIsNotAmbiguous() throws {
        var l = Ledger()
        l.ready(account:1,generation:1)
        let r = try XCTUnwrap(l.open(chat:7,restored:"A"))
        let a = try XCTUnwrap(l.claim(r))
        XCTAssertEqual(l.acknowledged(a),.ignored)
        l.cancelBeforeTransmission(a)
        let b = try XCTUnwrap(l.claim(r))
        XCTAssertTrue(l.beginTransmission(b))
        XCTAssertFalse(l.beginTransmission(b))
        l.cancelBeforeTransmission(b)
        XCTAssertEqual(l.status(in:r),.sending)
        XCTAssertEqual(l.acknowledged(b),.cleared)
    }

    func testClaimNotStartedBeforeDisconnectNeverNeedsRetryWarning() throws {
        var l = Ledger()
        l.ready(account:1,generation:1)
        let a = try XCTUnwrap(l.open(chat:7,restored:"A"))
        let neverSent = try XCTUnwrap(l.claim(a))
        l.disconnected(generation:1)
        l.ready(account:1,generation:2)
        let b = try XCTUnwrap(l.open(chat:7,restored:""))
        XCTAssertNil(l.unresolved(b))
        XCTAssertFalse(l.beginTransmission(neverSent))
        XCTAssertNotNil(l.claim(b))
    }

    func testIndependentChatsCanSettleOutOfOrder() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 8)
        let a = try XCTUnwrap(l.open(chat: 7, restored: "first"))
        let b = try XCTUnwrap(l.open(chat: 8, restored: "second"))
        w.tap(a, &l); w.tap(b, &l)
        XCTAssertEqual(w.ack(1, &l), .cleared)
        XCTAssertEqual(l.text(in: a), "first")
        XCTAssertEqual(w.ack(0, &l), .cleared)
    }

    func testUnconfirmedRequiresExplicitReleaseAndStaleAckCannotClearRetry() throws {
        var l = Ledger(), w = Wire()
        l.ready(account: 1, generation: 9)
        let r = try XCTUnwrap(l.open(chat: 7, restored: "A"))
        w.tap(r, &l)
        l.notConfirmed(w.requests[0])
        w.tap(r, &l)
        XCTAssertEqual(w.requests.count, 1)
        XCTAssertEqual(l.resolve(w.requests[0], in: r, verifiedDelivered: false), .preserved)
        XCTAssertEqual(l.text(in: r), "A")
        w.tap(r, &l)
        XCTAssertNotEqual(w.requests[0], w.requests[1])
        XCTAssertEqual(w.ack(0, &l), .ignored)
        XCTAssertEqual(w.ack(1, &l), .cleared)
    }
}

#if DEBUG && (canImport(UIKit) || PROMAX_PORTABLE_SESSION)
/// The real MaxSession's DEBUG request boundary is used. No account data,
/// Keychain, or socket is accessed. ACK timing is controlled by continuations.
@MainActor private final class HeldSend {
    let entered = XCTestExpectation(description:"op64 submitted to synthetic wire")
    private var continuation: CheckedContinuation<Fields,Error>?
    private(set) var requests: [Fields] = []

    func request(_ body: Fields?) async throws -> Fields {
        requests.append(body ?? [:])
        return try await withCheckedThrowingContinuation { c in
            precondition(continuation == nil)
            continuation = c
            entered.fulfill()
        }
    }

    func acknowledge(owner: Int, id: Int = 31, text: String = "A") {
        let c = continuation; continuation = nil
        c?.resume(returning:["message":["id":id,"time":1000,"sender":owner,"text":text] as Fields])
    }
    func acknowledgeScheduled(at time: Int) {
        let c = continuation; continuation = nil
        c?.resume(returning:["message":["delayedAttributes":["timeToFire":time] as Fields] as Fields])
    }
    func fail() {
        let c = continuation; continuation = nil
        c?.resume(throwing:WireError.disconnected)
    }
}

final class NativeDraftSendSessionFixtureTests: XCTestCase {
    @MainActor private func login(_ session: MaxSession) async {
        await session.authenticate("+0 000 000 00 00")
        XCTAssertEqual(session.stage,.code)
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
    }

    @MainActor private func fixture(_ session: MaxSession, owner: @escaping () -> Int) {
        session.fixture = { op, _ in
            switch op {
            case 17: return ["token":"fixture-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19: return ["profile":["contact":["id":owner()]],"contacts":[Fields](),
                             "chats":[["id":7,"title":"Synthetic"] as Fields]]
            case 49: return ["messages":[Fields]()]
            default: throw WireError.malformed
            }
        }
    }

    @MainActor func testActualSendBlocksDoubleClaimAndLateAckPreservesNewDraftAndOptions() async throws {
        let session = MaxSession(), wire = HeldSend()
        fixture(session,owner:{ 3 })
        session.delayedSendFixture = wire.request
        await login(session)
        let a = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:a)
        let submission = try XCTUnwrap(session.claimDraft(a))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        let reopened = try XCTUnwrap(session.openDraft(7))
        XCTAssertEqual(a,reopened)
        XCTAssertNil(session.claimDraft(reopened))
        let duplicate = await session.sendDraft(submission)
        XCTAssertEqual(duplicate,.ignored)
        session.editDraft("B",in:reopened)
        session.updateDraftOptions(in:reopened) { $0.quiet = true }
        XCTAssertEqual(wire.requests.count,1)
        XCTAssertEqual((wire.requests.first?["message"] as? Fields)?["text"] as? String,"A")
        XCTAssertEqual(wire.requests.first?["notify"] as? Bool,true)
        wire.acknowledge(owner:3)
        let settled = await task.value
        XCTAssertEqual(settled,.preserved)
        XCTAssertEqual(session.draftLedger.text(in:reopened),"B")
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"B")
        XCTAssertEqual(session.options(in:reopened)?.quiet,true)
        XCTAssertEqual(session.messages[7]?.map(\.text),["A"])
    }

    @MainActor func testLoginRetryThenReconnectIgnoresOldAckAndRequiresExplicitRetry() async throws {
        let session = MaxSession(), wire = HeldSend()
        var firstLogin = true
        session.fixture = { op, _ in
            switch op {
            case 17: return ["token":"fixture-challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture-login"]]]
            case 19:
                if firstLogin { firstLogin = false; throw WireError.disconnected }
                return ["profile":["contact":["id":3]],"contacts":[Fields](),
                        "chats":[["id":7,"title":"Synthetic"] as Fields]]
            default: throw WireError.malformed
            }
        }
        session.delayedSendFixture = wire.request
        await session.authenticate("+0 000 000 00 00")
        XCTAssertEqual(session.stage,.code)
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.offline)
        await session.authenticate()
        XCTAssertEqual(session.stage,.ready)
        let a = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:a)
        let submission = try XCTUnwrap(session.claimDraft(a))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        session.disconnectFixture()
        await login(session)
        let fresh = try XCTUnwrap(session.openDraft(7))
        XCTAssertNotEqual(a,fresh)
        session.editDraft("stale",in:a)
        XCTAssertEqual(session.draftLedger.text(in:fresh),"A")
        XCTAssertNil(session.claimDraft(fresh))
        let unresolved = try XCTUnwrap(session.draftLedger.unresolved(fresh))
        wire.acknowledge(owner:3)
        let ignored = await task.value
        XCTAssertEqual(ignored,.ignored)
        XCTAssertNil(session.messages[7])
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"A")
        XCTAssertEqual(wire.requests.count,1)
        let retry = try XCTUnwrap(session.claimDraft(fresh,explicitlyRetrying:unresolved))
        XCTAssertNil(session.claimDraft(fresh,explicitlyRetrying:unresolved))
        session.delayedSendFixture = { _ in
            ["message":["id":32,"time":2000,"sender":3,"text":"A"] as Fields]
        }
        let delivered = await session.sendDraft(retry)
        XCTAssertEqual(delivered,.cleared)
        XCTAssertNil(session.fixtureDrafts["draft.3.7"])
    }

    @MainActor func testAccountChangeDoesNotAllowOldAckOrEditToTouchNewOwner() async throws {
        let session = MaxSession(), wire = HeldSend()
        var owner = 3
        fixture(session,owner:{ owner })
        session.delayedSendFixture = wire.request
        await login(session)
        let a = try XCTUnwrap(session.openDraft(7))
        session.editDraft("owner A",in:a)
        session.updateDraftOptions(in:a) { $0.quiet = true }
        let submission = try XCTUnwrap(session.claimDraft(a))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        session.disconnectFixture()
        owner = 4
        await login(session)
        let b = try XCTUnwrap(session.openDraft(7))
        XCTAssertEqual(session.draftLedger.text(in:b),"")
        XCTAssertEqual(session.options(in:b)?.quiet,false)
        session.editDraft("owner B",in:b)
        session.editDraft("late A",in:a)
        wire.acknowledge(owner:3)
        let ignored = await task.value
        XCTAssertEqual(ignored,.ignored)
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"owner A")
        XCTAssertEqual(session.fixtureDrafts["draft.4.7"],"owner B")
        XCTAssertEqual(session.draftLedger.text(in:b),"owner B")
        XCTAssertNil(session.messages[7])
    }

    @MainActor func testTimeoutWarningCanBeReleasedWithoutSendingOrDeletingNewText() async throws {
        let session = MaxSession(), wire = HeldSend()
        fixture(session,owner:{ 3 })
        session.delayedSendFixture = wire.request
        await login(session)
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:room)
        let submission = try XCTUnwrap(session.claimDraft(room))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        session.editDraft("B",in:room)
        wire.fail()
        let outcome = await task.value
        XCTAssertEqual(outcome,.ignored)
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed)
        XCTAssertNil(session.claimDraft(room))
        let previous = try XCTUnwrap(session.draftLedger.unresolved(room))
        session.releaseUnconfirmedDraft(previous,in:room)
        XCTAssertEqual(session.draftLedger.status(in:room),.editing)
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"B")
        XCTAssertEqual(wire.requests.count,1)
        let next = try XCTUnwrap(session.claimDraft(room))
        XCTAssertEqual(next.attempt.text,"B")
        session.releaseUnconfirmedDraft(previous,in:room)
        XCTAssertEqual(session.draftLedger.status(in:room),.sending)
    }

    @MainActor func testConfirmedSendNeverDeletesDifferentPersistedDraft() async throws {
        let session = MaxSession(), wire = HeldSend()
        fixture(session,owner:{ 3 })
        session.delayedSendFixture = wire.request
        await login(session)
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:room)
        let submission = try XCTUnwrap(session.claimDraft(room))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        session.replaceFixtureDraft("B",account:3,chat:7)
        wire.acknowledge(owner:3)
        let result = await task.value
        XCTAssertEqual(result,.preserved)
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"B")
        XCTAssertEqual(session.draftLedger.text(in:room),"B")
        XCTAssertEqual(session.draftLedger.status(in:room),.editing)
    }

    @MainActor func testConfirmedScheduledSendUsesCapturedOptionsAndSameValueRefreshIsNotAnEdit() async throws {
        let session = MaxSession(), wire = HeldSend()
        fixture(session,owner:{ 3 })
        session.delayedSendFixture = wire.request
        await login(session)
        let room = try XCTUnwrap(session.openDraft(7))
        let when = Date().addingTimeInterval(3600)
        session.editDraft("A",in:room)
        session.updateDraftOptions(in:room) { $0.planning = true; $0.when = when; $0.quiet = true }
        let submission = try XCTUnwrap(session.claimDraft(room))
        let task = Task { await session.sendDraft(submission) }
        defer { wire.fail() }
        await fulfillment(of:[wire.entered],timeout:2)
        session.updateDraftOptions(in:room) { $0.planning = true; $0.when = when; $0.quiet = true }
        let request = try XCTUnwrap(wire.requests.first?["message"] as? Fields)
        let payload = try XCTUnwrap(request["delayedAttributes"] as? Fields)
        let scheduledTime = Int(when.timeIntervalSince1970*1000)
        XCTAssertEqual(payload["timeToFire"] as? Int,scheduledTime)
        XCTAssertEqual(wire.requests.first?["notify"] as? Bool,false)
        wire.acknowledgeScheduled(at:scheduledTime)
        let outcome = await task.value
        XCTAssertEqual(outcome,.cleared)
        XCTAssertNil(session.fixtureDrafts["draft.3.7"])
        XCTAssertNil(session.messages[7])
        XCTAssertEqual(session.options(in:room)?.planning,false)
    }

    @MainActor func testConflictingOrErroredCorrelatedSendNeverClearsOrMergesDraft() async throws {
        let errors: [(String, (inout Fields,inout Fields) -> Void)] = [
            ("envelope error", { envelope,_ in envelope["error"] = false }),
            ("row error", { _,row in row["error"] = "denied" }),
            ("envelope chat", { envelope,_ in envelope["chatId"] = 8 }),
            ("row chat", { _,row in row["chatId"] = "7" }),
            ("envelope cid", { envelope,_ in envelope["cid"] = 12 }),
            ("row cid", { _,row in row["cid"] = true }),
            ("wrong sender", { _,row in row["sender"] = 4 }),
            ("invalid id", { _,row in row["id"] = "031" }),
            ("invalid time", { _,row in row["time"] = false }),
            ("provisional scheduled", { _,row in row["delayedAttributes"] = ["timeToFire":1000] as Fields })
        ]
        for (description,corrupt) in errors {
            let session = MaxSession()
            fixture(session,owner:{ 3 })
            session.delayedSendFixture = { body in
                let request = body?["message"] as? Fields ?? [:]
                var row: Fields = ["id":31,"time":1000,"sender":3,"text":"A","cid":request["cid"] ?? 0]
                var envelope: Fields = ["chatId":7,"cid":request["cid"] ?? 0]
                corrupt(&envelope,&row)
                envelope["message"] = row
                return envelope
            }
            await login(session)
            let room = try XCTUnwrap(session.openDraft(7))
            session.editDraft("A",in:room)
            let attempt = try XCTUnwrap(session.claimDraft(room))
            let outcome = await session.sendDraft(attempt)
            XCTAssertEqual(outcome,.ignored,description)
            XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed,description)
            XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"A",description)
            XCTAssertTrue(session.messages[7]?.isEmpty ?? true,description)
        }
    }

    @MainActor func testValidDirectOrWrappedReceiptAndMatchingCidCanClearDraft() async throws {
        for wrapped in [true,false] {
            let session = MaxSession()
            fixture(session,owner:{ 3 })
            session.delayedSendFixture = { body in
                let request = body?["message"] as? Fields ?? [:]
                let row: Fields = ["id":31,"time":1000,"sender":3,"text":"A","chatId":7,
                                   "cid":request["cid"] ?? 0,"error":NSNull()]
                if wrapped { return ["message":row,"cid":request["cid"] ?? 0,"chatId":7,"error":NSNull()] }
                return row
            }
            await login(session)
            let room = try XCTUnwrap(session.openDraft(7))
            session.editDraft("A",in:room)
            let attempt = try XCTUnwrap(session.claimDraft(room))
            let result = await session.sendDraft(attempt)
            XCTAssertEqual(result,.cleared)
            XCTAssertNil(session.fixtureDrafts["draft.3.7"])
            XCTAssertEqual(session.messages[7]?.map(\.id),["31"])
        }
    }

    @MainActor func testMismatchedScheduledTimeAndInvalidReplyRemainUnconfirmedOrUnclaimed() async throws {
        let session = MaxSession()
        fixture(session,owner:{ 3 })
        var sends = 0
        session.delayedSendFixture = { body in
            sends += 1
            let request = body?["message"] as? Fields ?? [:]
            let attributes = request["delayedAttributes"] as? Fields ?? [:]
            let time = (attributes["timeToFire"] as? Int ?? 0) + 1
            return ["message":["delayedAttributes":["timeToFire":time] as Fields] as Fields]
        }
        await login(session)
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:room)
        let badReply = try XCTUnwrap(RemoteMessage(["id":-8,"time":1000,"sender":4,"text":"bad"]))
        session.updateDraftOptions(in:room) { $0.reply = badReply }
        XCTAssertNil(session.claimDraft(room))
        XCTAssertEqual(sends,0)
        session.updateDraftOptions(in:room) { $0.reply = nil; $0.planning = true; $0.when = Date().addingTimeInterval(3600) }
        let attempt = try XCTUnwrap(session.claimDraft(room))
        let outcome = await session.sendDraft(attempt)
        XCTAssertEqual(outcome,.ignored)
        XCTAssertEqual(sends,1)
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed)
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"A")
        XCTAssertTrue(session.options(in:room)?.planning == true)
        XCTAssertNil(session.messages[7])
    }

    @MainActor func testMissingReceiptDoesNotClearAndInvalidScheduleDoesNotClaim() async throws {
        let session = MaxSession()
        fixture(session,owner:{ 3 })
        var sends = 0
        session.delayedSendFixture = { _ in sends += 1; return [:] }
        await login(session)
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("A",in:room)
        session.updateDraftOptions(in:room) { $0.planning = true; $0.when = Date(timeIntervalSince1970:0) }
        XCTAssertNil(session.claimDraft(room))
        XCTAssertEqual(sends,0)
        XCTAssertEqual(session.draftLedger.status(in:room),.editing)
        session.updateDraftOptions(in:room) { $0.planning = false }
        let attempt = try XCTUnwrap(session.claimDraft(room))
        let outcome = await session.sendDraft(attempt)
        XCTAssertEqual(outcome,.ignored)
        XCTAssertEqual(sends,1)
        XCTAssertNil(session.claimDraft(room))
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed)
        XCTAssertEqual(session.fixtureDrafts["draft.3.7"],"A")
    }
}
#endif
