import Foundation
import CryptoKit
import Security

// A read-only local display snapshot. It never contains token, pending send,
// attachment URL, plugin data, delayed message, sender key or local credential.
struct CachedHistoryLine: Equatable {
    let id: String
    let time: Int64
    let sender: Int64
    let text: String
    let quote: String
}

struct CachedHistoryRoom: Equatable {
    let id: Int64
    let title: String
    let preview: String
    let time: Int64
    let messages: [CachedHistoryLine]

    // Current authorized server page wins for matching IDs; absence from a
    // partial page is NOT deletion. Caller must honor its session generation,
    // live edit/delete ordering, and authoritative access/deletion events.
    func merging(_ page: [CachedHistoryLine], removed: Set<String> = []) throws -> Self {
        var merged = [String: CachedHistoryLine]()
        for line in messages { guard merged.updateValue(line, forKey: line.id) == nil else { throw OfflineHistoryError.invalid } }
        var seen = Set<String>()
        for line in page {
            guard seen.insert(line.id).inserted else { throw OfflineHistoryError.invalid }
            merged[line.id] = line
        }
        for id in removed { merged.removeValue(forKey: id) }
        let sorted = merged.values.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
        // A confirmed removal can invalidate the most recent preview. Never
        // resurrect preview text from a deleted message.
        let latestRemoved = !removed.isEmpty
        let latest = sorted.last
        let advance = (latest.map { $0.time >= time } ?? false) || latestRemoved
        return Self(id: id, title: title, preview: advance ? latest?.text ?? "" : preview,
                    time: advance ? latest?.time ?? 0 : time, messages: sorted)
    }
}

struct CachedHistorySnapshot: Equatable {
    let account: Int64
    let savedAt: Int64
    let rooms: [CachedHistoryRoom]
}

enum OfflineHistoryError: Error, Equatable { case invalid, tooLarge, wrongAccount, missingKey, storage }

// Fixed version, bounded lengths/counts, integers in big-endian byte order.
// No generic serialization of remote/untrusted objects. Never share/export this cache.
enum OfflineHistoryCodec {
    static let maxBytes = 8 * 1024 * 1024
    static let maxRooms = 512
    static let maxLines = 500
    static let maxText = 64 * 1024
    private static let magic = Int64(0x504d4831) // PMH1

    static func encode(_ snapshot: CachedHistorySnapshot, account: Int64) throws -> Data {
        guard account > 0, snapshot.account == account else { throw OfflineHistoryError.wrongAccount }
        guard snapshot.savedAt > 0, snapshot.rooms.count <= maxRooms else { throw OfflineHistoryError.invalid }
        var out = Writer()
        try out.int(magic); try out.int(account); try out.int(snapshot.savedAt); try out.int(Int64(snapshot.rooms.count))
        var rooms = Set<Int64>()
        for room in snapshot.rooms {
            guard room.id != 0, rooms.insert(room.id).inserted, room.time >= 0, room.messages.count <= maxLines else { throw OfflineHistoryError.invalid }
            try out.int(room.id); try out.text(room.title, 4096); try out.text(room.preview, maxText)
            try out.int(room.time); try out.int(Int64(room.messages.count))
            var ids = Set<String>()
            for line in room.messages {
                guard !line.id.isEmpty, ids.insert(line.id).inserted, line.time > 0, line.sender >= 0 else { throw OfflineHistoryError.invalid }
                try out.text(line.id, 128); try out.int(line.time); try out.int(line.sender)
                try out.text(line.text, maxText); try out.text(line.quote, maxText)
            }
        }
        return out.data
    }

    static func decode(_ data: Data, account: Int64) throws -> CachedHistorySnapshot {
        guard data.count <= maxBytes else { throw OfflineHistoryError.tooLarge }
        var r = Reader(data: data)
        guard try r.int() == magic else { throw OfflineHistoryError.invalid }
        guard account > 0, try r.int() == account else { throw OfflineHistoryError.wrongAccount }
        let savedAt = try r.int(); guard savedAt > 0 else { throw OfflineHistoryError.invalid }
        var rooms = [CachedHistoryRoom]()
        var roomIDs = Set<Int64>()
        for _ in 0..<(try r.count(maxRooms)) {
            let id = try r.int(), title = try r.text(4096), preview = try r.text(maxText), time = try r.int()
            guard id != 0, roomIDs.insert(id).inserted, time >= 0 else { throw OfflineHistoryError.invalid }
            var lines = [CachedHistoryLine](), ids = Set<String>()
            for _ in 0..<(try r.count(maxLines)) {
                let key = try r.text(128), timestamp = try r.int(), sender = try r.int()
                guard !key.isEmpty, ids.insert(key).inserted, timestamp > 0, sender >= 0 else { throw OfflineHistoryError.invalid }
                lines.append(try CachedHistoryLine(id: key, time: timestamp, sender: sender, text: r.text(maxText), quote: r.text(maxText)))
            }
            rooms.append(CachedHistoryRoom(id: id, title: title, preview: preview, time: time, messages: lines))
        }
        guard r.offset == data.count else { throw OfflineHistoryError.invalid }
        return CachedHistorySnapshot(account: account, savedAt: savedAt, rooms: rooms)
    }

    private struct Writer {
        var data = Data()
        mutating func int(_ v: Int64) throws {
            guard data.count <= maxBytes - 8 else { throw OfflineHistoryError.tooLarge }
            var bits = v.bigEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        mutating func text(_ v: String, _ limit: Int) throws {
            let n = v.utf8.count
            guard n <= limit else { throw OfflineHistoryError.tooLarge }
            try int(Int64(n))
            guard data.count <= maxBytes - n else { throw OfflineHistoryError.tooLarge }
            data.append(contentsOf: v.utf8)
        }
    }

    private struct Reader {
        let data: Data
        var offset = 0
        mutating func int() throws -> Int64 {
            guard offset <= data.count - 8 else { throw OfflineHistoryError.invalid }
            var bits: UInt64 = 0
            let start = data.startIndex + offset
            for b in data[start..<(start + 8)] { bits = (bits << 8) | UInt64(b) }
            offset += 8
            return Int64(bitPattern: bits)
        }
        mutating func count(_ limit: Int) throws -> Int {
            let v = try int()
            guard v >= 0, v <= Int64(limit) else { throw OfflineHistoryError.invalid }
            return Int(v)
        }
        mutating func text(_ limit: Int) throws -> String {
            let n = try count(limit)
            guard offset <= data.count - n else { throw OfflineHistoryError.invalid }
            let start = data.startIndex + offset
            guard let value = String(bytes: data[start..<(start + n)], encoding: .utf8) else { throw OfflineHistoryError.invalid }
            offset += n
            return value
        }
    }
}

enum OfflineHistoryCipher {
    static let maxSealed = OfflineHistoryCodec.maxBytes + 28
    static func aad(_ account: Int64) -> Data { Data("ProMax/local/history/v1/account.\(account)".utf8) }
    static func seal(_ snapshot: CachedHistorySnapshot, account: Int64, key: SymmetricKey) throws -> Data {
        let plain = try OfflineHistoryCodec.encode(snapshot, account: account)
        let box = try AES.GCM.seal(plain, using: key, authenticating: aad(account))
        guard let combined = box.combined else { throw OfflineHistoryError.storage }
        return combined
    }
    static func open(_ data: Data, account: Int64, key: SymmetricKey) throws -> CachedHistorySnapshot {
        guard account > 0, (28...maxSealed).contains(data.count) else { throw OfflineHistoryError.invalid }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: aad(account))
        return try OfflineHistoryCodec.decode(plain, account: account)
    }
}

// Only construct/call from a current verified account scope; the session/UI
// adapter must check epoch again after I/O. Use a serial background executor.
// This store cannot discover or authorize accounts and never touches sync state.
final class OfflineHistoryStore {
    private static let lock = NSLock()
    private let account: Int64
    init(account: Int64) throws {
        guard account > 0 else { throw OfflineHistoryError.wrongAccount }
        self.account = account
    }
    private func path() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("LocalHistory-v1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        try folder.setResourceValues(noBackup)
        return folder.appendingPathComponent("account-\(account).enc")
    }
    private func key(create: Bool) throws -> SymmetricKey {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.stillemptynow.promax.history.v1", kSecAttrAccount as String: String(account)]
        var query = q
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
            guard let bytes = item as? Data, bytes.count == 32 else { throw OfflineHistoryError.missingKey }
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound, create else { throw OfflineHistoryError.missingKey }
        let secret = SymmetricKey(size: .bits256)
        var attrs = q
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecValueData as String] = secret.withUnsafeBytes { Data($0) }
        guard SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess else { throw OfflineHistoryError.storage }
        return secret
    }
    func read() throws -> CachedHistorySnapshot? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try readLocked(try path())
    }
    private func readLocked(_ url: URL) throws -> CachedHistorySnapshot? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // Bounded before decryption. Wrong key, account or damaged data throws,
        // never becomes a blank replacement snapshot.
        let data = try file.read(upToCount: OfflineHistoryCipher.maxSealed + 1) ?? Data()
        return try OfflineHistoryCipher.open(data, account: account, key: key(create: false))
    }
    func save(_ snapshot: CachedHistorySnapshot) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard snapshot.account == account else { throw OfflineHistoryError.wrongAccount }
        let url = try path()
        let prior = try readLocked(url)
        // Do not overwrite unreadable state or a newer queued snapshot.
        if let prior, snapshot.savedAt <= prior.savedAt { throw OfflineHistoryError.invalid }
        let secret = try key(create: prior == nil)
        let sealed = try OfflineHistoryCipher.seal(snapshot, account: account, key: secret)
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
