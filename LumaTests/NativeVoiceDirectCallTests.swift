import AVFoundation
import Foundation
import XCTest
@testable import ProMax

// No real WebSocket, microphone, system call, account, or AVAudioSession
// activation. Fixtures verify ordering and fail-closed state transitions.
@MainActor private final class FakeVoiceSignal: NativeVoiceSignalDriving {
    var onFrame: ((NativeVoiceSignalFrame) -> Void)?
    var onDisconnect: (() -> Void)?
    var isOpen = false
    var commands: [NativeVoiceCommand] = []
    var rejectCommand: String?

    func open(url: URL, allowedOrigins: Set<NativeVoiceTLSOrigin>) throws { isOpen = true }
    func send(_ command: NativeVoiceCommand) async throws -> Fields {
        guard isOpen else { throw NativeVoiceSessionError.disconnected }
        commands.append(command)
        if command.name == rejectCommand { throw NativeVoiceSessionError.rejected }
        return [:]
    }
    func close() { isOpen = false }
    func event(_ name: String, _ payload: Fields = [:]) {
        var p = payload
        p["notification"] = name
        onFrame?(.notification(name: name, payload: p))
    }
    func connection(_ topology: String = "DIRECT") {
        event("connection", ["conversation": [
            "topology": topology, "participants": [["id": 42], ["id": 77]] as [Fields]
        ] as Fields])
    }
    func description(_ type: NativeVoiceSDPType) {
        event("transmitted-data", ["data": ["sdp": [
            "type": type.rawValue, "sdp": "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n"
        ]] as Fields])
    }
    func candidate() {
        event("transmitted-data", ["data": ["candidate": [
            "candidate": "fixture-candidate", "sdpMid": "0", "sdpMLineIndex": 0
        ] as Fields] as Fields])
    }
}

@MainActor private final class FakeVoiceMedia: NativeVoiceMediaDriving {
    var microphoneAuthorized = true
    var onEvent: ((NativeVoiceMediaEvent) -> Void)?
    var steps: [String] = []
    var muted = false
    func prepareAudio() throws { steps.append("prepare") }
    func configure(iceServers: [NativeVoiceIceServer], relayOnly: Bool) throws { steps.append("configure") }
    func createDescription(_ type: NativeVoiceSDPType) async throws -> String {
        steps.append("create-\(type.rawValue)")
        return "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n"
    }
    func setLocal(_ type: NativeVoiceSDPType, sdp: String) async throws { steps.append("local-\(type.rawValue)") }
    func setRemote(_ type: NativeVoiceSDPType, sdp: String) async throws { steps.append("remote-\(type.rawValue)") }
    func addRemote(sdp: String, mid: String?, index: Int32?) async throws { steps.append("candidate") }
    func setMuted(_ muted: Bool) { self.muted = muted; steps.append(muted ? "mute" : "unmute") }
    func audioActivated(_ audio: AVAudioSession) { steps.append("audio-activated") }
    func audioDeactivated(_ audio: AVAudioSession) { steps.append("audio-deactivated") }
    func close() { steps.append("close") }
}

final class NativeVoiceDirectCallTests: XCTestCase {
    @MainActor private func make(_ role: NativeVoiceCallRole, expiry: Int64? = nil,
                                 endpoint: String = "wss://calls.example.invalid/ws2")
        -> (NativeVoiceDirectCallSession, FakeVoiceSignal, FakeVoiceMedia) {
        let signal = FakeVoiceSignal()
        let media = FakeVoiceMedia()
        let bootstrap = NativeVoiceDirectBootstrap(
            conversationID: "fixture", role: role, callsUserID: 42, endpoint: URL(string: endpoint)!,
            allowedOrigins: [.init(host: "calls.example.invalid")], capabilities: "fixture",
            inviteICE: [], expiresAt: expiry, relayOnly: false)
        return (.init(bootstrap: bootstrap, signal: signal, media: media), signal, media)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath,
                                      line: UInt = #line) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "Timed out waiting for fixture state", file: file, line: line)
    }

    @MainActor func testAnswerQueuingAndAudioActivationRequireRealState() async throws {
        let (call, signal, media) = make(.callee)
        defer { call.abort() }
        XCTAssertTrue(call.canPresent)
        XCTAssertTrue(media.steps.isEmpty)
        try await call.begin()
        XCTAssertEqual(call.phase, .connecting)
        XCTAssertEqual(signal.commands.map(\.name), ["accept-call"])

        // Candidate precedes even the connection notification.
        signal.candidate()
        signal.connection()
        signal.description(.offer)
        await waitUntil { signal.commands.map(\.name).contains("transmit-data") }
        XCTAssertEqual(media.steps, ["prepare", "configure", "remote-offer", "candidate", "create-answer", "local-answer"])
        XCTAssertEqual(call.phase, .connecting)
        media.onEvent?(.connection(true))
        XCTAssertTrue(call.negotiationReady)
        XCTAssertEqual(call.phase, .connecting, "Server acceptance and network state are not audible media")
        // Pass a session object to the fake, which does not activate hardware.
        call.audioActivated(AVAudioSession.sharedInstance())
        XCTAssertEqual(call.phase, .active)
        try await call.setMuted(true)
        XCTAssertTrue(media.muted)
        XCTAssertEqual(signal.commands.last?.name, "change-media-settings")
        await call.end()
        XCTAssertEqual(call.phase, .ended(.local))
        XCTAssertEqual(signal.commands.last?.extra["reason"] as? String, "HUNGUP")
        XCTAssertFalse(signal.isOpen)
    }

    @MainActor func testCallerNotActiveUntilRemoteAccepts() async throws {
        let (call, signal, media) = make(.caller)
        defer { call.abort() }
        try await call.begin()
        XCTAssertTrue(signal.commands.isEmpty)
        signal.connection()
        await waitUntil { signal.commands.count == 2 }
        XCTAssertEqual(signal.commands.map(\.name), ["transmit-data", "accept-call"])
        XCTAssertEqual(call.phase, .ringing)
        signal.description(.answer)
        await waitUntil { media.steps.contains("remote-answer") }
        call.audioActivated(AVAudioSession.sharedInstance())
        media.onEvent?(.connection(true))
        XCTAssertNotEqual(call.phase, .active)
        signal.event("accepted-call")
        await waitUntil { call.phase == .active }
        signal.event("closed-conversation")
        await waitUntil { call.phase == .ended(.remote) }
        XCTAssertFalse(signal.isOpen)
    }

    @MainActor func testDeclineNeverPreparesMicrophone() async throws {
        let (call, signal, media) = make(.callee)
        media.microphoneAuthorized = false
        XCTAssertFalse(call.canPresent)
        try await call.declinePending()
        XCTAssertEqual(signal.commands.map(\.name), ["hangup"])
        XCTAssertEqual(signal.commands.last?.extra["reason"] as? String, "REJECTED")
        XCTAssertFalse(media.steps.contains("prepare"))
        XCTAssertFalse(media.steps.contains("configure"))
        XCTAssertEqual(call.phase, .ended(.local))
    }

    @MainActor func testMicrophoneDeniedNeverOpensSignaling() async {
        let (call, signal, media) = make(.callee)
        media.microphoneAuthorized = false
        do {
            try await call.begin()
            XCTFail("Unapproved microphone")
        } catch {
            XCTAssertEqual(error as? NativeVoiceSessionError, .microphonePermission)
        }
        XCTAssertTrue(signal.commands.isEmpty)
        XCTAssertFalse(signal.isOpen)
        XCTAssertTrue(media.steps.isEmpty)
    }

    @MainActor func testServerTopologyFailsInsteadOfPretendingDirectCall() async throws {
        let (call, signal, media) = make(.caller)
        defer { call.abort() }
        try await call.begin()
        signal.connection("SERVER")
        await waitUntil { call.phase == .ended(.unsupported) }
        XCTAssertFalse(media.steps.contains("configure"))
        XCTAssertEqual(signal.commands.last?.extra["reason"] as? String, "CANCELED")
    }

    @MainActor func testInvalidExpiryAndOriginDoNotOpenSocket() async {
        let fixtures = [make(.callee, expiry: 1), make(.caller, endpoint: "wss://calls.example.invalid:444/ws2")]
        for (call, signal, media) in fixtures {
            XCTAssertFalse(call.canPresent)
            do { try await call.begin(); XCTFail("Invalid bootstrap") }
            catch { XCTAssertEqual(error as? NativeVoiceSessionError, .badState) }
            XCTAssertFalse(signal.isOpen)
            XCTAssertTrue(media.steps.isEmpty)
        }
    }

    @MainActor func testTransportDisconnectClosesMedia() async throws {
        let (call, signal, media) = make(.callee)
        try await call.begin()
        signal.onDisconnect?()
        XCTAssertEqual(call.phase, .ended(.failed))
        XCTAssertTrue(media.steps.contains("close"))
        XCTAssertFalse(signal.isOpen)
    }

    @MainActor func testFailedUnmuteCannotEnableMicrophone() async throws {
        let (call, signal, media) = make(.callee)
        defer { call.abort() }
        try await call.begin()
        try await call.setMuted(true)
        signal.rejectCommand = "change-media-settings"
        do { try await call.setMuted(false); XCTFail("Rejected unmute") }
        catch { XCTAssertEqual(error as? NativeVoiceSessionError, .rejected) }
        XCTAssertTrue(media.muted)
        XCTAssertTrue(call.muted)
    }
}
