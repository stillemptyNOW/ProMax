import XCTest
@testable import ProMax

final class NativeAppProtectionTests: XCTestCase {
    private typealias P = NativeAppProtectionPolicy
    private let a = P.Scope(owner:7,generation:1)
    private let b = P.Scope(owner:8,generation:1)

    func testUnknownAndLockedNeverAdmitBeforeFreshApproval() throws {
        var p = P()
        p.select(a); p.setScene(.active)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        p.load(.enabled)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        let t = try XCTUnwrap(p.begin(.unlock,current:a))
        XCTAssertFalse(p.consume(t,current:a))
        p.complete(t,verified:false)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        let next = try XCTUnwrap(p.begin(.unlock,current:a))
        p.complete(next,verified:true)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        XCTAssertTrue(p.consume(next,current:a))
        XCTAssertTrue(p.permits(a,actuallyActive:true))
        XCTAssertFalse(p.permits(b,actuallyActive:true))
        XCTAssertFalse(p.permits(a,actuallyActive:false))
    }

    func testBackgroundAndAccountGenerationInvalidatePendingAndGrant() throws {
        for next in [b, P.Scope(owner:7,generation:2)] {
            var p = P(); p.load(.enabled); p.select(a); p.setScene(.active)
            let t = try XCTUnwrap(p.begin(.unlock,current:a))
            p.select(next)
            p.complete(t,verified:true)
            XCTAssertFalse(p.consume(t,current:next))
            let fresh = try XCTUnwrap(p.begin(.unlock,current:next))
            p.complete(fresh,verified:true); XCTAssertTrue(p.consume(fresh,current:next))
            p.setScene(.background); p.setScene(.active)
            XCTAssertFalse(p.permits(next,actuallyActive:true))
            XCTAssertFalse(p.consume(fresh,current:next))
        }
        var p = P(); p.load(.enabled); p.select(a); p.setScene(.active)
        let t = try XCTUnwrap(p.begin(.unlock,current:a))
        p.setScene(.background); p.complete(t,verified:true); p.setScene(.active)
        XCTAssertFalse(p.consume(t,current:a)); XCTAssertFalse(p.permits(a,actuallyActive:true))
    }

    func testInactiveApprovalMustWaitForForegroundAndExactScope() throws {
        var p = P(); p.load(.enabled); p.setScene(.active)
        let t = try XCTUnwrap(p.begin(.unlock,current:.access))
        p.setScene(.inactive); p.complete(t,verified:true)
        XCTAssertNil(p.approved(current:.access)); XCTAssertFalse(p.consume(t,current:.access))
        p.setScene(.active); XCTAssertTrue(p.consume(t,current:.access))
        XCTAssertTrue(p.permits(.access,actuallyActive:true))
        XCTAssertFalse(p.permits(a,actuallyActive:true))
    }

    func testSeparateAuthenticatedEnableDisableAndRepairRequireDurableConfirmation() throws {
        var p = P(); p.load(.disabled); p.select(a); p.setScene(.active)
        let enable = try XCTUnwrap(p.begin(.enable,current:a)); p.complete(enable,verified:true)
        XCTAssertTrue(p.consume(enable,current:a,persisted:.enabled))
        XCTAssertTrue(p.permits(a,actuallyActive:true))
        let disable = try XCTUnwrap(p.begin(.disable,current:a)); p.complete(disable,verified:false)
        XCTAssertFalse(p.consume(disable,current:a,persisted:.disabled)); XCTAssertEqual(p.configuration,.enabled)
        let retry = try XCTUnwrap(p.begin(.disable,current:a)); p.complete(retry,verified:true)
        XCTAssertFalse(p.consume(retry,current:a,persisted:nil)); XCTAssertEqual(p.configuration,.unknown)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        let repair = try XCTUnwrap(p.begin(.repair,current:a)); p.complete(repair,verified:true)
        XCTAssertFalse(p.consume(repair,current:a,persisted:.disabled)); XCTAssertFalse(p.permits(a,actuallyActive:true))
        let freshRepair = try XCTUnwrap(p.begin(.repair,current:a)); p.complete(freshRepair,verified:true)
        XCTAssertTrue(p.consume(freshRepair,current:a,persisted:.enabled)); XCTAssertTrue(p.permits(a,actuallyActive:true))
        XCTAssertEqual(p.configuration,.enabled)
        p.setScene(.background); p.setScene(.active)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
    }

    func testUnauthenticatedAccessCannotAdmitAwaitingVerifiedReadyAndRecoveryIsScoped() throws {
        var p = P(); p.load(.enabled); p.setScene(.active)
        let access = try XCTUnwrap(p.begin(.unlock,current:.access))
        p.complete(access,verified:true); XCTAssertTrue(p.consume(access,current:.access))
        XCTAssertTrue(p.permits(.access,actuallyActive:true))
        XCTAssertFalse(p.permits(.awaitingVerifiedConnection,actuallyActive:true))
        p.select(.awaitingVerifiedConnection)
        XCTAssertFalse(p.permits(.awaitingVerifiedConnection,actuallyActive:true))
        let retry = try XCTUnwrap(p.begin(.unlock,current:.awaitingVerifiedConnection))
        p.complete(retry,verified:true); XCTAssertTrue(p.consume(retry,current:.awaitingVerifiedConnection))
        XCTAssertFalse(p.permits(.awaitingVerifiedConnection,actuallyActive:true))
        XCTAssertTrue(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:true))
        XCTAssertFalse(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:false))
        XCTAssertNil(p.begin(.disable,current:.awaitingVerifiedConnection))
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        p.select(a)
        XCTAssertFalse(p.permits(a,actuallyActive:true))
        XCTAssertFalse(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:true))
        let fresh = try XCTUnwrap(p.begin(.unlock,current:a)); p.complete(fresh,verified:true)
        XCTAssertTrue(p.consume(fresh,current:a)); XCTAssertTrue(p.permits(a,actuallyActive:true))
        p.select(.init(owner:0,generation:1))
        XCTAssertNil(p.begin(.unlock,current:.init(owner:0,generation:1)))
        XCTAssertFalse(p.permits(.init(owner:0,generation:1),actuallyActive:true))
    }

    func testRepairInAwaitingScopeDoesNotAdmitProtectedContent() throws {
        var p = P(); p.select(.awaitingVerifiedConnection); p.setScene(.active)
        let t = try XCTUnwrap(p.begin(.repair,current:.awaitingVerifiedConnection))
        p.complete(t,verified:true)
        p.setScene(.inactive)
        XCTAssertFalse(p.consume(t,current:.awaitingVerifiedConnection,persisted:.enabled))
        p.setScene(.active)
        XCTAssertTrue(p.consume(t,current:.awaitingVerifiedConnection,persisted:.enabled))
        XCTAssertFalse(p.permits(.awaitingVerifiedConnection,actuallyActive:true))
        XCTAssertTrue(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:true))
        p.setScene(.background); p.setScene(.active)
        XCTAssertFalse(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:true))
    }

    func testDisabledConfigurationStillWaitsForVerifiedReadyButRequiresNoBiometricRecovery() {
        var p = P(); p.load(.disabled); p.setScene(.active)
        XCTAssertTrue(p.permits(.access,actuallyActive:true))
        p.select(.awaitingVerifiedConnection)
        XCTAssertFalse(p.permits(.awaitingVerifiedConnection,actuallyActive:true))
        XCTAssertTrue(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:true))
        XCTAssertFalse(p.permitsConnectionRecovery(.awaitingVerifiedConnection,actuallyActive:false))
        p.select(a)
        XCTAssertTrue(p.permits(a,actuallyActive:true))
    }
}
