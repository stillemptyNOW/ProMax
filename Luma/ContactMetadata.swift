import Foundation

struct ContactLookupID: Identifiable {
    let id: Int
}

struct MaxContactMetadata {
    let id: Int
    let name: String?
    let registeredAt: Date?

    // Search only a complete explicit decimal user ID, not substrings or phone numbers.
    static func parseID(_ query: String) -> Int? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int(term), id > 0 else { return nil }
        return id
    }

    static func registrationDate(_ raw: Any?, now: Date = .now) -> Date? {
        guard let value = raw as? Int, value > 0 else { return nil }
        let date = Date(timeIntervalSince1970: Double(value) / 1000)
        return date <= now ? date : nil
    }

    static func exact(_ response: Fields, id: Int, now: Date = .now) -> Self? {
        guard id > 0, let contacts = response["contacts"] as? [Fields],
              let contact = contacts.first(where: { ($0["id"] as? Int) == id }) else { return nil }
        let labels = contact["names"] as? [Fields] ?? []
        let label = labels.first(where: { $0["type"] as? String == "ONEME" }) ?? labels.first
        let full = [label?["firstName"], label?["lastName"]].compactMap { $0 as? String }.joined(separator: " ")
        let name = (label?["name"] as? String ?? full).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(id: id, name: name.isEmpty ? nil : name,
                    registeredAt: registrationDate(contact["registrationTime"], now: now))
    }

    static func accepts(account: Int, generation: Int, currentAccount: Int, currentGeneration: Int, ready: Bool) -> Bool {
        ready && account > 0 && account == currentAccount && generation == currentGeneration
    }
}
