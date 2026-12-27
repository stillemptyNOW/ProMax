import Foundation

/// Only return live account data provided by the caller. Device-local notes
/// and contact handles are intentionally not a fallback for MAX identity.
enum NativeSettingsIdentity {
    static func trimmed(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in:.whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    static func initials(_ value:String?) -> String {
        guard let text = trimmed(value) else { return "" }
        return text.split(whereSeparator:{ $0.isWhitespace }).prefix(2)
            .compactMap(\.first).map { String($0).uppercased() }.joined()
    }
}

enum NativeSettingsHeaderMotion {
    static let headerHeight: CGFloat = 48
    static let controlSize: CGFloat = 44

    /// The fixed header is outside the scroll viewport. The hero is fully
    /// above the viewport at y <= 0. Require 18pt of visible hero before
    /// expanding again to keep the pinned title steady during small bounces.
    static func compact(current:Bool, heroBottomInScroll:CGFloat) -> Bool {
        guard heroBottomInScroll.isFinite else { return current }
        if current { return heroBottomInScroll < 18 }
        return heroBottomInScroll <= 0
    }
}
