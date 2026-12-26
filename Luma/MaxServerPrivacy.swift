import Foundation
import CoreFoundation

// The old ProMax client uses MAX CONFIG=22, login config.user, and NOTIF_CONFIG=134.
// This is an offline codec/state model, not an API client. Never infer a setting
// from a missing field or advertise account-wide guarantees based on a toggle.
struct MaxServerPrivacy {
    static let configOpcode = 22
    static let updateOpcode = 134

    struct Scope: Equatable {
        let accountID: Int
        let generation: Int

        init?(accountID: Int, generation: Int) {
            guard accountID > 0, generation >= 0 else { return nil }
            self.accountID = accountID
            self.generation = generation
        }
    }

    enum Audience: String, Equatable { case all = "ALL", contacts = "CONTACTS", nobody = "NOBODY" }
    enum Delivery: String, Equatable { case on = "ON", off = "OFF" }
    enum Sound: String, Equatable { case standard = "oki.aiff", silent = "" }
    enum Value: Equatable {
        case flag(Bool)
        case audience(Audience)
        case delivery(Delivery)
        case sound(Sound)

        fileprivate var wire: Any {
            switch self {
            case .flag(let value): return value
            case .audience(let value): return value.rawValue
            case .delivery(let value): return value.rawValue
            case .sound(let value): return value.rawValue
            }
        }
    }

    enum Field: Equatable {
        case unknown // No current server value.
        case unsupported // Server gave an unrecognized/malformed value.
        case known(Value)
    }

    enum Key: String, CaseIterable {
        case incomingCalls = "INCOMING_CALL"
        case chatInvites = "CHATS_INVITE"
        case phoneSearch = "SEARCH_BY_PHONE"
        case phoneVisibility = "PHONE_NUMBER_PRIVACY"
        case hiddenPresence = "HIDDEN"
        case showReadMarks = "SHOW_READ_MARK"
        case safeContent = "CONTENT_LEVEL_ACCESS"
        case safeMode = "SAFE_MODE"
        case safeModeWithoutPIN = "SAFE_MODE_NO_PIN"
        case pushDetails = "PUSH_DETAILS"
        case chatNotifications = "CHATS_PUSH_NOTIFICATION"
        case callNotifications = "M_CALL_PUSH_NOTIFICATION"
        case newContactNotifications = "PUSH_NEW_CONTACTS"
        case pushSound = "PUSH_SOUND"
        case chatPushSound = "CHATS_PUSH_SOUND"
        case alternateKeyboard = "ALT_KEYBOARD"
        case unsafeFiles = "UNSAFE_FILES"
        case audioTranscription = "AUDIO_TRANSCRIPTION_ENABLED"

        // These switches in old ProMax explicitly warned that MAX may reject them.
        var experimental: Bool {
            switch self {
            case .showReadMarks, .alternateKeyboard, .unsafeFiles, .audioTranscription: return true
            default: return false
            }
        }

        fileprivate var lockedBySafeMode: Bool {
            switch self {
            case .incomingCalls, .chatInvites, .phoneSearch, .safeContent: return true
            default: return false
            }
        }

        fileprivate var compoundOnly: Bool {
            switch self {
            case .safeMode, .safeModeWithoutPIN, .pushSound, .chatPushSound: return true
            default: return false
            }
        }

        func accepts(_ value: Value) -> Bool {
            switch (self, value) {
            case (.incomingCalls, .audience(let audience)),
                 (.chatInvites, .audience(let audience)),
                 (.phoneSearch, .audience(let audience)):
                return audience != .nobody
            case (.phoneVisibility, .audience):
                return true
            case (.chatNotifications, .delivery), (.callNotifications, .delivery):
                return true
            case (.pushSound, .sound), (.chatPushSound, .sound):
                return true
            case (.hiddenPresence, .flag), (.showReadMarks, .flag), (.safeContent, .flag),
                 (.safeMode, .flag), (.safeModeWithoutPIN, .flag), (.pushDetails, .flag),
                 (.newContactNotifications, .flag), (.alternateKeyboard, .flag),
                 (.unsafeFiles, .flag), (.audioTranscription, .flag):
                return true
            default:
                return false
            }
        }

        fileprivate func decode(_ raw: Any) -> Field {
            let value: Value?
            switch self {
            case .incomingCalls, .chatInvites, .phoneSearch, .phoneVisibility:
                value = (raw as? String).flatMap(Audience.init(rawValue:)).map(Value.audience)
            case .chatNotifications, .callNotifications:
                value = (raw as? String).flatMap(Delivery.init(rawValue:)).map(Value.delivery)
            case .pushSound, .chatPushSound:
                value = (raw as? String).flatMap(Sound.init(rawValue:)).map(Value.sound)
            default:
                // JSON Bool is NSNumber too; numeric 0/1 is not an authoritative Bool.
                if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    value = .flag(number.boolValue)
                } else {
                    value = nil
                }
            }
            guard let value, accepts(value) else { return .unsupported }
            return .known(value)
        }
    }

    enum PolicyError: Error, Equatable {
        case unsupportedSetting
        case invalidChoice
        case confirmationRequired
        case safeModeActiveOrUnknown
        case staleOperation
        case unconfirmed
    }

    struct Mutation {
        fileprivate let scope: Scope
        fileprivate let revision: UUID
        fileprivate let expected: [Key: Value]

        var payload: Fields {
            var user: Fields = [:]
            for (key, value) in expected { user[key.rawValue] = value.wire }
            return ["settings": ["user": user] as Fields]
        }
    }

    let scope: Scope
    private var fields: [Key: Field] = [:]
    private var revision = UUID()

    init(scope: Scope, login: Fields) {
        self.scope = scope
        if let config = login["config"] as? Fields, let user = config["user"] as? Fields {
            merge(user)
        }
    }

    func field(_ key: Key) -> Field { fields[key] ?? .unknown }

    // Merge only known keys supplied in a server update. Omitted keys are not
    // changed; invalid supplied values become unsupported rather than retaining
    // a misleading old value. Unknown keys are never written back to MAX.
    @discardableResult
    mutating func applyNotification(_ payload: Fields, scope current: Scope) -> Bool {
        guard current == scope else { return false }
        let user: Fields?
        if let config = payload["config"] as? Fields {
            user = config["user"] as? Fields
        } else {
            user = payload["user"] as? Fields
        }
        guard let user, merge(user) else { return false }
        revision = UUID()
        return true
    }

    func makeChange(_ key: Key, value: Value, confirmed: Bool = false) throws -> Mutation {
        guard !key.compoundOnly, key.accepts(value) else { throw PolicyError.invalidChoice }
        if key.lockedBySafeMode && field(.safeMode) != .known(.flag(false)) {
            throw PolicyError.safeModeActiveOrUnknown
        }
        // Hiding presence is reciprocal according to the existing MAX UI.
        let warning = key.experimental || (key == .hiddenPresence && value == .flag(true))
        return try plan([key: value], needsConfirmation: warning, confirmed: confirmed)
    }

    func makeSafeMode(_ enabled: Bool, confirmed: Bool) throws -> Mutation {
        let change: [Key: Value] = enabled ? [
            .incomingCalls: .audience(.contacts), .phoneSearch: .audience(.contacts),
            .chatInvites: .audience(.contacts), .safeContent: .flag(true),
            .safeMode: .flag(true), .safeModeWithoutPIN: .flag(true)
        ] : [.safeMode: .flag(false), .safeModeWithoutPIN: .flag(false)]
        // Disabling safe mode never restores relaxed visibility or call settings.
        return try plan(change, needsConfirmation: true, confirmed: confirmed)
    }

    func makeSounds(_ sound: Sound, confirmed: Bool) throws -> Mutation {
        try plan([.pushSound: .sound(sound), .chatPushSound: .sound(sound)],
                 needsConfirmation: true, confirmed: confirmed)
    }

    // The transport must serialize one mutation at a time; capture this scope
    // before await, revalidate the session/generation after await, then pass
    // the actual CONFIG response. Missing/mismatched ACK cannot prove success.
    // On staleOperation, refresh from the next authoritative login/config instead
    // of trusting the old snapshot to represent current server state.
    mutating func acceptAcknowledgement(_ response: Fields, for mutation: Mutation,
                                        scope current: Scope) throws {
        guard current == scope, mutation.scope == scope, mutation.revision == revision else {
            throw PolicyError.staleOperation
        }
        guard let user = response["user"] as? Fields,
              mutation.expected.allSatisfy({ key, value in
                  guard let raw = user[key.rawValue] else { return false }
                  return key.decode(raw) == .known(value)
              }) else {
            invalidate(mutation)
            throw PolicyError.unconfirmed
        }
        _ = merge(user)
        revision = UUID()
    }

    // Call on transport errors/timeouts without a conclusive response. The
    // affected settings remain unknown until the next authoritative refresh.
    @discardableResult
    mutating func markUnconfirmed(_ mutation: Mutation, scope current: Scope) -> Bool {
        guard current == scope, mutation.scope == scope, mutation.revision == revision else { return false }
        invalidate(mutation)
        return true
    }

    private func plan(_ expected: [Key: Value], needsConfirmation: Bool,
                      confirmed: Bool) throws -> Mutation {
        for (key, value) in expected {
            guard key.accepts(value) else { throw PolicyError.invalidChoice }
            guard case .known = field(key) else { throw PolicyError.unsupportedSetting }
        }
        guard !needsConfirmation || confirmed else { throw PolicyError.confirmationRequired }
        return Mutation(scope: scope, revision: revision, expected: expected)
    }

    @discardableResult
    private mutating func merge(_ user: Fields) -> Bool {
        var changed = false
        for (rawKey, rawValue) in user {
            guard let key = Key(rawValue: rawKey) else { continue }
            fields[key] = key.decode(rawValue)
            changed = true
        }
        return changed
    }

    private mutating func invalidate(_ mutation: Mutation) {
        for key in mutation.expected.keys { fields[key] = .unknown }
        revision = UUID()
    }
}
