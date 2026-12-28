import Foundation
import AVFoundation

enum NativeVoiceMediaEvent {
    case candidate(sdp: String, mid: String?, index: Int32)
    case connection(Bool)
    case failed
}

enum NativeVoiceOutputRoute: Equatable { case speaker, receiver, external }

// Optional real media capability. An injected/test/media driver without
// this protocol cannot advertise the speaker button.
@MainActor protocol NativeVoiceOutputRouting: AnyObject {
    var outputRoute: NativeVoiceOutputRoute? { get }
    func setSpeakerEnabled(_ enabled: Bool) throws
}

@MainActor protocol NativeVoiceEffectDriving: AnyObject {
    var appliedVoiceEffect: NativeVoiceEffect? { get }
    func requestVoiceEffect(_ effect: NativeVoiceEffect) -> Bool
}

@MainActor protocol NativeVoiceMediaDriving: AnyObject {
    var microphoneAuthorized: Bool { get }
    var onEvent: ((NativeVoiceMediaEvent) -> Void)? { get set }
    func prepareAudio() throws
    func configure(iceServers: [NativeVoiceIceServer], relayOnly: Bool) throws
    func createDescription(_ type: NativeVoiceSDPType) async throws -> String
    func setLocal(_ type: NativeVoiceSDPType, sdp: String) async throws
    func setRemote(_ type: NativeVoiceSDPType, sdp: String) async throws
    func addRemote(sdp: String, mid: String?, index: Int32?) async throws
    func setMuted(_ muted: Bool)
    func audioActivated(_ audio: AVAudioSession)
    func audioDeactivated(_ audio: AVAudioSession)
    func close()
}

// Called only from an explicit foreground microphone-permission action. A
// locked-screen answer must not attempt to open a permission prompt.
enum NativeVoiceMicrophonePermission {
    @MainActor static var granted: Bool {
        AVAudioSession.sharedInstance().recordPermission == .granted
    }

    @MainActor static func request() async -> Bool {
        if granted { return true }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { allowed in
                continuation.resume(returning: allowed)
            }
        }
    }
}

import WebRTC

// Real audio-only WebRTC adapter, pinned independently in the XcodeGen project.
// No network or microphone activation occurs until a call is explicitly started
// or answered. CallKit owns AVAudioSession activation and supplies the callback.
@MainActor final class NativeVoiceWebRTCMedia: NSObject, NativeVoiceMediaDriving {
    var onEvent: ((NativeVoiceMediaEvent) -> Void)?
    var microphoneAuthorized: Bool { NativeVoiceMicrophonePermission.granted }

    private var factory: RTCPeerConnectionFactory?
    private var voiceProcessor: ProMaxCallVoiceProcessor?
    private var peer: RTCPeerConnection?
    private var track: RTCAudioTrack?
    private var remoteSDP: String?
    private var prepared = false
    private var audioActive = false
    private var muted = false
    private struct AudioConfiguration: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions

        init(_ session: AVAudioSession) {
            category = session.category
            mode = session.mode
            options = session.categoryOptions
        }

        // Call only under RTCAudioSession's configuration lock.
        func apply(to audio: RTCAudioSession) throws {
            try audio.setCategory(category, mode: mode, options: options)
        }
    }

    private var previousManualAudio: Bool?
    private var previousAudioEnabled: Bool?
    private var previousAudioConfiguration: AudioConfiguration?
    private var configuredAudio: AudioConfiguration?
    private var audioSession: AVAudioSession?

    func prepareAudio() throws {
        guard !prepared else { return }
        guard microphoneAuthorized else { throw NativeVoiceSessionError.microphonePermission }
        let audio = RTCAudioSession.sharedInstance()
        previousManualAudio = audio.useManualAudio
        previousAudioEnabled = audio.isAudioEnabled
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        do {
            audio.lockForConfiguration()
            defer { audio.unlockForConfiguration() }
            let previous = AudioConfiguration(audio.session)
            do {
                // Use WebRTC's proxy under its lock, never raw AVAudioSession
                // setters. CallKit alone owns system audio activation.
                try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
                previousAudioConfiguration = previous
                configuredAudio = AudioConfiguration(audio.session)
                prepared = true
            } catch {
                // A failed configuration must leave the app's prior category
                // intact if the platform permits restoring it.
                if AudioConfiguration(audio.session) != previous {
                    try? previous.apply(to: audio)
                }
                throw error
            }
        } catch {
            // Restore flags only after releasing the session configuration lock;
            // WebRTC's audio-unit callbacks may themselves acquire that lock.
            if let previous = previousAudioEnabled { audio.isAudioEnabled = previous }
            if let previous = previousManualAudio { audio.useManualAudio = previous }
            previousManualAudio = nil; previousAudioEnabled = nil
            previousAudioConfiguration = nil; configuredAudio = nil
            throw NativeVoiceSessionError.unavailable
        }
    }

    private func restoreAudioConfigurationIfIdle(_ audio: RTCAudioSession) {
        guard let previous = previousAudioConfiguration, let installed = configuredAudio else { return }
        audio.lockForConfiguration()
        defer { audio.unlockForConfiguration() }
        // Do not change routing under an active system call or when another
        // app feature has changed category since this adapter prepared.
        guard !audio.isActive, AudioConfiguration(audio.session) == installed else { return }
        try? previous.apply(to: audio)
    }

    func configure(iceServers: [NativeVoiceIceServer], relayOnly: Bool) throws {
        guard prepared, microphoneAuthorized, peer == nil else { throw NativeVoiceSessionError.badState }
        if relayOnly {
            guard iceServers.contains(where: { entry in
                entry.urls.contains { $0.lowercased().hasPrefix("turn:") || $0.lowercased().hasPrefix("turns:") }
            }) else { throw NativeVoiceSessionError.unavailable }
        }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        if relayOnly { config.iceTransportPolicy = .relay }
        config.iceServers = iceServers.map { entry in
            RTCIceServer(urlStrings: entry.urls, username: entry.username, credential: entry.credential)
        }
        _ = RTCInitializeSSL()
        let processor = ProMaxCallVoiceProcessor()
        let factory = ProMaxVoiceFactory.make(processor: processor)
        self.voiceProcessor = processor
        self.factory = factory
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with:config, constraints:constraints, delegate:self) else {
            throw NativeVoiceSessionError.unavailable
        }
        peer = pc
        let source = factory.audioSource(with: constraints)
        let local = factory.audioTrack(with: source, trackId: UUID().uuidString.lowercased())
        // Add the send/receive audio transceiver with its sender track muted.
        // Only CallKit's activation plus user authorization permits recording.
        local.isEnabled = false
        guard pc.add(local, streamIds: [UUID().uuidString.lowercased()]) != nil else {
            pc.close(); peer = nil
            throw NativeVoiceSessionError.negotiation
        }
        track = local
        applyAudio()
    }

    func createDescription(_ type: NativeVoiceSDPType) async throws -> String {
        guard let pc = peer else { throw NativeVoiceSessionError.badState }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let result: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            let complete: (RTCSessionDescription?, Error?) -> Void = { sdp, error in
                if let sdp, error == nil { continuation.resume(returning: sdp) }
                else { continuation.resume(throwing: NativeVoiceSessionError.negotiation) }
            }
            switch type {
            case .offer: pc.offer(for: constraints, completionHandler: complete)
            case .answer: pc.answer(for: constraints, completionHandler: complete)
            }
        }
        guard peer === pc, !result.sdp.isEmpty else { throw NativeVoiceSessionError.disconnected }
        return result.sdp
    }

    func setLocal(_ type: NativeVoiceSDPType, sdp: String) async throws {
        guard let pc = peer else { throw NativeVoiceSessionError.badState }
        let desc = RTCSessionDescription(type: type == .offer ? .offer : .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(desc) { error in
                if error == nil { continuation.resume(returning: ()) }
                else { continuation.resume(throwing: NativeVoiceSessionError.negotiation) }
            }
        }
        guard peer === pc else { throw NativeVoiceSessionError.disconnected }
    }

    func setRemote(_ type: NativeVoiceSDPType, sdp: String) async throws {
        guard let pc = peer else { throw NativeVoiceSessionError.badState }
        let desc = RTCSessionDescription(type: type == .offer ? .offer : .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(desc) { error in
                if error == nil { continuation.resume(returning: ()) }
                else { continuation.resume(throwing: NativeVoiceSessionError.negotiation) }
            }
        }
        guard peer === pc else { throw NativeVoiceSessionError.disconnected }
        remoteSDP = sdp
    }

    // WebRTC's ObjC candidate initializer needs an m-line index. Derive it from
    // the negotiated description when the authenticated packet gives only mid.
    private func lineIndex(mid: String, in sdp: String) -> Int32? {
        var index: Int32 = -1
        for line in sdp.components(separatedBy: .newlines) {
            if line.hasPrefix("m=") { index += 1 }
            if line == "a=mid:\(mid)", index >= 0 { return index }
        }
        return nil
    }

    func addRemote(sdp: String, mid: String?, index: Int32?) async throws {
        guard let pc = peer, let remoteSDP else { throw NativeVoiceSessionError.badState }
        let mapped = mid.flatMap { lineIndex(mid: $0, in: remoteSDP) }
        if let index, let mapped, index != mapped { throw NativeVoiceSessionError.malformed }
        guard let line = index ?? mapped, line >= 0 else { throw NativeVoiceSessionError.malformed }
        let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: line, sdpMid: mid)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pc.add(candidate) { error in
                if error == nil { continuation.resume(returning: ()) }
                else { continuation.resume(throwing: NativeVoiceSessionError.negotiation) }
            }
        }
        guard peer === pc else { throw NativeVoiceSessionError.disconnected }
    }

    func setMuted(_ muted: Bool) { self.muted = muted; applyAudio() }

    var outputRoute: NativeVoiceOutputRoute? {
        guard prepared, audioActive else { return nil }
        let outputs = RTCAudioSession.sharedInstance().session.currentRoute.outputs
        guard !outputs.isEmpty else { return nil }
        if outputs.allSatisfy({ $0.portType == .builtInSpeaker }) { return .speaker }
        if outputs.allSatisfy({ $0.portType == .builtInReceiver }) { return .receiver }
        return .external
    }

    // Explicit user action only; do not steal the route from wireless or wired
    // audio, modify the route during negotiation, or activate the OS session.
    func setSpeakerEnabled(_ enabled: Bool) throws {
        let audio = RTCAudioSession.sharedInstance()
        audio.lockForConfiguration()
        defer { audio.unlockForConfiguration() }
        guard prepared, audioActive, let route = outputRoute, route != .external else {
            throw NativeVoiceSessionError.badState
        }
        try audio.overrideOutputAudioPort(enabled ? .speaker : .none)
    }

    func audioActivated(_ audioSession: AVAudioSession) {
        guard prepared, !audioActive else { return }
        self.audioSession = audioSession
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        audioActive = true
        applyAudio()
    }

    func audioDeactivated(_ audioSession: AVAudioSession) {
        guard prepared, audioActive else { return }
        audioActive = false
        applyAudio()
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
        self.audioSession = nil
    }

    private func applyAudio() {
        guard prepared else { return }
        // Permission might have been revoked in Settings after preparation.
        let allowed = audioActive && microphoneAuthorized
        track?.isEnabled = allowed && !muted
        RTCAudioSession.sharedInstance().isAudioEnabled = allowed
    }

    var appliedVoiceEffect: NativeVoiceEffect? {
        guard prepared, audioActive, microphoneAuthorized, !muted, track?.isEnabled == true,
              let voiceProcessor else { return nil }
        return NativeVoiceEffect(rawValue: voiceProcessor.appliedMode)
    }

    func requestVoiceEffect(_ effect: NativeVoiceEffect) -> Bool {
        guard appliedVoiceEffect != nil else { return false }
        return voiceProcessor?.requestMode(effect.rawValue) == true
    }

    func close() {
        track?.isEnabled = false
        voiceProcessor?.retire()
        track = nil
        let pc = peer; peer = nil
        pc?.delegate = nil
        pc?.close()
        factory = nil
        voiceProcessor = nil
        remoteSDP = nil
        if prepared {
            let audio = RTCAudioSession.sharedInstance()
            let systemAudioWasActive = audioActive
            audio.isAudioEnabled = false
            if audioActive, let audioSession {
                // Balance this adapter's WebRTC activation bookkeeping; do
                // not call AVAudioSession.setActive or override a system route.
                audio.audioSessionDidDeactivate(audioSession)
            }
            if !systemAudioWasActive { restoreAudioConfigurationIfIdle(audio) }
            // No peer or track remains; restore any previous app audio policy.
            if let old = previousAudioEnabled { audio.isAudioEnabled = old }
            if let old = previousManualAudio { audio.useManualAudio = old }
        }
        previousAudioEnabled = nil; previousManualAudio = nil
        previousAudioConfiguration = nil; configuredAudio = nil
        audioSession = nil; audioActive = false; prepared = false; muted = false
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection,
                                   didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection,
                                   didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection,
                                   didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection,
                                   didGenerate candidate: RTCIceCandidate) {
        let event = NativeVoiceMediaEvent.candidate(sdp:candidate.sdp, mid:candidate.sdpMid,
                                                     index:candidate.sdpMLineIndex)
        Task { @MainActor [weak self] in
            guard let self, self.peer === peerConnection else { return }
            self.onEvent?(event)
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection,
                                   didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, self.peer === peerConnection else { return }
            switch newState {
            case .connected: self.onEvent?(.connection(true))
            case .failed, .closed: self.onEvent?(.failed)
            default: self.onEvent?(.connection(false))
            }
        }
    }
}

extension NativeVoiceWebRTCMedia: RTCPeerConnectionDelegate, NativeVoiceOutputRouting, NativeVoiceEffectDriving {}
