import Foundation

// UI preferences use stable IDs, never the displayed array index.
enum PrimaryTab: String, CaseIterable, Identifiable, Hashable {
    case chats, contacts, calls, settings
    var id: String { rawValue }
    var essential: Bool { self == .chats || self == .settings }
}

struct TabBarLayout: Equatable {
    private(set) var order: [PrimaryTab]

    init(restoring encoded: String? = nil) {
        let defaults = PrimaryTab.allCases
        guard let encoded, encoded.utf8.count <= 128, encoded.hasPrefix("v1:") else {
            order = defaults; return
        }
        let parts = encoded.dropFirst(3).split(separator:",",omittingEmptySubsequences:false)
        let parsed = parts.compactMap { PrimaryTab(rawValue:String($0)) }
        guard !parsed.isEmpty, parsed.count == parts.count,
              Set(parsed).count == parsed.count, parsed.count <= defaults.count else {
            order = defaults; return
        }
        order = parsed
        if !order.contains(.chats) { order.insert(.chats,at:0) }
        if !order.contains(.settings) { order.append(.settings) }
    }

    var encoded: String { "v1:" + order.map(\.rawValue).joined(separator:",") }

    mutating func setVisible(_ tab: PrimaryTab, _ visible: Bool) {
        if visible {
            if !order.contains(tab) { order.append(tab) }
        } else if !tab.essential {
            order.removeAll { $0 == tab }
        }
    }

    // Destination is the final index in the visible order.
    mutating func move(_ tab: PrimaryTab, to index: Int) {
        guard let old = order.firstIndex(of:tab), order.indices.contains(index), old != index else { return }
        order.remove(at:old)
        order.insert(tab,at:index)
    }

    func resolvedSelection(_ previous: PrimaryTab) -> PrimaryTab {
        order.contains(previous) ? previous : .chats
    }
}

enum MessageTapCount: Equatable { case double, triple }

enum MessageTapAction: String, CaseIterable, Equatable {
    case off, edit, deleteForEveryone, reply, copy
}

struct MessageTapPreferences: Equatable {
    var doubleTap: MessageTapAction
    var tripleTap: MessageTapAction

    init(doubleTap: MessageTapAction = .off, tripleTap: MessageTapAction = .off) {
        self.doubleTap = doubleTap
        self.tripleTap = tripleTap
    }

    init(restoring encoded: String?) {
        guard let encoded, encoded.utf8.count <= 128, encoded.hasPrefix("v1:") else {
            self.init(); return
        }
        let parts = encoded.dropFirst(3).split(separator:",",omittingEmptySubsequences:false)
        guard parts.count == 2, let double = MessageTapAction(rawValue:String(parts[0])),
              let triple = MessageTapAction(rawValue:String(parts[1])) else {
            self.init(); return
        }
        self.init(doubleTap:double,tripleTap:triple)
    }

    var encoded: String { "v1:" + doubleTap.rawValue + "," + tripleTap.rawValue }

    func action(_ count: MessageTapCount) -> MessageTapAction {
        count == .double ? doubleTap : tripleTap
    }
}

// Bind a tap to an exact message and session generation. Never share tap
// recognizers between messages without checking the target on every event.
struct MessageTapTarget: Equatable {
    let account: Int64
    let chat: Int64
    let message: String
    let generation: Int64

    var isServerTarget: Bool {
        guard account > 0, chat != 0, generation >= 0,
              let id = Int64(message), id > 0 else { return false }
        return String(id) == message
    }
}

struct MessageTapTicket: Equatable {
    let target: MessageTapTarget
    let deadline: Int64
    fileprivate let serial: UInt64
}

// No action fires until a quiet interval has elapsed AFTER the last tap.
// The UI supplies monotonic event times and schedules finish after the platform
// multi-tap timeout, cancelling on scroll, long-press, navigation or logout.
struct MessageTapSequence {
    let gapMilliseconds: Int64
    private var serial: UInt64 = 0

    private struct Pending {
        let ticket: MessageTapTicket
        let last: Int64
        let count: Int
    }
    private var pending: Pending?

    init(gapMilliseconds: Int64 = 300) {
        self.gapMilliseconds = (Int64(50)...Int64(800)).contains(gapMilliseconds) ? gapMilliseconds : 300
    }

    mutating func register(_ target: MessageTapTarget, atMillis now: Int64) -> MessageTapTicket? {
        guard target.isServerTarget, now >= 0, now <= Int64.max-gapMilliseconds else {
            cancel(); return nil
        }
        var count = 1
        if let prior = pending {
            guard now >= prior.last else { cancel(); return nil }
            if prior.ticket.target == target && now == prior.last { return prior.ticket }
            if prior.ticket.target == target && now < prior.ticket.deadline {
                count = min(prior.count + 1,4) // 4+ is deliberately not a shortcut.
            }
        }
        serial &+= 1
        let ticket = MessageTapTicket(target:target,deadline:now+gapMilliseconds,serial:serial)
        pending = Pending(ticket:ticket,last:now,count:count)
        return ticket
    }

    mutating func finish(_ ticket: MessageTapTicket, atMillis now: Int64) -> MessageTapCount? {
        guard let active = pending, active.ticket == ticket, now >= ticket.deadline else { return nil }
        pending = nil // one-shot, including single/overlong sequences
        guard now-ticket.deadline <= gapMilliseconds else { return nil } // stale UI callback
        switch active.count {
        case 2: return .double
        case 3: return .triple
        default: return nil
        }
    }

    mutating func cancel() { pending = nil }
}

struct MessageTapContext {
    let target: MessageTapTarget // built again from the current visible message
    let sender: Int64
    let sessionReady: Bool
    let confirmedRegular: Bool
    let editable: Bool
    let deleteForEveryoneSupported: Bool // default/unknown capability MUST be false
    let localOverride: Bool
    let busy: Bool
}

enum MessageTapIntent: Equatable {
    case none, presentEditor, presentDeleteConfirmation, prepareReply, copyDisplayedText
}

enum MessageTapPolicy {
    static func intent(_ action: MessageTapAction, target: MessageTapTarget, current: MessageTapContext) -> MessageTapIntent {
        guard target == current.target, target.isServerTarget, current.sessionReady,
              current.confirmedRegular, !current.busy, current.sender == target.account else { return .none }
        switch action {
        case .off: return .none
        case .edit: return current.editable && !current.localOverride ? .presentEditor : .none
        case .deleteForEveryone:
            return current.deleteForEveryoneSupported && !current.localOverride ? .presentDeleteConfirmation : .none
        case .reply: return .prepareReply
        case .copy: return .copyDisplayedText
        }
    }

    // Only call after a visible destructive confirmation and fresh session,
    // target, ownership and permission checks. The protocol caller must still
    // verify the server acknowledgement before changing local history.
    static func canCommitConfirmedDelete(_ target: MessageTapTarget, current: MessageTapContext, userConfirmed: Bool) -> Bool {
        userConfirmed && intent(.deleteForEveryone,target:target,current:current) == .presentDeleteConfirmation
    }
}
