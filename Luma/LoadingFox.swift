import AVFoundation
import SwiftUI

struct LoadingFox: View {
    let syncing: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Image("Mark").resizable().scaledToFit()
                if phase == .active, !reduceMotion,
                   let url = Bundle.main.url(forResource: "LoadingFox", withExtension: "mp4") {
                    FoxMovie(url: url)
                }
            }
            .frame(width: 136, height: 136)
            .accessibilityHidden(true)
            Text(syncing ? "Загрузка чатов…" : "Подключение…")
                .font(.headline).foregroundStyle(.white.opacity(0.82))
                .accessibilityIdentifier("login-loading")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}

private struct FoxMovie: UIViewRepresentable {
    let url: URL

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isUserInteractionEnabled = false
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        view.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        (view.layer as? AVPlayerLayer)?.player = player
        player.play()
        return view
    }

    func updateUIView(_ uiView: Surface, context: Context) {}

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        let layer = view.layer as? AVPlayerLayer
        layer?.player?.pause()
        view.looper?.disableLooping()
        view.looper = nil
        layer?.player = nil
    }
}
