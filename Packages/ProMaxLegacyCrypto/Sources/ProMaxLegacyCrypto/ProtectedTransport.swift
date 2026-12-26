import Foundation
import ProMaxLegacyCryptoCore

/// Non-authoritative, privacy-biased recognition of the historical wire format.
/// No case represents verified plaintext, a verified sender, or decrypted data.
/// An unclassified message is NOT authorization for archival or forwarding.
/// Only the authenticated session engine may decide those policies.
public enum ProtectedTransport: Equatable, Sendable {
    case unclassified
    case unsupportedOrMalformed
    case offerCandidate
    case answerCandidate
    case legacyHeaderCandidate
    case pairwiseEnvelopeCandidate
    case groupEnvelopeCandidate

    /// The historical core also accepts uppercase, Unicode whitespace and an
    /// offer/answer wrapped on the last line. Do not normalize or replace bytes.
    /// Bounded before invoking the allocating native classifier.
    public static let maxPairwiseBytes = 4096
    // G1: 64-byte header + content type + 16-byte tag + 64-byte signature
    private static let groupOverhead = 145
    private static let maxGroupBytes = Int(KC_GROUP_PLAINTEXT_MAX) + groupOverhead
    private static let groupPrefix = "PMXG1:"
    private static let groupNamespace = "PMXG"
    private static let maxGroupTextBytes = groupPrefix.utf8.count + ((maxGroupBytes + 2) / 3) * 4

    public static func classify(_ text: String) -> Self {
        // Use the namespace as a conservative guard for unknown group versions.
        // Never reinterpret invalid group Base64 as a normal chat message.
        if text.hasPrefix(groupNamespace) {
            guard text.hasPrefix(groupPrefix), text.utf8.count <= maxGroupTextBytes else {
                return .unsupportedOrMalformed
            }
            let payload = String(text.dropFirst(groupPrefix.count))
            guard let bytes = Data(base64Encoded: payload),
                  bytes.base64EncodedString() == payload,
                  (groupOverhead...maxGroupBytes).contains(bytes.count),
                  bytes.prefix(4).elementsEqual([0x4B, 0x47, 0x01, 0x02]) else {
                return .unsupportedOrMalformed
            }
            // Group header and canonical Base64 are only a shape. Signature,
            // membership, epoch and consumed counter checks belong to the core.
            return .groupEnvelopeCandidate
        }

        guard text.utf8.count <= maxPairwiseBytes else { return .unsupportedOrMalformed }
        let raw = Array(text.utf8)
        let result = raw.withUnsafeBufferPointer {
            kc_classify_text($0.baseAddress, $0.count)
        }
        // The legacy header and session-shaped blobs can overlap. In
        // particular a header-like v3 record is not proof of password mode.
        switch result {
        case KC_TEXT_OFFER: return .offerCandidate
        case KC_TEXT_ANSWER: return .answerCandidate
        case KC_TEXT_LEGACY: return .legacyHeaderCandidate
        case KC_TEXT_SESSION: return .pairwiseEnvelopeCandidate
        case KC_TEXT_NONE: return .unclassified
        default: return .unsupportedOrMalformed
        }
    }
}
