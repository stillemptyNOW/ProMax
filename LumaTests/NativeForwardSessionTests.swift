import XCTest
@testable import ProMax

@MainActor final class NativeForwardSessionTests: XCTestCase {
    private var sent = [Int]()
    private func prepare(_ session: MaxSession, owner: Int = 1) async throws -> MaxSession.ForwardPicker {
        func chat(_ id: Int) -> Fields {
            ["id":id,"title":"Synthetic \(id)","type":"DIALOG",
             "participants":[String(owner):0,String(id+100):0] as Fields]
        }
        session.fixture = { op,body in
            switch op {
            case 17: return ["token":"synthetic"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":(10...70).map(chat)]
            case 49: return ["messages":[["id":701,"sender":110,"time":1000,"text":"Synthetic"] as Fields]]
            case 48: return ["chats":try XCTUnwrap(body?["chatIds"] as? [Int]).map(chat)]
            case 32:
                let peers = try XCTUnwrap(body?["contactIds"] as? [Int])
                return ["contacts":peers.map { ["id":$0,"options":[String]()] as Fields }]
            case 64:
                let id = try XCTUnwrap(body?["chatId"] as? Int)
                self.sent.append(id)
                let message = try XCTUnwrap(body?["message"] as? Fields)
                let link = try XCTUnwrap(message["link"] as? Fields)
                XCTAssertEqual(link["messageId"] as? Int,701)
                XCTAssertEqual(link["chatId"] as? Int,10)
                XCTAssertEqual(link["type"] as? String,"FORWARD")
                if id == 30 { throw WireError.disconnected }
                return ["chatId":id,"message":["id":900+id,"sender":owner,"time":1234] as Fields]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("test")
        await session.history(10)
        let room = try XCTUnwrap(session.openDraft(10))
        session.editDraft("keep",in:room)
        let row = try XCTUnwrap(session.messages[10]?.first)
        let action = try XCTUnwrap(MaxSession.MessageAction(row,chat:10,room:room))
        return try XCTUnwrap(session.forwardPicker(action))
    }

    func testConfirmationPartialFailureAndNoReplay() async throws {
        let s = MaxSession(), p = try await prepare(s)
        XCTAssertFalse(p.recipients.contains { $0.id == 10 || !$0.preview.isEmpty })
        _ = await s.sendForward(p,destinations:[20],confirmed:false) { true }
        _ = await s.sendForward(p,destinations:[20],confirmed:true) { false }
        _ = await s.sendForward(p,destinations:[20,99],confirmed:true) { true }
        XCTAssertEqual(sent,[])
        let report = await s.sendForward(p,destinations:[20,20,30,40],confirmed:true) { true }
        XCTAssertEqual(sent,[20,30,40])
        XCTAssertEqual(report.units.map(\.status),[.confirmed(serverID:920),.uncertain,.confirmed(serverID:940)])
        _ = await s.sendForward(p,destinations:[30],confirmed:true) { true }
        XCTAssertEqual(sent,[20,30,40])
        XCTAssertEqual(s.fixtureDrafts["draft.1.10"],"keep")
    }

    func testLimits() async throws {
        let s = MaxSession(), p = try await prepare(s)
        let ids = p.recipients.prefix(51).map(\.id)
        XCTAssertEqual(ids.count,51)
        _ = await s.sendForward(p,destinations:ids,confirmed:true) { true }
        XCTAssertTrue(sent.isEmpty)
        _ = await s.sendForward(p,destinations:Array(ids.prefix(50)),confirmed:true) { true }
        XCTAssertEqual(sent.count,50)
    }

    func testDisconnectDuringQueueOrAfterTransmission() async throws {
        for queued in [true,false] {
            let s = MaxSession(), p = try await prepare(s)
            if queued { s.beforeSendFixture = { [weak s] in s?.disconnectFixture() } }
            else {
                s.delayedSendFixture = { [weak s] _ in
                    s?.disconnectFixture()
                    return ["message":["id":910] as Fields]
                }
            }
            let result = await s.sendForward(p,destinations:[20,21],confirmed:true) { true }
            XCTAssertTrue(result.confirmedDestinations.isEmpty)
            XCTAssertEqual(result.units.first?.status,queued ? .notSent(.scopeChanged) : .uncertain)
            XCTAssertFalse(s.forwardCurrent(p))
            XCTAssertTrue(sent.isEmpty)
        }
    }

    func testReauthenticatedOwnerAndChangedAccountRejectOldSelection() async throws {
        for owner in [1,2] {
            let s = MaxSession(), old = try await prepare(s)
            s.disconnectFixture()
            let current = try await prepare(s,owner:owner)
            XCTAssertEqual(current.source.scope.accountID,owner)
            XCTAssertNotEqual(current.source.scope,old.source.scope)
            _ = await s.sendForward(old,destinations:[20],confirmed:true) { true }
            XCTAssertTrue(sent.isEmpty)
            XCTAssertTrue(s.forwardCurrent(current))
        }
    }

    func testReplacedSourceAndProtectedRows() async throws {
        let s = MaxSession(), p = try await prepare(s)
        for extra:Fields in [["e2ee":true],["text":"Запрос E2EE"],["sender":123],["unknown":true],["type":"CONTROL"],["DISABLE_FORWARD":true],
                             ["attaches":[["type":"PHOTO"]]],["status":"REMOVED"],["elements":[true]]] {
            let raw:Fields = ["id":701,"sender":110,"time":1000,"text":"Synthetic"]
            s.messages[10] = [RemoteMessage(raw.merging(extra) { _,value in value })].compactMap { $0 }
            XCTAssertFalse(s.forwardCurrent(p))
            _ = await s.sendForward(p,destinations:[20],confirmed:true) { true }
        }
        XCTAssertTrue(sent.isEmpty)
    }

    func testDuplicatePermissionAndHistoryKeys() async throws {
        for opcode in [32,48,49,128] {
            var packet = try MaxFrame.pack(opcode,4,nil,cmd:1)
            let body:[UInt8] = [0x82,0xa1,97,1,0xa1,97,2]
            packet[9] = UInt8(body.count)
            packet.append(contentsOf:body)
            XCTAssertThrowsError(try MaxFrame.parse(packet))
        }
    }

    func testIncompleteAndWrongSenderAckStayUncertain() async throws {
        for row:Fields in [["id":920],["id":920,"sender":9,"time":1234],["id":920,"sender":1,"time":1234,"cid":0]] {
            let s = MaxSession(), p = try await prepare(s)
            s.delayedSendFixture = { _ in ["message":row] }
            let result = await s.sendForward(p,destinations:[20],confirmed:true) { true }
            XCTAssertEqual(result.units.first?.status,.uncertain)
            XCTAssertNil(s.messages[20])
        }
    }

    func testClosedPickerAtQueueAndReassignedRecipient() async throws {
        let s = MaxSession(), p = try await prepare(s)
        var open = true
        s.beforeSendFixture = { open = false }
        _ = await s.sendForward(p,destinations:[20,21],confirmed:true) { open }
        XCTAssertTrue(sent.isEmpty)
        s.beforeSendFixture = nil
        s.chats[20]?.title = "Changed"
        _ = await s.sendForward(p,destinations:[20],confirmed:true) { true }
        XCTAssertTrue(sent.isEmpty)
    }
}
