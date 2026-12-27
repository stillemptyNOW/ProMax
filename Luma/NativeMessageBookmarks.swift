import Foundation

// References only. Text, names, quotes, URL, thumbnails, and payloads do not
// belong here, even temporarily. The ordinary conversation owns all rendering.
struct MessageBookmark: Hashable, Codable, Identifiable {
    let chat: Int
    let message: Int
    let time: Int
    var id: Self { self }

    var valid: Bool { chat != 0 && message > 0 && (1...253_402_300_799_999).contains(time) }
}

struct BookmarkLease: Equatable, Hashable {
    let owner: Int
    let generation: Int
}

struct BookmarkJump: Hashable {
    let lease: BookmarkLease
    let ref: MessageBookmark

    func matches(lease current: BookmarkLease?, room: BookmarkLease?, chat: Int,
                 messageID: String, time: Int, available: Bool) -> Bool {
        current == lease && room == lease && ref.valid && chat == ref.chat &&
            messageID == String(ref.message) && time == ref.time && available
    }
}

// Synchronous operations are serialized by the session's main actor. No
// cached index can survive a sign-out or mask a failed save.
@MainActor
struct MessageBookmarkIndex {
    enum Failure: Error, Equatable { case stale, invalid, corrupt, full }
    static let limit = 512
    static let byteLimit = 64 * 1024
    typealias Read = (Int) throws -> Data?
    typealias Write = (Int, Data?) throws -> Void
    let read: Read
    let write: Write
    private struct Saved: Codable { let version: Int; let owner: Int; let refs: [MessageBookmark] }
    private func authorize(_ lease: BookmarkLease, _ current: () -> BookmarkLease?) throws {
        guard lease.owner > 0, current() == lease else { throw Failure.stale }
    }

    func list(_ lease: BookmarkLease, current: () -> BookmarkLease?) throws -> [MessageBookmark] {
        try authorize(lease,current)
        guard let data = try read(lease.owner) else { return [] }
        guard data.count <= Self.byteLimit,
              let value = try? JSONDecoder().decode(Saved.self,from:data),
              value.version == 1, value.owner == lease.owner, value.refs.count <= Self.limit,
              value.refs.allSatisfy(\.valid), Set(value.refs).count == value.refs.count
        else { throw Failure.corrupt }
        try authorize(lease,current)
        return value.refs
    }

    func set(_ saved: Bool, _ ref: MessageBookmark, lease: BookmarkLease,
             current: () -> BookmarkLease?) throws {
        guard ref.valid else { throw Failure.invalid }
        var rows = try list(lease,current:current)
        if saved {
            if rows.contains(ref) { return }
            guard rows.count < Self.limit else { throw Failure.full }
            rows.insert(ref,at:0)
        } else {
            guard rows.contains(ref) else { return }
            rows.removeAll { $0 == ref }
        }
        let bytes = rows.isEmpty ? nil : try JSONEncoder().encode(Saved(version:1,owner:lease.owner,refs:rows))
        guard (bytes?.count ?? 0) <= Self.byteLimit else { throw Failure.full }
        try authorize(lease,current)
        try write(lease.owner,bytes)
    }

    func removeAll(_ lease: BookmarkLease, current: () -> BookmarkLease?) throws {
        try authorize(lease,current)
        try write(lease.owner,nil)
    }

    static func localFiles(in root: @escaping () throws -> URL) -> Self {
        func directory() throws -> URL { try root().appendingPathComponent("ProMaxMessageBookmarks",isDirectory:true) }
        func file(_ owner: Int) throws -> URL { try directory().appendingPathComponent("\(owner).json") }
        func validateDirectory() throws {
            let info = try directory().resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard info.isDirectory == true,info.isSymbolicLink != true else { throw Failure.corrupt }
        }
        return Self(read: { owner in
            let url = try file(owner)
            do {
                try validateDirectory()
                let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true,
                      let size = info.fileSize, size <= Self.byteLimit else { throw Failure.corrupt }
                return try Data(contentsOf:url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return nil
            }
        },write: { owner,bytes in
            let url = try file(owner)
            guard let bytes else {
                do {
                    try validateDirectory()
                    let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                    guard info.isRegularFile == true,info.isSymbolicLink != true else { throw Failure.corrupt }
                    try FileManager.default.removeItem(at:url)
                }
                catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
                return
            }
            var dir = try directory()
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            try validateDirectory()
            #if os(iOS)
            var noBackup = URLResourceValues()
            noBackup.isExcludedFromBackup = true
            try dir.setResourceValues(noBackup)
            try bytes.write(to:url,options:[.atomic,.completeFileProtection])
            #else
            try bytes.write(to:url,options:.atomic)
            #endif
        })
    }
}
