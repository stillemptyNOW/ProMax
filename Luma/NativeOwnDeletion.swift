import Foundation

// Legacy v1.3.0+124 messages.dart deleteMessages and server_outcome.dart.
// A single, current, locally originated plain SEND only. No history inference.
enum NativeOwnDeletion {
    static let opcode = 66

    // A pending sequence can exist before its queued socket send. Only
    // SEND/DELETE replies need this extra proof; other RPC behavior is
    // intentionally unchanged.
    static func replyAdmitted(opcode:Int,transmissionAdmitted:Bool) -> Bool {
        (opcode != 64 && opcode != Self.opcode) || transmissionAdmitted
    }

    static func payload(chat: Int, id: Int) -> Fields {
        ["chatId":chat,"messageIds":[id],"forMe":false,"itemType":"REGULAR"]
    }

    static func confirms(_ ack: Fields, chat: Int, id: Int) -> Bool {
        guard id > 0, NativeRemoteDeletionWire.matchesRegular(ack,chat:chat),
              let ids = ack["messageIds"] as? [Any], ids.count == 1,
              NativeRemoteDeletionWire.messageID(ids[0]) == id else { return false }
        if let flag = ack["forMe"], type(of:flag) != Bool.self || flag as? Bool != false { return false }
        if let echo = ack["messageId"], NativeRemoteDeletionWire.messageID(echo) != id { return false }
        if let nested = ack["chat"] as? Fields {
            // The documented ACK is the top-level ID list. An optional
            // nested chat may only echo its identity/regular scope, not
            // silently contradict the operation through unmodeled fields.
            guard NativeRemoteDeletionWire.matchesRegular(nested,chat:chat),
                  nested.keys.allSatisfy({ ["id","chatId","itemType","error"].contains($0) }) else { return false }
        }
        return ack.keys.allSatisfy { ["messageIds","messageId","chatId","chat","itemType","forMe","error"].contains($0) }
    }

    // Shared by copies of the loaded row. Taking this once at the queued
    // send boundary also blocks implicit repeats after an uncertain outcome.
    final class Receipt {
        let scope: NativeRemoteDeletionLedger.Scope
        let peer: Int
        let id: Int
        @MainActor private(set) var used = false

        init?(confirmed row: Fields, response: Fields, sent: String,
              scope: NativeRemoteDeletionLedger.Scope, peer: Int) {
            guard peer > 0, peer != scope.owner, scope.owner > 0,
                  NativeRemoteDeletionWire.matchesRegular(response,chat:scope.chat),
                  NativeRemoteDeletionWire.matchesRegular(row,chat:scope.chat),
                  let id = NativeRemoteDeletionWire.messageID(row["id"]),
                  NativeRemoteDeletionWire.chatID(row["sender"]) == scope.owner,
                  let text = row["text"] as? String, text.utf8.elementsEqual(sent.utf8),
                  !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  row.keys.allSatisfy({ ["id","sender","time","text","cid","chatId","status","attaches","elements","itemType"].contains($0) }),
                  row["status"] == nil || row["status"] as? String == "SENT" else { return nil }
            if response["message"] != nil {
                guard response.keys.allSatisfy({ ["message","chatId","cid","sender","itemType","error"].contains($0) }) else { return nil }
            }
            for key in ["attaches","elements"] where row[key] != nil {
                guard (row[key] as? [Any])?.isEmpty == true else { return nil }
            }
            self.scope = scope
            self.peer = peer
            self.id = id
        }

        @MainActor func take() -> Bool {
            guard !used else { return false }
            used = true
            return true
        }
    }
}
