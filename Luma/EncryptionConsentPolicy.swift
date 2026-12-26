import Foundation

/// Runtime policy for an E2EE consent flow. This is not a cryptographic engine.
/// Only a verified engine may submit authenticated events and committed sessions.
/// The adapter must keep account-scoped durable consent/ratchet state and replay
/// tombstones, validate peer membership, and serialize events before calling here.
struct EncryptionConsentPolicy {
    struct Dialog: Equatable {
        let accountID: Int64
        let chatID: Int64
        let peerID: Int64
        let generation: UInt64

        init?(accountID: Int64, chatID: Int64, peerID: Int64, generation: UInt64) {
            guard accountID > 0, peerID > 0, accountID != peerID, chatID != 0 else { return nil }
            self.accountID = accountID
            self.chatID = chatID
            self.peerID = peerID
            self.generation = generation
        }
    }

    struct Exchange: Equatable {
        let dialog: Dialog
        let offerID: Data

        /// The exact eight bytes from the verified ProMax v3 handshake record.
        init?(dialog: Dialog, offerID: Data) {
            guard offerID.count == 8 else { return nil }
            self.dialog = dialog
            self.offerID = offerID
        }
    }

    enum Phase: Equatable {
        case ordinary, unavailable, awaitingPeerConsent, incomingConsent
        case negotiating, awaitingPeerConfirmation, encryptedUnverified, verified
        case paused
    }

    enum MessageSending: Equatable {
        case plaintext, blocked, encryptedOnly
    }

    let dialog: Dialog
    private let cryptoAvailable: Bool
    private var exchange: Exchange?
    private var retiredOffers = Set<Data>()
    private var localConsent = false
    private var peerConsent = false
    private var safetyNumber: String?
    private var peerConfirmed = false
    private var localVerified = false
    private var peerVerified = false
    private var paused = false

    /// Existing required protection must be loaded before any send path opens.
    /// This runtime policy intentionally starts paused rather than trusting a
    /// persisted badge through a restart or an unavailable cryptographic engine.
    init(dialog: Dialog, cryptoAvailable: Bool, protectionRequired: Bool = false) {
        self.dialog = dialog
        self.cryptoAvailable = cryptoAvailable
        self.paused = protectionRequired
    }

    var phase: Phase {
        if paused { return .paused }
        guard exchange != nil else { return cryptoAvailable ? .ordinary : .unavailable }
        if !localConsent { return .incomingConsent }
        if !peerConsent { return .awaitingPeerConsent }
        guard safetyNumber != nil else { return .negotiating }
        guard peerConfirmed else { return .awaitingPeerConfirmation }
        return localVerified && peerVerified ? .verified : .encryptedUnverified
    }

    /// The UI must never infer a verified badge from a server response or message
    /// prefix. Even an established but unverified encrypted session is not verified.
    var showsVerifiedBadge: Bool { phase == .verified }

    /// User messages cannot slip through as plaintext while consent, verification,
    /// or recovery is pending. This deliberately does not govern protocol controls.
    var messageSending: MessageSending {
        switch phase {
        case .ordinary, .unavailable: return .plaintext
        case .verified: return .encryptedOnly
        default: return .blocked
        }
    }

    /// Only call after a locally requested offer is durably recorded, before send.
    @discardableResult
    mutating func beginOutgoing(_ candidate: Exchange) -> Bool {
        guard canStart(candidate) else { return false }
        exchange = candidate
        localConsent = true
        return true
    }

    /// The caller must validate the signed offer (not simply parse or classify it).
    /// A signed self-asserted identity is still unverified until the safety-number check.
    @discardableResult
    mutating func receiveSignedOffer(_ candidate: Exchange) -> Bool {
        if !canStart(candidate) {
            // Simultaneous requests: keep the offer from the lower account ID.
            // The other side presents a fresh consent card; local consent for a
            // different transcript must never be silently carried over.
            guard cryptoAvailable, !paused, phase == .awaitingPeerConsent,
                  candidate.dialog == dialog, dialog.peerID < dialog.accountID,
                  let previous = exchange, previous != candidate,
                  !retiredOffers.contains(candidate.offerID) else { return false }
            retiredOffers.insert(previous.offerID)
            localConsent = false
        }
        exchange = candidate
        peerConsent = true
        return true
    }

    @discardableResult
    mutating func acceptLocally(_ candidate: Exchange) -> Bool {
        guard candidate == exchange, phase == .incomingConsent else { return false }
        localConsent = true
        return true
    }

    /// Call only after cryptographic validation of the answer for this exact offer.
    @discardableResult
    mutating func receiveSignedAnswer(_ candidate: Exchange) -> Bool {
        guard candidate == exchange, phase == .awaitingPeerConsent else { return false }
        peerConsent = true
        return true
    }

    /// A successful core handshake is necessary but insufficient: the adapter must
    /// first commit the authenticated session to protected persistent storage.
    @discardableResult
    mutating func commitSession(_ candidate: Exchange, safetyNumber value: String) -> Bool {
        guard candidate == exchange, phase == .negotiating,
              value.utf8.count == 60, value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 })
        else { return false }
        safetyNumber = value
        return true
    }

    /// Both peers must prove possession of the session keys using authenticated
    /// control messages bound to the same exchange, not ordinary chat messages.
    @discardableResult
    mutating func confirmPeer(_ candidate: Exchange, safetyNumber value: String) -> Bool {
        guard matchesSession(candidate, value) else { return false }
        peerConfirmed = true
        return true
    }

    /// Only an explicit user safety-number comparison outside this chat may call this.
    @discardableResult
    mutating func verifyLocally(_ candidate: Exchange, safetyNumber value: String) -> Bool {
        guard matchesSession(candidate, value) else { return false }
        localVerified = true
        return true
    }

    /// A remote verification report must itself be authenticated by this session.
    /// This is a peer's attestation, not a way to prove a human took an action.
    @discardableResult
    mutating func verifyPeer(_ candidate: Exchange, safetyNumber value: String) -> Bool {
        guard matchesSession(candidate, value) else { return false }
        peerConfirmed = true
        peerVerified = true
        return true
    }

    /// For decline, timeout, integrity failure requiring intervention, key change,
    /// revocation or logout. Do not silently downgrade an existing secure chat.
    mutating func pause() {
        if let exchange { retiredOffers.insert(exchange.offerID) }
        exchange = nil
        localConsent = false
        peerConsent = false
        safetyNumber = nil
        peerConfirmed = false
        localVerified = false
        peerVerified = false
        paused = true
    }

    /// Call only after explicit user approval that future sends will be unencrypted.
    mutating func allowOrdinaryChatAfterWarning() {
        guard paused else { return }
        paused = false
    }

    /// Explicit attempt to re-establish protection after an interruption does not
    /// allow plaintext first. A different, newly created offer is required.
    @discardableResult
    mutating func restartProtected(_ candidate: Exchange) -> Bool {
        guard paused, cryptoAvailable, candidate.dialog == dialog,
              !retiredOffers.contains(candidate.offerID) else { return false }
        paused = false
        return beginOutgoing(candidate)
    }

    private func canStart(_ candidate: Exchange) -> Bool {
        cryptoAvailable && !paused && exchange == nil &&
            candidate.dialog == dialog && !retiredOffers.contains(candidate.offerID)
    }

    private func matchesSession(_ candidate: Exchange, _ value: String) -> Bool {
        !paused && candidate == exchange && safetyNumber == value &&
            localConsent && peerConsent
    }
}
