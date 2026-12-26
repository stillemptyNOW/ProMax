import SwiftUI
import AVFoundation
import UIKit

@MainActor final class ComposerRecordingModel: ObservableObject {
    enum Mode: Equatable { case voice, video }
    @Published private(set) var mode: Mode = .voice
    @Published private var policy = RecordingGesturePolicy()
    @Published private(set) var camera: NativeCircleRecorder?
    @Published private(set) var elapsed = 0.0
    @Published private(set) var waveform: [Double] = []
    @Published private(set) var hint: String?
    @Published private(set) var torchAvailable = false
    @Published private(set) var player: AVPlayer?
    @Published private(set) var playing = false
    @Published private(set) var muted = false
    @Published private(set) var progress = 0.0
    private var voice: NativeVoiceNoteRecorder?
    private var currentFile: URL?
    private var timer: Timer?
    private var front = true
    private var torchOn = false
    var phase: RecordingGesturePolicy.Phase { policy.phase }
    var busy: Bool { phase != .idle }

    func toggleMode() {
        guard phase == .idle else { return }
        mode = mode == .voice ? .video : .voice
        hint = nil
    }
    func clearHint() { hint = nil }
    func begin(locked:Bool, admissible: @escaping () -> Bool) {
        guard phase == .idle, admissible(), UIApplication.shared.applicationState == .active else {
            if phase == .idle { hint = "Запись сейчас недоступна." }
            return
        }
        guard !AVAudioSession.sharedInstance().isOtherAudioPlaying else {
            hint = "Сначала завершите другое воспроизведение или звонок."; return
        }
        guard case let .requestPermission(id) = policy.begin() else { return }
        hint = nil; elapsed = 0; waveform = []; progress = 0; front = true; torchOn = false
        let selected = mode
        if AVAudioApplication.shared.recordPermission != .granted ||
            (selected == .video && AVCaptureDevice.authorizationStatus(for:.video) != .authorized) {
            hint = "Разрешите доступ, затем удерживайте кнопку снова."
        }
        Task { [weak self] in
            let granted: Bool
            if selected == .voice { granted = await NativeVoiceNoteRecorder.requestAccess() }
            else {
                granted = await withCheckedContinuation { continuation in
                    NativeCircleRecorder.requestAccess { continuation.resume(returning:$0) }
                }
            }
            guard let self, self.policy.epoch == id else { return }
            // Never reopen capture after a release, background transition or account switch.
            guard admissible(), UIApplication.shared.applicationState == .active,
                  !AVAudioSession.sharedInstance().isOtherAudioPlaying else { self.cancel(); return }
            let action = self.policy.permission(id, granted:granted)
            guard action == .startCapture else {
                if action == .cancel { self.hint = "Для записи нужно разрешение на микрофон и, для кружков, на камеру." }
                return
            }
            self.hint = nil
            if locked { _ = self.policy.drag(x:0,y:-80) }
            if selected == .voice {
                let rec = NativeVoiceNoteRecorder()
                self.voice = rec
                rec.start(onMeter:{ [weak self] seconds,bars in
                    guard let self, self.policy.epoch == id, admissible() else { return }
                    self.elapsed = seconds; self.waveform = bars
                },result:{ [weak self] result in
                    switch result {
                    case let .success(clip):
                        guard let self else { Self.discard(clip.url); return }
                        self.complete(id:id, url:clip.url,duration:clip.duration,waveform:clip.waveform, admissible:admissible)
                    case .failure: self?.failed(id:id)
                    }
                })
            } else {
                let rec = NativeCircleRecorder()
                self.camera = rec
                self.torchAvailable = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.front)?.hasTorch == true
                rec.start(front:true,progress:{ [weak self] seconds in
                    guard let self, self.policy.epoch == id, admissible() else { return }
                    self.elapsed = seconds
                },result:{ [weak self] result in
                    switch result {
                    case let .success(clip):
                        guard let self else { Self.discard(clip.url); return }
                        self.complete(id:id,url:clip.url,duration:clip.duration,waveform:[],admissible:admissible)
                    case .failure: self?.failed(id:id)
                    }
                })
            }
        }
    }

    func drag(x:Double,y:Double) {
        if policy.drag(x:x,y:y) == .cancel { stopAndDiscard() }
    }
    func release() {
        let action = policy.release()
        if action == .cancel { stopAndDiscard() }
        else if action == .finishForReview { stopForReview() }
    }
    func finish() {
        if policy.finish() == .finishForReview { stopForReview() }
    }
    private func stopForReview() { voice?.stopForReview(); camera?.stopForReview() }
    func cancel() {
        _ = policy.cancel()
        stopAndDiscard()
    }
    private func stopAndDiscard() {
        voice?.cancel(); voice = nil
        camera?.cancel(); camera = nil
        timer?.invalidate(); timer = nil
        player?.pause(); player = nil
        if let file = currentFile { Self.discard(file) }
        currentFile = nil
        playing = false; muted = false; elapsed = 0; waveform = []; progress = 0; torchAvailable = false
    }
    private func failed(id:UUID) {
        guard policy.epoch == id else { return }
        _ = policy.cancel()
        stopAndDiscard()
        hint = "Не удалось записать или запись слишком короткая."
    }
    private func complete(id:UUID,url:URL,duration:Double,waveform:[Double],admissible:() -> Bool) {
        guard policy.epoch == id, admissible() else { Self.discard(url); if policy.epoch == id { cancel() }; return }
        if phase == .held || phase == .locked { _ = policy.finish() }
        _ = policy.finished(id,valid:true)
        guard phase == .review else { Self.discard(url); cancel(); return }
        voice = nil; camera = nil; currentFile = url
        elapsed = duration; self.waveform = waveform; progress = 0
        player = AVPlayer(url:url)
        muted = mode == .video
        player?.isMuted = muted
        timer = Timer.scheduledTimer(withTimeInterval:0.15,repeats:true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.playing = player.timeControlStatus == .playing
                let t = player.currentTime().seconds
                if t.isFinite && self.elapsed > 0 { self.progress = max(0,min(1,t/self.elapsed)) }
            }
        }
    }
    func togglePlayback() {
        guard phase == .review, let player else { return }
        if player.timeControlStatus == .playing { player.pause(); playing = false }
        else {
            if progress >= 0.99 { player.seek(to:.zero) }
            player.play(); playing = true
        }
    }
    func toggleMute() { guard phase == .review, let player else { return }; muted.toggle(); player.isMuted = muted }
    func flip() {
        guard let camera, phase == .held || phase == .locked else { return }
        camera.switchCamera { [weak self] ok in
            guard let self, self.camera === camera, ok else { return }
            self.front.toggle()
            self.torchOn = false
            self.torchAvailable = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:self.front ? .front : .back)?.hasTorch == true
        }
    }
    func torch() {
        guard let camera, torchAvailable, phase == .held || phase == .locked else { return }
        let target = !torchOn
        camera.torch(target) { [weak self] ok in
            guard let self, self.camera === camera, ok else { return }
            self.torchOn = target
        }
    }
    private static func discard(_ url:URL) {
        // Only our UUID files in the recorder-specific private review directories.
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        guard parent == root.appendingPathComponent("promax-circle-review",isDirectory:true)
                || parent == root.appendingPathComponent("promax-voice-review",isDirectory:true),
              UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at:url)
    }
}

/// Actual hold, drag and release. A tap never starts the microphone/camera.
/// VoiceOver alternatives select mode or begin a locked explicit recording.
struct ComposerModeControl<Content:View>: View {
    let mode: ComposerRecordingModel.Mode
    let enabled: Bool
    let content: Content
    let toggle: () -> Void
    let begin: (Bool) -> Void
    let drag: (Double,Double) -> Void
    let release: () -> Void
    let cancel: () -> Void
    @State private var token:UUID?
    @State private var timer:Task<Void,Never>?
    @State private var held = false
    @State private var moved = false

    var body: some View {
        content.contentShape(Circle())
            .opacity(enabled ? 1 : 0.45)
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
                .onChanged { state in
                    guard enabled else { return }
                    if token == nil {
                        let id=UUID(); token=id; held=false; moved=false
                        timer=Task { @MainActor in
                            do { try await Task.sleep(for:.milliseconds(450)) } catch { return }
                            guard token == id,!moved else { return }
                            held=true; begin(false)
                        }
                    }
                    if held { drag(Double(state.translation.width),Double(state.translation.height)) }
                    else if abs(state.translation.width)>12 || abs(state.translation.height)>12 { moved=true }
                }.onEnded { _ in
                    guard token != nil else { return }
                    let wasHeld=held,wasMoved=moved
                    timer?.cancel(); timer=nil; token=nil; held=false; moved=false
                    if wasHeld { release() } else if enabled && !wasMoved { toggle() }
                })
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(mode == .voice ? "Голосовое сообщение" : "Видеосообщение")
            .accessibilityHint("Нажмите для смены режима, удерживайте для локальной записи")
            .accessibilityAction { if enabled { toggle() } }
            .accessibilityAction(named:Text("Начать запись")) { if enabled { begin(true) } }
            .onDisappear {
                timer?.cancel(); timer=nil; token=nil
                if held { cancel() }; held=false
            }
    }
}
