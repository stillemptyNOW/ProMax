import Foundation
import XCTest
import ProMaxLegacyCryptoCore
@testable import ProMaxLegacyCrypto

/// The C engine, compiled as a SwiftPM library, must accept the same published
/// synthetic fixtures. This is interoperability regression, not an audit or
/// a live-session implementation. No production key/state API is introduced.
final class CoreCompatibilityTests: XCTestCase {
    private func bytes(_ hex: String) throws -> [UInt8] {
        let scalars = Array(hex)
        return try stride(from: 0, to: scalars.count, by: 2).map {
            guard $0 + 1 < scalars.count,
                  let byte = UInt8(String(scalars[$0...$0+1]), radix: 16) else {
                throw NSError(domain: "Synthetic fixture", code: 1)
            }
            return byte
        }
    }

    func testOriginalLegacyRustVectorThroughSwiftModule() throws {
        let ciphertext = try bytes(LegacyVectors.rustLegacyHex)
        let key = (0..<Int(KC_KEY_SIZE)).map { UInt8($0 * 7 + 3) }
        let text = try XCTUnwrap(String(bytes: ciphertext, encoding: .utf8))
        XCTAssertEqual(ProtectedTransport.classify(text), .legacyHeaderCandidate)
        let capacity = kc_decrypt_message_bound(ciphertext.count)
        var plaintext = Array(repeating: UInt8(0), count: capacity)
        var size = 0
        let status = kc_decrypt_message(ciphertext, ciphertext.count,
                                        key, key.count, &plaintext, capacity, &size)
        XCTAssertEqual(status, KC_OK)
        XCTAssertEqual(String(bytes: plaintext.prefix(size), encoding: .utf8), "fixture-message-from-rust")
    }

    func testPublishedPairwiseVectorAcrossCModuleAndReplayGuard() throws {
        let ciphertext = Array(try XCTUnwrap(LegacyVectors.envelopes.first).utf8)
        let initialTestState = try bytes(LegacyVectors.firstReceiverState)
        let expected = try bytes(LegacyVectors.firstReceiverStateAfter)
        let plaintextCapacity = kc_session_decrypt_bound(ciphertext.count)
        let stateCapacity = Int(KC_SESSION_STATE_MAX)
        var plaintext = Array(repeating: UInt8(0), count: plaintextCapacity)
        var after = Array(repeating: UInt8(0), count: stateCapacity)
        var kind: UInt8 = 0
        var opened = 0
        var next = 0
        let result = kc_session_decrypt(initialTestState, initialTestState.count,
                                        ciphertext, ciphertext.count, &kind,
                                        &plaintext, plaintextCapacity, &opened,
                                        &after, stateCapacity, &next)
        XCTAssertEqual(result, KC_OK)
        XCTAssertEqual(kind, UInt8(KC_CONTENT_TEXT))
        XCTAssertEqual(String(bytes: plaintext.prefix(opened), encoding: .utf8), LegacyVectors.firstPlaintext)
        let committed = Array(after.prefix(next))
        XCTAssertEqual(committed, expected)

        // Same original fixture and committed receiver state: a previously
        // consumed message is rejected. No application state may be committed.
        let replay = kc_session_decrypt(committed, committed.count,
                                        ciphertext, ciphertext.count, &kind,
                                        &plaintext, plaintextCapacity, &opened,
                                        &after, stateCapacity, &next)
        XCTAssertEqual(replay, KC_ERR_REPLAY)
    }
}
