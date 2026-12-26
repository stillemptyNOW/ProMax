import XCTest
@testable import ProMax

final class ProMaxChannelManagementTests: XCTestCase {
    let chat = -8_765_432_100
    let owner = 11
    let admin = 22
    let follower = 33
    let outsider = 44

    private func channel(access: String = "PRIVATE", adminBits: Int = 288 | 130 | 4,
                         options: Fields = ["COMMENTS": true, "JOIN_REQUEST": true]) throws -> ProMaxChannelSnapshot {
        try .decode(["id": chat, "type": "CHANNEL", "title": "Synthetic", "description": "Test",
                     "access": access, "owner": owner, "participants": ["11": 1, "22": 1, "33": 1],
                     "adminParticipants": ["22": ["permissions": adminBits]],
                     "participantsCount": 3, "pendingJoinRequestsCount": 1,
                     "link": "https://example.invalid/invite-synthetic", "options": options])
    }

    private func assertError(_ error: ProMaxChannelError, _ expression: @autoclosure () throws -> Any,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file:file, line:line) {
            XCTAssertEqual($0 as? ProMaxChannelError, error, file:file, line:line)
        }
    }

    func testCreationAndInfoMatchLegacyControlMessage() throws {
        assertError(.confirmationRequired, try ProMaxChannelRequests.create(
            title:"Test", creatorID:owner, clientID:100))
        let create = try ProMaxChannelRequests.create(title:" Synthetic ", creatorID:owner, clientID:100,
                                                       invitees:[follower], confirmed:true)
        XCTAssertEqual(create.opcode,64)
        XCTAssertNil(create.body["chatId"])
        let message = try XCTUnwrap(create.body["message"] as? Fields)
        XCTAssertEqual(message["cid"] as? Int,100)
        let control = try XCTUnwrap((message["attaches"] as? [Fields])?.first)
        XCTAssertEqual(control["_type"] as? String,"CONTROL")
        XCTAssertEqual(control["event"] as? String,"new")
        XCTAssertEqual(control["chatType"] as? String,"CHANNEL")
        XCTAssertEqual(control["title"] as? String,"Synthetic")
        XCTAssertEqual(control["userIds"] as? [Int],[follower])
        XCTAssertNil(control["access"]) // no invented public-channel conversion
        XCTAssertNoThrow(try MaxFrame.pack(create.opcode, 1, create.body))
        let info = try ProMaxChannelRequests.info(chatID:chat)
        XCTAssertEqual(info.opcode,48)
        XCTAssertEqual(info.body["chatIds"] as? [Int],[chat])
    }

    func testSnapshotRightsCompositeMasksAndPrivateLinks() throws {
        let partial = try channel(adminBits:32 | 2)
        XCTAssertTrue(partial.has(.createPosts,actor:owner))
        XCTAssertFalse(partial.has(.createPosts,actor:admin))
        XCTAssertFalse(partial.has(.manageFollowers,actor:admin))
        XCTAssertFalse(partial.has(.editInfo,actor:follower))
        XCTAssertNotNil(partial.visibleInviteLink(to:admin))
        XCTAssertNil(partial.visibleInviteLink(to:follower))
        XCTAssertNil(partial.visibleInviteLink(to:outsider))
        let publicState = try channel(access:"PUBLIC")
        XCTAssertNotNil(publicState.visibleInviteLink(to:outsider))
        let permitted = try channel(options:["MEMBERS_CAN_SEE_PRIVATE_LINK":true])
        XCTAssertNotNil(permitted.visibleInviteLink(to:follower))
        XCTAssertNil(permitted.visibleInviteLink(to:outsider))
        XCTAssertFalse(String(reflecting:permitted).contains("invite-synthetic"))
        assertError(.malformed, try ProMaxChannelSnapshot.decode(
            ["id":chat,"type":"CHANNEL","owner":owner,"adminParticipants":["22":["permissions":true]]]))
        assertError(.malformed, try ProMaxChannelSnapshot.decode(["id":chat,"type":"CHAT"]))
        assertError(.malformed, try ProMaxChannelSnapshot.info(["chats":[["id":123,"type":"CHANNEL"]]],expectedID:chat))
    }

    func testManagementWireAndConfirmation() throws {
        let state = try channel()
        let planner = ProMaxChannelPlanner(snapshot:state,actorID:owner)
        let info = try planner.make(.updateInfo(title:" New ",description:"Details"))
        XCTAssertEqual(info.opcode,55)
        XCTAssertEqual(info.body["chatId"] as? Int,chat)
        XCTAssertEqual(info.body["theme"] as? String,"New")
        let upload = try planner.make(.photoUploadURL)
        XCTAssertEqual(upload.opcode,80)
        XCTAssertNil(upload.body["chatId"])
        XCTAssertEqual(upload.body["count"] as? Int,1)
        let photo = try planner.make(.setPhoto(token:"synthetic-token"))
        XCTAssertEqual(photo.body["photoToken"] as? String,"synthetic-token")
        XCTAssertFalse(String(reflecting:photo).contains("synthetic-token"))
        assertError(.confirmationRequired, try planner.make(.revokePrivateLink))
        let revoke = try planner.make(.revokePrivateLink,confirmed:true)
        XCTAssertEqual(revoke.opcode,55)
        XCTAssertEqual(revoke.body["revokePrivateLink"] as? Bool,true)
        let comments = try planner.make(.setComments(false),confirmed:true)
        XCTAssertEqual((comments.body["options"] as? [String:Bool])?["COMMENTS"],false)
        let join = try planner.make(.setJoinRequests(false),confirmed:true)
        XCTAssertEqual((join.body["options"] as? [String:Bool])?["JOIN_REQUEST"],false)
        let publicPlanner = ProMaxChannelPlanner(snapshot:try channel(access:"PUBLIC"),actorID:owner)
        assertError(.denied, try publicPlanner.make(.revokePrivateLink,confirmed:true))
        let subscriber = ProMaxChannelPlanner(snapshot:state,actorID:follower)
        assertError(.denied, try subscriber.make(.updateInfo(title:"x",description:"")))
    }

    func testRosterProofAndAdminRightsDoNotEscalate() throws {
        let state = try channel()
        let requester = 88
        let rows: Fields = ["members":[["contact":["id":requester,"names":[["type":"ONEME","name":"Synthetic"]]] as Fields]] as [Fields],
                            "marker":123]
        let right = try ProMaxChannelRoster.decode(rows,chatID:chat,kind:.joinRequest)
        let wrong = try ProMaxChannelRoster.decode(rows,chatID:chat-1,kind:.joinRequest)
        XCTAssertEqual(right.nextMarker,123)
        let denied = ProMaxChannelPlanner(snapshot:state,actorID:admin,rosters:[wrong])
        assertError(.denied, try denied.make(.approveRequests(ids:[requester],showHistory:true),confirmed:true))
        let manager = ProMaxChannelPlanner(snapshot:state,actorID:admin,rosters:[right])
        let approve = try manager.make(.approveRequests(ids:[requester],showHistory:false),confirmed:true)
        XCTAssertEqual(approve.opcode,77)
        XCTAssertEqual(approve.body["type"] as? String,"JOIN_REQUEST")
        XCTAssertEqual(approve.body["operation"] as? String,"add")
        XCTAssertEqual(approve.body["showHistory"] as? Bool,false)
        let decline = try manager.make(.declineRequests(ids:[requester]),confirmed:true)
        XCTAssertEqual(decline.body["operation"] as? String,"remove")
        assertError(.denied, try manager.make(.setAdmin(id:follower,rights:[.createPosts,.deletePosts]),confirmed:true))
        let grant = try manager.make(.setAdmin(id:follower,rights:[.createPosts]),confirmed:true)
        XCTAssertEqual(grant.body["permissions"] as? Int,288)
        XCTAssertEqual(grant.body["type"] as? String,"ADMIN")
        assertError(.malformed, try manager.make(.setAdmin(id:owner,rights:[.createPosts]),confirmed:true))
        assertError(.confirmationRequired, try manager.make(.removeSubscriber(id:follower)))
        let remove = try manager.make(.removeSubscriber(id:follower),confirmed:true)
        XCTAssertEqual(remove.body["cleanMsgPeriod"] as? Int,0)
        let ownerPlan = ProMaxChannelPlanner(snapshot:state,actorID:owner)
        assertError(.confirmationRequired, try ownerPlan.make(.transferOwner(id:admin)))
        let transfer = try ownerPlan.make(.transferOwner(id:admin),confirmed:true)
        XCTAssertEqual(transfer.body["changeOwnerId"] as? Int,admin)
        assertError(.denied, try ownerPlan.make(.removeSubscriber(id:admin),confirmed:true))
    }

    func testPublicationAndPostManagementDoNotCrossChat() throws {
        let plan = ProMaxChannelPlanner(snapshot:try channel(),actorID:owner)
        assertError(.confirmationRequired, try plan.make(.publish(text:"Post",clientID:-101,notify:true,scheduledTime:nil)))
        let post = try plan.make(.publish(text:"Post",clientID:-101,notify:false,scheduledTime:2000),
                                 confirmed:true,nowMillis:1000)
        let msg = try XCTUnwrap(post.body["message"] as? Fields)
        XCTAssertEqual(post.opcode,64)
        XCTAssertEqual(post.body["notify"] as? Bool,false)
        XCTAssertEqual((msg["delayedAttributes"] as? Fields)?["timeToFire"] as? Int,2000)
        XCTAssertEqual(msg["cid"] as? Int,-101)
        XCTAssertNil(post.body["postId"])
        XCTAssertNoThrow(try MaxFrame.pack(post.opcode, 1, post.body))
        XCTAssertEqual(try ProMaxChannelRequest.sentMessageID(["message":["id":"123"]]),.number(123))
        assertError(.malformed, try ProMaxChannelRequest.sentMessageID([:]))
        assertError(.denied, try ProMaxChannelRequest.sentMessageID(["error":"rejected","message":["id":123]]))
        let edit = try plan.make(.editPost(id:.number(123),text:"Edited"),confirmed:true)
        XCTAssertEqual(edit.opcode,67)
        let delete = try plan.make(.deletePosts(ids:[.number(123)]),confirmed:true)
        XCTAssertEqual(delete.opcode,66)
        XCTAssertEqual(delete.body["forMe"] as? Bool,false)
        XCTAssertEqual(delete.body["itemType"] as? String,"REGULAR")
        let pin = try plan.make(.pinPost(id:.number(123),notify:true),confirmed:true)
        XCTAssertEqual(pin.opcode,55)
        XCTAssertEqual(pin.body["pinMessageId"] as? Int,123)
        let unpin = try plan.make(.pinPost(id:nil,notify:false),confirmed:true)
        XCTAssertEqual(unpin.body["pinMessageId"] as? Int,0)
        assertError(.unsupported, try plan.make(.editPost(id:.text("opaque"),text:"x"),confirmed:true))
    }

    func testCommentsAreThreadScopedAndNoInventedStatisticsAPI() throws {
        let state = try channel()
        let member = ProMaxChannelPlanner(snapshot:state,actorID:follower)
        let counts = try member.make(.commentCounts(posts:[.number(123),.text("post-key")]))
        XCTAssertEqual(counts.opcode,91)
        XCTAssertEqual(counts.body["chatId"] as? Int,chat)
        let history = try member.make(.commentHistory(post:.text("post-key"),from:100,forward:30,backward:15))
        XCTAssertEqual(history.opcode,49)
        XCTAssertEqual(history.body["postId"] as? String,"post-key")
        let reply = try member.make(.sendComment(post:.number(123),text:"Comment",clientID:-12,
                                                  notify:true,replyTo:.number(99)),confirmed:true)
        XCTAssertEqual(reply.opcode,64)
        XCTAssertEqual(reply.body["postId"] as? Int,123)
        let message = try XCTUnwrap(reply.body["message"] as? Fields)
        XCTAssertEqual((message["link"] as? Fields)?["chatId"] as? Int,chat)
        XCTAssertEqual((message["link"] as? Fields)?["postId"] as? Int,123)
        XCTAssertEqual((message["link"] as? Fields)?["messageId"] as? Int,99)
        XCTAssertNoThrow(try MaxFrame.pack(reply.opcode,1,reply.body))
        let actual = try ProMaxChannelCommentCount.decode(["commentsInfoUpdates":[
            ["postId":"123","commentsInfo":["totalCount":"5"]]
        ]],expected:[.number(123)])
        XCTAssertEqual(actual.first?.count,5)
        let stranger = ProMaxChannelPlanner(snapshot:state,actorID:outsider)
        assertError(.denied, try stranger.make(.commentCounts(posts:[.number(123)])))
        let publicStranger = ProMaxChannelPlanner(snapshot:try channel(access:"PUBLIC"),actorID:outsider)
        XCTAssertNoThrow(try publicStranger.make(.commentCounts(posts:[.number(123)])))
        assertError(.denied, try publicStranger.make(.sendComment(post:.number(123),text:"x",clientID:-1,
                                                                 notify:true,replyTo:nil),confirmed:true))
    }

    func testReactionsAndMutationResponse() throws {
        let plan = ProMaxChannelPlanner(snapshot:try channel(),actorID:owner)
        let read = try plan.make(.reactionSettings)
        XCTAssertEqual(read.opcode,258)
        XCTAssertEqual(read.body["chatIds"] as? [Int],[chat])
        let set = try plan.make(.configureReactions(count:4,forbidden:["😃"]),confirmed:true)
        XCTAssertEqual(set.opcode,257)
        XCTAssertEqual(set.body["included"] as? Bool,false)
        XCTAssertEqual(set.body["reactionIds"] as? [String],["😃"])
        let settings = try ProMaxChannelReactionSettings.info(["chatReactionsSettings":[
            ["chatId":chat,"isActive":true,"count":4,"included":false,"reactionIds":["😃"]] as Fields
        ]],chatID:chat)
        XCTAssertEqual(settings.count,4)
        XCTAssertTrue(settings.enabled)
        XCTAssertNil(try ProMaxChannelSnapshot.mutation([:],expectedID:chat))
        assertError(.malformed, try ProMaxChannelSnapshot.mutation(["chat":["id":123,"type":"CHANNEL"]],expectedID:chat))
    }
}
