import Foundation

/// Scroll intent belongs to one transcript and is driven by actual
/// observations of that snapshot, not by global session traffic.
struct NativeTranscriptAnchorPolicy<Scope: Equatable, Target: Equatable>: Equatable {
    struct Snapshot: Equatable {
        let scope: Scope
        let latest: Target?
        let suspended: Bool
        let admitted: Bool
    }
    struct Measurement: Equatable {
        let snapshot: Snapshot
        let contentBottom: CGFloat
        let visibleBottom: CGFloat
        let viewportHeight: CGFloat
        var valid: Bool {
            contentBottom.isFinite && visibleBottom.isFinite &&
            viewportHeight.isFinite && viewportHeight > 0
        }
        var nearBottom: Bool { valid && contentBottom - visibleBottom <= 48 }
    }

    private(set) var current: Snapshot?
    private(set) var followsLatest = false
    private(set) var measured = false
    private var viewportHeight: CGFloat?
    private var admittedOnce = false
    private var needsFreshMeasurement = false

    var offersJump: Bool {
        guard let current, current.admitted, !current.suspended, current.latest != nil else { return false }
        return measured && !followsLatest
    }

    /// The newest ID stays unchanged on pagination. Search and bookmark
    /// navigation own their scroll positions while active.
    @discardableResult
    mutating func update(_ next: Snapshot) -> Target? {
        let previous = current
        guard previous != next else { return nil }
        current = next
        if previous?.scope != next.scope {
            followsLatest = false
            measured = false
            viewportHeight = nil
            admittedOnce = false
            needsFreshMeasurement = false
        }
        // Hidden/inactive/pre-auth history is not user scroll intent. A newly
        // admitted scope still receives its first initial position exactly once.
        guard next.admitted else { return nil }
        if !admittedOnce {
            admittedOnce = true
            followsLatest = !next.suspended
            return next.suspended ? nil : next.latest
        }
        if next.suspended || previous?.suspended == true {
            followsLatest = false
            measured = false
            viewportHeight = nil
            needsFreshMeasurement = true
            return nil
        }
        if previous?.admitted == false {
            // Do not jump for messages accumulated while the reader was away.
            // Re-measure only after the actual viewport becomes active again.
            measured = false
            viewportHeight = nil
            needsFreshMeasurement = true
            return nil
        }
        // On append, a previously-near reader follows; an away reader stays.
        guard previous?.latest != next.latest, followsLatest, !needsFreshMeasurement else { return nil }
        return next.latest
    }

    /// A keyboard/inset resize keeps newest visible only when the reader
    /// was already near it. Stale and invalid samples do not imply visibility.
    @discardableResult
    mutating func observe(_ sample: Measurement) -> Target? {
        guard sample.snapshot == current, sample.snapshot.admitted, !sample.snapshot.suspended, sample.valid else { return nil }
        let wasFollowing = followsLatest
        let previousHeight = viewportHeight
        viewportHeight = sample.viewportHeight
        needsFreshMeasurement = false
        measured = true
        followsLatest = sample.nearBottom
        if let previousHeight, abs(previousHeight - sample.viewportHeight) > 1, wasFollowing {
            // Keyboard animation may resize in several consecutive layout
            // passes before the requested newest position is visible.
            followsLatest = true
            return sample.snapshot.latest
        }
        return nil
    }

    /// Only an explicit button or genuinely acknowledged immediate own
    /// send may request this jump. Search/bookmark and stale scopes cannot.
    @discardableResult
    mutating func jump(scope: Scope) -> Target? {
        guard let current, current.scope == scope, current.admitted, !current.suspended, let latest = current.latest else { return nil }
        followsLatest = true
        needsFreshMeasurement = false
        return latest
    }
}
