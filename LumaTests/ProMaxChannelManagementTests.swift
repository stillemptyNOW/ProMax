import Foundation
import XCTest
@testable import ProMax

final class ProMaxChannelManagementTests: XCTestCase {
    let chat = -8_765_432_100
    let owner = 11, admin = 22, follower = 33, outsider = 44
    let post = 123, otherPost = 124, comment = 99
    let invite = "https://max.ru/join/SYNTHETIC_TOKEN"

    private func scope(_ actor: Int? = nil, generation: Int = 7, chatID: Int? = nil,
                       revision: UUID = UUID()) -> ProMaxChannelAuthorityScope {
        .init(session: .init(accountID: actor ?? owner, generation: generation)!,
              chatID: chatID ?? chat, revision: revision)!
    }

    private func raw(_ overrides: Fields = [:]) -> Fields {
        var fields: Fields = ["id": chat, "type": "CHANNEL", "status": "ACTIVE",
            "title": "Synthetic", "description": "Test", "access": "PRIVATE", "owner": owner,
            "participants": ["11": 1, "22": 1, "33": 1],
            "adminParticipants": ["22": ["permissions": 288 | 130 | 4]],
            "participantsCount": 3, "pendingJoinRequestsCount": 1, "link": invite,
            "options": ["COMMENTS": true, "JOIN_REQUEST": true],
            "pinnedMessage": ["id": post, "time": 100]]
        for (k,v) in overrides { fields[k] = v }
        return fields
    }

    private func context(_ req: ProMaxChannelRequest, sequence: Int = 27,
                         received: Int? = nil, opcode: Int? = nil, cmd: Int = 1,
                         requestID: UUID? = nil) -> ProMaxChannelReplyContext {
        .init(requestID: requestID ?? req.id, session: req.session, authority: req.authority,
              expectedSequence: sequence, receivedSequence: received ?? sequence,
              receivedOpcode: opcode ?? req.opcode, receivedCommand: cmd)
    }

    private func channel(_ current: ProMaxChannelAuthorityScope,
                         overrides: Fields = [:]) throws -> ProMaxChannelSnapshot {
        let request = ProMaxChannelRequests.info(authority: current)
        return try ProMaxChannelSnapshot.info(["chats": [raw(overrides)]],
            request: request, correlation: context(request), current: current)
    }

    private func assertError(_ error: ProMaxChannelError, _ expression: @autoclosure () throws -> Any,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) {
            XCTAssertEqual($0 as? ProMaxChannelError, error, file: file, line: line)
        }
    }

    private func posts(_ current: ProMaxChannelAuthorityScope, state: ProMaxChannelSnapshot,
                       rows: [Fields]? = nil) throws -> ProMaxChannelPostEvidence {
        let request = try ProMaxChannelPlanner(snapshot: state).make(.postsHistory(from: 200, forward: 0, backward: 10), current: current)
        return try ProMaxChannelPostEvidence.decode(
            ["chatId": current.chatID, "messages": rows ?? [["id": post, "time": 100], ["id": otherPost, "time": 101]]],
            request: request, correlation: context(request), current: current)
    }

    private func pending(_ current: ProMaxChannelAuthorityScope, state: ProMaxChannelSnapshot,
                         users: [Int] = [88]) throws -> ProMaxChannelRoster {
        let request = try ProMaxChannelPlanner(snapshot: state).make(.joinRequests(count: 10), current: current)
        let rows: [Fields] = users.map { ["contact": ["id": $0, "names": [["type": "ONEME", "name": "Synthetic"]]]] }
        return try ProMaxChannelRoster.decode(["chatId": current.chatID, "members": rows, "marker": 123],
            request: request, correlation: context(request), current: current)
    }

    func testCreateControlShapeAndDisplayOnlyExactOwner() throws {
        let current = scope().session
        assertError(.confirmationRequired, try ProMaxChannelRequests.create(title: "Test", session: current, clientID: 100))
        let req = try ProMaxChannelRequests.create(title: " Synthetic ", session: current, clientID: 100, confirmed: true)
        XCTAssertEqual(req.opcode, 64)
        XCTAssertNil(req.body["chatId"])
        let message = try XCTUnwrap(req.body["message"] as? Fields)
        XCTAssertEqual(message["cid"] as? Int, 100)
        let control = try XCTUnwrap((message["attaches"] as? [Fields])?.first)
        XCTAssertEqual(control["_type"] as? String, "CONTROL")
        XCTAssertEqual(control["event"] as? String, "new")
        XCTAssertEqual(control["chatType"] as? String, "CHANNEL")
        XCTAssertEqual(control["title"] as? String, "Synthetic")
        XCTAssertEqual(control["userIds"] as? [Int], [])
        XCTAssertNil(control["access"])
        XCTAssertNoThrow(try MaxFrame.pack(req.opcode, 27, req.body))
        let created = try ProMaxChannelSnapshot.created(["chat": raw()], request: req, correlation: context(req), current: current)
        XCTAssertNil(created.authority)
        assertError(.malformed, try ProMaxChannelSnapshot.created(["chat": raw(["owner": outsider])],
            request: req, correlation: context(req), current: current))
        assertError(.malformed, try ProMaxChannelSnapshot.created(["chat": raw(), "cid": 101],
            request: req, correlation: context(req), current: current))
        let fresh = scope()
        assertError(.stale, try ProMaxChannelPlanner(snapshot: created).make(.publish(text: "x", clientID: -1, notify: true, scheduledTime: nil), current: fresh, confirmed: true))
    }

    func testInfoAuthorityRequiresExactCorrelatedSingletonAndNoError() throws {
        let current = scope(), req = ProMaxChannelRequests.info(authority: current)
        XCTAssertEqual(req.opcode, 48)
        XCTAssertEqual(req.body["chatIds"] as? [Int], [chat])
        let data: Fields = ["chats": [raw()]]
        let state = try ProMaxChannelSnapshot.info(data, request: req, correlation: context(req), current: current)
        XCTAssertEqual(state.authority, current)
        XCTAssertTrue(state.has(.editInfo, current: current))
        for bad in [context(req, received: 28), context(req, opcode: 59), context(req, cmd: 0),
                    context(req, requestID: UUID())] {
            assertError(.stale, try ProMaxChannelSnapshot.info(data, request: req, correlation: bad, current: current))
        }
        assertError(.malformed, try ProMaxChannelSnapshot.info(["chats": [raw(["id": chat-1])]],
            request: req, correlation: context(req), current: current))
        assertError(.malformed, try ProMaxChannelSnapshot.info(["chats": [raw(),raw()]],
            request: req, correlation: context(req), current: current))
        assertError(.denied, try ProMaxChannelSnapshot.info(["chats": [raw()], "error": ["key":"denied"]],
            request: req, correlation: context(req), current: current))
        assertError(.malformed, try ProMaxChannelSnapshot.info(["chats":[raw(["chatId":chat-1])]],
            request:req, correlation:context(req), current:current))
    }

    func testExplicitRolesCompositeMasksAndPrivateLinks() throws {
        let own = scope(), adm = scope(admin), member = scope(follower), stranger = scope(outsider)
        let partial = try channel(adm, overrides: ["adminParticipants": ["22": ["permissions": 32 | 2]]])
        XCTAssertTrue(try channel(own).has(.createPosts, current: own))
        XCTAssertFalse(partial.has(.createPosts, current: adm))
        XCTAssertFalse(partial.has(.manageFollowers, current: adm))
        XCTAssertFalse(partial.has(.createPosts, current: own))
        XCTAssertEqual(partial.visibleInviteLink(current: adm), invite)
        XCTAssertNil(try channel(member).visibleInviteLink(current: member))
        XCTAssertNil(try channel(stranger).visibleInviteLink(current: stranger))
        let permitted = try channel(member, overrides: ["options": ["MEMBERS_CAN_SEE_PRIVATE_LINK": true]])
        XCTAssertEqual(permitted.visibleInviteLink(current: member), invite)
        XCTAssertNil(permitted.visibleInviteLink(current: stranger))
        XCTAssertFalse(String(reflecting: permitted).contains("SYNTHETIC_TOKEN"))
        XCTAssertFalse(String(describing: permitted).contains("SYNTHETIC_TOKEN"))
        XCTAssertNil(try channel(own, overrides: ["link": "https://max.ru.evil.invalid/join/X"]).visibleInviteLink(current: own))
        XCTAssertNil(try channel(own, overrides: ["link": "https://attacker@max.ru/join/X"]).visibleInviteLink(current: own))
        assertError(.malformed, try channel(adm, overrides: ["adminParticipants": ["22": ["permissions": true]]]))
        assertError(.malformed, try ProMaxChannelSnapshot.decode(raw(["type":"CHAT"])))
        assertError(.malformed, try channel(adm, overrides: ["adminParticipants": ["022": ["permissions": 4]]]))
    }

    func testMissingInactiveStatusAndListOnlyAdminNeverWrite() throws {
        let current = scope(admin)
        for value in [NSNull() as Any, "LEFT", "CLOSED", "REMOVED", "HIDDEN", "unknown", true] {
            let state = try channel(current, overrides: ["status": value])
            XCTAssertFalse(state.has(.createPosts, current: current))
            assertError(.denied, try ProMaxChannelPlanner(snapshot: state).make(
                .publish(text: "x", clientID: -1, notify: true, scheduledTime: nil), current: current, confirmed: true))
            XCTAssertNil(state.visibleInviteLink(current: current))
        }
        let listOnly = try channel(current, overrides: ["adminParticipants": NSNull(), "admins": [admin]])
        XCTAssertTrue(listOnly.isAdmin(admin))
        XCTAssertFalse(listOnly.has(.createPosts, current: current))
        assertError(.denied, try ProMaxChannelPlanner(snapshot: listOnly).make(
            .publish(text: "x", clientID: -1, notify: true, scheduledTime: nil), current: current, confirmed: true))
        let publicState = try channel(current, overrides: ["status": NSNull(), "access": "PUBLIC", "link": "https://max.ru/Synthetic"])
        XCTAssertNoThrow(try ProMaxChannelPlanner(snapshot: publicState).make(
            .postsHistory(from: 100, forward: 0, backward: 2), current: current))
    }

    func testListAndMapProtectPartialAdminTargetAndConflictingAuthority() throws {
        let current = scope(admin)
        let partial = try channel(current, overrides: ["admins": [admin, follower]])
        XCTAssertTrue(partial.has(.manageFollowers, current: current))
        XCTAssertTrue(partial.isAdmin(follower))
        let planner = ProMaxChannelPlanner(snapshot: partial)
        assertError(.denied, try planner.make(.removeSubscriber(id: follower), current: current, confirmed: true))
        assertError(.denied, try planner.make(.setAdmin(id: follower, rights: [.createPosts]), current: current, confirmed: true))
        assertError(.denied, try planner.make(.removeAdmin(id: follower), current: current, confirmed: true))
        let conflict = try channel(current, overrides: ["admins": [follower]])
        XCTAssertFalse(conflict.rolesConsistent)
        assertError(.denied, try ProMaxChannelPlanner(snapshot: conflict).make(
            .publish(text: "x", clientID: -1, notify: true, scheduledTime: nil), current: current, confirmed: true))
    }

    func testAccountGenerationRevisionAndDisplayOnlySnapshotRejectOldAction() throws {
        let current = scope(), state = try channel(current), plan = ProMaxChannelPlanner(snapshot: state)
        let request = try plan.make(.publish(text: "x", clientID: -1, notify: true, scheduledTime: nil),
                                    current: current, confirmed: true)
        for stale in [scope(owner, generation: 8), scope(admin), scope(owner), scope(owner, chatID: chat-1)] {
            assertError(.stale, try plan.make(.publish(text: "x", clientID: -1, notify: true, scheduledTime: nil),
                current: stale, confirmed: true))
            assertError(.stale, try request.requireCurrent(session: stale.session, authority: stale))
            assertError(.stale, try request.mutationReceipt(["message": ["id": 123, "sender": owner, "time": 100]],
                correlation: context(request), current: stale))
        }
        let displayed = try ProMaxChannelSnapshot.decode(raw())
        XCTAssertFalse(displayed.has(.editInfo, current: current))
        assertError(.stale, try ProMaxChannelPlanner(snapshot: displayed).make(
            .updateInfo(title: "x", description: ""), current: current, confirmed: true))
    }

    func testRosterExactScopeAndPagination() throws {
        let current = scope(admin), state = try channel(current)
        let base = ProMaxChannelPlanner(snapshot: state)
        let first = try base.make(.subscribers(marker: 0, count: 10), current: current)
        let rows: [Fields] = [["contact": ["id": follower, "names": [["name": "Synthetic"]]]]]
        let page = try ProMaxChannelRoster.decode(["chatId": chat, "members": rows, "marker": 17],
            request: first, correlation: context(first), current: current)
        XCTAssertEqual(page.nextMarker, 17)
        XCTAssertEqual(page.members.map(\.id), [follower])
        assertError(.denied, try base.make(.subscribers(marker: 17, count: 10), current: current))
        let withPage = ProMaxChannelPlanner(snapshot: state, rosters: [page])
        let next = try withPage.make(.subscribers(marker: 17, count: 10), current: current)
        let end = try ProMaxChannelRoster.decode(["members": rows, "marker": 17], request: next,
            correlation: context(next), current: current)
        XCTAssertNil(end.nextMarker)
        let exhausted = ProMaxChannelPlanner(snapshot: state, rosters: [page,end])
        assertError(.denied, try exhausted.make(.subscribers(marker: 17, count: 10), current: current))
        assertError(.malformed, try ProMaxChannelRoster.decode(["chatId": chat-1, "members": rows],
            request: first, correlation: context(first), current: current))
        assertError(.malformed, try ProMaxChannelRoster.decode(["members": rows, "type": "JOIN_REQUEST"],
            request: first, correlation: context(first), current: current))
        let old = try pending(current, state: state)
        let newScope = scope(admin), newState = try channel(newScope)
        let newPlanner = ProMaxChannelPlanner(snapshot: newState, rosters: [old])
        assertError(.denied, try newPlanner.make(.approveRequests(ids: [88], showHistory: true),
            current: newScope, confirmed: true))
        assertError(.stale, try ProMaxChannelRoster.decode(["members": rows],
            request: first, correlation: context(first), current: scope(outsider)))
    }

    func testManagementWireExplicitConfirmationAndRights() throws {
        let own = scope(), state = try channel(own)
        let plan = ProMaxChannelPlanner(snapshot: state)
        assertError(.confirmationRequired, try plan.make(.updateInfo(title: "x", description: ""), current: own))
        let info = try plan.make(.updateInfo(title: " New ", description: "Details"), current: own, confirmed: true)
        XCTAssertEqual(info.opcode, 55)
        XCTAssertEqual(info.body["theme"] as? String, "New")
        let upload = try plan.make(.photoUploadURL, current: own, confirmed: true)
        XCTAssertEqual(upload.opcode, 80)
        XCTAssertNil(upload.body["chatId"])
        XCTAssertEqual(upload.body["count"] as? Int, 1)
        let photo = try plan.make(.setPhoto(token: "synthetic-token"), current: own, confirmed: true)
        XCTAssertEqual(photo.body["photoToken"] as? String, "synthetic-token")
        XCTAssertFalse(String(reflecting: photo).contains("synthetic-token"))
        XCTAssertFalse(String(describing: photo).contains("synthetic-token"))
        let revoke = try plan.make(.revokePrivateLink, current: own, confirmed: true)
        XCTAssertEqual(revoke.body["revokePrivateLink"] as? Bool, true)
        let add = try plan.make(.addSubscribers(ids: [88], showHistory: false), current: own, confirmed: true)
        XCTAssertEqual(add.opcode, 77)
        XCTAssertEqual(add.body["operation"] as? String, "add")
        assertError(.denied, try plan.make(.addSubscribers(ids: [follower], showHistory: true), current: own, confirmed: true))
        let adm = scope(admin), admState = try channel(adm)
        let exactRoster = try pending(adm, state: admState)
        let manager = ProMaxChannelPlanner(snapshot: admState, rosters: [exactRoster])
        let approval = try manager.make(.approveRequests(ids: [88], showHistory: false), current: adm, confirmed: true)
        XCTAssertEqual(approval.body["type"] as? String, "JOIN_REQUEST")
        let decline = try manager.make(.declineRequests(ids: [88]), current: adm, confirmed: true)
        XCTAssertEqual(decline.body["operation"] as? String, "remove")
        assertError(.denied, try manager.make(.setAdmin(id: follower, rights: [.createPosts, .deletePosts]), current: adm, confirmed: true))
        let grant = try manager.make(.setAdmin(id: follower, rights: [.createPosts]), current: adm, confirmed: true)
        XCTAssertEqual(grant.body["permissions"] as? Int, 288)
        let remove = try manager.make(.removeSubscriber(id: follower), current: adm, confirmed: true)
        XCTAssertEqual(remove.body["cleanMsgPeriod"] as? Int, 0)
        assertError(.malformed, try manager.make(.removeSubscriber(id: owner), current: adm, confirmed: true))
    }

    func testPositiveCanonicalPostEvidenceAndTombstoneNoResurrection() throws {
        let current = scope(), state = try channel(current)
        let page = try posts(current, state: state)
        let plan = ProMaxChannelPlanner(snapshot: state, evidence: [page])
        XCTAssertEqual(try plan.make(.editPost(id: .number(post), text: "Edited"), current: current, confirmed: true).opcode, 67)
        let delete = try plan.make(.deletePosts(ids: [.number(post)]), current: current, confirmed: true)
        XCTAssertEqual(delete.body["forMe"] as? Bool, false)
        XCTAssertEqual(delete.body["itemType"] as? String, "REGULAR")
        let pin = try plan.make(.pinPost(id: .number(post), notify: true), current: current, confirmed: true)
        XCTAssertEqual(pin.body["pinMessageId"] as? Int, post)
        XCTAssertEqual(try plan.make(.pinPost(id: nil, notify: false), current: current, confirmed: true).body["pinMessageId"] as? Int, 0)
        for invalid in [ProMaxChannelMessageID.number(-1), .number(0), .text("123"), .text("opaque")] {
            assertError(.malformed, try plan.make(.editPost(id: invalid, text: "x"), current: current, confirmed: true))
        }
        assertError(.denied, try plan.make(.editPost(id: .number(999), text: "x"), current: current, confirmed: true))
        for invalid in [true as Any, -1, 0, "00123", "+123", "12.3", "opaque", NSNumber(value: 123)] {
            XCTAssertNil(ProMaxChannelMessageID.decode(invalid))
        }
        XCTAssertEqual(ProMaxChannelMessageID.decode("123"), .number(123))
        let removed = try posts(current, state: state, rows: [["id": post, "status": "REMOVED"]])
        let blocked = ProMaxChannelPlanner(snapshot: state, evidence: [page, removed])
        assertError(.denied, try blocked.make(.deletePosts(ids: [.number(post)]), current: current, confirmed: true))
        let otherScope = scope(owner), otherState = try channel(otherScope)
        let stale = ProMaxChannelPlanner(snapshot: otherState, evidence: [page])
        assertError(.denied, try stale.make(.pinPost(id: .number(post), notify: true), current: otherScope, confirmed: true))
        assertError(.malformed, try posts(current, state: state, rows: [["id": post, "time": 100, "chatId": chat-1]]))
        let control = try posts(current, state: state, rows: [["id": post, "time": 100, "attaches":[["_type":"CONTROL"]]]])
        XCTAssertTrue(control.ids.isEmpty)
    }

    func testSendReceiptStrictOwnerChatCIDAndSchedule() throws {
        let current = scope(), state = try channel(current)
        let plan = ProMaxChannelPlanner(snapshot: state)
        let req = try plan.make(.publish(text: "Post", clientID: -101, notify: false, scheduledTime: nil), current: current, confirmed: true)
        XCTAssertNoThrow(try MaxFrame.pack(req.opcode, 27, req.body))
        let row: Fields = ["id": "123", "sender": owner, "time": 100, "cid": -101, "chatId": chat]
        XCTAssertEqual(try req.mutationReceipt(["message": row], correlation: context(req), current: current), .sent(id: 123))
        XCTAssertEqual(try req.mutationReceipt(row, correlation: context(req), current: current), .sent(id: 123))
        assertError(.malformed, try req.mutationReceipt(["message": ["id": 123]], correlation: context(req), current: current))
        for (key,value) in [("sender",outsider), ("chatId",chat-1), ("cid",-102), ("id",-123)] {
            var bad = row; bad[key] = value
            assertError(.malformed, try req.mutationReceipt(["message": bad], correlation: context(req), current: current))
        }
        assertError(.denied, try req.mutationReceipt(["message": row.merging(["error": true]) { _,new in new }],
            correlation: context(req), current: current))
        assertError(.malformed, try req.mutationReceipt(["message": row,"postId":post], correlation: context(req), current: current))
        assertError(.stale, try req.mutationReceipt(["message": row], correlation: context(req, received: 28), current: current))
        let scheduled = try plan.make(.publish(text: "Post", clientID: -5, notify: true, scheduledTime: 2000),
                                      current: current, confirmed: true, nowMillis: 1000)
        let receipt: Fields = ["message": ["delayedAttributes":["timeToFire": 2000]]]
        XCTAssertEqual(try scheduled.mutationReceipt(receipt, correlation: context(scheduled), current: current), .scheduled(time: 2000))
        assertError(.malformed, try scheduled.mutationReceipt(["message":["delayedAttributes":["timeToFire":2001]]],
            correlation: context(scheduled), current: current))
        assertError(.malformed, try req.mutationReceipt(receipt, correlation: context(req), current: current))
    }

    func testSendStatusAndRegularItemTypeRequireAllEchoes() throws {
        let current = scope(), state = try channel(current)
        let plan = ProMaxChannelPlanner(snapshot: state)
        let immediate = try plan.make(.publish(text: "Post", clientID: -101, notify: false, scheduledTime: nil),
                                      current: current, confirmed: true)
        let scheduled = try plan.make(.publish(text: "Post", clientID: -102, notify: true, scheduledTime: 2000),
                                      current: current, confirmed: true, nowMillis: 1000)
        let row: Fields = ["id": post, "sender": owner, "time": 100, "cid": -101]
        let delayed: Fields = ["delayedAttributes": ["timeToFire": 2000]]
        let failures: [(String, Any)] = [
            ("status", "FAILED"), ("status", "REMOVED"), ("status", "UNKNOWN"), ("status", "DELAYED"),
            ("status", NSNull()), ("status", 1), ("status", true), ("status", ""),
            ("itemType", "SYSTEM"), ("itemType", "DELAYED"), ("itemType", "UNKNOWN"),
            ("itemType", NSNull()), ("itemType", 1), ("itemType", true)
        ]
        for (request, valid, receipt) in [
            (immediate, row, ProMaxChannelMutationReceipt.sent(id: post)),
            (scheduled, delayed, ProMaxChannelMutationReceipt.scheduled(time: 2000))
        ] {
            let strict = valid.merging(["status": "SENT", "itemType": "REGULAR"]) { _,new in new }
            XCTAssertEqual(try request.mutationReceipt(strict, correlation: context(request), current: current), receipt)
            XCTAssertEqual(try request.mutationReceipt(["message": strict, "status": "SENT", "itemType": "REGULAR"],
                correlation: context(request), current: current), receipt)
            for (key,value) in failures {
                let bad = strict.merging([key: value]) { _,new in new }
                assertError(.malformed, try request.mutationReceipt(bad,
                    correlation: context(request), current: current))
                assertError(.malformed, try request.mutationReceipt(["message":bad, "status":"SENT","itemType":"REGULAR"],
                    correlation: context(request), current: current))
                var outer: Fields = ["message":strict, "status":"SENT", "itemType":"REGULAR"]
                outer[key] = value
                assertError(.malformed, try request.mutationReceipt(outer,
                    correlation: context(request), current: current))
            }
        }
        // Regular immediate ACK cannot become a scheduled ACK; exact
        // delayedAttributes time remains decisive even with explicit SENT.
        let wrongTime: Fields = ["status":"SENT","itemType":"REGULAR","delayedAttributes":["timeToFire":2001]]
        assertError(.malformed, try scheduled.mutationReceipt(wrongTime, correlation: context(scheduled), current: current))
    }

    func testHistoryStatusAndRegularItemTypeCannotMintWrongPostProof() throws {
        let current = scope(), state = try channel(current)
        let request = try ProMaxChannelPlanner(snapshot: state).make(.postsHistory(from: 200, forward: 0, backward: 10), current: current)
        let valid: Fields = ["id":post,"time":100,"status":"SENT","itemType":"REGULAR"]
        func decode(_ response: Fields) throws -> ProMaxChannelPostEvidence {
            try .decode(response, request: request, correlation: context(request), current: current)
        }
        XCTAssertEqual(try decode(["messages":[valid],"status":"SENT","itemType":"REGULAR"]).ids, [post])
        XCTAssertEqual(try decode(["messages":[["id":post,"time":100]]]).ids, [post])
        let failures: [(String, Any)] = [
            ("status","FAILED"), ("status","UNKNOWN"), ("status","DELAYED"), ("status","EDITED"),
            ("status",NSNull()), ("status",true), ("status",1),
            ("itemType","SYSTEM"), ("itemType","DELAYED"), ("itemType","UNKNOWN"),
            ("itemType",NSNull()), ("itemType",true), ("itemType",1),
            ("delayedAttributes",["timeToFire":2000])
        ]
        for (key,value) in failures {
            var row = valid; row[key] = value
            assertError(.malformed, try decode(["messages":[row],"status":"SENT","itemType":"REGULAR"]))
            var outer: Fields = ["messages":[valid],"status":"SENT","itemType":"REGULAR"]
            outer[key] = value
            assertError(.malformed, try decode(outer))
        }
        let removed = try decode(["messages":[["id":post,"status":"REMOVED","itemType":"REGULAR"]]])
        XCTAssertTrue(removed.ids.isEmpty)
        XCTAssertEqual(removed.removed, [post])
        assertError(.malformed, try decode(["messages":[valid],"status":"REMOVED"]))
        assertError(.malformed, try decode(["messages":[["id":post,"status":"REMOVED","itemType":"DELAYED"]]]))
    }

    func testDeleteReceiptStatusCannotOverrideExactConfirmedSubset() throws {
        let current = scope(), state = try channel(current), page = try posts(current, state: state)
        let request = try ProMaxChannelPlanner(snapshot: state, evidence: [page]).make(
            .deletePosts(ids:[.number(post),.number(otherPost)]),current: current, confirmed: true)
        XCTAssertEqual(try request.mutationReceipt(["messageIds":[post],"itemType":"REGULAR"],
            correlation: context(request), current: current), .deleted([post]))
        for status in ["FAILED","UNKNOWN","REMOVED","SENT","DELAYED",""] {
            XCTAssertEqual(try request.mutationReceipt(["messageIds":[post],"status":status],
                correlation: context(request), current: current), .requiresRefresh)
            assertError(.malformed, try request.mutationReceipt(["messageIds":[post,999],"status":status],
                correlation: context(request), current: current))
        }
        for status in [NSNull() as Any,true,1,["status":"FAILED"]] {
            assertError(.malformed, try request.mutationReceipt(["messageIds":[post],"status":status],
                correlation: context(request), current: current))
        }
        assertError(.malformed, try request.mutationReceipt(["messageIds":[post],"status":"SENT","itemType":"SYSTEM"],
            correlation: context(request), current: current))
    }

    func testPinnedMessageContradictionsRequireRefresh() throws {
        let current = scope(), state = try channel(current), page = try posts(current, state: state)
        let request = try ProMaxChannelPlanner(snapshot: state, evidence: [page]).make(
            .pinPost(id: .number(post), notify: false), current: current, confirmed: true)
        let valid: Fields = ["id":post,"time":100,"itemType":"REGULAR"]
        func receipt(_ row: Fields) throws -> ProMaxChannelMutationReceipt {
            try request.mutationReceipt(["chat":raw(["pinnedMessage":row])],
                correlation: context(request), current: current)
        }
        XCTAssertEqual(try receipt(valid), .echoedChange)
        XCTAssertEqual(try receipt(valid.merging(["status":"SENT"]) { _,new in new }), .echoedChange)
        for (key,value) in [
            ("status","FAILED" as Any), ("status","UNKNOWN"), ("status","REMOVED"), ("status","DELAYED"),
            ("status",NSNull()), ("status",true), ("status",1),
            ("itemType","SYSTEM"), ("itemType","DELAYED"), ("itemType",NSNull()),
            ("delayedAttributes",["timeToFire":2000]),
            ("time",0), ("time","100"), ("time",NSNull()), ("id",-1), ("id","00123"),
            ("chatId",chat-1)
        ] {
            var bad = valid; bad[key] = value
            XCTAssertEqual(try receipt(bad), .requiresRefresh)
            XCTAssertNil(try channel(current, overrides:["pinnedMessage":bad]).pinnedPostID)
        }
        XCTAssertEqual(try receipt(["id":post]), .requiresRefresh)
        assertError(.malformed, try receipt(["id":otherPost,"status":"SENT","time":100]))
    }

    func testMutationEchoAndExactDeletionSubset() throws {
        let current = scope(), state = try channel(current), page = try posts(current, state: state)
        let plan = ProMaxChannelPlanner(snapshot: state, evidence: [page])
        let info = try plan.make(.updateInfo(title: "New", description: "Details"), current: current, confirmed: true)
        XCTAssertEqual(try info.mutationReceipt([:], correlation: context(info), current: current), .requiresRefresh)
        XCTAssertEqual(try info.mutationReceipt(["chat":raw(["title":"New","description":"Details"])],
            correlation: context(info), current: current), .echoedChange)
        assertError(.malformed, try info.mutationReceipt(["chat":raw(["title":"Wrong","description":"Details"])],
            correlation: context(info), current: current))
        assertError(.malformed, try info.mutationReceipt(["chat":raw(["id":chat-1,"title":"New","description":"Details"])],
            correlation: context(info), current: current))
        let del = try plan.make(.deletePosts(ids: [.number(post), .number(otherPost)]), current: current, confirmed: true)
        XCTAssertEqual(try del.mutationReceipt(["messageIds":[post]], correlation: context(del), current: current), .deleted([post]))
        XCTAssertEqual(try del.mutationReceipt([:], correlation: context(del), current: current), .requiresRefresh)
        for ids in [[post,999] as [Any], [post,post], ["0123"]] {
            assertError(.malformed, try del.mutationReceipt(["messageIds": ids], correlation: context(del), current: current))
        }
        let remove = try plan.make(.removeSubscriber(id: follower), current: current, confirmed: true)
        XCTAssertEqual(try remove.mutationReceipt(["chat":raw(["participants":["11":1,"22":1]])],
            correlation: context(remove), current: current), .requiresRefresh)
        let transfer = try plan.make(.transferOwner(id: admin), current: current, confirmed: true)
        XCTAssertEqual(try transfer.mutationReceipt(["chat":raw(["owner":admin])],
            correlation: context(transfer), current: current), .echoedChange)
        XCTAssertEqual(try transfer.mutationReceipt([:], correlation: context(transfer), current: current), .requiresRefresh)
    }

    func testCommentProofExactThreadAndReadOnlyViews() throws {
        let current = scope(follower), state = try channel(current), page = try posts(current, state: state)
        let plan = ProMaxChannelPlanner(snapshot: state, evidence: [page])
        let count = try plan.make(.commentCounts(posts:[.number(post)]), current: current)
        let actual = try ProMaxChannelCommentCount.decode(["commentsInfoUpdates":[
            ["postId":"123","commentsInfo":["totalCount":"5"]]
        ]], request: count, correlation: context(count), current: current)
        XCTAssertEqual(actual.first?.count, 5)
        let history = try plan.make(.commentHistory(post: .number(post), from: 100, forward: 5, backward: 5), current: current)
        let comments = try ProMaxChannelPostEvidence.decode(["postId": post, "messages":[["id":comment,"time":100]]],
            request: history, correlation: context(history), current: current)
        assertError(.denied, try plan.make(.sendComment(post:.number(post),text:"Comment",clientID:-12,
            notify:true,replyTo:.number(comment)), current: current, confirmed:true))
        let thread = ProMaxChannelPlanner(snapshot: state, evidence: [page,comments])
        let reply = try thread.make(.sendComment(post:.number(post),text:"Comment",clientID:-12,
            notify:true,replyTo:.number(comment)), current: current, confirmed:true)
        XCTAssertEqual(reply.body["postId"] as? Int, post)
        XCTAssertEqual(((reply.body["message"] as? Fields)?["link"] as? Fields)?["messageId"] as? Int, comment)
        assertError(.denied, try thread.make(.sendComment(post:.number(otherPost),text:"Comment",clientID:-12,
            notify:true,replyTo:.number(comment)), current: current, confirmed:true))
        let stats = try thread.make(.postViews(posts:[.number(post),.number(otherPost)]), current: current)
        XCTAssertEqual(stats.opcode, 74)
        XCTAssertEqual(stats.body["readOnly"] as? Bool, true)
        let frame = try MaxFrame.parse(MaxFrame.pack(stats.opcode,27,stats.body))
        XCTAssertEqual(frame.fields["readOnly"] as? Bool, true)
        XCTAssertEqual(try stats.views(["stats":["123":["views":10],"124":["reactions":2]]],
            correlation: context(stats), current: current), [123:10])
        assertError(.malformed, try stats.views(["stats":["999":["views":10]]], correlation: context(stats), current: current))
        assertError(.malformed, try stats.views(["stats":["123":["views":true]]], correlation: context(stats), current: current))
    }

    func testPublicOutsiderReadOnlyNoPrivateRosterOrCommentWrites() throws {
        let current = scope(outsider)
        let state = try channel(current, overrides: ["access":"PUBLIC","link":"https://max.ru/Synthetic"])
        let page = try posts(current, state: state)
        let plan = ProMaxChannelPlanner(snapshot: state, evidence: [page])
        XCTAssertNotNil(state.visibleInviteLink(current: current))
        XCTAssertNoThrow(try plan.make(.commentCounts(posts:[.number(post)]), current: current))
        assertError(.denied, try plan.make(.sendComment(post:.number(post),text:"x",clientID:-1,notify:true,replyTo:nil),
            current: current, confirmed:true))
        assertError(.denied, try plan.make(.subscribers(marker:0,count:10), current:current))
        assertError(.denied, try plan.make(.publish(text:"x",clientID:-1,notify:true,scheduledTime:nil), current:current,confirmed:true))
    }

    func testReactionsAndLeaveNeverAssumeSuccessOrOwnerPermission() throws {
        let own = scope(), state = try channel(own), plan = ProMaxChannelPlanner(snapshot: state)
        let read = try plan.make(.reactionSettings, current: own)
        XCTAssertEqual(read.opcode,258)
        let settings = try ProMaxChannelReactionSettings.info(["chatReactionsSettings":[
            ["chatId":chat,"isActive":true,"count":4,"included":false,"reactionIds":["😃"]] as Fields
        ]], request:read, correlation:context(read), current:own)
        XCTAssertEqual(settings.count,4)
        let set = try plan.make(.configureReactions(count:4,forbidden:["😃"]),current:own,confirmed:true)
        XCTAssertEqual(set.body["included"] as? Bool,false)
        XCTAssertEqual(try set.mutationReceipt([:],correlation:context(set),current:own),.requiresRefresh)
        XCTAssertEqual(try set.mutationReceipt(["chatReactionsSettings":["isActive":true,"count":4,"included":false,"reactionIds":["😃"]]],
            correlation:context(set),current:own),.echoedChange)
        assertError(.denied, try plan.make(.leave,current:own,confirmed:true))
        let followerScope = scope(follower), followerState = try channel(followerScope)
        let leave = try ProMaxChannelPlanner(snapshot:followerState).make(.leave,current:followerScope,confirmed:true)
        XCTAssertEqual(leave.opcode,58)
        XCTAssertEqual(try leave.mutationReceipt([:],correlation:context(leave),current:followerScope),.requiresRefresh)
        XCTAssertEqual(try leave.mutationReceipt(["chat":raw(["status":"LEFT"])],correlation:context(leave),current:followerScope),.echoedChange)
    }
}
