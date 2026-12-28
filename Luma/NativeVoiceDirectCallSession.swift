import Foundation
import AVFoundation

enum NativeVoiceCallRole: Equatable { case caller, callee }

enum NativeVoiceCallEndReason: Equatable {
    case local, remote, unanswered, failed, unsupported
}

enum NativeVoiceCallPhase: Equatable {
    case prepared
    case connecting
    case ringing
    case active
    case ending
    case ended(NativeVoiceCallEndReason)
}

// Only a real server response/incoming vcp may supply a bootstrap. The client
// profile must be selected by the authenticated app transport (do not guess
// Android capabilities). The caller's exact WSS origin must be approved.
// Main-actor confined in production: owned by the authenticated inbox and
// consumed by exactly one direct session. It carries no credentials. Copies
// of a bootstrap share this irreversible authorization, not a new grant.
final class NativeVoiceAuthorizationLease {
    enum Origin {
        // Portable fixtures and as-yet unbound callers can exercise the
        // injected media/signaling driver, but cannot present a system call.
        case unbound
        case authenticatedIncoming(MaxCallInbox.IncomingAuthorization)
    }

    private let origin: Origin
    private let deadline: ContinuousClock.Instant?
    private var attached = false
    private var onRevoke: (() -> Void)?
    private(set) var valid = true

    init(deadline: ContinuousClock.Instant? = nil, origin: Origin = .unbound) {
        self.deadline = deadline
        self.origin = origin
    }

    // The verified authenticated inbox is the only system-presentation
    // issuer today. No verified outbound response/profile hook exists yet.
    // The handle is the exact MAX caller ID, not a guessed phone or WS2 ID.
    func permitsSystemPresentation(role:NativeVoiceCallRole,conversation:String,handle:String) -> Bool {
        guard valid, role == .callee,
              case let .authenticatedIncoming(proof) = origin,
              proof.connection.account > 0, proof.caller > 0,
              proof.caller != proof.connection.account,
              proof.conversation == conversation, handle == String(proof.caller) else { return false }
        return true
    }

    func mayOpen(at instant: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard valid else { return false }
        return deadline.map { instant < $0 } ?? true
    }

    func remainingStartWindow(at instant:ContinuousClock.Instant = ContinuousClock().now) -> Duration {
        guard valid else { return .zero }
        return deadline.map { max(.zero,instant.duration(to:$0)) } ?? .seconds(60)
    }

    // The first owner wins. Ending or releasing it never grants ownership to
    // a second session constructed from a stale copy of the bootstrap.
    func attach(_ onRevoke: @escaping () -> Void) -> Bool {
        guard !attached, mayOpen() else { return false }
        attached = true
        self.onRevoke = onRevoke
        return true
    }

    // Revoke before invoking any callback; shutdown can never reuse it.
    func revoke() {
        guard valid else { return }
        valid = false
        let callback = onRevoke
        onRevoke = nil
        callback?()
    }

    // Called only by the attached session as it ends. Clear the observer
    // without re-entering the same shutdown; no future attach is possible.
    fileprivate func retire() {
        valid = false
        onRevoke = nil
    }
}

struct NativeVoiceDirectBootstrap: CustomDebugStringConvertible {
    let conversationID: String
    let role: NativeVoiceCallRole
    let callsUserID: Int64
    let endpoint: URL
    let allowedOrigins: Set<NativeVoiceTLSOrigin>
    let capabilities: String
    let inviteICE: [NativeVoiceIceServer]
    let expiresAt: Int64?
    let relayOnly: Bool
    let authorization: NativeVoiceAuthorizationLease

    var debugDescription: String { "NativeVoiceDirectBootstrap(<redacted>)" }

    static func incoming(_ invite: NativeVoiceInvite, conversationID: String,
                         profile: NativeVoiceClientInfo, allowedOrigins: Set<NativeVoiceTLSOrigin>,
                         relayOnly: Bool, authorization: NativeVoiceAuthorizationLease, now: Date = Date()) throws -> Self {
        guard authorization.mayOpen(), !invite.isVideo, let id = invite.callsUserID, id > 0 else {
            throw NativeVoiceSessionError.unavailable
        }
        let url = try invite.wsURL(conversationID: conversationID, client: profile,
                                   allowedOrigins: allowedOrigins, now: now)
        return .init(conversationID: conversationID, role: .callee, callsUserID: id,
                     endpoint: url, allowedOrigins: allowedOrigins, capabilities: profile.capabilities,
                     inviteICE: invite.iceServers, expiresAt: invite.expiresAt, relayOnly: relayOnly,
                     authorization:authorization)
    }

    static func outgoing(_ response: NativeVoiceOutgoing, profile: NativeVoiceClientInfo,
                         allowedOrigins: Set<NativeVoiceTLSOrigin>, relayOnly: Bool,
                         authorization: NativeVoiceAuthorizationLease) throws -> Self {
        guard authorization.mayOpen() else { throw NativeVoiceSessionError.unavailable }
        let url = try response.wsURL(client: profile, allowedOrigins: allowedOrigins)
        return .init(conversationID: response.conversationID, role: .caller,
                     callsUserID: response.callsUserID, endpoint: url, allowedOrigins: allowedOrigins,
                     capabilities: profile.capabilities, inviteICE: [], expiresAt: nil, relayOnly: relayOnly, authorization:authorization)
    }

    func ringWindow(now:Date = Date(),instant:ContinuousClock.Instant = ContinuousClock().now) -> Duration {
        let seconds = expiresAt.map { min(60,max(0,Double($0)-now.timeIntervalSince1970-5)) } ?? 60
        return min(.seconds(seconds),authorization.remainingStartWindow(at:instant))
    }

    func valid(now: Date = Date()) -> Bool {
        guard authorization.mayOpen(), !conversationID.isEmpty, callsUserID > 0, !capabilities.isEmpty,
              let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "wss", parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = parts.host, (1...65535).contains(parts.port ?? 443),
              allowedOrigins.contains(.init(host: host, port: parts.port ?? 443)) else { return false }
        if let expiresAt { return Double(expiresAt) > now.timeIntervalSince1970 + 5 }
        return true
    }
}

// A superseded or duplicate network acknowledgement cannot undo a later
// microphone mute. Muting takes effect locally before any async server reply.
struct NativeVoiceMuteIntent {
    private(set) var muted = false
    private var latest: UUID?

    mutating func begin(_ value: Bool) -> UUID {
        let token = UUID()
        latest = token
        if value { muted = true }
        return token
    }

    mutating func acknowledge(_ token: UUID, value: Bool) -> Bool {
        guard latest == token else { return false }
        latest = nil
        muted = value
        return true
    }

    mutating func invalidate() {
        latest = nil
        muted = true
    }
}

// Direct, audio-only WS2 + WebRTC session. SFU/group/video/ICE restart and
// server-profile validation are separate work. Never label an unconnected
// socket or accept-call receipt as active. Tests use injected fake drivers.
@MainActor final class NativeVoiceDirectCallSession {
    let bootstrap: NativeVoiceDirectBootstrap
    private(set) var phase: NativeVoiceCallPhase = .prepared
    private var muteIntent = NativeVoiceMuteIntent()
    var muted: Bool { muteIntent.muted }
    private(set) var elapsed = NativeVoiceElapsedClock()
    var onPhase: ((NativeVoiceCallPhase) -> Void)?
    var onControlsChanged: (() -> Void)?
    var microphoneAuthorized: Bool { media.microphoneAuthorized }

    private let signal: NativeVoiceSignalDriving
    private let media: NativeVoiceMediaDriving
    private var ownsAuthorization = false
    private var selfAccepted = false
    private var remoteAccepted = false
    private var mediaConnected = false
    private var audioActive = false
    private var peer: NativeVoicePeer?
    private var remoteDescription: NativeVoiceTransmission?
    private var localSDP: String?
    private var localDescriptionSent = false
    private var localDescriptionStarted = false
    private var pendingRemote: [(String,String?,Int32?)] = []
    private var pendingEarly: [NativeVoiceTransmission] = []
    private var pendingLocal: [(String,String,Int64)] = []
    private var signalQueue: [NativeVoiceSignalFrame] = []
    private var signalWorker: Task<Void, Never>?
    private var localWorker: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var lostMediaDeadline: Task<Void, Never>?
    private var acceptInFlight = false

    init(bootstrap: NativeVoiceDirectBootstrap, signal: NativeVoiceSignalDriving,
         media: NativeVoiceMediaDriving) {
        self.bootstrap = bootstrap; self.signal = signal; self.media = media
        ownsAuthorization = bootstrap.authorization.attach { [weak self] in
            // Synchronously close media and transport on the owner's actor.
            // Defer phase observers to avoid reentering the mutable inbox that
            // revoked this lease.
            self?.finish(.failed, deferNotification:true)
        }
        if !ownsAuthorization { phase = .ended(.failed) }
    }

    private var authorized: Bool { ownsAuthorization && bootstrap.authorization.valid }

    // CallKit may activate audio only after the answer action is fulfilled.
    // Never use audioActive as a prerequisite to fulfill that action.
    var negotiationReady: Bool { running && selfAccepted && remoteAccepted && mediaConnected }

    // Reporting a genuine incoming call to CallKit does not use a mic.
    // Permission is checked separately at the actual answer/start action.
    var canRing: Bool {
        bootstrap.role == .callee && authorized && phase == .prepared && bootstrap.valid()
    }
    var canAnswerOrStart: Bool {
        authorized && phase == .prepared && bootstrap.valid() && media.microphoneAuthorized
    }

    // Use this for async system-transaction completion. Once a real session
    // has started, invitation expiry alone does not cut off active media.
    var hasLiveAuthorizationForCallKit: Bool {
        guard authorized else { return false }
        switch phase {
        case .prepared: return bootstrap.valid()
        case .connecting,.ringing,.active: return true
        case .ending,.ended: return false
        }
    }

    func permitsSystemPresentation(handle:String) -> Bool {
        hasLiveAuthorizationForCallKit &&
            bootstrap.authorization.permitsSystemPresentation(role:bootstrap.role,
                conversation:bootstrap.conversationID,handle:handle)
    }
    private var running: Bool {
        guard authorized else { return false }
        switch phase {
        case .connecting, .ringing, .active: return true
        default: return false
        }
    }

    private func adopt(_ value: NativeVoiceCallPhase, deferNotification: Bool = false) {
        guard phase != value else { return }
        // Only .active means real negotiated media and CallKit audio.
        elapsed.setConnected(value == .active, at: ContinuousClock().now)
        phase = value
        if deferNotification {
            // CallKit still receives the terminal phase on the main actor,
            // but no observer can reopen a socket during inbox revocation.
            Task { @MainActor [weak self] in
                guard let self, self.phase == value else { return }
                self.onPhase?(value)
            }
        } else { onPhase?(value) }
    }

    var appliedVoiceEffect: NativeVoiceEffect? {
        guard authorized, phase == .active else { return nil }
        return (media as? NativeVoiceEffectDriving)?.appliedVoiceEffect
    }

    func requestVoiceEffect(_ effect: NativeVoiceEffect) -> Bool {
        guard authorized, phase == .active else { return false }
        return (media as? NativeVoiceEffectDriving)?.requestVoiceEffect(effect) == true
    }

    var outputRoute: NativeVoiceOutputRoute? {
        guard phase == .active else { return nil }
        return (media as? NativeVoiceOutputRouting)?.outputRoute
    }

    func setSpeakerEnabled(_ enabled: Bool) throws {
        guard authorized, phase == .active, let routing = media as? NativeVoiceOutputRouting else {
            throw NativeVoiceSessionError.badState
        }
        try routing.setSpeakerEnabled(enabled)
        onControlsChanged?()
    }

    // Only a CallKit start/answer action (or explicit equivalent consent) calls
    // this. Incoming invitations do not enter this before the user answers.
    func begin() async throws {
        guard authorized, phase == .prepared, bootstrap.valid() else { throw NativeVoiceSessionError.badState }
        guard media.microphoneAuthorized else { throw NativeVoiceSessionError.microphonePermission }
        do {
            try media.prepareAudio()
            guard authorized, phase == .prepared, bootstrap.valid() else { throw NativeVoiceSessionError.disconnected }
            attach()
            try signal.open(url: bootstrap.endpoint, allowedOrigins: bootstrap.allowedOrigins)
            guard authorized, phase == .prepared else { throw NativeVoiceSessionError.disconnected }
            adopt(.connecting)
            guard running else { throw NativeVoiceSessionError.disconnected }
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.running, self.phase != .active else { return }
                await self.end(reason: .unanswered)
            }
            // Legacy callee explicitly accepts after starting ws2; caller sends
            // accept once connection + SDP offer are ready.
            if bootstrap.role == .callee { try await acceptLocal() }
        } catch {
            finish(.failed)
            throw error
        }
    }

    private func attach() {
        signal.onFrame = { [weak self] frame in self?.queue(frame) }
        signal.onDisconnect = { [weak self] in
            guard let self, self.running else { return }
            self.finish(.failed)
        }
        media.onEvent = { [weak self] event in self?.mediaEvent(event) }
    }

    private func acceptLocal() async throws {
        if selfAccepted || acceptInFlight { return }
        guard running else { throw NativeVoiceSessionError.badState }
        acceptInFlight = true
        defer { acceptInFlight = false }
        _ = try await signal.send(.accept(audio: !muted))
        guard running else { throw NativeVoiceSessionError.disconnected }
        selfAccepted = true
        if bootstrap.role == .callee { remoteAccepted = true }
        updateActive()
    }

    private func queue(_ frame: NativeVoiceSignalFrame) {
        guard running else { return }
        guard signalQueue.count < 128 else { finish(.failed); return }
        signalQueue.append(frame)
        guard signalWorker == nil else { return }
        signalWorker = Task { [weak self] in
            guard let self else { return }
            defer { self.signalWorker = nil }
            while self.running, !self.signalQueue.isEmpty {
                let frame = self.signalQueue.removeFirst()
                do { try await self.process(frame) }
                catch {
                    if self.running {
                        await self.end(reason: error as? NativeVoiceSessionError == .unsupportedTopology
                                       ? .unsupported : .failed)
                    }
                    break
                }
            }
        }
    }

    private func process(_ frame: NativeVoiceSignalFrame) async throws {
        guard running else { return }
        switch frame {
        case .serverError: throw NativeVoiceSessionError.rejected
        case .notification(let name, let payload):
            switch name {
            case "connection":
                guard let connection = NativeVoiceWire.connection(payload),
                      let other = connection.singleDirectPeer(ownID: bootstrap.callsUserID) else {
                    throw NativeVoiceSessionError.unsupportedTopology
                }
                if let peer {
                    guard peer == other else { throw NativeVoiceSessionError.unsupportedTopology }
                    return
                }
                peer = other
                try media.configure(iceServers: connection.iceServers ?? bootstrap.inviteICE,
                                    relayOnly: bootstrap.relayOnly)
                guard running else { return }
                if bootstrap.role == .caller {
                    adopt(.ringing)
                    try await makeAndSend(.offer)
                    try await acceptLocal()
                }
                let early = pendingEarly; pendingEarly.removeAll()
                for item in early where running { try await receive(item) }
            case "transmitted-data":
                guard let item = NativeVoiceWire.transmitted(payload) else { throw NativeVoiceSessionError.malformed }
                if peer == nil {
                    guard pendingEarly.count < 128 else { throw NativeVoiceSessionError.limit }
                    pendingEarly.append(item)
                } else { try await receive(item) }
            case "accepted-call":
                remoteAccepted = true; updateActive()
            case "closed-conversation": finish(.remote)
            case "hungup":
                let participant = (payload["participant"] as? Fields)?["id"]
                if let who = NativeVoiceWire.integer(payload["participantId"] ?? participant),
                   who == bootstrap.callsUserID || who == peer?.id { finish(.remote) }
            case "topology-changed":
                guard let value = payload["topology"] as? String,
                      value == "DIRECT" || value == "P2P" else { throw NativeVoiceSessionError.unsupportedTopology }
            default: break
            }
        default: break
        }
    }

    private func makeAndSend(_ type: NativeVoiceSDPType) async throws {
        guard running, let peer, !localDescriptionStarted else { throw NativeVoiceSessionError.badState }
        localDescriptionStarted = true
        let sdp = try await media.createDescription(type)
        guard running, !sdp.isEmpty else { throw NativeVoiceSessionError.disconnected }
        localSDP = sdp
        try await media.setLocal(type, sdp:sdp)
        guard running else { throw NativeVoiceSessionError.disconnected }
        _ = try await signal.send(.description(peer: peer, type:type, sdp:sdp, capabilities:bootstrap.capabilities))
        guard running else { throw NativeVoiceSessionError.disconnected }
        localDescriptionSent = true
        flushLocal()
    }

    private func receive(_ item: NativeVoiceTransmission) async throws {
        guard running else { return }
        switch item {
        case .description(let type, let sdp):
            if let remoteDescription {
                // Initial offer/answer only. Ignore exact replay, never apply a
                // different description as if it were the same negotiation.
                guard remoteDescription == item else { throw NativeVoiceSessionError.negotiation }
                return
            }
            guard (bootstrap.role == .caller && type == .answer && localDescriptionSent) ||
                  (bootstrap.role == .callee && type == .offer) else { throw NativeVoiceSessionError.negotiation }
            try await media.setRemote(type, sdp:sdp)
            guard running else { return }
            remoteDescription = item
            let queued = pendingRemote; pendingRemote.removeAll()
            for candidate in queued where running {
                try await media.addRemote(sdp:candidate.0, mid:candidate.1, index:candidate.2)
            }
            if bootstrap.role == .callee && running { try await makeAndSend(.answer) }
        case .candidate(let line, let mid, let index):
            let converted: Int32?
            if let index {
                guard let value = Int32(exactly:index), value >= 0 else { throw NativeVoiceSessionError.malformed }
                converted = value
            } else { converted = nil }
            if remoteDescription == nil {
                guard pendingRemote.count < 128 else { throw NativeVoiceSessionError.limit }
                pendingRemote.append((line,mid,converted))
            } else {
                try await media.addRemote(sdp:line, mid:mid, index:converted)
            }
        }
    }

    private func mediaEvent(_ event: NativeVoiceMediaEvent) {
        guard running else { return }
        switch event {
        case .candidate(let sdp, let mid, let index):
            let actualMID = mid ?? localSDP.flatMap { self.mid(for:index, sdp:$0) }
            guard !sdp.isEmpty, let mid = actualMID, !mid.isEmpty, index >= 0, pendingLocal.count < 128 else {
                finish(.failed); return
            }
            pendingLocal.append((sdp,mid,Int64(index)))
            flushLocal()
        case .connection(let connected):
            mediaConnected = connected
            if !connected && phase == .active {
                adopt(.connecting)
                lostMediaDeadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    guard let self, self.running, !self.mediaConnected else { return }
                    await self.end(reason: .failed)
                }
            }
            if connected { lostMediaDeadline?.cancel(); lostMediaDeadline = nil }
            updateActive()
        case .failed:
            Task { [weak self] in await self?.end(reason: .failed) }
        }
    }

    private func mid(for index: Int32, sdp: String) -> String? {
        var section: Int32 = -1
        for line in sdp.components(separatedBy:.newlines) {
            if line.hasPrefix("m=") { section += 1 }
            if section == index && line.hasPrefix("a=mid:") {
                return String(line.dropFirst("a=mid:".count))
            }
        }
        return nil
    }

    private func flushLocal() {
        guard running, localDescriptionSent, peer != nil, localWorker == nil else { return }
        localWorker = Task { [weak self] in
            guard let self else { return }
            defer { self.localWorker = nil }
            while self.running, let peer = self.peer, !self.pendingLocal.isEmpty {
                let candidate = self.pendingLocal.removeFirst()
                do {
                    _ = try await self.signal.send(.candidate(peer:peer, line:candidate.0,
                                                               mid:candidate.1, index:candidate.2))
                } catch {
                    if self.running { await self.end(reason:.failed) }
                    return
                }
            }
        }
    }

    func audioActivated(_ audio: AVAudioSession) {
        guard running, !audioActive else { return }
        audioActive = true; media.audioActivated(audio); updateActive()
    }
    func audioDeactivated(_ audio: AVAudioSession) {
        guard running, audioActive else { return }
        audioActive = false; media.audioDeactivated(audio)
        if phase == .active { adopt(.connecting) }
    }

    private func updateActive() {
        guard running, selfAccepted, remoteAccepted, mediaConnected, audioActive else { return }
        deadline?.cancel(); deadline = nil
        adopt(.active)
    }

    func setMuted(_ value: Bool) async throws {
        guard running, selfAccepted else { throw NativeVoiceSessionError.badState }
        // Mute the real sender before network acknowledgement. A failed
        // unmute request can never turn the microphone back on accidentally.
        let token = muteIntent.begin(value)
        if value {
            media.setMuted(true)
            onControlsChanged?()
        }
        guard running else { throw NativeVoiceSessionError.disconnected }
        _ = try await signal.send(.changeMedia(audio: !value))
        guard running else { throw NativeVoiceSessionError.disconnected }
        guard muteIntent.acknowledge(token, value: value) else { throw NativeVoiceSessionError.badState }
        media.setMuted(muted)
        onControlsChanged?()
    }

    // Rejecting a pending incoming call must use ws2 hangup REJECTED but
    // never configure the media engine or request microphone permission.
    func declinePending() async throws {
        guard authorized, bootstrap.role == .callee, phase == .prepared, bootstrap.valid() else {
            throw NativeVoiceSessionError.badState
        }
        adopt(.ending)
        do {
            guard authorized, phase == .ending, bootstrap.valid() else { throw NativeVoiceSessionError.disconnected }
            try signal.open(url:bootstrap.endpoint, allowedOrigins:bootstrap.allowedOrigins)
            guard authorized, phase == .ending else { throw NativeVoiceSessionError.disconnected }
            _ = try await signal.send(.hangup(reason:"REJECTED"))
            guard authorized, phase == .ending else { throw NativeVoiceSessionError.disconnected }
            finish(.local)
        } catch {
            finish(.failed); throw error
        }
    }

    func end(reason: NativeVoiceCallEndReason = .local) async {
        guard authorized else { return }
        if phase == .prepared && bootstrap.role == .callee {
            do { try await declinePending() } catch { finish(.failed) }
            return
        }
        guard running || phase == .prepared else { return }
        let wasConnected = selfAccepted && remoteAccepted && mediaConnected
        muteIntent.invalidate()
        adopt(.ending)
        // Stop sending audio immediately; never wait for the remote acknowledgement.
        guard authorized, phase == .ending else { return }
        media.close()
        let hangup = wasConnected ? "HUNGUP" :
            (bootstrap.role == .caller ? "CANCELED" : (selfAccepted ? "HUNGUP" : "REJECTED"))
        do {
            // A user-triggered outbound bootstrap may exist even if CallKit
            // refused its start transaction. Signal cancellation if still valid.
            guard authorized, phase == .ending else { return }
            if !signal.isOpen && bootstrap.valid() {
                try signal.open(url:bootstrap.endpoint, allowedOrigins:bootstrap.allowedOrigins)
            }
            guard authorized, phase == .ending else { return }
            if signal.isOpen { _ = try await signal.send(.hangup(reason:hangup)) }
        } catch {
            if reason == .local { finish(.failed); return }
        }
        if authorized && phase == .ending { finish(reason) }
    }

    func abort() { finish(.failed) }
    func remoteEnded() { finish(.remote) }
    func expirePending() {
        guard phase == .prepared else { return }
        finish(.unanswered)
    }

    private func finish(_ reason: NativeVoiceCallEndReason, deferNotification: Bool = false) {
        if case .ended = phase { return }
        if ownsAuthorization { bootstrap.authorization.retire() }
        muteIntent.invalidate()
        deadline?.cancel(); deadline = nil
        lostMediaDeadline?.cancel(); lostMediaDeadline = nil
        signalWorker?.cancel(); signalWorker = nil
        localWorker?.cancel(); localWorker = nil
        signal.onFrame = nil; signal.onDisconnect = nil; media.onEvent = nil
        signal.close(); media.close()
        pendingEarly.removeAll(); pendingRemote.removeAll(); pendingLocal.removeAll(); signalQueue.removeAll()
        adopt(.ended(reason),deferNotification:deferNotification)
    }
}
