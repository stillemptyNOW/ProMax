import Foundation
import AVFoundation
import CallKit

// Real system calling controls, backed by an actual audio session and WS2
// transport. This is intentionally not registered by the app until a verified
// native service bootstrap is integrated. Incoming background wake-ups must be
// delivered by signed PushKit + a real VoIP APNs provider, not a local timer.
@MainActor final class NativeVoiceCallKit: NSObject {
    private struct Entry {
        let uuid: UUID
        let session: NativeVoiceDirectCallSession
        var outgoingConnectedReported = false
        var endingBySystem = false
    }

    private let provider: CXProvider
    private let controller: CXCallController
    private var entry: Entry?
    private var actions: [UUID: CXAction] = [:]
    private var ringTimeout: Task<Void, Never>?
    private(set) var phase: NativeVoiceCallPhase = .prepared
    var onPhase: ((NativeVoiceCallPhase) -> Void)?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.includesCallsInRecents = false
        config.supportedHandleTypes = [.generic]
        provider = CXProvider(configuration:config)
        controller = CXCallController()
        super.init()
        provider.setDelegate(self, queue:.main)
    }

    // A foreground screen must never apply a control to a subsequent call.
    func isBound(to session: NativeVoiceDirectCallSession) -> Bool {
        entry?.session === session
    }

    // Only the verified MAX caller identity goes in the call record. Never use
    // a token, SDP, raw VCP, or push data as a caller's handle.
    func reportIncoming(session: NativeVoiceDirectCallSession, callerName: String,
                        contactHandle: String) async throws -> UUID {
        guard entry == nil, session.bootstrap.role == .callee,
              session.canPresent, !contactHandle.isEmpty else { throw NativeVoiceSessionError.unavailable }
        let uuid = UUID()
        bind(session:session, uuid:uuid)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type:.generic,value:contactHandle)
        update.localizedCallerName = callerName.isEmpty ? nil : callerName
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                provider.reportNewIncomingCall(with:uuid, update:update) { error in
                    if error == nil { continuation.resume(returning: ()) }
                    else { continuation.resume(throwing: NativeVoiceSessionError.unavailable) }
                }
            }
        } catch {
            if entry?.uuid == uuid {
                unbind(uuid)
                // Report failed: do not leave a local fake ringing UI.
                session.abort()
                phase = session.phase; onPhase?(phase)
            }
            throw error
        }
        if entry?.uuid == uuid && session.phase == .prepared {
            ringTimeout = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
                guard let self, self.entry?.uuid == uuid, session.phase == .prepared else { return }
                session.expirePending()
            }
        }
        return uuid
    }

    // Caller has explicitly dialed and the authenticated service has returned
    // a valid outgoing bootstrap. Do not construct one from a guessed profile.
    func startOutgoing(session: NativeVoiceDirectCallSession, contactHandle: String) async throws -> UUID {
        guard entry == nil, session.bootstrap.role == .caller,
              session.canPresent, !contactHandle.isEmpty else { throw NativeVoiceSessionError.unavailable }
        let uuid = UUID()
        bind(session:session, uuid:uuid)
        let action = CXStartCallAction(call:uuid, handle:CXHandle(type:.generic,value:contactHandle))
        action.isVideo = false
        do {
            try await transact(action)
            return uuid
        } catch {
            if entry?.uuid == uuid {
                unbind(uuid)
                // Outgoing server conversation already exists. Cancel it if the
                // real start transaction could not be performed.
                await session.end(reason:.local)
                phase = session.phase; onPhase?(phase)
            }
            throw error
        }
    }

    // The in-app answer goes through the same actual CallKit transaction as
    // the lock-screen action. No UI-only transition can answer a call.
    func requestAnswer() async throws {
        guard let entry, entry.session.bootstrap.role == .callee,
              entry.session.phase == .prepared else { throw NativeVoiceSessionError.badState }
        try await transact(CXAnswerCallAction(call:entry.uuid))
    }

    // Use this for an in-app hangup button so the real system call state ends.
    func requestEnd() async throws {
        guard let entry else { throw NativeVoiceSessionError.badState }
        do { try await transact(CXEndCallAction(call:entry.uuid)) }
        catch {
            await entry.session.end(reason:.local)
            throw error
        }
    }

    func requestMute(_ muted: Bool) async throws {
        guard let entry, entry.session.phase == .active else { throw NativeVoiceSessionError.badState }
        try await transact(CXSetMutedCallAction(call:entry.uuid, muted:muted))
    }

    func requestSpeaker(_ enabled: Bool) throws {
        guard let entry, entry.session.phase == .active else { throw NativeVoiceSessionError.badState }
        try entry.session.setSpeakerEnabled(enabled)
    }

    // Forward a verified, conversation-matched server terminal record even
    // before answer (e.g. the caller hung up / answered on another device).
    func remoteEnded(conversationID: String) {
        guard let entry, entry.session.bootstrap.conversationID == conversationID else { return }
        entry.session.remoteEnded()
    }

    private func transact(_ action: CXAction) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            controller.request(CXTransaction(action:action)) { error in
                if error == nil { continuation.resume(returning: ()) }
                else { continuation.resume(throwing: NativeVoiceSessionError.unavailable) }
            }
        }
    }

    private func bind(session: NativeVoiceDirectCallSession, uuid: UUID) {
        entry = .init(uuid:uuid, session:session)
        phase = .prepared; onPhase?(phase)
        session.onPhase = { [weak self] phase in self?.changed(uuid:uuid, phase:phase) }
    }

    private func unbind(_ uuid: UUID) {
        guard entry?.uuid == uuid else { return }
        ringTimeout?.cancel(); ringTimeout = nil
        entry?.session.onPhase = nil
        entry = nil
    }

    private func changed(uuid: UUID, phase: NativeVoiceCallPhase) {
        guard let item = entry, item.uuid == uuid else { return }
        self.phase = phase; onPhase?(phase)
        if phase == .active && item.session.bootstrap.role == .caller && !item.outgoingConnectedReported {
            entry?.outgoingConnectedReported = true
            provider.reportOutgoingCall(with:uuid, connectedAt:Date())
        }
        if case .ended(let reason) = phase, !item.endingBySystem {
            let code: CXCallEndedReason
            switch reason {
            case .local, .remote: code = .remoteEnded
            case .unanswered: code = .unanswered
            case .failed, .unsupported: code = .failed
            }
            provider.reportCall(with:uuid, endedAt:Date(), reason:code)
            unbind(uuid)
        }
    }

    // Complete a CallKit action at most once, even if a network response and
    // CallKit timeout arrive together.
    private func complete(_ action: CXAction, success: Bool) {
        guard actions.removeValue(forKey:action.uuid) != nil else { return }
        if success { action.fulfill() } else { action.fail() }
    }

    private func accept(_ action: CXAnswerCallAction) async {
        guard let item = entry, item.uuid == action.callUUID,
              item.session.bootstrap.role == .callee else { action.fail(); return }
        ringTimeout?.cancel(); ringTimeout = nil
        actions[action.uuid] = action
        do {
            try await item.session.begin()
            // Let the OS finish answering only after a real peer connection.
            // Do not wait for audioActive, which CallKit owns after fulfill.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(12))
            while entry?.uuid == item.uuid && actions[action.uuid] != nil &&
                    !item.session.negotiationReady && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard entry?.uuid == item.uuid, actions[action.uuid] != nil,
                  item.session.negotiationReady else {
                complete(action,success:false)
                if entry?.uuid == item.uuid { await item.session.end(reason:.failed) }
                return
            }
            complete(action,success:true)
        } catch {
            complete(action,success:false)
            if entry?.uuid == item.uuid { item.session.abort() }
        }
    }

    private func start(_ action: CXStartCallAction) async {
        guard let item = entry, item.uuid == action.callUUID,
              item.session.bootstrap.role == .caller else { action.fail(); return }
        actions[action.uuid] = action
        do {
            try await item.session.begin()
            guard entry?.uuid == item.uuid else { complete(action,success:false); return }
            provider.reportOutgoingCall(with:item.uuid, startedConnectingAt:Date())
            complete(action,success:true)
        } catch {
            complete(action,success:false)
            if entry?.uuid == item.uuid { item.session.abort() }
        }
    }

    private func end(_ action: CXEndCallAction) async {
        guard let item = entry, item.uuid == action.callUUID else { action.fail(); return }
        ringTimeout?.cancel(); ringTimeout = nil
        entry?.endingBySystem = true
        actions[action.uuid] = action
        if item.session.phase == .prepared && item.session.bootstrap.role == .callee {
            do { try await item.session.declinePending() }
            catch { item.session.abort() }
        } else {
            await item.session.end(reason:.local)
        }
        // Local call has ended and microphone is off; remote acknowledgement
        // may have failed and is separately signaled by session.phase.
        unbind(item.uuid)
        complete(action,success:true)
    }

    private func mute(_ action: CXSetMutedCallAction) async {
        guard let item = entry, item.uuid == action.callUUID else { action.fail(); return }
        actions[action.uuid] = action
        do {
            try await item.session.setMuted(action.isMuted)
            complete(action,success:entry?.uuid == item.uuid)
        } catch {
            complete(action,success:false)
        }
    }

    private func reset() {
        ringTimeout?.cancel(); ringTimeout = nil
        actions.removeAll()
        if let item = entry {
            unbind(item.uuid)
            item.session.abort()
            phase = item.session.phase; onPhase?(phase)
        }
    }
}

extension NativeVoiceCallKit: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor [weak self] in self?.reset() }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor [weak self] in
            guard let self else { action.fail(); return }
            await self.accept(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor [weak self] in
            guard let self else { action.fail(); return }
            await self.start(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor [weak self] in
            guard let self else { action.fail(); return }
            await self.end(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor [weak self] in
            guard let self else { action.fail(); return }
            await self.mute(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        Task { @MainActor [weak self] in
            guard let self, self.actions.removeValue(forKey:action.uuid) != nil else { return }
            // CallKit itself has timed out; do not fulfill stale actions.
            if let a = action as? CXCallAction, let item = self.entry, item.uuid == a.callUUID {
                item.session.abort()
                self.unbind(item.uuid)
            }
        }
    }
    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor [weak self] in self?.entry?.session.audioActivated(audioSession) }
    }
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor [weak self] in self?.entry?.session.audioDeactivated(audioSession) }
    }
}
