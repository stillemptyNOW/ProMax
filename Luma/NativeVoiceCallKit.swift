import Foundation
import AVFoundation
import CallKit

// CXProvider's audio activate/deactivate delegate callbacks have no call
// UUID. Until a real coordinator has a tested provider handover, give one
// provider instance exactly one immutable call owner. No delayed callback
// from that provider can be attributed to a different call.
struct NativeCallProviderFence {
    private(set) var owner: UUID?
    private(set) var retired = false
    private var armed = false
    private var active = false

    mutating func claim(_ id: UUID) -> Bool {
        guard !retired, owner == nil else { return false }
        owner = id
        return true
    }

    func owns(_ id: UUID) -> Bool { !retired && owner == id }

    // Only the matching successful answer/start action can arm system audio.
    mutating func arm(_ id: UUID) -> Bool {
        guard owns(id), !armed else { return false }
        armed = true
        return true
    }

    mutating func didActivate() -> UUID? {
        guard !retired, armed, !active, let owner else { return nil }
        active = true
        return owner
    }

    mutating func didDeactivate() -> UUID? {
        guard !retired, armed, active, let owner else { return nil }
        active = false
        return owner
    }

    // Retired providers are never reused. Even a queued callback which
    // arrives after invalidate cannot resurrect audio or claim a new owner.
    @discardableResult mutating func retire() -> Bool {
        guard !retired else { return false }
        retired = true; owner = nil; armed = false; active = false
        return true
    }
}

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
    private var audioFence = NativeCallProviderFence()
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
        guard let entry else { return false }
        return entry.session === session && audioFence.owns(entry.uuid)
    }

    private func owns(_ uuid: UUID, _ session: NativeVoiceDirectCallSession) -> Bool {
        entry?.uuid == uuid && entry?.session === session && audioFence.owns(uuid)
    }

    private func live(_ uuid: UUID, _ session: NativeVoiceDirectCallSession) -> Bool {
        owns(uuid,session) && session.hasLiveAuthorizationForCallKit
    }

    // Only the verified MAX caller identity goes in the call record. Never use
    // a token, SDP, raw VCP, or push data as a caller's handle.
    func reportIncoming(session: NativeVoiceDirectCallSession, callerName: String,
                        contactHandle: String) async throws -> UUID {
        guard entry == nil, session.bootstrap.role == .callee, session.canRing,
              session.permitsSystemPresentation(handle:contactHandle) else { throw NativeVoiceSessionError.unavailable }
        let uuid = UUID()
        guard bind(session:session, uuid:uuid) else { throw NativeVoiceSessionError.unavailable }
        guard live(uuid,session) else {
            unbind(uuid)
            throw NativeVoiceSessionError.unavailable
        }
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
            if owns(uuid,session) {
                // Report failed: do not leave a local fake ringing UI.
                entry?.session.onPhase = nil
                session.abort()
                phase = session.phase; onPhase?(phase)
                unbind(uuid)
            }
            throw error
        }
        guard live(uuid,session) else {
            // CallKit may finish reporting after the inbox was revoked.
            // Retire this exact provider, not a successor or a guessed UUID.
            // Even if explicit retirement happened while the OS report
            // was pending, end this exact late reported UUID.
            provider.reportCall(with:uuid, endedAt:Date(), reason:.failed)
            if owns(uuid,session) { session.abort(); unbind(uuid) }
            throw NativeVoiceSessionError.unavailable
        }
        if session.phase == .prepared {
            let duration = session.bootstrap.ringWindow()
            ringTimeout = Task { [weak self] in
                do { try await Task.sleep(for:duration) } catch { return }
                // Do not require remaining credential lifetime here: expiry
                // is precisely why this owned, still-prepared call must end.
                guard let self, self.owns(uuid,session), session.phase == .prepared else { return }
                session.expirePending()
            }
        }
        return uuid
    }

    // Caller has explicitly dialed and the authenticated service has returned
    // a valid outgoing bootstrap. Do not construct one from a guessed profile.
    func startOutgoing(session: NativeVoiceDirectCallSession, contactHandle: String) async throws -> UUID {
        // The current branch has no authenticated outgoing authorization
        // issuer, so arbitrary native/direct bootstrap objects cannot reach
        // this system call. The future verified issuer must explicitly
        // extend the presentation provenance policy.
        guard entry == nil, session.bootstrap.role == .caller,
              session.canAnswerOrStart, session.permitsSystemPresentation(handle:contactHandle)
        else { throw NativeVoiceSessionError.unavailable }
        let uuid = UUID()
        guard bind(session:session, uuid:uuid) else { throw NativeVoiceSessionError.unavailable }
        guard live(uuid,session) else { unbind(uuid); throw NativeVoiceSessionError.unavailable }
        let action = CXStartCallAction(call:uuid, handle:CXHandle(type:.generic,value:contactHandle))
        action.isVideo = false
        do {
            try await transact(action)
            guard live(uuid,session) else { throw NativeVoiceSessionError.unavailable }
            return uuid
        } catch {
            if owns(uuid,session) {
                // Keep ownership during the asynchronous cancellation. Only
                // this exact still-owned call can publish terminal state.
                entry?.endingBySystem = true
                await session.end(reason:.local)
                if owns(uuid,session) {
                    phase = session.phase; onPhase?(phase)
                    unbind(uuid)
                }
            }
            throw error
        }
    }

    // The in-app answer goes through the same actual CallKit transaction as
    // the lock-screen action. No UI-only transition can answer a call.
    func requestAnswer() async throws {
        guard let entry, entry.session.bootstrap.role == .callee,
              entry.session.phase == .prepared else { throw NativeVoiceSessionError.badState }
        guard entry.session.canAnswerOrStart else { throw NativeVoiceSessionError.unavailable }
        try await transact(CXAnswerCallAction(call:entry.uuid))
        guard live(entry.uuid,entry.session) else { throw NativeVoiceSessionError.unavailable }
    }

    // Use this for an in-app hangup button so the real system call state ends.
    func requestEnd() async throws {
        guard let entry else { throw NativeVoiceSessionError.badState }
        do { try await transact(CXEndCallAction(call:entry.uuid)) }
        catch {
            if owns(entry.uuid,entry.session) { await entry.session.end(reason:.local) }
            throw error
        }
    }

    func requestMute(_ muted: Bool) async throws {
        guard let entry, entry.session.phase == .active else { throw NativeVoiceSessionError.badState }
        try await transact(CXSetMutedCallAction(call:entry.uuid, muted:muted))
        guard live(entry.uuid,entry.session) else { throw NativeVoiceSessionError.unavailable }
    }

    func requestSpeaker(_ enabled: Bool) throws {
        guard let entry, entry.session.phase == .active else { throw NativeVoiceSessionError.badState }
        try entry.session.setSpeakerEnabled(enabled)
    }

    // Forward a verified, conversation-matched server terminal record even
    // before answer (e.g. the caller hung up / answered on another device).
    func remoteEnded(session:NativeVoiceDirectCallSession,conversationID:String) {
        guard let entry, owns(entry.uuid,session),
              session.bootstrap.conversationID == conversationID else { return }
        session.remoteEnded()
    }

    // End the exact system owner even if the session has already entered
    // a deferred terminal phase. Do not rely on a queued onPhase callback.
    func retire(session: NativeVoiceDirectCallSession) {
        if let item = entry, item.session === session, owns(item.uuid, session) {
            session.onPhase = nil
            session.abort()
            phase = session.phase
            provider.reportCall(with:item.uuid, endedAt:Date(), reason:.failed)
            unbind(item.uuid)
        } else if entry == nil {
            session.abort()
            if audioFence.retire() { provider.invalidate() }
        }
    }

    private func transact(_ action: CXAction) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            controller.request(CXTransaction(action:action)) { error in
                if error == nil { continuation.resume(returning: ()) }
                else { continuation.resume(throwing: NativeVoiceSessionError.unavailable) }
            }
        }
    }

    private func bind(session: NativeVoiceDirectCallSession, uuid: UUID) -> Bool {
        guard entry == nil, audioFence.claim(uuid) else { return false }
        entry = .init(uuid:uuid, session:session)
        session.onPhase = { [weak self] phase in self?.changed(uuid:uuid, phase:phase) }
        phase = .prepared; onPhase?(phase)
        return true
    }

    private func unbind(_ uuid: UUID) {
        guard entry?.uuid == uuid else { return }
        ringTimeout?.cancel(); ringTimeout = nil
        entry?.session.onPhase = nil
        entry = nil
        let pending = Array(actions.values)
        actions.removeAll()
        let retired = audioFence.retire()
        for action in pending { action.fail() }
        // One provider lifetime per owner until actual OS handover has been
        // validated. No future call may bind to this invalidated provider.
        if retired { provider.invalidate() }
    }

    private func changed(uuid: UUID, phase: NativeVoiceCallPhase) {
        guard let item = entry, owns(uuid,item.session) else { return }
        self.phase = phase; onPhase?(phase)
        guard owns(uuid,item.session) else { return }
        if phase == .active && live(uuid,item.session) && item.session.phase == .active &&
            item.session.bootstrap.role == .caller && !item.outgoingConnectedReported {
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
    @discardableResult private func complete(_ action: CXAction, success: Bool) -> Bool {
        guard actions.removeValue(forKey:action.uuid) != nil else { return false }
        guard success else { action.fail(); return false }
        if action is CXAnswerCallAction || action is CXStartCallAction {
            guard let callAction = action as? CXCallAction, let item = entry,
                  live(callAction.callUUID,item.session), item.session.microphoneAuthorized,
                  audioFence.arm(callAction.callUUID) else { action.fail(); return false }
        }
        action.fulfill()
        return true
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
            if !complete(action,success:true), owns(item.uuid,item.session) { item.session.abort() }
        } catch {
            complete(action,success:false)
            if owns(item.uuid,item.session) { item.session.abort() }
        }
    }

    private func start(_ action: CXStartCallAction) async {
        guard let item = entry, item.uuid == action.callUUID,
              item.session.bootstrap.role == .caller else { action.fail(); return }
        actions[action.uuid] = action
        do {
            try await item.session.begin()
            guard live(item.uuid,item.session) else { complete(action,success:false); return }
            provider.reportOutgoingCall(with:item.uuid, startedConnectingAt:Date())
            if !complete(action,success:true), owns(item.uuid,item.session) { item.session.abort() }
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
        if owns(item.uuid,item.session) {
            phase = item.session.phase; onPhase?(phase)
            complete(action,success:true)
            unbind(item.uuid)
        } else { complete(action,success:false) }
    }

    private func mute(_ action: CXSetMutedCallAction) async {
        guard let item = entry, item.uuid == action.callUUID else { action.fail(); return }
        actions[action.uuid] = action
        do {
            try await item.session.setMuted(action.isMuted)
            complete(action,success:live(item.uuid,item.session))
        } catch {
            complete(action,success:false)
        }
    }

    private func reset() {
        ringTimeout?.cancel(); ringTimeout = nil
        // CallKit owns already-reset actions.
        actions.removeAll()
        if let item = entry {
            item.session.onPhase = nil
            item.session.abort()
            phase = item.session.phase; onPhase?(phase)
            unbind(item.uuid)
        } else if audioFence.retire() { provider.invalidate() }
    }

    private func activated(_ session:AVAudioSession, from provider:CXProvider) {
        guard self.provider === provider, let item = entry, live(item.uuid,item.session),
              audioFence.didActivate() == item.uuid else { return }
        item.session.audioActivated(session)
    }

    private func deactivated(_ session:AVAudioSession, from provider:CXProvider) {
        guard self.provider === provider, let item = entry, owns(item.uuid,item.session),
              audioFence.didDeactivate() == item.uuid else { return }
        item.session.audioDeactivated(session)
    }
}

extension NativeVoiceCallKit: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        // The delegate queue was explicitly configured to .main. Do not hop
        // an unscoped OS callback to whatever call is current at a later time.
        MainActor.assumeIsolated {
            if self.provider === provider { self.reset() }
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor [weak self] in
            guard let self, self.provider === provider else { action.fail(); return }
            await self.accept(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor [weak self] in
            guard let self, self.provider === provider else { action.fail(); return }
            await self.start(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor [weak self] in
            guard let self, self.provider === provider else { action.fail(); return }
            await self.end(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor [weak self] in
            guard let self, self.provider === provider else { action.fail(); return }
            await self.mute(action)
        }
    }
    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        Task { @MainActor [weak self] in
            guard let self, self.provider === provider,
                  self.actions.removeValue(forKey:action.uuid) != nil else { return }
            // CallKit itself has timed out; do not fulfill stale actions.
            if let a = action as? CXCallAction, let item = self.entry, item.uuid == a.callUUID {
                item.session.abort()
                self.unbind(item.uuid)
            }
        }
    }
    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        // CXProvider's delegate queue is .main, and audio callbacks do not
        // contain a call UUID. Fence a single owned provider synchronously.
        MainActor.assumeIsolated { self.activated(audioSession,from:provider) }
    }
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { self.deactivated(audioSession,from:provider) }
    }
}
