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
    /// Hysteresis keeps the pinned title steady during small scroll bounces.
    static func compact(current:Bool, heroBottom:CGFloat) -> Bool {
        guard heroBottom.isFinite else { return current }
        if current { return heroBottom < 64 }
        return heroBottom <= 46
    }
}
