import Foundation
import XCTest
@testable import ProMax

final class EncryptionConsentPolicyTests: XCTestCase {
    private let number = String(repeating: "1234567890", count: 6)

    private func dialog(generation: UInt64 = 1) -> EncryptionConsentPolicy.Dialog {
        EncryptionConsentPolicy.Dialog(accountID: 1, chatID: -7, peerID: 2, generation: generation)!
    }

    private func exchange(_ dialog: EncryptionConsentPolicy.Dialog, byte: UInt8 = 7) -> EncryptionConsentPolicy.Exchange {
        EncryptionConsentPolicy.Exchange(dialog: dialog, offerID: Data(repeating: byte, count: 8))!
    }

    func testOutgoingRequiresSignedAnswerCommittedSessionAndBothVerifications() {
        let scope = dialog()
        let offer = exchange(scope)
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: true)

        XCTAssertEqual(policy.messageSending, .plaintext)
        XCTAssertTrue(policy.beginOutgoing(offer))
        XCTAssertEqual(policy.phase, .awaitingPeerConsent)
        XCTAssertEqual(policy.messageSending, .blocked)
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertFalse(policy.commitSession(offer, safetyNumber: number))
        XCTAssertTrue(policy.receiveSignedAnswer(offer))
        XCTAssertEqual(policy.phase, .negotiating)
        XCTAssertTrue(policy.commitSession(offer, safetyNumber: number))
        XCTAssertEqual(policy.phase, .awaitingPeerConfirmation)
        XCTAssertTrue(policy.confirmPeer(offer, safetyNumber: number))
        XCTAssertEqual(policy.phase, .encryptedUnverified)
        XCTAssertTrue(policy.verifyLocally(offer, safetyNumber: number))
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertEqual(policy.messageSending, .blocked)
        XCTAssertTrue(policy.verifyPeer(offer, safetyNumber: number))
        XCTAssertEqual(policy.phase, .verified)
        XCTAssertTrue(policy.showsVerifiedBadge)
        XCTAssertEqual(policy.messageSending, .encryptedOnly)
    }

    func testIncomingConsentRequiresExplicitAccept() {
        let scope = dialog()
        let offer = exchange(scope)
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: true)

        XCTAssertTrue(policy.receiveSignedOffer(offer))
        XCTAssertEqual(policy.phase, .incomingConsent)
        XCTAssertFalse(policy.receiveSignedAnswer(offer))
        XCTAssertFalse(policy.commitSession(offer, safetyNumber: number))
        XCTAssertFalse(policy.confirmPeer(offer, safetyNumber: number))
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertTrue(policy.acceptLocally(offer))
        XCTAssertTrue(policy.commitSession(offer, safetyNumber: number))
        XCTAssertFalse(policy.verifyPeer(offer, safetyNumber: "different"))
        XCTAssertTrue(policy.verifyPeer(offer, safetyNumber: number))
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertTrue(policy.verifyLocally(offer, safetyNumber: number))
        XCTAssertEqual(policy.phase, .verified)
    }

    func testUnmatchedOfferWrongAccountGenerationAndMalformedNumberCannotVerify() {
        let scope = dialog()
        let offer = exchange(scope)
        let stale = exchange(dialog(generation: 2))
        let otherOffer = exchange(scope, byte: 8)
        let otherAccount = EncryptionConsentPolicy.Dialog(accountID: 3, chatID: -7, peerID: 2, generation: 1)!
        let otherPeer = EncryptionConsentPolicy.Dialog(accountID: 1, chatID: -7, peerID: 3, generation: 1)!
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: true)

        XCTAssertFalse(policy.receiveSignedOffer(stale))
        XCTAssertFalse(policy.receiveSignedOffer(exchange(otherAccount)))
        XCTAssertFalse(policy.receiveSignedOffer(exchange(otherPeer)))
        XCTAssertTrue(policy.beginOutgoing(offer))
        XCTAssertFalse(policy.receiveSignedAnswer(otherOffer))
        XCTAssertFalse(policy.receiveSignedAnswer(stale))
        XCTAssertTrue(policy.receiveSignedAnswer(offer))
        XCTAssertFalse(policy.commitSession(offer, safetyNumber: String(repeating: "A", count: 60)))
        XCTAssertTrue(policy.commitSession(offer, safetyNumber: number))
        XCTAssertFalse(policy.verifyLocally(otherOffer, safetyNumber: number))
        XCTAssertFalse(policy.verifyPeer(stale, safetyNumber: number))
        XCTAssertFalse(policy.showsVerifiedBadge)
    }

    func testDeclineNeverSilentlyReturnsToPlaintext() {
        let scope = dialog()
        let offer = exchange(scope)
        let fresh = exchange(scope, byte: 8)
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: true)

        XCTAssertTrue(policy.receiveSignedOffer(offer))
        policy.pause()
        XCTAssertEqual(policy.phase, .paused)
        XCTAssertEqual(policy.messageSending, .blocked)
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertFalse(policy.restartProtected(offer))
        XCTAssertFalse(policy.verifyPeer(offer, safetyNumber: number))
        XCTAssertTrue(policy.restartProtected(fresh))
        XCTAssertEqual(policy.messageSending, .blocked)
        policy.pause()
        policy.allowOrdinaryChatAfterWarning()
        XCTAssertEqual(policy.messageSending, .plaintext)
        XCTAssertFalse(policy.receiveSignedOffer(offer))
        XCTAssertFalse(policy.receiveSignedOffer(fresh))
        XCTAssertFalse(policy.showsVerifiedBadge)
    }

    func testConcurrentOffersConvergeWithoutTransferringConsent() {
        let lowScope = dialog()
        let highScope = EncryptionConsentPolicy.Dialog(accountID: 2, chatID: -7, peerID: 1, generation: 1)!
        let preferredA = exchange(lowScope, byte: 1)
        let preferredB = exchange(highScope, byte: 1)
        let otherA = exchange(lowScope, byte: 2)
        let otherB = exchange(highScope, byte: 2)
        var low = EncryptionConsentPolicy(dialog: lowScope, cryptoAvailable: true)
        var high = EncryptionConsentPolicy(dialog: highScope, cryptoAvailable: true)
        XCTAssertTrue(low.beginOutgoing(preferredA))
        XCTAssertTrue(high.beginOutgoing(otherB))

        XCTAssertFalse(low.receiveSignedOffer(otherA))
        XCTAssertTrue(high.receiveSignedOffer(preferredB))
        XCTAssertEqual(low.phase, .awaitingPeerConsent)
        XCTAssertEqual(high.phase, .incomingConsent)
        XCTAssertFalse(high.commitSession(preferredB, safetyNumber: number))
        XCTAssertTrue(high.acceptLocally(preferredB))
        XCTAssertTrue(low.receiveSignedAnswer(preferredA))
        XCTAssertEqual(low.phase, .negotiating)
        XCTAssertEqual(high.phase, .negotiating)
        XCTAssertFalse(high.receiveSignedOffer(otherB))
    }

    func testVerifiedSessionRevocationRemovesBadgeImmediately() {
        let scope = dialog()
        let offer = exchange(scope)
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: true)
        XCTAssertTrue(policy.beginOutgoing(offer))
        XCTAssertTrue(policy.receiveSignedAnswer(offer))
        XCTAssertTrue(policy.commitSession(offer, safetyNumber: number))
        XCTAssertTrue(policy.verifyLocally(offer, safetyNumber: number))
        XCTAssertTrue(policy.verifyPeer(offer, safetyNumber: number))
        XCTAssertTrue(policy.showsVerifiedBadge)

        policy.pause()
        XCTAssertFalse(policy.showsVerifiedBadge)
        XCTAssertEqual(policy.messageSending, .blocked)
        XCTAssertFalse(policy.receiveSignedAnswer(offer))
        XCTAssertFalse(policy.commitSession(offer, safetyNumber: number))
        XCTAssertFalse(policy.confirmPeer(offer, safetyNumber: number))
        XCTAssertFalse(policy.verifyPeer(offer, safetyNumber: number))
    }

    func testUnsupportedEngineAndInvalidDialogCannotClaimEncryption() {
        let scope = dialog()
        let offer = exchange(scope)
        var policy = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: false)

        XCTAssertEqual(policy.phase, .unavailable)
        XCTAssertFalse(policy.beginOutgoing(offer))
        XCTAssertFalse(policy.receiveSignedOffer(offer))
        XCTAssertFalse(policy.showsVerifiedBadge)
        let previouslyProtected = EncryptionConsentPolicy(dialog: scope, cryptoAvailable: false, protectionRequired: true)
        XCTAssertEqual(previouslyProtected.phase, .paused)
        XCTAssertEqual(previouslyProtected.messageSending, .blocked)
        XCTAssertFalse(previouslyProtected.showsVerifiedBadge)
        XCTAssertNil(EncryptionConsentPolicy.Dialog(accountID: 1, chatID: 0, peerID: 2, generation: 1))
        XCTAssertNil(EncryptionConsentPolicy.Dialog(accountID: 2, chatID: -7, peerID: 2, generation: 1))
        XCTAssertNil(EncryptionConsentPolicy.Exchange(dialog: scope, offerID: Data()))
    }
}
