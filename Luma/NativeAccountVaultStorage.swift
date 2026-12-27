import Foundation

/// Only three exact item shapes are addressable. New keys cannot collide with
/// the legacy active item, drafts, push credentials or other application keys.
enum NativeAccountVaultItem: Hashable {
    case registry
    case slot(UUID)
    case legacy

    var service: String {
        switch self {
        case .legacy: return "io.github.stillemptynow.promax.max"
        case .registry, .slot: return "io.github.stillemptynow.promax.max.accounts.v1"
        }
    }

    var account: String {
        switch self {
        case .legacy: return "active"
        case .registry: return "registry"
        case .slot(let uuid): return "slot." + uuid.uuidString.lowercased()
        }
    }
}

/// Single writer, exact item operations only. Missing means precise not-found.
/// Atomicity/durability of each primitive is an adapter responsibility. The
/// compound vault operation is journaled; there is no cross-item transaction.
@MainActor
protocol NativeAccountVaultCredentialItems: AnyObject {
    func exists(_ item: NativeAccountVaultItem) throws -> Bool
    func read(_ item: NativeAccountVaultItem) throws -> Data?
    func insert(_ item: NativeAccountVaultItem, _ bytes: Data) throws
    func update(_ item: NativeAccountVaultItem, _ bytes: Data) throws
    func erase(_ item: NativeAccountVaultItem) throws
}

@MainActor
protocol NativeAccountVaultDenyMarkers: AnyObject {
    func blocked(_ choice: NativeAccountVaultChoice) throws -> Bool
    func block(_ choice: NativeAccountVaultChoice) throws
    func unblock(_ choice: NativeAccountVaultChoice) throws
}

/// Concrete protected storage codec/checks shared by device and synthetic
/// tests. No credential data is returned by list/existence operations.
@MainActor
final class NativeAccountVaultStorageAdapter: NativeAccountVaultStorage {
    private let items: NativeAccountVaultCredentialItems
    private let markers: NativeAccountVaultDenyMarkers

    init(items: NativeAccountVaultCredentialItems, markers: NativeAccountVaultDenyMarkers) {
        self.items = items
        self.markers = markers
    }

    func registryData() throws -> Data? {
        try items.read(.registry)
    }

    func replaceRegistry(expected: Data?, with data: Data) throws {
        _ = try NativeAccountVaultRegistry.decode(data)
        guard try items.read(.registry) == expected else { throw NativeAccountVaultError.stale }
        // Never translate a failed update/add into an upsert. A changed or
        // missing preimage is not authorization to overwrite. This check is
        // serialized by the one allowed vault writer, not a Keychain CAS.
        if expected == nil {
            try items.insert(.registry, data)
        } else {
            try items.update(.registry, data)
        }
        guard try items.read(.registry) == data else { throw NativeAccountVaultError.storage }
    }

    func tokenExists(_ uuid: UUID) throws -> Bool {
        try items.exists(.slot(uuid))
    }

    func token(_ uuid: UUID) throws -> NativeAccountVaultProtectedToken? {
        guard let bytes = try items.read(.slot(uuid)) else { return nil }
        return try NativeAccountVaultProtectedToken.decode(bytes, for: uuid)
    }

    func insertToken(_ uuid: UUID, _ token: NativeAccountVaultProtectedToken) throws {
        let bytes = try token.bytes(for: uuid)
        // Duplicate Keychain items must fail, not silently replace another
        // slot even when collision is astronomically unlikely.
        guard try !items.exists(.slot(uuid)) else { throw NativeAccountVaultError.stale }
        try items.insert(.slot(uuid), bytes)
        guard try self.token(uuid) == token else { throw NativeAccountVaultError.storage }
    }

    func replaceToken(_ uuid: UUID, expected: NativeAccountVaultProtectedToken,
                      with token: NativeAccountVaultProtectedToken) throws {
        guard expected.owner == token.owner, try self.token(uuid) == expected else {
            throw NativeAccountVaultError.wrongOwner
        }
        let bytes = try token.bytes(for: uuid)
        try items.update(.slot(uuid), bytes)
        guard try self.token(uuid) == token else { throw NativeAccountVaultError.storage }
    }

    func eraseToken(_ uuid: UUID) throws {
        try items.erase(.slot(uuid))
        guard try !items.exists(.slot(uuid)) else { throw NativeAccountVaultError.storage }
    }

    func legacyExists() throws -> Bool { try items.exists(.legacy) }

    func legacyToken() throws -> String? {
        guard let bytes = try items.read(.legacy) else { return nil }
        guard bytes.count <= 64 * 1024, let secret = String(data: bytes, encoding: .utf8),
              NativeAccountVaultProtectedToken.validSecret(secret) else {
            throw NativeAccountVaultError.corrupt
        }
        return secret
    }

    func eraseLegacy() throws {
        try items.erase(.legacy)
        guard try !items.exists(.legacy) else { throw NativeAccountVaultError.storage }
    }

    func blocked(_ choice: NativeAccountVaultChoice) throws -> Bool { try markers.blocked(choice) }

    func block(_ choice: NativeAccountVaultChoice) throws {
        try markers.block(choice)
        guard try markers.blocked(choice) else { throw NativeAccountVaultError.storage }
    }

    func unblock(_ choice: NativeAccountVaultChoice) throws {
        try markers.unblock(choice)
        guard try !markers.blocked(choice) else { throw NativeAccountVaultError.storage }
    }
}

#if os(iOS) && canImport(Security)
import Security

/// iOS-only Security.framework boundary. Uses the same accessibility as the
/// existing SessionKey. Exact generic-password item queries; no enumeration,
/// access-group override, synchronizable record or credential logging.
/// Actual target/device compilation and Security status/lock/kill validation
/// are required before wiring an account flow. Do not construct multiple
/// vault writers or continue using the old active-token writer concurrently.
@MainActor
final class NativeAccountVaultKeychainItems: NativeAccountVaultCredentialItems {
    private func query(_ item: NativeAccountVaultItem) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func exact(_ item: NativeAccountVaultItem, data: Bool) throws -> [String: Any]? {
        var q = query(item)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnAttributes as String] = true
        if data { q[kSecReturnData as String] = true }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        // No other status, particularly locked or interaction denied, means
        // missing. Never fall back to another item on failure.
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let attrs = result as? [String: Any],
              attrs[kSecAttrService as String] as? String == item.service,
              attrs[kSecAttrAccount as String] as? String == item.account,
              attrs[kSecAttrAccessible as String] as? String ==
                  kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String else {
            throw NativeAccountVaultError.storage
        }
        // The exact query excludes synchronizable items. If the returned
        // attribute is present, reject any incompatible value as well.
        if let synchronized = attrs[kSecAttrSynchronizable as String] {
            guard let flag = synchronized as? Bool, flag == false else {
                throw NativeAccountVaultError.storage
            }
        }
        return attrs
    }

    func exists(_ item: NativeAccountVaultItem) throws -> Bool {
        // Metadata only; kSecReturnData is not requested while choosing.
        try exact(item, data: false) != nil
    }

    func read(_ item: NativeAccountVaultItem) throws -> Data? {
        guard let attrs = try exact(item, data: true) else { return nil }
        guard let bytes = attrs[kSecValueData as String] as? Data else {
            throw NativeAccountVaultError.storage
        }
        return bytes
    }

    func insert(_ item: NativeAccountVaultItem, _ bytes: Data) throws {
        // Never create/repopulate a legacy active item.
        guard item != .legacy else { throw NativeAccountVaultError.stale }
        var q = query(item)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String] = bytes
        let result = SecItemAdd(q as CFDictionary, nil)
        if result == errSecDuplicateItem { throw NativeAccountVaultError.stale }
        guard result == errSecSuccess else { throw NativeAccountVaultError.storage }
    }

    func update(_ item: NativeAccountVaultItem, _ bytes: Data) throws {
        guard item != .legacy else { throw NativeAccountVaultError.stale }
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: bytes
        ]
        let result = SecItemUpdate(query(item) as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound { throw NativeAccountVaultError.stale }
        guard result == errSecSuccess else { throw NativeAccountVaultError.storage }
    }

    func erase(_ item: NativeAccountVaultItem) throws {
        let result = SecItemDelete(query(item) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw NativeAccountVaultError.storage
        }
    }
}

/// Independent on-disk denial markers. Reuse the existing legacy deny marker
/// so prior explicit removal is honored. New markers are exact typed slots,
/// never user-entered paths. This shares SessionResumeBarrier's existing
/// no-follow, ENOENT-only behavior. File-system power-loss/locked-device
/// durability has NOT been verified on iOS; do not activate without testing.
@MainActor
final class NativeAccountVaultFileMarkers: NativeAccountVaultDenyMarkers {
    private func barrier(_ choice: NativeAccountVaultChoice) throws -> SessionResumeBarrier {
        switch choice {
        case .legacy:
            return try SessionResumeBarrier.application()
        case .account(let slot):
            guard slot.owner > 0 else { throw NativeAccountVaultError.corrupt }
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let component = "max-account-v1." + String(slot.owner) + "." +
                slot.uuid.uuidString.lowercased() + ".resume-denied"
            return SessionResumeBarrier(url: directory.appendingPathComponent(component))
        }
    }

    func blocked(_ choice: NativeAccountVaultChoice) throws -> Bool { try barrier(choice).blocked() }
    func block(_ choice: NativeAccountVaultChoice) throws { try barrier(choice).block() }
    func unblock(_ choice: NativeAccountVaultChoice) throws { try barrier(choice).unblock() }
}

extension NativeAccountVaultStorageAdapter {
    /// Explicit assembly only; no Keychain or filesystem operation until used.
    /// Screenshot/test flows must inject a synthetic adapter instead.
    static func device() -> NativeAccountVaultStorageAdapter {
        NativeAccountVaultStorageAdapter(items: NativeAccountVaultKeychainItems(),
                                         markers: NativeAccountVaultFileMarkers())
    }
}
#endif
