import Foundation
import XCTest
@testable import ProMaxLegacyCrypto

final class ProtectedTransportTests: XCTestCase {
    func testHistoricHandshakeStringsAreOnlyCandidates() {
        XCTAssertEqual(ProtectedTransport.classify(LegacyVectors.offer), .offerCandidate)
        XCTAssertEqual(ProtectedTransport.classify(LegacyVectors.answer), .answerCandidate)
        XCTAssertEqual(ProtectedTransport.classify("Запрос на шифрование\n" + LegacyVectors.offer), .offerCandidate)
        XCTAssertEqual(ProtectedTransport.classify("Принято\n" + LegacyVectors.answer), .answerCandidate)
        XCTAssertEqual(ProtectedTransport.classify(LegacyVectors.offer.uppercased()), .offerCandidate)
    }

    func testHistoricSessionStringsStayInOriginalAlphabet() {
        XCTAssertFalse(LegacyVectors.envelopes.isEmpty)
        for text in LegacyVectors.envelopes {
            let recognition = ProtectedTransport.classify(text)
            // Core classification has an intentionally ambiguous legacy header
            // collision. Either candidate must remain blocked.
            XCTAssertTrue([.pairwiseEnvelopeCandidate, .legacyHeaderCandidate].contains(recognition))
            XCTAssertTrue(text.unicodeScalars.allSatisfy {
                (0x430...0x44f).contains($0.value) || $0 == " "
            })
        }
    }

    func testOrdinaryAndUnknownCannotProduceAuthenticatedEvidence() {
        XCTAssertEqual(ProtectedTransport.classify("Привет!"), .unclassified)
        XCTAssertEqual(ProtectedTransport.classify("Hello"), .unclassified)
        XCTAssertEqual(ProtectedTransport.classify(""), .unclassified)
        // A truncated handshake cannot remain a valid offer/answer.
        let fragment = String(LegacyVectors.offer.prefix(20))
        XCTAssertEqual(ProtectedTransport.classify(fragment), .unclassified)
        // The legacy 'none' return is deliberately NOT named plaintext.
    }

    private func fakeGroup(_ count: Int, header: [UInt8] = [0x4B, 0x47, 1, 2]) -> String {
        var bytes = Data(header)
        bytes.append(Data(repeating: 0, count: count - header.count))
        return "PMXG1:" + bytes.base64EncodedString()
    }

    func testGroupShapeIsCandidateEvenWithoutAuthenticSignature() {
        // Structurally correct synthetic zeros are NOT an authenticated group message.
        for n in [145, 146, 65681] {
            let candidate = ProtectedTransport.classify(fakeGroup(n))
            XCTAssertEqual(candidate, .groupEnvelopeCandidate)
        }
    }

    func testGroupMalformedOrFutureVersionNeverLooksOrdinary() {
        for text in ["PMXG1:", "PMXG1:not base64!", "PMXG1:AAAA", "PMXG2:future",
                     fakeGroup(144), fakeGroup(65682), fakeGroup(145, header: [0x4B,0x47,1,1]),
                     fakeGroup(145, header: [0x4B,0x47,2,2]), fakeGroup(145) + "\n"] {
            XCTAssertEqual(ProtectedTransport.classify(text), .unsupportedOrMalformed)
        }
    }

    func testAllocationBoundBeforeNativeClassifier() {
        let over = String(repeating: "а", count: ProtectedTransport.maxPairwiseBytes)
        XCTAssertEqual(ProtectedTransport.classify(over), .unsupportedOrMalformed)
    }
}
