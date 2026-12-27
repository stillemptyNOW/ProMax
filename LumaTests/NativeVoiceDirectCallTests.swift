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
    var onSend: ((NativeVoiceCommand) async throws -> Void)?

    func open(url: URL, allowedOrigins: Set<NativeVoiceTLSOrigin>) throws { isOpen = true }
    func send(_ command: NativeVoiceCommand) async throws -> Fields {
        guard isOpen else { throw NativeVoiceSessionError.disconnected }
        commands.append(command)
        if command.name == rejectCommand { throw NativeVoiceSessionError.rejected }
        try await onSend?(command)
        guard isOpen else { throw NativeVoiceSessionError.disconnected }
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
    var onCreateDescription: (() async -> Void)?
    func prepareAudio() throws { steps.append("prepare") }
    func configure(iceServers: [NativeVoiceIceServer], relayOnly: Bool) throws { steps.append("configure") }
    func createDescription(_ type: NativeVoiceSDPType) async throws -> String {
        steps.append("create-\(type.rawValue)")
        if let onCreateDescription {
            await onCreateDescription()
            steps.append("create-finished-\(type.rawValue)")
        }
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
                                 endpoint: String = "wss://calls.example.invalid/ws2",
                                 authorization: NativeVoiceAuthorizationLease = .init())
        -> (NativeVoiceDirectCallSession, FakeVoiceSignal, FakeVoiceMedia) {
        let signal = FakeVoiceSignal()
        let media = FakeVoiceMedia()
        let bootstrap = NativeVoiceDirectBootstrap(
            conversationID: "fixture", role: role, callsUserID: 42, endpoint: URL(string: endpoint)!,
            allowedOrigins: [.init(host: "calls.example.invalid")], capabilities: "fixture",
            inviteICE: [], expiresAt: expiry, relayOnly: false, authorization:authorization)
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
        XCTAssertTrue(call.canAnswerOrStart)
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
        XCTAssertTrue(call.canRing,"An authenticated incoming call can ring without microphone permission")
        XCTAssertFalse(call.canAnswerOrStart)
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
        XCTAssertTrue(call.canRing)
        XCTAssertFalse(call.canAnswerOrStart)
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
            XCTAssertFalse(call.canAnswerOrStart)
            XCTAssertFalse(call.canRing)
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

    @MainActor func testRevokedAuthorizationCannotStartOrDeclineOrReopenSignal() async throws {
        for role in [NativeVoiceCallRole.caller,.callee] {
            let lease = NativeVoiceAuthorizationLease()
            let (call,signal,media) = make(role,authorization:lease)
            lease.revoke()
            XCTAssertEqual(call.phase,.ended(.failed))
            XCTAssertFalse(call.canRing)
            XCTAssertFalse(call.canAnswerOrStart)
            do { try await call.begin(); XCTFail("Revoked call began") } catch { }
            do { try await call.declinePending(); XCTFail("Revoked call declined over new socket") } catch { }
            await call.end()
            XCTAssertFalse(signal.isOpen)
            XCTAssertTrue(signal.commands.isEmpty)
            XCTAssertFalse(media.steps.contains("prepare"))
            XCTAssertFalse(media.steps.contains("configure"))
            let (replacement,otherSignal,otherMedia) = make(role,authorization:lease)
            XCTAssertEqual(replacement.phase,.ended(.failed))
            XCTAssertFalse(otherSignal.isOpen)
            XCTAssertTrue(otherMedia.steps.isEmpty)
        }
    }

    @MainActor func testCopiedBootstrapCannotGrantSecondActiveOwner() async throws {
        let (first,signal,media) = make(.callee)
        let otherSignal = FakeVoiceSignal()
        let otherMedia = FakeVoiceMedia()
        let second = NativeVoiceDirectCallSession(bootstrap:first.bootstrap,signal:otherSignal,media:otherMedia)
        XCTAssertEqual(second.phase,.ended(.failed))
        second.abort()
        XCTAssertTrue(first.canRing)
        try await first.begin()
        XCTAssertEqual(signal.commands.map(\.name),["accept-call"])
        XCTAssertTrue(signal.isOpen)
        XCTAssertFalse(otherSignal.isOpen)
        XCTAssertTrue(otherMedia.steps.isEmpty)
        XCTAssertTrue(media.steps.contains("prepare"))
        first.abort()
        XCTAssertFalse(first.bootstrap.authorization.valid)
    }

    @MainActor func testRevocationWhileAnswerAckPendingClosesImmediately() async throws {
        let lease = NativeVoiceAuthorizationLease()
        let (call,signal,media) = make(.callee,authorization:lease)
        var waiter: CheckedContinuation<Void,Never>?
        signal.onSend = { command in
            if command.name == "accept-call" {
                await withCheckedContinuation { waiter = $0 }
            }
        }
        let answer = Task { @MainActor in
            try await call.begin()
        }
        await waitUntil { waiter != nil }
        guard let continuation = waiter else { answer.cancel(); return }
        lease.revoke()
        XCTAssertEqual(call.phase,.ended(.failed))
        XCTAssertFalse(signal.isOpen)
        XCTAssertTrue(media.steps.contains("close"))
        continuation.resume()
        do { try await answer.value; XCTFail("Late answer succeeded after revoke") }
        catch { }
        await call.end()
        XCTAssertEqual(signal.commands.map(\.name),["accept-call"])
        XCTAssertFalse(call.negotiationReady)
    }

    @MainActor func testRevocationWhileActiveStopsAudioAndRejectsLateCallbacks() async throws {
        let lease = NativeVoiceAuthorizationLease()
        let (call,signal,media) = make(.callee,authorization:lease)
        try await call.begin()
        signal.connection()
        signal.description(.offer)
        await waitUntil { signal.commands.map(\.name).contains("transmit-data") }
        call.audioActivated(AVAudioSession.sharedInstance())
        media.onEvent?(.connection(true))
        XCTAssertEqual(call.phase,.active)
        let lateFrame = signal.onFrame
        let lateMedia = media.onEvent
        let oldCount = signal.commands.count
        lease.revoke()
        XCTAssertEqual(call.phase,.ended(.failed))
        XCTAssertFalse(signal.isOpen)
        XCTAssertTrue(media.steps.contains("close"))
        lateFrame?(.notification(name:"accepted-call",payload:[:]))
        lateMedia?(.connection(true))
        call.audioActivated(AVAudioSession.sharedInstance())
        do { try await call.setMuted(false); XCTFail("Revoked microphone unmuted") } catch { }
        await call.end()
        XCTAssertEqual(signal.commands.count,oldCount)
        XCTAssertFalse(media.steps.contains("unmute"))
        XCTAssertFalse(call.negotiationReady)
    }


    @MainActor func testRevocationDuringOfferCreationRejectsLateSDPAndLeavesFreshCallAlone() async throws {
        let oldLease = NativeVoiceAuthorizationLease()
        let (old,oldSignal,oldMedia) = make(.caller,authorization:oldLease)
        var waiter: CheckedContinuation<Void,Never>?
        oldMedia.onCreateDescription = {
            await withCheckedContinuation { waiter = $0 }
        }
        try await old.begin()
        oldSignal.connection()
        await waitUntil { waiter != nil }
        guard let continuation = waiter else { old.abort(); return }
        oldLease.revoke()
        XCTAssertEqual(old.phase,.ended(.failed))
        XCTAssertFalse(oldSignal.isOpen)

        let (newCall,newSignal,newMedia) = make(.callee)
        defer { newCall.abort() }
        try await newCall.begin()
        continuation.resume()
        await waitUntil { oldMedia.steps.contains("create-finished-offer") }
        await Task.yield()
        oldLease.revoke()
        await old.end()
        XCTAssertTrue(oldSignal.commands.isEmpty)
        XCTAssertFalse(oldMedia.steps.contains("local-offer"))
        XCTAssertEqual(newSignal.commands.map(\.name),["accept-call"])
        XCTAssertTrue(newSignal.isOpen)
        XCTAssertFalse(newMedia.steps.contains("close"))
        XCTAssertTrue(newCall.bootstrap.authorization.valid)
    }

    @MainActor func testRevocationDuringUnmuteAckNeverRestoresSender() async throws {
        let lease = NativeVoiceAuthorizationLease()
        let (call,signal,media) = make(.callee,authorization:lease)
        try await call.begin()
        signal.connection()
        signal.description(.offer)
        await waitUntil { signal.commands.map(\.name).contains("transmit-data") }
        media.onEvent?(.connection(true))
        call.audioActivated(AVAudioSession.sharedInstance())
        try await call.setMuted(true)
        XCTAssertTrue(media.muted)
        var waiter: CheckedContinuation<Void,Never>?
        signal.onSend = { command in
            if command.name == "change-media-settings" {
                await withCheckedContinuation { waiter = $0 }
            }
        }
        let unmute = Task { @MainActor in try await call.setMuted(false) }
        await waitUntil { waiter != nil }
        guard let continuation = waiter else { unmute.cancel(); call.abort(); return }
        lease.revoke()
        XCTAssertEqual(call.phase,.ended(.failed))
        XCTAssertFalse(signal.isOpen)
        XCTAssertTrue(media.steps.contains("close"))
        continuation.resume()
        do { try await unmute.value; XCTFail("Stale unmute succeeded") } catch { }
        XCTAssertFalse(media.steps.contains("unmute"))
        XCTAssertTrue(call.muted)
    }

}
