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

    func testExpandedCoverKeepsRealFourPointSafetyGutter() {
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:0),8)
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:0.5),6)
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:1),4)
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:5),4)
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:-1),8)
        XCTAssertEqual(ContactHeroMotion.topPadding(expansion:.nan),8)
    }

    func testReleaseThresholdSupportsReverseGesture() {
        XCTAssertTrue(ContactHeroMotion.settle(expanded:false,drag:90,predicted:110))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:15,predicted:20))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:true,drag:-90,predicted:-110))
        XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:-15,predicted:-20))
    }

    func testAvatarUpToOpenDownToCloseAndGuardAgainstAccidentalDrags() {
        let up = ContactHeroMotion.verticalCoverDrag(CGSize(width:8,height:-75))
        let down = ContactHeroMotion.verticalCoverDrag(CGSize(width:8,height:75))
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:false,drag:up,pull:0,instant:false),0.5)
        XCTAssertEqual(ContactHeroMotion.expansion(expanded:true,drag:down,pull:0,instant:false),0.5)
        XCTAssertTrue(ContactHeroMotion.settle(expanded:false,drag:up,predicted:-110))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:true,drag:down,predicted:110))
        for drag in [CGSize(width:120,height:-80),CGSize(width:100,height:10),
                     CGSize(width:CGFloat.nan,height:90),CGSize(width:0,height:CGFloat.infinity)] {
            let actual = ContactHeroMotion.verticalCoverDrag(drag)
            XCTAssertEqual(actual,0)
            XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:actual,predicted:-900))
            XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:actual,predicted:900))
        }
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:-20,predicted:-900))
        XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:30,predicted:-900))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:30,predicted:900))
        XCTAssertFalse(ContactHeroMotion.settle(expanded:false,drag:.nan,predicted:100))
        XCTAssertTrue(ContactHeroMotion.settle(expanded:true,drag:.infinity,predicted:100))
    }

    func testAncestorPanAdmissionUsesOnlyTheActualAvatarHitArea() {
        let compact=ContactHeroMotion.CoverHit(rect:CGRect(x:157,y:9,width:88,height:88),radius:44)
        func lane(_ start:CGPoint,cover:ContactHeroMotion.CoverHit = compact,
                  information:CGFloat = 226,profile:Bool = true,pinned:Bool = false) -> ContactHeroMotion.DragLane {
            ContactHeroMotion.DragAdmission(start:start,cover:cover,informationStart:information,
                hasProfile:profile,pinned:pinned).lane
        }
        XCTAssertEqual(lane(CGPoint(x:201,y:74)),.avatar)
        XCTAssertEqual(lane(CGPoint(x:158,y:10)),.ignored,"Invisible round corner isn't a target")
        XCTAssertEqual(lane(CGPoint(x:201,y:210)),.ignored,"Profile buttons are neither avatar nor the information pan")
        XCTAssertEqual(lane(CGPoint(x:201,y:270)),.information)
        XCTAssertEqual(lane(CGPoint(x:201,y:74),pinned:true),.information)
        XCTAssertEqual(lane(CGPoint(x:201,y:74),profile:false),.ignored)
        XCTAssertEqual(lane(CGPoint(x:CGFloat.nan,y:74)),.ignored)
        XCTAssertEqual(lane(CGPoint(x:201,y:74),cover:.none),.ignored)

        let expanded=ContactHeroMotion.CoverHit(rect:CGRect(x:0,y:5,width:402,height:170),radius:0)
        XCTAssertEqual(lane(CGPoint(x:5,y:10),cover:expanded),.avatar)
        XCTAssertEqual(lane(CGPoint(x:201,y:210),cover:expanded),.ignored,
                       "Expanded art below its actual hit area must not steal action buttons")
    }

    func testAdmissionKeepsTheOriginalLaneAcrossMovingArtworkAndScrollBounce() {
        let start=CGPoint(x:201,y:74)
        let hit=ContactHeroMotion.CoverHit(rect:CGRect(x:157,y:9,width:88,height:88),radius:44)
        let captured=ContactHeroMotion.DragAdmission(start:start,cover:hit,informationStart:226,
            hasProfile:true,pinned:false)
        let moved=ContactHeroMotion.CoverHit(rect:CGRect(x:0,y:-200,width:402,height:170),radius:0)
        let reread=ContactHeroMotion.DragAdmission(start:start,cover:moved,informationStart:55,
            hasProfile:true,pinned:false)
        XCTAssertEqual(captured.lane,.avatar)
        XCTAssertEqual(reread.lane,.information,"Reclassification after scrolling would steal the avatar pan")
        XCTAssertEqual(ContactHeroMotion.settle(expanded:false,
            drag:ContactHeroMotion.verticalCoverDrag(CGSize(width:8,height:-90)),
            predicted:ContactHeroMotion.verticalCoverDrag(CGSize(width:8,height:-115))),true)
    }

    func testPinnedTitleOnlyBecomesActionableAtVisibleThreshold() {
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:0))
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:0.84))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:0.85))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:1))
        XCTAssertFalse(ContactHeroMotion.titleActionable(visibility:.nan))
        XCTAssertTrue(ContactHeroMotion.titleActionable(visibility:ContactHeroMotion.titleVisibility(offset:-500,headerHeight:250,instant:true)))
    }

    func testShortProfilePinRequiresRealVerticalSwipeAndInsufficientNativeTravel() {
        // Typical short profile: a 230pt hero and 190pt of real data in
        // a 750pt viewport. No fabricated extra rows or scroll content.
        func transition(x:CGFloat = 0,y:CGFloat = -120,viewport:CGFloat = 750,
                        hero:CGFloat = 230,content:CGFloat = 190,
                        pinned:Bool = false,offset:CGFloat = 0) -> ContactHeroMotion.ShortProfileTransition {
            ContactHeroMotion.shortProfileTransition(pinned:pinned,dragX:x,dragY:y,
                viewportHeight:viewport,heroHeight:hero,contentHeight:content,offset:offset)
        }
        XCTAssertEqual(transition(),.pin)
        XCTAssertEqual(transition(viewport:420,content:210),.pin,
                       "Slightly scrollable profiles still cannot reach the actual pinned-title threshold")
        XCTAssertEqual(transition(viewport:420,content:500),.unchanged,
                       "Long/dynamic-type content must keep native scrolling")
        XCTAssertEqual(transition(x:100,y:-120),.unchanged)
        XCTAssertEqual(transition(y:-30),.unchanged)
        XCTAssertEqual(transition(y:120),.unchanged)
        XCTAssertEqual(transition(viewport:0),.unchanged)
        XCTAssertEqual(transition(content:0),.unchanged)
        XCTAssertEqual(transition(hero:0),.unchanged)
        XCTAssertEqual(transition(y:.nan),.unchanged)
        XCTAssertEqual(transition(y:120,pinned:true,offset:0),.restore)
        XCTAssertEqual(transition(y:120,pinned:true,offset:-30),.unchanged,
                       "Restore only at the top; do not jump over scrolled data")
        XCTAssertEqual(transition(y:-120,pinned:true),.unchanged)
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
