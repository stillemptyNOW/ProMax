import XCTest
@testable import ProMax

@MainActor final class MessageActionScopeTests: XCTestCase {
    private typealias Target = MaxSession.MessageAction

    private func login(_ session: MaxSession, owner: Int = 11,
                       action: @escaping (Int, Fields) -> Fields = { _,_ in XCTFail("unexpected transmission"); return [:] }) async throws -> Target {
        session.fixture = { op, payload in
            switch op {
            case 17: return ["token":"synthetic"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":7] as Fields]]
            case 67,178,179: return action(op,payload ?? [:])
            default: throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("code")
        let room = try XCTUnwrap(session.openDraft(7))
        let row = try XCTUnwrap(RemoteMessage(["id":9,"sender":owner,"time":10,"text":"old"]))
        session.messages[7] = [row]
        session.editDraft("preserve",in:room)
        return try XCTUnwrap(Target(row,chat:7,room:room))
    }

    private func rejected(_ run: () async throws -> Void) async {
        do { try await run(); XCTFail("stale action accepted") } catch {}
    }

    func testSwitchAndSameOwnerReconnectRejectOldMenuAndAlert() async throws {
        for nextOwner in [11,22] {
            let session = MaxSession()
            let old = try await login(session)
            session.disconnectFixture()
            let fresh = try await login(session,owner:nextOwner)
            XCTAssertFalse(session.accepts(old))
            XCTAssertTrue(session.accepts(fresh))
            for value in ["late",nil] {
                XCTAssertThrowsError(try session.setOverride(value,for:old) { _,_ in XCTFail("late write") })
            }
            await rejected { try await session.react(old,emoji:"👍") }
            await rejected { try await session.edit(old,text:"late") }
            XCTAssertEqual(session.messages[7]?.first?.text,"old")
            XCTAssertEqual(session.draftLedger.text(in:fresh.room),"preserve")
        }
    }

    func testCurrentRoomAndExactPayload() async throws {
        let session = MaxSession()
        var operations: [Int] = [], writes: [String] = []
        let target = try await login(session) { op, payload in
            operations.append(op)
            XCTAssertEqual(payload["chatId"] as? Int,7)
            XCTAssertEqual(payload["messageId"] as? Int,9)
            if op == 67 { XCTAssertEqual(payload["text"] as? String,"new") }
            return [:]
        }
        for value in ["local",nil] {
            try session.setOverride(value,for:target) { text, key in
                XCTAssertEqual(text,value)
                writes.append(key)
            }
        }
        XCTAssertEqual(writes,["edit.11.7.9","edit.11.7.9"])
        try await session.react(target,emoji:"👍")
        try await session.react(target,emoji:nil)
        try await session.edit(target,text:"new")
        XCTAssertEqual(operations,[178,179,67])
        XCTAssertEqual(session.messages[7]?.first?.text,"new")
        XCTAssertEqual(session.draftLedger.text(in:target.room),"preserve")
    }

    func testInvalidatedAtWireBoundaryAndCancellation() async throws {
        for cancel in [true,false] {
            let session = MaxSession()
            let target = try await login(session)
            session.beforeMessageActionFixture = { [weak session] in
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                else { session?.disconnectFixture() }
            }
            let operation = Task { try await session.react(target,emoji:nil) }
            await rejected { try await operation.value }
            XCTAssertEqual(session.fixtureDrafts["draft.11.7"],"preserve")
        }
    }

    func testStaleAfterDispatchCannotApplyOrRetry() async throws {
        for reaction in [true,false] {
            let session = MaxSession()
            var count = 0
            let target = try await login(session) { [weak session] _,_ in
                count += 1
                session?.disconnectFixture()
                return [:]
            }
            await rejected {
                if reaction { try await session.react(target,emoji:"👍") }
                else { try await session.edit(target,text:"late") }
            }
            XCTAssertEqual(count,1)
            XCTAssertEqual(session.messages[7]?.first?.text,"old")
            XCTAssertEqual(session.fixtureDrafts["draft.11.7"],"preserve")
        }
    }

    func testWrongRoomRemovedMessageAndConflictingReplies() async throws {
        let session = MaxSession()
        var response: Fields = [:]
        let target = try await login(session) { _,_ in response }
        XCTAssertNil(Target(target.message,chat:8,room:target.room))
        for bad: Fields in [["error":false],["messageId":true],["messageId":8],["chatId":8],["itemType":"DELAYED"]] {
            response = bad
            await rejected { try await session.edit(target,text:"bad") }
        }
        XCTAssertEqual(session.messages[7]?.first?.text,"old")
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:142,fields:["chatId":7,"messageIds":[9]]))
        XCTAssertFalse(session.accepts(target))
        XCTAssertThrowsError(try session.setOverride("late",for:target) { _,_ in XCTFail("removed") })
        XCTAssertEqual(session.draftLedger.text(in:target.room),"preserve")
    }
    func testStrictCorrelatedActionEchoDoesNotClaimMalformedSuccess() async throws {
        let session = MaxSession()
        var response: Fields = [:]
        var ops: [Int] = []
        let target = try await login(session) { op,_ in ops.append(op); return response }
        let malformed: [Fields] = [
            ["status":"FAILED"], ["status":"REMOVED"], ["status":"DELAYED"], ["status":true], ["status":NSNull()],
            ["id":8], ["id":true], ["messageId":"09"], ["delayedAttributes":["timeToFire":20]],
            ["message":true], ["message":NSNull()],
            ["message":["id":8]], ["message":["messageId":8]], ["message":["chatId":8]],
            ["message":["error":false]], ["message":["status":"REMOVED"]],
            ["message":["itemType":"DELAYED"]], ["message":["delayedAttributes":["timeToFire":20]]],
            ["message":["message":[:] as Fields]],
            ["message":["id":9,"messageId":8]],
            ["messageId":9,"message":["id":9,"chat":["id":8]]]
        ]
        for bad in malformed {
            response = bad
            await rejected { try await session.react(target,emoji:"👍") }
            await rejected { try await session.react(target,emoji:nil) }
            await rejected { try await session.edit(target,text:"new") }
            XCTAssertEqual(session.messages[7]?.first?.text,"old")
        }
        for bad: Fields in [["sender":12],["sender":true],["text":"different"],
                            ["message":["sender":12]],["message":["text":"different"]]] {
            response = bad
            await rejected { try await session.edit(target,text:"new") }
            XCTAssertEqual(session.messages[7]?.first?.text,"old")
        }
        for bad: Fields in [["reactionInfo":["yourReaction":"❤️"]],
                            ["message":["reactionInfo":["yourReaction":true]]],
                            ["reactionInfo":["error":false]], ["reactionInfo":true]] {
            response = bad
            await rejected { try await session.react(target,emoji:"👍") }
            await rejected { try await session.react(target,emoji:nil) }
        }
        response = ["reactionInfo":["yourReaction":"👍"]]
        try await session.react(target,emoji:"👍")
        await rejected { try await session.react(target,emoji:nil) }
        response = ["reactionInfo":["yourReaction":NSNull()]]
        try await session.react(target,emoji:nil)
        response = ["reactionInfo":["counters":[Any]()]]
        try await session.react(target,emoji:"👍")
        response = ["status":"SENT","messageId":9,"message":["id":"9","chatId":7,"sender":11,"text":"new"]]
        try await session.edit(target,text:"new")
        XCTAssertEqual(session.messages[7]?.first?.text,"new")
        XCTAssertEqual(session.draftLedger.text(in:target.room),"preserve")
        XCTAssertEqual(ops.count,malformed.count*3 + 5 + 4*2 + 5)
    }

}
