import SwiftUI

struct MaxContactMetadataRows: View {
    let id: Int
    let registeredAt: Date?
    var phone: String? = nil
    var about: String? = nil
    let canCopy: () -> Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                guard canCopy() else { return }
                UIPasteboard.general.string = String(id)
            } label: {
                HStack {
                    Text("ID MAX")
                    Spacer()
                    Text(String(id)).monospacedDigit()
                    Image(systemName: "doc.on.doc")
                }
                .foregroundStyle(.primary)
            }.accessibilityLabel("Скопировать ID MAX \(id)")
                .accessibilityIdentifier("profile-id-copy")
            if let registeredAt {
                let date = registeredAt.formatted(date:.numeric,time:.omitted)
                HStack(alignment:.firstTextBaseline,spacing:10) {
                    Text("Дата регистрации")
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:4)
                    Text(date).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                // Expose the real server date as a labelled, readable value.
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(Text("Дата регистрации"))
                .accessibilityValue(Text(date))
                .accessibilityIdentifier("profile-registration-date")
            }
            if let phone {
                Button {
                    guard canCopy() else { return }
                    UIPasteboard.general.string = phone
                } label: {
                    HStack { Text("Телефон"); Spacer(); Text(verbatim:phone).monospacedDigit(); Image(systemName:"doc.on.doc") }
                        .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("profile-phone-copy")
            }
            if let about {
                VStack(alignment:.leading,spacing:4) {
                    Text("О себе").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim:about).fixedSize(horizontal:false,vertical:true)
                }
                .accessibilityIdentifier("profile-about")
            }
        }
    }
}

// The interpolation is pure and bounded; scroll offset never becomes identity data.
enum ContactHeroMotion {
    static func clamp(_ value:CGFloat) -> CGFloat {
        value.isFinite ? min(1,max(0,value)) : 0
    }

    enum DragLane: Equatable { case avatar, information, ignored }

    struct CoverHit: Equatable {
        let rect: CGRect
        let radius: CGFloat

        static let none = CoverHit(rect:.null,radius:0)

        func contains(_ point:CGPoint) -> Bool {
            guard !rect.isNull,!rect.isInfinite,!rect.isEmpty,
                  rect.contains(point),radius.isFinite else { return false }
            // Respect the actual rounded artwork/button, not invisible corners
            // of its bounding box. The expanded cover uses a smaller radius.
            let r = min(max(0,radius),rect.width/2,rect.height/2)
            let dx = max(0,rect.minX+r-point.x,point.x-(rect.maxX-r))
            let dy = max(0,rect.minY+r-point.y,point.y-(rect.maxY-r))
            return dx*dx+dy*dy <= r*r
        }
    }

    struct DragAdmission: Equatable {
        let start: CGPoint
        let lane: DragLane

        init(start:CGPoint,cover:CoverHit,informationStart:CGFloat,hasProfile:Bool,pinned:Bool) {
            self.start=start
            guard hasProfile,start.x.isFinite,start.y.isFinite else { lane = .ignored; return }
            if !pinned,cover.contains(start) { lane = .avatar }
            else if pinned || (informationStart.isFinite && start.y >= informationStart) { lane = .information }
            else { lane = .ignored }
        }
    }

    // Direction belongs to the physical pan, not its final sample. Once a
    // horizontal or diagonal drag wins, a later bend or bad momentum estimate
    // must not reinterpret it as an avatar action. Keep the original hit lane.
    enum PanAxis: Equatable { case pending, vertical, rejected }

    struct PanProgress: Equatable {
        let admission: DragAdmission
        let token = UUID()
        private(set) var axis: PanAxis = .pending
        private(set) var translation: CGSize = .zero

        mutating func record(_ value: CGSize) {
            translation = value
            let x = value.width, y = value.height
            guard x.isFinite,y.isFinite else { axis = .rejected; return }
            if axis == .pending, hypot(x,y) >= 16 {
                axis = abs(y) > abs(x)*1.25 ? .vertical : .rejected
            }
        }

        var coverDrag: CGFloat {
            guard admission.lane == .avatar,axis == .vertical else { return 0 }
            return verticalCoverDrag(translation)
        }

        func coverSettles(expanded:Bool,predicted:CGSize) -> Bool {
            settle(expanded:expanded,drag:coverDrag,predicted:verticalCoverDrag(predicted))
        }
    }

    struct PanTracker {
        private(set) var active: PanProgress?
        private var retiringToken: UUID?

        @discardableResult
        mutating func sample(admission:DragAdmission,translation:CGSize) -> PanProgress {
            var progress: PanProgress
            if let current = active,current.admission.start == admission.start,current.token != retiringToken {
                progress = current
            } else {
                progress = PanProgress(admission:admission)
            }
            progress.record(translation)
            active = progress
            retiringToken = nil
            return progress
        }

        // SwiftUI resets GestureState on successful completion and cancellation.
        // Mark that exact incarnation retiring before deferred cleanup;
        // onEnded may still consume it, but a new pan never inherits its axis.
        mutating func retire(token:UUID) {
            if active?.token == token { retiringToken = token }
        }

        mutating func finish(start:CGPoint,translation:CGSize) -> PanProgress? {
            guard var progress = active,progress.admission.start == start else { return nil }
            active = nil
            retiringToken = nil
            progress.record(translation)
            return progress
        }

        mutating func cancel(token:UUID) {
            if active?.token == token { active = nil; retiringToken = nil }
        }
    }

    static func coverTap(at point:CGPoint,cover:CoverHit,hasProfile:Bool,pinned:Bool) -> Bool {
        hasProfile && !pinned && cover.contains(point)
    }

    // Only the avatar owns this gesture. Swiping the surrounding information
    // remains normal scrolling. Measure in the stable viewport, not in the
    // animated artwork's shrinking/growing coordinate system.
    static func verticalCoverDrag(_ translation:CGSize) -> CGFloat {
        let x = translation.width, y = translation.height
        guard x.isFinite, y.isFinite, abs(y) > abs(x)*1.25 else { return 0 }
        return y
    }

    // Reserve both native screen edges for navigation (including RTL).
    // Only the custom observer is excluded; native scrolling still works.
    static func permitsObserverTouch(_ point:CGPoint,windowBounds:CGRect) -> Bool {
        guard point.x.isFinite,point.y.isFinite,windowBounds.contains(point) else { return false }
        let edge: CGFloat = 24
        return point.x >= windowBounds.minX+edge && point.x <= windowBounds.maxX-edge
    }

    // Reject horizontal recognizers before UIKit begins them, rather than
    // merely suppressing the eventual cover action. At this point UIKit may
    // provide zero translation; only then use its initial velocity.
    static func permitsNativePanStart(translation:CGSize,velocity:CGSize) -> Bool {
        guard translation.width.isFinite,translation.height.isFinite else { return false }
        let direction = translation == .zero ? velocity : translation
        return verticalCoverDrag(direction) != 0
    }

    enum NativePanIntent: Equatable { case ignore, vertical, consumeAvatar }

    // iOS 26's full-content back pan competes with horizontal avatar
    // movement. Claim only the avatar's nonvertical drag without ever
    // changing artwork state. Information and screen-edge gestures remain
    // available to navigation; older systems retain the vertical-only path.
    static func nativePanIntent(lane:DragLane,translation:CGSize,velocity:CGSize,
                                protectsContentPop:Bool) -> NativePanIntent {
        guard lane != .ignored,translation.width.isFinite,translation.height.isFinite else { return .ignore }
        let direction = translation == .zero ? velocity : translation
        guard direction.width.isFinite,direction.height.isFinite,direction != .zero else { return .ignore }
        if permitsNativePanStart(translation:translation,velocity:velocity) { return .vertical }
        return protectsContentPop && lane == .avatar ? .consumeAvatar : .ignore
    }

    static func expansion(expanded:Bool,drag:CGFloat,pull:CGFloat,instant:Bool) -> CGFloat {
        if instant { return expanded ? 1 : 0 }
        let direct = clamp(abs(drag)/150)
        return expanded ? 1-direct : max(direct,clamp(pull/120))
    }

    // Up opens the compact avatar; down closes the open cover. Preserve the
    // existing down-to-open and up-to-close gestures as well as button taps.
    // A fast estimate alone must never turn a tiny or sideways move into a toggle.
    static func settle(expanded:Bool,drag:CGFloat,predicted:CGFloat) -> Bool {
        guard drag.isFinite, abs(drag) >= 24 else { return expanded }
        let travel = abs(drag)
        let continues = predicted.isFinite && predicted.sign == drag.sign
        let extra = continues ? min(travel,max(0,abs(predicted)-travel)) : 0
        return travel + 0.3*extra >= 75 ? !expanded : expanded
    }

    enum ShortProfileTransition: Equatable { case unchanged, pin, restore }

    // Some profiles genuinely have only a few MAX metadata rows. A scroll
    // view cannot consume a full hero's travel on that content; let the
    // user's vertical information-area swipe fold the actual hero instead
    // of manufacturing scrollable empty space. Large profiles scroll normally.
    static func shortProfileTransition(pinned:Bool,dragX:CGFloat,dragY:CGFloat,
                                       viewportHeight:CGFloat,heroHeight:CGFloat,
                                       contentHeight:CGFloat,offset:CGFloat) -> ShortProfileTransition {
        guard [dragX,dragY,viewportHeight,heroHeight,contentHeight,offset].allSatisfy(\.isFinite),
              viewportHeight > 0, contentHeight > 0,
              abs(dragY) >= 64, abs(dragY) > abs(dragX)*1.5 else { return .unchanged }
        if pinned {
            return dragY > 0 && offset >= -3 ? .restore : .unchanged
        }
        guard heroHeight > 0, dragY < 0 else { return .unchanged }
        let naturalTravel = max(0,heroHeight+contentHeight+1-viewportHeight)
        let titleTravel = 52+0.85*max(64,heroHeight-116)
        return naturalTravel+2 < titleTravel ? .pin : .unchanged
    }

    static func titleVisibility(offset:CGFloat,headerHeight:CGFloat,instant:Bool) -> CGFloat {
        let visibility = clamp((-offset-52) / max(64,headerHeight-116))
        return instant ? (visibility >= 0.85 ? 1 : 0) : visibility
    }

    static func titleActionable(visibility:CGFloat) -> Bool {
        clamp(visibility) >= 0.85
    }

    // Keep an actual 4pt vertical safety gutter at full expansion (the
    // previous cover began at y117 while the safe viewport began at y120).
    // The decorative top color bridges the gutter; it is not blank content.
    static func topPadding(expansion:CGFloat) -> CGFloat { 8-4*clamp(expansion) }

    static func mix(_ a:CGFloat,_ b:CGFloat,_ progress:CGFloat) -> CGFloat {
        a + (b-a)*clamp(progress)
    }
}

// A profile owns at most one public full-content navigation recognizer.
// Preserve its prior setting and transfer ownership if SwiftUI overlaps two
// profile mounts. Never touch the independent leading-edge back recognizer.
@MainActor
final class ContactProfileContentPopLease: ObservableObject {
    @MainActor private final class Entry {
        weak var recognizer: UIGestureRecognizer?
        var owner: UUID
        let originallyEnabled: Bool
        init(_ recognizer:UIGestureRecognizer,owner:UUID) {
            self.recognizer=recognizer; self.owner=owner
            self.originallyEnabled=recognizer.isEnabled
        }
    }
    private static var entries: [ObjectIdentifier:Entry] = [:]
    private let owner = UUID()
    private weak var recognizer: UIGestureRecognizer?
    private(set) var profileActive = false

    func appear() { profileActive=true }
    func disappear() { profileActive=false; release() }

    var isHeld: Bool {
        guard let recognizer else { return false }
        let entry=Self.entries[ObjectIdentifier(recognizer)]
        return entry?.recognizer === recognizer && entry?.owner == owner && !recognizer.isEnabled
    }

    func acquire(_ target:UIGestureRecognizer) {
        if recognizer !== target { release() }
        Self.entries=Self.entries.filter { $0.value.recognizer != nil }
        let key=ObjectIdentifier(target)
        if let entry=Self.entries[key],entry.recognizer === target {
            entry.owner=owner
        } else {
            Self.entries[key]=Entry(target,owner:owner)
        }
        recognizer=target
        if target.isEnabled { target.isEnabled=false }
    }

    func release() {
        defer { recognizer=nil }
        guard let recognizer else { return }
        let key=ObjectIdentifier(recognizer)
        guard let entry=Self.entries[key],entry.recognizer === recognizer,entry.owner == owner else { return }
        Self.entries.removeValue(forKey:key)
        // Do not undo a change already made by the system or another owner.
        if !recognizer.isEnabled && entry.originallyEnabled { recognizer.isEnabled=true }
        profileNavigationTrace("profile lease release original=\(entry.originallyEnabled) current=\(recognizer.isEnabled)")
    }
}

// Bounded, synthetic-fixture-only diagnostics; never record identity,
// coordinates, view names, contacts or live-user data.
private func profileNavigationTrace(_ message:String) {
    #if DEBUG && targetEnvironment(simulator)
    guard ScreenshotFixture.active,
          let cache=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first else { return }
    let file=cache.appendingPathComponent("ProMax-ProfileNavigationTrace.txt")
    var bytes=(try? Data(contentsOf:file)) ?? Data()
    bytes.append(Data((message+"\n").utf8))
    try? Data(bytes.suffix(16000)).write(to:file,options:.atomic)
    #endif
}

// Use real UIKit marker geometry in the very same window as the touch.
// Neither marker intercepts touches nor participates in accessibility.
@MainActor
final class ContactHeroNativeHitGeometry: ObservableObject {
    enum Region { case cover, information }
    private weak var coverView: UIView?
    private weak var informationView: UIView?
    private var coverRadius: CGFloat = 0

    func bind(_ view:UIView,region:Region,radius:CGFloat) {
        switch region {
        case .cover: coverView=view; coverRadius=radius
        case .information: informationView=view
        }
    }

    func unbind(_ view:UIView,region:Region) {
        switch region {
        case .cover: if coverView === view { coverView=nil }
        case .information: if informationView === view { informationView=nil }
        }
    }

    private func frame(_ view:UIView?,in window:UIWindow) -> CGRect? {
        guard let view,view.window === window,!view.bounds.isEmpty,!view.bounds.isInfinite,
              !view.bounds.isNull else { return nil }
        var ancestor:UIView?=view
        while let current=ancestor {
            if current === window { break }
            guard !current.isHidden else { return nil }
            ancestor=current.superview
        }
        let rect=view.convert(view.bounds,to:window)
        guard !rect.isEmpty,!rect.isInfinite,!rect.isNull,
              rect.minX.isFinite,rect.minY.isFinite,rect.width.isFinite,rect.height.isFinite else { return nil }
        return rect
    }

    func cover(in window:UIWindow) -> ContactHeroMotion.CoverHit {
        guard let view=coverView,let rect=frame(view,in:window),
              coverRadius.isFinite,view.bounds.width>0 else { return .none }
        let radius=coverRadius*rect.width/view.bounds.width
        guard radius.isFinite else { return .none }
        return .init(rect:rect,radius:radius)
    }

    func informationTop(in window:UIWindow) -> CGFloat? { frame(informationView,in:window)?.minY }
}

private struct ContactHeroNativeHitMarker: UIViewRepresentable {
    let geometry: ContactHeroNativeHitGeometry
    let region: ContactHeroNativeHitGeometry.Region
    var radius: CGFloat = 0

    final class Marker: UIView {
        weak var geometry: ContactHeroNativeHitGeometry?
        var region: ContactHeroNativeHitGeometry.Region = .cover
    }

    func makeUIView(context:Context) -> Marker {
        let marker=Marker()
        marker.isOpaque=false
        marker.backgroundColor = .clear
        marker.isUserInteractionEnabled=false
        marker.accessibilityElementsHidden=true
        updateUIView(marker,context:context)
        return marker
    }

    func updateUIView(_ uiView:Marker,context:Context) {
        uiView.geometry?.unbind(uiView,region:uiView.region)
        uiView.geometry=geometry; uiView.region=region
        geometry.bind(uiView,region:region,radius:radius)
    }

    static func dismantleUIView(_ uiView:Marker,coordinator:()) {
        uiView.geometry?.unbind(uiView,region:uiView.region)
        uiView.geometry=nil
    }
}

// Observe the owning visible profile's actual native touch ancestry.
// Preserve simultaneous native scrolling and leave all other screens alone.
private struct ContactProfileTouchObserver: UIViewRepresentable {
    let identity: String
    let visible: Bool
    let navigationLease: ContactProfileContentPopLease
    let admit: (CGPoint, UIWindow) -> ContactHeroMotion.DragAdmission
    let panChanged: (ContactHeroMotion.PanProgress) -> Void
    let panEnded: (ContactHeroMotion.PanProgress, CGSize) -> Void
    let panCancelled: () -> Void
    let avatarTapped: () -> Void

    final class Marker: UIView {
        var hierarchyChanged: (() -> Void)?
        override func didMoveToSuperview() { super.didMoveToSuperview(); hierarchyChanged?() }
        override func didMoveToWindow() { super.didMoveToWindow(); hierarchyChanged?() }
        override func layoutSubviews() { super.layoutSubviews(); hierarchyChanged?() }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var observer: ContactProfileTouchObserver
        weak var scroll: UIScrollView?
        private weak var gestureHost: UIView?
        private weak var panTouch: UITouch?
        private var panAdmission: ContactHeroMotion.DragAdmission?
        private var progress: ContactHeroMotion.PanProgress?
        private var panIntent: ContactHeroMotion.NativePanIntent = .ignore
        private var contentPopLease: ContactProfileContentPopLease { observer.navigationLease }
        private var lastNavigationTrace = ""
        private lazy var pan: UIPanGestureRecognizer = {
            let r = UIPanGestureRecognizer(target:self,action:#selector(handlePan(_:)))
            r.maximumNumberOfTouches = 1
            r.delaysTouchesBegan = false
            r.delaysTouchesEnded = false
            r.cancelsTouchesInView = false
            r.delegate = self
            return r
        }()
        private lazy var tap: UITapGestureRecognizer = {
            let r = UITapGestureRecognizer(target:self,action:#selector(handleTap(_:)))
            r.cancelsTouchesInView = false
            r.delegate = self
            r.require(toFail:pan)
            return r
        }()

        init(_ observer:ContactProfileTouchObserver) { self.observer = observer }

        func attach(from marker:UIView) {
            var ancestor=marker.superview
            while let view=ancestor,!(view is UIScrollView) { ancestor=view.superview }
            let candidate=marker.window == nil ? nil : ancestor as? UIScrollView
            if scroll !== candidate {
                detach()
                scroll=candidate
                profileNavigationTrace(candidate == nil ? "observer scroll detached" : "observer scroll ancestor found")
            }
            reconcileNavigation()
            reconcileGestureHost()
        }

        private func setGestureHost(_ target:UIView?) {
            guard gestureHost !== target else { return }
            if let gestureHost {
                gestureHost.removeGestureRecognizer(pan)
                gestureHost.removeGestureRecognizer(tap)
            }
            clearPan()
            gestureHost=target
            if let target {
                target.addGestureRecognizer(pan)
                target.addGestureRecognizer(tap)
                profileNavigationTrace(target === scroll ? "observer attached to scroll fallback" : "observer attached to owning top view")
            } else {
                profileNavigationTrace("observer gesture host detached")
            }
        }

        private func reconcileGestureHost() {
            guard observer.visible,contentPopLease.profileActive,let scroll,scroll.window != nil else {
                setGestureHost(nil); return
            }
            // The native capture confirmed that this top-view owner exists,
            // but no admitted pan was observed with the scroll-only host.
            // Observe its real common ancestor instead of the window itself.
            if let top=owningNavigation()?.topViewController?.viewIfLoaded {
                setGestureHost(top)
            } else {
                setGestureHost(scroll)
            }
        }

        private func currentGestureWindow() -> UIWindow? {
            guard observer.visible,contentPopLease.profileActive,let scroll,let window=scroll.window,
                  let host=gestureHost,host.window === window else { return nil }
            if host !== scroll {
                guard owningNavigation()?.topViewController?.viewIfLoaded === host else { return nil }
            }
            return window
        }

        func detach() {
            releaseNavigation()
            setGestureHost(nil)
            clearPan()
            scroll=nil
        }

        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            let kind=gestureRecognizer === pan ? "pan" : (gestureRecognizer === tap ? "tap" : "other")
            profileNavigationTrace("touch delegate entered kind=\(kind)")
            guard let window=currentGestureWindow(),let scroll,let host=gestureHost else {
                profileNavigationTrace("touch rejected: inactive or foreign host"); return false
            }
            guard let hitView=touch.view,hitView === host || hitView.isDescendant(of:host) else {
                profileNavigationTrace("touch rejected: outside host ancestry"); return false
            }
            let point=touch.location(in:window)
            guard ContactHeroMotion.permitsObserverTouch(point,windowBounds:window.bounds) else {
                profileNavigationTrace("touch rejected: screen edge or nonfinite point"); return false
            }
            guard scroll.convert(scroll.bounds,to:window).contains(point) else {
                profileNavigationTrace("touch rejected: outside profile viewport"); return false
            }
            if let bar=owningNavigation()?.navigationBar,!bar.isHidden,bar.window === window,
               bar.convert(bar.bounds,to:window).contains(point) {
                profileNavigationTrace("touch rejected: native navigation bar"); return false
            }
            if gestureRecognizer === tap {
                let lane=observer.admit(point,window).lane
                profileNavigationTrace("tap candidate lane=\(lane)")
                return lane == .avatar
            }
            guard gestureRecognizer === pan else { return false }
            // A second finger can arrive while UIPanGestureRecognizer is
            // still .possible. Never replace the first touch-down's admission.
            if let first = panTouch {
                switch first.phase {
                case .began,.moved,.stationary:
                    let admitted=first === touch && panAdmission != nil
                    if !admitted { profileNavigationTrace("pan rejected: existing touch") }
                    return admitted
                default: break
                }
            }
            // Native touch-down precedes scroll movement and interactive cover
            // layout. Preserve that admission even when the cover frame moves.
            guard progress == nil else { profileNavigationTrace("pan rejected: in-flight progress"); return false }
            let admission=observer.admit(point,window)
            guard admission.lane != .ignored else { profileNavigationTrace("pan rejected: hit outside admitted lanes"); return false }
            profileNavigationTrace("pan admission lane=\(admission.lane)")
            panTouch = touch
            panAdmission = admission
            return true
        }

        // A responder lookup alone was insufficient in actual iOS 26.2
        // capture. Also search public controller containment, but only
        // accept a navigation stack whose actual top view owns this scroll.
        // Never mutate an unrelated/covered navigation controller.
        private func owningNavigation() -> UINavigationController? {
            guard let scroll,let window=scroll.window else { return nil }
            func owns(_ nav:UINavigationController) -> Bool {
                guard let top=nav.topViewController,nav.visibleViewController === top,
                      let topView=top.viewIfLoaded,let navView=nav.viewIfLoaded else { return false }
                return topView.window === window && scroll.isDescendant(of:topView)
                    && scroll.isDescendant(of:navView)
            }
            var responder:UIResponder?=scroll
            while let current=responder {
                if let nav=current as? UINavigationController,owns(nav) { return nav }
                if let controller=current as? UIViewController,let nav=controller.navigationController,owns(nav) { return nav }
                responder=current.next
            }
            func find(_ controller:UIViewController) -> UINavigationController? {
                for child in controller.children {
                    if let found=find(child) { return found }
                }
                if let nav=controller as? UINavigationController,owns(nav) { return nav }
                if let presented=controller.presentedViewController,let found=find(presented) { return found }
                return nil
            }
            return window.rootViewController.flatMap(find)
        }

        private func navigationTrace(_ summary:String) {
            if summary != lastNavigationTrace {
                lastNavigationTrace=summary
                profileNavigationTrace(summary)
            }
        }

        private func releaseNavigation() {
            if contentPopLease.isHeld { profileNavigationTrace("profile content lease released") }
            contentPopLease.release()
        }

        private func reconcileNavigation() {
            guard #available(iOS 26.0,*),observer.visible,contentPopLease.profileActive,let nav=owningNavigation(),
                  let content=nav.interactiveContentPopGestureRecognizer,
                  let edge=nav.interactivePopGestureRecognizer,content !== edge else {
                releaseNavigation()
                navigationTrace(observer.visible ? "profile visible; no distinct owning content recognizer" : "profile hidden")
                return
            }
            // Content-wide back is deliberately off in this screen only;
            // it conflicts with horizontal artwork gestures. Edge back and
            // the navigation bar remain native, including canceled edge pops.
            let edgeEnabled=edge.isEnabled
            contentPopLease.acquire(content)
            navigationTrace("profile navigation owner found; content disabled=\(!content.isEnabled); edge unchanged=\(edgeEnabled == edge.isEnabled); edge enabled=\(edge.isEnabled)")
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan else { return true }
            guard let window=currentGestureWindow(),let admission=panAdmission else { profileNavigationTrace("pan shouldBegin rejected: inactive or no admission"); clearPan(); return false }
            let translation = pan.translation(in:window)
            let velocity = pan.velocity(in:window)
            panIntent = ContactHeroMotion.nativePanIntent(lane:admission.lane,
                translation:CGSize(width:translation.x,height:translation.y),
                velocity:CGSize(width:velocity.x,height:velocity.y),
                protectsContentPop:contentPopLease.isHeld)
            profileNavigationTrace("pan shouldBegin lane=\(admission.lane) intent=\(panIntent)")
            // Failure in .possible may not deliver a target-action callback.
            if panIntent == .ignore { clearPan(); return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
            guard let native = scroll?.panGestureRecognizer else { return false }
            return gestureRecognizer === pan && other === native
        }

        @objc private func handlePan(_ sender:UIPanGestureRecognizer) {
            guard let window=currentGestureWindow() else { clearPan(); return }
            if sender.state != .changed { profileNavigationTrace("pan state=\(sender.state.rawValue)") }
            // The chosen intent is latched at recognition. A sideways
            // avatar drag can bend later but must never become expansion.
            if panIntent == .consumeAvatar {
                switch sender.state {
                case .ended,.cancelled,.failed: clearPan()
                default: break
                }
                return
            }
            let point = sender.translation(in:window)
            let translation = CGSize(width:point.x,height:point.y)
            switch sender.state {
            case .began,.changed:
                guard let admission = panAdmission else { return }
                var sample = progress ?? ContactHeroMotion.PanProgress(admission:admission)
                sample.record(translation)
                progress = sample
                observer.panChanged(sample)
            case .ended:
                guard var sample = progress else { clearPan(); return }
                sample.record(translation)
                // Clear state before callback; it can rebuild the SwiftUI view.
                progress = nil
                panAdmission = nil
                panTouch = nil
                panIntent = .ignore
                let velocity = sender.velocity(in:window)
                let predicted = CGSize(width:translation.width+velocity.x*0.12,
                                       height:translation.height+velocity.y*0.12)
                observer.panEnded(sample,predicted)
            case .cancelled,.failed:
                clearPan()
            default: break
            }
        }

        private func clearPan() {
            let hadProgress = progress != nil
            progress = nil
            panAdmission = nil
            panTouch = nil
            panIntent = .ignore
            if hadProgress { observer.panCancelled() }
        }

        @objc private func handleTap(_ sender:UITapGestureRecognizer) {
            guard sender.state == .ended,let window=currentGestureWindow(),
                  observer.admit(sender.location(in:window),window).lane == .avatar else { return }
            observer.avatarTapped()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context:Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        marker.hierarchyChanged = { [weak marker,weak coordinator = context.coordinator] in
            guard let marker else { return }
            coordinator?.attach(from:marker)
        }
        return marker
    }

    func updateUIView(_ uiView:Marker,context:Context) {
        if context.coordinator.observer.identity != identity {
            context.coordinator.detach()
        }
        context.coordinator.observer = self
        context.coordinator.attach(from:uiView)
    }

    static func dismantleUIView(_ uiView:Marker,coordinator:Coordinator) {
        uiView.hierarchyChanged = nil
        coordinator.detach()
    }
}

private struct ContactHeroScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = nextValue() }
}
private struct ContactHeroHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = max(value,nextValue()) }
}
private struct ContactProfileContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = max(value,nextValue()) }
}
private struct ContactHeroDetailsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = max(value,nextValue()) }
}

private struct ContactProfileActionLabel: View {
    @Environment(\.proMaxAppearance) private var appearance
    let title: String
    let icon: String
    var enabled = true
    var body: some View {
        VStack(spacing:3) {
            Image(systemName:icon).font(.system(size:18,weight:.medium))
                .frame(width:40,height:40)
                .background(appearance == .oled ? Color(white:0.09) : Color(uiColor:.tertiarySystemFill),in:Circle())
                .overlay {
                    Circle().strokeBorder(appearance == .oled ? ProMaxOLEDPalette.controlOutline : .clear,lineWidth:1)
                        .allowsHitTesting(false)
                }
            Text(title).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(enabled ? Color.primary : Color.secondary)
        .frame(maxWidth:.infinity,minHeight:54)
        .contentShape(Rectangle())
    }
}

#if DEBUG && targetEnvironment(simulator)
// Original geometric landscape for the fictional simulator contact only.
// It is not downloaded, copied from a reference, or used as live MAX data.
private struct ContactProfileFixtureArtwork: View {
    private struct Ridge: Shape {
        let height: CGFloat
        let peak: CGFloat
        func path(in rect:CGRect) -> Path {
            let w = rect.width, h = rect.height
            var p = Path()
            p.move(to:CGPoint(x:0,y:h*height))
            p.addLine(to:CGPoint(x:w*0.24,y:h*(height-0.09)))
            p.addLine(to:CGPoint(x:w*peak,y:h*(height-0.28)))
            p.addLine(to:CGPoint(x:w*0.84,y:h*(height-0.04)))
            p.addLine(to:CGPoint(x:w,y:h*(height-0.13)))
            p.addLine(to:CGPoint(x:w,y:h))
            p.addLine(to:CGPoint(x:0,y:h))
            p.closeSubpath()
            return p
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            let skyTop = Color(red:0.035,green:0.075,blue:0.12)
            let horizon = Color(red:0.18,green:0.34,blue:0.40)
            let moon = min(w,h)*0.20
            ZStack {
                LinearGradient(colors:[skyTop,horizon],startPoint:.top,endPoint:.bottom)
                Circle().fill(Color(red:0.90,green:0.84,blue:0.69))
                    .frame(width:moon,height:moon)
                    .position(x:w*0.70,y:h*0.25)
                Ridge(height:0.72,peak:0.49)
                    .fill(Color(red:0.16,green:0.28,blue:0.35))
                Ridge(height:0.89,peak:0.63)
                    .fill(Color(red:0.055,green:0.15,blue:0.21))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

struct MaxContactProfile: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let id: Int
    var knownName: String? = nil
    var showChat = true
    let profileScope: NativeChatListConnectionScope
    @State private var found: MaxContactMetadata?
    @State private var loading = true
    @State private var failed = false
    @State private var openingChat = false
    @State private var alertConnection: NativeChatListConnectionScope?
    @Environment(\.scenePhase) private var alertPhase
    @State private var coverExpanded = false
    @State private var scrollOffset: CGFloat = 0
    @State private var heroHeight: CGFloat = 0
    @State private var detailsHeight: CGFloat = 124
    @State private var profileContentHeight: CGFloat = 0
    @State private var shortHeroPinned = false
    @State private var coverDrag: CGFloat = 0
    @StateObject private var nativeHitGeometry = ContactHeroNativeHitGeometry()
    @State private var profileVisible = false
    @StateObject private var profileNavigationLease = ContactProfileContentPopLease()
    private let profileCoordinateSpace = "promax-contact-profile-scroll"
    private let profileTopID = "promax-contact-profile-top"

    init(id: Int, knownName: String? = nil, showChat: Bool = true, scope: NativeChatListConnectionScope) {
        self.id = id
        self.knownName = knownName
        self.showChat = showChat
        self.profileScope = scope
    }

    private var profileCurrent: Bool {
        session.chatListConnectionScope == profileScope
    }
    private var scopedMetadata: MaxContactMetadata? { profileCurrent ? found : nil }
    private var name: String? { profileCurrent ? (scopedMetadata?.name ?? knownName) : nil }
    private var hasProfile: Bool { profileCurrent && (scopedMetadata != nil || knownName != nil) }
    private var knownChat: RemoteChat? {
        guard profileCurrent else { return nil }
        let matches = session.chats.values.filter { $0.peer == id && $0.kind == .dialog &&
            $0.knownMetadata.isSuperset(of:[.kind,.peer]) }
        return matches.count == 1 ? matches.first : nil
    }
    private var canOpenChat: Bool { profileCurrent && (!showChat || knownChat != nil) }
    private var knownMuted: Bool? {
        guard let chat = knownChat, chat.knownMetadata.contains(.muted) else { return nil }
        return chat.muted
    }
    private var initials: String { ContactDisplayInitials.make(name ?? "") }

    private var instantHero: Bool { reduceMotion || dynamicTypeSize.isAccessibilitySize }
    private var expansion: CGFloat {
        shortHeroPinned ? 0 : ContactHeroMotion.expansion(expanded:coverExpanded,drag:coverDrag,pull:max(0,scrollOffset),instant:instantHero)
    }
    private var titleVisibility: CGFloat {
        if shortHeroPinned || !hasProfile { return 1 }
        return ContactHeroMotion.titleVisibility(offset:scrollOffset,headerHeight:heroHeight,instant:instantHero)
    }
    private var demoContact: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ScreenshotFixture.active && id == RichScreenshotDemo.contactID
        #else
        return false
        #endif
    }

    private var coverTop: Color {
        #if DEBUG && targetEnvironment(simulator)
        if demoContact { return Color(red:0.035,green:0.075,blue:0.12) }
        #endif
        return colorScheme == .dark ? Color(white:0.13) : Color(uiColor:.secondarySystemBackground)
    }

    // The title becomes useful, rather than a passive accessibility element:
    // tapping it returns to the real compact profile header.
    var body: some View {
        ScrollViewReader { proxy in
            profilePage(proxy:proxy)
        }
    }

    private func admission(at start:CGPoint,in window:UIWindow,viewportTop:CGFloat) -> ContactHeroMotion.DragAdmission {
        let cover=nativeHitGeometry.cover(in:window)
        let infoTop=nativeHitGeometry.informationTop(in:window)
        profileNavigationTrace("native hit markers cover valid=\(!cover.rect.isNull) cover contains=\(cover.contains(start)) information valid=\(infoTop != nil)")
        return .init(start:start,cover:cover,informationStart:infoTop ?? (viewportTop+1+heroHeight+scrollOffset),
                     hasProfile:hasProfile,pinned:shortHeroPinned)
    }

    private func touchObserver(viewport:GeometryProxy,proxy:ScrollViewProxy) -> ContactProfileTouchObserver {
        ContactProfileTouchObserver(
            identity:"\(session.account):\(id)",
            visible:profileVisible,
            navigationLease:profileNavigationLease,
            admit: { point,window in admission(at:point,in:window,viewportTop:viewport.frame(in:.global).minY) },
            panChanged: { sample in
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) { coverDrag = sample.coverDrag }
            },
            panEnded: { completed,predicted in
                withAnimation(.spring(response:0.36,dampingFraction:0.88)) { coverDrag = 0 }
                guard completed.axis == .vertical,hasProfile else { return }
                switch completed.admission.lane {
                case .avatar:
                    guard !shortHeroPinned else { return }
                    let next = completed.coverSettles(expanded:coverExpanded,predicted:predicted)
                    if next != coverExpanded { settleCover(next,proxy:proxy) }
                case .information:
                    let transition = ContactHeroMotion.shortProfileTransition(
                        pinned:shortHeroPinned,dragX:completed.translation.width,
                        dragY:completed.translation.height,viewportHeight:viewport.size.height,
                        heroHeight:heroHeight,contentHeight:profileContentHeight,offset:scrollOffset)
                    switch transition {
                    case .pin: setShortHeroPinned(true,proxy:proxy)
                    case .restore: setShortHeroPinned(false,proxy:proxy)
                    case .unchanged: break
                    }
                case .ignored:
                    break
                }
            },
            panCancelled: {
                withAnimation(.spring(response:0.36,dampingFraction:0.88)) { coverDrag = 0 }
            },
            avatarTapped: {
                guard hasProfile,!shortHeroPinned else { return }
                settleCover(!coverExpanded,proxy:proxy)
            })
    }

    private func profilePage(proxy:ScrollViewProxy) -> some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing:0) {
                    // A one-point sentinel measures native overscroll and
                    // provides a stable ScrollViewReader destination.
                    Color.clear.frame(height:1)
                        .background {
                            GeometryReader { position in
                                Color.clear.preference(key:ContactHeroScrollOffsetKey.self,
                                                      value:position.frame(in:.named(profileCoordinateSpace)).minY)
                            }
                        }
                        .background { touchObserver(viewport:viewport,proxy:proxy) }
                        .id(profileTopID)
                    if hasProfile && !shortHeroPinned {
                        profileHero(width:viewport.size.width)
                            // No blank top seam when the artwork reaches the
                            // full-width upper cover. Compact mode keeps air.
                            .padding(.top,ContactHeroMotion.topPadding(expansion:expansion))
                            .padding(.bottom,8)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key:ContactHeroHeightKey.self,value:geometry.size.height)
                                }
                            }
                    }
                    profileInformation
                        // Measure natural data, not the touch/viewport frame.
                        .fixedSize(horizontal:false,vertical:true)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key:ContactProfileContentHeightKey.self,value:geometry.size.height)
                            }
                        }
                        // Fill only the remaining visible viewport. There is
                        // no manufactured scroll travel below the real rows.
                        .frame(maxWidth:.infinity,minHeight:max(0,viewport.size.height-1-(hasProfile && !shortHeroPinned ? heroHeight : 0)),alignment:.top)
                        .contentShape(Rectangle())
                        .background { ContactHeroNativeHitMarker(geometry:nativeHitGeometry,region:.information).allowsHitTesting(false) }
                }
            }
            .accessibilityIdentifier("profile-scroll")
            .defaultScrollAnchor(.top)
            .contentMargins(.top,0,for:.scrollContent)
            .coordinateSpace(name:profileCoordinateSpace)
            .scrollBounceBehavior(.always,axes:.vertical)
            .onPreferenceChange(ContactHeroScrollOffsetKey.self) { value in
                if value.isFinite && abs(value-scrollOffset) > 0.25 { scrollOffset = value }
            }
            .onPreferenceChange(ContactHeroHeightKey.self) { value in
                if value > 0 && value.isFinite && abs(value-heroHeight) > 0.5 { heroHeight = value }
            }
            .onPreferenceChange(ContactProfileContentHeightKey.self) { value in
                if value > 0 && value.isFinite && abs(value-profileContentHeight) > 0.5 { profileContentHeight = value }
            }
            .onPreferenceChange(ContactHeroDetailsHeightKey.self) { value in
                if value > 0 && value.isFinite && abs(value-detailsHeight) > 0.5 { detailsHeight = value }
            }
        }
        // Extend only the decorative upper cover color into the top safe
        // area. The scroll geometry, controls and server data remain inside
        // their native safe bounds. At compact or pinned state it fades out.
        .background(alignment:.top) {
            if hasProfile {
                Color.clear.frame(height:ContactHeroMotion.topPadding(expansion:1)+2)
                    .background {
                        coverTop.opacity(Double(expansion*(1-titleVisibility)))
                            .ignoresSafeArea(.container,edges:.top)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .proMaxCanvas().proMaxBars().navigationTitle("Профиль MAX").navigationBarTitleDisplayMode(.inline)
        // The pushed profile gets the full safe content area, not the
        // directory's tab bar. Keep the system back/interactive-pop control.
        .toolbar(.hidden,for:.tabBar)
        .toolbar(.visible,for:.navigationBar)
        .onAppear {
            profileNavigationLease.appear(); profileVisible=true
            alertConnection = profileCurrent ? profileScope : nil
        }
        .onDisappear { profileNavigationLease.disappear(); profileVisible=false }
        .toolbarBackground(appearance == .oled ? .hidden : .automatic,for:.navigationBar)
        .toolbar {
            if #available(iOS 26.0,*), appearance == .oled {
                ToolbarItem(placement:.principal) {
                    collapsedTitle(proxy:proxy)
                }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement:.principal) {
                    collapsedTitle(proxy:proxy)
                }
            }
        }
        .navigationDestination(isPresented:$openingChat) {
            if let chat = knownChat { MaxConversation(chat:chat) }
        }
        .task(id: profileScope) {
            guard profileCurrent else { return }
            let scope = profileScope
            coverExpanded = false
            shortHeroPinned = false
            coverDrag = 0
            found = nil
            loading = true
            failed = false
            defer { if session.chatListConnectionScope == scope && !Task.isCancelled { loading = false } }
            do {
                let result = try await session.contactMetadata(id)
                if session.chatListConnectionScope == scope && !Task.isCancelled { found = result }
            } catch {
                if session.chatListConnectionScope == scope && !Task.isCancelled { failed = true }
            }
        }
    }
    private var profileInformation: some View {
        VStack(spacing:8) {
            if hasProfile {
                VStack(alignment:.leading,spacing:8) {
                    Text("Информация MAX").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal,4)
                    MaxContactMetadataRows(id:id,registeredAt:scopedMetadata?.registeredAt,
                                          phone:scopedMetadata?.phone,about:scopedMetadata?.about,
                                          canCopy:{ profileVisible && alertPhase == .active && profileCurrent })
                        .padding(12).proMaxCard(radius:12)
                    #if DEBUG && targetEnvironment(simulator)
                    if demoContact {
                        RichDemoContactDetails().padding(12).proMaxCard(radius:12)
                    }
                    #endif
                }
                .padding(.horizontal,14)
            }
            if !profileCurrent {
                ContentUnavailableView("Профиль недоступен",systemImage:"lock",description:Text("Откройте его заново из текущего аккаунта.")).padding()
            } else if loading { ProgressView("Получение данных MAX…").padding() }
            else if failed { Text("Не удалось получить данные MAX.").foregroundStyle(.secondary).padding() }
            else if !hasProfile { ContentUnavailableView("Пользователь не найден",systemImage:"person.crop.circle.badge.questionmark").padding() }
        }
        .padding(.bottom,12)
    }

    private func setShortHeroPinned(_ pinned:Bool,proxy:ScrollViewProxy) {
        let update = {
            coverExpanded = false
            shortHeroPinned = pinned
            proxy.scrollTo(profileTopID,anchor:.top)
        }
        if instantHero { update() }
        else { withAnimation(.spring(response:0.36,dampingFraction:0.88)) { update() } }
    }

    private var pinnedTitleActionable: Bool {
        hasProfile && ContactHeroMotion.titleActionable(visibility:titleVisibility)
    }

    private func collapsedTitle(proxy:ScrollViewProxy) -> some View {
        ZStack {
            if hasProfile {
                Button {
                    setShortHeroPinned(false,proxy:proxy)
                } label: {
                    Text(name ?? "Профиль MAX")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal,18)
                        .frame(minHeight:36)
                        .background {
                            ZStack {
                                Capsule().fill(.ultraThinMaterial)
                                Capsule().fill(Color.primary.opacity(0.06))
                            }
                        }
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(0.14),lineWidth:0.7)
                                .allowsHitTesting(false)
                        }
                        .frame(minHeight:44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!pinnedTitleActionable)
                .accessibilityLabel(Text(name ?? "Профиль MAX"))
                .accessibilityHint("Перейти к началу профиля")
                .accessibilityIdentifier("profile-collapsed-title")
                .accessibilityHidden(!pinnedTitleActionable)
                .allowsHitTesting(pinnedTitleActionable)
                .opacity(Double(titleVisibility))
            } else {
                Text("Профиль MAX").font(.subheadline.weight(.semibold))
            }
        }
    }

    private func settleCover(_ value:Bool,proxy:ScrollViewProxy? = nil) {
        let update = {
            coverExpanded = value
            // A scroll pan and the artwork can both have moved during a
            // direct avatar drag. Keep the toggled cover anchored at its top.
            proxy?.scrollTo(profileTopID,anchor:.top)
        }
        if instantHero { update() }
        else { withAnimation(.spring(response:0.36,dampingFraction:0.88)) { update() } }
    }

    private func profileHero(width:CGFloat) -> some View {
        let progress = expansion
        let compactSize = min(88,max(1,width))
        let coverWidth = ContactHeroMotion.mix(compactSize,max(1,width),progress)
        let coverHeight = ContactHeroMotion.mix(compactSize,max(288,detailsHeight+138),progress)
        let overlap = ContactHeroMotion.mix(0,detailsHeight+8,progress)
        let radius = ContactHeroMotion.mix(compactSize/2,0,progress)
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        // The visual lower gradient intentionally overlaps the information
        // controls. Keep the actual cover toggle in its unobscured upper area;
        // it must not intercept taps intended for the action row underneath.
        let hitHeight = min(coverHeight,max(44,coverHeight-overlap))
        return VStack(spacing:8*(1-progress)-overlap) {
            ZStack(alignment:.top) {
                profileCoverArtwork(shape:shape,width:coverWidth,height:coverHeight,
                                    overlap:overlap,progress:progress)
                // Physical touches are handled by the scoped native observer,
                // not a second Button recognizer. Preserve native
                // accessibility activation, role, value and hit bounds.
                shape.fill(Color.clear)
                    .frame(width:coverWidth,height:hitHeight)
                    .contentShape(shape)
                .accessibilityElement(children:.ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { settleCover(!coverExpanded) }
                .accessibilityLabel(Text(coverExpanded ? "Свернуть оформление профиля" : "Развернуть оформление профиля"))
                .accessibilityValue(Text(coverExpanded ? "Развёрнуто" : "Свёрнуто"))
                .accessibilityIdentifier("profile-hero-toggle")
                .background {
                    ContactHeroNativeHitMarker(geometry:nativeHitGeometry,region:.cover,radius:radius)
                        .allowsHitTesting(false)
                }
            }
            .frame(width:coverWidth,height:coverHeight,alignment:.top)
            heroDetails
                .background {
                    GeometryReader { detail in
                        Color.clear.preference(key:ContactHeroDetailsHeightKey.self,value:detail.size.height)
                    }
                }
        }
        .frame(maxWidth:.infinity)
        .padding(.bottom,2)
    }

    private func profileCoverArtwork(shape:RoundedRectangle,width:CGFloat,height:CGFloat,
                                     overlap:CGFloat,progress:CGFloat) -> some View {
        let surface = colorScheme == .dark ? Color.black : Color(uiColor:.systemBackground)
        return ZStack(alignment:.top) {
            shape.fill(LinearGradient(colors:[coverTop,surface],startPoint:.top,endPoint:.bottom))
            #if DEBUG && targetEnvironment(simulator)
            if demoContact {
                ContactProfileFixtureArtwork()
            }
            #endif
            // The ring is solely a synthetic screenshot fixture, never an
            // inferred live story or user photo.
            if demoContact {
                shape.strokeBorder(Color(red:0.48,green:0.66,blue:0.77),lineWidth:1.6)
                    .padding(2).opacity(Double(1-progress))
            }
            // Live profiles without a verified image continue to show only
            // their truthful name-derived initials or neutral person glyph.
            if !demoContact {
                Group {
                    if initials.isEmpty {
                        Image(systemName:"person.fill").font(.system(size:ContactHeroMotion.mix(34,68,progress)))
                    } else {
                        Text(initials).font(.system(size:ContactHeroMotion.mix(34,68,progress),weight:.semibold))
                            .lineLimit(1).minimumScaleFactor(0.55)
                    }
                }
                .foregroundStyle(Color.primary)
                .frame(maxWidth:.infinity)
                .frame(height:max(1,height-overlap))
            }
            VStack {
                Spacer()
                LinearGradient(colors:[surface.opacity(0),surface],startPoint:.top,endPoint:.bottom)
                    .frame(height:min(height,overlap+32))
            }.opacity(Double(progress))
        }
        .frame(width:width,height:height)
        .clipShape(shape)
        // Separate rendering bounds from the tappable upper button. The
        // artwork is a passive, fixture-only AX geometry reference; real
        // users navigate with the accessible toggle above it.
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Оформление профиля")
        .accessibilityIdentifier("profile-hero-cover")
        .accessibilityHidden(!ScreenshotFixture.active)
        .allowsHitTesting(false)
    }

    private var heroDetails: some View {
        VStack(spacing:6) {
            Text(name ?? "MAX \(id)").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                .accessibilityIdentifier("profile-contact-name")
            if demoContact {
                Text("Тестовая сцена").font(.caption2).foregroundStyle(.secondary)
            }
            actionRow
            if !canOpenChat {
                Text("Открытие нового чата из профиля пока недоступно.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text("Звонок пока недоступен")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let knownMuted {
                Text(knownMuted ? "В MAX уведомления отключены" : "В MAX уведомления включены")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth:.infinity)
        .padding(.horizontal,14)
        .padding(.bottom,4)
    }

    private var actionRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing:10) {
                    HStack { messageAction; callAction }
                    HStack { muteAction; moreAction }
                }
            } else {
                HStack(alignment:.top,spacing:4) {
                    messageAction; callAction; muteAction; moreAction
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var messageAction: some View {
        Button {
            guard profileVisible, alertPhase == .active, canOpenChat else { return }
            if showChat { openingChat = true }
            else { dismiss() }
        } label: {
            ContactProfileActionLabel(title:"Чат",icon:"message.fill",enabled:canOpenChat)
        }
        .disabled(!canOpenChat)
        .accessibilityLabel("Открыть чат")
    }

    private var callAction: some View {
        Button {} label: {
            ContactProfileActionLabel(title:"Звонок",icon:"phone.fill",enabled:false)
        }
        .disabled(true)
        .accessibilityLabel("Звонок пока недоступен")
    }

    @ViewBuilder private var muteAction: some View {
        if profileCurrent, !ScreenshotFixture.active, let action = session.dialogAlertAction(peer:id),
           action.connection == alertConnection {
            Menu {
                Button(action.silenced ? "Снять локальное ограничение" : "Отключить оповещения чата") {
                    guard profileVisible, alertPhase == .active, action.connection == alertConnection else { return }
                    session.toggleDialogAlerts(action)
                }
                Text("Только сообщения при подключении ProMax до выхода из аккаунта или перезапуска. Настройки MAX и Web Push не меняются.")
            } label: {
                ContactProfileActionLabel(title:action.silenced ? "Без звука" : "Звук",
                    icon:action.silenced ? "bell.slash.fill" : "bell.fill")
            }
            .accessibilityLabel("Локальные оповещения чата")
            .accessibilityValue(action.silenced ? "Отключены" : "По общим настройкам")
            .accessibilityIdentifier("profile-local-alerts")
        }
    }

    private var moreAction: some View {
        Menu {
            Button("Скопировать ID MAX",systemImage:"doc.on.doc") {
                guard profileCurrent, profileVisible, alertPhase == .active else { return }
                UIPasteboard.general.string = String(id)
            }
            if let name {
                Button("Скопировать имя",systemImage:"person") {
                    guard profileCurrent, profileVisible, alertPhase == .active else { return }
                    UIPasteboard.general.string = name
                }
            }
        } label: {
            ContactProfileActionLabel(title:"Ещё",icon:"ellipsis")
        }
        .accessibilityLabel("Действия профиля")
    }
}

struct MaxContactLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: MaxSession
    let id: Int
    let scope: NativeChatListConnectionScope
    var body: some View {
        NavigationStack {
            MaxContactProfile(id: id, knownName: session.chatListConnectionScope == scope ? session.names[id] : nil, scope:scope)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}
