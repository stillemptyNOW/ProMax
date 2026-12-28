import XCTest
import UIKit
@testable import ProMax

final class ContactHeroPanTests: XCTestCase {
    private let compact = ContactHeroMotion.CoverHit(rect:CGRect(x:157,y:129,width:88,height:88),radius:44)
    private let start = CGPoint(x:201,y:194.12) // 0.74 of the actual compact frame

    private func admission(_ point:CGPoint? = nil,cover:ContactHeroMotion.CoverHit? = nil,
                           hasProfile:Bool = true,pinned:Bool = false) -> ContactHeroMotion.DragAdmission {
        .init(start:point ?? start,cover:cover ?? compact,informationStart:346,hasProfile:hasProfile,pinned:pinned)
    }

    private func trace(_ offsets:[CGSize]) throws -> ContactHeroMotion.PanProgress {
        var tracker = ContactHeroMotion.PanTracker()
        for value in offsets.dropLast() { tracker.sample(admission:admission(),translation:value) }
        return try XCTUnwrap(tracker.finish(start:start,translation:try XCTUnwrap(offsets.last)))
    }

    func testNativeRecognizerRejectsNavigationEdgesAndHorizontalStarts() {
        let bounds = CGRect(x:0,y:0,width:402,height:874)
        for x in [CGFloat(0),12,23,379,390,401] {
            XCTAssertFalse(ContactHeroMotion.permitsObserverTouch(CGPoint(x:x,y:180),windowBounds:bounds))
        }
        for x in [CGFloat(24),201,378] {
            XCTAssertTrue(ContactHeroMotion.permitsObserverTouch(CGPoint(x:x,y:180),windowBounds:bounds))
        }
        XCTAssertFalse(ContactHeroMotion.permitsObserverTouch(CGPoint(x:201,y:-1),windowBounds:bounds))
        XCTAssertFalse(ContactHeroMotion.permitsObserverTouch(CGPoint(x:CGFloat.nan,y:180),windowBounds:bounds))
        func accepts(_ translation:CGSize,_ velocity:CGSize = .zero) -> Bool {
            ContactHeroMotion.permitsNativePanStart(translation:translation,velocity:velocity)
        }
        XCTAssertFalse(accepts(CGSize(width:8,height:1),CGSize(width:0,height:500)))
        XCTAssertFalse(accepts(CGSize(width:8,height:8)))
        XCTAssertFalse(accepts(.zero,CGSize(width:500,height:0)))
        XCTAssertFalse(accepts(.zero,.zero))
        XCTAssertFalse(accepts(CGSize(width:CGFloat.nan,height:-20)))
        XCTAssertTrue(accepts(CGSize(width:1,height:-8)))
        XCTAssertTrue(accepts(CGSize(width:1,height:8)))
        XCTAssertTrue(accepts(.zero,CGSize(width:0,height:-500)))
    }

    func testContentPopArbitrationConsumesOnlyNonverticalAvatarPan() {
        func intent(_ lane:ContactHeroMotion.DragLane,_ delta:CGSize,_ velocity:CGSize = .zero,
                    protected:Bool = true) -> ContactHeroMotion.NativePanIntent {
            ContactHeroMotion.nativePanIntent(lane:lane,translation:delta,velocity:velocity,
                                               protectsContentPop:protected)
        }
        let sideways = CGSize(width:84,height:-9)
        XCTAssertEqual(intent(.avatar,sideways),.consumeAvatar)
        XCTAssertEqual(intent(.avatar,CGSize(width:8,height:8)),.consumeAvatar)
        XCTAssertEqual(intent(.avatar,.zero,CGSize(width:500,height:0)),.consumeAvatar)
        XCTAssertEqual(intent(.information,sideways),.ignore)
        XCTAssertEqual(intent(.ignored,sideways),.ignore)
        XCTAssertEqual(intent(.avatar,sideways,protected:false),.ignore)
        XCTAssertEqual(intent(.avatar,CGSize(width:0,height:-90)),.vertical)
        XCTAssertEqual(intent(.information,CGSize(width:0,height:100)),.vertical)
        XCTAssertEqual(intent(.avatar,.zero),.ignore)
        XCTAssertEqual(intent(.avatar,CGSize(width:CGFloat.nan,height:0)),.ignore)
        XCTAssertEqual(intent(.avatar,.zero,CGSize(width:0,height:CGFloat.infinity)),.ignore)
    }

    @MainActor func testContentPopLeasePreservesEdgeAndRestoresOriginalSetting() {
        let content=UIPanGestureRecognizer()
        let edge=UIScreenEdgePanGestureRecognizer()
        edge.edges = .left
        let lease=ContactProfileContentPopLease()
        XCTAssertTrue(content.isEnabled)
        XCTAssertTrue(edge.isEnabled)
        lease.acquire(content)
        XCTAssertTrue(lease.isHeld)
        XCTAssertFalse(content.isEnabled)
        XCTAssertTrue(edge.isEnabled)
        lease.acquire(content)
        lease.release()
        XCTAssertTrue(content.isEnabled)
        XCTAssertTrue(edge.isEnabled)
        XCTAssertFalse(lease.isHeld)
        content.isEnabled=false
        lease.acquire(content); lease.release()
        XCTAssertFalse(content.isEnabled,"A previously disabled recognizer must remain disabled")
    }

    @MainActor func testContentPopLeaseTransfersWithoutStaleRestoreOrCrossStackMutation() {
        let content=UIPanGestureRecognizer(),other=UIPanGestureRecognizer()
        let first=ContactProfileContentPopLease(),next=ContactProfileContentPopLease()
        first.acquire(content); next.acquire(content)
        XCTAssertFalse(first.isHeld)
        XCTAssertTrue(next.isHeld)
        first.release()
        XCTAssertFalse(content.isEnabled,"An older disappearing profile must not re-enable a newer lease")
        XCTAssertTrue(other.isEnabled)
        next.acquire(other)
        XCTAssertTrue(content.isEnabled)
        XCTAssertFalse(other.isEnabled)
        next.release()
        XCTAssertTrue(other.isEnabled)
        XCTAssertTrue(content.isEnabled)
    }

    @MainActor func testContentPopLeaseReacquiresAfterVisibilityCancellation() {
        let content=UIPanGestureRecognizer()
        let lease=ContactProfileContentPopLease()
        lease.appear(); lease.acquire(content); lease.disappear()
        XCTAssertFalse(lease.profileActive)
        XCTAssertTrue(content.isEnabled)
        lease.appear(); lease.acquire(content)
        XCTAssertTrue(lease.profileActive)
        XCTAssertFalse(content.isEnabled)
        // If the navigation system already re-enabled it, release must not
        // change its current setting or resurrect an old ownership record.
        content.isEnabled=true
        lease.release()
        XCTAssertTrue(content.isEnabled)
        XCTAssertFalse(lease.isHeld)
    }

    #if canImport(UIKit)
    @MainActor func testNativeMarkerConvertsActualCoverAndInformationFramesIntoTouchWindow() {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:402,height:874))
        let surface=UIView(frame:CGRect(x:12,y:116,width:378,height:724))
        window.addSubview(surface)
        let cover=UIView(frame:CGRect(x:145,y:9,width:88,height:88))
        let information=UIView(frame:CGRect(x:0,y:230,width:378,height:400))
        surface.addSubview(cover); surface.addSubview(information)
        let geometry=ContactHeroNativeHitGeometry()
        geometry.bind(cover,region:.cover,radius:44)
        geometry.bind(information,region:.information,radius:0)
        let hit=geometry.cover(in:window)
        XCTAssertEqual(hit.rect,CGRect(x:157,y:125,width:88,height:88))
        XCTAssertEqual(hit.radius,44)
        XCTAssertTrue(hit.contains(CGPoint(x:201,y:190.1)))
        XCTAssertFalse(hit.contains(CGPoint(x:157,y:125)))
        XCTAssertEqual(geometry.informationTop(in:window),346)
        let base=CGRect(x:0,y:0,width:402,height:874)
        XCTAssertFalse(ContactHeroMotion.permitsObserverTouch(CGPoint(x:2,y:190),windowBounds:base))
        XCTAssertTrue(ContactHeroMotion.permitsObserverTouch(CGPoint(x:201,y:190),windowBounds:base))
    }

    @MainActor func testNativeMarkerExpiryRejectsForeignWindowHiddenDetachedAndStaleUnbind() {
        let window=UIWindow(frame:CGRect(x:0,y:0,width:402,height:874))
        let foreign=UIWindow(frame:CGRect(x:0,y:0,width:402,height:874))
        let holder=UIView(frame:window.bounds)
        window.addSubview(holder)
        let old=UIView(frame:CGRect(x:157,y:125,width:88,height:88))
        let fresh=UIView(frame:CGRect(x:0,y:120,width:402,height:200))
        holder.addSubview(old); holder.addSubview(fresh)
        let geometry=ContactHeroNativeHitGeometry()
        geometry.bind(old,region:.cover,radius:44)
        geometry.bind(fresh,region:.cover,radius:0)
        geometry.unbind(old,region:.cover)
        XCTAssertEqual(geometry.cover(in:window).rect,fresh.frame)
        XCTAssertEqual(geometry.cover(in:foreign),.none)
        holder.isHidden=true
        XCTAssertEqual(geometry.cover(in:window),.none)
        holder.isHidden=false
        XCTAssertEqual(geometry.cover(in:window).rect,fresh.frame)
        fresh.removeFromSuperview()
        XCTAssertEqual(geometry.cover(in:window),.none)
        geometry.unbind(fresh,region:.cover)
        holder.addSubview(fresh)
        XCTAssertEqual(geometry.cover(in:window),.none)
        geometry.bind(fresh,region:.cover,radius:0)
        XCTAssertEqual(geometry.cover(in:window).rect,fresh.frame)
    }
    #endif

    func testNativeRecognizerSamplesUseTouchDownAdmissionAndFreshProgress() {
        // The UIKit adapter captures hit admission before the native pan or
        // interactive artwork moves; no SwiftUI GestureState lifecycle is used.
        let initial = admission()
        var sideways = ContactHeroMotion.PanProgress(admission:initial)
        sideways.record(CGSize(width:18,height:-2))
        sideways.record(CGSize(width:84,height:-9))
        XCTAssertEqual(sideways.axis,.rejected)
        XCTAssertFalse(sideways.coverSettles(expanded:false,predicted:.zero))

        // End/cancel releases the prior progress; the same touch-down location
        // can immediately begin a fresh valid pan with independent direction.
        var next = ContactHeroMotion.PanProgress(admission:initial)
        next.record(CGSize(width:0,height:-18))
        let moved = ContactHeroMotion.CoverHit(rect:CGRect(x:0,y:-30,width:402,height:120),radius:0)
        XCTAssertNotEqual(admission(cover:moved).lane,.avatar)
        next.record(CGSize(width:0,height:-90))
        XCTAssertNotEqual(next.token,sideways.token)
        XCTAssertEqual(next.admission.lane,.avatar)
        XCTAssertEqual(next.axis,.vertical)
        XCTAssertTrue(next.coverSettles(expanded:false,predicted:.zero))
    }

    func testNativeSidewaysCoordinatesAndNoReclassificationFromACurvingTrace() throws {
        let sideways = try trace([CGSize(width:17,height:-2),CGSize(width:42,height:-4),CGSize(width:84,height:-9)])
        XCTAssertEqual(sideways.axis,.rejected)
        XCTAssertEqual(sideways.coverDrag,0)
        XCTAssertFalse(sideways.coverSettles(expanded:false,predicted:CGSize(width:0,height:-300)))
        XCTAssertTrue(sideways.coverSettles(expanded:true,predicted:CGSize(width:0,height:300)))

        let bent = try trace([CGSize(width:24,height:-3),CGSize(width:52,height:-12),CGSize(width:35,height:-96)])
        XCTAssertEqual(bent.axis,.rejected,"A later vertical sample must not relabel an already horizontal pan")
        XCTAssertFalse(bent.coverSettles(expanded:false,predicted:CGSize(width:10,height:-160)))
        // The unlatched baseline's final-sample classifier would toggle here.
        XCTAssertTrue(ContactHeroMotion.settle(expanded:false,
            drag:ContactHeroMotion.verticalCoverDrag(bent.translation),predicted:-160))
    }

    func testNativeUpwardAndReverseDownwardRetainTheirOwnAxisAcrossSampleNoise() throws {
        let up = try trace([CGSize(width:2,height:-9),CGSize(width:3,height:-18),
                            CGSize(width:7,height:-51),CGSize(width:0,height:-90)])
        XCTAssertEqual(up.axis,.vertical); XCTAssertEqual(up.coverDrag,-90)
        XCTAssertTrue(up.coverSettles(expanded:false,predicted:CGSize(width:12,height:-105)))
        let down = try trace([CGSize(width:0,height:17),CGSize(width:3,height:45),CGSize(width:0,height:100)])
        XCTAssertEqual(down.axis,.vertical); XCTAssertEqual(down.coverDrag,100)
        XCTAssertFalse(down.coverSettles(expanded:true,predicted:CGSize(width:0,height:125)))
    }

    func testDiagonalAndVerticalThenSidewaysAndNonFiniteRemainHarmless() throws {
        let diagonal = try trace([CGSize(width:12,height:-12),CGSize(width:42,height:-48),CGSize(width:0,height:-100)])
        XCTAssertEqual(diagonal.axis,.rejected); XCTAssertFalse(diagonal.coverSettles(expanded:false,predicted:.zero))
        let lateralEnd = try trace([CGSize(width:2,height:-20),CGSize(width:10,height:-80),CGSize(width:90,height:-9)])
        XCTAssertEqual(lateralEnd.axis,.vertical); XCTAssertEqual(lateralEnd.coverDrag,0)
        XCTAssertFalse(lateralEnd.coverSettles(expanded:false,predicted:CGSize(width:0,height:-200)))
        let invalid = try trace([CGSize(width:1,height:-20),CGSize(width:CGFloat.nan,height:-100),CGSize(width:0,height:-100)])
        XCTAssertEqual(invalid.axis,.rejected); XCTAssertFalse(invalid.coverSettles(expanded:false,predicted:.zero))
        let tiny = try trace([CGSize(width:0,height:-5),CGSize(width:0,height:-9)])
        XCTAssertEqual(tiny.axis,.pending); XCTAssertFalse(tiny.coverSettles(expanded:false,predicted:CGSize(width:0,height:-900)))
    }

    func testLaneCapturedBeforeTheArtworkOrInformationMoves() throws {
        var track = ContactHeroMotion.PanTracker()
        let fixed = track.sample(admission:admission(),translation:CGSize(width:2,height:-20))
        let moved = ContactHeroMotion.CoverHit(rect:CGRect(x:0,y:-30,width:402,height:120),radius:0)
        let reread = admission(cover:moved)
        XCTAssertNotEqual(reread.lane,.avatar)
        let next = track.sample(admission:reread,translation:CGSize(width:1,height:-60))
        XCTAssertEqual(next.token,fixed.token)
        XCTAssertEqual(next.admission.lane,.avatar)
        let end = try XCTUnwrap(track.finish(start:start,translation:CGSize(width:0,height:-90)))
        XCTAssertTrue(end.coverSettles(expanded:false,predicted:.zero))
        XCTAssertNil(track.active)
    }

    func testCancelledPanNeverCommitsAndLateCancellationCannotClearSameStartNextPan() throws {
        var track = ContactHeroMotion.PanTracker()
        let first = track.sample(admission:admission(),translation:CGSize(width:0,height:-80))
        track.cancel(token:first.token)
        XCTAssertNil(track.active)
        XCTAssertNil(track.finish(start:start,translation:CGSize(width:0,height:-150)),"Cancellation must not recreate admission")
        let second = track.sample(admission:admission(),translation:CGSize(width:18,height:1))
        XCTAssertNotEqual(second.token,first.token)
        track.cancel(token:first.token)
        XCTAssertEqual(track.active?.token,second.token,"Delayed cleanup must not erase a newer gesture from the same point")
        XCTAssertNil(track.finish(start:CGPoint(x:300,y:300),translation:CGSize(width:0,height:-90)))
        let end = try XCTUnwrap(track.finish(start:start,translation:CGSize(width:18,height:1)))
        XCTAssertFalse(end.coverSettles(expanded:false,predicted:CGSize(width:0,height:-150)))
        XCTAssertNil(track.finish(start:start,translation:CGSize(width:18,height:1)))
    }

    func testASecondGestureBeforeDeferredCleanupHasFreshAxisEvenAtIdenticalStart() throws {
        var track = ContactHeroMotion.PanTracker()
        let old = track.sample(admission:admission(),translation:CGSize(width:18,height:1))
        track.retire(token:old.token)
        let fresh = track.sample(admission:admission(),translation:CGSize(width:1,height:-20))
        XCTAssertNotEqual(fresh.token,old.token)
        XCTAssertEqual(fresh.axis,.vertical)
        track.cancel(token:old.token)
        let ended = try XCTUnwrap(track.finish(start:start,translation:CGSize(width:0,height:-90)))
        XCTAssertTrue(ended.coverSettles(expanded:false,predicted:.zero))
    }

    func testSuccessfulEndCanArriveAfterGestureStateRetirementBeforeCleanup() throws {
        var track = ContactHeroMotion.PanTracker()
        let active = track.sample(admission:admission(),translation:CGSize(width:0,height:-30))
        track.retire(token:active.token)
        let completed = try XCTUnwrap(track.finish(start:start,translation:CGSize(width:0,height:-90)))
        XCTAssertTrue(completed.coverSettles(expanded:false,predicted:.zero))
        track.cancel(token:active.token)
        XCTAssertNil(track.active)
    }

    func testOnlyARealTapInsideTheUnobscuredCoverCanToggle() {
        func accepted(_ point:CGPoint,profile:Bool = true,pinned:Bool = false) -> Bool {
            ContactHeroMotion.coverTap(at:point,cover:compact,hasProfile:profile,pinned:pinned)
        }
        XCTAssertTrue(accepted(start))
        XCTAssertFalse(accepted(CGPoint(x:158,y:130)))
        XCTAssertFalse(accepted(CGPoint(x:201,y:316)))
        XCTAssertFalse(accepted(CGPoint(x:201,y:390)))
        XCTAssertFalse(accepted(start,profile:false)); XCTAssertFalse(accepted(start,pinned:true))
        XCTAssertFalse(accepted(CGPoint(x:CGFloat.nan,y:131)))
    }

    func testInformationAndIgnoredLanesDoNotDriveTheCoverEvenWithVerticalTravel() {
        for point in [CGPoint(x:201,y:300),CGPoint(x:201,y:400)] {
            var tracker = ContactHeroMotion.PanTracker()
            let preview = tracker.sample(admission:admission(point),translation:CGSize(width:0,height:-90))
            XCTAssertNotEqual(preview.admission.lane,.avatar)
            XCTAssertEqual(preview.axis,.vertical)
            XCTAssertEqual(preview.coverDrag,0)
            XCTAssertFalse(preview.coverSettles(expanded:false,predicted:CGSize(width:0,height:-200)))
        }
    }
}
