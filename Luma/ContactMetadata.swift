import Foundation

struct ContactLookupID: Identifiable {
    let id: Int
    let connection: NativeChatListConnectionScope
}

struct MaxContactMetadata {
    let id: Int
    let name: String?
    let registeredAt: Date?
    let phone: String?
    let about: String?

    // Search only a complete explicit decimal user ID, not substrings or phone numbers.
    static func parseID(_ query: String) -> Int? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int(term), id > 0 else { return nil }
        return id
    }

    static func registrationDate(_ raw: Any?, now: Date = .now) -> Date? {
        guard let raw, type(of:raw) == Int.self, let value = raw as? Int, value > 0 else { return nil }
        let date = Date(timeIntervalSince1970: Double(value) / 1000)
        return date <= now ? date : nil
    }

    // Only the explicit server value from the exact contact response.
    // No phone lookup, country inference, or expansion of masked strings.
    static func phoneText(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        let value: String
        if type(of:raw) == Int.self, let number = raw as? Int, number > 0 { value = String(number) }
        else if let text = raw as? String { value = text }
        else { return nil }
        let digits = value.hasPrefix("+") ? String(value.dropFirst()) : value
        guard (7...15).contains(digits.utf8.count), digits.first != "0",
              digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return "+" + digits
    }

    static func aboutText(_ raw: Any?) -> String? {
        guard let text = raw as? String else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 2048,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 9
              }) else { return nil }
        return value
    }

    static func exact(_ response: Fields, id: Int, now: Date = .now) -> Self? {
        guard id > 0, response["error"] == nil || response["error"] is NSNull,
              let contacts = response["contacts"] as? [Fields] else { return nil }
        let matching = contacts.filter {
            guard let raw = $0["id"], type(of:raw) == Int.self else { return false }
            return raw as? Int == id
        }
        guard matching.count == 1, let contact = matching.first else { return nil }
        let labels = contact["names"] as? [Fields] ?? []
        let label = labels.first(where: { $0["type"] as? String == "ONEME" }) ?? labels.first
        let full = [label?["firstName"], label?["lastName"]].compactMap { $0 as? String }.joined(separator: " ")
        let name = (label?["name"] as? String ?? full).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(id: id, name: name.isEmpty ? nil : name,
                    registeredAt: registrationDate(contact["registrationTime"], now: now),
                    phone: phoneText(contact["phone"]),
                    about: aboutText(contact["description"]) ?? aboutText(contact["about"]))
    }

    static func accepts(account: Int, generation: Int, currentAccount: Int, currentGeneration: Int, ready: Bool) -> Bool {
        ready && account > 0 && account == currentAccount && generation == currentGeneration
    }
}
