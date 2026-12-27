import Foundation

/// Only an opaque namespace, canonical numeric pointers and deadline. Never
/// accept message bodies, notification previews, titles, sender IDs or tokens.
struct MessageReminder: Identifiable, Equatable {
    let namespace: UUID
    let chat: Int
    let message: Int
    let second: Int
    let nonce: UUID

    var date: Date { Date(timeIntervalSince1970:Double(second)) }
    var id: String { "pm.rem.1/\(namespace.uuidString)/\(chat)/\(message)/\(second)/\(nonce.uuidString)" }

    init(namespace: UUID, chat: Int, message: Int, second: Int, nonce: UUID = UUID()) {
        self.namespace = namespace; self.chat = chat; self.message = message
        self.second = second; self.nonce = nonce
    }

    init?(identifier: String) {
        guard identifier.utf8.count < 190 else { return nil }
        let p = identifier.split(separator:"/",omittingEmptySubsequences:false)
        guard p.count == 6, p[0] == "pm.rem.1", let token = UUID(uuidString:String(p[1])),
              let chat = Int(p[2]), chat != 0, let message = Int(p[3]), message > 0,
              let second = Int(p[4]), (1...253_402_300_799).contains(second),
              let nonce = UUID(uuidString:String(p[5])) else { return nil }
        self.init(namespace:token,chat:chat,message:message,second:second,nonce:nonce)
        guard id == identifier else { return nil }
    }
}

@MainActor protocol MessageReminderCenter {
    func authorize() async throws -> Bool
    func pending() async -> [String]
    func delivered() async -> [String]
    func add(_ reminder: MessageReminder) async throws
    func erase(_ identifiers: [String])
}

/// The OS is the durable catalogue. A small app-only preference holds the
/// current login's opaque namespace, not copies of notifications/messages.
@MainActor final class MessageReminders {
    struct Owner: Codable, Equatable { let account: Int; let token: UUID }
    enum Failure: Error, Equatable {
        case stale, invalidDate, denied, duplicate, full, unconfirmed
        var hint: String {
            switch self {
            case .stale: return "Сообщение или аккаунт изменились. Откройте сообщение заново."
            case .invalidDate: return "Выберите время от одной минуты до года вперёд."
            case .denied: return "Разрешите уведомления для ProMax в настройках iPhone."
            case .duplicate: return "Для этого сообщения уже назначено напоминание."
            case .full: return "Очередь уведомлений заполнена. Удалите ненужное напоминание."
            case .unconfirmed: return "iPhone не подтвердил напоминание. Оно не сохранено."
            }
        }
    }

    private let center: MessageReminderCenter
    private let read: () -> Owner?
    private let write: (Owner?) -> Void
    private let now: () -> Date
    private var inflight = Set<String>()

    init(center: MessageReminderCenter, read: @escaping () -> Owner?, write: @escaping (Owner?) -> Void,
         now: @escaping () -> Date = Date.init) {
        self.center = center; self.read = read; self.write = write; self.now = now
    }

    /// Called only on verified owner assignment, and on explicit signout.
    /// A→B→A obtains a new prefix; an old suspended cleanup can never erase
    /// a new notification. A reconnect/cold launch as the SAME owner keeps it.
    func bind(_ account: Int) {
        guard account > 0 else { return }
        if read()?.account != account { write(Owner(account:account,token:UUID())) }
        sweepOtherNamespaces()
    }

    func signOut() {
        write(nil)
        sweepOtherNamespaces()
    }

    private func sweepOtherNamespaces() {
        Task { @MainActor in
            let pending = await center.pending()
            let delivered = await center.delivered()
            let valid = read()?.token
            let ids = (pending + delivered).compactMap(MessageReminder.init(identifier:))
                .filter { $0.namespace != valid }.map(\.id)
            if !ids.isEmpty { center.erase(ids) }
        }
    }

    private struct Chat: Hashable { let namespace: UUID; let chat: Int }
    private enum Deleted { case all, ids(Set<Int>) }
    private var invalidations: [Chat:Deleted] = [:]
    private var cleaning = false

    /// A page of removed history rows queues a single OS enumeration, not
    /// one query per row. Overflow widens cancellation only within this chat.
    func deleted(account:Int, chat:Int, messages:Set<Int>?) {
        guard let owner = read(), owner.account == account else { return }
        let key = Chat(namespace:owner.token,chat:chat)
        if let messages, !messages.isEmpty {
            switch invalidations[key] {
            case .all: break
            case let .ids(previous):
                let joined = previous.union(messages)
                invalidations[key] = joined.count > 4096 ? .all : .ids(joined)
            case nil: invalidations[key] = messages.count > 4096 ? .all : .ids(messages)
            }
        } else if messages == nil { invalidations[key] = .all }
        guard !cleaning, !invalidations.isEmpty else { return }
        cleaning = true
        Task { @MainActor in
            defer { cleaning = false }
            while !invalidations.isEmpty {
                let batch = invalidations
                invalidations.removeAll()
                let pending = await center.pending()
                let delivered = await center.delivered()
                let ids = (pending + delivered).compactMap(MessageReminder.init(identifier:)).filter {
                    switch batch[Chat(namespace:$0.namespace,chat:$0.chat)] {
                    case .all: return true
                    case let .ids(keys): return keys.contains($0.message)
                    case nil: return false
                    }
                }.map(\.id)
                if !ids.isEmpty { center.erase(ids) }
            }
        }
    }

    private func current(_ owner: Owner, allowed: () -> Bool) -> Bool {
        !Task.isCancelled && read() == owner && allowed()
    }

    func list(account:Int, allowed: () -> Bool) async throws -> [MessageReminder] {
        guard let owner = read(), owner.account == account, current(owner,allowed:allowed) else { throw Failure.stale }
        let ids = await center.pending()
        guard current(owner,allowed:allowed) else { throw Failure.stale }
        return ids.compactMap(MessageReminder.init(identifier:)).filter { $0.namespace == owner.token }
            .sorted { ($0.second,$0.id) < ($1.second,$1.id) }
    }

    func remove(_ entry:MessageReminder, account:Int, allowed: () -> Bool) throws {
        guard let owner = read(), owner.account == account, owner.token == entry.namespace,
              current(owner,allowed:allowed) else { throw Failure.stale }
        center.erase([entry.id])
    }

    func schedule(account:Int, chat:Int, message:Int, date:Date, allowed: () -> Bool) async throws {
        guard let owner = read(), owner.account == account, chat != 0, message > 0,
              current(owner,allowed:allowed) else { throw Failure.stale }
        let epoch = date.timeIntervalSince1970
        guard epoch.isFinite, (1...253_402_300_799.0).contains(epoch) else { throw Failure.invalidDate }
        let entry = MessageReminder(namespace:owner.token,chat:chat,message:message,second:Int(epoch))
        func timeValid() -> Bool { (60...31_622_400).contains(entry.date.timeIntervalSince(now())) }
        guard timeValid() else { throw Failure.invalidDate }
        let key = "\(owner.token)/\(chat)/\(message)"
        guard inflight.insert(key).inserted else { throw Failure.duplicate }
        defer { inflight.remove(key) }
        let granted = try await center.authorize()
        guard current(owner,allowed:allowed) else { throw Failure.stale }
        guard granted else { throw Failure.denied }
        let pending = await center.pending()
        guard current(owner,allowed:allowed) else { throw Failure.stale }
        guard !pending.compactMap(MessageReminder.init(identifier:)).contains(where:{
            $0.namespace == owner.token && $0.chat == chat && $0.message == message
        }) else { throw Failure.duplicate }
        // Leave headroom for the app's unrelated notifications. Count other
        // in-flight reservations too; do not cancel another request to fit.
        guard pending.count + inflight.count <= 60 else { throw Failure.full }
        guard timeValid() else { throw Failure.invalidDate }
        do {
            try await center.add(entry)
            guard current(owner,allowed:allowed) else { throw Failure.stale }
            let confirmed = await center.pending()
            guard current(owner,allowed:allowed) else { throw Failure.stale }
            guard confirmed.contains(entry.id) else { throw Failure.unconfirmed }
        } catch {
            // Unique nonce: never cancel a newer call for the same message.
            center.erase([entry.id]); throw error
        }
    }
}

#if canImport(UserNotifications)
import UserNotifications

/// Maintain the app's previous (silent) foreground behavior for all other
/// requests. Never replace a delegate installed by another feature.
private final class ReminderForegroundDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderForegroundDelegate()
    static let key = "promax.reminders.owner.v1"
    static func storedOwner() -> MessageReminders.Owner? {
        UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(MessageReminders.Owner.self,from:$0) }
    }
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
                                withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {
        guard let entry = MessageReminder(identifier:notification.request.identifier),
              entry.namespace == Self.storedOwner()?.token else { completionHandler([]); return }
        completionHandler([.banner,.list,.sound])
    }
}
@MainActor struct IOSMessageReminderCenter: MessageReminderCenter {
    let center = UNUserNotificationCenter.current()
    func authorize() async throws -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined: return try await center.requestAuthorization(options:[.alert,.sound])
        default: return false
        }
    }
    func pending() async -> [String] { await center.pendingNotificationRequests().map(\.identifier) }
    func delivered() async -> [String] { await center.deliveredNotifications().map(\.request.identifier) }
    static func request(_ reminder: MessageReminder) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "ProMax"; content.body = "Вы просили напомнить о сообщении."; content.sound = .default
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        var c = calendar.dateComponents([.year,.month,.day,.hour,.minute,.second],from:reminder.date)
        c.calendar = calendar; c.timeZone = calendar.timeZone
        return UNNotificationRequest(identifier:reminder.id,content:content,
            trigger:UNCalendarNotificationTrigger(dateMatching:c,repeats:false))
    }
    func add(_ reminder: MessageReminder) async throws {
        try await center.add(Self.request(reminder))
    }
    func erase(_ identifiers:[String]) {
        center.removePendingNotificationRequests(withIdentifiers:identifiers)
        center.removeDeliveredNotifications(withIdentifiers:identifiers)
    }
}
extension MessageReminders {
    static func device() -> MessageReminders {
        let adapter = IOSMessageReminderCenter()
        if adapter.center.delegate == nil { adapter.center.delegate = ReminderForegroundDelegate.shared }
        let key = ReminderForegroundDelegate.key
        return MessageReminders(center:adapter,read:ReminderForegroundDelegate.storedOwner,write:{ owner in
            if let owner { UserDefaults.standard.set(try? JSONEncoder().encode(owner),forKey:key) }
            else { UserDefaults.standard.removeObject(forKey:key) }
        })
    }
}
#endif

#if DEBUG
/// Synthetic sessions have no access to device notifications or real preferences.
@MainActor final class PreviewReminderCenter: MessageReminderCenter {
    var ids = [String]()
    func authorize() async throws -> Bool { true }
    func pending() async -> [String] { ids }
    func delivered() async -> [String] { [] }
    func add(_ reminder: MessageReminder) async throws { ids.append(reminder.id) }
    func erase(_ identifiers:[String]) { ids.removeAll { identifiers.contains($0) } }
}
extension MessageReminders {
    static func preview() -> MessageReminders {
        var owner: Owner?
        return MessageReminders(center:PreviewReminderCenter(),read:{owner},write:{owner = $0})
    }
}
#endif
