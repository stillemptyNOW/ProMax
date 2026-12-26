import XCTest
@testable import ProMax

final class ContactHeroMotionTests: XCTestCase {
    func testExpansionProgressIsContinuousAndBounded() {
        let collapsed = ContactHeroMotion.expansion(expanded:false,drag:0,pull:0,instant:false)
        let middle = ContactHeroMotion.expansion(expanded:false,drag:75,pull:0,instant:false)
        let expanded = ContactHeroMotion.expansion(expanded:false,drag:900,pull:0,instant:false)
        XCTAssertEqual(collapsed,0)
        XCTAssertEqual(middle,0.5)
        XCTAssertEqual(expanded,1)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:false,drag:0,pull:60,instant:false),0.5)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-75,pull:0,instant:false),0.5)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-900,pull:0,instant:false),0)
    }

    func testReleaseThresholdSupportsReverseGesture() {
        XCTAssertTrue(ContactHeroMotion.settle(expanded:false,drag:90,predicted:110))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:15,predicted:20))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:true,drag:-90,predicted:-110))
        XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:-15,predicted:-20))
    }

    func testPinnedTitleOnlyBecomesActionableAtVisibleThreshold() {
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:0))
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:0.84))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:0.85))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:1))
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:.nan))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:true)))
    }

    func testReduceMotionUsesDiscreteStatesAndTitleClamps() {
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:false,drag:150,pull:120,instant:true),0)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:-150,pull:0,instant:true),1)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:100,headerHeight:250,instant:false),0)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:false),1)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-110,headerHeight:250,instant:true),0)
        XCTAssertEqual(ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:true),1)
        XCTAssertEqual(ContactHeroMotion.mix(106,400,0.5),253)
    }
}

/// The actual authenticated draft-room generation is the profile route lease.
/// A stage that momentarily remains ready during reconnect is not authority.
final class ConversationProfileDestinationTests: XCTestCase {
    private func dialog(peer:Int?, verified:Bool = true) -> RemoteChat {
        RemoteChat(id:41,peer:peer,title:"Чат",preview:"",time:0,unread:0,muted:false,
                   knownMetadata:verified ? [.peer] : [])
    }

    private func authorize(_ viewed:RemoteChat, room:NativeDraftSendLedger.Room?,
                           ledger:NativeDraftSendLedger, live:RemoteChat?,
                           owner:Int = 1, ready:Bool = true) -> ConversationProfileDestination? {
        ConversationProfileDestination.authorized(
            visibleChat:viewed,viewRoom:room,currentRoom:ledger.room(chat:viewed.id),
            currentChat:live,owner:owner,ready:ready)
    }

    func testSameAccountReconnectRejectsQueuedOldGenerationEvenWhenStageReady() throws {
        var ledger = NativeDraftSendLedger()
        let viewed = dialog(peer:2)
        ledger.ready(account:1,generation:7)
        let oldRoom = try XCTUnwrap(ledger.open(chat:viewed.id,restored:""))
        let oldRoute = try XCTUnwrap(authorize(viewed,room:oldRoom,ledger:ledger,live:viewed))
        XCTAssertEqual(oldRoute.room,oldRoom)
        XCTAssertEqual(oldRoute.peer,2)

        // close() invalidates the ledger before MaxSession's stage changes.
        ledger.disconnected(generation:7)
        XCTAssertNil(authorize(viewed,room:oldRoom,ledger:ledger,live:viewed,ready:true))

        ledger.ready(account:1,generation:8)
        let newRoom = try XCTUnwrap(ledger.open(chat:viewed.id,restored:""))
        XCTAssertNil(authorize(viewed,room:oldRoom,ledger:ledger,live:viewed,ready:true))
        let newRoute = try XCTUnwrap(authorize(viewed,room:newRoom,ledger:ledger,live:viewed))
        XCTAssertNotEqual(newRoute,oldRoute,"A stale queued tap must never compare equal to the new authorized route")
        XCTAssertEqual(newRoute.room.generation,8)
    }

    func testProfileRouteRejectsChangedUnverifiedMissingPeerAndOwner() throws {
        var ledger = NativeDraftSendLedger()
        let viewed = dialog(peer:2)
        ledger.ready(account:1,generation:7)
        let room = try XCTUnwrap(ledger.open(chat:viewed.id,restored:""))
        XCTAssertNotNil(authorize(viewed,room:room,ledger:ledger,live:viewed))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:dialog(peer:3)))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:dialog(peer:2,verified:false)))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:dialog(peer:nil)))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:nil))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:viewed,ready:false))

        let otherChat = RemoteChat(id:42,peer:2,title:"Другой чат",preview:"",time:0,unread:0,muted:false,
                                   knownMetadata:[.peer])
        let otherRoom = try XCTUnwrap(ledger.open(chat:otherChat.id,restored:""))
        XCTAssertNil(authorize(viewed,room:otherRoom,ledger:ledger,live:viewed))
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:otherChat))

        ledger.ready(account:9,generation:8)
        _ = ledger.open(chat:viewed.id,restored:"")
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:viewed,owner:9))
        ledger.signOut()
        XCTAssertNil(authorize(viewed,room:room,ledger:ledger,live:viewed,owner:0))
    }
}
