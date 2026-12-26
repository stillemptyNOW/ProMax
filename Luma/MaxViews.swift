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

private enum ConversationControlPalette {
    // OLED remains pure black; controls have their own readable graphite
    // surface instead of disappearing into the conversation background.
    static let fill = Color(red:0.15,green:0.15,blue:0.16)
    static let border = Color(red:0.27,green:0.27,blue:0.29)
    static let secondaryIcon = Color(white:0.72)
    static let glassStroke = LinearGradient(
        colors:[Color.white.opacity(0.28),Color.white.opacity(0.10)],
        startPoint:.topLeading,endPoint:.bottomTrailing)
}

private struct ConversationHeaderTitle: View {
    @Environment(\.proMaxAppearance) private var appearance
    let name: String
    var body: some View {
        VStack(spacing:1) {
            Text(name).font(.headline.weight(.semibold))
                .foregroundStyle(appearance == .oled ? Color.white : Color.primary)
                .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8)
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotFixture.active {
                Text("Тестовая сцена").font(.caption2)
                    .foregroundStyle(appearance == .oled ? Color(white:0.70) : Color.secondary)
            }
            #endif
        }
        .padding(.horizontal,12).padding(.vertical,3)
        .frame(minWidth:128,idealWidth:200,maxWidth:216,minHeight:42)
        .background {
            if appearance == .oled {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(ConversationControlPalette.fill.opacity(0.48))
                }
            } else {
                Capsule().fill(Color.primary.opacity(0.055))
            }
        }
        .overlay {
            if appearance == .oled {
                Capsule().strokeBorder(ConversationControlPalette.glassStroke,lineWidth:0.7).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children:.combine)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("conversation-header-title")
    }
}

// Measure the actual rendered disk and its centered, invisible label
// target in the same layout coordinate space. Native toolbar padding is
// independent and can legitimately make the outer NavigationLink wider.
private struct ConversationAvatarMeasurement: Equatable {
    var disk:CGRect = .zero
    var target:CGRect = .zero

    var previewValue:String {
        guard !disk.isEmpty,!target.isEmpty else { return "avatar-layout-pending" }
        let values = [disk.width,disk.height,target.width,target.height,
                      disk.midX-target.midX,disk.midY-target.midY]
        guard values.allSatisfy({ $0.isFinite && abs($0) < 1000 }) else { return "avatar-layout-pending" }
        return "avatar-disk:" + values.map { String(Int(($0*10).rounded())) }.joined(separator:":")
    }
}

private struct ConversationAvatarMeasurementKey: PreferenceKey {
    static var defaultValue = ConversationAvatarMeasurement()
    static func reduce(value:inout ConversationAvatarMeasurement,nextValue:()->ConversationAvatarMeasurement) {
        let next = nextValue()
        if !next.disk.isEmpty { value.disk = next.disk }
        if !next.target.isEmpty { value.target = next.target }
    }
}

private struct ConversationHeaderAvatar: View {
    @Environment(\.proMaxAppearance) private var appearance
    let name:String
    var reportMeasurement:((ConversationAvatarMeasurement)->Void)? = nil
    private var initials:String { ContactDisplayInitials.make(name) }
    var body: some View {
        Group {
            if initials.isEmpty { Image(systemName:"person.fill").font(.subheadline.weight(.medium)) }
            else { Text(initials).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75) }
        }
        .foregroundStyle(appearance == .oled ? Color.white : Color.primary)
        .frame(width:appearance == .oled ? 40 : 24,height:appearance == .oled ? 40 : 24)
        .background {
            if appearance == .oled {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().fill(ConversationControlPalette.fill.opacity(0.48))
                }
            }
        }
        .overlay {
            if appearance == .oled { Circle().strokeBorder(ConversationControlPalette.glassStroke,lineWidth:0.7).allowsHitTesting(false) }
        }
        .background {
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotFixture.active {
                GeometryReader { geometry in
                    Color.clear.preference(key:ConversationAvatarMeasurementKey.self,
                                           value:ConversationAvatarMeasurement(disk:geometry.frame(in:.global)))
                }
            }
            #endif
        }
        // The extra 4pt is invisible, not a second capsule. The actual
        // OLED contact disk has a centered 44pt touch target; other themes
        // get the same accessible target around their smaller icon.
        .frame(width:44,height:44)
        .contentShape(Rectangle())
        .background {
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotFixture.active {
                GeometryReader { geometry in
                    Color.clear.preference(key:ConversationAvatarMeasurementKey.self,
                                           value:ConversationAvatarMeasurement(target:geometry.frame(in:.global)))
                }
            }
            #endif
        }
        .onPreferenceChange(ConversationAvatarMeasurementKey.self) { value in
            if ScreenshotFixture.active { reportMeasurement?(value) }
        }
    }
}

// Use an actual custom-hosted button, not UIKit's automatic 36pt bar-button
// conversion of a standalone NavigationLink. The 40pt disk stays unchanged;
// the rectangular 44pt label is the interactive surface in every appearance.
private struct ConversationProfileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width:44,height:44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.76 : 1)
    }
}

// The same account can reconnect through a new authenticated generation.
// A queued tap/destination must keep its original room and verified peer,
// never re-bind to a different generation or another chat's participant.
struct ConversationProfileDestination: Hashable {
    let room: NativeDraftSendLedger.Room
    let peer: Int

    static func authorized(visibleChat:RemoteChat, viewRoom:NativeDraftSendLedger.Room?,
                           currentRoom:NativeDraftSendLedger.Room?, currentChat:RemoteChat?,
                           owner:Int, ready:Bool) -> Self? {
        guard ready, owner > 0, let room = viewRoom,
              room.account == owner, room.chat == visibleChat.id, currentRoom == room,
              let peer = visibleChat.peer, peer > 0, peer != owner,
              let currentChat, currentChat.id == room.chat, currentChat.peer == peer,
              currentChat.knownMetadata.contains(.peer) else { return nil }
        return .init(room:room,peer:peer)
    }
}

// A neutral outlined sticker/emoji chooser glyph; the menu still contains
// only the actual supported emoji actions, not a fictional sticker service.
private struct ComposerEmojiGlyph: Shape {
    func path(in rect:CGRect) -> Path {
        let w=rect.width, h=rect.height
        var p=Path()
        p.move(to:CGPoint(x:w*0.50,y:h*0.07))
        p.addCurve(to:CGPoint(x:w*0.92,y:h*0.48),control1:CGPoint(x:w*0.78,y:h*0.07),control2:CGPoint(x:w*0.92,y:h*0.25))
        p.addQuadCurve(to:CGPoint(x:w*0.80,y:h*0.76),control:CGPoint(x:w*0.92,y:h*0.66))
        p.addLine(to:CGPoint(x:w*0.55,y:h*0.91))
        p.addQuadCurve(to:CGPoint(x:w*0.08,y:h*0.50),control:CGPoint(x:w*0.08,y:h*0.94))
        p.addQuadCurve(to:CGPoint(x:w*0.50,y:h*0.07),control:CGPoint(x:w*0.08,y:h*0.07))
        p.closeSubpath()
        p.move(to:CGPoint(x:w*0.55,y:h*0.91))
        p.addQuadCurve(to:CGPoint(x:w*0.80,y:h*0.76),control:CGPoint(x:w*0.49,y:h*0.65))
        return p
    }
}

struct MaxConversation: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let chat: RemoteChat
    @State private var previewAvatarMeasurement = ConversationAvatarMeasurement()
    @State private var profileDestination: ConversationProfileDestination?
    @State private var search = ""
    @State private var delayedList = false
    @State private var draftRoom: NativeDraftSendLedger.Room?
    @State private var retryConfirmation: NativeDraftSendLedger.Attempt?
    @State private var releasingWarning = false
    @State private var visible = false

    private var authorizedProfileDestination: ConversationProfileDestination? {
        // The ledger's room is invalidated on socket close before the stage
        // changes, and recreated only after this generation's authenticated
        // sync. Do not rely on a .ready stage or a captured chat alone.
        ConversationProfileDestination.authorized(
            visibleChat:chat,viewRoom:draftRoom,currentRoom:session.draftLedger.room(chat:chat.id),
            currentChat:session.chats[chat.id],owner:session.account,ready:session.stage == .ready)
    }

    private var draftStatus: NativeDraftSendLedger.Status? {
        draftRoom.flatMap { session.draftLedger.status(in:$0) }
    }
    private var canCompose: Bool { draftStatus != nil && session.stage == .ready }
    private var sending: Bool { draftStatus == .sending }
    private var sendUnconfirmed: Bool { draftStatus == .unconfirmed }
    private var text: String {
        get { draftRoom.flatMap { session.draftLedger.text(in:$0) } ?? "" }
        nonmutating set { if let draftRoom { session.editDraft(newValue,in:draftRoom) } }
    }
    private var textBinding: Binding<String> { Binding(get:{ text },set:{ text = $0 }) }
    private var replyBinding: Binding<RemoteMessage?> { Binding(get:{ reply },set:{ reply = $0 }) }
    private var draftSettings: MaxSession.DraftOptions? { draftRoom.flatMap { session.options(in:$0) } }
    private func setOption<T>(_ key: WritableKeyPath<MaxSession.DraftOptions,T>, _ value: T) {
        if let draftRoom { session.updateDraftOptions(in:draftRoom) { $0[keyPath:key] = value } }
    }
    private func optionBinding<T>(_ key: WritableKeyPath<MaxSession.DraftOptions,T>, fallback: T) -> Binding<T> {
        Binding(get:{ draftSettings?[keyPath:key] ?? fallback },set:{ setOption(key,$0) })
    }
    private var formatted: Bool {
        get { draftSettings?.formatted ?? false }
        nonmutating set { setOption(\.formatted,newValue) }
    }
    private var quiet: Bool { draftSettings?.quiet ?? false }
    private var planning: Bool { draftSettings?.planning ?? false }
    private var when: Date { draftSettings?.when ?? Date() }
    private var reply: RemoteMessage? {
        get { draftSettings?.reply }
        nonmutating set { setOption(\.reply,newValue) }
    }
    @StateObject private var recording = ComposerRecordingModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var results: [RemoteMessage]?
    @State private var resultsScope: NativeRemoteDeletionLedger.Scope?
    @State private var searching = false
    @State private var searchError = false
    @State private var queryID = UUID()
    @State private var confirm = false
    @AppStorage("confirmFirst") private var protect = true
    @AppStorage("showGreeting") private var greeting = false
    private var rows: [RemoteMessage] { session.messages[chat.id] ?? [] }
    private var bubbleWidth: CGFloat { horizontalSizeClass == .regular ? 390 : 288 }
    private var filtered: [RemoteMessage] {
        if let results, let resultsScope { return session.visibleRemoteMessages(results,in:resultsScope) }
        return session.visibleRemoteMessages(rows,in:chat.id).filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:appearance == .oled ? 3 : 7) {
                    if searching { ProgressView() }
                    else if searchError { Text("Поиск MAX недоступен. Показаны загруженные сообщения.").font(.caption) }
                    else if results != nil { Text("Результаты MAX · \(filtered.count) (до 50)").font(.caption) }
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
                        ConversationBubble(item:item,chat:chat.id,reply:replyBinding,
                                           joinsPrevious:previous,joinsNext:next,directPeer:chat.peer,
                                           maxBubbleWidth:bubbleWidth).id(item.id)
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
                        }.disabled(!canCompose).accessibilityLabel("Отменить ответ")
                    }.padding(.horizontal,12).padding(.vertical,3).padding(.horizontal,12)
                }
                if let url = MessageFormat.link(text) { LinkCard(url:url).id(url).padding(.horizontal,12) }
                if formatted {
                    let content = MessageFormat(text,enabled:true)
                    Text(MessageFormat.render(content.text,content.spans)).lineLimit(3).padding(.horizontal)
                }
                if quiet { Label("Без звука",systemImage:"bell.slash").font(.caption) }
                if planning {
                    DatePicker("Отправить",selection:optionBinding(\.when,fallback:when),in:Date()...,displayedComponents:[.date,.hourAndMinute]).padding(.horizontal)
                }
                recordingPanel
                if sendUnconfirmed {
                    VStack(spacing:4) {
                        Label("MAX не подтвердил отправку. Проверьте историю.",systemImage:"exclamationmark.circle")
                            .font(.caption2).foregroundStyle(.orange)
                        Button("Проверил историю") {
                            retryConfirmation = draftRoom.flatMap { session.draftLedger.unresolved($0) }
                            releasingWarning = true
                            confirm = retryConfirmation != nil
                        }.font(.caption)
                    }.padding(.horizontal,12)
                }
                composer
            // The layout container must not displace its interactive child IDs.
            }.proMaxCanvas()
        }
        .onChange(of:search) { _,_ in
            queryID = UUID()
            searching = false
            results = nil
            resultsScope = nil
            searchError = false
        }
        .onChange(of:session.remoteDeletionRevision) { _,_ in
            if let resultsScope, let results { self.results = session.visibleRemoteMessages(results,in:resultsScope) }
        }
        .onSubmit(of:.search) { searchServer() }
        .navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
        // The default navigation toolbar centers principal content; the
        // editor role previously shifted the capsule to the leading edge.
        // Keep the system back button and interactive pop gesture.
        .toolbar {
            if #available(iOS 26.0,*),appearance == .oled {
                ToolbarItem(placement:.principal) {
                    ConversationHeaderTitle(name:chat.title)
                }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement:.topBarTrailing) {
                    conversationProfileControl
                }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement:.principal) {
                    ConversationHeaderTitle(name:chat.title)
                }
                ToolbarItem(placement:.topBarTrailing) {
                    conversationProfileControl
                }
            }
        }
        .searchable(text:$search,prompt:"Поиск по чату · Enter для MAX")
        .navigationDestination(item:$profileDestination) { route in
            if authorizedProfileDestination == route, let currentChat = session.chats[route.room.chat] {
                MaxContactProfile(id:route.peer,knownName:session.names[route.peer] ?? currentChat.title,showChat:false)
            }
        }
        .toolbar(.hidden,for:.tabBar)
        // The scroll surface can underlap the real material header. Do not
        // paint an opaque OLED navigation-bar slab behind its three controls.
        .toolbarBackground(appearance == .oled ? .hidden : .automatic,for:.navigationBar)
        .sheet(isPresented:$delayedList) { DelayedList(chat:chat.id).proMaxPresentation() }
        .onAppear { visible = true; refreshDraft() }
        .onChange(of:text) { _,value in
            if !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { recording.cancel() }
        }
        .onDisappear { visible = false; recording.cancel() }
        .onChange(of:scenePhase) { _, phase in if phase != .active { recording.cancel() } }
        .onChange(of:session.account) { _,_ in
            profileDestination = nil
            recording.cancel()
            resetConfirmation()
        }
        .onChange(of:session.stage) { _, stage in
            if stage != .ready {
                profileDestination = nil
                recording.cancel()
                resetConfirmation()
            } else { refreshDraft() }
        }
        .onChange(of:authorizedProfileDestination) { _, current in
            if let destination = profileDestination, current != destination { profileDestination = nil }
        }
        .onChange(of:session.callInbox.current?.id) { _, id in if id != nil { recording.cancel() } }
        .task { await session.history(chat.id) }
        .alert(releasingWarning ? "Разрешить следующие отправки?" : "Отправить в «\(chat.title)»?",isPresented:$confirm) {
            Button(releasingWarning ? "Разрешить" : retryConfirmation != nil ? "Всё равно отправить" : "Отправить") {
                let attempt = retryConfirmation, release = releasingWarning
                resetConfirmation()
                if release {
                    if let attempt, let draftRoom { session.releaseUnconfirmedDraft(attempt,in:draftRoom) }
                } else { submit(retrying:attempt) }
            }
            Button("Отмена",role:.cancel) { resetConfirmation() }
        } message: {
            Text(releasingWarning
                 ? "Предыдущее сообщение могло быть доставлено. Черновик останется; повторная отправка может создать дубль."
                 : (retryConfirmation != nil ? "Предыдущее сообщение могло быть доставлено. Проверьте историю: при повторе возможен дубль.\n\n" : "") +
                   (planning ? when.formatted() + " · " : "") + String(text.prefix(160)))
        }
    }

    private func searchServer() {
        let term = search.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, !searching, let scope = session.remoteMessageScope(chat.id) else { return }
        let current = UUID()
        queryID = current
        searching = true
        searchError = false
        Task {
            let hits = try? await session.searchMessages(term,in:chat.id)
            guard queryID == current else { return }
            searching = false
            guard session.remoteMessageScope(chat.id) == scope else { results = nil; resultsScope = nil; return }
            resultsScope = scope
            results = hits.map { session.visibleRemoteMessages($0,in:scope) }
            searchError = hits == nil
        }
    }

    private struct AttachmentScope: Identifiable {
        let room: NativeDraftSendLedger.Room
        let notify: Bool
        var id: NativeDraftSendLedger.Room { room }
    }
    @State private var attachmentReview: AttachmentScope?

    private var options: some View {
        Menu {
            Button("Фото, файл или вставка", systemImage:"paperclip") {
                if let draftRoom,
                   session.attachmentReviewAllowed(account:draftRoom.account,generation:draftRoom.generation,chat:draftRoom.chat) {
                    attachmentReview = AttachmentScope(room:draftRoom, notify:!quiet)
                }
            }
            .disabled(!canCompose || sending || sendUnconfirmed || planning || reply != nil || recording.busy || session.callInbox.current != nil)
            Toggle("Без звука",isOn:optionBinding(\.quiet,fallback:false))
            Toggle("Отправить позже",isOn:optionBinding(\.planning,fallback:false))
            Button("Отложенные сообщения",systemImage:"clock") { delayedList = true }
            Menu("Формат текста",systemImage:"textformat") {
                Toggle("Разметка",isOn:optionBinding(\.formatted,fallback:false))
                ForEach(TextMark.allCases,id:\.self) { mark in
                    Button(mark.title + "  " + mark.marker) {
                        formatted = true
                        text = mark.marker + text + mark.marker
                    }.disabled(text.isEmpty)
                }
            }
        } label: { composerIcon("paperclip", filled:false) }
        .disabled(!canCompose || recording.busy).accessibilityLabel("Вложения и параметры сообщения")
        .accessibilityIdentifier("composer-attachments")
        .sheet(item: $attachmentReview) { scope in
            AttachmentReview(chat:chat, account:scope.room.account,
                             generation:scope.room.generation, notify:scope.notify)
        }
    }

    @ViewBuilder private var conversationProfileControl: some View {
        if let route = authorizedProfileDestination, let currentChat = session.chats[route.room.chat] {
            // An explicit layout host prevents automatic system styling from
            // replacing the 44pt control with a shorter bar-button item.
            ZStack {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                conversationProfileButton(route:route,name:session.names[route.peer] ?? currentChat.title)
            }
            .frame(width:44,height:44)
            .fixedSize(horizontal:true,vertical:true)
        } else if chat.peer == nil {
            ConversationHeaderAvatar(name:chat.title).accessibilityHidden(true)
        } else {
            // A stale/unconfirmed direct peer is not an actionable identity.
            ConversationHeaderAvatar(name:"").accessibilityHidden(true)
        }
    }

    @ViewBuilder private func conversationProfileButton(route:ConversationProfileDestination,name:String) -> some View {
        let button = Button {
            // A queued action from a prior layout may outlive reconnection.
            // Compare the captured route; do not make a new route on its behalf.
            guard authorizedProfileDestination == route else { return }
            profileDestination = route
        } label: {
            ConversationHeaderAvatar(name:name,reportMeasurement:{ value in
                if value != previewAvatarMeasurement { previewAvatarMeasurement = value }
            })
        }
        .buttonStyle(ConversationProfileButtonStyle())
        .controlSize(.large)
        .accessibilityLabel(Text("Профиль пользователя " + name))
        .accessibilityIdentifier("conversation-contact-profile")
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotFixture.active {
            button.accessibilityValue(Text(previewAvatarMeasurement.previewValue))
        } else { button }
        #else
        button
        #endif
    }

    private var composerFill: Color {
        appearance == .oled ? ConversationControlPalette.fill : Color(uiColor:.secondarySystemBackground)
    }
    private var composerBorder: Color {
        appearance == .oled ? ConversationControlPalette.border : Color.secondary.opacity(0.35)
    }

    private var composerPrompt: Text {
        Text("Сообщение").foregroundColor(appearance == .oled ? Color(white:0.60) : Color.secondary)
    }
    private func composerIcon(_ symbol:String, filled:Bool) -> some View {
        Image(systemName:symbol).font(.system(size:20,weight:.medium))
            .foregroundStyle(filled || appearance == .oled ? Color.white : Color.primary)
            .frame(width:44,height:44)
            .background(filled ? Color.accentColor : composerFill,in:Circle())
            .overlay(Circle().strokeBorder(composerBorder,lineWidth:filled ? 0 : 0.8))
            .contentShape(Circle())
    }
    private var composer: some View {
        let hasText = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        return HStack(alignment:.bottom,spacing:8) {
            options
            HStack(alignment:.bottom,spacing:4) {
                TextField("Сообщение",text:textBinding,prompt:composerPrompt,axis:.vertical)
                    .lineLimit(1...6).padding(.leading,14).padding(.vertical,10)
                    .disabled(!canCompose || recording.busy)
                    .accessibilityLabel("Сообщение")
                    .accessibilityIdentifier("composer-input")
                Menu {
                    ForEach(["😀","😂","❤️","👍","🔥","😢","🎉","👋"],id:\.self) { emoji in
                        Button(emoji) { text += emoji }
                    }
                } label: {
                    ComposerEmojiGlyph().stroke(appearance == .oled ? ConversationControlPalette.secondaryIcon : Color.secondary,
                                                style:StrokeStyle(lineWidth:1.55,lineCap:.round,lineJoin:.round))
                        .frame(width:21,height:21)
                        .frame(width:44,height:44)
                        .contentShape(Rectangle())
                }.disabled(!canCompose || recording.busy).accessibilityLabel("Добавить эмодзи")
            }.frame(minHeight:46).background(composerFill,in:RoundedRectangle(cornerRadius:23))
                .overlay(RoundedRectangle(cornerRadius:23).strokeBorder(composerBorder,lineWidth:0.8))
            if hasText {
                Button {
                    if sendUnconfirmed || planning || (protect && rows.isEmpty) {
                        retryConfirmation = draftRoom.flatMap { session.draftLedger.unresolved($0) }
                        releasingWarning = false
                        confirm = true
                    } else { submit() }
                } label: { composerIcon(sending || planning ? "clock" : sendUnconfirmed ? "exclamationmark" : "arrow.up",filled:!sending && !sendUnconfirmed) }
                .disabled(!canCompose || sending || recording.busy)
                .accessibilityLabel(sending ? "Отправляется" : sendUnconfirmed ? "Отправка не подтверждена" : "Отправить в MAX")
                .accessibilityIdentifier("composer-send")
            } else {
                ComposerModeControl(
                    mode:recording.mode, enabled:canCompose && !sending && !sendUnconfirmed,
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

    private func resetConfirmation() {
        confirm = false; retryConfirmation = nil; releasingWarning = false
    }

    private func refreshDraft() {
        // A stale navigation destination must never attach to a different owner.
        if let draftRoom, draftRoom.account != session.account { return }
        if let room = session.openDraft(chat.id) { draftRoom = room }
    }

    private func submit(retrying previous: NativeDraftSendLedger.Attempt? = nil) {
        guard let draftRoom, let submission = session.claimDraft(draftRoom,explicitlyRetrying:previous) else { return }
        // The text/options and the unique claim are captured *before* creating
        // a Task. The session, not this view, settles and persists the result.
        Task {
            let result = await session.sendDraft(submission)
            if result == .cleared, submission.scheduled, visible,
               session.draftLedger.status(in:draftRoom) != nil, session.issue == nil {
                delayedList = true
            }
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
