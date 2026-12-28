import Foundation
import Security

/// Note-specific boundary: do not normalize malformed Keychain bytes through
/// SessionKey.get's intentionally generic, lossy String decoding.
@MainActor
enum NativeChatNoteKeychain {
    private static func requireNoteKey(_ key:String) throws {
        let prefix="chat-note.v1.account."
        guard !ScreenshotFixture.active,key.hasPrefix(prefix) else { throw NativeChatNoteError.unavailable }
        let parts=String(key.dropFirst(prefix.count)).components(separatedBy:".chat.")
        guard parts.count == 2,let owner=Int(parts[0]),let chat=Int(parts[1]),
              owner>0,chat != 0,String(owner)==parts[0],String(chat)==parts[1] else {
            throw NativeChatNoteError.unavailable
        }
    }

    static func read(_ key:String) throws -> String? {
        try requireNoteKey(key)
        var query=SessionKey.query(key)
        query[kSecReturnData as String]=true
        query[kSecMatchLimit as String]=kSecMatchLimitOne
        var item:CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary,&item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NativeChatNoteError.unconfirmed }
        guard let bytes=item as? Data else { throw NativeChatNoteError.corrupt }
        return try NativeChatNoteStore.strictRawUTF8(bytes)
    }

    /// This path is nonoptional: a deletion writes only a new revision
    /// tombstone through the existing WhenUnlockedThisDeviceOnly setter.
    static func write(_ value:String,key:String) throws {
        try requireNoteKey(key)
        try SessionKey.set(value,key)
    }
}
