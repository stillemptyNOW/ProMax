import XCTest
@testable import ProMax

final class NativeCircleMaskPolicyTests: XCTestCase {
    private let scope = CircleMaskScope(owner:7,generation:1,chat:-42)!
    private let replacement = CircleMaskScope(owner:9,generation:2,chat:-42)!
    private let granted = CircleMaskPermission(camera:true,microphone:true,foreground:true,scopeCurrent:true)
    private let denied = CircleMaskPermission(camera:true,microphone:true,foreground:false,scopeCurrent:true)
    private let format = CircleMaskFrameFormat(width:1280,height:720,orientation:.up)!
    private let face = CircleMaskObservation(x:0.35,y:0.25,width:0.30,height:0.45,
                    confidence:0.95,rollRadians:0.12,jaw:0.5)

    private func frame(_ ns: Int64, format: CircleMaskFrameFormat? = nil) -> CircleMaskFrame {
        .init(format:format ?? self.format,timestampNS:ns)
    }

    private func begun() -> (NativeCircleMaskPolicy,CircleMaskLease) {
        var policy = NativeCircleMaskPolicy()
        let lease = policy.start(scope:scope,explicitOptIn:true,permission:granted)!
        return (policy,lease)
    }

    func testExplicitOptInAndEveryPermissionRequired() {
        var policy = NativeCircleMaskPolicy()
        XCTAssertNil(CircleMaskScope(owner:0,generation:1,chat:1))
        XCTAssertNil(CircleMaskScope(owner:1,generation:-1,chat:1))
        XCTAssertNil(CircleMaskScope(owner:1,generation:1,chat:0))
        XCTAssertNil(policy.start(scope:scope,explicitOptIn:false,permission:granted))
        for permission in [
            CircleMaskPermission(camera:false,microphone:true,foreground:true,scopeCurrent:true),
            .init(camera:true,microphone:false,foreground:true,scopeCurrent:true),
            .init(camera:true,microphone:true,foreground:false,scopeCurrent:true),
            .init(camera:true,microphone:true,foreground:true,scopeCurrent:false)
        ] {
            XCTAssertNil(policy.start(scope:scope,explicitOptIn:true,permission:permission))
        }
        let lease = policy.start(scope:scope,explicitOptIn:true,permission:granted)!
        XCTAssertNil(policy.start(scope:scope,explicitOptIn:true,permission:granted))
        policy.revoke(lease)
        XCTAssertNil(policy.lease)
    }

    func testFirstFrameOpaqueAndSingleAnalysisTicketWhileBusy() throws {
        var (policy,lease) = begun()
        let first = try XCTUnwrap(policy.prepare(frame(100_000_000),lease:lease,nowNS:100_000_001,permission:granted))
        XCTAssertEqual(first.plan.effect,.cover)
        let ticket = try XCTUnwrap(first.analysis)
        XCTAssertTrue(policy.hasInFlightAnalysis)
        XCTAssertTrue(policy.consumeOutput(first.plan,lease:lease,nowNS:100_000_002,permission:granted))
        XCTAssertFalse(policy.consumeOutput(first.plan,lease:lease,nowNS:100_000_003,permission:granted))
        let second = try XCTUnwrap(policy.prepare(frame(140_000_000),lease:lease,nowNS:140_000_001,permission:granted))
        XCTAssertEqual(second.plan.effect,.cover)
        XCTAssertNil(second.analysis,"No detector queue while the first ticket is running")
        XCTAssertTrue(policy.completeAnalysis(ticket,observation:face,nowNS:145_000_000,permission:granted))
        XCTAssertFalse(policy.hasInFlightAnalysis)
        XCTAssertFalse(policy.consumeOutput(second.plan,lease:lease,nowNS:145_000_001,permission:granted))
        let third = try XCTUnwrap(policy.prepare(frame(180_000_000),lease:lease,nowNS:180_000_001,permission:granted))
        guard case .fox(let pose) = third.plan.effect else { return XCTFail("Fresh valid tracker should animate the original fox") }
        XCTAssertEqual(pose.x,0.5,accuracy:0.001)
        XCTAssertTrue(pose.mouthOpen)
        XCTAssertNotNil(third.analysis)
        XCTAssertTrue(policy.consumeOutput(third.plan,lease:lease,nowNS:181_000_000,permission:granted))
    }

    func testTrackingLossInvalidatesQueuedAvatarAndNeverReturnsRaw() throws {
        var (policy,lease) = begun()
        let first = try XCTUnwrap(policy.prepare(frame(100_000_000),lease:lease,nowNS:100_000_000,permission:granted))
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,nowNS:101_000_000,permission:granted))
        let tracked = try XCTUnwrap(policy.prepare(frame(140_000_000),lease:lease,nowNS:140_000_000,permission:granted))
        guard case .fox = tracked.plan.effect else { return XCTFail("Expected original avatar") }
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(tracked.analysis),observation:nil,nowNS:141_000_000,permission:granted))
        XCTAssertFalse(policy.consumeOutput(tracked.plan,lease:lease,nowNS:141_000_001,permission:granted))
        let lost = try XCTUnwrap(policy.prepare(frame(180_000_000),lease:lease,nowNS:180_000_000,permission:granted))
        XCTAssertEqual(lost.plan.effect,.cover)
        XCTAssertTrue(policy.consumeOutput(lost.plan,lease:lease,nowNS:180_000_001,permission:granted))
    }

    func testInvalidConfidenceGeometryOrNaNStaysCovered() throws {
        for invalid in [
            CircleMaskObservation(x:0.35,y:0.25,width:0.3,height:0.45,confidence:0.1,rollRadians:0,jaw:0),
            .init(x:Double.nan,y:0.25,width:0.3,height:0.45,confidence:0.95,rollRadians:0,jaw:0),
            .init(x:0.9,y:0.25,width:0.3,height:0.45,confidence:0.95,rollRadians:0,jaw:0),
            .init(x:0.35,y:0.25,width:0.3,height:0.45,confidence:0.95,rollRadians:Double.infinity,jaw:0),
            .init(x:0.35,y:0.25,width:0.3,height:0.45,confidence:0.95,rollRadians:0,jaw:2),
            // Face is entirely outside the center square of a 16:9 capture.
            .init(x:0.01,y:0.25,width:0.05,height:0.1,confidence:0.95,rollRadians:0,jaw:0)
        ] {
            var (policy,lease) = begun()
            let result = try XCTUnwrap(policy.prepare(frame(100),lease:lease,nowNS:100,permission:granted))
            XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(result.analysis),observation:invalid,nowNS:101,permission:granted))
            let next = try XCTUnwrap(policy.prepare(frame(200),lease:lease,nowNS:200,permission:granted))
            XCTAssertEqual(next.plan.effect,.cover)
        }
    }

    func testFreshnessAndMonotonicAdmissionDropLateOutput() throws {
        var (policy,lease) = begun()
        XCTAssertNil(policy.prepare(frame(-1),lease:lease,nowNS:0,permission:granted))
        XCTAssertNil(policy.prepare(frame(100),lease:lease,nowNS:99,permission:granted))
        XCTAssertNil(policy.prepare(frame(1),lease:lease,nowNS:Int64.max,permission:granted))
        let first = try XCTUnwrap(policy.prepare(frame(100_000_000),lease:lease,nowNS:100_000_000,permission:granted))
        XCTAssertFalse(policy.consumeOutput(first.plan,lease:lease,nowNS:350_000_001,permission:granted))
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,nowNS:250_000_001,permission:granted))
        XCTAssertNil(policy.prepare(frame(100_000_000),lease:lease,nowNS:100_000_001,permission:granted))
        XCTAssertNil(policy.prepare(frame(99_999_999),lease:lease,nowNS:100_000_001,permission:granted))
        let cover = try XCTUnwrap(policy.prepare(frame(260_000_000),lease:lease,nowNS:260_000_000,permission:granted))
        XCTAssertEqual(cover.plan.effect,.cover)
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(cover.analysis),observation:face,nowNS:260_000_000,permission:granted))
        let nearExpiry = try XCTUnwrap(policy.prepare(frame(400_000_000),lease:lease,nowNS:400_000_000,permission:granted))
        guard case .fox = nearExpiry.plan.effect else { return XCTFail("Pose should initially be within lifetime") }
        XCTAssertFalse(policy.consumeOutput(nearExpiry.plan,lease:lease,nowNS:411_000_000,permission:granted))
        let expired = try XCTUnwrap(policy.prepare(frame(420_000_000),lease:lease,nowNS:420_000_000,permission:granted))
        XCTAssertEqual(expired.plan.effect,.cover)
    }

    func testAlreadyOldFrameCanCoverButNeverSchedulesUselessAnalysis() throws {
        var (policy,lease) = begun()
        let old = try XCTUnwrap(policy.prepare(frame(100_000_000),lease:lease,
                            nowNS:260_000_000,permission:granted))
        XCTAssertEqual(old.plan.effect,.cover)
        XCTAssertNil(old.analysis)
        XCTAssertFalse(policy.hasInFlightAnalysis)
        XCTAssertTrue(policy.consumeOutput(old.plan,lease:lease,nowNS:260_000_001,permission:granted))
        let fresh = try XCTUnwrap(policy.prepare(frame(280_000_000),lease:lease,
                            nowNS:280_000_001,permission:granted))
        XCTAssertNotNil(fresh.analysis)
    }

    func testOnlyLatestFrameAndAnalysisCadence() throws {
        var (policy,lease) = begun()
        let first = try XCTUnwrap(policy.prepare(frame(100_000_000),lease:lease,nowNS:100_000_000,permission:granted))
        XCTAssertTrue(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,nowNS:101_000_000,permission:granted))
        let early = try XCTUnwrap(policy.prepare(frame(110_000_000),lease:lease,nowNS:110_000_000,permission:granted))
        XCTAssertNil(early.analysis)
        let newer = try XCTUnwrap(policy.prepare(frame(120_000_000),lease:lease,nowNS:120_000_000,permission:granted))
        XCTAssertNil(newer.analysis)
        XCTAssertFalse(policy.consumeOutput(early.plan,lease:lease,nowNS:120_000_001,permission:granted))
        XCTAssertTrue(policy.consumeOutput(newer.plan,lease:lease,nowNS:120_000_002,permission:granted))
        let later = try XCTUnwrap(policy.prepare(frame(140_000_000),lease:lease,nowNS:140_000_000,permission:granted))
        XCTAssertNotNil(later.analysis)
    }

    func testOrientationAndDimensionChangeDoNotReuseOldPoseEvenWhenReturning() throws {
        XCTAssertNil(CircleMaskFrameFormat(width:0,height:720,orientation:.up))
        XCTAssertNil(CircleMaskFrameFormat(width:4097,height:720,orientation:.up))
        XCTAssertNil(CircleMaskFrameFormat(width:4096,height:4096,orientation:.up))
        for orientation in CircleMaskOrientation.allCases {
            let f = CircleMaskFrameFormat(width:1280,height:720,orientation:orientation)!
            XCTAssertEqual(f.orientedWidth,orientation.swapsAxes ? 720:1280)
            XCTAssertEqual(f.orientedHeight,orientation.swapsAxes ? 1280:720)
            XCTAssertEqual(f.squarePosition(x:0.5,y:0.5)!.x,0.5,accuracy:0.001)
            XCTAssertEqual(f.squarePosition(x:0.5,y:0.5)!.y,0.5,accuracy:0.001)
            XCTAssertNil(f.squarePosition(x:Double.nan,y:0.5))
        }
        var (policy,lease) = begun()
        let first = try XCTUnwrap(policy.prepare(frame(100),lease:lease,nowNS:100,permission:granted))
        let rotated = CircleMaskFrameFormat(width:1280,height:720,orientation:.rightMirrored)!
        let second = try XCTUnwrap(policy.prepare(frame(200,format:rotated),lease:lease,nowNS:200,permission:granted))
        XCTAssertEqual(second.plan.effect,.cover)
        XCTAssertNil(second.analysis)
        let returned = try XCTUnwrap(policy.prepare(frame(300),lease:lease,nowNS:300,permission:granted))
        XCTAssertEqual(returned.plan.effect,.cover)
        XCTAssertNil(returned.analysis)
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(first.analysis),observation:face,nowNS:301,permission:granted))
        let next = try XCTUnwrap(policy.prepare(frame(400),lease:lease,nowNS:400,permission:granted))
        XCTAssertEqual(next.plan.effect,.cover)
        XCTAssertNotNil(next.analysis)
    }

    func testRevokeKeepsWorkerBoundAndCannotAffectReplacement() throws {
        var (policy,lease) = begun()
        let old = try XCTUnwrap(policy.prepare(frame(100),lease:lease,nowNS:100,permission:granted))
        let oldTicket = try XCTUnwrap(old.analysis)
        policy.revoke(lease)
        XCTAssertFalse(policy.consumeOutput(old.plan,lease:lease,nowNS:101,permission:granted))
        let nextLease = try XCTUnwrap(policy.start(scope:replacement,explicitOptIn:true,permission:granted))
        // Same chat number, distinct owner/generation/lease.
        let next = try XCTUnwrap(policy.prepare(frame(200),lease:nextLease,nowNS:200,permission:granted))
        XCTAssertEqual(next.plan.effect,.cover)
        XCTAssertNil(next.analysis)
        XCTAssertFalse(policy.completeAnalysis(oldTicket,observation:face,nowNS:201,permission:granted))
        XCTAssertEqual(policy.lease,nextLease)
        policy.revoke(lease)
        XCTAssertEqual(policy.lease,nextLease)
        let fresh = try XCTUnwrap(policy.prepare(frame(300),lease:nextLease,nowNS:300,permission:granted))
        let freshTicket = try XCTUnwrap(fresh.analysis)
        XCTAssertFalse(policy.completeAnalysis(oldTicket,observation:face,nowNS:301,permission:denied))
        XCTAssertTrue(policy.hasInFlightAnalysis)
        XCTAssertTrue(policy.completeAnalysis(freshTicket,observation:face,nowNS:301,permission:granted))
        XCTAssertEqual(policy.lease,nextLease)
    }

    func testPermissionLossAtEachBoundaryRevokesAndRequiresFreshOptIn() throws {
        var (policy,lease) = begun()
        let old = try XCTUnwrap(policy.prepare(frame(100),lease:lease,nowNS:100,permission:granted))
        XCTAssertFalse(policy.consumeOutput(old.plan,lease:lease,nowNS:101,permission:denied))
        XCTAssertNil(policy.lease)
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(old.analysis),observation:face,nowNS:102,permission:granted))
        XCTAssertNil(policy.prepare(frame(200),lease:lease,nowNS:200,permission:granted))
        XCTAssertNil(policy.start(scope:scope,explicitOptIn:false,permission:granted))
        let nextLease = try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:granted))
        let next = try XCTUnwrap(policy.prepare(frame(200),lease:nextLease,nowNS:200,permission:granted))
        XCTAssertFalse(policy.completeAnalysis(try XCTUnwrap(next.analysis),observation:face,nowNS:201,permission:denied))
        XCTAssertNil(policy.lease)
        let last = try XCTUnwrap(policy.start(scope:scope,explicitOptIn:true,permission:granted))
        XCTAssertNil(policy.prepare(frame(300),lease:last,nowNS:300,permission:denied))
        XCTAssertNil(policy.lease)
    }
}
