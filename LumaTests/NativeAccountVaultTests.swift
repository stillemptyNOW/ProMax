import Foundation
import XCTest
@testable import ProMax

final class NativeAccountVaultTests: XCTestCase {
    @MainActor private func make(_ store: SyntheticVaultStore) -> NativeAccountVault {
        NativeAccountVault(storage: NativeAccountVaultStorageAdapter(items: store, markers: store))
    }
    @MainActor private func add(_ vault: NativeAccountVault, owner: Int64, secret: String) throws -> NativeAccountVaultChoice {
        let lease = try vault.begin(nil)
        XCTAssertNil(try vault.resumeSecret(lease))
        let result = try vault.commit(lease,verifiedOwner:owner,token:secret,current:{ true })
        XCTAssertEqual(result.scope.accountID,owner)
        let listed = try vault.choices().choices
        return try XCTUnwrap(listed.first { item in
            if case .account(let slot) = item.choice { return slot.owner == owner }
            return false
        }?.choice)
    }

    private func slot(_ choice: NativeAccountVaultChoice) throws -> NativeAccountVaultSlot {
        guard case .account(let slot) = choice else { throw NativeAccountVaultError.corrupt }
        return slot
    }

    @MainActor func testChooserDoesNotReadTokensAndExplicitMigrationCommitsThenRetiresLegacy() throws {
        let store = SyntheticVaultStore(legacy:"fixture-legacy")
        let vault = make(store)
        XCTAssertEqual(try vault.choices().choices,[.init(choice:.legacy,state:.available)])
        XCTAssertEqual(store.secretReads,0)
        XCTAssertThrowsError(try vault.begin(nil))
        let lease = try vault.begin(.legacy)
        XCTAssertEqual(try vault.resumeSecret(lease),"fixture-legacy")
        XCTAssertNil(vault.active)
        XCTAssertNil(store.data)
        let result = try vault.commit(lease,verifiedOwner:41,token:"fixture-rotated",current:{ true })
        XCTAssertEqual(result.scope.accountID,41)
        XCTAssertFalse(result.legacyCleanupPending)
        XCTAssertNil(store.legacy)
        XCTAssertTrue(store.markers.contains(.legacy))
        XCTAssertEqual(store.operations,["journal","insertToken","blockLegacy","registryCommit","eraseLegacy"])
        let raw = try XCTUnwrap(store.data)
        XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains("fixture"))
        XCTAssertFalse(String(reflecting:lease).contains("fixture"))
        let choice = try XCTUnwrap(vault.choices().choices.first?.choice)
        XCTAssertEqual(try slot(choice).owner,41)
        let restarted = make(store)
        XCTAssertNil(restarted.active)
        XCTAssertEqual(try restarted.choices().choices,[.init(choice:choice,state:.available)])
    }

    @MainActor func testWrongOwnerResumeAndDuplicateAddCannotOverwrite() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault,owner:1,secret:"fixture-A")
        let b = try add(vault,owner:2,secret:"fixture-B")
        let before = store.data, records = store.records
        let resume = try vault.begin(a)
        XCTAssertEqual(try vault.resumeSecret(resume),"fixture-A")
        XCTAssertThrowsError(try vault.commit(resume,verifiedOwner:2,token:"wrong",current:{ true }))
        XCTAssertNil(vault.active)
        XCTAssertEqual(store.data,before)
        XCTAssertEqual(store.records,records)
        let duplicate = try vault.begin(nil)
        XCTAssertThrowsError(try vault.commit(duplicate,verifiedOwner:2,token:"duplicate",current:{ true }))
        XCTAssertEqual(store.data,before)
        XCTAssertEqual(store.records,records)
        XCTAssertTrue(try vault.choices().choices.contains(.init(choice:b,state:.available)))
    }

    @MainActor func testCrashAtMigrationStepsAlwaysLeavesOneSafeExplicitRoute() throws {
        let steps = ["journal","insertToken","blockLegacy","registryCommit","eraseLegacy"]
        for step in steps {
            for timing in [SyntheticVaultStore.Timing.before,.after] {
                let store = SyntheticVaultStore(legacy:"legacy")
                let vault = make(store)
                let lease = try vault.begin(.legacy)
                store.fault = .init(step:step,timing:timing)
                _ = try? vault.commit(lease,verifiedOwner:42,token:"new",current:{ true })
                let restarted = make(store)
                XCTAssertNil(restarted.active)
                try restarted.recoverPending()
                let choice = try XCTUnwrap(restarted.choices().choices.first,step)
                XCTAssertEqual(try restarted.choices().choices.count,1,step)
                if choice.choice == .legacy {
                    XCTAssertEqual(choice.state,.available,step)
                    XCTAssertEqual(store.legacy,"legacy",step)
                    XCTAssertTrue(store.records.isEmpty,step)
                    XCTAssertFalse(store.markers.contains(.legacy),step)
                } else {
                    XCTAssertEqual(choice.state,.available,step)
                    let saved = try slot(choice.choice)
                    XCTAssertEqual(saved.owner,42,step)
                    XCTAssertEqual(store.records[saved.uuid]?.secret,"new",step)
                    XCTAssertTrue(store.markers.contains(.legacy),step)
                    if store.legacy != nil { try restarted.cleanupRetiredLegacy() }
                    XCTAssertNil(store.legacy,step)
                    XCTAssertEqual(try restarted.choices().choices,[choice],step)
                }
            }
        }
    }

    @MainActor func testAddCrashDoesNotReplaceOtherOwnerAndRecoveryNeverGuessesOrphanAccount() throws {
        let store = SyntheticVaultStore()
        let first = make(store)
        let a = try add(first,owner:1,secret:"fixture-A")
        let oldRecord = store.records[try slot(a).uuid]
        let lease = try first.begin(nil)
        store.fault = .init(step:"insertToken",timing:.after)
        XCTAssertThrowsError(try first.commit(lease,verifiedOwner:2,token:"fixture-B",current:{ true }))
        let second = make(store)
        XCTAssertThrowsError(try second.choices())
        store.fail.insert("eraseToken")
        XCTAssertThrowsError(try second.recoverPending())
        XCTAssertThrowsError(try second.choices())
        store.fail.remove("eraseToken")
        try second.recoverPending()
        XCTAssertEqual(try second.choices().choices,[.init(choice:a,state:.available)])
        XCTAssertEqual(store.records.count,1)
        XCTAssertEqual(store.records[try slot(a).uuid],oldRecord)
        XCTAssertNil(second.active)
    }

    @MainActor func testRecoveryDoesNotEraseSlotWithUnexpectedProtectedOwner() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault,owner:1,secret:"fixture-A")
        let lease = try vault.begin(nil)
        store.fault = .init(step:"insertToken",timing:.after)
        XCTAssertThrowsError(try vault.commit(lease,verifiedOwner:2,token:"fixture-B",current:{ true }))
        let pending = try XCTUnwrap(try NativeAccountVaultRegistry.decode(try XCTUnwrap(store.data)).journal)
        store.records[pending.slot.uuid] = NativeAccountVaultProtectedToken(owner:3,secret:"unexpected")
        let restarted = make(store)
        XCTAssertThrowsError(try restarted.recoverPending())
        XCTAssertEqual(store.records[pending.slot.uuid]?.owner,3)
        XCTAssertEqual(store.records[try slot(a).uuid]?.owner,1)
        XCTAssertThrowsError(try restarted.choices())
        XCTAssertNil(restarted.active)
    }

    @MainActor func testForgetBarrierBlocksAcrossRestartAndDoesNotTouchOtherAccount() throws {
        let store = SyntheticVaultStore()
        let first = make(store)
        let a = try add(first,owner:1,secret:"fixture-A")
        let b = try add(first,owner:2,secret:"fixture-B")
        store.fail.insert("eraseToken")
        XCTAssertEqual(try first.forget(a),.blockedNotErased)
        XCTAssertNil(first.active)
        let second = make(store)
        XCTAssertEqual(try second.choices().choices,[.init(choice:a,state:.denied),.init(choice:b,state:.available)])
        XCTAssertThrowsError(try second.begin(a))
        store.fail.remove("eraseToken")
        XCTAssertEqual(try second.forget(a),.erased)
        XCTAssertEqual(try second.choices().choices,[.init(choice:b,state:.available)])
        XCTAssertNil(store.records[try slot(a).uuid])
        XCTAssertEqual(store.records[try slot(b).uuid]?.secret,"fixture-B")
        XCTAssertNil(second.active)
        XCTAssertThrowsError(try second.forget(a)) // stale menu choice
    }

    @MainActor func testBothDurableRemovalFailuresAreNotReportedAsSuccess() throws {
        let store = SyntheticVaultStore()
        let first = make(store)
        let a = try add(first,owner:1,secret:"fixture-A")
        store.fail = ["blockSlot","eraseToken"]
        XCTAssertEqual(try first.forget(a),.notDurable)
        XCTAssertNil(first.active)
        XCTAssertEqual(try first.choices().choices,[.init(choice:a,state:.denied)])
        // It is impossible to promise a durable denial when both independent
        // writes failed. A fresh process still has no automatic active route.
        let restarted = make(store)
        XCTAssertNil(restarted.active)
        XCTAssertEqual(try restarted.choices().choices,[.init(choice:a,state:.available)])
    }

    @MainActor func testCorruptOrUnavailableRegistryNeverFallsBackToLegacy() throws {
        let store = SyntheticVaultStore(legacy:"fixture-legacy")
        let vault = make(store)
        for text in ["{}", "{\"schema\":1,\"revision\":0,\"legacyRetired\":false,\"slots\":[],\"token\":\"bad\"}",
                     "{\"schema\":1,\"schema\":1,\"revision\":0,\"legacyRetired\":true,\"slots\":[]}"] {
            store.data = Data(text.utf8)
            XCTAssertThrowsError(try vault.choices())
            XCTAssertThrowsError(try vault.begin(.legacy))
            XCTAssertEqual(store.secretReads,0)
        }
        store.data = nil; store.fail.insert("readRegistry")
        XCTAssertThrowsError(try vault.choices())
        XCTAssertThrowsError(try vault.begin(.legacy))
        XCTAssertEqual(store.secretReads,0)
    }

    @MainActor func testMissingWrongOwnerAndStaleRegistrySlotNeverYieldCredential() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault,owner:1,secret:"fixture-A")
        let id = try slot(a)
        store.records.removeValue(forKey:id.uuid)
        XCTAssertEqual(try vault.choices().choices,[.init(choice:a,state:.missingCredential)])
        XCTAssertThrowsError(try vault.begin(a))
        store.records[id.uuid] = NativeAccountVaultProtectedToken(owner:2,secret:"fixture-B")
        let wrong = try vault.begin(a)
        XCTAssertThrowsError(try vault.resumeSecret(wrong))
        vault.cancel(wrong)
        XCTAssertEqual(try vault.forget(a), .blockedNotErased)
        XCTAssertEqual(store.records[id.uuid]?.owner,2)
        XCTAssertTrue(store.markers.contains(a))
        store.records[id.uuid] = NativeAccountVaultProtectedToken(owner:1,secret:"fixture-A")
        XCTAssertEqual(try vault.forget(a), .erased)
        let restored = try add(vault, owner: 1, secret: "fixture-A-restored")
        let stale = try vault.begin(restored)
        let before = store.records
        var changed = try NativeAccountVaultRegistry.decode(try XCTUnwrap(store.data))
        try changed.advance()
        store.data = try changed.bytes()
        XCTAssertThrowsError(try vault.commit(stale,verifiedOwner:1,token:"stale",current:{ true }))
        XCTAssertEqual(store.records,before)
        XCTAssertNil(vault.active)
    }

    @MainActor func testTokenRotationAndCancelledAttemptKeepOnlyCorrectScope() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault,owner:1,secret:"fixture-A")
        let b = try add(vault,owner:2,secret:"fixture-B")
        let old = try vault.begin(a)
        vault.cancel(old)
        let current = try vault.begin(b)
        XCTAssertThrowsError(try vault.commit(old,verifiedOwner:1,token:"stale",current:{ true }))
        XCTAssertEqual(try vault.resumeSecret(current),"fixture-B")
        let result = try vault.commit(current,verifiedOwner:2,token:"fixture-rotated-B",current:{ true })
        XCTAssertEqual(result.scope.accountID,2)
        XCTAssertEqual(store.records[try slot(a).uuid]?.secret,"fixture-A")
        XCTAssertEqual(store.records[try slot(b).uuid]?.secret,"fixture-rotated-B")
    }

    @MainActor func testExplicitLegacyForgetAndRetiredRegistryDoNotAllowLegacyFallback() throws {
        let store = SyntheticVaultStore(legacy:"fixture-legacy")
        let vault = make(store)
        XCTAssertEqual(try vault.forget(.legacy),.erased)
        XCTAssertTrue(store.markers.contains(.legacy))
        XCTAssertNil(store.legacy)
        store.legacy = "unexpected old copy"
        let second = make(store)
        XCTAssertTrue(try second.choices().choices.isEmpty)
        XCTAssertTrue(try second.choices().legacyCleanupNeeded)
        XCTAssertThrowsError(try second.begin(.legacy))
        try second.cleanupRetiredLegacy()
        XCTAssertNil(store.legacy)
    }

    @MainActor func testExactNamespacesAndProtectedRecordCodecRejectCorruption() throws {
        let one = UUID(), two = UUID()
        let a = NativeAccountVaultItem.slot(one), b = NativeAccountVaultItem.slot(two)
        XCTAssertEqual(NativeAccountVaultItem.legacy.service, "io.github.stillemptynow.promax.max")
        XCTAssertEqual(NativeAccountVaultItem.legacy.account, "active")
        XCTAssertEqual(NativeAccountVaultItem.registry.service, a.service)
        XCTAssertNotEqual(a.service, NativeAccountVaultItem.legacy.service)
        XCTAssertEqual(a.account, "slot." + one.uuidString.lowercased())
        XCTAssertNotEqual(a.account, b.account)
        XCTAssertNotEqual(a.account, NativeAccountVaultItem.registry.account)
        let token = NativeAccountVaultProtectedToken(owner: 11, secret: "fixture-token")
        XCTAssertEqual(try NativeAccountVaultProtectedToken.decode(token.bytes(for: one), for: one), token)
        XCTAssertFalse(String(reflecting: token).contains("fixture-token"))
        XCTAssertThrowsError(try NativeAccountVaultProtectedToken(owner: 0, secret: "x").bytes(for: one))
        XCTAssertThrowsError(try NativeAccountVaultProtectedToken(owner: 1, secret: " ").bytes(for: one))
        XCTAssertThrowsError(try NativeAccountVaultProtectedToken(owner: 1,
            secret: String(repeating: "x", count: 65537)).bytes(for: one))
        let canonical = String(decoding: try token.bytes(for: one), as: UTF8.self)
        for raw in [
            "{}",
            canonical.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
            canonical.replacingOccurrences(of: "\"owner\":11", with: "\"owner\":11,\"owner\":11"),
            canonical.replacingOccurrences(of: "{", with: "{\"extra\":true,"),
            canonical.replacingOccurrences(of: "fixture-token", with: " ")
        ] {
            XCTAssertNotEqual(raw, canonical)
            XCTAssertThrowsError(try NativeAccountVaultProtectedToken.decode(Data(raw.utf8), for: one))
        }
        XCTAssertThrowsError(try NativeAccountVaultProtectedToken.decode(token.bytes(for: one), for: two))
        let store = SyntheticVaultStore()
        store.rawOverride[.legacy] = Data([0xff, 0x80])
        let vault = make(store)
        let lease = try vault.begin(.legacy)
        XCTAssertThrowsError(try vault.resumeSecret(lease))
        vault.cancel(lease)
        XCTAssertNil(vault.active)
        XCTAssertNil(store.data)
    }

    @MainActor func testScopeRevocationAndSameOwnerResumeNeverReviveOldScope() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault, owner: 21, secret: "fixture-A")
        let slotA = try slot(a)
        let old = try XCTUnwrap(vault.active)
        XCTAssertTrue(vault.admits(old, slot: slotA))
        XCTAssertFalse(vault.admits(old, slot: .init(owner: 21, uuid: UUID())))
        vault.deactivate()
        XCTAssertFalse(vault.admits(old, slot: slotA))
        let lease = try vault.begin(a)
        XCTAssertEqual(try vault.resumeSecret(lease), "fixture-A")
        let current = try vault.commit(lease, verifiedOwner: 21, token: "fixture-next", current: { true })
        XCTAssertEqual(current.slot, slotA)
        XCTAssertNotEqual(current.scope, old)
        XCTAssertTrue(vault.admits(current.scope, slot: slotA))
        XCTAssertFalse(vault.admits(old, slot: slotA))
        store.fail.insert("readRegistry")
        XCTAssertThrowsError(try vault.begin(a))
        XCTAssertFalse(vault.admits(current.scope, slot: slotA))
        XCTAssertNil(vault.activeSlot)
    }

    @MainActor func testEpochInvalidationDuringJournalPreventsActivationAndOrphanGuess() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        _ = try add(vault, owner: 1, secret: "fixture-A")
        let old = try XCTUnwrap(vault.active)
        let lease = try vault.begin(nil)
        var checks = 0
        XCTAssertThrowsError(try vault.commit(lease, verifiedOwner: 2, token: "fixture-B", current: {
            checks += 1
            // Initial proof and slot collision checks succeed; the next
            // check occurs after durable journal write, before token insert.
            return checks <= 2
        }))
        XCTAssertNotNil(try NativeAccountVaultRegistry.decode(XCTUnwrap(store.data)).journal)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertNil(vault.active)
        XCTAssertNil(vault.activeSlot)
        let restarted = make(store)
        try restarted.recoverPending()
        XCTAssertEqual(try restarted.choices().choices.count, 1)
        XCTAssertFalse(restarted.admits(old, slot: .init(owner: 1, uuid: UUID())))
    }

    @MainActor func testLegacyDenialArrivingBeforeCommitCannotBeUnwoundByAnOldAttempt() throws {
        let store = SyntheticVaultStore(legacy: "old-fixture")
        let vault = make(store)
        let lease = try vault.begin(.legacy)
        XCTAssertEqual(try vault.resumeSecret(lease), "old-fixture")
        store.markers.insert(.legacy)
        XCTAssertThrowsError(try vault.commit(lease, verifiedOwner: 27, token: "new-fixture",
                                               current: { true }))
        XCTAssertTrue(store.markers.contains(.legacy))
        XCTAssertNil(store.data)
        XCTAssertTrue(store.records.isEmpty)
        let restarted = make(store)
        try restarted.recoverPending()
        XCTAssertTrue(store.markers.contains(.legacy))
        XCTAssertThrowsError(try restarted.begin(.legacy))
    }

    @MainActor func testMalformedSlotDoesNotYieldTokenOrDeleteOtherOwner() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault, owner: 1, secret: "fixture-A")
        let b = try add(vault, owner: 2, secret: "fixture-B")
        let id = try slot(a).uuid
        store.rawOverride[.slot(id)] = Data(#"{"owner":1,"secret":"bad","version":2}"#.utf8)
        let attempt = try vault.begin(a)
        XCTAssertThrowsError(try vault.resumeSecret(attempt))
        vault.cancel(attempt)
        XCTAssertEqual(try vault.forget(a), .blockedNotErased)
        XCTAssertNil(vault.active)
        XCTAssertNotNil(store.rawOverride[.slot(id)])
        XCTAssertEqual(store.records[try slot(b).uuid]?.secret, "fixture-B")
        XCTAssertTrue(store.markers.contains(a))
    }


    @MainActor func testCopiedSameOwnerOldSlotPayloadCannotResumeOrBeErasedByNewSlot() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let old = try add(vault, owner: 31, secret: "old-fixture")
        let oldID = try slot(old).uuid
        let bytes = try XCTUnwrap(store.read(.slot(oldID)))
        XCTAssertEqual(try vault.forget(old), .erased)
        let current = try add(vault, owner: 31, secret: "new-fixture")
        let newID = try slot(current).uuid
        XCTAssertNotEqual(oldID, newID)
        store.rawOverride[.slot(newID)] = bytes
        let attempt = try vault.begin(current)
        XCTAssertThrowsError(try vault.resumeSecret(attempt))
        vault.cancel(attempt)
        XCTAssertEqual(try vault.forget(current), .blockedNotErased)
        XCTAssertTrue(store.markers.contains(current))
        XCTAssertEqual(store.rawOverride[.slot(newID)], bytes)
        XCTAssertNil(vault.active)
    }

    @MainActor func testUnavailableProtectedTokenStillDeniesExactSlotWithoutErasure() throws {
        let store = SyntheticVaultStore()
        let vault = make(store)
        let a = try add(vault, owner: 1, secret: "fixture-A")
        let b = try add(vault, owner: 2, secret: "fixture-B")
        store.fail.insert("readToken")
        XCTAssertEqual(try vault.forget(a), .blockedNotErased)
        XCTAssertNil(vault.active)
        XCTAssertTrue(store.markers.contains(a))
        XCTAssertEqual(store.records.count, 2)
        let restarted = make(store)
        XCTAssertThrowsError(try restarted.begin(a))
        store.fail.remove("readToken")
        XCTAssertEqual(try restarted.forget(a), .erased)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.records[try slot(b).uuid]?.secret, "fixture-B")
    }


    @MainActor func testStorageAdapterRejectsUnexpectedPreimageAndOwnerBeforeWrites() throws {
        let store = SyntheticVaultStore()
        let adapter = NativeAccountVaultStorageAdapter(items: store, markers: store)
        var initial = NativeAccountVaultRegistry.empty(retired: true)
        let first = try initial.bytes()
        try adapter.replaceRegistry(expected: nil, with: first)
        try initial.advance()
        let next = try initial.bytes()
        let beforeWrites = store.operations
        XCTAssertThrowsError(try adapter.replaceRegistry(expected: nil, with: next))
        XCTAssertThrowsError(try adapter.replaceRegistry(expected: next, with: next))
        XCTAssertEqual(store.operations, beforeWrites)
        XCTAssertEqual(store.data, first)
        let uuid = UUID()
        let a = NativeAccountVaultProtectedToken(owner: 1, secret: "fixture-A")
        let b = NativeAccountVaultProtectedToken(owner: 2, secret: "fixture-B")
        try adapter.insertToken(uuid, a)
        let tokenWrites = store.operations
        XCTAssertThrowsError(try adapter.insertToken(uuid, b))
        XCTAssertThrowsError(try adapter.replaceToken(uuid, expected: a, with: b))
        XCTAssertThrowsError(try adapter.replaceToken(uuid, expected:
            NativeAccountVaultProtectedToken(owner: 1, secret: "wrong-old"), with: a))
        XCTAssertEqual(store.operations, tokenWrites)
        XCTAssertEqual(store.records[uuid], a)
    }

    @MainActor func testForgetCrashBeforeAfterEveryStepNeverOffersImplicitOtherOwner() throws {
        for step in ["blockSlot", "eraseToken", "registryCommit", "unblockSlot"] {
            for timing in [SyntheticVaultStore.Timing.before, .after] {
                let store = SyntheticVaultStore()
                let vault = make(store)
                let a = try add(vault, owner: 1, secret: "fixture-A")
                let b = try add(vault, owner: 2, secret: "fixture-B")
                store.fault = .init(step: step, timing: timing)
                _ = try? vault.forget(a)
                XCTAssertNil(vault.active)
                let restarted = make(store)
                XCTAssertNil(restarted.active)
                let choices = try restarted.choices().choices
                XCTAssertTrue(choices.contains(.init(choice: b, state: .available)), step)
                if let remaining = choices.first(where: { $0.choice == a }) {
                    XCTAssertEqual(remaining.state, .denied, step)
                    XCTAssertThrowsError(try restarted.begin(a), step)
                    XCTAssertEqual(try restarted.forget(a), .erased, step)
                }
                XCTAssertEqual(try restarted.choices().choices, [.init(choice: b, state: .available)], step)
                XCTAssertEqual(store.records[try slot(b).uuid]?.secret, "fixture-B", step)
                XCTAssertNil(restarted.active)
            }
        }
    }

}

/// Only low-level protected byte-item primitives and independent barriers are
/// faked. Every transaction and codec is the actual production candidate.
@MainActor
private final class SyntheticVaultStore: NativeAccountVaultCredentialItems, NativeAccountVaultDenyMarkers {
    enum Timing { case before, after }
    struct Fault { let step: String; let timing: Timing }
    enum Crash: Error { case interrupted }

    var data: Data?
    var records: [UUID: NativeAccountVaultProtectedToken] = [:]
    var legacy: String?
    var markers = Set<NativeAccountVaultChoice>()
    var rawOverride: [NativeAccountVaultItem: Data] = [:]
    var fault: Fault?
    var fail = Set<String>()
    private(set) var operations: [String] = []
    private(set) var secretReads = 0

    init(legacy: String? = nil) { self.legacy = legacy }

    private func mutate(_ name: String, _ action: () throws -> Void) throws {
        operations.append(name) // never payload bytes
        if fail.contains(name) { throw NativeAccountVaultError.storage }
        if fault?.step == name && fault?.timing == .before { fault = nil; throw Crash.interrupted }
        try action()
        if fault?.step == name && fault?.timing == .after { fault = nil; throw Crash.interrupted }
    }

    func exists(_ item: NativeAccountVaultItem) throws -> Bool {
        if fail.contains("exists") { throw NativeAccountVaultError.storage }
        if rawOverride[item] != nil { return true }
        switch item {
        case .registry: return data != nil
        case .slot(let uuid): return records[uuid] != nil
        case .legacy: return legacy != nil
        }
    }

    func read(_ item: NativeAccountVaultItem) throws -> Data? {
        if item == .registry {
            if fail.contains("readRegistry") { throw NativeAccountVaultError.storage }
        } else {
            secretReads += 1
            if fail.contains("readToken") { throw NativeAccountVaultError.storage }
        }
        if let raw = rawOverride[item] { return raw }
        switch item {
        case .registry: return data
        case .slot(let uuid): return try records[uuid]?.bytes(for: uuid)
        case .legacy: return legacy.map { Data($0.utf8) }
        }
    }

    private func write(_ item: NativeAccountVaultItem, _ next: Data, isInsert: Bool) throws {
        let step: String
        switch item {
        case .registry:
            step = try NativeAccountVaultRegistry.decode(next).journal == nil ? "registryCommit" : "journal"
        case .slot:
            step = isInsert ? "insertToken" : "replaceToken"
        case .legacy: throw NativeAccountVaultError.stale
        }
        try mutate(step) {
            guard try exists(item) != isInsert else { throw NativeAccountVaultError.stale }
            switch item {
            case .registry: data = next
            case .slot(let uuid): records[uuid] = try NativeAccountVaultProtectedToken.decode(next, for: uuid)
            case .legacy: throw NativeAccountVaultError.stale
            }
            rawOverride.removeValue(forKey: item)
        }
    }

    func insert(_ item: NativeAccountVaultItem, _ next: Data) throws {
        try write(item, next, isInsert: true)
    }

    func update(_ item: NativeAccountVaultItem, _ next: Data) throws {
        try write(item, next, isInsert: false)
    }

    func erase(_ item: NativeAccountVaultItem) throws {
        switch item {
        case .registry: throw NativeAccountVaultError.stale
        case .slot(let uuid):
            try mutate("eraseToken") {
                records.removeValue(forKey: uuid)
                rawOverride.removeValue(forKey: item)
            }
        case .legacy:
            try mutate("eraseLegacy") {
                legacy = nil
                rawOverride.removeValue(forKey: item)
            }
        }
    }

    func blocked(_ choice: NativeAccountVaultChoice) throws -> Bool { markers.contains(choice) }

    func block(_ choice: NativeAccountVaultChoice) throws {
        try mutate(choice == .legacy ? "blockLegacy" : "blockSlot") { markers.insert(choice) }
    }

    func unblock(_ choice: NativeAccountVaultChoice) throws {
        try mutate(choice == .legacy ? "unblockLegacy" : "unblockSlot") { markers.remove(choice) }
    }
}
