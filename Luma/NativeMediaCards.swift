import AVFoundation
import AVKit
import SwiftUI
import UIKit

private struct CircleCaptureLayer: UIViewRepresentable {
    let captureSession: AVCaptureSession
    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.previewLayer.session = captureSession
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {
        if uiView.previewLayer.session !== captureSession { uiView.previewLayer.session = captureSession }
        if let c = uiView.previewLayer.connection, c.isVideoOrientationSupported { c.videoOrientation = .portrait }
    }
    static func dismantleUIView(_ uiView: Preview, coordinator: ()) { uiView.previewLayer.session = nil }
}

/// Real preview when a caller supplies its explicitly started capture session.
/// This view does not request permissions, open hardware, record or send.
struct NativeCircleCaptureView: View {
    let session: AVCaptureSession?
    let elapsed: Double
    let locked: Bool
    let torchAvailable: Bool
    let onFlip: () -> Void
    let onTorch: () -> Void
    let onCancel: () -> Void
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.black.opacity(0.94))
                if let session { CircleCaptureLayer(captureSession: session).clipShape(Circle()) }
                Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 3)
                Circle().trim(from: 0, to: CGFloat(max(0, min(1, elapsed.isFinite ? elapsed / 60 : 0))))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 248, height: 248)
            .overlay(alignment: .bottom) {
                Text(Self.time(elapsed)).font(.caption.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(.black.opacity(0.70), in: Capsule()).foregroundStyle(.white).padding(.bottom, 12)
            }
            HStack(spacing: 24) {
                Button(action: onFlip) { Image(systemName: "camera.rotate") }
                    .accessibilityLabel("Сменить камеру").disabled(session == nil)
                Button(action: onTorch) { Image(systemName: "bolt.circle") }
                    .accessibilityLabel("Вспышка").disabled(!torchAvailable || session == nil)
                Button(action: onCancel) { Image(systemName: "xmark.circle") }.accessibilityLabel("Отменить запись")
                Button(action: onStop) { Image(systemName: "stop.circle.fill") }.accessibilityLabel("Прослушать запись")
                    .disabled(session == nil)
            }.font(.title2)
            Text(locked ? "Запись закреплена" : "Влево — отменить · вверх — закрепить")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func time(_ seconds: Double) -> String {
        let value = Int(seconds.isFinite ? max(0, min(seconds, 86400)) : 0)
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

/// Caller owns the real player and its observed play/mute state. Never invent
/// a waveform or mark an attachment as played by rendering this view.
struct NativeVoiceMessageCard: View {
    let duration: Double
    let waveform: [Double]
    let progress: Double
    let playing: Bool
    let onPlayPause: (() -> Void)?
    let onTranscript: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button(action: { onPlayPause?() }) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 40, height: 40).background(.primary.opacity(0.12), in: Circle())
            }.disabled(onPlayPause == nil).accessibilityLabel(playing ? "Пауза" : "Воспроизвести")
            VStack(alignment: .leading, spacing: 5) {
                if waveform.isEmpty { Text("Волна недоступна").font(.caption2).foregroundStyle(.secondary) }
                else {
                    Canvas { context, size in
                        let bars = Array(waveform.prefix(160))
                        let step = size.width / CGFloat(bars.count)
                        let p = progress.isFinite ? max(0, min(1, progress)) : 0
                        for (i, sample) in bars.enumerated() {
                            let norm = sample.isFinite ? max(0, min(1, sample)) : 0
                            let h = max(2, size.height * CGFloat(norm))
                            let rect = CGRect(x: CGFloat(i) * step, y: (size.height-h)/2, width: max(1, step-2), height: h)
                            context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Double(i)/Double(bars.count) < p ? .accentColor : .secondary))
                        }
                    }.frame(width: 120, height: 28).accessibilityHidden(true)
                }
                Text(NativeCircleCaptureView.time(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let onTranscript {
                Button(action: onTranscript) { Image(systemName: "text.bubble") }.accessibilityLabel("В текст")
            }
        }.padding(9).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.24), lineWidth: 1))
    }
}

struct NativeMediaFileCard: View {
    let filename: String
    let byteCount: Int64?
    let timestamp: String?
    let progress: Double?
    let onOpen: (() -> Void)?

    var body: some View {
        Button(action: { onOpen?() }) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "doc.fill").foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44).background(Color.accentColor.opacity(0.13), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(filename).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if let n = byteCount, n >= 0 {
                        Text(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let p = progress, p.isFinite, (0...1).contains(p) { ProgressView(value: p) }
                }
                if let timestamp { Text(timestamp).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .padding(10).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.24), lineWidth: 1))
        }.buttonStyle(.plain).disabled(onOpen == nil)
    }
}

private struct RoundPlayerLayer: UIViewRepresentable {
    let player: AVPlayer
    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView(); v.video.videoGravity = .resizeAspectFill; v.video.player = player; return v
    }
    func updateUIView(_ uiView: PlayerView, context: Context) { uiView.video.player = player }
    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) { uiView.video.player = nil }
}
struct NativeRoundVideoCard: View {
    let player: AVPlayer?
    let duration: Double
    let playing: Bool
    let muted: Bool
    let progress: Double
    let onPlayPause: (() -> Void)?
    let onMute: (() -> Void)?

    var body: some View {
        ZStack {
            Circle().fill(.black)
            if let player { RoundPlayerLayer(player: player).clipShape(Circle()) }
            Circle().trim(from: 0, to: CGFloat(max(0, min(1, progress.isFinite ? progress : 0))))
                .stroke(Color.accentColor, lineWidth: 3).rotationEffect(.degrees(-90))
            if !playing {
                Button(action: { onPlayPause?() }) {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.white)
                        .padding(14).background(.black.opacity(0.65), in: Circle())
                }.disabled(player == nil || onPlayPause == nil).accessibilityLabel("Воспроизвести видео")
            }
            HStack {
                Text(NativeCircleCaptureView.time(duration)).monospacedDigit()
                Button(action: { onMute?() }) { Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
                    .disabled(player == nil || onMute == nil).accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
            }.font(.caption).padding(7).background(.black.opacity(0.7), in: Capsule())
                .foregroundStyle(.white).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 10)
            if playing {
                Button(action: { onPlayPause?() }) { Image(systemName: "pause.fill").foregroundStyle(.white).padding(10) }
                    .disabled(onPlayPause == nil).accessibilityLabel("Приостановить видео")
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 8)
            }
        }.frame(width: 204, height: 204)
    }
}
