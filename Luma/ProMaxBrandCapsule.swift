import SwiftUI

/// Passive app-owned branding. It never relocates or draws inside the
/// system status bar / Dynamic Island, and never replaces a screen title.
struct ProMaxBrandCapsule: View {
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .caption2) private var typeScale: CGFloat = 1
    private var scale: CGFloat { min(max(typeScale, 1), 1.65) }

    var body: some View {
        HStack(spacing: 5 * scale) {
            // Mark has its own black background. Keep the actual original
            // white fox, not a template (which would turn it into a square).
            Image("Mark")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                // The original 256px Mark is inset: its white drawing
                // occupies about 76% × 83%, thus a 20pt image gives a
                // visibly 15–17pt fox at the default text size.
                .frame(width: 20 * scale, height: 20 * scale)
                .accessibilityHidden(true)
            Text("PROMAX")
                .font(.system(size: 13 * scale, weight: .bold).width(.condensed))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(width: 108 * scale, height: 26 * scale)
        .background(.black, in: Capsule())
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.26), lineWidth: 1 / max(displayScale, 1))
        }
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ProMax")
        .accessibilityIdentifier("promax-brand-capsule")
    }
}

#Preview("ProMax compact mark") {
    VStack(spacing: 24) {
        ProMaxBrandCapsule()
        ProMaxBrandCapsule().environment(\.dynamicTypeSize, .accessibility3)
    }
    .padding()
    .preferredColorScheme(.dark)
}
