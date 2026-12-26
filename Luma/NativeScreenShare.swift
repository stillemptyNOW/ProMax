import CoreMedia
import CoreVideo
import Foundation

/// User-selected upper bounds, not a promise of the encoded or delivered rate.
enum ShareFrameLimit: Int, CaseIterable {
    case economy = 15, standard = 30, smooth = 60

    func effective(networkLimited: Bool, thermallyLimited: Bool) -> Self {
        if thermallyLimited { return .economy }
        if networkLimited && self == .smooth { return .standard }
        return self
    }
}

/// A serial-queue admission gate shared by ReplayKit and ScreenCaptureKit adapters.
/// Each instance belongs to one consented call; an ended gate can never reopen.
final class ShareVideoFrameGate {
    private let interval: TimeInterval
    private var next: TimeInterval?
    private var last: TimeInterval?
    private var ended = false

    init(limit: ShareFrameLimit = .standard) { interval = 1 / Double(limit.rawValue) }
    func end() { ended = true }

    func admit(seconds: TimeInterval) -> Bool {
        guard !ended, seconds.isFinite, seconds >= 0 else { return false }
        if let last = last, seconds <= last { return false }
        last = seconds
        if let next = next {
            guard seconds + 0.000001 >= next else { return false }
            // Keep a stable cadence under timestamp jitter; never queue catch-up frames.
            self.next = (seconds - next >= interval) ? seconds + interval : next + interval
        } else {
            next = seconds + interval
        }
        return true
    }

    /// Synchronous handoff of video only. Use with .screen / .video callbacks only.
    /// No copies, disk writes, audio or raw-pixel logging. Do not retain without bounds.
    func forward(_ sample: CMSampleBuffer, to sink: (CVPixelBuffer, CMTime) -> Void) {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              let image = CMSampleBufferGetImageBuffer(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric, admit(seconds: pts.seconds) else { return }
        sink(image, pts)
    }
}

enum ShareSizeLimit: Int, CaseIterable {
    case hd = 1280, fullHD = 1920
    func dimensions(width: Int32, height: Int32) -> (Int, Int)? {
        guard width >= 2, height >= 2 else { return nil }
        let longest = Int64(max(width, height))
        let edge = min(longest, Int64(rawValue))
        func even(_ value: Int32) -> Int { max(2, Int(Int64(value) * edge / longest) & ~1) }
        return (even(width), even(height))
    }
}

#if compiler(>=6.4) && os(iOS) && !targetEnvironment(macCatalyst) && canImport(ScreenCaptureKit)
import ScreenCaptureKit

@available(iOS 27.0, *)
extension ShareSizeLimit {
    /// Apply to a picker-approved video-only stream; this method does not start capture.
    func configure(_ config: SCStreamConfiguration, width: Int32, height: Int32, limit: ShareFrameLimit) -> Bool {
        guard let (w, h) = dimensions(width: width, height: height) else { return false }
        config.width = w
        config.height = h
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(limit.rawValue))
        return true
    }
}
#endif
