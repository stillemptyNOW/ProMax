import SwiftUI

/// A passive brand mark for ProMax-owned content (e.g. a navigation title).
/// This does not alter the system status bar or Dynamic Island.
struct ProMaxBrandCapsule: View {
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .caption2) private var markSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption2) private var horizontalInset: CGFloat = 8
    @ScaledMetric(relativeTo: .caption2) private var verticalInset: CGFloat = 4
    @ScaledMetric(relativeTo: .caption2) private var gap: CGFloat = 4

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
                    .font(.caption2.weight(.semibold))
                    .tracking(0.7)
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
