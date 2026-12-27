import Foundation

// Display data only. Do not expose VCP, ICE passwords, or WS tokens to the view.
struct MaxCallInvite: Identifiable {
    let id: String
    let caller: Int
    // UI/ring lifetime is unique even if a conversation ID is reused.
    let noticeID = UUID()
}

// Owned by MaxSession on the main actor. Never pass this mutable inbox
// across executors; UI copies hold only a revocable credential slot.
struct MaxCallInbox {
    struct Connection: Equatable {
        let account: Int
        let generation: Int

        init?(account: Int, generation: Int) {
            guard account > 0 else { return nil }
            self.account = account; self.generation = generation
        }
    }

    // Only the inbox can mint this proof after accepting the authenticated
    // invitation's actual owner/generation/peer. No general session builder
    // or test fixture can directly label its arbitrary URL as a real caller.
    struct IncomingAuthorization {
        let connection: Connection
        let caller: Int
        let conversation: String
        fileprivate init(connection:Connection,caller:Int,conversation:String) {
            self.connection = connection; self.caller = caller; self.conversation = conversation
        }
    }

    // @Published and SwiftUI copy values. All copies share a revocable, one-use
    // slot: a stale view or a second answer action cannot reuse the credential.
    private final class Pending: CustomDebugStringConvertible, CustomStringConvertible {
        let scope: Connection
        let id: String
        let caller: Int
        let deadline: ContinuousClock.Instant
        let authorization: NativeVoiceAuthorizationLease
        var invite: NativeVoiceInvite?
        var description: String { "PendingCall(<redacted>)" }
        var debugDescription: String { description }
        init(_ invite: NativeVoiceInvite, scope: Connection, id: String, caller: Int,
             received: ContinuousClock.Instant) {
            self.invite = invite; self.scope = scope; self.id = id; self.caller = caller
            let deadline = received.advanced(by: .seconds(60))
            self.deadline = deadline
            authorization = .init(deadline:deadline,origin:.authenticatedIncoming(
                .init(connection:scope,caller:caller,conversation:id)))
        }
    }

    private var pending: Pending?
    private var currentConnection: Connection?
    var current: MaxCallInvite? {
        didSet {
            if current?.noticeID != oldValue?.noticeID {
                // Keep consumed authorization revocable as long as this call
                // remains current. Scope close/terminal/dismissal must stop an
                // already-prepared/active native session too.
                pending?.invite = nil
                let authorization = pending?.authorization
                pending = nil
                currentConnection = nil
                authorization?.revoke()
            }
        }
    }
    private struct Recent: Equatable {
        let id: String
        let account: Int?
        let peer: Int?
    }
    private var recent: [Recent] = []

    private mutating func remember(_ item: Recent) {
        guard !recent.contains(item) else { return }
        if recent.count == 64 { recent.removeFirst() }
        recent.append(item)
    }

    private func recentIdentity(id: String, peer: Int, scope: Connection?) -> Recent {
        // Cross-reconnect duplicate suppression, but never across accounts or
        // peers. The unscoped fixture/informational path has no live credential.
        .init(id:id, account:scope?.account, peer:scope == nil ? nil : peer)
    }

    // MaxFrame decodes integer and Boolean fields to their actual Swift
    // types. NSNumber bridging must not turn a floating point ID/flag into
    // proof of identity.
    private func positiveID(_ raw: Any?) -> Int? {
        guard let raw, type(of:raw) == Int.self, let id = raw as? Int, id > 0 else { return nil }
        return id
    }

    private func audioFlag(_ raw: Any?) -> Bool {
        guard let raw else { return true }
        return type(of:raw) == Bool.self && (raw as? Bool == false)
    }

    mutating func start(_ data: Fields, authenticated scope: Connection? = nil,
                        received: ContinuousClock.Instant = ContinuousClock().now,
                        now: Date = Date()) -> Bool {
        guard data["error"] == nil || data["error"] is NSNull,
              let id = data["conversationId"] as? String, !id.isEmpty, id.utf8.count <= 1024,
              let caller = positiveID(data["callerId"]),
              scope?.account != caller else { return false }
        let key = recentIdentity(id:id,peer:caller,scope:scope)
        guard !recent.contains(key) else { return false }
        remember(key)
        guard current == nil else { return false }
        current = MaxCallInvite(id: id, caller: caller)
        currentConnection = scope
        // The metadata-only notice still works for unsupported/missing VCP,
        // and screenshots. None can start a native session.
        if let scope,
           data["type"] == nil || (data["type"] as? String) == "AUDIO",
           audioFlag(data["iv"]),
           let encoded = data["vcp"] as? String,
           let invite = try? NativeVoiceInvite.decode(encoded, now: now),
           !invite.isVideo, let serviceID = invite.callsUserID, serviceID > 0 {
            pending = Pending(invite, scope: scope, id: id, caller: caller, received: received)
        }
        return true
    }

    // Call only from an explicit answer in the *current* authenticated session.
    // The deployment must independently supply its verified native client profile
    // and exact permitted WS2 origins. Never derive that policy from the invite.
    // Returning a bootstrap does not open a socket, access the mic, or report a call.
    mutating func takeForAnswer(id: String, caller: Int, connection: Connection,
                                profile: NativeVoiceClientInfo, origins: Set<NativeVoiceTLSOrigin>,
                                relayOnly: Bool, now: Date = Date(),
                                instant: ContinuousClock.Instant = ContinuousClock().now) throws
        -> NativeVoiceDirectBootstrap {
        guard let slot = pending, slot.scope == connection,
              current?.id == id, slot.id == id, current?.caller == caller, slot.caller == caller,
              let invite = slot.invite else { throw NativeVoiceSessionError.unavailable }
        // Consume on the first *matching* attempt, even if expired or disallowed.
        slot.invite = nil
        // Retain the credential-free slot until dismissal/terminal or an
        // authenticated scope close. No reusable VCP remains in this inbox.
        do {
            guard instant < slot.deadline else { throw NativeVoiceSessionError.unavailable }
            return try .incoming(invite, conversationID: id, profile: profile, allowedOrigins: origins,
                                 relayOnly: relayOnly, authorization:slot.authorization, now: now)
        } catch {
            slot.authorization.revoke()
            pending = nil
            throw error
        }
    }

    // A fallback notice timeout belongs to the exact originally displayed
    // invitation. Once a bootstrap is consumed, the lifetime of the prepared
    // or active native call belongs to its authorization/CallKit owner.
    mutating func expireUnclaimedNotice(_ noticeID: UUID) {
        guard current?.noticeID == noticeID else { return }
        if let pending, pending.invite == nil { return }
        current = nil
    }

    mutating func finish(_ message: Fields, authenticated scope: Connection? = nil) {
        guard message["error"] == nil || message["error"] is NSNull,
              message["status"] as? String != "REMOVED",
              let items = message["attaches"] as? [Fields] else { return }
        for item in items where item["_type"] as? String == "CALL" {
            guard let id = item["conversationId"] as? String, !id.isEmpty, id.utf8.count <= 1024,
                  let reason = item["hangupType"] as? String, !reason.isEmpty else { continue }
            if let scope {
                // Both the legacy CallsModule and native MaxCall distinguish
                // incoming sender from outgoing attachment contactIds. For
                // outbound records require exactly one proven peer; do not
                // infer a recipient from a group or an invalid ID list.
                guard let sender = positiveID(message["sender"]) else { continue }
                let peer: Int
                if sender == scope.account {
                    guard let contacts = item["contactIds"] as? [Any], contacts.count == 1,
                          let target = positiveID(contacts.first), target != scope.account
                    else { continue }
                    peer = target
                } else {
                    peer = sender
                }
                remember(recentIdentity(id:id,peer:peer,scope:scope))
                if currentConnection == scope && current?.id == id && current?.caller == peer {
                    current = nil
                }
            } else {
                // Unscoped legacy metadata-only test/preview path cannot
                // revoke, or poison replay suppression for, a real call.
                guard currentConnection == nil else { continue }
                remember(.init(id:id,account:nil,peer:nil))
                if current?.id == id { current = nil }
            }
        }
    }
}
