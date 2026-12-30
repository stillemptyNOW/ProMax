import SwiftUI
import Security
import UserNotifications

struct RemoteChat: Identifiable {
    let id: Int
    var channelTarget: NativeMaxLink.Target? = nil
    var peer: Int? = nil
    var title: String
    var preview: String
    var time: Int
    var unread: Int
    var muted: Bool
    var peerReadMark: Int? = nil
    var suspectsForwardProtection = false
    enum Metadata: Hashable { case title, peer, muted, unread, peerReadMark, kind }
    // Identity of preview text, if the server provided a canonical ID.
    var previewMessageID: Int? = nil
    // Actual server chat.type only. Unknown/partial data is not inferred.
    var kind: NativeListChatKind? = nil
    // Distinct from the chat-list title, which may fall back to a participant.
    var verifiedGroupTitle: NativeGroupTitleProof? = nil
    var knownMetadata: Set<Metadata> = []
    var liveMetadata: Set<Metadata> = []
}

struct RemoteMessage: Identifiable {
    let id: String
    let time: Int
    let sender: Int
    var text: String
    var quote: String?
    var quoteSender: Int?
    // A reply snippet is a cached copy of another row, unlike independent
    // forwarded content. Retain the reference, not a deleted snippet.
    struct ReplyReference {
        let id: Int?
        let chat: Int?
        // Missing explicit hints may default to the enclosing chat; invalid
        // or conflicting hints may not. Never expose their copied quote.
        let ambiguousChat: Bool
    }
    let replyReference: ReplyReference?
    fileprivate var plainSendReceipt: NativeOwnDeletion.Receipt?
    let forwardRecord: NativeForwardRecord?
    let forwardProof: NativeForwardProof?
    let suspectsForwardProtection: Bool
    let forwardAttribution: NativeForwardAttribution?
    let editable: Bool
    let fire:Int?
    private(set) var spans:[Fields]
    private(set) var isDeletedReplyPlaceholder = false

    mutating func redactDeletedReply() {
        text = "Сообщение недоступно"
        quote = nil; quoteSender = nil; spans.removeAll()
        isDeletedReplyPlaceholder = true
    }

    init?(_ raw: Fields) {
        guard !NativeRemoteDeletionWire.isRemoved(raw),
              let id = raw["id"], !(id is Bool), id is String || id is Int,
              let time = MaxReadReceiptPolicy.integer(raw["time"]) else { return nil }
        self.id = String(describing: id)
        self.time = time
        fire = (raw["delayedAttributes"] as? Fields)?["timeToFire"] as? Int
        spans = raw["elements"] as? [Fields] ?? []
        let link = raw["link"] as? Fields
        let quoted = link?["message"] as? Fields
        let linkType = (link?["type"] as? String)?.uppercased()
        forwardRecord = NativeForwardRecord.plainSource(raw)
        forwardAttribution = linkType == "FORWARD" ? NativeForwardRecord.decode(raw)?.attribution : nil
        forwardProof = NativeForwardProof.decode(raw)
        suspectsForwardProtection = NativeForwardRecord.suspectedProtection(raw)
        quote = quoted?["text"] as? String
        // Legacy MAX reply documents link.type=REPLY, link.message.sender.
        // Forwarded/unknown links never imply an author of a reply.
        if (link?["type"] as? String)?.uppercased() == "REPLY" {
            if let quoted, NativeRemoteDeletionWire.isRemoved(quoted) {
                // A removed nested reply copy is not authority to delete
                // another row, but its old text must not be displayed.
                quote = "Сообщение недоступно"; quoteSender = nil
            } else if let value = quoted?["sender"], !(value is Bool), let author = value as? Int, author > 0 {
                quoteSender = author
            } else { quoteSender = nil }
            let target = NativeRemoteDeletionWire.messageID(link?["messageId"])
            let nested = NativeRemoteDeletionWire.messageID(quoted?["id"])
            let explicitChat = NativeRemoteDeletionWire.chatID(link?["chatId"])
            let nestedChat = NativeRemoteDeletionWire.chatID(quoted?["chatId"])
            let validID = (link?["messageId"] == nil || target != nil) &&
                          (quoted?["id"] == nil || nested != nil) &&
                          (target == nil || nested == nil || target == nested)
            let validChat = (link?["chatId"] == nil || explicitChat != nil) &&
                            (quoted?["chatId"] == nil || nestedChat != nil) &&
                            (explicitChat == nil || nestedChat == nil || explicitChat == nestedChat)
            // Conflicting/incomplete identity cannot prove this cached
            // snippet refers to a different, undeleted row.
            replyReference = ReplyReference(id:validID && validChat ? target ?? nested : nil,
                                            chat:validChat ? explicitChat ?? nestedChat : nil,
                                            ambiguousChat:!validChat)
            if !validChat {
                if quote != nil { quote = "Сообщение недоступно" }
                quoteSender = nil
            }
        } else { quoteSender = nil; replyReference = nil }
        editable = linkType != "FORWARD" && raw["text"] is String && (raw["attaches"] as? [Any] ?? []).isEmpty && (raw["elements"] as? [Any] ?? []).isEmpty
        sender = MaxReadReceiptPolicy.integer(raw["sender"]) ?? 0
        text = (raw["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? forwardAttribution?.summary ?? "Вложение или событие"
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
    enum Stage { case initial, code, password, registration, syncing, ready, offline }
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
    private lazy var deviceReminderCenter = MessageReminders.device()
    #if DEBUG
    private lazy var fixtureReminderCenter = MessageReminders.preview()
    #endif
    var messageReminders: MessageReminders {
        #if DEBUG
        if fixture != nil { return fixtureReminderCenter }
        #endif
        return deviceReminderCenter
    }
    private(set) var account = 0 {
        didSet {
            if oldValue != account { silencedDialogs.removeAll() }
            if account > 0 { messageReminders.bind(account) }
        }
    }
    private var challenge = ""
    // A single user-initiated retry belongs to this in-memory, current connection.
    // The local minimum mirrors the legacy UI; it is not a promise from MAX.
    private var codeRetry: (phone: String, readyAt: ContinuousClock.Instant)?
    private var codeClock: ContinuousClock.Instant {
        #if DEBUG
        if fixture != nil, let fixtureCodeClock { return fixtureCodeClock() }
        #endif
        return ContinuousClock().now
    }
    var secondsUntilCodeResend: Int? {
        guard stage == .code, account == 0, !challenge.isEmpty, let codeRetry else { return nil }
        let now = codeClock
        guard now < codeRetry.readyAt else { return 0 }
        let left = now.duration(to: codeRetry.readyAt).components
        return Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0)
    }
    @Published private(set) var loginCountries = [LoginCountry]()
    private var countryListSupplied = false
    private var phoneLoginFailure: LoginCodeFailure?
    #if DEBUG
    var handshakeFixture: (() throws -> Fields)?
    var fixtureCodeClock: (() -> ContinuousClock.Instant)?
    #endif
    private let provisionalLogin = ProvisionalLogin()
    @Published private(set) var removalFailure: LocalSessionRemoval.Failure?
    private var logoutEpoch = 0
    private let localLogin = LocalSessionRemoval(read: { try SessionKey.get() }, write: { try SessionKey.set($0) })
    #if DEBUG
    var fixtureLogin: LocalSessionRemoval?
    #endif
    private var credentials: LocalSessionRemoval? {
        #if DEBUG
        if fixture != nil { return fixtureLogin }
        #endif
        return localLogin
    }
    private var socket: MaxTransport?
    private var sequence = 0
    private struct Pending {
        let opcode: Int
        let result: CheckedContinuation<Fields, Error>
        let timeout: Task<Void, Never>
        var transmissionAdmitted = false
    }
    private var waiting: [Int: Pending] = [:]
    private var pushChangesInFlight = Set<Int>()
    #if DEBUG
    var fixturePushRecords: [String:String] = [:]
    #endif
    private var generation = 0
    private var forwardLedger = NativeForwardLedger()
    private var forwardDispatchInProgress = false
    @Published private var remoteDeletions = NativeRemoteDeletionLedger()
    private var historyBefore: [Int: Int] = [:]
    // Stage can remain .ready while a replacement socket is authenticating.
    // Mark calls ready only after this incarnation's authenticated sync.
    private var verifiedCallConnection: MaxCallInbox.Connection?

    private var currentCallConnection: MaxCallInbox.Connection? {
        guard stage == .ready,
              let verifiedCallConnection,
              verifiedCallConnection.account == account,
              verifiedCallConnection.generation == generation else { return nil }
        return verifiedCallConnection
    }

    // Reuse the already authenticated connection witness rather than
    // inventing a generation from displayed chats or a saved credential.
    var chatListConnectionScope:NativeChatListConnectionScope? {
        guard !busy,let connection=currentCallConnection,connection.account > 0 else { return nil }
        return NativeChatListConnectionScope(owner:connection.account,generation:connection.generation)
    }
    // Session-only. Never change the MAX mute bit or suppress calls/reminders.
    @Published private var silencedDialogs: Set<Int> = []
    struct DialogAlertAction: Equatable {
        let connection: NativeChatListConnectionScope
        let chat: Int
        let peer: Int
        let silenced: Bool
    }

    func dialogAlertAction(peer: Int) -> DialogAlertAction? {
        guard let connection = chatListConnectionScope, peer > 0, peer != connection.owner else { return nil }
        let matches = chats.values.filter { $0.peer == peer }
        guard matches.count == 1, let chat = matches.first, chat.id != 0, chat.kind == .dialog,
              chat.knownMetadata.isSuperset(of: [.kind, .peer]) else { return nil }
        return DialogAlertAction(connection:connection,chat:chat.id,peer:peer,
                                 silenced:silencedDialogs.contains(chat.id))
    }

    func toggleDialogAlerts(_ action: DialogAlertAction) {
        guard dialogAlertAction(peer:action.peer) == action else { return }
        if action.silenced { silencedDialogs.remove(action.chat) }
        else { silencedDialogs.insert(action.chat) }
    }

    func allowsLocalMessageAlert(chat: Int) -> Bool {
        chats[chat]?.muted == false && !silencedDialogs.contains(chat)
    }

    @Published private(set) var chatFolderRevision:UInt64 = 0

    func requestNativeFolder(_ opcode:Int,payload:Fields,scope:NativeChatListConnectionScope) async throws -> Fields {
        guard chatListConnectionScope == scope,NativeFolderWire.validRequest(opcode,payload:payload) else {
            throw WireError.missing
        }
        try Task.checkCancellation()
        let response = try await request(opcode,payload,beforeTransmit:{
            !Task.isCancelled && self.chatListConnectionScope == scope
        })
        try Task.checkCancellation()
        guard chatListConnectionScope == scope else { throw WireError.disconnected }
        guard Self.authReplySucceeded(response) else { throw WireError.rejected }
        return response
    }

    private func revokeCallConnection() {
        verifiedCallConnection = nil
        callInbox.current = nil
        // The authenticated group-title witness belongs to this incarnation.
        if chats.values.contains(where: { $0.verifiedGroupTitle != nil }) {
            chats = chats.mapValues { chat in
                var copy = chat; copy.verifiedGroupTitle = nil; return copy
            }
        }
    }
    @Published private(set) var draftLedger = NativeDraftSendLedger()

    struct DraftOptions {
        var reply: RemoteMessage?
        var formatted = false
        var quiet = false
        var planning = false
        var when = Date().addingTimeInterval(3600)

        func same(as other: DraftOptions) -> Bool {
            formatted == other.formatted && quiet == other.quiet &&
            planning == other.planning && when == other.when &&
            reply?.id == other.reply?.id && reply?.sender == other.reply?.sender &&
            reply?.time == other.reply?.time && reply?.text == other.reply?.text &&
            reply?.isDeletedReplyPlaceholder == other.reply?.isDeletedReplyPlaceholder
        }
    }
    struct DraftSubmission {
        let attempt: NativeDraftSendLedger.Attempt
        fileprivate let options: DraftOptions
        var scheduled: Bool { options.planning }
    }
    @Published private var draftOptions: [Int: DraftOptions] = [:]
    // The queued request has one dispatch owner even before its wire starts.
    private var draftDispatches: [NativeDraftSendLedger.Room: NativeDraftSendLedger.Attempt] = [:]
    private let network = URLSession(configuration:MaxConnectionPrivacy.configuration(),delegate:MaxNoRedirect(),delegateQueue:nil)

    deinit { network.invalidateAndCancel() }

    private func close() {
        codeRetry = nil
        challenge = ""
        activity?.cancel()
        retry?.cancel()
        revokeCallConnection()
        draftLedger.disconnected(generation:generation)
        draftDispatches.removeAll()
        remoteDeletions.disconnect(generation:generation)
        generation += 1
        socket?.cancel()
        socket = nil
        for request in waiting.values {
            request.timeout.cancel()
            request.result.resume(throwing: WireError.disconnected)
        }
        waiting.removeAll()
        loading.removeAll()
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
    // Only usable while the regular fixture is installed; never routes to MAX.
    var delayedSendFixture: ((Fields?) async throws -> Fields)?
    // Deterministic wait before the actual synthetic wire admission guard.
    // Exists only with the DEBUG fixture; never used by live connections.
    var beforeSendFixture: (() async -> Void)?
    // Synthetic fixture only: let tests hold a folder read immediately
    // before the real beforeTransmit admission check. No live wire hook.
    var beforeFolderGetFixture: (() async -> Void)?
    var beforeMessageActionFixture: (() async -> Void)?
    private(set) var fixtureDrafts: [String: String] = [:]
    var bookmarkFixture: [Int: Data] = [:] // synthetic index; never touch device files in tests
    func replaceFixtureDraft(_ text: String, account: Int, chat: Int) {
        guard fixture != nil else { return }
        fixtureDrafts[draftKey(account:account,chat:chat)] = text
    }
    func disconnectFixture() {
        guard fixture != nil else { return }
        close()
        stage = .offline
    }
    func receiveFixture(_ frame: MaxFrame) {
        guard fixture != nil else { return }
        event(frame)
    }
    #endif

    func attachmentReviewAllowed(account owner: Int, generation expected: Int, chat: Int) -> Bool {
        guard stage == .ready, owner > 0, owner == account, expected == generation,
              chats[chat] != nil, callInbox.current == nil,
              let room = draftLedger.room(chat:chat), room.account == owner, room.generation == expected,
              draftLedger.status(in:room) == .editing, let settings = options(in:room),
              !settings.planning, settings.reply == nil else { return false }
        return true
    }

    func submitAttachment(_ transfer: AttachmentTransfer, in chat: Int, notify: Bool,
                          current: () -> Bool, upload: AttachmentTransfer.Upload) async {
        let owner = account, expected = generation
        // Outbound remains disabled: no independently verified upload origins.
        // Before any future enablement, media must also share the durable
        // outbox/CID lease; the preview itself never claims or clears a draft.
        guard !ScreenshotFixture.active, transfer.authorized(account:owner,chat:chat) else { return }
        func valid() -> Bool {
            !Task.isCancelled && current() &&
            attachmentReviewAllowed(account:owner,generation:expected,chat:chat)
        }
        guard valid() else { return }
        let row = await transfer.confirm(notify:notify,current:valid,
            rpc:{ op, fields in
                guard valid() else { throw WireError.disconnected }
                return try await self.request(op,fields)
            },upload:upload)
        if valid(), let row, let message = RemoteMessage(row) { merge([message],chat) }
    }

    private enum BeforeTransmissionError: Error { case blocked }

    private func request(_ op: Int, _ data: Fields? = nil,
                         beforeTransmit: (@MainActor () -> Bool)? = nil) async throws -> Fields {
        #if DEBUG
        if let fixture {
            if op == 64, let beforeSendFixture { await beforeSendFixture() }
            if op == NativeFolderWire.get, let beforeFolderGetFixture { await beforeFolderGetFixture() }
            if [66,67,178,179].contains(op), let beforeMessageActionFixture { await beforeMessageActionFixture() }
            guard beforeTransmit?() != false else { throw BeforeTransmissionError.blocked }
            if op == 64, let delayedSendFixture { return try await delayedSendFixture(data) }
            return try fixture(op,data)
        }
        #endif
        guard let socket else { throw WireError.disconnected }
        if sequence >= 65535 { lost(); throw WireError.disconnected }
        sequence += 1
        let id = sequence, requestGeneration = generation
        let packet = try MaxFrame.pack(op, id, data)
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                guard let self, self.generation == requestGeneration else { return }
                self.waiting.removeValue(forKey: id)?.result.resume(throwing: WireError.disconnected)
            }
            waiting[id] = Pending(opcode: op, result: continuation, timeout: timer)
            Task {
                // A queued task cannot transmit after its request timed out or
                // another account/transport replaced this generation.
                guard self.generation == requestGeneration, self.socket === socket,
                      self.waiting[id]?.opcode == op else { return }
                // Validate user intent at the actual queued wire boundary.
                // A reply removed while this task waited is never sent.
                if beforeTransmit?() == false {
                    let pending = self.waiting.removeValue(forKey:id)
                    pending?.timeout.cancel()
                    pending?.result.resume(throwing:BeforeTransmissionError.blocked)
                    return
                }
                // No suspension between admission and the socket call. An
                // early matching frame must not settle a queued mutation.
                guard self.generation == requestGeneration, self.socket === socket,
                      self.waiting[id]?.opcode == op else { return }
                self.waiting[id]?.transmissionAdmitted = true
                do { try await socket.send(packet) }
                catch { if self.socket === socket { self.lost() } }
            }
        }
    }

    func loadLoginCountries() async {
        guard stage == .initial, !busy, account == 0, removalFailure == nil else { return }
        busy = true
        let epoch = logoutEpoch
        defer { busy = false }
        do {
            try await connect()
            guard epoch == logoutEpoch else { return }
            close()
            if loginCountries.isEmpty { issue = "MAX не прислал список стран. Повторите запрос позже." }
        } catch {
            guard epoch == logoutEpoch else { return }
            close()
            stage = .initial
            issue = "Не удалось получить список стран MAX. Проверьте подключение."
        }
    }

    private func acceptHandshake(_ fields:Fields) throws {
        guard Self.authReplySucceeded(fields) else { throw WireError.rejected }
        // A saved session does not require phone authentication.
        phoneLoginFailure = nil
        if let flag = fields["phone-auth-enabled"] {
            if let enabled = flag as? Bool, type(of: flag) == Bool.self {
                if !enabled { phoneLoginFailure = .unavailable }
            } else { phoneLoginFailure = .malformed }
        }
        countryListSupplied = fields["reg-country-code"] != nil
        loginCountries = LoginCountry.allowed(fields["reg-country-code"])
        // Legacy _parseRegistrationCountries: MAX can omit its reported region from the list.
        if !loginCountries.isEmpty, let region = fields["location"] as? String,
           let home = LoginCountry.allowed([region]).first, !loginCountries.contains(home) {
            loginCountries.insert(home, at: 0)
        }
    }

    private func connect() async throws {
        close()
        loginCountries = []
        countryListSupplied = false
        #if DEBUG
        if fixture != nil { try acceptHandshake(handshakeFixture?() ?? [:]); return }
        #endif
        sequence = 0
        let task = MaxTransport(network: network)
        socket = task
        activity = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(25)) } catch { return }
                guard let self, self.socket === task else { break }
                guard UIApplication.shared.applicationState == .active else { continue }
                do { try await task.ping() }
                catch { if self.socket === task { self.lost() }; return }
            }
        }
        Task {
            do {
                while self.socket === task {
                    let data = try await task.receive()
                    guard self.socket === task else { break }
                    let f = try await Task.detached { try MaxFrame.parse(data) }.value
                    guard self.socket === task else { break }
                    if f.cmd == 0 {
                        if f.opcode == 1 { try await task.send(MaxFrame.pack(1,f.sequence,nil,cmd:1)) }
                        else { self.event(f) }
                    } else if let pending = self.waiting.removeValue(forKey: f.sequence) {
                        pending.timeout.cancel()
                        if let failure = Self.codeRefusal(f, pendingOpcode: pending.opcode, admitted: pending.transmissionAdmitted) {
                            pending.result.resume(throwing: failure)
                        } else if pending.opcode != f.opcode || f.cmd != 1 || f.fields["error"] is String ||
                            ([6,17,18,19,23,115].contains(pending.opcode) && !pending.transmissionAdmitted) ||
                            !NativeOwnDeletion.replyAdmitted(opcode:pending.opcode,transmissionAdmitted:pending.transmissionAdmitted) {
                            pending.result.resume(throwing: WireError.rejected)
                        } else { pending.result.resume(returning: f.fields) }
                    }
                }
            } catch { if self.socket === task { self.lost() } }
        }
        let device = UserDefaults.standard.string(forKey:"max.device") ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(device,forKey:"max.device")
        let model = LoginDevice.restore(UserDefaults.standard.string(forKey:LoginDevice.key))
        let profile = MaxConnectionPrivacy.profile(model)
        let hello = try await request(6,["deviceId":device,"userAgent":profile])
        guard socket === task else { throw WireError.disconnected }
        try acceptHandshake(hello)
    }

    // A pre-login challenge is not an authenticated account. Abandoning it
    // must not delete Keychain credentials, notifications or offline content.
    func cancelLoginChallenge() {
        guard !busy, account == 0, removalFailure == nil,
              stage == .code || stage == .password || stage == .registration else { return }
        close()
        issue = nil
        stage = .initial
    }

    /// The former ProMax client sends opcode 17 with type RESEND, not
    /// CHECK_CODE, and includes the same normalized phone and language.
    /// No timer, reconnect, task, or view appearance may invoke this action.
    func resendLoginCode() async {
        guard !busy, removalFailure == nil, secondsUntilCodeResend == 0,
              let retry = codeRetry else { return }
        let epoch = logoutEpoch, connection = generation
        codeRetry = nil // consume before suspension; never automatically replay
        issue = nil
        busy = true
        defer { busy = false }
        do {
            let result = try await request(17, ["phone":retry.phone,"type":"RESEND","language":"ru"],
                beforeTransmit: { self.logoutEpoch == epoch && self.generation == connection &&
                                  self.stage == .code && self.account == 0 && !Task.isCancelled })
            guard epoch == logoutEpoch, connection == generation else { return }
            guard Self.authReplySucceeded(result) else { throw LoginCodeFailure.unexpectedAcknowledgement(result) }
            guard let token = result["token"] as? String,
                  !token.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw WireError.malformed }
            challenge = token
            issue = "MAX принял повторный запрос. Проверьте сообщения MAX и SMS."
        } catch {
            guard epoch == logoutEpoch, connection == generation else { return }
            if let refusal = error as? LoginCodeFailure {
                if refusal == .inconsistent {
                    // Neither the old nor a replacement challenge is proven current.
                    close()
                    stage = .initial
                }
                issue = refusal.rawValue
            } else {
                // A missing/invalid ACK does not prove which challenge is active.
                close()
                stage = .initial
                issue = "Повторный запрос не подтверждён. Проверьте сообщения MAX и SMS перед новой попыткой."
            }
        }
    }

    func authenticate(_ value: String = "", country: LoginCountry? = nil, confirmRegistration: Bool = false) async {
        guard !busy, removalFailure == nil || removalFailure == .unavailable else { return }
        let epoch = logoutEpoch
        guard !confirmRegistration || stage == .registration else { return }
        let initialStage = stage
        var checkingSavedSession = false
        var readingSavedSession = false
        var requestingCode = false
        busy = true
        defer { busy = false }
        issue = nil
        do {
            switch stage {
            case .initial, .offline, .ready:
                if provisionalLogin.validToken() != nil {
                    stage = .offline
                    try await connect()
                    guard epoch == logoutEpoch else { return }
                    guard let pending = provisionalLogin.validToken() else {
                        close()
                        stage = .initial
                        issue = "Время повторного входа истекло. Запросите новый код."
                        return
                    }
                    try await login(pending)
                    return
                }
                readingSavedSession = true
                let saved = try credentials?.candidate()
                readingSavedSession = false
                removalFailure = nil
                if saved == nil && value.isEmpty {
                    // A ready refresh without a persisted credential must
                    // revoke its authenticated transport/call/draft scope
                    // before showing login. Do not erase local account data.
                    if stage == .offline || stage == .ready { close() }
                    stage = .initial
                    return
                }
                try await connect()
                guard epoch == logoutEpoch else { return }
                if let saved { checkingSavedSession = true; try await login(saved); return }
                if let phoneLoginFailure { throw phoneLoginFailure }
                if let country {
                    let national = String(value.dropFirst(country.prefix.count))
                    guard country.number(national) == value,
                          LoginCountry.catalog[country.id] == country else {
                        close()
                        issue = "Проверьте формат номера."
                        return
                    }
                    guard !countryListSupplied || loginCountries.contains(country) else {
                        close()
                        issue = loginCountries.isEmpty
                            ? "Не удалось проверить список стран MAX. Запрос кода не отправлен."
                            : "В списке MAX для этого подключения нет страны «\(country.name)». Запрос кода не отправлен."
                        return
                    }
                }
                let phone = value.filter { $0.isASCII && $0.isNumber }
                guard (7...15).contains(phone.count) else { issue = "Проверьте номер с кодом страны."; return }
                let connection = generation
                let result = try await request(17,["phone":"+" + phone,"type":"START_AUTH","language":"ru"], beforeTransmit:{
                    guard self.logoutEpoch == epoch, self.generation == connection, !Task.isCancelled else { return false }
                    requestingCode = true
                    return true
                })
                guard epoch == logoutEpoch else { return }
                guard connection == generation else { throw WireError.disconnected }
                guard Self.authReplySucceeded(result) else { throw LoginCodeFailure.unexpectedAcknowledgement(result) }
                guard let token = result["token"] as? String, !token.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw WireError.malformed }
                challenge = token
                codeRetry = ("+" + phone, codeClock.advanced(by:.seconds(30)))
                stage = .code
            case .registration:
                let name = value.trimmingCharacters(in:.whitespacesAndNewlines)
                guard confirmRegistration, !challenge.isEmpty, !name.isEmpty, name.count <= 64,
                      name.rangeOfCharacter(from:.controlCharacters) == nil else { return }
                let connection = generation
                let payload: Fields = ["token":challenge,"tokenType":"REGISTER","firstName":name]
                // One explicit submission per challenge, including on an uncertain ACK.
                challenge = ""
                let result = try await request(23,payload)
                guard epoch == logoutEpoch else { return }
                guard connection == generation, Self.authReplySucceeded(result),
                      let profile = result["profile"] as? Fields, let me = profile["contact"] as? Fields,
                      let owner = strictInteger(me["id"]), owner > 0,
                      let token = result["token"] as? String, !token.isEmpty else { throw WireError.malformed }
                provisionalLogin.begin(token,expectedOwner:owner)
                try await login(token)
            case .code, .password:
                let connection = generation
                let response = stage == .code
                    ? try await request(18,["token":challenge,"verifyCode":value,"authTokenType":"CHECK_CODE"])
                    : try await request(115,["trackId":challenge,"password":value])
                guard epoch == logoutEpoch else { return }
                guard connection == generation, Self.authReplySucceeded(response) else { throw WireError.rejected }
                let attrs = response["tokenAttrs"] as? Fields
                if let track = (response["passwordChallenge"] as? Fields)?["trackId"] as? String {
                    guard stage == .code, !track.isEmpty, attrs?["LOGIN"] == nil, attrs?["REGISTER"] == nil else { throw WireError.malformed }
                    codeRetry = nil
                    challenge = track
                    stage = .password
                    return
                }
                guard response["passwordChallenge"] == nil || response["passwordChallenge"] is NSNull,
                      let attrs else { throw WireError.malformed }
                if let registration = attrs["REGISTER"] {
                    guard stage == .code, attrs["LOGIN"] == nil, let data = registration as? Fields,
                          let token = data["token"] as? String, !token.isEmpty else { throw WireError.malformed }
                    codeRetry = nil
                    challenge = token
                    stage = .registration
                    return
                }
                guard let loginData = attrs["LOGIN"] as? Fields,
                      let token = loginData["token"] as? String, !token.isEmpty else { throw WireError.malformed }
                codeRetry = nil
                challenge = ""
                provisionalLogin.begin(token)
                try await login(token)
            case .syncing: break
            }
        } catch {
            guard epoch == logoutEpoch else { return }
            if let failure = error as? LocalSessionRemoval.Failure {
                resetLocalState()
                removalFailure = failure
                return
            }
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
            if initialStage == .registration && account == 0 && stage != .syncing {
                close()
                stage = .initial
                issue = "Создание аккаунта не подтверждено. Запросите новый код, чтобы проверить вход."
                return
            }
            if initialStage == .initial && !checkingSavedSession && account == 0 {
                close()
                stage = .initial
                if let failure = error as? LoginCodeFailure {
                    issue = failure.rawValue
                } else if requestingCode {
                    issue = "Нет подтверждения от MAX. Код мог быть отправлен. Проверьте сообщения MAX и SMS перед повторной попыткой."
                } else {
                    issue = readingSavedSession
                        ? "Не удалось прочитать сессию из Связки ключей. Разблокируйте iPhone и повторите. Запрос кода не отправлен."
                        : "Не удалось установить соединение или завершить начальную проверку MAX. Запрос кода не отправлен."
                }
                return
            }
            if stage == .syncing || stage == .ready {
                revokeCallConnection()
                if account == 0 { close() }
                stage = .offline
            }
            issue = error is WireError && (stage == .code || stage == .password)
                ? "MAX не подтвердил вход. Проверьте данные или начните заново."
                : "Не удалось подключиться к MAX или получить данные сессии. Попробуйте ещё раз."
        }
    }

    func clear() {
        resetLocalState()
        removalFailure = credentials?.forget()
        #if DEBUG
        if fixture != nil { return }
        #endif
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    private func resetLocalState() {
        messageReminders.signOut()
        logoutEpoch += 1
        provisionalLogin.clear()
        close()
        draftLedger.signOut()
        draftOptions.removeAll()
        remoteDeletions.forget()
        historyBefore.removeAll()
        challenge = ""
        chats = [:]; names = [:]; messages = [:]; exhausted = []
        calls = []; callsIssue = false; loadingCalls = false
        account = 0; issue = nil; callInbox = MaxCallInbox(); stage = .initial
    }

    private static func authReplySucceeded(_ response: Fields) -> Bool {
        response["error"] == nil || response["error"] is NSNull
    }

    // The receive loop already matched socket and sequence.
    static func codeRefusal(_ frame: MaxFrame, pendingOpcode: Int, admitted: Bool) -> LoginCodeFailure? {
        guard admitted, pendingOpcode == 17, frame.opcode == 17 else { return nil }
        switch frame.cmd {
        case 2:
            let reason = LoginCodeFailure.refusal(frame.fields)
            return reason == .denied ? .notFound : reason
        case 3: return .refusal(frame.fields)
        case 1 where !authReplySucceeded(frame.fields): return .unexpectedAcknowledgement(frame.fields)
        default: return nil
        }
    }

    private func login(_ token: String) async throws {
        revokeCallConnection()
        stage = .syncing
        let current = generation
        let expectedOwner = provisionalLogin.expectedOwner
        let response = try await request(19, ["token":token,"interactive":false,"presenceSync":-1,"chatsSync":-1,"contactsSync":-1])
        guard current == generation else { throw WireError.disconnected }
        guard Self.authReplySucceeded(response) else { throw WireError.rejected }
        guard let profile = response["profile"] as? Fields, let me = profile["contact"] as? Fields,
              let own = strictInteger(me["id"]), own > 0 else { throw WireError.malformed }
        if let expectedOwner, expectedOwner != own { throw WireError.rejected }
        try credentials?.saveVerified((response["token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? token)
        provisionalLogin.clear()
        if account != own {
            callInbox = MaxCallInbox()
            draftLedger.signOut()
            draftOptions.removeAll()
        }
        account = own
        remoteDeletions.bind(owner:own,generation:current)
        historyBefore.removeAll()
        chats = [:]; names = [:]; messages = [:]; exhausted = []
        calls = []; callsIssue = false; loadingCalls = false
        if response["contacts"] == nil {
            // The contacts fallback is optional on transport failure, but an
            // explicit rejection must not be interpreted as a successful sync.
            do {
                let contacts = try await request(8,["contactsSync":0])
                guard current == generation else { throw WireError.disconnected }
                guard Self.authReplySucceeded(contacts) else { throw WireError.rejected }
                apply(contacts)
            } catch WireError.rejected { throw WireError.rejected }
            catch {
                guard current == generation else { throw WireError.disconnected }
            }
        }
        apply(response)
        var marker = response["chatMarker"] as? Int
        var seen = Set<Int>()
        while let cursor = marker, cursor > 0 {
            guard seen.count < 200, seen.insert(cursor).inserted else { throw WireError.limit }
            let page = try await request(53,["marker":cursor,"count":50])
            guard current == generation else { throw WireError.disconnected }
            guard Self.authReplySucceeded(page) else { throw WireError.rejected }
            guard let list = page["chats"] as? [Fields] else { throw WireError.malformed }
            if list.isEmpty { break }
            apply(page)
            marker = page["marker"] as? Int
            if marker == cursor { break }
        }
        guard current == generation else { throw WireError.disconnected }
        draftLedger.ready(account:own,generation:current)
        // The reply selection from a same-owner reconnect was unavailable
        // while syncing; reconcile it now against any newly proven removal.
        for id in Array(draftOptions.keys) {
            if let scope = deletionScope(id) { reconcileDeletedChat(scope) }
        }
        verifiedCallConnection = MaxCallInbox.Connection(account:own,generation:current)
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
            guard let id = NativeRemoteDeletionWire.chatID(item["id"]),
                  let scope = deletionScope(id,known:false), NativeRemoteDeletionWire.matches(item,chat:id) else { continue }
            let participants = item["participants"] as? Fields
            let other = participants?.keys.compactMap { Int($0) }.first { $0 != account }
            let title = [item["title"] as? String,other.flatMap { names[$0] }].compactMap { $0 }.first { !$0.isEmpty }
            let type = item["type"] as? String
            let unread = item["newMessages"] as? Int
            let muted = item["muted"] as? Bool
            let rawLast = item["lastMessage"] as? Fields
            // An authenticated sync page establishes this chat. A live update
            // about an unknown chat does not itself authorize a tombstone.
            let snapshotRemoval: Int?
            if let rawLast, (!live || chats[id] != nil), NativeRemoteDeletionWire.matchesRegular(data,chat:id),
               NativeRemoteDeletionWire.matchesRegular(item,chat:id) {
                snapshotRemoval = NativeRemoteDeletionWire.removedRow(rawLast,chat:id,source:.snapshot)
                if let snapshotRemoval { _ = recordDeletedIDs(scope,ids:[snapshotRemoval]) }
            } else { snapshotRemoval = nil }
            let last = rawLast.flatMap { row -> Fields? in
                guard !NativeRemoteDeletionWire.isRemoved(row), NativeRemoteDeletionWire.matchesRegular(data,chat:id),
                      NativeRemoteDeletionWire.matchesRegular(item,chat:id), NativeRemoteDeletionWire.matchesRegular(row,chat:id),
                      remoteDeletions.visible(scope,id:NativeRemoteDeletionWire.messageID(row["id"])) else { return nil }
                return row
            }
            // Only an exact DIALOG participant pair for this account may
            // establish a direct peer. Partial updates preserve a known peer.
            let dialogPeer: Int?
            if type == "DIALOG", account > 0, let participants, participants.count == 2,
               participants[String(account)] != nil, let other, other > 0,
               participants[String(other)] != nil {
                dialogPeer = other
            } else { dialogPeer = nil }
            var entry = RemoteChat(id:id,peer:dialogPeer,title:title ?? "Чат \(id)",preview:last?["text"] as? String ?? "",time:last?["time"] as? Int ?? 0,unread:unread ?? 0,muted:muted ?? false)
            entry.suspectsForwardProtection = chats[id]?.suspectsForwardProtection == true ||
                NativeForwardRecord.suspectedProtection(item) ||
                (last.map { NativeForwardRecord.suspectedProtection($0) } ?? false)
            entry.previewMessageID = NativeRemoteDeletionWire.messageID(last?["id"])
            if item["type"] != nil {
                entry.kind = NativeListChatKind.parse(type)
                entry.knownMetadata.insert(.kind)
            }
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
                if preserve.contains(.kind) { entry.kind = current.kind }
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
                if older && remoteDeletions.visible(scope,id:current.previewMessageID) {
                    entry.time = current.time
                    entry.preview = current.preview
                    entry.previewMessageID = current.previewMessageID
                }
            }
            // Chat-list fallback labels are not group/channel metadata.
            // A title proof can be minted only from an explicit server title
            // and matching type, or updated through an already proven type.
            let titleScope = NativeChatListConnectionScope(owner:account,generation:generation)
            let reportedKind = NativeListChatKind.parse(type)
            if let kind = entry.kind, kind == .group || kind == .channel, entry.peer == nil,
               item["type"] == nil || reportedKind == kind {
                let prior = chats[id]?.verifiedGroupTitle
                let previous = prior.flatMap {
                    $0.scope == titleScope && $0.kind == kind ? $0 : nil
                }
                if let explicit = item["title"] as? String,
                   !explicit.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                   reportedKind == kind || previous != nil {
                    if entry.title == explicit {
                        entry.verifiedGroupTitle = .init(scope:titleScope,kind:kind,title:explicit)
                    } else if let previous, entry.title == previous.title {
                        // An older snapshot did not replace the authoritative title.
                        entry.verifiedGroupTitle = previous
                    }
                } else if item["title"] == nil {
                    // Partial updates may preserve an existing exact proof,
                    // but a participant fallback can never create one.
                    entry.verifiedGroupTitle = previous
                }
            }
            if entry.peer == nil || entry.peerReadMark == nil {
                entry.peerReadMark = nil
                entry.knownMetadata.remove(.peerReadMark)
                entry.liveMetadata.remove(.peerReadMark)
            }
            // A partial update cannot prove that a public handle still belongs
            // to this channel. Never restore a link from a late snapshot page.
            if entry.kind == .channel, live || chats[id] == nil {
                entry.channelTarget = NativeMaxLink.Target(sync:item,
                    connection:NativeChatListConnectionScope(owner:account,generation:generation))
            }
            chats[id] = entry
            reconcileDeletedChat(scope)
            if snapshotRemoval != nil { reconcileReferences(to:id) }
        }
    }

    // MARK: Authenticated remove-only message visibility
    private func deletionScope(_ chat: Int, known: Bool = true) -> NativeRemoteDeletionLedger.Scope? {
        guard (!known || chats[chat] != nil), stage == .ready || stage == .syncing else { return nil }
        return remoteDeletions.scope(owner:account,generation:generation,chat:chat)
    }

    /// Published through the ledger; also lets view-owned result arrays drop
    /// removed copies when a deletion or scope transition arrives.
    var remoteDeletionRevision: UInt64 { remoteDeletions.revision }

    /// Cached search results must be re-filtered on each render, not merely
    /// on the original search response.
    func remoteMessageScope(_ chat: Int) -> NativeRemoteDeletionLedger.Scope? {
        guard stage == .ready else { return nil }
        return deletionScope(chat)
    }

    func visibleRemoteMessages(_ rows: [RemoteMessage], in chat: Int) -> [RemoteMessage] {
        guard let scope = deletionScope(chat) else { return [] }
        return visibleRemoteMessages(rows,in:scope)
    }

    func visibleRemoteMessages(_ rows: [RemoteMessage], in scope: NativeRemoteDeletionLedger.Scope) -> [RemoteMessage] {
        guard deletionScope(scope.chat) == scope else { return [] }
        return rows.filter { remoteDeletions.visible(scope,id:NativeRemoteDeletionWire.messageID($0.id)) }
            .map { item in
                guard let reference = item.replyReference, item.quote != nil else { return item }
                if reference.ambiguousChat {
                    var sanitized = item
                    sanitized.quote = "Сообщение недоступно"; sanitized.quoteSender = nil
                    return sanitized
                }
                let targetScope = reference.chat.flatMap { deletionScope($0) } ?? scope
                // An explicit other chat which is not established locally is
                // not evidence that the ID was deleted in this conversation.
                if let chat = reference.chat, chat != scope.chat, targetScope == scope { return item }
                guard !remoteDeletions.visible(targetScope,id:reference.id) else { return item }
                var sanitized = item
                sanitized.quote = "Сообщение недоступно"; sanitized.quoteSender = nil
                return sanitized
            }
    }

    private func reconcileDeletedChat(_ scope: NativeRemoteDeletionLedger.Scope) {
        guard deletionScope(scope.chat) == scope, var chat = chats[scope.chat] else { return }
        let id = scope.chat
        let rows = visibleRemoteMessages(messages[id] ?? [],in:id)
        if let prior = messages[id],
           rows.count != prior.count || zip(rows,prior).contains(where:{ $0.0.quote != $0.1.quote || $0.0.quoteSender != $0.1.quoteSender }) {
            messages[id] = rows
        }
        if !remoteDeletions.visible(scope,id:chat.previewMessageID) {
            chat.preview = rows.last?.text ?? ""
            chat.time = rows.last?.time ?? 0
            chat.previewMessageID = rows.last.flatMap { NativeRemoteDeletionWire.messageID($0.id) }
            chats[id] = chat
        }
        // A selected reply is also a local copy. Redact its body, but keep
        // the unavailable target until the user explicitly cancels/replaces
        // it. Removing it automatically would turn a reply into a plain send.
        if let room = draftLedger.room(chat:id),
           let reply = draftOptions[id]?.reply, !reply.isDeletedReplyPlaceholder {
            // Even a surviving selected message can carry a cached quote of
            // another, now deleted, row. The option update scrubs only that
            // display copy without changing the user’s reply target/version.
            updateDraftOptions(in:room) { $0.reply = reply }
        }
    }

    private func noteDeletionQuarantine(_ scope: NativeRemoteDeletionLedger.Scope) {
        if remoteDeletions.isQuarantined(scope) {
            issue = "Слишком много удалений для безопасной локальной истории. Чат временно скрыт до нового входа."
        }
    }

    @discardableResult
    private func recordDeletedIDs(_ scope: NativeRemoteDeletionLedger.Scope, ids: Set<Int>) -> Bool {
        let wasQuarantined = remoteDeletions.isQuarantined(scope)
        guard remoteDeletions.observe(scope,ids:ids) else { return false }
        messageReminders.deleted(account:scope.owner,chat:scope.chat,
                                 messages:remoteDeletions.isQuarantined(scope) ? nil : ids)
        if !wasQuarantined { noteDeletionQuarantine(scope) }
        return true
    }

    private func reconcileReferences(to chat: Int) {
        // Copies of explicitly linked reply snippets in other known chats
        // must not keep the text of a newly deleted target.
        func references(_ row: RemoteMessage) -> Bool {
            row.replyReference?.chat == chat || row.replyReference?.ambiguousChat == true
        }
        let affectedRows = messages.compactMap { id, rows in
            id != chat && rows.contains(where:references) ? id : nil
        }
        let affectedDrafts = draftOptions.compactMap { id, options in
            id != chat && options.reply.map(references) == true ? id : nil
        }
        for id in Set(affectedRows + affectedDrafts) { if let scope = deletionScope(id) { reconcileDeletedChat(scope) } }
    }

    private func observeDeletion(_ notice: NativeRemoteDeletionWire.Notice) {
        switch notice {
        case .removed(let chat,let ids):
            guard let scope = deletionScope(chat), recordDeletedIDs(scope,ids:ids) else { return }
            reconcileDeletedChat(scope); reconcileReferences(to:chat)
        case .oversized(let chat):
            guard let scope = deletionScope(chat) else { return }
            let wasQuarantined = remoteDeletions.isQuarantined(scope)
            guard remoteDeletions.quarantine(scope) else { return }
            messageReminders.deleted(account:scope.owner,chat:scope.chat,messages:nil)
            if !wasQuarantined { noteDeletionQuarantine(scope) }
            reconcileDeletedChat(scope); reconcileReferences(to:chat)
        }
    }

    private func acceptedRemoteRows(_ rows: [Fields], scope: NativeRemoteDeletionLedger.Scope,
                                    source: NativeRemoteDeletionWire.Source) -> [RemoteMessage] {
        guard deletionScope(scope.chat) == scope else { return [] }
        var result: [RemoteMessage] = []
        for raw in rows {
            guard NativeRemoteDeletionWire.matchesRegular(raw,chat:scope.chat) else { continue }
            if NativeRemoteDeletionWire.isRemoved(raw) {
                if let id = NativeRemoteDeletionWire.removedRow(raw,chat:scope.chat,source:source) {
                    observeDeletion(.removed(chat:scope.chat,ids:[id]))
                }
                continue
            }
            if let item = RemoteMessage(raw) { result.append(item) }
        }
        // A deletion later in the same page must also filter earlier rows.
        return visibleRemoteMessages(result,in:scope.chat)
    }

    func history(_ id: Int, older: Bool = false) async {
        guard stage == .ready, let scope = deletionScope(id),
              !remoteDeletions.isQuarantined(scope), loading.insert(id).inserted else { return }
        let current = generation
        defer { if deletionScope(id) == scope { loading.remove(id) } }
        let from = (older ? historyBefore[id] ?? messages[id]?.first?.time : nil) ?? Int(Date().timeIntervalSince1970*1000)+60000
        do {
            let page = try await request(49,["chatId":id,"from":from,"backward":50,"forward":0,"getMessages":true])
            guard stage == .ready, deletionScope(id) == scope,
                  NativeRemoteDeletionWire.matchesRegular(page,chat:id),
                  let rows = page["messages"] as? [Fields] else { throw WireError.malformed }
            // Raw authoritative row timestamps advance the cursor even when
            // every message in a page has already been deleted.
            let times = rows.filter { NativeRemoteDeletionWire.matchesRegular($0,chat:id) }
                .compactMap { MaxReadReceiptPolicy.mark($0["time"]) }
            if let earliest = times.min() { historyBefore[id] = min(historyBefore[id] ?? earliest,earliest) }
            let batch = acceptedRemoteRows(rows,scope:scope,source:.history)
            if rows.count < 50 || (older && !times.contains { $0 < from }) { exhausted.insert(id) }
            merge(batch,id)
        } catch { if current == generation, deletionScope(id) == scope { issue = "Не удалось загрузить историю." } }
    }

    private func merge(_ rows: [RemoteMessage], _ id: Int) {
        guard let scope = deletionScope(id) else { return }
        var merged: [String: RemoteMessage] = [:]
        for row in visibleRemoteMessages(messages[id] ?? [],in:id) { merged[row.id] = row }
        for row in visibleRemoteMessages(rows,in:id) {
            merged[row.id] = row
            if let proof = row.forwardProof {
                forwardLedger.resolve(accountID:account,destination:id,proof:proof)
            }
        }
        messages[id] = merged.values.sorted { ($0.time,$0.id) < ($1.time,$1.id) }
        if let latest = messages[id]?.last, var chat = chats[id], latest.time >= chat.time {
            chat.preview = latest.text; chat.time = latest.time
            chat.previewMessageID = NativeRemoteDeletionWire.messageID(latest.id)
            chats[id] = chat
        }
        reconcileDeletedChat(scope)
    }

    // MARK: Account/chat-scoped composer transaction
    private func draftKey(account: Int, chat: Int) -> String { "draft.\(account).\(chat)" }

    private func readDraft(_ key: String) throws -> String? {
        #if DEBUG
        if fixture != nil { return fixtureDrafts[key] }
        #endif
        return try SessionKey.get(key)
    }

    private func writeDraft(_ text: String?, _ key: String) {
        #if DEBUG
        if fixture != nil { fixtureDrafts[key] = text; return }
        #endif
        do { try SessionKey.set(text,key) }
        catch { issue = "Не удалось сохранить черновик в Связке ключей." }
    }

    func openDraft(_ chat: Int) -> NativeDraftSendLedger.Room? {
        guard stage == .ready, account > 0, chats[chat] != nil else { return nil }
        if let room = draftLedger.room(chat:chat) { return room }
        do {
            let restored = try readDraft(draftKey(account:account,chat:chat)) ?? ""
            let room = draftLedger.open(chat:chat,restored:restored)
            if room != nil, draftOptions[chat] == nil { draftOptions[chat] = DraftOptions() }
            return room
        } catch { issue = "Не удалось открыть сохранённый черновик."; return nil }
    }

    func options(in room: NativeDraftSendLedger.Room) -> DraftOptions? {
        guard draftLedger.text(in:room) != nil else { return nil }
        return draftOptions[room.chat]
    }

    func editDraft(_ text: String, in room: NativeDraftSendLedger.Room) {
        guard draftLedger.text(in:room) != text,
              draftLedger.edit(text,in:room) else { return }
        writeDraft(text.isEmpty ? nil : text,draftKey(account:room.account,chat:room.chat))
    }

    func updateDraftOptions(in room: NativeDraftSendLedger.Room, _ update: (inout DraftOptions) -> Void) {
        guard let text = draftLedger.text(in:room), let prior = options(in:room) else { return }
        var options = prior
        update(&options)
        if var reply = options.reply, let scope = deletionScope(room.chat) {
            if !remoteDeletions.visible(scope,id:positiveMessageID(reply.id)) {
                // A stale menu callback may still hold a removed message value.
                // Keep the invalid target (so no silent plain send), not its body.
                reply.redactDeletedReply()
                options.reply = reply
            } else if let sanitized = visibleRemoteMessages([reply],in:scope).first {
                options.reply = sanitized
            }
        }
        if options.same(as:prior) {
            // Quote/author are display-only: scrub a stale cached copy without
            // invalidating a claimed SEND or changing the unsent draft version.
            if let original = prior.reply, let scope = deletionScope(room.chat),
               let sanitized = visibleRemoteMessages([original],in:scope).first,
               sanitized.quote != original.quote || sanitized.quoteSender != original.quoteSender {
                // Only scrub the already selected copy, never reintroduce a
                // stale callback's other payload via a display-only refresh.
                var metadata = prior
                metadata.reply = sanitized
                draftOptions[room.chat] = metadata
            }
            return
        }
        guard draftLedger.edit(text,in:room,metadataChanged:true) else { return }
        draftOptions[room.chat] = options
        if options.reply?.isDeletedReplyPlaceholder == true {
            issue = "Невозможно ответить на это сообщение."
        }
    }

    /// Called only by an explicit confirmation after the duplicate warning.
    /// No message is sent or cleared: it merely unlocks future submissions.
    func releaseUnconfirmedDraft(_ attempt: NativeDraftSendLedger.Attempt,
                                 in room: NativeDraftSendLedger.Room) {
        guard stage == .ready else { return }
        if draftLedger.resolve(attempt,in:room,verifiedDelivered:false) == .preserved { issue = nil }
    }

    /// Only the exact unresolved attempt shown in a user-confirmed warning may
    /// be released. Merely reopening the view or reconnecting never retries.
    func claimDraft(_ room: NativeDraftSendLedger.Room,
                    explicitlyRetrying previous: NativeDraftSendLedger.Attempt? = nil) -> DraftSubmission? {
        guard stage == .ready, let text = draftLedger.text(in:room),
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              let settings = options(in:room), validateDraft(settings,in:room.chat) else { return nil }
        if let uncertain = draftLedger.unresolved(room) {
            guard previous == uncertain else { return nil }
            _ = draftLedger.resolve(uncertain,in:room,verifiedDelivered:false)
        } else if previous != nil { return nil }
        guard let attempt = draftLedger.claim(room) else { return nil }
        issue = nil
        return DraftSubmission(attempt:attempt,options:settings)
    }

    private func strictInteger(_ raw: Any?) -> Int? {
        guard let raw, type(of:raw) == Int.self else { return nil }
        return raw as? Int
    }

    private func positiveMessageID(_ raw: Any?) -> Int? {
        if let integer = strictInteger(raw), integer > 0 { return integer }
        guard let text = raw as? String, let integer = Int(text), integer > 0,
              String(integer) == text else { return nil }
        return integer
    }

    private func scheduledMilliseconds(_ date: Date) -> Int? {
        let millis = date.timeIntervalSince1970 * 1000
        guard date.timeIntervalSinceNow > 10, millis.isFinite,
              millis >= 1, millis <= 253_402_300_799_999 else { return nil }
        return Int(millis)
    }

    private func validReply(_ reply: RemoteMessage?, in chat: Int) -> Bool {
        guard let reply else { return true }
        guard !reply.isDeletedReplyPlaceholder, let id = positiveMessageID(reply.id), let scope = deletionScope(chat),
              remoteDeletions.visible(scope,id:id) else {
            issue = "Невозможно ответить на это сообщение."
            return false
        }
        return true
    }

    private func validateDraft(_ settings: DraftOptions, in chat: Int) -> Bool {
        if settings.planning && scheduledMilliseconds(settings.when) == nil {
            issue = "Выберите время в будущем."
            return false
        }
        return validReply(settings.reply,in:chat)
    }

    @discardableResult
    func sendDraft(_ submission: DraftSubmission) async -> NativeDraftSendLedger.Result {
        let attempt = submission.attempt, room = attempt.room, settings = submission.options
        guard draftDispatches[room] == nil, draftLedger.canBeginTransmission(attempt) else { return .ignored }
        guard let scope = remoteMessageScope(room.chat), scope.owner == room.account,
              scope.generation == room.generation, validateDraft(settings,in:room.chat) else {
            draftLedger.cancelBeforeTransmission(attempt)
            return .ignored
        }
        draftDispatches[room] = attempt
        defer { if draftDispatches[room] == attempt { draftDispatches.removeValue(forKey:room) } }
        let accepted = await transmitText(attempt.text,to:room.chat,reply:settings.reply,
            formatted:settings.formatted,at:settings.planning ? settings.when : nil,notify:!settings.quiet,
            scope:scope,attempt:attempt)
        if accepted {
            let result = draftLedger.acknowledged(attempt)
            if result == .cleared {
                // There is no await between compare-and-clear and the scoped
                // disk write. A prior owner/view can never clear a newer draft.
                draftOptions[room.chat] = DraftOptions()
                let key = draftKey(account:room.account,chat:room.chat)
                do {
                    if let persisted = try readDraft(key), persisted != attempt.text {
                        // Defensive comparison against an unexpected storage
                        // writer. Never erase a different persisted draft.
                        _ = draftLedger.edit(persisted,in:room)
                        return .preserved
                    }
                    writeDraft(nil,key)
                } catch {
                    // The server acknowledged the send. Do not retry the
                    // message or delete a Keychain entry we couldn't compare.
                    issue = "Сообщение отправлено, но не удалось проверить сохранённый черновик."
                }
            }
            return result
        }
        // The attempt starts only inside beforeTransmit, not when the UI
        // launches this task. A locally blocked reply leaves an editable draft.
        if draftLedger.canBeginTransmission(attempt) { draftLedger.cancelBeforeTransmission(attempt) }
        else { draftLedger.notConfirmed(attempt) }
        return .ignored
    }

    /// Called only on the already correlated op64 response. MAX replies can
    /// wrap a message or supply the row directly. Explicit scope/echo fields
    /// must agree, even when the response otherwise looks like a valid row.
    private func confirmedSendRow(_ response: Fields, owner: Int, chat: Int, cid: Int,
                                  expectedTime: Int?) -> Fields? {
        let row: Fields
        if let wrapped = response["message"] {
            guard let message = wrapped as? Fields else { return nil }
            row = message
        } else { row = response }
        for fields in [response,row] {
            if NativeRemoteDeletionWire.isRemoved(fields) { return nil }
            if let error = fields["error"], !(error is NSNull) { return nil }
            if let value = fields["chatId"], strictInteger(value) != chat { return nil }
            if let value = fields["cid"], strictInteger(value) != cid { return nil }
            if let value = fields["sender"], strictInteger(value) != owner { return nil }
        }
        if let expectedTime {
            // Legacy delayed-send receipts can contain only delayedAttributes.
            // Exact pending request correlation plus exact requested time is
            // required; if a row identity is present it must be valid too.
            guard let attributes = row["delayedAttributes"] as? Fields,
                  strictInteger(attributes["timeToFire"]) == expectedTime else { return nil }
            if let value = row["id"], positiveMessageID(value) == nil { return nil }
            return row
        }
        guard strictInteger(row["sender"]) == owner, owner > 0,
              positiveMessageID(row["id"]) != nil,
              let stamp = strictInteger(row["time"]), MaxReadReceiptPolicy.mark(stamp) != nil,
              row["delayedAttributes"] == nil || row["delayedAttributes"] is NSNull else { return nil }
        return row
    }

    // IDs already known at actual wire admission cannot prove this SEND
    // created a new message. Keep only numeric identity, not message bodies.
    private func knownSendIDs(in chat:Int) -> Set<Int> {
        var ids = Set((messages[chat] ?? []).compactMap { Int($0.id) }.filter { $0 > 0 })
        if let previewID = chats[chat]?.previewMessageID { ids.insert(previewID) }
        return ids
    }

    private func canInstallSend(_ row:RemoteMessage,in chat:Int,knownAtDispatch:Set<Int>) -> Bool {
        guard let id = positiveMessageID(row.id), !knownAtDispatch.contains(id) else { return false }
        // Loaded rows/preview IDs do not retain authoritative source or raw
        // wire identity. Even an exact display match might be history or a
        // lossy notification for another operation. No loaded ID can mint a
        // fresh destructive receipt or be overwritten by this SEND ACK.
        return !knownSendIDs(in:chat).contains(id)
    }

    private func rejectConflictingSend(_ row:RemoteMessage,in chat:Int) {
        if let id = positiveMessageID(row.id), var existing = messages[chat] {
            var revoked = false
            for index in existing.indices where Int(existing[index].id) == id {
                if existing[index].plainSendReceipt != nil {
                    existing[index].plainSendReceipt = nil
                    revoked = true
                }
            }
            // Preserve all visible content; deliberately revoke any now
            // ambiguous destructive capability, including captured copies.
            if revoked { messages[chat] = existing }
        }
        // Do not immediately merge a history response over the conflicting
        // known row. The SEND remains uncertain until explicit reconciliation.
        issue = "MAX вернул противоречивый ID сообщения. Проверьте историю перед повтором."
    }

    func send(_ text: String, to id: Int, reply:RemoteMessage? = nil, formatted:Bool = false, at date:Date? = nil, notify:Bool = true) async -> Bool {
        guard let scope = remoteMessageScope(id) else { return false }
        return await transmitText(text,to:id,reply:reply,formatted:formatted,at:date,notify:notify,scope:scope,attempt:nil)
    }

    private func transmitText(_ text: String, to id: Int, reply: RemoteMessage?, formatted: Bool,
                              at date: Date?, notify: Bool, scope: NativeRemoteDeletionLedger.Scope,
                              attempt: NativeDraftSendLedger.Attempt?) async -> Bool {
        guard !Task.isCancelled, remoteMessageScope(id) == scope, !text.isEmpty, validReply(reply,in:id) else { return false }
        let plainPeer = reply == nil && !formatted && date == nil ? deletionPeer(id) : nil
        let current = scope.generation, owner = scope.owner
        do {
            let content = MessageFormat(text,enabled:formatted)
            let cid = -Int.random(in:1...Int.max/2)
            var body:Fields = ["cid":cid,"text":content.text,"elements":content.spans,"attaches":[Any]()]
            var expectedTime: Int?
            if let date {
                guard let time = scheduledMilliseconds(date) else { issue = "Выберите время в будущем."; return false }
                expectedTime = time
                body["delayedAttributes"] = ["timeToFire":time,"notifySender":true] as Fields
            }
            if let reply {
                guard let target = positiveMessageID(reply.id) else { throw WireError.malformed }
                body["link"] = ["type":"REPLY","chatId":id,"messageId":target] as Fields
            }
            let cancellation = ActionCancellation()
            var dispatchAdmitted = false
            var knownAtDispatch = Set<Int>()
            let result = try await withTaskCancellationHandler {
                try await request(64,["chatId":id,"message":body,"notify":notify],beforeTransmit: {
                    guard cancellation.allowed, self.remoteMessageScope(id) == scope,
                          self.validReply(reply,in:id) else { return false }
                    if let attempt {
                        guard attempt.room.account == owner, attempt.room.generation == current,
                              attempt.room.chat == id, self.draftLedger.beginTransmission(attempt) else { return false }
                    }
                    if expectedTime == nil { knownAtDispatch = self.knownSendIDs(in:id) }
                    dispatchAdmitted = true
                    return true
                })
            } onCancel: { cancellation.cancel() }
            guard dispatchAdmitted, current == generation, owner == account, stage == .ready else { return false }
            let confirmed = confirmedSendRow(result,owner:owner,chat:id,cid:cid,expectedTime:expectedTime)
            if expectedTime != nil {
                guard confirmed != nil else {
                    issue = "MAX не подтвердил точное время. Проверьте отложенные и историю до повтора."
                    return false
                }
                return true
            }
            if let confirmed, var row = RemoteMessage(confirmed) {
                guard canInstallSend(row,in:id,knownAtDispatch:knownAtDispatch) else {
                    rejectConflictingSend(row,in:id)
                    return false
                }
                // A delivered SEND still reconciles after cancellation;
                // it may not grant a new destructive action capability.
                if let plainPeer, cancellation.allowed, !Task.isCancelled, deletionPeer(id) == plainPeer {
                    row.plainSendReceipt = NativeOwnDeletion.Receipt(confirmed:confirmed,response:result,
                        sent:text,scope:scope,peer:plainPeer)
                }
                merge([row],id)
                return true
            }
            // Refresh history, but matching text is not a receipt for this write.
            await history(id)
            if current == generation, owner == account { issue = "MAX не подтвердил сообщение. Проверьте историю перед повтором." }
            return false
        } catch BeforeTransmissionError.blocked {
            return false
        } catch {
            if current == generation, owner == account { issue = "Доставка не подтверждена. Проверьте историю перед повтором." }
            return false
        }
    }

    // Integration boundary for a future, explicitly accepted native call.
    // No trusted native profile currently exists in production configuration.
    // It must come from an independently verified deployment, not VCP or
    // legacy Android fields. This function does not start CallKit or WebRTC.
    func takeIncomingVoiceForAnswer(id: String, caller: Int,
                                    profile: NativeVoiceClientInfo,
                                    origins: Set<NativeVoiceTLSOrigin>, relayOnly: Bool) throws
        -> NativeVoiceDirectBootstrap {
        guard let scope = currentCallConnection else { throw NativeVoiceSessionError.unavailable }
        return try callInbox.takeForAnswer(id:id, caller:caller, connection:scope,
                                           profile:profile, origins:origins, relayOnly:relayOnly)
    }

    var incomingCallRoute: NativeIncomingRoute {
        .init(scope: currentCallConnection, noticeID: callInbox.current?.noticeID)
    }

    func incomingCallScope(noticeID: UUID) -> MaxCallInbox.Connection? {
        guard callInbox.current?.noticeID == noticeID else { return nil }
        return currentCallConnection
    }

    func takeIncomingVoiceForNotice(_ noticeID: UUID, policy: NativeIncomingProviderPolicy) throws
        -> NativeVoiceDirectBootstrap {
        guard let call = callInbox.current, call.noticeID == noticeID,
              incomingCallScope(noticeID: noticeID) == policy.scope else {
            throw NativeVoiceSessionError.unavailable
        }
        return try takeIncomingVoiceForAnswer(id: call.id, caller: call.caller,
                     profile: policy.profile, origins: policy.origins, relayOnly: policy.relayOnly)
    }

    private func event(_ frame: MaxFrame) {
        guard stage == .ready || stage == .syncing else { return }
        let data = frame.fields
        if frame.opcode == NativeFolderWire.notification {
            // Notification is an invalidation, never an authoritative delta.
            if chatListConnectionScope != nil,
               NativeFolderWire.matchesNotification(cmd:frame.cmd,opcode:frame.opcode,fields:data) {
                chatFolderRevision &+= 1
            }
            return
        }
        var alert = false
        // An unauthenticated/reconnecting transport must not ring, even if the
        // old display stage has not changed yet. Do not poison the replay
        // cache with notifications received before login/sync completed.
        if frame.cmd == 0, let scope = currentCallConnection,
           data["error"] == nil || data["error"] is NSNull {
            if frame.opcode == 137 { alert = callInbox.start(data, authenticated:scope) }
            if frame.opcode == 128, let message = data["message"] as? Fields {
                callInbox.finish(message, authenticated:scope)
            }
        }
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
        if frame.opcode == 135, frame.cmd == 0, let chat = data["chat"] as? Fields,
           let id = NativeRemoteDeletionWire.chatID(chat["id"]), deletionScope(id,known:false) != nil,
           NativeRemoteDeletionWire.matchesRegular(data,chat:id) { apply(["chats":[chat]],live:true) }
        if frame.opcode == 142 {
            guard frame.cmd == 0, let notice = NativeRemoteDeletionWire.notification(data) else { return }
            observeDeletion(notice)
            return
        }
        if frame.opcode == 128 {
            guard frame.cmd == 0, let id = NativeRemoteDeletionWire.chatID(data["chatId"]),
                  let scope = deletionScope(id,known:false), NativeRemoteDeletionWire.matchesRegular(data,chat:id),
                  let raw = data["message"] as? Fields, NativeRemoteDeletionWire.matchesRegular(raw,chat:id) else { return }
            if NativeRemoteDeletionWire.isRemoved(raw) {
                if let notice = NativeRemoteDeletionWire.removedMessage(data) { observeDeletion(notice) }
                return
            }
            guard let row = RemoteMessage(raw),
                  remoteDeletions.visible(scope,id:NativeRemoteDeletionWire.messageID(row.id)) else { return }
            if let fire = row.fire, fire > Int(Date().timeIntervalSince1970*1000) { return }
            if chats[id] == nil { chats[id] = RemoteChat(id:id,title:"Чат \(id)",preview:"",time:0,unread:0,muted:false) }
            alert = row.sender != account && allowsLocalMessageAlert(chat:id) && messages[id]?.contains(where: { $0.id == row.id }) != true
            merge([row],id)
        }
        #if DEBUG
        if fixture != nil { return }
        #endif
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
    private func readPush(_ name: String) throws -> String? {
        #if DEBUG
        if fixture != nil { return fixturePushRecords[name] }
        #endif
        return try SessionKey.get(name)
    }

    private func writePush(_ value: String?, _ name: String) throws {
        #if DEBUG
        if fixture != nil { fixturePushRecords[name] = value; return }
        #endif
        try SessionKey.set(value,name)
    }

    var hasPush: Bool { (try? readPush("push.\(account)")) != nil }
    var pushPending: Bool {
        guard let record = try? PushSubscriptionJournal.decode(readPush("push.\(account)")) else { return false }
        return record.phase != .active
    }

    func bindPush(_ binding: PushBinding?) async throws {
        guard let scope = chatListConnectionScope,
              pushChangesInFlight.insert(scope.owner).inserted else { throw WireError.disconnected }
        defer { pushChangesInFlight.remove(scope.owner) }
        let name = "push.\(scope.owner)"
        let previous = try PushSubscriptionJournal.decode(readPush(name))
        let operation: PushSubscriptionJournal.Record
        if let binding {
            operation = try PushSubscriptionJournal.beginSubscribe(endpoint:binding.endpoint,current:previous)
        } else {
            operation = try PushSubscriptionJournal.beginUnsubscribe(current:previous)
        }
        // This path is Apple Web Push only; never transmit an arbitrary URL
        // from the generic relay journal. Keep the legacy raw endpoint readable.
        guard PushBinding.validAppleEndpoint(operation.endpoint) else { throw WireError.malformed }
        try writePush(PushSubscriptionJournal.encode(operation),name)
        var admitted = false
        let ack = try await request(22,["subscribe":binding != nil,"pushToken":operation.endpoint,
            "secretKey":binding?.secret ?? "","publicKey":binding?.key ?? ""],beforeTransmit:{
                guard !Task.isCancelled, self.chatListConnectionScope == scope,
                      (try? PushSubscriptionJournal.decode(self.readPush(name))) == operation else { return false }
                admitted = true
                return true
            })
        guard admitted, chatListConnectionScope == scope else { throw WireError.disconnected }
        // The socket has matched cmd=1, opcode=22 and sequence. Nothing in
        // a structured error, or an unknown payload, proves remote success.
        guard ack.isEmpty || (ack.count == 1 && ack["error"] is NSNull) else { throw WireError.rejected }
        let stored = try PushSubscriptionJournal.decode(readPush(name))
        let next = binding == nil
            ? try PushSubscriptionJournal.acknowledgeUnsubscribe(operation,current:stored)
            : try PushSubscriptionJournal.acknowledgeSubscribe(operation,current:stored)
        try writePush(PushSubscriptionJournal.encode(next),name)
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
        guard stage == .ready, let scope = deletionScope(chat) else { throw WireError.missing }
        let page = try await request(49,["chatId":chat,"itemType":"DELAYED","from":1,"backward":150,"forward":0,"backwardTime":0,"forwardTime":0,"getChat":false,"getMessages":true,"interactive":false])
        guard stage == .ready, deletionScope(chat) == scope,
              NativeRemoteDeletionWire.matches(page,chat:chat), let rows = page["messages"] as? [Fields] else { throw WireError.malformed }
        // DELAYED is a separate item type: do not infer regular tombstones
        // from it. Never show an explicitly REMOVED/known-tombstoned row.
        return visibleRemoteMessages(rows.filter { NativeRemoteDeletionWire.matches($0,chat:chat) }
            .compactMap(RemoteMessage.init),in:chat).sorted { ($0.fire ?? $0.time) < ($1.fire ?? $1.time) }
    }
    // Created from the conversation's captured room, never from the account
    // that happens to be current when a menu or alert callback finally runs.
    struct MessageAction {
        let room: NativeDraftSendLedger.Room
        let message: RemoteMessage
        let id: Int
        var storage: String { "edit.\(room.account).\(room.chat).\(id)" }

        init?(_ message: RemoteMessage, chat: Int, room: NativeDraftSendLedger.Room?) {
            guard let room, room.chat == chat, message.fire == nil, !message.isDeletedReplyPlaceholder,
                  let id = NativeRemoteDeletionWire.messageID(message.id) else { return nil }
            self.room = room
            self.message = message
            self.id = id
        }
    }

    func accepts(_ target: MessageAction) -> Bool {
        let room = target.room
        guard !busy, let connection = currentCallConnection, connection.account == room.account,
              connection.generation == room.generation, chats[room.chat]?.id == room.chat,
              draftLedger.room(chat:room.chat) == room, let scope = remoteMessageScope(room.chat),
              remoteDeletions.visible(scope,id:target.id) else { return false }
        // Search hits need not be paged into history. A conflicting loaded
        // version, however, must not be overwritten by a delayed edit.
        if let row = messages[room.chat]?.first(where: { $0.id == target.message.id }) {
            return row.sender == target.message.sender && row.time == target.message.time &&
                row.text == target.message.text && row.fire == nil && row.editable == target.message.editable
        }
        return true
    }

    func setOverride(_ value: String?, for target: MessageAction,
                     write: (String?, String) throws -> Void = SessionKey.set) throws {
        try Task.checkCancellation()
        guard accepts(target) else { throw WireError.disconnected }
        try write(value,target.storage)
    }

    // request queues its actual socket send in another Task. Its cancellation
    // bit is not the caller's, so carry cancellation up to the wire gate.
    private final class ActionCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var allowed: Bool { lock.withLock { !cancelled } }
    }

    // Legacy v1.3.0+124 MSG_EDIT/MSG_REACTION/MSG_CANCEL_REACTION
    // use Packet.isOk, so a correctly correlated empty response remains a
    // valid no-echo success. Explicit ordinary-message echoes may not disagree.
    private func confirmedMessageAction(_ response: Fields, target: MessageAction,
                                        opcode: Int, payload: Fields) -> Bool {
        guard [67,178,179].contains(opcode) else { return false }
        var levels = [response]
        if let nested = response["message"] {
            guard let row = nested as? Fields, row["message"] == nil else { return false }
            levels.append(row)
        }
        for fields in levels {
            guard NativeRemoteDeletionWire.matchesRegular(fields,chat:target.room.chat),
                  fields["delayedAttributes"] == nil || fields["delayedAttributes"] is NSNull,
                  fields["status"] == nil || (fields["status"] as? String) == "SENT" else { return false }
            for key in ["id","messageId"] {
                if let echo = fields[key], NativeRemoteDeletionWire.messageID(echo) != target.id { return false }
            }
            if opcode == 67 {
                guard let text = payload["text"] as? String else { return false }
                if let sender = fields["sender"], strictInteger(sender) != target.room.account { return false }
                if let echo = fields["text"], (echo as? String) != text { return false }
            } else if let rawInfo = fields["reactionInfo"], !(rawInfo is NSNull) {
                // The legacy response may include reactionInfo.yourReaction.
                // An absent echo is permitted; an explicit different one is not.
                guard let info = rawInfo as? Fields, Self.authReplySucceeded(info) else { return false }
                if let echo = info["yourReaction"] {
                    if opcode == 178 {
                        guard let intended = (payload["reaction"] as? Fields)?["id"] as? String,
                              (echo as? String) == intended else { return false }
                    } else if !(echo is NSNull) && (echo as? String) != "" { return false }
                }
            }
        }
        return true
    }

    private func performMessageAction(_ target: MessageAction, opcode: Int, payload: Fields) async throws {
        try Task.checkCancellation()
        guard accepts(target) else { throw WireError.disconnected }
        let cancellation = ActionCancellation()
        let response = try await withTaskCancellationHandler {
            try await request(opcode,payload,beforeTransmit:{
                cancellation.allowed && self.accepts(target)
            })
        } onCancel: { cancellation.cancel() }
        try Task.checkCancellation()
        guard accepts(target) else { throw WireError.disconnected }
        guard confirmedMessageAction(response,target:target,opcode:opcode,payload:payload)
        else { throw WireError.rejected }
    }

    private func deletionPeer(_ id: Int) -> Int? {
        guard let chat = chats[id], chat.kind == .dialog, chat.knownMetadata.contains(.peer),
              let peer = chat.peer, peer > 0, peer != account else { return nil }
        return peer
    }

    func canDeleteForEveryone(_ target: MessageAction) -> Bool {
        let chat = target.room.chat
        guard accepts(target), target.message.sender == target.room.account,
              let proof = target.message.plainSendReceipt, !proof.used, proof.id == target.id,
              remoteMessageScope(chat) == proof.scope, deletionPeer(chat) == proof.peer,
              let loaded = messages[chat]?.first(where:{ $0.id == target.message.id }),
              loaded.plainSendReceipt === proof, !loaded.isDeletedReplyPlaceholder else { return false }
        return true
    }

    func deleteForEveryone(_ target: MessageAction, confirmed: Bool,
                           stillPresented: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard confirmed, stillPresented(), canDeleteForEveryone(target),
              let proof = target.message.plainSendReceipt else { throw WireError.rejected }
        let chat = target.room.chat
        let cancellation = ActionCancellation()
        let response = try await withTaskCancellationHandler {
            try await request(NativeOwnDeletion.opcode,NativeOwnDeletion.payload(chat:chat,id:target.id),
                beforeTransmit:{
                    cancellation.allowed && stillPresented() && self.canDeleteForEveryone(target) && proof.take()
                })
        } onCancel: { cancellation.cancel() }
        // Once sent, a genuine ACK is authoritative even if the bubble has
        // disappeared. Never carry it across a reconnect/account switch.
        guard proof.used, remoteMessageScope(chat) == proof.scope, deletionPeer(chat) == proof.peer,
              draftLedger.room(chat:chat) == target.room,
              NativeOwnDeletion.confirms(response,chat:chat,id:target.id) else { throw WireError.rejected }
        observeDeletion(.removed(chat:chat,ids:[target.id]))
    }

    func react(_ target: MessageAction, emoji: String?) async throws {
        var body: Fields = ["chatId":target.room.chat,"messageId":target.id]
        if let emoji { body["reaction"] = ["reactionType":"EMOJI","id":emoji] }
        try await performMessageAction(target,opcode:emoji == nil ? 179 : 178,payload:body)
    }

    func edit(_ target: MessageAction, text: String) async throws {
        var updated = target.message
        guard updated.sender == target.room.account, updated.editable,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw WireError.missing }
        try await performMessageAction(target,opcode:67,payload:[
            "chatId":target.room.chat,"messageId":target.id,"text":text,"elements":[Any]()
        ])
        try Task.checkCancellation()
        guard accepts(target) else { throw WireError.disconnected }
        updated.plainSendReceipt = nil
        updated.text = text
        merge([updated],target.room.chat)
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

    func searchMessages(_ text:String,in chat:Int, admitted: @escaping @MainActor () -> Bool = { true }) async throws -> [RemoteMessage] {
        guard stage == .ready, let scope = deletionScope(chat), !text.isEmpty else { throw WireError.missing }
        let result = try await request(73,["query":text,"chatId":chat,"count":50],beforeTransmit:{
            self.stage == .ready && self.deletionScope(chat) == scope && admitted()
        })
        guard stage == .ready, deletionScope(chat) == scope, NativeRemoteDeletionWire.matchesRegular(result,chat:chat),
              let rows = result["result"] as? [Fields] else { throw WireError.malformed }
        let raw = rows.compactMap { envelope -> Fields? in
            guard NativeRemoteDeletionWire.matchesRegular(envelope,chat:chat) else { return nil }
            if let wrapped = envelope["message"] { return wrapped as? Fields }
            return envelope
        }
        var ids = Set<String>()
        return acceptedRemoteRows(raw,scope:scope,source:.search)
            .filter { ids.insert($0.id).inserted }.sorted { $0.time < $1.time }
    }
}

extension MaxSession {
    struct ForwardPicker: Identifiable {
        let id = UUID()
        let action: MessageAction
        let source: NativeForwardSource
        let origin: NativeForwardRecipient
        let recipients: [NativeForwardRecipient]
    }

    var currentForwardScope: NativeForwardScope? {
        guard let scope = chatListConnectionScope, callInbox.current == nil else { return nil }
        return NativeForwardScope(accountID:scope.owner,generation:scope.generation)
    }

    private func forwardArchive() -> Set<Int>? {
        #if DEBUG
        if fixture != nil { return ScreenshotFixture.nativeListArchiveIDs }
        #endif
        return try? NativeArchivePersistence.device.read(account)
    }

    private func forwardRecipient(_ id: Int) -> NativeForwardRecipient? {
        guard let chat = chats[id], let kind = chat.kind, id != 0,
              kind != .dialog || chat.peer != nil,
              let scope = remoteMessageScope(id), !remoteDeletions.isQuarantined(scope),
              !chat.suspectsForwardProtection, !NativeForwardRecord.suspectedOpaqueText(chat.preview),
              messages[id]?.contains(where: { $0.suspectsForwardProtection }) != true else { return nil }
        // Never put the destination's last message in a forwarding sheet.
        return .init(id:id,title:chat.title,preview:"",isContact:kind == .dialog,peer:chat.peer,kind:kind)
    }

    func forwardRecipients() -> [NativeForwardRecipient] {
        guard currentForwardScope != nil, let archive = forwardArchive() else { return [] }
        return chats.values.filter { !archive.contains($0.id) }.sorted {
            $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time
        }.compactMap { forwardRecipient($0.id) }
    }

    func forwardSource(_ item: RemoteMessage, in chatID: Int) -> NativeForwardSource? {
        guard let scope = currentForwardScope, let chat = forwardRecipient(chatID),
              let record = item.forwardRecord, item.replyReference == nil, record.attribution == nil,
              record.kinds.isEmpty, record.text == item.text, item.id == String(record.id),
              chat.kind != .dialog || record.senderID == scope.accountID || record.senderID == chat.peer,
              let row = messages[chatID]?.first(where: { $0.id == item.id }),
              row.forwardRecord == record, row.text == item.text, row.replyReference == nil else { return nil }
        return NativeForwardSource(scope:scope,chatID:chatID,title:chat.title,
            author:record.senderID == account ? "Вы" : (names[record.senderID] ?? "Пользователь MAX"), records:[record])
    }

    private func originalVisible(_ action: MessageAction) -> Bool {
        #if DEBUG
        if fixture != nil { return true }
        #endif
        do { return try SessionKey.get(action.storage) == nil }
        catch { return false }
    }

    func forwardPicker(_ action: MessageAction) -> ForwardPicker? {
        guard accepts(action), originalVisible(action), let source = forwardSource(action.message,in:action.room.chat),
              let origin = forwardRecipient(source.chatID) else { return nil }
        return ForwardPicker(action:action,source:source,origin:origin,
                             recipients:forwardRecipients().filter { $0.id != source.chatID })
    }

    func forwardCurrent(_ picker: ForwardPicker) -> Bool {
        accepts(picker.action) && forwardRecipient(picker.source.chatID) == picker.origin &&
            forwardSource(picker.action.message,in:picker.source.chatID) == picker.source
    }

    func sendForward(_ picker: ForwardPicker, destinations: [Int], confirmed: Bool,
                     presented: @escaping @MainActor () -> Bool) async -> NativeForwardReport {
        let source = picker.source
        guard !forwardDispatchInProgress else {
            return NativeForwardService.notSent(source,destinations:destinations,problem:.busy)
        }
        let selected = Set(destinations)
        let snapshot = Dictionary(uniqueKeysWithValues:picker.recipients.filter { selected.contains($0.id) }.map { ($0.id,$0) })
        guard snapshot.count == selected.count, confirmed, forwardCurrent(picker), presented() else {
            return NativeForwardService.notSent(source,destinations:destinations,
                                                problem:confirmed ? .scopeChanged : .confirmationRequired)
        }
        forwardDispatchInProgress = true
        defer { forwardDispatchInProgress = false }
        let cancellation = ActionCancellation()
        let valid: @MainActor () -> Bool = {
            cancellation.allowed && presented() && self.forwardCurrent(picker)
        }
        let available: @MainActor (Int) -> Bool = { id in
            if id == source.chatID { return self.forwardRecipient(id) == picker.origin }
            guard let target = snapshot[id] else { return false }
            return self.forwardRecipient(id) == target
        }
        let transport = NativeForwardTransport(
            currentScope: { valid() ? source.scope : nil },
            chatAvailable: available,
            locallyProtected: { !available($0) },
            request: { op,body in
                guard valid(), !Task.isCancelled else { throw NativeForwardProblem.scopeChanged }
                let target = body["chatId"] as? Int
                var known = Set<Int>()
                let reply: Fields
                do {
                    reply = try await self.request(op,body,beforeTransmit:{
                        guard valid() else { return false }
                        if op == 64 {
                            guard self.originalVisible(picker.action), let target, snapshot[target] != nil, available(target),
                                  self.forwardArchive()?.contains(target) == false else { return false }
                            known = self.knownSendIDs(in:target)
                        }
                        return true
                    })
                } catch BeforeTransmissionError.blocked { throw NativeForwardProblem.scopeChanged }
                if op == 64, let target {
                    guard valid(), available(target) else { throw WireError.disconnected }
                    guard let cid = (body["message"] as? Fields)?["cid"] as? Int,
                          let row = self.confirmedSendRow(reply,owner:source.scope.accountID,chat:target,cid:cid,expectedTime:nil),
                          let id = NativeRemoteDeletionWire.messageID(row["id"]),
                          let scope = self.remoteMessageScope(target), self.remoteDeletions.visible(scope,id:id),
                          !known.contains(id), !self.knownSendIDs(in:target).contains(id) else { throw WireError.malformed }
                }
                return reply
            },
            acknowledge: { _,_ in }, // Only normal on-open history populates the destination.
            identityMatches: { id,kind,peer in
                guard available(id), let current = self.chats[id] else { return false }
                return current.kind == NativeListChatKind.parse(kind) && current.peer == peer
            },
            previouslyUncertain: { self.forwardLedger.blocks($0) },
            recordUncertain: { attempt in
                self.forwardLedger.mark(attempt)
            })
        let report = await withTaskCancellationHandler {
            await NativeForwardService.send(source,destinations:destinations,confirmed:true,transport:transport)
        } onCancel: { cancellation.cancel() }
        return report
    }
}
