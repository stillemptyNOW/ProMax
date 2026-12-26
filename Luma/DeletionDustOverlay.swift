import SwiftUI

struct DeletionBubbleFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct DeletionViewportSize: PreferenceKey {
    static var defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension View {
    // Capture geometry only from the actual bubble, never from row-wide content.
    func deletionDustFrame(id: UUID, space: String) -> some View {
        background {
            GeometryReader { geo in
                Color.clear.preference(key: DeletionBubbleFrames.self,
                                       value: [id: geo.frame(in: .named(space))])
            }.allowsHitTesting(false)
        }
    }
}

struct DeletionDustOverlay: View {
    let batch: DeletionDustBatch
    var tint: Color = .white

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let progress = batch.progress(at: timeline.date)
            Canvas { ctx, _ in
                guard progress < 1 else { return }
                for burst in batch.bursts {
                    for particle in burst.particles {
                        guard let point = particle.sample(progress: progress), point.opacity > 0 else { continue }
                        let dot = CGRect(x: point.x - point.radius, y: point.y - point.radius,
                                         width: 2 * point.radius, height: 2 * point.radius)
                        ctx.fill(Path(ellipseIn: dot),
                                 with: .color((particle.highlight ? .white : tint).opacity(point.opacity)))
                    }
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
