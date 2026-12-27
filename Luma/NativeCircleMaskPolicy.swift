import Foundation

// Local round-video effects only. No camera, microphone, disk access, or
// network. The host owns explicit consent, the one capture queue and its
// authenticated account/chat lifetime. A mask session never returns raw video.
struct CircleMaskScope: Hashable {
    let owner: Int
    let generation: Int
    let chat: Int

    init?(owner: Int, generation: Int, chat: Int) {
        guard owner > 0, generation >= 0, chat != 0 else { return nil }
        self.owner = owner; self.generation = generation; self.chat = chat
    }
}

struct CircleMaskPermission: Equatable {
    let camera: Bool
    let microphone: Bool
    let foreground: Bool
    let scopeCurrent: Bool

    var allowed: Bool { camera && microphone && foreground && scopeCurrent }
}

struct CircleMaskLease: Hashable {
    let scope: CircleMaskScope
    fileprivate let nonce: UUID
}

// EXIF orientation of the source buffer, not the preview layer. The analyzer
// receives this orientation; its landmarks are already expressed in the
// resulting upright/mirrored image, normalized from bottom left.
enum CircleMaskOrientation: UInt32, CaseIterable {
    case up = 1, upMirrored, down, downMirrored
    case leftMirrored, right, rightMirrored, left

    var swapsAxes: Bool { rawValue >= 5 }
}

struct CircleMaskFrameFormat: Hashable {
    let width: Int
    let height: Int
    let orientation: CircleMaskOrientation

    init?(width: Int, height: Int, orientation: CircleMaskOrientation) {
        // Bound work before accepting any synthetic or captured input.
        guard (16...4096).contains(width), (16...4096).contains(height),
              width * height <= 8_294_400 else { return nil }
        self.width = width; self.height = height; self.orientation = orientation
    }

    var orientedWidth: Int { orientation.swapsAxes ? height : width }
    var orientedHeight: Int { orientation.swapsAxes ? width : height }

    // Center-square crop used by the existing round recorder. Input is a
    // normalized Vision observation in oriented image coordinates; do not
    // mirror it again. A center outside the crop is not a trusted face pose.
    func squarePosition(x: Double, y: Double) -> (x: Double, y: Double)? {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else { return nil }
        let w = Double(orientedWidth), h = Double(orientedHeight), side = min(w,h)
        let sx = (x*w - (w-side)/2)/side
        let sy = (y*h - (h-side)/2)/side
        guard (0...1).contains(sx), (0...1).contains(sy) else { return nil }
        return (sx,sy)
    }
}

struct CircleMaskFrame: Hashable {
    let format: CircleMaskFrameFormat
    // Source capture timestamp converted once by the host to a monotonic
    // nanosecond clock shared by the "now" values below. Never wall-clock.
    let timestampNS: Int64
}

struct CircleMaskObservation {
    // Upright, normalized bounding box, bottom-left origin. No image bytes,
    // identity embedding, depth map, or persistent biometric record.
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let confidence: Double
    let rollRadians: Double
    let jaw: Double
}

struct CircleFoxPose: Equatable {
    let x: Double
    let y: Double
    let scale: Double
    let rollRadians: Double
    let mouthOpen: Bool

    fileprivate init?(observation: CircleMaskObservation, format: CircleMaskFrameFormat) {
        let o = observation
        guard [o.x,o.y,o.width,o.height,o.confidence,o.rollRadians,o.jaw].allSatisfy(\.isFinite),
              (0...1).contains(o.x), (0...1).contains(o.y),
              (0.02...1).contains(o.width), (0.02...1).contains(o.height),
              o.x+o.width <= 1, o.y+o.height <= 1,
              (0.65...1).contains(o.confidence), (-Double.pi...Double.pi).contains(o.rollRadians),
              (0...1).contains(o.jaw),
              let center = format.squarePosition(x:o.x+o.width/2,y:o.y+o.height/2) else { return nil }
        // A stylized full-frame avatar, not a purported precise 3D face
        // reconstruction. Stay inside the crop even on extreme detections.
        x = min(0.65,max(0.35,center.x))
        y = min(0.65,max(0.35,center.y))
        let w = Double(format.orientedWidth), h = Double(format.orientedHeight)
        scale = min(0.86,max(0.55,max(o.width*w,o.height*h)/min(w,h)))
        rollRadians = min(0.35,max(-0.35,o.rollRadians))
        mouthOpen = o.jaw >= 0.30
    }
}

enum CircleMaskEffect: Equatable {
    // Deliberately opaque output when the tracker is missing, stale, lost,
    // invalid or ambiguous. There is intentionally no passthrough case.
    case cover
    case fox(CircleFoxPose)
}

struct CircleMaskAnalysisTicket: Equatable {
    let lease: CircleMaskLease
    let frame: CircleMaskFrame
    fileprivate let nonce: UUID
}

struct CircleMaskPlan: Equatable {
    let lease: CircleMaskLease
    let frame: CircleMaskFrame
    let effect: CircleMaskEffect
    fileprivate let nonce: UUID
    fileprivate let poseTimestamp: Int64?
}

struct CircleMaskFrameAdmission {
    let plan: CircleMaskPlan
    // At most one analysis is in flight, even across a revoked/replaced
    // lease. The host starts only this ticket, never queues another frame.
    let analysis: CircleMaskAnalysisTicket?
}

// Capture-queue confined, deliberately independent of the UI, recorder and
// Vision. All callbacks must rendezvous on the same queue. No raw image data
// is owned by this state machine. Switching off a mask is a separate explicit
// host action after revoke(), never an automatic fallback from a mask error.
struct NativeCircleMaskPolicy {
    static let maxPoseAgeNS: Int64 = 150_000_000
    static let maxFrameAgeNS: Int64 = 250_000_000
    static let analysisIntervalNS: Int64 = 33_333_333

    private struct Session {
        let lease: CircleMaskLease
        var format: CircleMaskFrameFormat?
        var lastFrame: Int64?
        var lastAnalysisStart: Int64?
        var pose: CircleFoxPose?
        var poseTimestamp: Int64?
        var latestPlan: UUID?
        mutating func clearPose() {
            pose = nil; poseTimestamp = nil; latestPlan = nil
        }
    }

    private var session: Session?
    private var inFlight: CircleMaskAnalysisTicket?
    var lease: CircleMaskLease? { session?.lease }
    var hasInFlightAnalysis: Bool { inFlight != nil }

    private static func age(_ now: Int64, since timestamp: Int64) -> Int64? {
        guard timestamp >= 0, now >= timestamp else { return nil }
        let (delta,overflow) = now.subtractingReportingOverflow(timestamp)
        return overflow ? nil : delta
    }

    mutating func start(scope: CircleMaskScope, explicitOptIn: Bool,
                        permission: CircleMaskPermission) -> CircleMaskLease? {
        guard explicitOptIn, permission.allowed, session == nil else { return nil }
        let next = CircleMaskLease(scope:scope,nonce:UUID())
        session = Session(lease:next)
        return next
    }

    // Revocation drops all pose/output references immediately. An old Vision
    // worker must finish/cancel and report completion to release the global
    // in-flight slot; it cannot reattach to another scope.
    mutating func revoke(_ lease: CircleMaskLease) {
        guard session?.lease == lease else { return }
        session = nil
    }

    mutating func prepare(_ frame: CircleMaskFrame, lease: CircleMaskLease,
                          nowNS: Int64, permission: CircleMaskPermission) -> CircleMaskFrameAdmission? {
        guard var current = session, current.lease == lease else { return nil }
        guard permission.allowed else { revoke(lease); return nil }
        guard let age = Self.age(nowNS,since:frame.timestampNS), age <= Self.maxFrameAgeNS,
              current.lastFrame.map({ frame.timestampNS > $0 }) ?? true else { return nil }
        if current.format != frame.format {
            current.format = frame.format
            current.clearPose()
            current.lastAnalysisStart = nil
        }
        current.lastFrame = frame.timestampNS
        let freshPose: CircleFoxPose?
        if let pose = current.pose, let timestamp = current.poseTimestamp,
           let age = Self.age(frame.timestampNS,since:timestamp), age <= Self.maxPoseAgeNS {
            freshPose = pose
        } else {
            current.clearPose()
            freshPose = nil
        }
        let plan = CircleMaskPlan(lease:lease,frame:frame,
                                  effect:freshPose.map(CircleMaskEffect.fox) ?? .cover,
                                  nonce:UUID(),poseTimestamp:freshPose == nil ? nil : current.poseTimestamp)
        current.latestPlan = plan.nonce
        var ticket: CircleMaskAnalysisTicket?
        if inFlight == nil && age <= Self.maxPoseAgeNS &&
            (current.lastAnalysisStart.flatMap { Self.age(frame.timestampNS,since:$0) }
                .map { $0 >= Self.analysisIntervalNS } ?? true) {
            let newTicket = CircleMaskAnalysisTicket(lease:lease,frame:frame,nonce:UUID())
            current.lastAnalysisStart = frame.timestampNS
            inFlight = newTicket
            ticket = newTicket
        }
        session = current
        return CircleMaskFrameAdmission(plan:plan,analysis:ticket)
    }

    // Call once for the exact issued ticket, including nil on error/cancel.
    // A previous-format/previous-owner result only releases its own slot.
    @discardableResult
    mutating func completeAnalysis(_ ticket: CircleMaskAnalysisTicket,
                                  observation: CircleMaskObservation?, nowNS: Int64,
                                  permission: CircleMaskPermission) -> Bool {
        guard inFlight == ticket else { return false }
        inFlight = nil
        guard var current = session, current.lease == ticket.lease else { return false }
        guard permission.allowed else { revoke(ticket.lease); return false }
        guard current.format == ticket.frame.format,
              // If a format changed away and back while the worker was busy,
              // lastAnalysisStart was reset. Never revive that old result.
              current.lastAnalysisStart == ticket.frame.timestampNS else { return false }
        current.clearPose()
        if let observation, let age = Self.age(nowNS,since:ticket.frame.timestampNS),
           age <= Self.maxPoseAgeNS,
           let pose = CircleFoxPose(observation:observation,format:ticket.frame.format) {
            current.pose = pose
            current.poseTimestamp = ticket.frame.timestampNS
        }
        session = current
        return current.pose != nil
    }

    // Immediately before delivering a rendered buffer to BOTH preview and
    // writer (one synchronous operation on the capture queue), revalidate its
    // exact current lease and latest plan. No stale GPU/host callback can be
    // admitted after permission loss, a newer frame, a new detector result,
    // orientation change, revocation or account replacement. Failed output is
    // dropped rather than falling back to the real camera image.
    mutating func consumeOutput(_ plan: CircleMaskPlan, lease: CircleMaskLease,
                                nowNS: Int64, permission: CircleMaskPermission) -> Bool {
        guard var current = session, current.lease == lease, plan.lease == lease else { return false }
        guard permission.allowed else { revoke(lease); return false }
        guard current.latestPlan == plan.nonce,
              current.lastFrame == plan.frame.timestampNS, current.format == plan.frame.format else { return false }
        current.latestPlan = nil
        session = current
        guard let age = Self.age(nowNS,since:plan.frame.timestampNS),
              age <= Self.maxFrameAgeNS else { return false }
        if let poseTimestamp = plan.poseTimestamp {
            guard let age = Self.age(nowNS,since:poseTimestamp), age <= Self.maxPoseAgeNS else { return false }
        }
        return true
    }
}
