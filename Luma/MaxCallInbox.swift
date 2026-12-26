// Temporary foreground call notice until the native media stack is available.
struct MaxCallInvite: Identifiable {
    let id: String
    let caller: Int
}

struct MaxCallInbox {
    var current: MaxCallInvite?
    private var recent: [String] = []

    private mutating func remember(_ id: String) {
        guard !recent.contains(id) else { return }
        if recent.count == 64 { recent.removeFirst() }
        recent.append(id)
    }

    mutating func start(_ data: Fields) -> Bool {
        guard let id = data["conversationId"] as? String, !id.isEmpty,
              let caller = data["callerId"] as? Int, caller != 0,
              !recent.contains(id) else { return false }
        remember(id)
        guard current == nil else { return false }
        current = MaxCallInvite(id: id, caller: caller)
        return true
    }

    mutating func finish(_ message: Fields) {
        guard message["status"] as? String != "REMOVED",
              let items = message["attaches"] as? [Fields] else { return }
        for item in items where item["_type"] as? String == "CALL" {
            guard let id = item["conversationId"] as? String, !id.isEmpty,
                  let reason = item["hangupType"] as? String, !reason.isEmpty else { continue }
            remember(id)
            if current?.id == id { current = nil }
        }
    }
}
