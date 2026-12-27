import XCTest
@testable import ProMax

final class NativeChatBiometricGateTests: XCTestCase {
    private typealias Gate = NativeChatBiometricGate

    @MainActor private final class Fake: NativeChatBiometricAuthenticator {
        var result: CheckedContinuation<NativeChatBiometricResult,Never>?
        var cancelled = 0
        func authenticate() async -> NativeChatBiometricResult {
            await withCheckedContinuation { result = $0 }
        }
        // Simulate an OS result that still arrives after cancellation.
        func cancel() { cancelled += 1 }
        func finish(_ outcome: NativeChatBiometricResult) {
            let pending = result; result = nil; pending?.resume(returning:outcome)
        }
    }

    @MainActor private func waitForPrompt(_ fake: Fake, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1000 {
            if fake.result != nil { return }
            await Task.yield()
        }
        XCTFail("Expected pending synthetic prompt",file:file,line:line)
        throw CancellationError()
    }

    @MainActor private func connected(owner: Int64 = 1, generation: Int = 7) -> Gate.Connection {
        Gate.Connection(owner:owner,generation:generation)!
    }

    @MainActor private func open(_ gate: Gate, connection: Gate.Connection,
                                chat: Int64 = -42) throws -> Gate.Route {
        let room = try XCTUnwrap(Gate.Room(connection:connection,chat:chat))
        return try XCTUnwrap(gate.open(room,verifiedCurrent:room))
    }

    @MainActor private func loaded(_ gate: Gate, _ connection: Gate.Connection,
                                  locked: Set<Int64> = [-42,99]) throws {
        gate.setScene(.active)
        let load = try XCTUnwrap(gate.selectConnection(connection))
        XCTAssertTrue(gate.loadSucceeded(load,locked:locked))
    }

    @MainActor func testUnknownConfigurationAndWrongLiveRoomNeverPromptOrDisplay() async throws {
        let fake = Fake(), gate = Gate(makeAuthenticator:{ fake })
        let connection = connected(), other = connected(owner:2)
        let room = try XCTUnwrap(Gate.Room(connection:connection,chat:-42))
        let wrong = try XCTUnwrap(Gate.Room(connection:other,chat:-42))
        XCTAssertNil(Gate.Connection(owner:0,generation:7))
        XCTAssertNil(Gate.Connection(owner:1,generation:-1))
        XCTAssertNil(Gate.Room(connection:connection,chat:0))
        gate.setScene(.active)
        let stale = try XCTUnwrap(gate.selectConnection(connection))
        let load = try XCTUnwrap(gate.selectConnection(other))
        XCTAssertFalse(gate.loadSucceeded(stale,locked:[]))
        gate.loadFailed(load)
        XCTAssertFalse(gate.settingsReady)
        XCTAssertNil(gate.open(wrong,verifiedCurrent:wrong))
        XCTAssertFalse(gate.mayDisplayOrSearchPreview(wrong,verifiedConnection:other))
        try loaded(gate,connection,locked:[-42])
        XCTAssertNil(gate.open(room,verifiedCurrent:wrong))
        XCTAssertFalse(gate.mayDisplayOrSearchPreview(room,verifiedConnection:other))
        XCTAssertNil(fake.result)
    }

    @MainActor func testRealApprovalWaitsForActiveAndDoesNotReleasePreview() async throws {
        let fake = Fake(), gate = Gate(makeAuthenticator:{ fake })
        let connection = connected()
        try loaded(gate,connection)
        let route = try open(gate,connection:connection)
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        let pending = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(fake)
        gate.setScene(.inactive)
        XCTAssertTrue(gate.requiresSnapshotCover)
        fake.finish(.verified)
        let outcome = await pending.value
        XCTAssertEqual(outcome,.awaitingForeground)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        gate.setScene(.active)
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        XCTAssertTrue(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertTrue(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayOrSearchPreview(route.room,verifiedConnection:connection))
        gate.close(route)
        let reopened = try open(gate,connection:connection)
        XCTAssertNotEqual(route,reopened)
        XCTAssertFalse(gate.mayDisplayConversation(reopened,verifiedCurrent:reopened.room))
    }

    @MainActor func testOwnerAndSameOwnerGenerationChangeRevokePendingPrompt() async throws {
        for next in [connected(owner:2),connected(generation:8)] {
            let fake = Fake(), gate = Gate(makeAuthenticator:{ fake })
            let first = connected()
            try loaded(gate,first)
            let old = try open(gate,connection:first)
            var actual: Gate.Room? = old.room
            let task = Task { await gate.requestUnlock(old,currentRoom:{ actual }) }
            try await waitForPrompt(fake)
            try loaded(gate,next)
            let current = try open(gate,connection:next)
            actual = current.room
            XCTAssertEqual(fake.cancelled,1)
            fake.finish(.verified)
            let outcome = await task.value
            XCTAssertEqual(outcome,.cancelled)
            XCTAssertFalse(gate.consumeUnlock(old,verifiedCurrent:actual))
            XCTAssertFalse(gate.consumeUnlock(current,verifiedCurrent:actual))
            XCTAssertFalse(gate.mayDisplayConversation(current,verifiedCurrent:actual))
        }
    }

    @MainActor func testBackgroundCancelsPromptAndRevokesConsumedGrant() async throws {
        let first = Fake(), second = Fake()
        var queue = [first,second]
        let gate = Gate(makeAuthenticator:{ queue.removeFirst() }), connection = connected()
        try loaded(gate,connection)
        let route = try open(gate,connection:connection)
        let stale = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(first)
        gate.setScene(.background); gate.setScene(.active)
        first.finish(.verified)
        let staleOutcome = await stale.value
        XCTAssertEqual(staleOutcome,.cancelled)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        let fresh = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(second)
        second.finish(.verified)
        let freshOutcome = await fresh.value
        XCTAssertEqual(freshOutcome,.approved)
        XCTAssertTrue(gate.consumeUnlock(route,verifiedCurrent:route.room))
        gate.setScene(.background); gate.setScene(.active)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
    }

    @MainActor func testReopenedSameChatDoesNotAcceptOldRouteAndOverlapsDenied() async throws {
        let first = Fake(), second = Fake(), connection = connected()
        var queue = [first,second]
        let gate = Gate(makeAuthenticator:{ queue.removeFirst() })
        try loaded(gate,connection)
        let old = try open(gate,connection:connection)
        let stale = Task { await gate.requestUnlock(old,currentRoom:{ old.room }) }
        try await waitForPrompt(first)
        let overlap = await gate.requestUnlock(old,currentRoom:{ old.room })
        XCTAssertEqual(overlap,.denied)
        let current = try open(gate,connection:connection)
        let fresh = Task { await gate.requestUnlock(current,currentRoom:{ current.room }) }
        try await waitForPrompt(second)
        first.finish(.verified)
        let staleOutcome = await stale.value
        XCTAssertEqual(staleOutcome,.cancelled)
        XCTAssertEqual(second.cancelled,0)
        XCTAssertFalse(gate.mayDisplayConversation(current,verifiedCurrent:current.room))
        second.finish(.verified)
        let freshOutcome = await fresh.value
        XCTAssertEqual(freshOutcome,.approved)
        XCTAssertFalse(gate.consumeUnlock(old,verifiedCurrent:current.room))
        XCTAssertTrue(gate.consumeUnlock(current,verifiedCurrent:current.room))
    }

    @MainActor func testCancelledCallerAndMissingLiveWitnessCannotUnlockEvenBeforeScopeUpdate() async throws {
        let first = Fake(), second = Fake(), connection = connected()
        var queue = [first,second]
        let gate = Gate(makeAuthenticator:{ queue.removeFirst() })
        try loaded(gate,connection)
        let route = try open(gate,connection:connection)
        let cancelled = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(first)
        cancelled.cancel()
        first.finish(.verified)
        let cancelledOutcome = await cancelled.value
        XCTAssertEqual(cancelledOutcome,.cancelled)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        var witness: Gate.Room? = route.room
        let stale = Task { await gate.requestUnlock(route,currentRoom:{ witness }) }
        try await waitForPrompt(second)
        witness = nil
        second.finish(.verified)
        let staleOutcome = await stale.value
        XCTAssertEqual(staleOutcome,.cancelled)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:nil))
    }

    @MainActor func testUnavailableFailedAndCancelledPlatformResultsRemainLocked() async throws {
        let connection = connected()
        for (result, expected) in [(NativeChatBiometricResult.unavailable,Gate.UnlockOutcome.unavailable),(.failed,.failed),(.cancelled,.cancelled)] {
            let fake = Fake(), gate = Gate(makeAuthenticator:{ fake })
            try loaded(gate,connection)
            let route = try open(gate,connection:connection)
            let pending = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
            try await waitForPrompt(fake)
            fake.finish(result)
            let outcome = await pending.value
            XCTAssertEqual(outcome,expected)
            XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
            XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        }
    }

    @MainActor func testApprovalCannotBeConsumedWithStaleWitnessOrAfterLogout() async throws {
        let fake = Fake(), gate = Gate(makeAuthenticator:{ fake }), connection = connected()
        try loaded(gate,connection)
        let route = try open(gate,connection:connection)
        let pending = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(fake)
        fake.finish(.verified)
        let outcome = await pending.value
        XCTAssertEqual(outcome,.approved)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:nil))
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
        XCTAssertNil(gate.selectConnection(nil))
        XCTAssertFalse(gate.settingsReady)
        XCTAssertFalse(gate.mayDisplayOrSearchPreview(route.room,verifiedConnection:connection))
    }

    @MainActor func testCallerCancelledAfterApprovalCannotConsumeItLater() async throws {
        let fake = Fake(), gate = Gate(makeAuthenticator:{ fake }), connection = connected()
        try loaded(gate,connection)
        let route = try open(gate,connection:connection)
        let pending = Task { await gate.requestUnlock(route,currentRoom:{ route.room }) }
        try await waitForPrompt(fake)
        fake.finish(.verified)
        let outcome = await pending.value
        XCTAssertEqual(outcome,.approved)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return gate.consumeUnlock(route,verifiedCurrent:route.room)
        }
        let consumed = await cancelled.value
        XCTAssertFalse(consumed)
        XCTAssertFalse(gate.consumeUnlock(route,verifiedCurrent:route.room))
        XCTAssertFalse(gate.mayDisplayConversation(route,verifiedCurrent:route.room))
    }

}
