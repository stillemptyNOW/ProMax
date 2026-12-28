import Foundation

enum NativeLinkPreview {
    static let key = "promax.linkCards.v1"
    static let defaultValue = true

    static func canRequest(_ url: URL, enabled: Bool, active: Bool, fixture: Bool) -> Bool {
        enabled && active && !fixture && url.scheme == "https" &&
        url.user == nil && url.password == nil && url.host?.isEmpty == false
    }
}
