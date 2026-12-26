import AVFoundation
import Foundation
import UIKit

/// Local voice recording/review. AAC/M4A here is not a verified MAX upload codec;
/// the legacy client uses Ogg Opus and native sending must not assume equivalence.
@MainActor final class NativeVoiceNoteRecorder: NSObject, AVAudioRecorderDelegate {
    enum Failure: Error { case permission, recorder, tooShort, interrupted }
    struct Clip { let url: URL; let duration: Double; let waveform: [Double] }
    private var recorder: AVAudioRecorder?
    private var output: URL?
    private var timer: Timer?
    private var meter = RecordingWaveform()
    private var background: NSObjectProtocol?
    private var interruption: NSObjectProtocol?
    private var handler: ((Result<Clip, Error>) -> Void)?
    private var ownsAudio = false

    static func requestAccess() async -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
    /// Must be the foreground editor with exclusive audio ownership; not during a call.
    func start(onMeter: @escaping (Double, [Double]) -> Void, result: @escaping (Result<Clip, Error>) -> Void) {
        guard recorder == nil, handler == nil else { result(.failure(Failure.recorder)); return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String,
              AVAudioApplication.shared.recordPermission == .granted,
              UIApplication.shared.applicationState == .active else { result(.failure(Failure.permission)); return }
        handler = result
        do {
            var folder = FileManager.default.temporaryDirectory.appendingPathComponent("promax-voice-review", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            var noBackup = URLResourceValues(); noBackup.isExcludedFromBackup = true
            try folder.setResourceValues(noBackup)
            let url = folder.appendingPathComponent(UUID().uuidString + ".m4a")
            output = url
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true); ownsAudio = true
            let rec = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ])
            recorder = rec
            rec.delegate = self; rec.isMeteringEnabled = true
            meter = RecordingWaveform()
            guard rec.prepareToRecord(), rec.record(forDuration: 120) else { throw Failure.recorder }
            background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.cancel() } }
            interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                object: session, queue: .main) { [weak self] _ in Task { @MainActor in self?.cancel() } }
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let rec = self.recorder, rec.isRecording else { return }
                    rec.updateMeters()
                    self.meter.add(decibels: Double(rec.averagePower(forChannel: 0)))
                    onMeter(rec.currentTime, self.meter.bars())
                }
            }
        } catch { end(.failure(error)) }
    }
    func stopForReview() {
        guard let rec = recorder, rec.currentTime >= 0.35 else { end(.failure(Failure.tooShort)); return }
        rec.stop()
        validate()
    }
    func cancel() { end(.failure(Failure.interrupted)) }
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        guard recorder === self.recorder, handler != nil else { return }
        if flag { validate() } else { end(.failure(Failure.recorder)) }
    }
    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        guard recorder === self.recorder else { return }
        end(.failure(error ?? Failure.recorder))
    }
    private func validate() {
        guard let url = output else { end(.failure(Failure.recorder)); return }
        let duration = AVURLAsset(url: url).duration.seconds
        guard duration.isFinite, duration >= 0.35, duration <= 121,
              let n = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              n > 0, n <= 2 * 1024 * 1024 else { end(.failure(Failure.recorder)); return }
        do { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path) }
        catch { end(.failure(error)); return }
        end(.success(Clip(url: url, duration: duration, waveform: meter.bars())))
    }
    private func end(_ result: Result<Clip, Error>) {
        guard let reply = handler else { return }
        handler = nil
        timer?.invalidate(); timer = nil
        if let background { NotificationCenter.default.removeObserver(background) }; background = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }; interruption = nil
        let rec = recorder; recorder = nil
        rec?.delegate = nil; rec?.stop()
        if ownsAudio { try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation]); ownsAudio = false }
        if case .failure = result, let output { try? FileManager.default.removeItem(at: output) }
        output = nil
        reply(result)
    }
}
