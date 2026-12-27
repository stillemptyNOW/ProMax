import SwiftUI

/// A passive brand mark for ProMax-owned content (e.g. a navigation title).
/// This does not alter the system status bar or Dynamic Island.
struct ProMaxBrandCapsule: View {
    @Environment(\.displayScale) private var displayScale
    let large: Bool
    init(large:Bool = false) { self.large = large }
    @ScaledMetric(relativeTo:.subheadline) private var base: CGFloat = 14
    private var size: CGFloat { min(base,17) * (large ? 1.65 : 1) }
    private var markSize: CGFloat { size * 1.64 }
    private var horizontalInset: CGFloat { size * 0.94 }
    private var verticalInset: CGFloat { size * 0.38 }
    private var gap: CGFloat { size * 0.48 }

    private var mark: some View {
        Image("Mark")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: markSize, height: markSize)
            .accessibilityHidden(true)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: gap) {
                mark
                Text("PRO MAX")
                    .font(.system(size:size,weight:.bold))
                    .tracking(size * 0.025)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            mark
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, verticalInset)
        .background(.black, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(0.18), lineWidth: 1 / max(displayScale, 1))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ProMax")
        .accessibilityIdentifier("promax-brand-capsule")
    }
}

#Preview("ProMax capsule") {
    VStack(spacing: 24) {
        ProMaxBrandCapsule()
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.13, green: 0.13, blue: 0.14))
        ProMaxBrandCapsule()
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(.white)
        ProMaxBrandCapsule()
            .environment(\.dynamicTypeSize, .accessibility3)
            .padding(24)
        ProMaxBrandCapsule()
            .frame(width: 45)
    }
    .padding()
    .preferredColorScheme(.dark)
}
