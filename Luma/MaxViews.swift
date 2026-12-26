import SwiftUI
import UserNotifications



struct MaxHome: View {
    @EnvironmentObject var session: MaxSession
    @State private var search = ""
    @State private var signOut = false
    @State private var notes = false
    @State private var push = false
    @State private var lookupContact: ContactLookupID?
    @AppStorage("max.alerts") private var alerts = false
    private var list: [RemoteChat] {
        let id = MaxContactMetadata.parseID(search)
        return session.chats.values.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.preview.localizedCaseInsensitiveContains(search) || (id != nil && $0.peer == id) }.sorted { $0.time > $1.time }
    }

    var body: some View {
        NavigationStack {
            Group {
                if session.stage == .ready {
                    List {
                        #if DEBUG && targetEnvironment(simulator)
                        if ScreenshotFixture.active && search.isEmpty {
                            Text("Тестовая сцена").font(.caption2).foregroundStyle(.secondary)
                                .listRowSeparator(.hidden).proMaxRow()
                            NavigationLink { RichDemoArchive() } label: { Label("Архив чатов",systemImage:"archivebox") }
                                .proMaxRow()
                        }
                        #endif
                        if let id = MaxContactMetadata.parseID(search) {
                            Button("Найти пользователя MAX по ID \(id)") { lookupContact = ContactLookupID(id:id) }
                        }
                        ForEach(list) { chat in
                        NavigationLink { MaxConversation(chat:chat) } label: {
                            HStack(spacing:12) {
                                ContactInitialAvatar(name:chat.title,size:44)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(chat.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    #if DEBUG && targetEnvironment(simulator)
                                    if ScreenshotFixture.active, let kind = RichScreenshotDemo.kind(chat.id) {
                                        Text(kind).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    #endif
                                    Text(chat.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                if chat.unread > 0 { Text("\(chat.unread)").font(.caption.bold()).padding(6).background(.indigo,in:Capsule()).foregroundStyle(.white) }
                            }
                        }.proMaxRow()
                        }
                    }.listStyle(.plain).proMaxList().proMaxBars(tabBar:true)
                    .overlay { if list.isEmpty && MaxContactMetadata.parseID(search) == nil { ContentUnavailableView("Чаты не найдены",systemImage:"magnifyingglass") } }
                    .searchable(text:$search,prompt:"Чаты, сообщения или ID")
                    .onSubmit(of:.search) {
                        if let id = MaxContactMetadata.parseID(search) { lookupContact = ContactLookupID(id:id) }
                    }
                    .refreshable { await session.authenticate() }
                }
            }
            .navigationTitle(session.stage == .ready ? "Чаты" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button("Локальные заметки") { notes = true }
                    if session.stage == .ready {
                        Button("Web Push для закрытого приложения") { push = true }
                        Button(alerts ? "Отключить оповещения" : "Оповещения при подключении") {
                            if alerts { alerts = false }
                            else { Task { alerts = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true } }
                        }
                    }
                    if session.stage != .initial {
                        Button("Удалить сессию с устройства",role:.destructive) { signOut = true }.disabled(session.busy)
                    }
                } label: { Label("Меню",systemImage:"ellipsis.circle") }
            }
            .confirmLocalSessionRemoval($signOut) { session.clear(); search = "" }
        }
        .sheet(item:$lookupContact) { MaxContactLookupSheet(id:$0.id).proMaxPresentation() }
        .sheet(isPresented:$push) { PushSetup().proMaxPresentation() }
        .sheet(isPresented:$notes) { ChatsView().proMaxPresentation() }
        .alert("ProMax",isPresented:Binding(get:{ session.issue != nil },set:{ if !$0 { session.issue = nil } })) {
            Button("Закрыть") { session.issue = nil }
        } message: { Text(session.issue ?? "") }
    }

}

// A fallback is derived only from actual displayed letters, never from
// punctuation (e.g. "Алиса (…)" must not become "А(").
enum ContactDisplayInitials {
    static func make(_ name:String) -> String {
        let letters = name.split(whereSeparator:{ $0.isWhitespace }).compactMap { word -> Character? in
            guard let first = word.first, first.isLetter else { return nil }
            return first
        }
        let value = letters.prefix(2).map { String($0) }.joined().uppercased()
        return String(value.prefix(2))
    }
}

private struct ContactInitialAvatar: View {
    @Environment(\.proMaxAppearance) private var appearance
    let name:String
    let size:CGFloat
    private var initials:String { ContactDisplayInitials.make(name) }
    var body: some View {
        ZStack {
            Circle().fill(appearance == .oled ? Color(white:0.11) : Color(uiColor:.tertiarySystemFill))
            if initials.isEmpty { Image(systemName:"person.fill").font(.system(size:size*0.40,weight:.medium)) }
            else { Text(initials).font(.system(size:size*0.40,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .foregroundStyle(Color.primary).frame(width:size,height:size).accessibilityHidden(true)
    }
}

private struct ConversationHeaderTitle: View {
    @Environment(\.proMaxAppearance) private var appearance
    let name: String
    var body: some View {
        VStack(spacing:1) {
            Text(name).font(.subheadline.weight(.semibold))
                .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8)
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotFixture.active {
                Text("Тестовая сцена").font(.caption2).foregroundStyle(.secondary)
            }
            #endif
        }
        .padding(.horizontal,13).padding(.vertical,4)
        .background(appearance == .oled ? Color.white.opacity(0.065) : Color.primary.opacity(0.055),in:Capsule())
        .accessibilityElement(children:.combine)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("conversation-header-title")
    }
}

private struct ConversationHeaderAvatar: View {
    let name:String
    private var initials:String { ContactDisplayInitials.make(name) }
    var body: some View {
        // The native toolbar already supplies the surrounding glass button
        // and hit target. A second stroked circle created the double capsule.
        Group {
            if initials.isEmpty { Image(systemName:"person.fill").font(.subheadline.weight(.medium)) }
            else { Text(initials).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75) }
        }
        .foregroundStyle(Color.primary)
        .frame(width:24,height:24)
    }
}

private struct NativeForwardRoute {
    let source: NativeForwardSource
    let recipientID: Int
}

struct MaxConversation: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let chat: RemoteChat
    var initialForward: NativeForwardSource? = nil
    @State private var forwardSheet: NativeForwardSource?
    @State private var queuedForwardRoute: NativeForwardRoute?
    @State private var forwardRoute: NativeForwardRoute?
    @State private var pendingForward: NativeForwardSource?
    @State private var loadedInitialForward = false
    @State private var forwardPreview = false
    @State private var chooseRecipientAfterPreview = false
    @State private var forwardToast: String?
    @State private var forwardFailure: String?
    @State private var text = ""
    @State private var search = ""
    @State private var formatted = false
    @State private var quiet = false
    @State private var planning = false
    @State private var delayedList = false
    @State private var when = Date().addingTimeInterval(3600)
    @State private var draftKey = ""
    @State private var sending = false
    @State private var sendUnconfirmed = false
    @StateObject private var recording = ComposerRecordingModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var reply: RemoteMessage?
    @State private var results: [RemoteMessage]?
    @State private var searching = false
    @State private var searchError = false
    @State private var queryID = UUID()
    @State private var confirm = false
    @AppStorage("confirmFirst") private var protect = true
    @AppStorage("showGreeting") private var greeting = false
    private var rows: [RemoteMessage] { session.messages[chat.id] ?? [] }
    private var bubbleWidth: CGFloat { horizontalSizeClass == .regular ? 390 : 288 }
    private var filtered: [RemoteMessage] { results ?? rows.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        conversationContent
            .sheet(isPresented: Binding(get:{ forwardSheet != nil },set:{ if !$0 { forwardSheet = nil } }),
                   onDismiss: applyForwardRoute) {
                if let source = forwardSheet { forwardSelection(source).proMaxPresentation() }
            }
            .fullScreenCover(isPresented:$forwardPreview,onDismiss:{
                if chooseRecipientAfterPreview {
                    chooseRecipientAfterPreview = false
                    forwardSheet = pendingForward
                }
            }) {
                if let source = pendingForward {
                    NativeForwardPreview(source:source,changeRecipient:{ chooseRecipientAfterPreview = true },
                                         cancel:{ pendingForward = nil })
                }
            }
            .navigationDestination(isPresented: Binding(get:{ forwardRoute != nil },
                set:{ if !$0 { forwardRoute = nil } })) { forwardDestinationView() }
            .overlay(alignment:.top) { forwardToastView }
            .task(id:forwardToast) {
                guard let shown = forwardToast else { return }
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                if forwardToast == shown { forwardToast = nil }
            }
            .alert("Пересылка",isPresented:Binding(get:{ forwardFailure != nil },set:{ if !$0 { forwardFailure = nil } })) {
                Button("Закрыть") { forwardFailure = nil }
            } message: { Text(forwardFailure ?? "") }
            .onAppear {
                if !loadedInitialForward {
                    loadedInitialForward = true
                    if let source = initialForward, session.currentForwardScope == source.scope {
                        pendingForward = source
                    }
                }
            }
            .onChange(of:session.currentForwardScope) { _,scope in
                forwardToast = nil
                forwardFailure = nil
                chooseRecipientAfterPreview = false
                if let source = pendingForward, source.scope != scope { pendingForward = nil; forwardPreview = false }
                if let source = forwardSheet, source.scope != scope { forwardSheet = nil }
                if let route = queuedForwardRoute, route.source.scope != scope { queuedForwardRoute = nil }
                if let route = forwardRoute, route.source.scope != scope { forwardRoute = nil }
            }
    }

    private var conversationContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:appearance == .oled ? 3 : 7) {
                    if searching { ProgressView() }
                    else if searchError { Text("Поиск MAX недоступен. Показаны загруженные сообщения.").font(.caption) }
                    else if let results { Text("Результаты MAX · \(results.count) (до 50)").font(.caption) }
                    else if session.loading.contains(chat.id) { ProgressView() }
                    else if !session.exhausted.contains(chat.id) {
                        Button("Загрузить ещё") { Task { await session.history(chat.id,older:true) } }
                    }
                    let visible = filtered
                    let group = appearance == .oled && search.isEmpty && results == nil
                    ForEach(Array(visible.enumerated()),id:\.element.id) { row in
                        let index = row.offset
                        let item = row.element
                        let previous = group && index > 0 && OutlineBubbleGrouping.canJoin(visible[index-1],item)
                        let next = group && index+1 < visible.count && OutlineBubbleGrouping.canJoin(item,visible[index+1])
                        ConversationBubble(item:item,chat:chat.id,reply:$reply,
                                           joinsPrevious:previous,joinsNext:next,directPeer:chat.peer,
                                           maxBubbleWidth:bubbleWidth,onForward:beginForward).id(item.id)
                    }
                }.padding(.horizontal,10).padding(.vertical,5)
            }
            .accessibilityIdentifier("conversation-scroll")
            .proMaxCanvas().defaultScrollAnchor(.bottom)
            .overlay {
                if greeting && rows.isEmpty && session.exhausted.contains(chat.id) && text.isEmpty {
                    Button("👋") { text = "👋" }.font(.system(size:72))
                }
            }
            .onChange(of:rows.last?.id) { _, last in if let last, search.isEmpty { proxy.scrollTo(last,anchor:.bottom) } }
        }
        .safeAreaInset(edge:.bottom) {
            VStack(spacing:4) {
                if let source = pendingForward {
                    NativeForwardComposerStrip(source:source,showPreview:{ forwardPreview = true },
                                               cancel:{ if !sending { pendingForward = nil } })
                        .padding(.horizontal,12)
                        .disabled(sending)
                    if !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                        Text("Черновик сохранится отдельно.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if pendingForward == nil {
                    if let reply {
                    HStack(spacing:8) {
                        Capsule().fill(Color.accentColor).frame(width:2,height:34)
                        VStack(alignment:.leading,spacing:2) {
                            if reply.sender == session.account { Text("Вы").font(.caption.bold()).foregroundStyle(Color.accentColor) }
                            else if let author = session.names[reply.sender] { Text(author).font(.caption.bold()).foregroundStyle(Color.accentColor) }
                            Text(reply.text).font(.subheadline).lineLimit(1)
                        }
                        Spacer(minLength:4)
                        Button { self.reply = nil } label: {
                            Image(systemName:"xmark").frame(width:44,height:44)
                        }.disabled(sending).accessibilityLabel("Отменить ответ")
                    }.padding(.horizontal,12).padding(.vertical,3).padding(.horizontal,12)
                }
                if let url = MessageFormat.link(text) { LinkCard(url:url).id(url).padding(.horizontal,12) }
                if formatted {
                    let content = MessageFormat(text,enabled:true)
                    Text(MessageFormat.render(content.text,content.spans)).lineLimit(3).padding(.horizontal)
                }
                if quiet { Label("Без звука",systemImage:"bell.slash").font(.caption) }
                if planning {
                    DatePicker("Отправить",selection:$when,in:Date()...,displayedComponents:[.date,.hourAndMinute]).padding(.horizontal)
                }
                recordingPanel
                if sendUnconfirmed {
                    Label("MAX не подтвердил отправку. Проверьте историю.",systemImage:"exclamationmark.circle")
                        .font(.caption2).foregroundStyle(.orange).padding(.horizontal,12)
                }
                }
                composer
            }.accessibilityIdentifier("conversation-composer").proMaxCanvas()
        }
        .onChange(of:search) { _,_ in
            queryID = UUID()
            searching = false
            results = nil
            searchError = false
        }
        .onSubmit(of:.search) { searchServer() }
        .navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
        // The default navigation toolbar centers principal content; the
        // editor role previously shifted the capsule to the leading edge.
        // Keep the system back button and interactive pop gesture.
        .toolbar {
            ToolbarItem(placement:.principal) {
                ConversationHeaderTitle(name:chat.title)
            }
            ToolbarItem(placement:.topBarTrailing) {
                if let peer = chat.peer {
                    let name = session.names[peer] ?? chat.title
                    NavigationLink { MaxContactProfile(id:peer,knownName:name,showChat:false) } label: {
                        ConversationHeaderAvatar(name:name)
                    }
                    .accessibilityLabel(Text("Профиль пользователя " + name))
                    .accessibilityIdentifier("conversation-contact-profile")
                } else {
                    ConversationHeaderAvatar(name:chat.title).accessibilityHidden(true)
                }
            }
        }
        .searchable(text:$search,prompt:"Поиск по чату · Enter для MAX")
        .toolbar(.hidden,for:.tabBar).proMaxBars()
        .sheet(isPresented:$delayedList) { DelayedList(chat:chat.id).proMaxPresentation() }
        .onAppear {
            let key = "draft.\(session.account).\(chat.id)"
            if draftKey != key {
                draftKey = key
                text = (try? SessionKey.get(key)) ?? ""
            }
        }
        .onChange(of:text) { _,value in
            if !sending { sendUnconfirmed = false }
            if !draftKey.isEmpty { try? SessionKey.set(value.isEmpty ? nil : value,draftKey) }
            if !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { recording.cancel() }
        }
        .onDisappear { recording.cancel() }
        .onChange(of:scenePhase) { _, phase in if phase != .active { recording.cancel() } }
        .onChange(of:session.account) { _,_ in recording.cancel() }
        .onChange(of:session.stage) { _, stage in if stage != .ready { recording.cancel() } }
        .onChange(of:session.callInbox.current?.id) { _, id in if id != nil { recording.cancel() } }
        .task { await session.history(chat.id) }
        .alert("Отправить в «\(chat.title)»?",isPresented:$confirm) {
            Button("Отправить") { submit() }
            Button("Отмена",role:.cancel) {}
        } message: {
            Text((sendUnconfirmed ? "Предыдущая отправка не подтверждена. Проверьте историю перед повтором.\n\n" : "") +
                 (planning ? when.formatted() + " · " : "") + String(text.prefix(160)))
        }
    }

    private func searchServer() {
        let term = search.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, !searching else { return }
        let current = UUID()
        queryID = current
        searching = true
        searchError = false
        Task {
            let hits = try? await session.searchMessages(term,in:chat.id)
            guard queryID == current else { return }
            results = hits
            searching = false
            searchError = hits == nil
        }
    }

    private var options: some View {
        Menu {
            Button("Вложения пока недоступны",systemImage:"paperclip") {}.disabled(true)
            Toggle("Без звука",isOn:$quiet)
            Toggle("Отправить позже",isOn:$planning)
            Button("Отложенные сообщения",systemImage:"clock") { delayedList = true }
            Menu("Формат текста",systemImage:"textformat") {
                Toggle("Разметка",isOn:$formatted)
                ForEach(TextMark.allCases,id:\.self) { mark in
                    Button(mark.title + "  " + mark.marker) {
                        formatted = true
                        text = mark.marker + text + mark.marker
                    }.disabled(text.isEmpty)
                }
            }
        } label: { composerIcon("paperclip", filled:false) }
        .disabled(sending || recording.busy || pendingForward != nil).accessibilityLabel("Вложения и параметры сообщения")
    }

    private var composerFill: Color {
        appearance == .oled ? ProMaxOLEDPalette.elevated : Color(uiColor:.secondarySystemBackground)
    }
    private var composerBorder: Color {
        appearance == .oled ? ProMaxOLEDPalette.controlOutline : Color.secondary.opacity(0.35)
    }
    private func composerIcon(_ symbol:String, filled:Bool) -> some View {
        Image(systemName:symbol).font(.system(size:20,weight:.medium))
            .foregroundStyle(filled ? Color.white : Color.primary)
            .frame(width:44,height:44)
            .background(filled ? Color.accentColor : composerFill,in:Circle())
            .overlay(Circle().strokeBorder(composerBorder,lineWidth:filled ? 0 : 1))
            .contentShape(Circle())
    }
    private var composer: some View {
        let hasText = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        return HStack(alignment:.bottom,spacing:8) {
            options
            HStack(alignment:.bottom,spacing:4) {
                TextField("Сообщение",text:$text,axis:.vertical)
                    .accessibilityIdentifier("composer-input")
                    .lineLimit(1...6).padding(.leading,14).padding(.vertical,10)
                    .disabled(sending || recording.busy || pendingForward != nil)
                Menu {
                    ForEach(["😀","😂","❤️","👍","🔥","😢","🎉","👋"],id:\.self) { emoji in
                        Button(emoji) { text += emoji }
                    }
                } label: {
                    Image(systemName:"face.smiling").font(.system(size:21))
                        .foregroundStyle(.secondary).frame(width:44,height:44)
                }.disabled(sending || recording.busy || pendingForward != nil).accessibilityLabel("Добавить эмодзи")
            }.frame(minHeight:44).background(composerFill,in:RoundedRectangle(cornerRadius:23))
                .overlay(RoundedRectangle(cornerRadius:23).strokeBorder(composerBorder,lineWidth:1))
            if hasText || pendingForward != nil {
                Button {
                    if pendingForward != nil { submitForward() }
                    else if sendUnconfirmed || planning || (protect && rows.isEmpty) { confirm = true }
                    else { submit() }
                } label: {
                    if pendingForward != nil {
                        composerIcon(sending ? "clock" : "arrow.up",filled:!sending)
                    } else {
                        composerIcon(sending || planning ? "clock" : sendUnconfirmed ? "exclamationmark" : "arrow.up",
                                     filled:!sending && !sendUnconfirmed)
                    }
                }
                .disabled(sending || recording.busy)
                .accessibilityLabel(sending ? "Отправляется" : pendingForward != nil ? "Переслать в MAX" : sendUnconfirmed ? "Отправка не подтверждена" : "Отправить в MAX")
                .accessibilityIdentifier("composer-send")
            } else {
                ComposerModeControl(
                    mode:recording.mode, enabled:!sending,
                    content:composerIcon(recording.mode == .voice ? "mic" : "video",filled:false),
                    toggle:{ recording.toggleMode() },
                    begin:{ locked in
                        let owner = session.account
                        recording.begin(locked:locked) {
                            owner > 0 && session.account == owner && session.stage == .ready
                                && session.callInbox.current == nil && !ScreenshotFixture.active
                        }
                    },
                    drag:{ x,y in recording.drag(x:x,y:y) },
                    release:{ recording.release() },
                    cancel:{ recording.cancel() })
            }
        }.buttonStyle(.plain).padding(.horizontal,12).padding(.vertical,6)
    }
    @ViewBuilder private var recordingPanel: some View {
        if let message = recording.hint {
            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Закрыть") { recording.clearHint() }.font(.caption)
            }.padding(.horizontal,12)
        }
        if recording.phase == .requesting || recording.phase == .finishing {
            ProgressView().frame(maxWidth:.infinity).padding(5)
        } else if recording.phase == .held || recording.phase == .locked {
            if let camera = recording.camera {
                NativeCircleCaptureView(session:camera.session,elapsed:recording.elapsed,
                    locked:recording.phase == .locked,torchAvailable:recording.torchAvailable,
                    onFlip:{ recording.flip() },onTorch:{ recording.torch() },
                    onCancel:{ recording.cancel() },onStop:{ recording.finish() })
            } else {
                VStack(spacing:4) {
                    NativeVoiceMessageCard(duration:recording.elapsed,waveform:recording.waveform,
                        progress:0,playing:false,onPlayPause:nil,onTranscript:nil)
                    Text(recording.phase == .locked ? "Запись закреплена" : "Влево — отменить • вверх — закрепить")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack { Button("Отмена") { recording.cancel() }; Button("Стоп") { recording.finish() } }
                }
            }
        } else if recording.phase == .review {
            VStack(spacing:5) {
                if recording.mode == .video {
                    NativeRoundVideoCard(player:recording.player,duration:recording.elapsed,
                        playing:recording.playing,muted:recording.muted,progress:recording.progress,
                        onPlayPause:{ recording.togglePlayback() },onMute:{ recording.toggleMute() })
                } else {
                    NativeVoiceMessageCard(duration:recording.elapsed,waveform:recording.waveform,
                        progress:recording.progress,playing:recording.playing,
                        onPlayPause:{ recording.togglePlayback() },onTranscript:nil)
                }
                Text("Локальный предпросмотр. Отправка медиа пока недоступна.").font(.caption)
                    .foregroundStyle(.secondary)
                Button("Удалить запись",role:.destructive) { recording.cancel() }
            }
        }
    }

    private func beginForward(_ item: RemoteMessage) {
        guard !sending, !recording.busy else {
            forwardFailure = "Сначала завершите текущую отправку или запись."
            return
        }
        guard let source = session.forwardSource(item,in:chat.id) else {
            forwardFailure = "MAX не подтвердил обычный тип сообщения или текущий чат недоступен."
            return
        }
        forwardSheet = source
    }

    private func forwardSelection(_ source: NativeForwardSource) -> some View {
        NativeForwardSheet(source:source,recipients:session.forwardRecipients(),
            selectSingle:{ recipient in
                queuedForwardRoute = NativeForwardRoute(source:source,recipientID:recipient.id)
            },
            sendMany:{ recipients in
                await session.sendForward(source,destinations:recipients.map(\.id),confirmed:true)
            },
            completed:{ result in
                guard session.currentForwardScope == source.scope else { return }
                // Do not leave a second send button armed after any multi-chat
                // dispatch, particularly if one destination is uncertain.
                if pendingForward == source { pendingForward = nil }
                if result.allConfirmed {
                    forwardToast = "Переслано в \(result.confirmedDestinations.count) чатов"
                }
            })
    }

    private func applyForwardRoute() {
        guard let route = queuedForwardRoute else { return }
        queuedForwardRoute = nil
        guard session.currentForwardScope == route.source.scope,
              session.chats[route.recipientID] != nil else {
            forwardFailure = "Сессия или чат изменились. Выберите получателя заново."
            return
        }
        if route.recipientID == chat.id {
            pendingForward = route.source
        } else {
            pendingForward = nil
            forwardRoute = route
        }
    }

    private func forwardDestinationView() -> AnyView {
        guard let route = forwardRoute, session.currentForwardScope == route.source.scope,
              let target = session.chats[route.recipientID] else {
            return AnyView(ContentUnavailableView("Чат недоступен",systemImage:"bubble.left"))
        }
        return AnyView(MaxConversation(chat:target,initialForward:route.source))
    }

    @ViewBuilder private var forwardToastView: some View {
        if let message = forwardToast {
            Label(message,systemImage:"checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal,14).padding(.vertical,10)
                .background(.regularMaterial,in:Capsule())
                .padding(.top,10)
                .accessibilityLabel(Text(message))
                .allowsHitTesting(false)
        }
    }

    private func submitForward() {
        guard !sending, let source = pendingForward,
              session.currentForwardScope == source.scope else { return }
        sending = true
        Task { @MainActor in
            let result = await session.sendForward(source,destinations:[chat.id],confirmed:true)
            sending = false
            // A forward has its own server operation. Do not send, erase or
            // alter the recipient's pre-existing draft or reply.
            pendingForward = nil
            guard session.currentForwardScope == source.scope else { return }
            if result.allConfirmed {
                forwardToast = "Переслано"
            } else if result.units.contains(where:{ $0.status == .uncertain }) {
                forwardFailure = "MAX не подтвердил доставку. Проверьте историю чата. Повтор автоматически не выполняется."
            } else if let failure = result.units.first(where:{ !$0.confirmed }) {
                switch failure.status {
                case .notSent(let problem): forwardFailure = problem.explanation
                case .rejected: forwardFailure = "MAX отклонил пересылку."
                case .uncertain: forwardFailure = "Доставка не подтверждена."
                case .confirmed: break
                }
            }
        }
    }

    private func submit() {
        guard !sending else { return }
        sending = true
        sendUnconfirmed = false
        Task {
            let scheduled = planning
            if await session.send(text,to:chat.id,reply:reply,formatted:formatted,at:scheduled ? when : nil,notify:!quiet) {
                try? SessionKey.set(nil,draftKey)
                text = ""; reply = nil; search = ""; formatted = false; quiet = false; planning = false
                if scheduled && session.issue == nil { delayedList = true }
            } else {
                // There is no optimistic pending row in the native wire model.
                // Keep the actual composer text on failure and never fake ACK.
                sendUnconfirmed = true
            }
            sending = false
        }
    }
}

struct MaxCall: Identifiable {
    let id: String
    let time: Int
    let peer: Int
    let outgoing: Bool
    let missed: Bool

    init?(_ raw: Fields, own: Int) {
        guard let msg = raw["message"] as? Fields, let key = msg["id"], let date = msg["time"] as? Int,
              let sender = msg["sender"] as? Int, let items = msg["attaches"] as? [Fields],
              let call = items.first(where: { $0["_type"] as? String == "CALL" }) else { return nil }
        id = String(describing:key)
        time = date
        outgoing = sender == own
        peer = sender == own ? (call["contactIds"] as? [Int])?.first ?? 0 : sender
        missed = (call["duration"] as? Int ?? 0) == 0 || ["REJECTED","MISSED","CANCELED"].contains(call["hangupType"] as? String ?? "")
    }
}

struct MaxDirectory: View {
    @EnvironmentObject var session: MaxSession
    @State private var query = ""
    @State private var local = false
    @State private var lookupContact: ContactLookupID?
    private var matches: [Int] {
        let searchedID = MaxContactMetadata.parseID(query)
        return session.names.keys.filter { id in
            id != session.account && (query.isEmpty || session.names[id]?.localizedCaseInsensitiveContains(query) == true || id == searchedID)
        }.sorted { (session.names[$0] ?? "").localizedCaseInsensitiveCompare(session.names[$1] ?? "") == .orderedAscending }
    }
    var body: some View {
        NavigationStack {
            List {
                Button { local = true } label: { Label("Контакты на устройстве",systemImage:"iphone") }
                if session.stage == .ready {
                    Section(ScreenshotFixture.active ? "MAX · тестовая сцена" : "MAX") {
                        if let id = MaxContactMetadata.parseID(query) {
                            Button("Найти пользователя MAX по ID \(id)") { lookupContact = ContactLookupID(id:id) }
                        }
                        ForEach(matches,id:\.self) { id in
                            let label = session.names[id] ?? String(id)
                            NavigationLink { MaxContactProfile(id:id,knownName:label) } label: {
                                HStack(spacing:10) {
                                    ContactInitialAvatar(name:label,size:38)
                                    Text(label).font(.subheadline.weight(.medium))
                                }
                            }.proMaxRow()
                        }
                    }
                } else { Text("Для загрузки контактов войдите в MAX в разделе «Чаты».") }
            }.proMaxList().proMaxBars(tabBar:true).navigationTitle("Контакты").navigationBarTitleDisplayMode(.inline).searchable(text:$query,prompt:"Имя или ID")
            .onSubmit(of:.search) {
                if session.stage == .ready, let id = MaxContactMetadata.parseID(query) { lookupContact = ContactLookupID(id:id) }
            }
        }.sheet(isPresented:$local) { PeopleView().proMaxPresentation() }
         .sheet(item:$lookupContact) { MaxContactLookupSheet(id:$0.id).proMaxPresentation() }
    }
}

struct MaxCallLog: View {
    @EnvironmentObject var session: MaxSession
    @State private var local = false
    var body: some View {
        NavigationStack {
            List {
                Button { local = true } label: { Label("Обычные звонки с iPhone",systemImage:"phone") }
                ConferenceLink()
                Section(ScreenshotFixture.active ? "История MAX · тестовая сцена" : "История MAX") {
                    if session.stage != .ready { Text("Войдите в MAX в разделе «Чаты».") }
                    else if session.loadingCalls { ProgressView() }
                    else if session.callsIssue { Button("Повторить загрузку") { Task { await session.loadCalls() } } }
                    else if session.calls.isEmpty { Text("Нет звонков") }
                    else {
                        ForEach(session.calls) { call in
                            HStack {
                                Image(systemName:call.outgoing ? "phone.arrow.up.right" : "phone.arrow.down.left")
                                VStack(alignment:.leading) {
                                    Text(session.names[call.peer] ?? (call.peer == 0 ? "Групповой звонок" : "MAX \(call.peer)"))
                                    Text(call.missed ? (call.outgoing ? "Отменённый" : "Пропущенный") : (call.outgoing ? "Исходящий" : "Входящий")).font(.caption)
                                }.foregroundStyle(call.missed ? Color.red : Color.primary)
                                Spacer()
                                Text(Date(timeIntervalSince1970:Double(call.time)/1000),style:.relative).font(.caption)
                            }
                        }
                    }
                }
            }.proMaxList().proMaxBars(tabBar:true).navigationTitle("Звонки").navigationBarTitleDisplayMode(.inline)
            .task(id:session.stage) { await session.loadCalls() }
            .refreshable { await session.loadCalls() }
        }.sheet(isPresented:$local) { CallsView().proMaxPresentation() }
    }
}
