import Foundation

/// Shared dimensions for the native chat, without reading device model,
/// private window APIs or hardcoded screen bounds. All widths are in points.
enum NativeChatSurfaceMetrics {
    static let transcriptInset: CGFloat = 10
    static let composerControlDiameter: CGFloat = 44
    static let composerBaselineInset: CGFloat = 1
    static let composerMinimumHeight = composerControlDiameter + 2 * composerBaselineInset
    static let composerCornerRadius = composerMinimumHeight / 2
    static let composerOuterSpacing: CGFloat = 8
    static let composerInnerSpacing: CGFloat = 4
    static let composerInputLeading: CGFloat = 14
    static let composerInputVertical: CGFloat = 10

    static func viewportWidth(_ width: CGFloat, leading: CGFloat, trailing: CGFloat) -> CGFloat? {
        guard width.isFinite, leading.isFinite, trailing.isFinite,
              width > 0, leading >= 0, trailing >= 0, width > leading + trailing else { return nil }
        return max(1, floor(width - leading - trailing))
    }

    /// Keep a visible opposite-side gutter in both themes; let accessibility
    /// text use additional width, but cap the column on a large window.
    static func bubbleMaximumWidth(viewport: CGFloat?, regular: Bool, accessibility: Bool) -> CGFloat {
        guard let viewport, viewport.isFinite, viewport > 0 else { return regular ? 390 : 288 }
        let usable = max(1, viewport - 2 * transcriptInset)
        let opposite = min(42, usable * 0.25)
        let proportion: CGFloat = accessibility ? 0.88 : 0.76
        let cap: CGFloat = regular ? (accessibility ? 480 : 440) : (accessibility ? 400 : 360)
        return max(1, floor(min(cap, usable * proportion, usable - opposite)))
    }

    /// Separate metadata from message text in accessibility sizes, RTL
    /// layout, or common RTL text even in an LTR interface. Conservative:
    /// separate footer is harmless for mixed-script or neutral marks.
    static func separateMetadata(text: String, rightToLeft: Bool, accessibility: Bool) -> Bool {
        if rightToLeft || accessibility { return true }
        return text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) ||
                (0xFE70...0xFEFF).contains(v) || (0x1EE00...0x1EEFF).contains(v) ||
                v == 0x200F || v == 0x202B || v == 0x202E || v == 0x2067
        }
    }
}
