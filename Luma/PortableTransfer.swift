import Foundation
import CoreFoundation

// Pure codecs only. Never fetch a URL or write preferences/history here.
enum TransferError: Error, Equatable {
    case malformed, tooLarge, unsupported, wrongAccount, conflictingDuplicate
}

enum NativeAppearance: String, CaseIterable, Hashable {
    case system, light, dark, oled

    init(storageValue: Int) {
        switch storageValue {
        case 1: self = .light
        case 2: self = .dark
        case 3: self = .oled
        default: self = .system
        }
    }

    var storageValue: Int {
        switch self {
        case .system: return 0
        case .light: return 1
        case .dark: return 2
        case .oled: return 3
        }
    }
}

// Device-local appearance preference. The ten IDs and source RGB values are
// the existing Flutter ProMax preset catalog, not user-supplied colors.
struct NativeThemeRGB: Equatable {
    let hex: UInt32
    var red: Double { Double((hex >> 16) & 255) / 255 }
    var green: Double { Double((hex >> 8) & 255) / 255 }
    var blue: Double { Double(hex & 255) / 255 }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    var luminance: Double {
        0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
    }
    func contrast(with background: Self) -> Double {
        (max(luminance,background.luminance) + 0.05) / (min(luminance,background.luminance) + 0.05)
    }

    // Adjust only toward black/white, returning the first contrast-safe sRGB
    // value. Pairs below use neutral app surfaces; 100 is a guaranteed bound.
    func adjusted(against background: Self, toward target: Self, minimum: Double) -> Self {
        if contrast(with:background) >= minimum { return self }
        func mix(_ a: Double, _ b: Double, _ t: Double) -> UInt32 {
            UInt32(((a + (b-a)*t)*255).rounded())
        }
        for step in 1...100 {
            let t = Double(step)/100
            let candidate = Self(hex:(mix(red,target.red,t)<<16) | (mix(green,target.green,t)<<8) | mix(blue,target.blue,t))
            if candidate.contrast(with:background) >= minimum { return candidate }
        }
        return target
    }
}

enum NativeThemePreset: String, CaseIterable, Hashable {
    case system, graphite, aurora, sunset, ocean, forest, neon, sakura, winter, night

    static let storageKey = "native.themePreset.v1"
    static func restore(_ raw: String?) -> Self { raw.flatMap(Self.init(rawValue:)) ?? .system }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .graphite: return "Графит"
        case .aurora: return "Аврора"
        case .sunset: return "Закат"
        case .ocean: return "Океан"
        case .forest: return "Лес"
        case .neon: return "Неон"
        case .sakura: return "Сакура"
        case .winter: return "Зима"
        case .night: return "Звёздная ночь"
        }
    }

    var accentHex: UInt32? {
        switch self {
        case .system: return nil
        case .graphite: return 0xE4E4EA
        case .aurora: return 0x7B5CFF
        case .sunset: return 0xFF6B4A
        case .ocean: return 0x1FA2FF
        case .forest: return 0x2E9E6B
        case .neon: return 0x00E5FF
        case .sakura: return 0xFF8FB8
        case .winter: return 0x8EC5FF
        case .night: return 0x5B6CFF
        }
    }

    var previewHex: [UInt32] {
        switch self {
        case .system: return [0x8C9EFF,0x4DB6AC]
        case .graphite: return [0x2A2C33,0x050506]
        case .aurora: return [0x7B5CFF,0x22D3EE]
        case .sunset: return [0xFF7A45,0xFF3D8B]
        case .ocean: return [0x1FA2FF,0x12D8FA]
        case .forest: return [0x2E9E6B,0x0B3D2E]
        case .neon: return [0x00E5FF,0xFF00C8]
        case .sakura: return [0xFF8FB8,0xC2185B]
        case .winter: return [0x8EC5FF,0x2F5FB8]
        case .night: return [0x1B1F4B,0x000000]
        }
    }

    // Dynamic foreground and button fill are different roles: a luminous
    // dark-mode accent is not a suitable background for white caption text.
    func foreground(dark: Bool, highContrast: Bool = false) -> NativeThemeRGB? {
        guard let accentHex else { return nil }
        let background = NativeThemeRGB(hex:dark ? 0x1C1C1E : 0xF2F2F7)
        return NativeThemeRGB(hex:accentHex).adjusted(against:background,
            toward:NativeThemeRGB(hex:dark ? 0xFFFFFF : 0x000000),minimum:highContrast ? 7 : 4.5)
    }
    func whiteTextFill(highContrast: Bool = false) -> NativeThemeRGB? {
        guard let accentHex else { return nil }
        return NativeThemeRGB(hex:accentHex).adjusted(against:NativeThemeRGB(hex:0xFFFFFF),
            toward:NativeThemeRGB(hex:0x000000),minimum:highContrast ? 7 : 4.5)
    }
}

struct NativeSettingsPatch: Equatable {
    var showGreeting: Bool? = nil
    var confirmFirst: Bool? = nil
    var confirmCalls: Bool? = nil
    var appearance: NativeAppearance? = nil
    var themePreset: NativeThemePreset? = nil

    fileprivate var fields: [String: Any] {
        var result: [String: Any] = [:]
        if let showGreeting { result["showGreeting"] = showGreeting }
        if let confirmFirst { result["confirmFirst"] = confirmFirst }
        if let confirmCalls { result["confirmCalls"] = confirmCalls }
        if let appearance { result["appearance"] = appearance.rawValue }
        if let themePreset { result["themePreset"] = themePreset.rawValue }
        return result
    }
}

struct NativeSettingsPreview: Equatable {
    let patch: NativeSettingsPatch
    // UI must disclose these before applying; they are never applied.
    let skipped: [String]
}

private enum TransferJSON {
    static func object(_ data: Data, limit: Int, exactVersion: String? = nil) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= limit else { throw TransferError.tooLarge }
        // Reject excessive nesting and duplicate/escaped object keys before either
        // platform's JSON parser sees input. Transfer schemas use ASCII keys only.
        var scanner = Scanner(bytes: Array(data), exactVersion: exactVersion)
        try scanner.value(0)
        scanner.space()
        guard scanner.i == scanner.bytes.count,
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TransferError.malformed
        }
        return value
    }

    static func encode(_ fields: [String: Any], limit: Int) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= limit else { throw TransferError.tooLarge }
        return data
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    static func number(_ value: Any?) -> NSNumber? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n
    }

    static func isVersionOne(_ value: Any?) -> Bool {
        number(value)?.doubleValue == 1
    }

    private struct Scanner {
        let bytes: [UInt8]
        let exactVersion: String?
        var i = 0
        var next: UInt8? { i < bytes.count ? bytes[i] : nil }
        mutating func space() { while let b = next, [9,10,13,32].contains(b) { i += 1 } }
        mutating func take(_ b: UInt8) -> Bool {
            space()
            guard next == b else { return false }
            i += 1
            return true
        }
        mutating func expect(_ b: UInt8) throws { guard take(b) else { throw TransferError.malformed } }
        mutating func string(key: Bool) throws -> String {
            try expect(34)
            let start = i
            while let b = next {
                i += 1
                if b == 34 {
                    if key { return String(decoding: bytes[start..<(i-1)], as: UTF8.self) }
                    return ""
                }
                guard b >= 32 else { throw TransferError.malformed }
                if key {
                    guard (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 95 else {
                        throw TransferError.malformed
                    }
                } else if b == 92 {
                    guard let e = next else { throw TransferError.malformed }
                    i += 1
                    if e == 117 {
                        for _ in 0..<4 {
                            guard let h = next, (48...57).contains(h) || (65...70).contains(h) || (97...102).contains(h) else { throw TransferError.malformed }
                            i += 1
                        }
                    } else if ![34,92,47,98,102,110,114,116].contains(e) { throw TransferError.malformed }
                }
            }
            throw TransferError.malformed
        }
        mutating func value(_ depth: Int) throws {
            guard depth <= 8 else { throw TransferError.malformed }
            space()
            switch next ?? 0 {
            case 123:
                i += 1
                var keys = Set<String>()
                if take(125) { return }
                repeat {
                    let key = try string(key: true)
                    guard !key.isEmpty, key.utf8.count <= 64, keys.count < 64, keys.insert(key).inserted else { throw TransferError.malformed }
                    try expect(58)
                    space()
                    let start = i
                    try value(depth + 1)
                    // Foundation can round a fractional version to 1 or 2.
                    if depth == 0, key == "version", let exactVersion,
                       !bytes[start..<i].elementsEqual(exactVersion.utf8) { throw TransferError.malformed }
                } while take(44)
                try expect(125)
            case 91:
                i += 1
                if take(93) { return }
                var count = 0
                repeat {
                    count += 1
                    guard count <= DeletedArchiveCodec.maxRecords else { throw TransferError.tooLarge }
                    try value(depth+1)
                } while take(44)
                try expect(93)
            case 34: _ = try string(key: false)
            default:
                // JSONSerialization checks the token's grammar; do not allow
                // permissive parser extensions such as comments or unquoted keys.
                let start = i
                while let b = next, ![9,10,13,32,44,93,125].contains(b) { i += 1 }
                guard start < i, i-start <= 64 else { throw TransferError.malformed }
                let token = String(decoding: bytes[start..<i], as: UTF8.self)
                guard ["true","false","null"].contains(token) ||
                    token.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) == (token.startIndex..<token.endIndex) else {
                    throw TransferError.malformed
                }
            }
        }
    }
}

enum NativeSettingsLink {
    static let maxLength = 16_384
    private static let prefixes = ["https://proma-x.xyz/settings#", "https://boriskino.qd.je/settings#", "promax://settings#"]

    static func encode(_ settings: NativeSettingsPatch) throws -> String {
        guard !settings.fields.isEmpty else { throw TransferError.malformed }
        // Keep existing v1 links readable by older native clients. OLED is a
        // new capability and must not be silently mapped to ordinary dark.
        let version = settings.themePreset != nil ? 3 : (settings.appearance == .oled ? 2 : 1)
        let bytes = try TransferJSON.encode(["format":"ProMaxNativeSettings", "version":version, "settings":settings.fields], limit:maxLength)
        let link = prefixes[0] + "native\(version)." + base64url(bytes)
        guard link.utf8.count <= maxLength else { throw TransferError.tooLarge }
        return link
    }

    static func preview(_ link: String, supportsAppearance: Bool) throws -> NativeSettingsPreview {
        try preview(link, supportedAppearances: supportsAppearance ? Set(NativeAppearance.allCases) : [],
                    supportedThemePresets:supportsAppearance ? Set(NativeThemePreset.allCases) : [])
    }

    static func preview(_ link: String, supportedAppearances: Set<NativeAppearance>,
                        supportedThemePresets: Set<NativeThemePreset> = Set(NativeThemePreset.allCases)) throws -> NativeSettingsPreview {
        guard link.utf8.count <= maxLength else { throw TransferError.tooLarge }
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = prefixes.first(where: { trimmed.hasPrefix($0) }) else { throw TransferError.unsupported }
        let fragment = String(trimmed.dropFirst(prefix.count))
        let nativeVersion = fragment.hasPrefix("native1.") ? 1 : fragment.hasPrefix("native2.") ? 2 : fragment.hasPrefix("native3.") ? 3 : 0
        guard nativeVersion != 0 || fragment.hasPrefix("v1.") else { throw TransferError.unsupported }
        let payload = String(fragment.dropFirst(nativeVersion != 0 ? 8 : 3))
        guard !payload.isEmpty, payload.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              let bytes = Data(base64Encoded: payload.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/") + String(repeating:"=",count:(4-payload.count%4)%4)), base64url(bytes) == payload else { throw TransferError.malformed }
        let document = try TransferJSON.object(bytes, limit:maxLength, exactVersion:String(max(nativeVersion,1)))
        guard let settings = document["settings"] as? [String: Any], !settings.isEmpty else { throw TransferError.malformed }
        if nativeVersion == 0 { return try legacy(document, settings, supportedAppearances:supportedAppearances, supportedThemePresets:supportedThemePresets) }
        guard Set(document.keys) == ["format","version","settings"],
              document["format"] as? String == "ProMaxNativeSettings" else { throw TransferError.malformed }
        // Versions 1 and 2 retain their exact prior meaning. Version 3
        // requires a named theme; it can also carry OLED or other old fields.
        guard (nativeVersion == 3) == (settings["themePreset"] != nil),
              nativeVersion == 3 || ((nativeVersion == 2) == (settings["appearance"] as? String == "oled")) else { throw TransferError.unsupported }
        var result = NativeSettingsPatch()
        var skipped: [String] = []
        for (key,value) in settings {
            switch key {
            case "showGreeting", "confirmFirst", "confirmCalls":
                guard let enabled = TransferJSON.bool(value) else { throw TransferError.malformed }
                switch key {
                case "showGreeting": result.showGreeting = enabled
                case "confirmFirst": result.confirmFirst = enabled
                default: result.confirmCalls = enabled
                }
            case "appearance":
                guard let raw = value as? String, let appearance = NativeAppearance(rawValue:raw) else { throw TransferError.malformed }
                if supportedAppearances.contains(appearance) { result.appearance = appearance }
                else { skipped.append(key) }
            case "themePreset":
                guard let raw = value as? String, let preset = NativeThemePreset(rawValue:raw) else { throw TransferError.malformed }
                if supportedThemePresets.contains(preset) { result.themePreset = preset }
                else { skipped.append(key) }
            default: throw TransferError.unsupported
            }
        }
        guard !result.fields.isEmpty else { throw TransferError.unsupported }
        return NativeSettingsPreview(patch:result, skipped:skipped.sorted())
    }

    // Only exact old portable appearance identifiers map to native values.
    // Do not fetch a server link, import arbitrary colors/glass/effects, or
    // infer a color mode from a preset alone. Explicit app_amoled remains
    // supported only with explicit dark mode, just as in v1/v2 clients.
    private static func legacy(_ document: [String: Any], _ settings: [String: Any], supportedAppearances: Set<NativeAppearance>, supportedThemePresets: Set<NativeThemePreset>) throws -> NativeSettingsPreview {
        let keys = Set(settings.keys)
        guard Set(document.keys) == ["format","version","settings"], document["format"] as? String == "ProMax",
              !keys.isEmpty, keys.isSubset(of:["app_theme_mode","app_amoled","promax_theme_preset"]),
              !keys.contains("app_amoled") || keys.contains("app_theme_mode") else { throw TransferError.unsupported }
        var result = NativeSettingsPatch()
        if keys.contains("app_theme_mode") {
            guard let raw = settings["app_theme_mode"] as? String, var appearance = NativeAppearance(rawValue:raw), appearance != .oled else { throw TransferError.unsupported }
            if keys.contains("app_amoled") {
                guard let enabled = TransferJSON.bool(settings["app_amoled"]), !enabled || appearance == .dark else { throw TransferError.unsupported }
                if enabled { appearance = .oled }
            }
            guard supportedAppearances.contains(appearance) else { throw TransferError.unsupported }
            result.appearance = appearance
        }
        if keys.contains("promax_theme_preset") {
            guard let raw = settings["promax_theme_preset"] as? String, let preset = NativeThemePreset(rawValue:raw), supportedThemePresets.contains(preset) else { throw TransferError.unsupported }
            result.themePreset = preset
        }
        guard !result.fields.isEmpty else { throw TransferError.unsupported }
        return NativeSettingsPreview(patch:result, skipped:[])
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
}

// This is the plaintext payload INSIDE a future authenticated encrypted archive.
// Do not save or share encodeForEncryption() output as the export file.
// Matching accountId is validation only, not authentication.
struct DeletedArchiveRecord: Equatable {
    let accountId: String
    let chatId: String
    let messageId: String
    let senderId: String
    let time: String
    let text: String

    fileprivate var key: Key { Key(chat:chatId, message:messageId) }
    fileprivate struct Key: Hashable { let chat: String; let message: String }
    fileprivate var fields: [String: Any] {
        ["accountId":accountId, "chatId":chatId, "messageId":messageId, "senderId":senderId,
         "time":time, "text":text, "deleted":true]
    }
}

struct DeletedArchivePayload: Equatable {
    let accountId: String
    let messages: [DeletedArchiveRecord]
}

enum DeletedArchiveCodec {
    static let maxBytes = 16*1024*1024
    static let maxRecords = 10_000
    static let maxTextBytes = 32_768

    private static func positive(_ value: String) -> Bool {
        guard let number = Int64(value), number > 0 else { return false }
        return String(number) == value
    }

    private static func valid(_ row: DeletedArchiveRecord, account: String) -> Bool {
        // Own deleted messages are never valid archive records. This is only
        // a structural exclusion; v1 does not prove receipt or protection.
        guard row.accountId == account, positive(row.senderId), row.senderId != account,
              let chat = Int64(row.chatId), chat != 0, String(chat) == row.chatId,
              positive(row.time), let time = Int64(row.time), time <= 253_402_300_799_999,
              !row.messageId.isEmpty, row.messageId.utf8.count <= 128,
              row.messageId.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              row.text.utf8.count <= maxTextBytes, !row.text.utf8.contains(0) else { return false }
        return true
    }

    private static func checked(_ payload: DeletedArchivePayload, currentAccount: String) throws -> DeletedArchivePayload {
        guard positive(currentAccount), payload.accountId == currentAccount else { throw TransferError.wrongAccount }
        guard payload.messages.count <= maxRecords else { throw TransferError.tooLarge }
        var seen: [DeletedArchiveRecord.Key: DeletedArchiveRecord] = [:]
        var result: [DeletedArchiveRecord] = []
        var textBytes = 0
        for row in payload.messages {
            guard valid(row, account:currentAccount) else { throw TransferError.malformed }
            if let existing = seen[row.key] {
                guard existing == row else { throw TransferError.conflictingDuplicate }
            } else {
                textBytes += row.text.utf8.count
                guard textBytes <= maxBytes else { throw TransferError.tooLarge }
                seen[row.key] = row
                result.append(row)
            }
        }
        return DeletedArchivePayload(accountId: currentAccount, messages:result)
    }

    static func encodeForEncryption(_ payload: DeletedArchivePayload, currentAccount: String) throws -> Data {
        let validated = try checked(payload,currentAccount:currentAccount)
        return try TransferJSON.encode(["format":"ProMaxDeletedPayload","version":1,"accountId":validated.accountId,
                                        "messages":validated.messages.map(\.fields)], limit:maxBytes)
    }

    static func decodeAfterDecryption(_ data: Data, currentAccount: String) throws -> DeletedArchivePayload {
        let root = try TransferJSON.object(data,limit:maxBytes)
        guard Set(root.keys) == ["format","version","accountId","messages"],
              root["format"] as? String == "ProMaxDeletedPayload", TransferJSON.isVersionOne(root["version"]),
              let account = root["accountId"] as? String else { throw TransferError.malformed }
        guard positive(currentAccount), account == currentAccount else { throw TransferError.wrongAccount }
        guard let rows = root["messages"] as? [[String:Any]], rows.count <= maxRecords else { throw TransferError.malformed }
        let records = try rows.map { row -> DeletedArchiveRecord in
            guard Set(row.keys) == ["accountId","chatId","messageId","senderId","time","text","deleted"],
                  TransferJSON.bool(row["deleted"]) == true,
                  let owner = row["accountId"] as? String, let chat = row["chatId"] as? String,
                  let id = row["messageId"] as? String, let sender = row["senderId"] as? String,
                  let time = row["time"] as? String, let text = row["text"] as? String else { throw TransferError.malformed }
            return DeletedArchiveRecord(accountId:owner,chatId:chat,messageId:id,senderId:sender,time:time,text:text)
        }
        return try checked(DeletedArchivePayload(accountId:account,messages:records),currentAccount:currentAccount)
    }

    // Re-check the active account at commit time, before any storage write.
    // Conflicting records in existing local history always win.
    static func merged(_ existing: DeletedArchivePayload, _ incoming: DeletedArchivePayload, currentAccount: String) throws -> (payload: DeletedArchivePayload, added: Int) {
        let local = try checked(existing,currentAccount:currentAccount)
        let imported = try checked(incoming,currentAccount:currentAccount)
        var keys = Set(local.messages.map(\.key))
        let additions = imported.messages.filter { keys.insert($0.key).inserted }
        let result = DeletedArchivePayload(accountId:currentAccount,messages:local.messages+additions)
        _ = try encodeForEncryption(result,currentAccount:currentAccount)
        return (result, additions.count)
    }
}
