import Foundation
import XCTest
#if canImport(ProMax)
@testable import ProMax
#endif

final class DeletionLifecycleTests: XCTestCase {
    func testExplicitSelectionAndAtomicLocalFailure() {
        var gate = ConfirmedDeletionBatch<UUID>()
        let scope = ConfirmedDeletionScope.localNotes(thread: UUID())
        let a = UUID(), b = UUID()
        XCTAssertNil(gate.confirm(scope: scope, requested: [], eligibleOwnRows: [a]))
        XCTAssertNil(gate.confirm(scope: scope, requested: [a, b], eligibleOwnRows: [a]))
        let ticket = gate.confirm(scope: scope, requested: [a, b], eligibleOwnRows: [a, b])!
        XCTAssertNil(gate.confirm(scope: scope, requested: [a], eligibleOwnRows: [a]))
        let failure = gate.finish(ticket, successful: [], currentScope: scope, visible: true)!
        XCTAssertTrue(failure.removed.isEmpty)
        XCTAssertTrue(failure.animate.isEmpty)
        XCTAssertEqual(failure.failed, [a: .notAcknowledged, b: .notAcknowledged])
    }

    func testPartialAckAndStaleOrInvisibleCompletion() {
        let scope = ConfirmedDeletionScope.max(account: 7, chat: 9, generation: 1)
        let next = ConfirmedDeletionScope.max(account: 7, chat: 9, generation: 2)
        var gate = ConfirmedDeletionBatch<Int>()
        let ticket = gate.confirm(scope: scope, requested: [1, 2], eligibleOwnRows: [1, 2])!
        let partial = gate.finish(ticket, successful: [1], currentScope: scope, visible: true)!
        XCTAssertEqual(partial.removed, [1])
        XCTAssertEqual(partial.animate, [1])
        XCTAssertEqual(partial.failed, [2: .notAcknowledged])
        XCTAssertNil(gate.finish(ticket, successful: [2], currentScope: scope, visible: true))
        let hidden = gate.confirm(scope: scope, requested: [2], eligibleOwnRows: [2])!
        let accepted = gate.finish(hidden, successful: [2], currentScope: scope, visible: false)!
        XCTAssertEqual(accepted.removed, [2])
        XCTAssertTrue(accepted.animate.isEmpty)
        let stale = gate.confirm(scope: scope, requested: [3], eligibleOwnRows: [3])!
        XCTAssertNil(gate.finish(stale, successful: [3], currentScope: next, visible: true))
        let malformed = gate.confirm(scope: next, requested: [3], eligibleOwnRows: [3])!
        let result = gate.finish(malformed, successful: [8], currentScope: next, visible: true)!
        XCTAssertEqual(result.failed, [3: .invalidAcknowledgement])
        XCTAssertTrue(result.removed.isEmpty)
    }

    func testWireExactPayloadAndScopes() throws {
        XCTAssertEqual(MaxDeletionWire.requestOpcode, 66)
        XCTAssertEqual(MaxDeletionWire.notificationOpcode, 142)
        let fields = try XCTUnwrap(MaxDeletionWire.payload(account: 7, chat: -9,
            requested: [81, 80], eligibleOwnRows: [80,81,90], forEveryone: true))
        XCTAssertEqual(fields["messageIds"] as? [Int], [80,81])
        XCTAssertEqual(fields["chatId"] as? Int, -9)
        XCTAssertEqual(fields["itemType"] as? String, "REGULAR")
        XCTAssertEqual(fields["forMe"] as? Bool, false)
        XCTAssertEqual(MaxDeletionWire.payload(account: 7, chat: 9, requested: [80],
            eligibleOwnRows: [80], forEveryone: false)?["forMe"] as? Bool, true)
        XCTAssertNil(MaxDeletionWire.payload(account: 7, chat: 9,
            requested: [80, 90], eligibleOwnRows: [80], forEveryone: true))
        XCTAssertNil(MaxDeletionWire.payload(account: 7, chat: 9,
            requested: [0], eligibleOwnRows: [0], forEveryone: false))
    }

    func testAckExactIDsNoBlindSuccess() {
        XCTAssertEqual(MaxDeletionWire.confirmed(["messageIds": [80, "81"] as [Any]],
            chat: 9, requested: [80, 81, 82]), [80, 81])
        XCTAssertEqual(MaxDeletionWire.confirmed(["error":NSNull(),"messageIds":[80]],
            chat: 9, requested: [80]), [80])
        let badReplies: [[String: Any]] = [[:], ["ok": true], ["chatId": 10, "messageIds": [80]],
                                           ["messageIds": [true]], ["messageIds": [80.0]], ["messageIds": ["0"]],
                                           ["messageIds": [80, "80"] as [Any]], ["messageIds":[80,90]],
                                           ["error":false,"messageIds":[80]], ["error":"denied","messageIds":[80]]]
        for bad in badReplies {
            XCTAssertTrue(MaxDeletionWire.confirmed(bad, chat: 9, requested: [80]).isEmpty)
        }
    }

    func testNotificationExactChatAndValidIds() {
        let event = MaxDeletionWire.notification(["chat": ["id": -4], "messageIds": [19, "20"] as [Any]])
        XCTAssertEqual(event?.chat, -4)
        XCTAssertEqual(event?.ids, [19,20])
        XCTAssertEqual(MaxDeletionWire.notification(["chatId": 4, "chat": ["id": 4],
            "messageIds": [20]])?.ids, [20])
        XCTAssertNil(MaxDeletionWire.notification(["chatId": 4, "chat": ["id": 5],
            "messageIds": [20]]))
        XCTAssertNil(MaxDeletionWire.notification(["chatId": true, "messageIds": [20]]))
        XCTAssertNil(MaxDeletionWire.notification(["chatId": 4, "messageIds": [20, false] as [Any]]))
        XCTAssertNil(MaxDeletionWire.notification(["chatId": 4]))
    }

    func testRetentionOnlyKnownIncomingUnprotectedAndNeverResurrect() {
        let scope = DeletionTimelineScope(account: 7, generation: 1)
        var policy = DeletionTimelineTombstones()
        policy.select(scope)
        XCTAssertEqual(policy.removed(scope: scope, chat: 9, message: 100, knownSender: 8,
            retentionOptIn: true, existingUnprotectedPlaintext: true), .retainIncoming)
        XCTAssertEqual(policy.history(scope: scope, chat: 9, message: 100), .keepExistingDeletedOnly)
        for (mid, sender, optIn, plaintext, report) in [(101, 7, true, true, 7), (102, 8, false, true, 8),
                                                        (103, 8, true, false, 8), (104, 8, true, true, 9)] {
            XCTAssertEqual(policy.removed(scope: scope, chat: 9, message: mid, knownSender: sender,
                reportedSender: report, retentionOptIn: optIn, existingUnprotectedPlaintext: plaintext), .remove)
            XCTAssertEqual(policy.history(scope: scope, chat: 9, message: mid), .omit)
        }
        XCTAssertEqual(policy.removed(scope: scope, chat: 9, message: 105, knownSender: nil,
            retentionOptIn: true, existingUnprotectedPlaintext: true), .remove)
        XCTAssertEqual(policy.removed(scope: scope, chat: 9, message: 102, knownSender: 8,
            retentionOptIn: true, existingUnprotectedPlaintext: true), .remove)
        XCTAssertEqual(policy.disableRetention(), [DeletionTimelineKey(account: 7, chat: 9, message: 100)])
        XCTAssertEqual(policy.history(scope: scope, chat: 9, message: 100), .omit)
    }

    func testTombstonesScopeReconnectAndCapacityFailClosed() {
        let first = DeletionTimelineScope(account: 7, generation: 1)
        let next = DeletionTimelineScope(account: 7, generation: 2)
        let other = DeletionTimelineScope(account: 8, generation: 3)
        var policy = DeletionTimelineTombstones(capacity: 1)
        policy.select(first)
        policy.removed(scope: first, chat: 9, message: 1, knownSender: 7,
            retentionOptIn: true, existingUnprotectedPlaintext: true)
        policy.select(next)
        XCTAssertEqual(policy.history(scope: next, chat: 9, message: 1), .omit)
        XCTAssertNil(policy.removed(scope: first, chat: 9, message: 2, knownSender: 7,
            retentionOptIn: true, existingUnprotectedPlaintext: true))
        XCTAssertEqual(policy.removed(scope: next, chat: 9, message: 2, knownSender: 7,
            retentionOptIn: true, existingUnprotectedPlaintext: true), .remove)
        XCTAssertTrue(policy.requiresResync)
        XCTAssertEqual(policy.history(scope: next, chat: 9, message: 2), .requireResync)
        XCTAssertEqual(policy.history(scope: next, chat: 9, message: 1), .omit)
        policy.select(other)
        XCTAssertFalse(policy.requiresResync)
        XCTAssertEqual(policy.history(scope: other, chat: 9, message: 1), .accept)
        XCTAssertEqual(policy.history(scope: next, chat: 9, message: 1), .requireResync)
    }

    func testDustOnlyConfirmedVisibleGeometryAndBoundedStableSamples() throws {
        let ids = (0..<20).map { _ in UUID() }
        var frames: [UUID: CGRect] = [:]
        for (i,id) in ids.enumerated() {
            frames[id] = CGRect(x: 12, y: CGFloat(i) * 20, width: 90, height: 18)
        }
        let hidden = UUID(), unconfirmed = UUID()
        frames[hidden] = CGRect(x: 12,y: 800,width: 90,height: 18)
        frames[unconfirmed] = CGRect(x: 12,y: 0,width: 90,height: 18)
        let window = CGRect(x: 0,y: 0,width: 140,height: 460)
        let selection = Set(ids + [hidden])
        let first = try XCTUnwrap(DeletionDustBatch.make(confirmed: selection, frames: frames, viewport: window))
        let repeatBatch = try XCTUnwrap(DeletionDustBatch.make(confirmed: selection, frames: frames, viewport: window))
        XCTAssertEqual(first.bursts, repeatBatch.bursts)
        XCTAssertEqual(first.bursts.count, DeletionDustBatch.maximumBursts)
        XCTAssertFalse(first.bursts.contains { $0.id == hidden || $0.id == unconfirmed })
        for burst in first.bursts {
            XCTAssertLessThanOrEqual(burst.particles.count, DeletionDustBatch.maximumParticlesPerBurst)
            for particle in burst.particles {
                XCTAssertTrue(burst.frame.contains(particle.origin))
                let sample = try XCTUnwrap(particle.sample(progress: 0.6))
                XCTAssertTrue(sample.x.isFinite && sample.y.isFinite)
                XCTAssertGreaterThan(sample.radius, 0)
                XCTAssertTrue((0...1).contains(sample.opacity))
                XCTAssertNil(particle.sample(progress: 1))
            }
        }
        XCTAssertNil(DeletionDustBatch.make(confirmed: [], frames: frames, viewport: window))
        XCTAssertNil(DeletionDustBatch.make(confirmed: selection, frames: frames, viewport: .zero))
    }
}
