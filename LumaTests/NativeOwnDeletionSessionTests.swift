import XCTest
@testable import ProMax

@MainActor final class NativeOwnDeletionSessionTests: XCTestCase {
    private typealias Target = MaxSession.MessageAction

    private func prepare(_ session: MaxSession, owner: Int = 11, kind: String = "DIALOG",
                         extra: Fields = [:], formatted: Bool = false,
                         delete: @escaping (Fields) throws -> Fields = { _ in XCTFail("unexpected delete"); return [:] }) async throws -> Target {
        session.fixture = { op, fields in
            switch op {
            case 17: return ["token":"synthetic"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19:
                let chat: Fields = ["id":7,"type":kind,"participants":[String(owner):1,"33":2]]
                return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[chat]]
            case 64:
                let row: Fields = ["id":9,"sender":owner,"time":10,"text":"plain","status":"SENT"]
                return ["message":row.merging(extra) { _,new in new }]
            case 66: return try delete(fields ?? [:])
            default: throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("code")
        let room = try XCTUnwrap(session.openDraft(7))
        session.editDraft("plain",in:room)
        session.updateDraftOptions(in:room) { $0.formatted = formatted }
        let submission = try XCTUnwrap(session.claimDraft(room))
        let result = await session.sendDraft(submission)
        XCTAssertEqual(result,.cleared)
        session.editDraft("keep",in:room)
        let sent = try XCTUnwrap(session.messages[7]?.first)
        return try XCTUnwrap(Target(sent,chat:7,room:room))
    }

    private func reject(_ session: MaxSession, _ target: Target, confirmed: Bool = true,
                        presented: @escaping @MainActor () -> Bool = { true }) async {
        do {
            try await session.deleteForEveryone(target,confirmed:confirmed,stillPresented:presented)
            XCTFail("unexpected success")
        } catch {}
    }

    func testConfirmedDeleteReconcilesOnlyTargetAndKeepsDraft() async throws {
        for selected in [8,9] {
            let session = MaxSession()
            var calls = 0
            let target = try await prepare(session) { [weak session] data in
                calls += 1
                XCTAssertTrue(session?.messages[7]?.contains { $0.id == "9" } == true)
                let frame = try MaxFrame.parse(MaxFrame.pack(66,12,data))
                XCTAssertEqual(frame.opcode,66)
                XCTAssertEqual(frame.fields.count,4)
                XCTAssertEqual(frame.fields["messageIds"] as? [Int],[9])
                XCTAssertEqual(frame.fields["chatId"] as? Int,7)
                XCTAssertEqual(frame.fields["forMe"] as? Bool,false)
                XCTAssertEqual(frame.fields["itemType"] as? String,"REGULAR")
                return ["messageIds":["9"]]
            }
            let other = try XCTUnwrap(RemoteMessage(["id":8,"sender":33,"time":8,"text":"other"]))
            session.messages[7]?.insert(other,at:0)
            session.updateDraftOptions(in:target.room) { $0.reply = selected == 8 ? other : target.message }
            await reject(session,target,confirmed:false)
            await reject(session,target,presented:{ false })
            XCTAssertEqual(calls,0)
            try await session.deleteForEveryone(target,confirmed:true,stillPresented:{ true })
            XCTAssertEqual(session.messages[7]?.map(\.id),["8"])
            XCTAssertEqual(session.chats[7]?.preview,"other")
            XCTAssertEqual(session.draftLedger.text(in:target.room),"keep")
            let reply = try XCTUnwrap(session.options(in:target.room)?.reply)
            XCTAssertEqual(reply.id,String(selected))
            XCTAssertEqual(reply.isDeletedReplyPlaceholder,selected == 9)
            if selected == 8 { XCTAssertEqual(reply.text,"other") }
            XCTAssertTrue(session.visibleRemoteMessages([target.message],in:7).isEmpty)
            await reject(session,target)
            XCTAssertEqual(calls,1)
        }
    }

    func testNoOptimismOrRetryOnUncertainResult() async throws {
        for ack in [nil,[:],["messageIds":[8]],["messageIds":[9,9]],["messageIds":[9],"error":false]] as [Fields?] {
            let session = MaxSession()
            var calls = 0
            let target = try await prepare(session) { _ in
                calls += 1
                guard let ack else { throw WireError.disconnected }
                return ack
            }
            await reject(session,target)
            await reject(session,target)
            XCTAssertEqual(calls,1)
            XCTAssertEqual(session.messages[7]?.first?.id,"9")
            XCTAssertEqual(session.fixtureDrafts["draft.11.7"],"keep")
        }
    }

    func testCurrentOwnPlainReceiptRequired() async throws {
        for extra in [["elements":false],["attaches":[1]],["link":Fields()],["itemType":"DELAYED"],
                      ["unknown":1],["text":"changed"],["status":"PENDING"]] as [Fields] {
            let session = MaxSession()
            let target = try await prepare(session,extra:extra)
            XCTAssertFalse(session.canDeleteForEveryone(target))
        }
        for kind in ["CHAT","DIALOG"] {
            let session = MaxSession()
            let target = try await prepare(session,kind:kind,formatted:kind == "DIALOG")
            await reject(session,target)
        }
        let session = MaxSession()
        let target = try await prepare(session)
        for sender in [11,33] {
            let row = try XCTUnwrap(RemoteMessage(["id":9,"sender":sender,"time":10,"text":"plain"]))
            session.messages[7] = [row]
            await reject(session,target)
            await reject(session,try XCTUnwrap(Target(row,chat:7,room:target.room)))
        }
    }

    func testStaleBeforeWireReconnectAndAfterDispatch() async throws {
        for owner in [11,22] {
            let session = MaxSession()
            let old = try await prepare(session)
            session.beforeMessageActionFixture = { withUnsafeCurrentTask { $0?.cancel() } }
            await Task { await self.reject(session,old) }.value
            XCTAssertTrue(session.canDeleteForEveryone(old))
            session.beforeMessageActionFixture = { [weak session] in session?.disconnectFixture() }
            await reject(session,old)
            session.beforeMessageActionFixture = nil
            let fresh = try await prepare(session,owner:owner) { [weak session] _ in
                session?.disconnectFixture()
                return ["messageIds":[9]]
            }
            await reject(session,old)
            XCTAssertTrue(session.canDeleteForEveryone(fresh))
            await reject(session,fresh)
            XCTAssertEqual(session.messages[7]?.first?.id,"9")
        }
    }
    func testCancelledSendDoesNotMintDestructiveCapabilityBeforeOrAfterAdmission() async throws {
        for cancelBefore in [true,false] {
            let session=MaxSession()
            var sends=0
            session.fixture={ op,_ in
                switch op {
                case 17: return ["token":"synthetic"]
                case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
                case 19: return ["profile":["contact":["id":11]],"contacts":[Fields](),
                    "chats":[["id":7,"type":"DIALOG","participants":["11":1,"33":2]] as Fields]]
                case 64:
                    sends += 1
                    if !cancelBefore { withUnsafeCurrentTask { $0?.cancel() } }
                    return ["message":["id":9,"sender":11,"time":10,"text":"plain","status":"SENT"] as Fields]
                default: XCTFail("Unexpected request");throw WireError.malformed
                }
            }
            await session.authenticate("00000000000")
            await session.authenticate("code")
            let room=try XCTUnwrap(session.openDraft(7))
            session.editDraft("plain",in:room)
            let draft=try XCTUnwrap(session.claimDraft(room))
            if cancelBefore {
                session.beforeSendFixture = { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let outcome=await Task { await session.sendDraft(draft) }.value
            if cancelBefore {
                XCTAssertEqual(outcome,.ignored)
                XCTAssertEqual(sends,0)
                XCTAssertTrue(session.messages[7]?.isEmpty ?? true)
                XCTAssertEqual(session.draftLedger.text(in:room),"plain")
                XCTAssertEqual(session.fixtureDrafts["draft.11.7"],"plain")
            } else {
                // It really reached the synthetic server and was confirmed.
                // Do not retry or discard that delivered row, but no op66.
                XCTAssertEqual(outcome,.cleared)
                XCTAssertEqual(sends,1)
                let row=try XCTUnwrap(session.messages[7]?.first)
                let target=try XCTUnwrap(Target(row,chat:7,room:room))
                XCTAssertFalse(session.canDeleteForEveryone(target))
            }
        }
    }

}
