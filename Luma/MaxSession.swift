import SwiftUI
import Security
import UserNotifications

struct RemoteChat: Identifiable {
    let id: Int
    var peer: Int? = nil
    var title: String
    var preview: String
    var time: Int
    var unread: Int
    var muted: Bool
    var peerReadMark: Int? = nil
    var suspectsForwardProtection = false
    enum Metadata: Hashable { case title, peer, muted, unread, peerReadMark }
    var knownMetadata: Set<Metadata> = []
    var liveMetadata: Set<Metadata> = []
}

struct RemoteMessage: Identifiable {
    let id: String
    let time: Int
    let sender: Int
    var text: String
    let quote: String?
    let quoteSender: Int?
    let forwardAttribution: NativeForwardAttribution?
    let forwardRecord: NativeForwardRecord?
    let forwardProof: NativeForwardProof?
    let suspectsForwardProtection: Bool
    let editable: Bool
    let fire:Int?
    let spans:[Fields]
    init?(_ raw: Fields) {
        guard let id = raw["id"], !(id is Bool), id is String || id is Int,
              let time = MaxReadReceiptPolicy.integer(raw["time"]) else { return nil }
        self.id = String(describing: id)
        self.time = time
        fire = (raw["delayedAttributes"] as? Fields)?["timeToFire"] as? Int
        let link = raw["link"] as? Fields
        let quoted = link?["message"] as? Fields
        let linkType = (link?["type"] as? String)?.uppercased()
        let rawText = (raw["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let attribution = NativeForwardAttribution.decode(raw)
        forwardAttribution = attribution
        // Decode the original server row, never the displayed/local edited text.
        // Native plaintext verification for legacy encrypted PHOTO/FILE is not ready.
        forwardRecord = NativeForwardRecord.decode(raw)
        forwardProof = NativeForwardProof.decode(raw)
        suspectsForwardProtection = NativeForwardRecord.suspectedProtection(raw)
        if attribution != nil, rawText == nil, attribution?.originalText != nil {
            spans = quoted?["elements"] as? [Fields] ?? []
        } else { spans = raw["elements"] as? [Fields] ?? [] }
        quote = linkType == "REPLY" ? quoted?["text"] as? String : nil
        // Only a genuine REPLY may identify the author of a reply.
        if linkType == "REPLY",
           let value = quoted?["sender"], !(value is Bool), let author = value as? Int, author > 0 {
            quoteSender = author
        } else { quoteSender = nil }
        editable = linkType != "FORWARD" && raw["text"] is String && (raw["attaches"] as? [Any] ?? []).isEmpty && (raw["elements"] as? [Any] ?? []).isEmpty
        sender = MaxReadReceiptPolicy.integer(raw["sender"]) ?? 0
        text = rawText ?? attribution?.summary ?? "Вложение или событие"
    }
}

// MAX DIALOG participants map user ID to a read-through timestamp. The
// legacy client also consumes NOTIF_MARK 130 with chatId/userId/mark.
// Unknown or malformed marks never become a double check.
enum MaxReadReceiptPolicy {
    enum Status: Equatable { case sent, read }

    static func integer(_ raw: Any?) -> Int? {
        guard let raw, !(raw is Bool) else { return nil }
        return raw as? Int
    }

    static func mark(_ raw: Any?) -> Int? {
        guard let mark = integer(raw), (1...253_402_300_799_999).contains(mark) else { return nil }
        return mark
    }

    static func status(_ item:RemoteMessage, in chat:RemoteChat?, owner:Int) -> Status? {
        guard owner > 0, item.sender == owner, item.fire == nil,
              let id = Int(item.id), id > 0, mark(item.time) != nil else { return nil }
        // Displayed rows originate from server history/events or a confirmed
        // SEND response; there are no optimistic local messages in this model.
        if let peer = chat?.peer, peer > 0, peer != owner,
           let value = chat?.peerReadMark, let peerMark = mark(value), peerMark >= item.time { return .read }
        return .sent
    }
}

enum SessionKey {
    static func query(_ name: String) -> Fields {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.stillemptynow.promax.max", kSecAttrAccount as String: name]
    }
    static func get(_ name: String = "active") throws -> String? {
        if ScreenshotFixture.active { return nil }
        var q = query(name)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw WireError.missing }
        return String(decoding: bytes, as: UTF8.self)
    }
    static func set(_ token: String?, _ name: String = "active") throws {
        if ScreenshotFixture.active { return }
        let query = Self.query(name)
        guard let token else {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw WireError.missing }
            return
        }
        let values: Fields = [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData as String: Data(token.utf8)]
        let result = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            guard SecItemAdd(query.merging(values) { _, rhs in rhs } as CFDictionary, nil) == errSecSuccess else { throw WireError.missing }
        } else if result != errSecSuccess { throw WireError.missing }
    }
}

@MainActor final class MaxSession: ObservableObject {
    enum Stage { case initial, code, password, syncing, ready, offline }
    @Published var stage: Stage = .initial
    @Published var issue: String?
    @Published var busy = false
    @Published var chats: [Int: RemoteChat] = [:]
    @Published var messages: [Int: [RemoteMessage]] = [:]
    @Published var names: [Int: String] = [:]
    @Published var callInbox = MaxCallInbox()
    @Published var calls: [MaxCall] = []
    @Published var callsIssue = false
    @Published var loadingCalls = false
    private var activity: Task<Void,Never>?
    private var retry: Task<Void,Never>?
    @Published var exhausted = Set<Int>()
    @Published var loading = Set<Int>()
    private(set) var account = 0
    private var challenge = ""
    private let provisionalLogin = ProvisionalLogin()
    private var socket: URLSessionWebSocketTask?
    private var sequence = 0
    private struct Pending {
        let opcode: Int
        let result: CheckedContinuation<Fields, Error>
        let timeout: Task<Void, Never>
    }
    private var waiting: [Int: Pending] = [:]
    private var generation = 0
    // Scoped to the account, not to a disposable view or connection generation.
    // These unresolved references are in memory only, not a durable outbox.
    private var forwardLedger = NativeForwardLedger()
    private var forwardDispatchInProgress = false
    private let network = URLSession(configuration: .ephemeral)

    private func close() {
        activity?.cancel()
        retry?.cancel()
        generation += 1
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        for request in waiting.values {
            request.timeout.cancel()
            request.result.resume(throwing: WireError.disconnected)
        }
        waiting.removeAll()
        loading.removeAll()
        callInbox.current = nil
    }

    private func lost() {
        close()
        stage = .offline
        issue = "Соединение с MAX прервано. Проверьте сеть и повторите вход."
        if account != 0 {
            retry = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(4)) } catch { return }
                guard let self, self.stage == .offline, UIApplication.shared.applicationState == .active else { return }
                self.retry = nil
                await self.authenticate()
            }
        }
    }

    #if DEBUG
    var fixture: ((Int, Fields?) throws -> Fields)?
    func receiveFixture(_ frame: MaxFrame) {
        guard fixture != nil else { return }
        event(frame)
    }
    #endif

    private func request(_ op: Int, _ data: Fields? = nil, forwardScope: NativeForwardScope? = nil) async throws -> Fields {
        if let forwardScope, currentForwardScope != forwardScope { throw WireError.disconnected }
        #if DEBUG
        if let fixture { return try fixture(op,data) }
        #endif
        guard let socket else { throw WireError.disconnected }
        if sequence >= 65535 { lost(); throw WireError.disconnected }
        sequence += 1
        let id = sequence
        let packet = try MaxFrame.pack(op, id, data)
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                guard let self, self.socket === socket else { return }
                self.waiting.removeValue(forKey: id)?.result.resume(throwing: WireError.disconnected)
            }
            waiting[id] = Pending(opcode: op, result: continuation, timeout: timer)
            Task {
                // A request queued before account replacement must not escape
                // through a stale socket or clear a new socket's sequence.
                guard self.socket === socket else { return }
                if let forwardScope {
                    guard self.currentForwardScope == forwardScope else {
                        if let pending = self.waiting.removeValue(forKey: id) {
                            pending.timeout.cancel()
                            pending.result.resume(throwing: WireError.disconnected)
                        }
                        return
                    }
                }
                do { try await socket.send(.data(packet)) }
                catch { if self.socket === socket { self.lost() } }
            }
        }
    }

    private func connect() async throws {
        close()
        #if DEBUG
        if fixture != nil { return }
        #endif
        sequence = 0
        var req = URLRequest(url: URL(string: "wss://api.oneme.ru/websocket")!)
        let agent = "ProMax/0.1.0 (iPhone; iOS \(UIDevice.current.systemVersion))"
        req.setValue("https://web.max.ru", forHTTPHeaderField: "Origin")
        req.setValue(agent, forHTTPHeaderField: "User-Agent")
        let task = network.webSocketTask(with: req)
        socket = task
        task.maximumMessageSize = MaxFrame.limit + 10
        task.resume()
        activity = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(25)) } catch { return }
                guard self?.socket === task else { break }
                task.sendPing { error in
                    if error != nil { Task { @MainActor in if self?.socket === task { self?.lost() } } }
                }
            }
        }
        Task {
            do {
                while self.socket === task {
                    let msg = try await task.receive()
                    guard self.socket === task, case .data(let data) = msg else { throw WireError.malformed }
                    let f = try await Task.detached { try MaxFrame.parse(data) }.value
                    guard self.socket === task else { break }
                    if f.cmd == 0 {
                        if f.opcode == 1 { try await task.send(.data(MaxFrame.pack(1,f.sequence,nil,cmd:1))) }
                        else { self.event(f) }
                    } else if let pending = self.waiting.removeValue(forKey: f.sequence) {
                        pending.timeout.cancel()
                        if pending.opcode != f.opcode || f.cmd != 1 || f.fields["error"] is String {
                            pending.result.resume(throwing: WireError.rejected)
                        } else { pending.result.resume(returning: f.fields) }
                    }
                }
            } catch { if self.socket === task { self.lost() } }
        }
        let device = UserDefaults.standard.string(forKey:"max.device") ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(device,forKey:"max.device")
        let model = DeviceProfile(rawValue:UserDefaults.standard.string(forKey:"session.profile") ?? "") ?? .standard
        let screen = UIScreen.main
        let profile: Fields = ["deviceType":"WEB","pushDeviceType":"WEBPUSH","locale":"ru","deviceLocale":"ru","osVersion":"iOS","deviceName":model == .standard ? "ProMax iPhone" : model.rawValue,"headerUserAgent":agent,"isPwa":false,"appVersion":"26.9.6","screen":model.screen ?? "\(Int(screen.bounds.height))x\(Int(screen.bounds.width)) \(screen.scale)x","timezone":TimeZone.current.identifier]
        _ = try await request(6,["deviceId":device,"userAgent":profile])
    }

    func authenticate(_ value: String = "") async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        issue = nil
        do {
            switch stage {
            case .initial, .offline, .ready:
                if provisionalLogin.validToken() != nil {
                    stage = .offline
                    try await connect()
                    guard let pending = provisionalLogin.validToken() else {
                        close()
                        stage = .initial
                        issue = "Время повторного входа истекло. Запросите новый код."
                        return
                    }
                    try await login(pending)
                    return
                }
                let saved: String?
                #if DEBUG
                saved = fixture == nil ? try SessionKey.get() : nil
                #else
                saved = try SessionKey.get()
                #endif
                if saved == nil && value.isEmpty {
                    if stage == .offline { close() }
                    stage = .initial
                    return
                }
                try await connect()
                if let saved { try await login(saved); return }
                let phone = value.filter { $0.isASCII && $0.isNumber }
                guard (7...15).contains(phone.count) else { issue = "Проверьте номер с кодом страны."; return }
                let result = try await request(17,["phone":"+" + phone,"type":"START_AUTH","language":"ru"])
                guard let token = result["token"] as? String, !token.isEmpty else { throw WireError.malformed }
                challenge = token
                stage = .code
            case .code, .password:
                let response = stage == .code
                    ? try await request(18,["token":challenge,"verifyCode":value,"authTokenType":"CHECK_CODE"])
                    : try await request(115,["trackId":challenge,"password":value])
                if let track = (response["passwordChallenge"] as? Fields)?["trackId"] as? String {
                    challenge = track
                    stage = .password
                    return
                }
                guard let attrs = response["tokenAttrs"] as? Fields, let loginData = attrs["LOGIN"] as? Fields,
                      let token = loginData["token"] as? String, !token.isEmpty else { throw WireError.malformed }
                challenge = ""
                provisionalLogin.begin(token)
                try await login(token)
            case .syncing: break
            }
        } catch {
            switch provisionalLogin.failed(with:error) {
            case .retry:
                close()
                stage = .offline
                issue = "Связь прервалась. Попробуйте подключиться снова без нового кода."
                return
            case .restart:
                close()
                stage = .initial
                challenge = ""
                issue = "Не удалось подтвердить сессию MAX. Запросите новый код."
                return
            case .notPending:
                break
            }
            if stage == .syncing || stage == .ready {
                if account == 0 { close() }
                stage = .offline
            }
            issue = error is WireError && (stage == .code || stage == .password)
                ? "MAX не подтвердил вход. Проверьте данные или начните заново."
                : "Не удалось подключиться к MAX или получить данные сессии. Попробуйте ещё раз."
        }
    }

    func clear() {
        guard !busy else { return }
        provisionalLogin.clear()
        close()
        do { try SessionKey.set(nil) } catch { issue = "Не удалось удалить ключ сессии."; return }
        challenge = ""
        chats = [:]; names = [:]; messages = [:]; exhausted = []
        calls = []; callsIssue = false; loadingCalls = false
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        account = 0; issue = nil; callInbox = MaxCallInbox(); stage = .initial
    }

    private func storeLogin(_ token:String) throws {
        #if DEBUG
        if fixture != nil { return }
        #endif
        try SessionKey.set(token)
    }

    private func login(_ token: String) async throws {
        stage = .syncing
        let response = try await request(19, ["token":token,"interactive":true,"presenceSync":-1,"chatsSync":-1,"contactsSync":-1])
        guard let profile = response["profile"] as? Fields, let me = profile["contact"] as? Fields,
              let own = me["id"] as? Int, own != 0 else { throw WireError.malformed }
        try storeLogin((response["token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? token)
        provisionalLogin.clear()
        if account != own { callInbox = MaxCallInbox() }
        account = own
        chats = [:]; names = [:]; messages = [:]; exhausted = []
        calls = []; callsIssue = false; loadingCalls = false
        if response["contacts"] == nil {
            let current = generation
            if let contacts = try? await request(8,["contactsSync":0]) { apply(contacts) }
            guard current == generation else { throw WireError.disconnected }
        }
        apply(response)
        var marker = response["chatMarker"] as? Int
        var seen = Set<Int>()
        while let cursor = marker, cursor > 0 {
            guard seen.count < 200, seen.insert(cursor).inserted else { throw WireError.limit }
            let page = try await request(53,["marker":cursor,"count":50])
            guard let list = page["chats"] as? [Fields] else { throw WireError.malformed }
            if list.isEmpty { break }
            apply(page)
            marker = page["marker"] as? Int
            if marker == cursor { break }
        }
        stage = .ready
    }

    func loadCalls() async {
        guard stage == .ready, !loadingCalls else { return }
        let current = generation
        loadingCalls = true
        callsIssue = false
        defer { if current == generation { loadingCalls = false } }
        do {
            let data = try await request(79,[:])
            guard current == generation, let rows = data["history"] as? [Fields] else { throw WireError.malformed }
            calls = rows.compactMap { MaxCall($0, own: account) }
            let ids = Set(calls.map(\.peer).filter { $0 != 0 && names[$0] == nil })
            if !ids.isEmpty, let data = try? await request(32, ["contactIds":Array(ids.prefix(100))]), current == generation {
                apply(data)
            }
        } catch { if current == generation { callsIssue = true } }
    }

    private func apply(_ data: Fields, live: Bool = false) {
        for contact in data["contacts"] as? [Fields] ?? [] {
            guard let id = contact["id"] as? Int, let labels = contact["names"] as? [Fields],
                  let name = labels.first(where: { $0["type"] as? String == "ONEME" }) ?? labels.first else { continue }
            let full = [name["firstName"],name["lastName"]].compactMap { $0 as? String }.joined(separator:" ")
            names[id] = name["name"] as? String ?? full
        }
        for item in data["chats"] as? [Fields] ?? [] {
            guard let id = item["id"] as? Int else { continue }
            let participants = item["participants"] as? Fields
            let other = participants?.keys.compactMap { Int($0) }.first { $0 != account }
            let title = [item["title"] as? String,other.flatMap { names[$0] }].compactMap { $0 }.first { !$0.isEmpty }
            let type = item["type"] as? String
            let unread = item["newMessages"] as? Int
            let muted = item["muted"] as? Bool
            let last = item["lastMessage"] as? Fields
            // Only an exact DIALOG participant pair for this account may
            // establish a direct peer. Partial updates preserve a known peer.
            let dialogPeer: Int?
            if type == "DIALOG", account > 0, let participants, participants.count == 2,
               participants[String(account)] != nil, let other, other > 0,
               participants[String(other)] != nil {
                dialogPeer = other
            } else { dialogPeer = nil }
            var entry = RemoteChat(id:id,peer:dialogPeer,title:title ?? "Чат \(id)",preview:last?["text"] as? String ?? "",time:last?["time"] as? Int ?? 0,unread:unread ?? 0,muted:muted ?? false)
            entry.suspectsForwardProtection = NativeForwardRecord.suspectedProtection(item) ||
                (last.map { NativeForwardRecord.suspectedProtection($0) } ?? false)
            if title != nil { entry.knownMetadata.insert(.title) }
            if let type, type != "DIALOG" || dialogPeer != nil { entry.knownMetadata.insert(.peer) }
            if let peer = dialogPeer, let mark = MaxReadReceiptPolicy.mark(participants?[String(peer)]) {
                entry.knownMetadata.insert(.peerReadMark)
                entry.peerReadMark = mark
            }
            if muted != nil { entry.knownMetadata.insert(.muted) }
            if unread != nil { entry.knownMetadata.insert(.unread) }
            if live { entry.liveMetadata = entry.knownMetadata }
            if let current = chats[id] {
                // Known protection never disappears merely because a later
                // chat-list snapshot omitted the old marker.
                entry.suspectsForwardProtection = entry.suspectsForwardProtection || current.suspectsForwardProtection
                let reportedPeer = entry.peer
                let suppliedMark = entry.knownMetadata.contains(.peerReadMark)
                // A message timestamp is not a metadata revision. Live updates win even
                // without a new message; stale snapshots can still fill missing fields.
                let older = current.time > entry.time
                var preserve = current.knownMetadata.subtracting(entry.knownMetadata)
                if !live {
                    preserve.formUnion(current.liveMetadata)
                    if older { preserve.formUnion(current.knownMetadata) }
                }
                if preserve.contains(.title) { entry.title = current.title }
                if preserve.contains(.peer) { entry.peer = current.peer }
                if entry.peer == current.peer {
                    // A valid peer watermark is monotonic. Missing, malformed
                    // or older snapshots cannot roll it back.
                    if reportedPeer != entry.peer {
                        entry.peerReadMark = current.peerReadMark
                    } else if let oldMark = current.peerReadMark {
                        entry.peerReadMark = max(oldMark, entry.peerReadMark ?? 0)
                    }
                } else if reportedPeer != entry.peer {
                    entry.peerReadMark = nil
                }
                if preserve.contains(.muted) { entry.muted = current.muted }
                if preserve.contains(.unread) { entry.unread = current.unread }
                entry.knownMetadata.formUnion(current.knownMetadata)
                entry.liveMetadata.formUnion(current.liveMetadata)
                // A replacement peer cannot inherit old MARK data or live
                // authority from another participant.
                if current.peer != entry.peer {
                    entry.knownMetadata.remove(.peerReadMark)
                    entry.liveMetadata.remove(.peerReadMark)
                    if suppliedMark && reportedPeer == entry.peer {
                        entry.knownMetadata.insert(.peerReadMark)
                        if live { entry.liveMetadata.insert(.peerReadMark) }
                    } else { entry.peerReadMark = nil }
                }
                if older {
                    entry.time = current.time
                    entry.preview = current.preview
                }
            }
            if entry.peer == nil || entry.peerReadMark == nil {
                entry.peerReadMark = nil
                entry.knownMetadata.remove(.peerReadMark)
                entry.liveMetadata.remove(.peerReadMark)
            }
            chats[id] = entry
        }
    }

    func history(_ id: Int, older: Bool = false) async {
        guard stage == .ready, loading.insert(id).inserted else { return }
        let current = generation
        defer { if generation == current { loading.remove(id) } }
        let from = (older ? messages[id]?.first?.time : nil) ?? Int(Date().timeIntervalSince1970*1000)+60000
        do {
            let page = try await request(49,["chatId":id,"from":from,"backward":50,"forward":0,"getMessages":true])
            guard generation == current, let rows = page["messages"] as? [Fields] else { throw WireError.malformed }
            let batch = rows.compactMap(RemoteMessage.init)
            if rows.count < 50 || (older && !batch.contains { $0.time < from }) { exhausted.insert(id) }
            merge(batch,id)
        } catch { if current == generation { issue = "Не удалось загрузить историю." } }
    }

    private func merge(_ rows: [RemoteMessage], _ id: Int) {
        var merged = Dictionary(uniqueKeysWithValues: (messages[id] ?? []).map { ($0.id,$0) })
        for row in rows {
            merged[row.id] = row
            if account > 0, let proof = row.forwardProof {
                forwardLedger.resolve(accountID:account,destination:id,proof:proof)
            }
        }
        messages[id] = merged.values.sorted { ($0.time,$0.id) < ($1.time,$1.id) }
        if let latest = messages[id]?.last, var chat = chats[id], latest.time >= chat.time {
            chat.preview = latest.text; chat.time = latest.time; chats[id] = chat
        }
    }

    var currentForwardScope: NativeForwardScope? {
        guard stage == .ready, account > 0 else { return nil }
        return NativeForwardScope(accountID: account, generation: generation)
    }

    func forwardSource(_ item: RemoteMessage, in chatID: Int) -> NativeForwardSource? {
        guard let scope = currentForwardScope, let chat = chats[chatID], !hasSuspectedForwardProtection(chatID),
              let record = item.forwardRecord, Int(item.id) == record.id else { return nil }
        let author = record.senderID == account ? "Вы" : (names[record.senderID] ?? "Пользователь MAX")
        return NativeForwardSource(scope: scope, chatID: chatID, title: chat.title,
                                   author: author, records: [record])
    }

    func forwardRecipients() -> [NativeForwardRecipient] {
        guard currentForwardScope != nil else { return [] }
        return chats.values.filter { $0.id != 0 }.sorted {
            if $0.time != $1.time { return $0.time > $1.time }
            return $0.id < $1.id
        }.map {
            let preview = hasSuspectedForwardProtection($0.id) ? "Содержимое скрыто" : $0.preview
            return NativeForwardRecipient(id:$0.id,title:$0.title,preview:preview,isContact:$0.peer != nil)
        }
    }

    private func hasSuspectedForwardProtection(_ chatID:Int) -> Bool {
        guard let chat = chats[chatID] else { return true }
        if chat.suspectsForwardProtection || NativeForwardRecord.suspectedOpaqueText(chat.preview) { return true }
        return messages[chatID]?.contains {
            $0.suspectsForwardProtection || NativeForwardRecord.suspectedOpaqueText($0.text)
        } == true
    }

    func sendForward(_ source: NativeForwardSource, destinations: [Int],
                     confirmed: Bool) async -> NativeForwardReport {
        guard !forwardDispatchInProgress else {
            return NativeForwardService.notSent(source,destinations:destinations,problem:.busy)
        }
        forwardDispatchInProgress = true
        defer { forwardDispatchInProgress = false }
        var needsHistory = Set<Int>()
        let transport = NativeForwardTransport(
            currentScope: { [weak self] in self?.currentForwardScope },
            chatAvailable: { [weak self] id in self?.chats[id] != nil },
            locallyProtected: { [weak self] chatID in
                // No active local lock/E2EE runtime is integrated yet. Reject
                // known/suspected old E2EE indicators already visible locally.
                // This is not a guarantee an old-client chat is unencrypted;
                // future E2EE integration must enforce its authoritative state.
                guard let self, self.currentForwardScope == source.scope else { return true }
                return self.hasSuspectedForwardProtection(chatID)
            },
            request: { [weak self] op, body in
                guard let self, self.currentForwardScope == source.scope else { throw WireError.disconnected }
                return try await self.request(op, body, forwardScope: source.scope)
            },
            acknowledge: { [weak self] target, raw in
                guard let self, self.currentForwardScope == source.scope else { return }
                if let row = RemoteMessage(raw) { self.merge([row], target) }
                else { needsHistory.insert(target) }
            },
            previouslyUncertain: { [weak self] reference in
                self?.forwardLedger.blocks(reference) ?? true
            },
            recordUncertain: { [weak self] attempt in
                guard let self else { return }
                self.forwardLedger.mark(attempt)
                needsHistory.insert(attempt.reference.destination)
                // A push may have arrived before the request failed. Only a
                // real server row with the exact reference and cid can settle it.
                if self.account == attempt.reference.accountID {
                    for row in self.messages[attempt.reference.destination] ?? [] {
                        if let proof = row.forwardProof {
                            self.forwardLedger.resolve(accountID:self.account,destination:attempt.reference.destination,proof:proof)
                        }
                    }
                }
            }
        )
        let report = await NativeForwardService.send(source, destinations: destinations,
                                                      confirmed: confirmed, transport: transport)
        // Fetch latest history for real-ID-only ACKs and ambiguous requests,
        // never infer delivery from matching text or time.
        for target in needsHistory.sorted() {
            guard currentForwardScope == source.scope else { break }
            await history(target)
        }
        guard currentForwardScope == source.scope else { return report }
        let reconciled = report.units.map { unit -> NativeForwardUnitResult in
            guard unit.status == .uncertain, let cid = unit.cid,
                  let original = source.records.first(where:{ $0.id == unit.sourceMessage }) else { return unit }
            let reference = NativeForwardReference(accountID:source.scope.accountID,sourceChat:source.chatID,
                                                    sourceMessage:unit.sourceMessage,destination:unit.destination)
            let attempt = NativeForwardPending(reference:reference,cid:cid,
                                               originalChat:original.attribution?.originalChatID,
                                               originalMessage:original.attribution?.originalMessageID)
            let proofs = (messages[unit.destination] ?? []).compactMap(\.forwardProof).filter {
                attempt.matches(accountID:source.scope.accountID,destination:unit.destination,proof:$0)
            }
            guard Set(proofs.map(\.serverID)).count == 1, let proof = proofs.first else { return unit }
            forwardLedger.resolve(accountID:source.scope.accountID,destination:unit.destination,proof:proof)
            return NativeForwardUnitResult(destination:unit.destination,sourceMessage:unit.sourceMessage,
                                           cid:cid,status:.confirmed(serverID:proof.serverID))
        }
        return NativeForwardReport(units:reconciled)
    }

    func send(_ text: String, to id: Int, reply:RemoteMessage? = nil, formatted:Bool = false, at date:Date? = nil, notify:Bool = true) async -> Bool {
        guard stage == .ready, chats[id] != nil, !text.isEmpty else { return false }
        let current = generation
        do {
            let content = MessageFormat(text,enabled:formatted)
            var body:Fields = ["cid":-Int.random(in:1...Int.max/2),"text":content.text,"elements":content.spans,"attaches":[Any]()]
            if let date {
                guard date.timeIntervalSinceNow > 10 else { issue = "Выберите время в будущем."; return false }
                body["delayedAttributes"] = ["timeToFire":Int(date.timeIntervalSince1970*1000),"notifySender":true] as Fields
            }
            if let reply {
                guard let target = Int(reply.id) else { throw WireError.malformed }
                body["link"] = ["type":"REPLY","chatId":id,"messageId":target] as Fields
            }
            let result = try await request(64,["chatId":id,"message":body,"notify":notify])
            guard current == generation else { return false }
            if date != nil {
                let sent = result["message"] as? Fields ?? result
                if sent["delayedAttributes"] == nil {
                    issue = "MAX принял запрос без подтверждения времени. Проверьте отложенные и историю до повтора."
                }
                return true
            }
            if let row = RemoteMessage(result["message"] as? Fields ?? result) { merge([row],id) }
            else { await history(id) }
            return true
        } catch { issue = "Доставка не подтверждена. Проверьте историю перед повтором."; return false }
    }

    private func event(_ frame: MaxFrame) {
        guard stage == .ready || stage == .syncing else { return }
        let data = frame.fields
        var alert = false
        if frame.opcode == 137 { alert = callInbox.start(data) }
        if frame.opcode == 128, let message = data["message"] as? Fields { callInbox.finish(message) }
        if frame.opcode == 131, let person = data["contact"] as? Fields { apply(["contacts":[person]]) }
        if frame.opcode == 130, account > 0,
           (data["setAsUnread"] == nil || data["setAsUnread"] as? Bool == false),
           let id = MaxReadReceiptPolicy.integer(data["chatId"]),
           let reader = MaxReadReceiptPolicy.integer(data["userId"]),
           reader > 0, reader != account, let mark = MaxReadReceiptPolicy.mark(data["mark"]),
           var chat = chats[id], chat.peer == reader {
            chat.peerReadMark = max(chat.peerReadMark ?? 0,mark)
            chat.knownMetadata.insert(.peerReadMark)
            chat.liveMetadata.insert(.peerReadMark)
            chats[id] = chat
        }
        if frame.opcode == 135, let chat = data["chat"] as? Fields { apply(["chats":[chat]],live:true) }
        if frame.opcode == 128, let id = data["chatId"] as? Int, let raw = data["message"] as? Fields, let row = RemoteMessage(raw) {
            if let fire = row.fire, fire > Int(Date().timeIntervalSince1970*1000) { return }
            if chats[id] == nil { chats[id] = RemoteChat(id:id,title:"Чат \(id)",preview:"",time:0,unread:0,muted:false) }
            alert = row.sender != account && chats[id]?.muted == false && messages[id]?.contains(where: { $0.id == row.id }) != true
            merge([row],id)
        }
        if alert && UIApplication.shared.applicationState != .active && UserDefaults.standard.bool(forKey:"max.alerts") {
            let content = UNMutableNotificationContent()
            content.title = "ProMax"
            content.body = frame.opcode == 137 ? "Входящий звонок MAX" : "Новое сообщение MAX"
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString, content:content, trigger:nil))
        }
    }
}

extension MaxSession {
    private var pushName: String { "push.\(account)" }
    var hasPush: Bool { (try? SessionKey.get(pushName)) != nil }

    func bindPush(_ binding: PushBinding?) async throws {
        guard stage == .ready, account != 0 else { throw WireError.disconnected }
        let name = pushName
        let current = generation
        let previous = try SessionKey.get(name)
        guard let endpoint = binding?.endpoint ?? previous, previous == nil || binding == nil else { throw WireError.missing }
        _ = try await request(22,["subscribe":binding != nil,"pushToken":endpoint,"secretKey":binding?.secret ?? "","publicKey":binding?.key ?? ""])
        guard current == generation else { throw WireError.disconnected }
        try SessionKey.set(binding?.endpoint,name)
    }

    func conference() async throws -> URL {
        guard stage == .ready else { throw WireError.disconnected }
        let current = generation
        let id = UUID().uuidString.lowercased()
        let created = try await request(76,["conversationId":id])
        guard generation == current else { throw WireError.disconnected }
        var link = created["joinLink"] as? String ?? ""
        if link.isEmpty {
            let result = try await request(84,["conversationId":created["conversationId"] as? String ?? id])
            link = result["joinLink"] as? String ?? ""
        }
        guard current == generation,
              let range = link.range(of:"^(?:https://max[.]ru/)?(?:joincall/)?[a-zA-Z0-9_-]{1,512}$",options:.regularExpression),
              range == (link.startIndex..<link.endIndex), let token = link.split(separator:"/").last,
              let url = URL(string:"https://max.ru/joincall/" + String(token)) else { throw WireError.malformed }
        return url
    }
}

extension MaxSession {
    func delayed(_ chat:Int) async throws -> [RemoteMessage] {
        guard stage == .ready, chats[chat] != nil else { throw WireError.missing }
        let current = generation
        let page = try await request(49,["chatId":chat,"itemType":"DELAYED","from":1,"backward":150,"forward":0,"backwardTime":0,"forwardTime":0,"getChat":false,"getMessages":true,"interactive":true])
        guard current == generation, let rows = page["messages"] as? [Fields] else { throw WireError.malformed }
        return rows.compactMap(RemoteMessage.init).sorted { ($0.fire ?? $0.time) < ($1.fire ?? $1.time) }
    }
    func react(_ message:RemoteMessage,in chat:Int,emoji:String?) async throws {
        guard stage == .ready, chats[chat] != nil, let id = Int(message.id) else { throw WireError.missing }
        var body:Fields = ["chatId":chat,"messageId":id]
        if let emoji { body["reaction"] = ["reactionType":"EMOJI","id":emoji] }
        _ = try await request(emoji == nil ? 179 : 178,body)
    }
    func edit(_ message:RemoteMessage,in chat:Int,text:String) async throws {
        guard stage == .ready, chats[chat] != nil, let id = Int(message.id), message.sender == account,
              message.editable, !text.isEmpty else { throw WireError.missing }
        let current = generation
        _ = try await request(67,["chatId":chat,"messageId":id,"text":text,"elements":[Any]()])
        guard current == generation else { throw WireError.disconnected }
        var updated = message
        updated.text = text
        merge([updated],chat)
    }
    func contactMetadata(_ id: Int) async throws -> MaxContactMetadata? {
        guard stage == .ready, account > 0, id > 0 else { throw WireError.missing }
        let owner = account, current = generation
        try Task.checkCancellation()
        let response = try await request(32, ["contactIds": [id]])
        try Task.checkCancellation()
        guard MaxContactMetadata.accepts(account: owner, generation: current, currentAccount: account,
                                         currentGeneration: generation, ready: stage == .ready) else { throw WireError.disconnected }
        return MaxContactMetadata.exact(response, id: id)
    }

    func searchMessages(_ text:String,in chat:Int) async throws -> [RemoteMessage] {
        guard stage == .ready, chats[chat] != nil, !text.isEmpty else { throw WireError.missing }
        let current = generation
        let result = try await request(73,["query":text,"chatId":chat,"count":50])
        guard current == generation, let rows = result["result"] as? [Fields] else { throw WireError.malformed }
        var ids = Set<String>()
        return rows.compactMap { RemoteMessage($0["message"] as? Fields ?? $0) }
            .filter { ids.insert($0.id).inserted }.sorted { $0.time < $1.time }
    }
}
