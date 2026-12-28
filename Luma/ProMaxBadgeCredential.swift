import Foundation
import CryptoKit
import Security

/// Keychain namespace belongs to ProMax, not MAX. This scaffold is never
/// instantiated by the disabled production UI. No automatic key creation,
/// shared access group, syncing, settings transfer, or network transport.
struct ProMaxBadgeCredential {
    enum Failure:Error { case storage(OSStatus), missing, invalidChallenge }
    private static let service = "io.github.stillemptynow.promax.badge.v1"
    private let signingKey: P256.Signing.PrivateKey
    init(signingKey:P256.Signing.PrivateKey) { self.signingKey = signingKey }
    var publicKey: String { ProMaxBadgeContract.encode(signingKey.publicKey.x963Representation) }

    private static func query(slot:UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,
         kSecAttrAccount as String:slot.uuidString,kSecAttrSynchronizable as String:false]
    }
    static func createExplicitly(slot:UUID) throws -> Self {
        let key = P256.Signing.PrivateKey()
        let status = SecItemAdd(query(slot:slot).merging([
            kSecValueData as String:key.rawRepresentation,
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]) { _,new in new } as CFDictionary,nil)
        // Do not replace an existing identity. Creation is explicitly requested.
        guard status == errSecSuccess else { throw Failure.storage(status) }
        return .init(signingKey:key)
    }
    static func load(slot:UUID) throws -> Self {
        var item:CFTypeRef?
        let status = SecItemCopyMatching(query(slot:slot).merging([
            kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne
        ]) { _,new in new } as CFDictionary,&item)
        guard status == errSecSuccess else { throw Failure.storage(status) }
        guard let raw = item as? Data else { throw Failure.missing }
        return try .init(signingKey:P256.Signing.PrivateKey(rawRepresentation:raw))
    }
    static func removeConfirmed(slot:UUID) throws {
        let status = SecItemDelete(query(slot:slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage(status) }
    }
    func sign(_ proof:ProMaxAuthChallengeGate.Proof) throws -> String {
        guard proof.publicKey == publicKey else { throw Failure.invalidChallenge }
        return ProMaxBadgeContract.encode(try signingKey.signature(for:proof.transcript).derRepresentation)
    }
}

extension ProMaxBadgeCredential: ProMaxBadgeSigner {}
