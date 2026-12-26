// GPL-3.0; see the repository LICENSE.
// Adapted from the square-frame AVFoundation path in legacy ProMax,
// ios/Runner/ProMaxVideoNote.swift. Flutter texture/channel glue is not used.
import AVFoundation
import CoreImage
import UIKit

/// A one-shot, local-only 480x480 video note recorder. Create one per explicit
/// gesture. A successful result owns a private temporary MP4 for local review,
/// NOT an uploaded message. Caller must discard it after cancellation/transfer.
final class NativeCircleRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                                  AVCaptureAudioDataOutputSampleBufferDelegate {
    enum Failure: Error { case permission, unavailable, interrupted, tooShort, encoding }
    struct Clip { let url: URL; let duration: Double }
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "promax.circle.capture", qos: .userInitiated)
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private var input: AVCaptureDeviceInput?
    private var position: AVCaptureDevice.Position = .front
    private var writer: AVAssetWriter?
    private var v: AVAssetWriterInput?
    private var a: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var origin: CMTime?
    private var last: CMTime?
    private var firstAudio = false
    private var file: URL?
    private var phase = 0 // 0 fresh, 1 capture, 2 finishing, 3 terminal
    private var discarded = false
    private let cancellationLock = NSLock()
    private var cancellationRequested = false
    private func isCancelled() -> Bool {
        cancellationLock.lock(); defer { cancellationLock.unlock() }; return cancellationRequested
    }
    private var progress: ((Double) -> Void)?
    private var reported = -1.0
    private var callback: ((Result<Clip, Error>) -> Void)?
    private var timer: DispatchWorkItem?
    private var firstFrameTimer: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    /// Invoke only in response to a local gesture; build needs camera+mic purpose strings.
    static func requestAccess(_ reply: @escaping (Bool) -> Void) {
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") is String,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String else {
            DispatchQueue.main.async { reply(false) }; return
        }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else { DispatchQueue.main.async { reply(false) }; return }
            AVCaptureDevice.requestAccess(for: .audio) { audio in DispatchQueue.main.async { reply(audio) } }
        }
    }

    /// Call on explicit start, only while this screen is visible and there is
    /// no competing camera/microphone call or recording. No work occurs in init.
    @MainActor func start(front: Bool, progress: @escaping (Double) -> Void, result: @escaping (Result<Clip, Error>) -> Void) {
        guard UIApplication.shared.applicationState == .active,
              Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") is String,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") is String else {
            result(.failure(Failure.permission)); return
        }
        queue.async {
            guard self.phase == 0 else { DispatchQueue.main.async { result(.failure(Failure.unavailable)) }; return }
            self.callback = result
            self.progress = progress
            self.phase = 1
            guard !self.isCancelled(), AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                self.abort(Failure.permission); return
            }
            do {
                self.position = front ? .front : .back
                try self.configure()
                guard !self.isCancelled() else { throw Failure.interrupted }
                try self.prepareWriter()
                self.observeInterruptions()
                guard !self.isCancelled() else { throw Failure.interrupted }
                self.session.startRunning()
                guard !self.isCancelled() else { throw Failure.interrupted }
                guard self.session.isRunning else { throw Failure.unavailable }
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self, self.phase == 1, self.last == nil else { return }
                    self.abort(Failure.encoding)
                }
                self.firstFrameTimer = timeout
                self.queue.asyncAfter(deadline: .now() + 5, execute: timeout)
                let limit = DispatchWorkItem { [weak self] in self?.finish() }
                self.timer = limit
                self.queue.asyncAfter(deadline: .now() + 60, execute: limit)
            } catch { self.abort(error) }
        }
    }
    func stopForReview() { queue.async { self.finish() } }
    func cancel() {
        cancellationLock.lock(); cancellationRequested = true; cancellationLock.unlock()
        queue.async {
            if self.phase == 0 { self.phase = 3; return }
            self.abort(Failure.interrupted)
        }
    }

    func switchCamera(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            guard self.phase == 1 else { DispatchQueue.main.async { completion(false) }; return }
            let target: AVCaptureDevice.Position = self.position == .front ? .back : .front
            let ok: Bool
            do { try self.replaceCamera(target); ok = true } catch { ok = false }
            DispatchQueue.main.async { completion(ok) }
        }
    }
    func torch(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        queue.async {
            let ok = self.phase == 1 && self.changeTorch(enabled)
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private func configure() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let mic = AVCaptureDevice.default(for: .audio) else { throw Failure.unavailable }
        let camera = try AVCaptureDeviceInput(device: device)
        let microphone = try AVCaptureDeviceInput(device: mic)
        guard session.canAddInput(camera) else { throw Failure.unavailable }
        session.addInput(camera); input = camera
        guard session.canAddInput(microphone) else { throw Failure.unavailable }
        session.addInput(microphone)
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        video.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(video) else { throw Failure.unavailable }
        session.addOutput(video)
        guard session.canAddOutput(audio) else { throw Failure.unavailable }
        session.addOutput(audio)
        video.setSampleBufferDelegate(self, queue: queue); audio.setSampleBufferDelegate(self, queue: queue)
        orient()
        capCamera(device)
    }

    private func replaceCamera(_ target: AVCaptureDevice.Position) throws {
        guard let old = input,
              let next = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: target) else { throw Failure.unavailable }
        let candidate = try AVCaptureDeviceInput(device: next)
        _ = changeTorch(false)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.removeInput(old)
        guard session.canAddInput(candidate) else {
            if session.canAddInput(old) { session.addInput(old) }
            throw Failure.unavailable
        }
        session.addInput(candidate); input = candidate; position = target
        orient(); capCamera(next)
    }
    private func orient() {
        if let c = video.connection(with: .video) {
            if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = position == .front }
        }
    }
    private func capCamera(_ device: AVCaptureDevice) {
        guard device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
            $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
        }), (try? device.lockForConfiguration()) != nil else { return }
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        device.unlockForConfiguration()
    }
    private func changeTorch(_ enabled: Bool) -> Bool {
        guard let device = input?.device, device.hasTorch,
              device.isTorchModeSupported(enabled ? .on : .off),
              (try? device.lockForConfiguration()) != nil else { return false }
        device.torchMode = enabled ? .on : .off
        device.unlockForConfiguration()
        return true
    }

    private func prepareWriter() throws {
        var dir = FileManager.default.temporaryDirectory.appendingPathComponent("promax-circle-review", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var noBackup = URLResourceValues(); noBackup.isExcludedFromBackup = true
        try dir.setResourceValues(noBackup)
        let url = dir.appendingPathComponent(UUID().uuidString + ".mp4")
        file = url
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer = w
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 480, AVVideoHeightKey: 480,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_024_000]
        ])
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44_100, AVEncoderBitRateKey: 64_000
        ])
        videoInput.expectsMediaDataInRealTime = true; audioInput.expectsMediaDataInRealTime = true
        guard w.canAdd(videoInput), w.canAdd(audioInput) else { throw Failure.encoding }
        w.add(videoInput); w.add(audioInput)
        v = videoInput; a = audioInput
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 480, kCVPixelBufferHeightKey as String: 480
            ])
        guard w.startWriting() else { throw Failure.encoding }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard phase == 1, let writer, writer.status == .writing,
              CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric else { return }
        if output === audio {
            guard let origin, CMTimeCompare(pts, origin) >= 0, CMTimeSubtract(pts, origin).seconds < 60,
                  let a, a.isReadyForMoreMediaData else { return }
            if a.append(sample) { firstAudio = true } else { abort(Failure.encoding) }
            return
        }
        guard let source = CMSampleBufferGetImageBuffer(sample), let v, let adaptor,
              v.isReadyForMoreMediaData else { return }
        if let last, CMTimeSubtract(pts, last).seconds < (1.0 / 30.0 - 0.001) { return }
        if let origin, CMTimeSubtract(pts, origin).seconds >= 60 { finish(); return }
        if origin == nil { origin = pts; writer.startSession(atSourceTime: pts) }
        guard let pool = adaptor.pixelBufferPool else { abort(Failure.encoding); return }
        var target: CVPixelBuffer?
        let attrs = [kCVPixelBufferPoolAllocationThresholdKey as String: 6] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, attrs, &target) == kCVReturnSuccess,
              let target else { return } // Backpressure: drop frames rather than queue.
        let image = CIImage(cvPixelBuffer: source), extent = image.extent
        let side = min(extent.width, extent.height)
        guard side > 0 else { return }
        let area = CGRect(x: extent.midX - side/2, y: extent.midY - side/2, width: side, height: side)
        let square = image.cropped(to: area)
            .transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY))
            .transformed(by: CGAffineTransform(scaleX: 480/side, y: 480/side))
        ci.render(square, to: target)
        guard adaptor.append(target, withPresentationTime: pts) else { abort(Failure.encoding); return }
        last = pts
        if let origin {
            let elapsed = CMTimeSubtract(pts, origin).seconds
            if reported < 0 || elapsed - reported >= 0.1 {
                reported = elapsed
                let cb = progress
                DispatchQueue.main.async { cb?(elapsed) }
            }
        }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        for (name, object) in [(UIApplication.didEnterBackgroundNotification, nil),
            (AVCaptureSession.wasInterruptedNotification, session),
            (AVCaptureSession.runtimeErrorNotification, session)] as [(Notification.Name, Any?)] {
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in self?.cancel() })
        }
    }
    private func stopHardware() {
        timer?.cancel(); firstFrameTimer?.cancel()
        _ = changeTorch(false)
        video.setSampleBufferDelegate(nil, queue: nil); audio.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        session.commitConfiguration()
        input = nil
    }
    private func finish() {
        guard phase == 1, let writer, let file else { return }
        guard let origin, let last, firstAudio,
              CMTimeSubtract(last, origin).seconds >= 0.35 else { abort(Failure.tooShort); return }
        phase = 2
        stopHardware()
        v?.markAsFinished(); a?.markAsFinished()
        writer.finishWriting {
            self.queue.async {
                guard !self.discarded, writer.status == .completed else { self.complete(.failure(Failure.interrupted)); return }
                let asset = AVURLAsset(url: file)
                let duration = asset.duration.seconds
                guard duration.isFinite, duration >= 0.35, duration <= 61,
                      let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                      size > 0, size <= 16 * 1024 * 1024 else { self.complete(.failure(Failure.encoding)); return }
                do { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path) }
                catch { self.complete(.failure(error)); return }
                self.complete(.success(Clip(url: file, duration: duration)))
            }
        }
    }
    private func abort(_ error: Error) {
        guard phase == 1 || phase == 2 else { return }
        if phase == 2 { discarded = true; return }
        stopHardware()
        if writer?.status == .writing { writer?.cancelWriting() }
        complete(.failure(error))
    }
    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        timer?.cancel(); firstFrameTimer?.cancel()
        if session.isRunning { session.stopRunning() }
        if phase != 3 { if writer?.status == .writing { writer?.cancelWriting() }; if let file { try? FileManager.default.removeItem(at: file) } }
    }
    private func complete(_ result: Result<Clip, Error>) {
        if case .failure = result, let file { try? FileManager.default.removeItem(at: file) }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        phase = 3; writer = nil; v = nil; a = nil; adaptor = nil; file = nil; progress = nil
        let cb = callback; callback = nil
        DispatchQueue.main.async { cb?(result) }
    }
}
