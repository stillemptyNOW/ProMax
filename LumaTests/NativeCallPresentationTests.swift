import Foundation
import XCTest
@testable import ProMax

// Pure state/clock tests. No view is rendered, no CallKit provider is
// instantiated, and no AVAudioSession or real account is accessed.
final class NativeCallPresentationTests: XCTestCase {
    private func state(_ phase: NativeVoiceCallPhase, role: NativeVoiceCallRole = .callee,
                       interactive: Bool = true, muted: Bool = false,
                       output: NativeVoiceOutputRoute? = nil, pending: NativeCallSurfaceAction? = nil,
                       elapsed: NativeVoiceElapsedClock = .init()) -> NativeCallSurfaceState {
        .init(identity: .init(verifiedDisplayName: "Алекс Мельников"), role: role, phase: phase,
              elapsed: elapsed, interactive: interactive, muted: muted, output: output,
              pending: pending, error: nil)
    }

    func testIncomingOnlyHasAnswerAndDecline() {
        let incoming = state(.prepared)
        XCTAssertEqual(incoming.actions, [.decline, .answer])
        XCTAssertFalse(incoming.activeElapsed)
        XCTAssertEqual(incoming.status, "Входящий звонок")
        XCTAssertFalse(incoming.canDismiss)
    }

    func testIncomingPermissionDeniedKeepsDeclineButNotAnswer() {
        var incoming = state(.prepared)
        incoming.answerAllowed = false
        XCTAssertEqual(incoming.actions,[.decline])
        XCTAssertTrue(incoming.canPerform(.decline))
        XCTAssertFalse(incoming.canPerform(.answer))
    }

    func testUnscopedProviderAudioCannotActivateReplacementOrBeforeAnswer() {
        var fence = NativeCallProviderFence()
        let old = UUID(), other = UUID()
        XCTAssertNil(fence.didActivate())
        XCTAssertFalse(fence.arm(old))
        XCTAssertTrue(fence.claim(old))
        XCTAssertFalse(fence.claim(other))
        XCTAssertNil(fence.didActivate())
        XCTAssertNil(fence.didDeactivate())
        XCTAssertFalse(fence.arm(other))
        XCTAssertTrue(fence.owns(old))
        XCTAssertTrue(fence.arm(old))
        XCTAssertFalse(fence.arm(old))
        XCTAssertEqual(fence.didActivate(),old)
        XCTAssertNil(fence.didActivate())
        XCTAssertEqual(fence.didDeactivate(),old)
        XCTAssertNil(fence.didDeactivate())
        XCTAssertEqual(fence.didActivate(),old)

        XCTAssertTrue(fence.retire())
        XCTAssertFalse(fence.owns(old))
        XCTAssertFalse(fence.claim(other))
        XCTAssertFalse(fence.arm(other))
        XCTAssertNil(fence.didActivate())
        XCTAssertNil(fence.didDeactivate())
        XCTAssertFalse(fence.retire())

        var newProvider = NativeCallProviderFence()
        XCTAssertTrue(newProvider.claim(other))
        XCTAssertNil(newProvider.didActivate())
        XCTAssertNil(fence.didActivate(),"Old provider callback cannot carry new ownership")
        XCTAssertTrue(newProvider.arm(other))
        XCTAssertEqual(newProvider.didActivate(),other)
    }

    func testUnboundLeaseCannotPresentIncomingOrOutgoingSystemCall() {
        let any = NativeVoiceAuthorizationLease()
        XCTAssertTrue(any.valid)
        XCTAssertFalse(any.permitsSystemPresentation(role:.caller,conversation:"fixture",handle:"22"))
        XCTAssertFalse(any.permitsSystemPresentation(role:.callee,conversation:"fixture",handle:"22"))
    }

    func testOutgoingRingingCannotShowActiveControls() {
        let ringing = state(.ringing, role: .caller, output: .speaker)
        XCTAssertEqual(ringing.actions, [.cancel])
        XCTAssertFalse(ringing.activeElapsed)
        XCTAssertEqual(ringing.status, "Ожидаем ответа")
    }

    func testUnboundPresentationHasNoLiveActions() {
        for phase in [NativeVoiceCallPhase.prepared, .ringing, .connecting, .active] {
            XCTAssertTrue(state(phase, interactive: false).actions.isEmpty)
        }
    }

    func testActiveControlsUseActualMuteAndRouteCapability() {
        XCTAssertEqual(state(.active, output: .receiver).actions, [.mute, .speakerOn, .end])
        XCTAssertEqual(state(.active, muted: true, output: .speaker).actions, [.unmute, .speakerOff, .end])
        XCTAssertEqual(state(.active, output: .external).actions, [.mute, .end])
        XCTAssertEqual(state(.active, output: nil).actions, [.mute, .end])
    }

    func testHangupNotBlockedByPendingMuteOrAnswer() {
        let active = state(.active, output: .receiver, pending: .mute)
        XCTAssertTrue(active.canPerform(.end))
        XCTAssertFalse(active.canPerform(.mute))
        XCTAssertFalse(active.canPerform(.speakerOn))

        let incoming = state(.prepared, pending: .answer)
        XCTAssertTrue(incoming.canPerform(.decline))
        XCTAssertFalse(incoming.canPerform(.answer))
        XCTAssertFalse(state(.active, pending: .end).canPerform(.end))
    }

    func testSupersededUnmuteAcknowledgementCannotRestoreMicrophone() {
        var intent = NativeVoiceMuteIntent()
        let initialMute = intent.begin(true)
        XCTAssertTrue(intent.muted)
        XCTAssertTrue(intent.acknowledge(initialMute, value: true))
        let previousUnmute = intent.begin(false)
        XCTAssertTrue(intent.muted)  // wait for its server confirmation
        let newerMute = intent.begin(true)
        XCTAssertTrue(intent.muted)
        XCTAssertFalse(intent.acknowledge(previousUnmute, value: false))
        XCTAssertTrue(intent.muted)
        XCTAssertTrue(intent.acknowledge(newerMute, value: true))
        XCTAssertFalse(intent.acknowledge(previousUnmute, value: false))
        XCTAssertTrue(intent.muted)
        let currentUnmute = intent.begin(false)
        XCTAssertTrue(intent.acknowledge(currentUnmute, value: false))
        XCTAssertFalse(intent.muted)
        XCTAssertFalse(intent.acknowledge(currentUnmute, value: false))
        let terminalPending = intent.begin(false)
        intent.invalidate()
        XCTAssertTrue(intent.muted)
        XCTAssertFalse(intent.acknowledge(terminalPending, value: false))
        XCTAssertTrue(intent.muted)
        var replacement = NativeVoiceMuteIntent()
        _ = replacement.begin(true)
        XCTAssertFalse(replacement.acknowledge(terminalPending, value: false))
        XCTAssertTrue(replacement.muted)
    }

    func testClockAccumulatesOnlyConnectedSegments() {
        let now = ContinuousClock().now
        var clock = NativeVoiceElapsedClock()
        clock.setConnected(false, at: now)
        XCTAssertFalse(clock.hasConnected)
        XCTAssertEqual(clock.seconds(at: now.advanced(by: .seconds(85))), 0)
        clock.setConnected(true, at: now.advanced(by: .seconds(85)))
        XCTAssertTrue(clock.hasConnected)
        XCTAssertEqual(clock.seconds(at: now.advanced(by: .seconds(90))), 5)
        clock.setConnected(true, at: now.advanced(by: .seconds(88))) // repeated active event
        clock.setConnected(false, at: now.advanced(by: .seconds(90)))
        XCTAssertEqual(clock.seconds(at: now.advanced(by: .seconds(120))), 5)
        clock.setConnected(true, at: now.advanced(by: .seconds(120)))
        XCTAssertEqual(clock.seconds(at: now.advanced(by: .seconds(124))), 9)

        let interrupted = state(.connecting, role: .caller, elapsed: clock)
        XCTAssertEqual(interrupted.status, "Восстанавливаем связь")
        XCTAssertEqual(interrupted.actions, [.end])
        XCTAssertFalse(interrupted.activeElapsed)
        XCTAssertTrue(state(.active, elapsed: clock).activeElapsed)
    }

    func testTerminalPhaseOffersDismissButNoFakeCallControls() {
        let done = state(.ended(.remote))
        XCTAssertTrue(done.canDismiss)
        XCTAssertTrue(done.actions.isEmpty)
        XCTAssertFalse(done.activeElapsed)
        XCTAssertEqual(state(.ended(.unsupported)).status, "Этот тип звонка недоступен")
    }

    func testIdentityFallbackAndDurationFormatting() {
        XCTAssertEqual(NativeCallIdentity(verifiedDisplayName: "  \n").name, "Контакт MAX")
        XCTAssertNil(NativeCallIdentity(verifiedDisplayName: nil).initials)
        XCTAssertEqual(NativeCallIdentity(verifiedDisplayName: " Алекс Мельников ").initials, "АМ")
        XCTAssertEqual(NativeCallSurfaceState.durationText(-1), "00:00")
        XCTAssertEqual(NativeCallSurfaceState.durationText(74), "01:14")
        XCTAssertEqual(NativeCallSurfaceState.durationText(3662), "1:01:02")
    }
}
