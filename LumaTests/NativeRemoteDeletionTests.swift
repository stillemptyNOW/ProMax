import XCTest
@testable import ProMax

final class NativeRemoteDeletionTests: XCTestCase {
    typealias Wire = NativeRemoteDeletionWire
    typealias Ledger = NativeRemoteDeletionLedger

    func testCanonicalIDsAndExactBatchScope() {
        XCTAssertEqual(Wire.notification(["chat":["id":-7],"messageIds":[8,"9"]]),
                       .removed(chat:-7,ids:[8,9]))
        XCTAssertEqual(Wire.notification(["chatId":7,"chat":["id":7],"messageIds":[8]]),
                       .removed(chat:7,ids:[8]))
        for bad: Any in [true,0,-1,8.0,NSNumber(value:8),"08","+8","8.0"," 8",NSNull()] {
            XCTAssertNil(Wire.notification(["chatId":7,"messageIds":[8,bad]]),"bad id type: \(type(of:bad))")
        }
        for bad: Any in [true,0,7.0,"7",NSNull()] {
            XCTAssertNil(Wire.notification(["chatId":bad,"chat":["id":7],"messageIds":[8]]))
        }
        XCTAssertNil(Wire.notification(["chatId":7,"chat":["id":9],"messageIds":[8]]))
        XCTAssertNil(Wire.notification(["chatId":7,"chat":["id":7,"error":"x"],"messageIds":[8]]))
        XCTAssertNil(Wire.notification(["chatId":7,"error":false,"messageIds":[8]]))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":[8,"8"]]))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":[Int]()]))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":[8],"itemType":"DELAYED"]))
        XCTAssertEqual(Wire.notification(["chatId":7,"error":NSNull(),"messageIds":[8],"itemType":"REGULAR"]),
                       .removed(chat:7,ids:[8]))
    }

    func testRemovedMessageRequiresTrustedShapeAndIsNeverASendTombstone() {
        let row: Fields = ["id":"8","status":"REMOVED"]
        XCTAssertEqual(Wire.removedMessage(["chatId":-7,"message":row]),
                       .removed(chat:-7,ids:[8]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":["id":8,"status":"REMOVED","chatId":9] as Fields]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":["id":true,"status":"REMOVED"] as Fields]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":["id":8,"status":"removED"] as Fields]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":["id":8,"status":"REMOVED","error":0] as Fields]))
        XCTAssertNil(Wire.removedRow(["id":8,"status":"REMOVED","itemType":"DELAYED"],chat:7,source:.history))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"itemType":"DELAYED","message":row]))
        XCTAssertNil(Wire.removedRow(row,chat:7,source:.sendResponse))
        XCTAssertEqual(Wire.removedRow(row,chat:7,source:.history),8)
        XCTAssertEqual(Wire.removedRow(row,chat:7,source:.snapshot),8)
        XCTAssertEqual(Wire.removedRow(row,chat:7,source:.search),8)
        XCTAssertNil(RemoteMessage(["id":8,"status":"REMOVED","sender":1,"time":100,"text":"not a row"]))
        let reply = RemoteMessage(["id":9,"sender":1,"time":100,"text":"surviving reply",
          "link":["type":"REPLY","message":["id":8,"status":"REMOVED","text":"old copy","sender":2] as Fields] as Fields])
        XCTAssertEqual(reply?.text,"surviving reply")
        XCTAssertEqual(reply?.quote,"Сообщение недоступно")
        XCTAssertNil(reply?.quoteSender)
    }

    func testDelayedAttributesCannotEnterRegularRemovalScope() {
        let attrs: Fields = ["timeToFire":9999]
        let row: Fields = ["id":8,"status":"REMOVED"]
        XCTAssertFalse(Wire.matchesRegular(["delayedAttributes":attrs],chat:7))
        XCTAssertFalse(Wire.matchesRegular(["delayedAttributes":false],chat:7))
        XCTAssertTrue(Wire.matchesRegular(["delayedAttributes":NSNull()],chat:7))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":[8],"delayedAttributes":attrs]))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":Array(1...4097),"delayedAttributes":attrs]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":row,"delayedAttributes":attrs]))
        XCTAssertNil(Wire.removedMessage(["chatId":7,"message":["id":8,"status":"REMOVED","delayedAttributes":attrs] as Fields]))
        XCTAssertNil(Wire.removedRow(["id":8,"status":"REMOVED","delayedAttributes":attrs],chat:7,source:.history))
        XCTAssertEqual(Wire.notification(["chatId":7,"messageIds":[8],"delayedAttributes":NSNull()]),.removed(chat:7,ids:[8]))
    }

    func testOversizedBatchIsNotPartiallyApplied() {
        let ids = Array(1...4097)
        XCTAssertEqual(Wire.notification(["chatId":7,"messageIds":ids]),.oversized(chat:7))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":ids+[1]]))
        XCTAssertNil(Wire.notification(["chatId":7,"messageIds":ids,"error":"bad"]))
    }

    func testScopeAndSameOwnerReconnectNeverResurrect() throws {
        var l = Ledger()
        l.bind(owner:1,generation:1)
        let a = try XCTUnwrap(l.scope(owner:1,generation:1,chat:-7))
        let b = try XCTUnwrap(l.scope(owner:1,generation:1,chat:8))
        XCTAssertTrue(l.observe(a,ids:[11]))
        XCTAssertFalse(l.visible(a,id:11))
        XCTAssertFalse(l.visible(a,id:nil))
        XCTAssertTrue(l.visible(a,id:12))
        XCTAssertTrue(l.visible(b,id:11))
        let revision = l.revision
        XCTAssertTrue(l.observe(a,ids:[11]))
        XCTAssertEqual(l.revision,revision)
        l.disconnect(generation:1)
        XCTAssertFalse(l.observe(a,ids:[12]))
        l.bind(owner:1,generation:2)
        let resumed = try XCTUnwrap(l.scope(owner:1,generation:2,chat:-7))
        XCTAssertFalse(l.visible(resumed,id:11))
        XCTAssertTrue(l.visible(resumed,id:12))
        l.bind(owner:2,generation:1)
        XCTAssertEqual(l.scope(owner:1,generation:2,chat:-7),resumed)
        l.bind(owner:2,generation:3)
        let replaced = try XCTUnwrap(l.scope(owner:2,generation:3,chat:-7))
        XCTAssertTrue(l.visible(replaced,id:11))
        XCTAssertFalse(l.observe(a,ids:[11]))
        l.forget()
        XCTAssertFalse(l.visible(replaced,id:11))
    }

    func testCapacityQuarantinesOnlyAffectedChatAndNeverEvictsKnownIDs() throws {
        var l = Ledger(capacity:2)
        l.bind(owner:1,generation:1)
        let a = try XCTUnwrap(l.scope(owner:1,generation:1,chat:7))
        let b = try XCTUnwrap(l.scope(owner:1,generation:1,chat:8))
        let c = try XCTUnwrap(l.scope(owner:1,generation:1,chat:9))
        XCTAssertTrue(l.observe(a,ids:[1,2]))
        XCTAssertTrue(l.observe(b,ids:[3]))
        XCTAssertTrue(l.isQuarantined(b))
        XCTAssertFalse(l.visible(b,id:99))
        XCTAssertFalse(l.visible(a,id:1))
        XCTAssertTrue(l.visible(a,id:3))
        XCTAssertTrue(l.visible(c,id:3))
        l.disconnect(generation:1); l.bind(owner:1,generation:2)
        let resumed = try XCTUnwrap(l.scope(owner:1,generation:2,chat:8))
        XCTAssertTrue(l.isQuarantined(resumed))
    }
}

#if DEBUG
@MainActor private final class DeletionPreflightGate {
    let entered = XCTestExpectation(description:"synthetic op64 queued before wire")
    private var held: CheckedContinuation<Void,Never>?
    private(set) var entries = 0

    func wait() async {
        entries += 1
        guard entries == 1 else { return }
        await withCheckedContinuation { continuation in
            held = continuation
            entered.fulfill()
        }
    }

    func release() { let continuation = held; held = nil; continuation?.resume() }
}

final class NativeRemoteDeletionSessionTests: XCTestCase {
    private func row(_ id: Int, sender: Int = 2, time: Int? = nil, text: String? = nil) -> Fields {
        ["id":id,"sender":sender,"time":time ?? (1000+id),"text":text ?? "synthetic \(id)"]
    }

    private func removed(_ id: Int) -> Fields { ["id":id,"status":"REMOVED"] }

    @MainActor private func event(_ session: MaxSession, _ opcode: Int, _ fields: Fields, cmd: Int = 0) {
        session.receiveFixture(MaxFrame(cmd:cmd,sequence:0,opcode:opcode,fields:fields))
    }

    @MainActor private func login(_ session: MaxSession) async {
        await session.authenticate("+0 000 000 00 00")
        XCTAssertEqual(session.stage,.code)
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
    }

    @MainActor private func configure(_ session: MaxSession, owner: @escaping () -> Int = { 1 },
                                     chats: @escaping () -> [Fields],
                                     extra: @escaping (Int, Fields?) throws -> Fields = { _,_ in throw WireError.malformed }) {
        session.fixture = { op, body in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":owner()]],"contacts":[Fields](),"chats":chats()]
            default: return try extra(op,body)
            }
        }
    }

    @MainActor private func ids(_ session: MaxSession, _ chat: Int) -> [String] {
        session.messages[chat]?.map(\.id) ?? []
    }

    @MainActor func testNotificationRemovesOnlyExactChatAndStaleRowsAndPreviewCannotReturn() async throws {
        let session = MaxSession(), first = row(2,sender:1), last = row(3)
        configure(session,chats:{ [["id":-7,"lastMessage":last],["id":8,"lastMessage":last]] },extra:{ op,_ in
            guard op == 49 else { throw WireError.malformed }
            return ["messages":[first,last]]
        })
        await login(session)
        await session.history(-7); await session.history(8)
        XCTAssertEqual(ids(session,-7),["2","3"])
        event(session,142,["chat":["id":-7],"messageIds":[3]])
        XCTAssertEqual(ids(session,-7),["2"])
        XCTAssertEqual(session.chats[-7]?.preview,"synthetic 2")
        XCTAssertEqual(session.chats[-7]?.previewMessageID,2)
        XCTAssertEqual(ids(session,8),["2","3"])
        event(session,128,["chatId":-7,"message":last])
        event(session,135,["chat":["id":-7,"lastMessage":last] as Fields])
        await session.history(-7)
        XCTAssertEqual(ids(session,-7),["2"])
        XCTAssertEqual(session.chats[-7]?.preview,"synthetic 2")
        event(session,128,["chatId":-7,"message":removed(2)])
        XCTAssertTrue(ids(session,-7).isEmpty)
        XCTAssertEqual(session.chats[-7]?.preview,"")
    }

    @MainActor func testMalformedUnknownAndNonNotificationDoNotDeleteKnownContent() async throws {
        let session = MaxSession(), original = row(2)
        configure(session,chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            guard op == 49 else { throw WireError.malformed }; return ["messages":[original]]
        })
        event(session,142,["chatId":7,"messageIds":[2]])
        await login(session)
        await session.history(7)
        event(session,142,["chatId":7,"messageIds":[2]],cmd:1)
        event(session,142,["chatId":7,"chat":["id":8],"messageIds":[2]])
        event(session,142,["chatId":7,"messageIds":[2,true]])
        event(session,142,["chatId":7,"messageIds":[2],"itemType":"DELAYED"])
        event(session,128,["chatId":7,"message":["id":2,"status":"REMOVED","chatId":8] as Fields])
        event(session,142,["chatId":99,"messageIds":[2]])
        event(session,128,["chatId":99,"message":removed(3)])
        XCTAssertNil(session.chats[99])
        XCTAssertEqual(ids(session,7),["2"])
        event(session,128,["chatId":99,"message":original])
        XCTAssertEqual(ids(session,99),["2"])
    }

    @MainActor func testDeletionDuringHistoryAndRemovedSnapshotDoNotResurrect() async throws {
        let session = MaxSession(), first = row(2), last = row(3)
        var requests = 0
        configure(session,chats:{ [["id":7,"lastMessage":last],["id":8,"lastMessage":self.removed(3)]] },extra:{ [weak session] op,body in
            guard op == 49 else { throw WireError.malformed }
            requests += 1
            if let session, body?["chatId"] as? Int == 7 {
                self.event(session,142,["chatId":7,"messageIds":[3]])
            }
            return ["messages":[first,last,self.removed(2)]]
        })
        await login(session)
        await session.history(7); await session.history(8)
        XCTAssertEqual(requests,2)
        XCTAssertTrue(ids(session,7).isEmpty)
        XCTAssertTrue(ids(session,8).isEmpty)
        XCTAssertEqual(session.chats[7]?.preview,"")
        XCTAssertEqual(session.chats[8]?.preview,"")
    }

    @MainActor func testRenderedCachedResultsAndReplyCopiesAreRedactedWithoutDeletingSurvivors() async throws {
        let session = MaxSession()
        var original = row(2)
        original["elements"] = [["type":"LINK","url":"https://example.test/fixture-only"] as Fields]
        original["link"] = ["type":"REPLY","message":["id":1,"sender":3,"text":"fixture nested copy"] as Fields] as Fields
        var reply = row(3)
        reply["link"] = ["type":"REPLY","chatId":7,"messageId":2,"message":["id":2,"sender":2,"text":"original body"] as Fields] as Fields
        var unknownReply = row(4)
        unknownReply["link"] = ["type":"REPLY","message":["sender":2,"text":"unknown quoted body"] as Fields] as Fields
        var independent = row(5)
        independent["link"] = ["type":"FORWARD","message":["sender":2,"text":"independent forwarded body"] as Fields] as Fields
        var unrelatedReply = row(6)
        unrelatedReply["link"] = ["type":"REPLY","chatId":7,"messageId":5,
                                  "message":["id":5,"sender":2,"text":"other target"] as Fields] as Fields
        var otherChatReply = row(7)
        otherChatReply["link"] = ["type":"REPLY","chatId":8,"messageId":2,
                                  "message":["id":2,"sender":2,"text":"other chat target"] as Fields] as Fields
        configure(session,chats:{ [["id":7,"lastMessage":otherChatReply],["id":8]] },extra:{ op,_ in
            let rows = [original,reply,unknownReply,independent,unrelatedReply,otherChatReply]
            switch op {
            case 49: return ["messages":rows]
            case 73: return ["result":rows.map { ["chatId":7,"message":$0] as Fields }]
            default: throw WireError.malformed
            }
        })
        await login(session)
        await session.history(7)
        let room = try XCTUnwrap(session.openDraft(7)), target = try XCTUnwrap(session.messages[7]?.first)
        session.editDraft("keep this draft",in:room)
        session.updateDraftOptions(in:room) { $0.reply = target }
        XCTAssertEqual(session.options(in:room)?.reply?.spans.count,1)
        XCTAssertEqual(session.options(in:room)?.reply?.quote,"fixture nested copy")
        let cached = try await session.searchMessages("synthetic",in:7)
        let delayed = try await session.delayed(7)
        let scope = try XCTUnwrap(session.remoteMessageScope(7))
        event(session,142,["chatId":7,"messageIds":[2]])
        XCTAssertEqual(ids(session,7),["3","4","5","6","7"])
        XCTAssertEqual(session.options(in:room)?.reply?.id,"2")
        XCTAssertEqual(session.options(in:room)?.reply?.text,"Сообщение недоступно")
        XCTAssertEqual(session.options(in:room)?.reply?.isDeletedReplyPlaceholder,true)
        XCTAssertTrue(session.options(in:room)?.reply?.spans.isEmpty == true)
        XCTAssertNil(session.options(in:room)?.reply?.quote)
        XCTAssertNil(session.options(in:room)?.reply?.quoteSender)
        XCTAssertEqual(session.draftLedger.text(in:room),"keep this draft")
        // Deletion while editing (before any claim) must not send plain text.
        XCTAssertNil(session.claimDraft(room))
        XCTAssertEqual(session.draftLedger.status(in:room),.editing)
        XCTAssertEqual(session.messages[7]?.first?.quote,"Сообщение недоступно")
        XCTAssertNil(session.messages[7]?.first?.quoteSender)
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "4" })?.quote,"Сообщение недоступно")
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "5" })?.quote,"independent forwarded body")
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "6" })?.quote,"other target")
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "7" })?.quote,"other chat target")
        for prior in [cached,delayed] {
            let visible = session.visibleRemoteMessages(prior,in:scope)
            XCTAssertEqual(visible.map(\.id),["3","4","5","6","7"])
            XCTAssertEqual(visible.first?.quote,"Сообщение недоступно")
            XCTAssertEqual(visible.first(where:{ $0.id == "7" })?.quote,"other chat target")
        }
        let refreshed = try await session.searchMessages("synthetic",in:7)
        XCTAssertEqual(refreshed.map(\.id),["3","4","5","6","7"])
        event(session,142,["chatId":8,"messageIds":[2]])
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "7" })?.quote,"Сообщение недоступно")
        XCTAssertEqual(session.messages[7]?.first(where:{ $0.id == "6" })?.quote,"other target")
        XCTAssertEqual(session.visibleRemoteMessages(cached,in:scope).last?.quote,"Сообщение недоступно")
    }

    @MainActor func testReconnectRetainsSameOwnerTombstonesAndLogoutClearsAccountScope() async throws {
        let session = MaxSession(), original = row(2)
        var owner = 1
        configure(session,owner:{ owner },chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            guard op == 49 else { throw WireError.malformed }; return ["messages":[original]]
        })
        await login(session); await session.history(7)
        let captured = try XCTUnwrap(session.remoteMessageScope(7))
        let cached = session.messages[7] ?? []
        event(session,142,["chatId":7,"messageIds":[2]])
        session.disconnectFixture()
        event(session,142,["chatId":7,"messageIds":[3]])
        await login(session); await session.history(7)
        XCTAssertTrue(ids(session,7).isEmpty)
        XCTAssertEqual(session.chats[7]?.preview,"")
        XCTAssertTrue(session.visibleRemoteMessages(cached,in:captured).isEmpty)
        event(session,128,["chatId":7,"message":row(3)])
        XCTAssertEqual(ids(session,7),["3"])
        session.clear()
        XCTAssertEqual(session.stage,.initial)
        owner = 2
        await login(session); await session.history(7)
        XCTAssertEqual(ids(session,7),["2"])
        XCTAssertTrue(session.visibleRemoteMessages(cached,in:captured).isEmpty)
    }

    @MainActor func testSearchRemovalAndUntrustedSendResponseAreDifferentSources() async throws {
        let session = MaxSession(), original = row(2,sender:1)
        var searchRemoves = false
        configure(session,chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            switch op {
            case 49: return ["messages":[original]]
            case 64: return ["message":["id":2,"sender":1,"time":1002,"text":"synthetic","status":"REMOVED"] as Fields]
            case 73: return ["result":searchRemoves ? [["message":self.removed(2)] as Fields] : [["message":original] as Fields]]
            default: throw WireError.malformed
            }
        })
        await login(session); await session.history(7)
        let accepted = await session.send("synthetic fixture only",to:7)
        XCTAssertFalse(accepted)
        XCTAssertEqual(ids(session,7),["2"])
        searchRemoves = true
        let hit = try await session.searchMessages("synthetic",in:7)
        XCTAssertTrue(hit.isEmpty)
        XCTAssertTrue(ids(session,7).isEmpty)
    }

    @MainActor func testUnknownPreviewAndOversizedKnownChatFailClosedWithoutTouchingOtherChat() async throws {
        let session = MaxSession(), first = row(2)
        let noID: Fields = ["text":"unidentified possible copy","time":2000]
        configure(session,chats:{ [["id":7,"lastMessage":noID],["id":8,"lastMessage":first]] },extra:{ op,_ in
            guard op == 49 else { throw WireError.malformed }
            return ["messages":[first]]
        })
        await login(session)
        XCTAssertEqual(session.chats[7]?.preview,"unidentified possible copy")
        event(session,142,["chatId":7,"messageIds":[2]])
        XCTAssertEqual(session.chats[7]?.preview,"")
        event(session,135,["chat":["id":7,"lastMessage":noID] as Fields])
        XCTAssertEqual(session.chats[7]?.preview,"")
        await session.history(8)
        event(session,142,["chatId":99,"messageIds":Array(1...4097)])
        XCTAssertNil(session.chats[99])
        event(session,128,["chatId":7,"message":row(5000)])
        XCTAssertEqual(ids(session,7),["5000"])
        event(session,142,["chatId":7,"messageIds":Array(1...4097)])
        XCTAssertTrue(ids(session,7).isEmpty)
        event(session,128,["chatId":7,"message":row(6000)])
        XCTAssertTrue(ids(session,7).isEmpty)
        XCTAssertEqual(session.chats[7]?.preview,"")
        XCTAssertEqual(ids(session,8),["2"])
        XCTAssertNil(session.chats[99])
    }

    @MainActor func testDeletedReplyQueuedBeforeWireIsNotTransmittedOrUncertain() async throws {
        let session = MaxSession(), gate = DeletionPreflightGate(), original = row(2)
        var sends = 0
        configure(session,chats:{ [["id":7,"lastMessage":original],["id":8,"lastMessage":original]] },extra:{ op,body in
            switch op {
            case 49: return ["messages":[original]]
            case 64:
                sends += 1
                let request = body?["message"] as? Fields ?? [:]
                return ["message":["id":30+sends,"time":2000+sends,"sender":1,"text":request["text"] ?? "fixture"] as Fields]
            default: throw WireError.malformed
            }
        })
        await login(session); await session.history(7); await session.history(8)
        let room = try XCTUnwrap(session.openDraft(7)), target = try XCTUnwrap(session.messages[7]?.first)
        session.editDraft("keep this unsent draft",in:room)
        session.updateDraftOptions(in:room) { $0.reply = target }
        let submission = try XCTUnwrap(session.claimDraft(room))
        session.beforeSendFixture = gate.wait
        let queued = Task { await session.sendDraft(submission) }
        defer { gate.release(); session.beforeSendFixture = nil }
        await fulfillment(of:[gate.entered],timeout:2)
        let duplicate = await session.sendDraft(submission)
        XCTAssertEqual(duplicate,.ignored)
        XCTAssertEqual(gate.entries,1)
        XCTAssertEqual(sends,0)
        event(session,142,["chatId":7,"messageIds":[2]])
        XCTAssertEqual(session.options(in:room)?.reply?.id,"2")
        XCTAssertEqual(session.options(in:room)?.reply?.text,"Сообщение недоступно")
        XCTAssertEqual(session.options(in:room)?.reply?.isDeletedReplyPlaceholder,true)
        XCTAssertTrue(session.options(in:room)?.reply?.spans.isEmpty == true)
        gate.release()
        let outcome = await queued.value
        XCTAssertEqual(outcome,.ignored)
        XCTAssertEqual(sends,0)
        XCTAssertEqual(session.draftLedger.status(in:room),.editing)
        XCTAssertNil(session.draftLedger.unresolved(room))
        XCTAssertEqual(session.draftLedger.text(in:room),"keep this unsent draft")
        XCTAssertEqual(session.fixtureDrafts["draft.1.7"],"keep this unsent draft")
        XCTAssertNil(session.claimDraft(room))
        session.beforeSendFixture = nil

        // Stale menu callback after deletion: redact the old body, keep the
        // invalid target visible as unavailable, do not silently send plain.
        session.updateDraftOptions(in:room) { $0.reply = target }
        XCTAssertEqual(session.options(in:room)?.reply?.text,"Сообщение недоступно")
        XCTAssertNil(session.claimDraft(room))
        let direct = await session.send("not sent",to:7,reply:target)
        XCTAssertFalse(direct)
        XCTAssertEqual(sends,0)
        let otherTarget = try XCTUnwrap(session.messages[8]?.first)
        let other = await session.send("unrelated same ID",to:8,reply:otherTarget)
        XCTAssertTrue(other)
        XCTAssertEqual(sends,1)

        session.updateDraftOptions(in:room) { $0.reply = nil }
        let explicitPlain = try XCTUnwrap(session.claimDraft(room))
        let accepted = await session.sendDraft(explicitPlain)
        XCTAssertEqual(accepted,.cleared)
        XCTAssertEqual(sends,2)
        XCTAssertNil(session.fixtureDrafts["draft.1.7"])
    }

    @MainActor func testQueuedDirectReplyCannotCrossAnAccountReplacementBeforeWire() async throws {
        let session = MaxSession(), gate = DeletionPreflightGate(), original = row(2)
        var owner = 1, sends = 0
        configure(session,owner:{owner},chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            switch op {
            case 49: return ["messages":[original]]
            case 64: sends += 1; return ["message":["id":30,"time":2000,"sender":owner,"text":"fixture"] as Fields]
            default: throw WireError.malformed
            }
        })
        await login(session); await session.history(7)
        let target = try XCTUnwrap(session.messages[7]?.first)
        session.beforeSendFixture = gate.wait
        let queued = Task { await session.send("owner one only",to:7,reply:target) }
        defer { gate.release(); session.beforeSendFixture = nil }
        await fulfillment(of:[gate.entered],timeout:2)
        session.disconnectFixture()
        owner = 2
        await login(session)
        gate.release()
        let outcome = await queued.value
        XCTAssertFalse(outcome)
        XCTAssertEqual(sends,0)
        XCTAssertTrue(session.messages[7]?.isEmpty ?? true)
        XCTAssertEqual(session.account,2)
    }

    @MainActor func testDeletedReplyAfterWireStartsPreservesUncertainDraft() async throws {
        let session = MaxSession(), original = row(2)
        var sends = 0
        configure(session,chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            guard op == 49 else { throw WireError.malformed }
            return ["messages":[original]]
        })
        await login(session); await session.history(7)
        let room = try XCTUnwrap(session.openDraft(7)), target = try XCTUnwrap(session.messages[7]?.first)
        session.editDraft("possibly sent",in:room)
        session.updateDraftOptions(in:room) { $0.reply = target }
        session.delayedSendFixture = { [weak session] _ in
            sends += 1
            if let session { self.event(session,142,["chatId":7,"messageIds":[2]]) }
            throw WireError.disconnected
        }
        let submission = try XCTUnwrap(session.claimDraft(room))
        let outcome = await session.sendDraft(submission)
        XCTAssertEqual(outcome,.ignored)
        XCTAssertEqual(sends,1)
        XCTAssertEqual(session.options(in:room)?.reply?.id,"2")
        XCTAssertEqual(session.options(in:room)?.reply?.text,"Сообщение недоступно")
        XCTAssertEqual(session.options(in:room)?.reply?.isDeletedReplyPlaceholder,true)
        XCTAssertTrue(session.options(in:room)?.reply?.spans.isEmpty == true)
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed)
        XCTAssertEqual(session.draftLedger.unresolved(room),submission.attempt)
        XCTAssertNil(session.claimDraft(room))
        XCTAssertEqual(session.fixtureDrafts["draft.1.7"],"possibly sent")
    }

    @MainActor func testNonRegularHistoryAndSearchWrappersCannotCreateRegularTombstones() async throws {
        let session = MaxSession(), original = row(2), survivor = row(3)
        var history: Fields = ["messages":[original,survivor]]
        var search: Fields = ["result":[original,survivor]]
        configure(session,chats:{ [["id":7,"lastMessage":survivor]] },extra:{ op,_ in
            switch op { case 49: return history
            case 73: return search
            default: throw WireError.malformed }
        })
        await login(session); await session.history(7)
        XCTAssertEqual(ids(session,7),["2","3"])
        for bad: Any in ["DELAYED","unknown",true,NSNull()] {
            history = ["itemType":bad,"messages":[removed(2),removed(3)]]
            await session.history(7)
            XCTAssertEqual(ids(session,7),["2","3"])
            search = ["itemType":bad,"result":[["message":removed(2)] as Fields]]
            do {
                _ = try await session.searchMessages("synthetic",in:7)
                XCTFail("explicit nonregular search response accepted")
            } catch WireError.malformed {}
            XCTAssertEqual(ids(session,7),["2","3"])
            search = ["result":[["itemType":bad,"message":removed(3)] as Fields,
                                ["itemType":"REGULAR","message":original] as Fields]]
            let hits = try await session.searchMessages("synthetic",in:7)
            XCTAssertEqual(hits.map(\.id),["2"])
            XCTAssertEqual(ids(session,7),["2","3"])
        }
        // A nonregular nested row is not a regular history survivor either.
        history = ["itemType":"REGULAR","messages":[["id":2,"status":"REMOVED","itemType":"DELAYED"] as Fields,
                    ["id":99,"sender":2,"time":1999,"text":"not regular","itemType":"DELAYED"] as Fields]]
        await session.history(7)
        XCTAssertEqual(ids(session,7),["2","3"])
        XCTAssertEqual(session.chats[7]?.preview,"synthetic 3")
        // A genuine regular correlated result is still accepted, not a bypass.
        search = ["itemType":"REGULAR","result":[["itemType":"REGULAR","message":removed(2)] as Fields]]
        let removedHits = try await session.searchMessages("synthetic",in:7)
        XCTAssertTrue(removedHits.isEmpty)
        XCTAssertEqual(ids(session,7),["3"])
    }

    @MainActor func testFilteredHistoryPageStillAdvancesRawCursor() async throws {
        let session = MaxSession()
        let rows = (1...50).map { row($0,time:1000+$0) }
        var requests = 0
        configure(session,chats:{ [["id":7]] },extra:{ op,body in
            guard op == 49 else { throw WireError.malformed }
            requests += 1
            if requests == 1 { return ["messages":rows] }
            XCTAssertEqual(body?["from"] as? Int,1001)
            return ["messages":[self.row(51,time:999)]]
        })
        await login(session)
        event(session,142,["chatId":7,"messageIds":Array(1...50)])
        await session.history(7)
        XCTAssertTrue(ids(session,7).isEmpty)
        XCTAssertFalse(session.exhausted.contains(7))
        await session.history(7,older:true)
        XCTAssertEqual(ids(session,7),["51"])
    }

    @MainActor func testConflictingReplyChatNeverRetainsCopyAndKnownCrossChatScrubPreservesDraftIntent() async throws {
        let session=MaxSession()
        let original=row(8)
        func quoted(_ id:Int,kind:String="REPLY",outer:Any?,inner:Any?,target:Int=8)->Fields {
            var item=row(id)
            var copy:Fields=["id":target,"sender":2,"text":"synthetic copied quote"]
            if let inner { copy["chatId"]=inner }
            var link:Fields=["type":kind,"messageId":target,"message":copy]
            if let outer { link["chatId"]=outer }
            item["link"]=link
            return item
        }
        let conflicting=quoted(9,outer:7,inner:8), valid=quoted(10,outer:7,inner:7)
        let unrelated=quoted(11,outer:8,inner:8), unknown=quoted(12,outer:77,inner:77)
        let independent=quoted(13,kind:"FORWARD",outer:7,inner:8), malformed=quoted(14,outer:7,inner:true)
        let hits=[conflicting,valid,unrelated,unknown,independent,malformed]
        var sends=0
        configure(session,chats:{ [["id":7],["id":8],["id":99]] },extra:{ op,body in
            if op==49 { return ["messages":body?["chatId"] as? Int == 99 ? hits : [original]] }
            if op==73 { return ["result":hits.map { ["message":$0] as Fields }] }
            if op==64 {
                sends += 1
                let payload=body?["message"] as? Fields
                let link=payload?["link"] as? Fields
                XCTAssertEqual(link?["chatId"] as? Int,99)
                XCTAssertEqual(link?["messageId"] as? Int,10)
                XCTAssertNil(link?["message"])
                return ["message":["id":20,"sender":1,"time":2000,"text":"keep draft"] as Fields]
            }
            throw WireError.malformed
        })
        await login(session)
        await session.history(7); await session.history(99)
        let scope=try XCTUnwrap(session.remoteMessageScope(99))
        let cached=try await session.searchMessages("synthetic",in:99)
        XCTAssertEqual(cached.first(where:{ $0.id == "9" })?.quote,"Сообщение недоступно")
        XCTAssertNil(cached.first(where:{ $0.id == "14" })?.quoteSender)
        let room=try XCTUnwrap(session.openDraft(99))
        let selected=try XCTUnwrap(cached.first(where:{ $0.id == "10" }))
        XCTAssertEqual(selected.quote,"synthetic copied quote")
        session.editDraft("keep draft",in:room)
        session.updateDraftOptions(in:room){ $0.reply=selected }
        var stale=selected
        stale.quote="stale synthetic quote"; stale.quoteSender=9
        session.updateDraftOptions(in:room){ $0.reply=stale }
        XCTAssertEqual(session.options(in:room)?.reply?.quote,selected.quote)
        XCTAssertEqual(session.options(in:room)?.reply?.quoteSender,selected.quoteSender)
        let attempt=try XCTUnwrap(session.claimDraft(room))
        event(session,142,["chatId":7,"messageIds":[8]])
        let visible=session.visibleRemoteMessages(cached,in:scope)
        for id in ["9","10","14"] {
            XCTAssertEqual(visible.first(where:{ $0.id == id })?.quote,"Сообщение недоступно")
            XCTAssertNil(visible.first(where:{ $0.id == id })?.quoteSender)
            XCTAssertEqual(session.messages[99]?.first(where:{ $0.id == id })?.quote,"Сообщение недоступно")
        }
        for id in ["11","12","13"] {
            XCTAssertEqual(visible.first(where:{ $0.id == id })?.quote,"synthetic copied quote")
        }
        XCTAssertEqual(session.options(in:room)?.reply?.id,"10")
        XCTAssertFalse(session.options(in:room)?.reply?.isDeletedReplyPlaceholder ?? true)
        XCTAssertEqual(session.options(in:room)?.reply?.quote,"Сообщение недоступно")
        XCTAssertEqual(session.draftLedger.text(in:room),"keep draft")
        // Scrubbing a display-only quote after claim must not advance the
        // user's draft version or silently turn the reply into a plain send.
        let sent=await session.sendDraft(attempt)
        XCTAssertEqual(sent,.cleared)
        XCTAssertEqual(sends,1)
        session.updateDraftOptions(in:room){ $0.reply=selected }
        XCTAssertEqual(session.options(in:room)?.reply?.quote,"Сообщение недоступно")
        event(session,142,["chatId":8,"messageIds":[8]])
        XCTAssertEqual(session.messages[99]?.first(where:{ $0.id == "11" })?.quote,"Сообщение недоступно")
        XCTAssertEqual(session.messages[99]?.first(where:{ $0.id == "13" })?.quote,"synthetic copied quote")
    }

    @MainActor func testDelayedWireCannotDeleteOrReplaceRegularHistoryAndPreview() async throws {
        let session=MaxSession(), original=row(20)
        let attrs: Fields=["timeToFire":9999]
        var scheduled=row(21,text:"synthetic delayed preview")
        scheduled["time"]=50000
        scheduled["delayedAttributes"]=attrs
        let delayedRemoval:Fields=["id":20,"status":"REMOVED","delayedAttributes":attrs]
        configure(session,chats:{ [["id":7,"lastMessage":original]] },extra:{ op,_ in
            switch op {
            case 49: return ["messages":[original,scheduled,delayedRemoval]]
            case 73: return ["result":[["message":original],["message":scheduled],["message":delayedRemoval],
                ["message":self.removed(20),"delayedAttributes":attrs]] as [Fields]]
            default: throw WireError.malformed
            }
        })
        await login(session);await session.history(7)
        XCTAssertEqual(ids(session,7),["20"])
        event(session,142,["chatId":7,"messageIds":[20],"delayedAttributes":attrs])
        event(session,128,["chatId":7,"message":delayedRemoval])
        event(session,128,["chatId":7,"message":removed(20),"delayedAttributes":attrs])
        event(session,128,["chatId":7,"message":scheduled])
        event(session,135,["chatId":7,"chat":["id":7,"lastMessage":delayedRemoval] as Fields])
        event(session,135,["chatId":7,"chat":["id":7,"lastMessage":scheduled] as Fields])
        // The authoritative op135 wrapper itself must be regular before its
        // nested chat is handed off to the ordinary snapshot reducer.
        event(session,135,["chatId":7,"delayedAttributes":attrs,"chat":["id":7,"lastMessage":removed(20)] as Fields])
        event(session,135,["chatId":7,"itemType":"DELAYED","chat":["id":7,"lastMessage":removed(20)] as Fields])
        let unverifiedPreview=row(22,time:60000,text:"synthetic delayed wrapper preview")
        event(session,135,["chatId":7,"delayedAttributes":attrs,"chat":["id":7,"lastMessage":unverifiedPreview] as Fields])
        XCTAssertEqual(ids(session,7),["20"])
        XCTAssertEqual(session.chats[7]?.preview,original["text"] as? String)
        XCTAssertEqual(session.chats[7]?.previewMessageID,20)
        let hits=try await session.searchMessages("synthetic",in:7)
        XCTAssertEqual(hits.map(\.id),["20"])
        XCTAssertEqual(ids(session,7),["20"])
        event(session,135,["chatId":7,"itemType":"REGULAR","chat":["id":7,"lastMessage":removed(20)] as Fields])
        XCTAssertTrue(ids(session,7).isEmpty)
    }


    @MainActor func testDelayedInitialSyncEnvelopeCannotInstallRegularRemovalOrPreview() async throws {
        let session=MaxSession(),original=row(20)
        let attrs:Fields=["timeToFire":9999]
        session.fixture={ op,_ in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19: return ["profile":["contact":["id":1]],"contacts":[Fields](),"delayedAttributes":attrs,
                "chats":[["id":7,"title":"Known chat","lastMessage":self.removed(20)],
                         ["id":8,"title":"Other chat","lastMessage":self.row(21,text:"synthetic delayed envelope preview")]] as [Fields]]
            case 49: return ["messages":[original]]
            default: throw WireError.malformed
            }
        }
        await login(session)
        XCTAssertEqual(session.chats[7]?.title,"Known chat")
        XCTAssertEqual(session.chats[8]?.preview,"")
        await session.history(7)
        XCTAssertEqual(ids(session,7),["20"])
        XCTAssertEqual(session.chats[7]?.preview,original["text"] as? String)
    }

}
#endif
