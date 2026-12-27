import XCTest
@testable import ProMax

@MainActor final class NativeOwnDeletionCollisionTests:XCTestCase {
    private let matching:Fields = ["id":9,"sender":11,"time":10,"text":"plain","status":"SENT"]

    private func configure(_ session:MaxSession, initialPreview:Fields? = nil,
                           historyRows:[Fields] = [], acknowledge:@escaping () throws -> Fields) {
        session.fixture={ op,_ in
            switch op {
            case 17:return ["token":"synthetic"]
            case 18:return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19:
                var chat:Fields = ["id":7,"type":"DIALOG","participants":["11":1,"33":2]]
                chat["lastMessage"] = initialPreview
                return ["profile":["contact":["id":11]],"contacts":[Fields](),"chats":[chat]]
            case 49:return ["messages":historyRows]
            case 64:return try acknowledge()
            default:XCTFail("Unexpected request");throw WireError.malformed
            }
        }
    }
    private func enter(_ session:MaxSession) async throws -> NativeDraftSendLedger.Room {
        await session.authenticate("00000000000")
        await session.authenticate("code")
        return try XCTUnwrap(session.openDraft(7))
    }
    private func send(_ session:MaxSession,room:NativeDraftSendLedger.Room) async throws -> NativeDraftSendLedger.Result {
        session.editDraft("plain",in:room)
        let draft=try XCTUnwrap(session.claimDraft(room))
        return await session.sendDraft(draft)
    }
    private func assertUncertain(_ session:MaxSession,room:NativeDraftSendLedger.Room,
                                 file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(session.draftLedger.text(in:room),"plain",file:file,line:line)
        XCTAssertEqual(session.fixtureDrafts["draft.11.7"],"plain",file:file,line:line)
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed,file:file,line:line)
        XCTAssertNotNil(session.draftLedger.unresolved(room),file:file,line:line)
        XCTAssertTrue(session.issue?.contains("противоречивый ID") == true,file:file,line:line)
    }

    func testPreexistingConflictingPeerAndOwnRowPreservedWithoutConfirmation() async throws {
        for owner in [33,11] {
            let session=MaxSession()
            let old:Fields=["id":9,"sender":owner,"time":8,"text":"older known row"]
            var sends=0
            configure(session,initialPreview:old) { sends += 1;return ["message":self.matching] }
            let room=try await enter(session)
            session.messages[7]=[try XCTUnwrap(RemoteMessage(old))]
            let result=try await send(session,room:room)
            XCTAssertEqual(result,.ignored)
            XCTAssertEqual(sends,1)
            let row=try XCTUnwrap(session.messages[7]?.first)
            XCTAssertEqual(row.id,"9")
            XCTAssertEqual(row.sender,owner)
            XCTAssertEqual(row.time,8)
            XCTAssertEqual(row.text,"older known row")
            XCTAssertEqual(session.chats[7]?.preview,"older known row")
            XCTAssertEqual(session.chats[7]?.previewMessageID,9)
            XCTAssertFalse(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
            assertUncertain(session,room:room)
        }
    }

    func testIdenticalRowAtAdmissionAndKnownPreviewAloneAreNotNewProof() async throws {
        for previewOnly in [false,true] {
            let session=MaxSession()
            configure(session,initialPreview:previewOnly ? matching:nil) { ["message":self.matching] }
            let room=try await enter(session)
            if !previewOnly {
                session.beforeSendFixture={ [weak session] in
                    session?.messages[7]=[RemoteMessage(self.matching)!]
                }
            }
            let result=try await send(session,room:room)
            XCTAssertEqual(result,.ignored)
            if previewOnly { XCTAssertTrue(session.messages[7]?.isEmpty ?? true) }
            else {
                let row=try XCTUnwrap(session.messages[7]?.first)
                XCTAssertEqual(row.text,"plain")
                XCTAssertFalse(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
            }
            assertUncertain(session,room:room)
        }
    }

    func testExactNewNotificationDuringAdmittedDispatchCannotProveOwnAck() async throws {
        let session=MaxSession()
        configure(session) { [weak session] in
            // This executed only after beforeTransmit admitted the SEND.
            session?.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:128,fields:["chatId":7,"message":self.matching]))
            XCTAssertEqual(session?.messages[7]?.first?.id,"9")
            return ["message":self.matching]
        }
        let room=try await enter(session)
        let result=try await send(session,room:room)
        XCTAssertEqual(result,.ignored)
        let row=try XCTUnwrap(session.messages[7]?.first)
        let action=try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))
        XCTAssertFalse(session.canDeleteForEveryone(action))
        XCTAssertEqual(row.id,"9")
        XCTAssertEqual(row.text,"plain")
        assertUncertain(session,room:room)
    }

    func testConflictingNotificationDuringDispatchPreservesActualRowAndDraft() async throws {
        for old:Fields in [
            ["id":9,"sender":33,"time":10,"text":"plain"],
            ["id":9,"sender":11,"time":8,"text":"plain"],
            ["id":9,"sender":11,"time":10,"text":"older known row"],
            ["id":9,"sender":11,"time":10,"text":"plain","elements":[["type":"BOLD","start":0,"length":5]] as [Fields]]
        ] {
            let session=MaxSession()
            configure(session) { [weak session] in
                session?.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:128,fields:["chatId":7,"message":old]))
                return ["message":self.matching]
            }
            let room=try await enter(session)
            let result=try await send(session,room:room)
            XCTAssertEqual(result,.ignored)
            let row=try XCTUnwrap(session.messages[7]?.first)
            XCTAssertEqual(row.sender,old["sender"] as? Int)
            XCTAssertEqual(row.time,old["time"] as? Int)
            XCTAssertEqual(row.text,old["text"] as? String)
            XCTAssertEqual(row.spans.count,(old["elements"] as? [Fields])?.count ?? 0)
            XCTAssertFalse(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
            assertUncertain(session,room:room)
        }
    }

    func testSecondSendCannotReissueExistingAcknowledgedIdOrDestructiveCapability() async throws {
        let session=MaxSession()
        configure(session) { ["message":self.matching] }
        let room=try await enter(session)
        let firstResult=try await send(session,room:room)
        XCTAssertEqual(firstResult,.cleared)
        let previous=try XCTUnwrap(session.messages[7]?.first)
        let previousAction=try XCTUnwrap(MaxSession.MessageAction(previous,chat:7,room:room))
        XCTAssertTrue(session.canDeleteForEveryone(previousAction))
        let secondResult=try await send(session,room:room)
        XCTAssertEqual(secondResult,.ignored)
        XCTAssertEqual(session.messages[7]?.count,1)
        XCTAssertEqual(session.messages[7]?.first?.text,"plain")
        XCTAssertFalse(session.canDeleteForEveryone(previousAction))
        assertUncertain(session,room:room)
    }

    // Independent QA reproduced these through the real history/event paths
    // during the suspended, admitted synthetic SEND, not before admission.
    func testOlderHistoryLoadedMidDispatchIsNotNotificationProof() async throws {
        let session=MaxSession()
        configure(session,historyRows:[matching]) {
            XCTFail("Expected asynchronous fixture");throw WireError.malformed
        }
        let room=try await enter(session)
        session.delayedSendFixture={ _ in
            await session.history(7,older:true)
            XCTAssertEqual(session.messages[7]?.first?.id,"9")
            return ["message":self.matching]
        }
        let result=try await send(session,room:room)
        XCTAssertEqual(result,.ignored)
        let row=try XCTUnwrap(session.messages[7]?.first)
        XCTAssertFalse(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
        assertUncertain(session,room:room)
    }

    func testLossyNotificationWithExplicitContradictionCannotProveSend() async throws {
        for extra:Fields in [["status":"FAILED"],["attaches":"invalid"],
            ["link":["type":"FORWARD","messageId":42,"chatId":17] as Fields],["unknown":true]] {
            let session=MaxSession()
            configure(session) {
                XCTFail("Expected asynchronous fixture");throw WireError.malformed
            }
            let room=try await enter(session)
            session.delayedSendFixture={ _ in
                let raw=self.matching.merging(extra){_,new in new}
                session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:128,fields:["chatId":7,"message":raw]))
                XCTAssertEqual(session.messages[7]?.first?.id,"9")
                return ["message":self.matching]
            }
            let result=try await send(session,room:room)
            XCTAssertEqual(result,.ignored)
            let row=try XCTUnwrap(session.messages[7]?.first)
            XCTAssertFalse(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
            assertUncertain(session,room:room)
        }
    }

    func testUnrelatedHistoryMidDispatchDoesNotBlockFreshCorrelatedSend() async throws {
        let session=MaxSession()
        let other:Fields=["id":8,"sender":33,"time":8,"text":"other known row"]
        configure(session,historyRows:[other]) {
            XCTFail("Expected asynchronous fixture");throw WireError.malformed
        }
        let room=try await enter(session)
        session.delayedSendFixture={ _ in
            await session.history(7,older:true)
            XCTAssertEqual(session.messages[7]?.map(\.id),["8"])
            return ["message":self.matching]
        }
        let result=try await send(session,room:room)
        XCTAssertEqual(result,.cleared)
        XCTAssertEqual(session.messages[7]?.map(\.id),["8","9"])
        let row=try XCTUnwrap(session.messages[7]?.last)
        XCTAssertTrue(session.canDeleteForEveryone(try XCTUnwrap(MaxSession.MessageAction(row,chat:7,room:room))))
        XCTAssertEqual(session.draftLedger.text(in:room),"")
        XCTAssertNil(session.fixtureDrafts["draft.11.7"])
    }
}
