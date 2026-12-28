import SwiftUI
import UserNotifications



@MainActor
struct MaxHome: View {
    var body: some View { NativeMaxHome() }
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

// A single row identity includes the authenticated draft-room generation
// AND the actual message ID. Repeated .id(room) wrappers inside a LazyVStack
// are not unique scroll/row identities, even when a later wrapper is unique.
struct ConversationRowIdentity: Hashable {
    let room: NativeDraftSendLedger.Room?
    let message: String
}

private struct ConversationTranscriptRow: Identifiable {
    let id: ConversationRowIdentity
    let item: RemoteMessage
    let index: Int
}

struct MaxConversation: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.proMaxThemePreset) private var themePreset
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var transcriptViewportWidth: CGFloat?
    let chat: RemoteChat
    var bookmarkJump: BookmarkJump? = nil
    // Only the ordinary, currently admitted chat-list route supplies these.
    // Other navigation paths cannot acquire a note by guessing a chat ID.
    var chatNoteAdmission: (() -> Bool)? = nil
    var chatNoteStore: NativeChatNoteStore? = nil
    @State private var bookmarkMode = true
    @State private var checkedBookmarkPage = false
    @State private var previewAvatarMeasurement = ConversationAvatarMeasurement()
    @State private var profileDestination: ConversationProfileDestination?
    @State private var groupProfileDestination: NativeGroupProfileRoute?
    @State private var search = ""
    @State private var delayedList = false
    @State private var draftRoom: NativeDraftSendLedger.Room?
    @State private var retryConfirmation: NativeDraftSendLedger.Attempt?
    @State private var releasingWarning = false
    @State private var visible = false
    @State private var transcriptJump: NativeTranscriptJump?
    @StateObject private var quickReplyPresentation = NativeQuickReplyPresentation()
    @FocusState private var composerFocused: Bool
    @StateObject private var chatNotePresentation = NativeChatNotePresentation()

    private var currentChatNoteRoom: NativeDraftSendLedger.Room? {
        guard visible,scenePhase == .active,chatNoteAdmission?() == true,chatNoteStore != nil,
              session.stage == .ready,session.callInbox.current == nil,!recording.busy,
              let room=draftRoom,room.account>0,room.chat == chat.id,
              session.account == room.account,session.chats[room.chat] != nil,
              session.chatListConnectionScope == NativeChatListConnectionScope(owner:room.account,generation:room.generation),
              session.draftLedger.room(chat:room.chat) == room,
              session.draftLedger.status(in:room) == .editing else { return nil }
        return room
    }

    private func allowsChatNote(_ route:NativeChatNoteRoute) -> Bool {
        chatNotePresentation.owns(route) && currentChatNoteRoom == route.room
    }

    @State private var previewQuickReplies: [String: String] = [:]

    // Visibility is required to request a push from the composer. The chat
    // itself disappears during that push; the destination may use the same
    // live room only after its exact route has appeared (not just requested).
    private var quickReplyAdmissionRoom: NativeDraftSendLedger.Room? {
        guard scenePhase == .active, session.stage == .ready,
              session.callInbox.current == nil, !recording.busy, let draftRoom,
              session.chats[draftRoom.chat] != nil, draftRoom.chat == chat.id,
              session.account == draftRoom.account,
              NativeQuickReplyRoute.allowed(draftRoom, ledger: session.draftLedger) else { return nil }
        return draftRoom
    }

    private var currentQuickReplyRoom: NativeDraftSendLedger.Room? {
        guard visible, quickReplyPresentation.route == nil,
              profileDestination == nil, groupProfileDestination == nil,
              chatNotePresentation.route == nil, toolboxReview == nil, !delayedList,
              attachmentReview == nil, wallpaper == nil, !confirm, !askSearch else { return nil }
        return quickReplyAdmissionRoom
    }

    private func allowsQuickReplies(_ route: NativeQuickReplyRoute) -> Bool {
        quickReplyPresentation.admits(route, currentRoom: quickReplyAdmissionRoom)
    }

    private var quickReplyStore: NativeQuickReplyStore {
        NativeQuickReplyStore(read: { key in
            if ScreenshotFixture.active { return previewQuickReplies[key] }
            return try SessionKey.get(key)
        }, write: { key, value in
            if ScreenshotFixture.active { previewQuickReplies[key] = value; return }
            try SessionKey.set(value, key)
        })
    }

    private func insertQuickReply(_ value: String, route: NativeQuickReplyRoute) -> Bool {
        guard allowsQuickReplies(route), let current = session.draftLedger.text(in: route.room) else { return false }
        // Use the ordinary draft editor, not the send/claim path. The current
        // reply, formatting, schedule, and notification options stay intact.
        session.editDraft(NativeQuickReplyStore.appended(value, to: current), in: route.room)
        return true
    }

    private var authorizedProfileDestination: ConversationProfileDestination? {
        // The ledger's room is invalidated on socket close before the stage
        // changes, and recreated only after this generation's authenticated
        // sync. Do not rely on a .ready stage or a captured chat alone.
        ConversationProfileDestination.authorized(
            visibleChat:chat,viewRoom:draftRoom,currentRoom:session.draftLedger.room(chat:chat.id),
            currentChat:session.chats[chat.id],owner:session.account,ready:session.stage == .ready)
    }

    private var authorizedGroupProfile: NativeGroupProfileRoute? {
        NativeGroupProfileRoute.authorized(visible:chat,room:draftRoom,
            currentRoom:session.draftLedger.room(chat:chat.id),current:session.chats[chat.id],
            connection:session.chatListConnectionScope)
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
    @State private var searchPermission: NativeRemoteDeletionLedger.Scope?
    @State private var askSearch = false
    @State private var confirm = false
    @AppStorage("confirmFirst") private var protect = true
    @AppStorage(NativeLinkPreview.key) private var linkCards = NativeLinkPreview.defaultValue
    @AppStorage("showGreeting") private var greeting = false
    private var rows: [RemoteMessage] { session.messages[chat.id] ?? [] }
    private var bubbleWidth: CGFloat {
        NativeChatSurfaceMetrics.bubbleMaximumWidth(viewport:transcriptViewportWidth,
            regular:horizontalSizeClass == .regular,accessibility:dynamicTypeSize.isAccessibilitySize)
    }
    private var filtered: [RemoteMessage] {
        if let results, let resultsScope { return session.visibleRemoteMessages(results,in:resultsScope) }
        return session.visibleRemoteMessages(rows,in:chat.id).filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
    }
    private var latestRowAnchor: ConversationRowIdentity? {
        guard search.isEmpty, results == nil, let latest=filtered.last else { return nil }
        return ConversationRowIdentity(room:draftRoom,message:latest.id)
    }

    private var showingBookmark: Bool { bookmarkMode && bookmarkJump != nil }
    private var transcriptSnapshot: NativeTranscriptSnapshot {
        let currentRoom = session.draftLedger.room(chat:chat.id)
        let admitted = visible && scenePhase == .active && session.stage == .ready &&
            session.account > 0 && draftRoom != nil && draftRoom == currentRoom &&
            draftRoom?.account == session.account && draftRoom?.chat == chat.id
        return .init(scope:.init(chat:chat.id,owner:session.account,room:draftRoom),latest:latestRowAnchor,
                     suspended:showingBookmark || !search.isEmpty || results != nil,
                     admitted:admitted)
    }
    private var bookmarkAnchor: ConversationRowIdentity? {
        guard showingBookmark,let jump=bookmarkJump,let room=draftRoom,room.chat == chat.id,
              session.draftLedger.room(chat:chat.id) == room else { return nil }
        let current = session.bookmarkLease
        let viewLease = BookmarkLease(owner:room.account,generation:room.generation)
        guard filtered.contains(where:{ jump.matches(lease:current,room:viewLease,chat:room.chat,
            messageID:$0.id,time:$0.time,available:$0.fire == nil && !$0.isDeletedReplyPlaceholder) }) else { return nil }
        return ConversationRowIdentity(room:room,message:String(jump.ref.message))
    }

    var body: some View {
        connectionLifecycle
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
                Text(confirmationMessage)
            }
    }

    private var transcriptRows: some View {
        LazyVStack(spacing:appearance == .oled ? 3 : 7) {
            transcriptStatus
            let visible = filtered
            let group = appearance == .oled && search.isEmpty && results == nil
            let entries = visible.enumerated().map { row in
                ConversationTranscriptRow(id:.init(room:draftRoom,message:row.element.id),item:row.element,index:row.offset)
            }
            ForEach(entries) { row in
                transcriptRow(row.item,index:row.index,visible:visible,group:group)
            }
        }.nativeTranscriptTargets(snapshot:transcriptSnapshot)
         .padding(.horizontal,NativeChatSurfaceMetrics.transcriptInset).padding(.vertical,5)
    }

    private func transcriptRow(_ item:RemoteMessage,index:Int,visible:[RemoteMessage],group:Bool) -> some View {
        let previous = group && index > 0 && OutlineBubbleGrouping.canJoin(visible[index-1],item)
        let next = group && index+1 < visible.count && OutlineBubbleGrouping.canJoin(item,visible[index+1])
        return ConversationBubble(item:item,chat:chat.id,room:draftRoom,reply:replyBinding,
                                  joinsPrevious:previous,joinsNext:next,directPeer:chat.peer,
                                  maxBubbleWidth:bubbleWidth)
            .id(ConversationRowIdentity(room:draftRoom,message:item.id))
    }

    @ViewBuilder private var transcriptStatus: some View {
        if searching { ProgressView() }
        else if searchError { Text("Поиск MAX недоступен. Показаны загруженные сообщения.").font(.caption) }
        else if results != nil { Text("Результаты MAX · \(filtered.count) (до 50)").font(.caption) }
        else if session.loading.contains(chat.id) { ProgressView() }
        else if !session.exhausted.contains(chat.id) {
            Button("Загрузить ещё") { Task { await session.history(chat.id,older:true) } }
        }
    }

    @ViewBuilder private var bookmarkBanner: some View {
        if showingBookmark {
            HStack {
                if bookmarkAnchor != nil {
                    Label("Сообщение из закладки",systemImage:"bookmark.fill")
                } else if checkedBookmarkPage {
                    Label("Сообщение недоступно в загруженной истории",systemImage:"bookmark.slash")
                } else { ProgressView("Проверяем историю…") }
                Spacer()
                Button("В чат") { bookmarkMode=false }
            }.font(.footnote).padding(10).background(.regularMaterial)
             .accessibilityIdentifier("bookmark-position")
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView { transcriptRows }
            // Keep the transcript behind the material header, as in the
            // verified RC. The native toolbar owns its own tap targets.
            .accessibilityIdentifier("conversation-scroll")
            .onGeometryChange(for:Optional<CGFloat>.self) { geometry in
                NativeChatSurfaceMetrics.viewportWidth(geometry.size.width,
                    leading:geometry.safeAreaInsets.leading,trailing:geometry.safeAreaInsets.trailing)
            } action: { width in
                if let width, width != transcriptViewportWidth { transcriptViewportWidth = width }
            }
            .background { NativeConversationWallpaper(chat:chat.id,room:draftRoom) }
            .proMaxCanvas()
            .modifier(NativeTranscriptScroll(snapshot:transcriptSnapshot,request:transcriptJump,proxy:proxy,
                                             currentSnapshot:{ transcriptSnapshot }))
            .overlay {
                if greeting && rows.isEmpty && session.exhausted.contains(chat.id) && text.isEmpty {
                    Button("👋") { text = "👋" }.font(.system(size:72))
                }
            }
            .onChange(of:bookmarkAnchor,initial:true) { _,target in
                if let target { proxy.scrollTo(target,anchor:.center) }
            }
            .safeAreaInset(edge:.top) { bookmarkBanner }
        }
    }

    private var composerInset: some View {
        VStack(spacing:4) {
            if let reply {
                HStack(spacing:8) {
                    Capsule().fill(themePreset.accent(fallback:.accentColor)).frame(width:2,height:34)
                    VStack(alignment:.leading,spacing:2) {
                        if reply.sender == session.account { Text("Вы").font(.caption.bold()).foregroundStyle(themePreset.accent(fallback:.accentColor)) }
                        else if let author = session.names[reply.sender] { Text(author).font(.caption.bold()).foregroundStyle(themePreset.accent(fallback:.accentColor)) }
                        Text(reply.text).font(.subheadline).lineLimit(1)
                    }
                    Spacer(minLength:4)
                    Button { self.reply = nil } label: {
                        Image(systemName:"xmark").frame(width:44,height:44)
                    }.disabled(!canCompose).accessibilityLabel("Отменить ответ")
                }.padding(.horizontal,12).padding(.vertical,3).padding(.horizontal,12)
            }
            if linkCards, let url = MessageFormat.link(text) { LinkCard(url:url).id(url).padding(.horizontal,12) }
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

    private var searchableTranscript: some View {
        transcript
            .safeAreaInset(edge:.bottom) { composerInset }
            .onChange(of:search) { _,_ in
                cancelRemoteSearch()
                results = nil
                resultsScope = nil
                searchError = false
            }
            .onChange(of:session.remoteDeletionRevision) { _,_ in
                if let resultsScope, let results { self.results = session.visibleRemoteMessages(results,in:resultsScope) }
            }
            .onSubmit(of:.search) {
                guard !search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      !searching, let scope = session.remoteMessageScope(chat.id) else { return }
                searchPermission = scope
                askSearch = true
            }
            .alert("Искать на сервере MAX?",isPresented:$askSearch) {
                Button("Отправить запрос") {
                    if let scope = searchPermission { searchServer(scope) }
                    searchPermission = nil
                }
                Button("Искать только на устройстве",role:.cancel) { searchPermission = nil }
            } message: {
                Text("Поиск по загруженным сообщениям уже работает на устройстве. Для поиска по всей истории MAX получит текст запроса и ID чата.")
            }
    }

    @ToolbarContentBuilder private var conversationToolbar: some ToolbarContent {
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

    private var navigableTranscript: some View {
        searchableTranscript
            .navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
            // The default navigation toolbar centers principal content; the
            // editor role previously shifted the capsule to the leading edge.
            // Keep the system back button and interactive pop gesture.
            .toolbar { conversationToolbar }
            .searchable(text:$search,prompt:"Поиск на устройстве · Enter для MAX")
            .navigationDestination(item:$profileDestination) { route in
                if authorizedProfileDestination == route, let currentChat = session.chats[route.room.chat] {
                    MaxContactProfile(id:route.peer,knownName:session.names[route.peer] ?? currentChat.title,showChat:false,
                                      scope:.init(owner:route.room.account,generation:route.room.generation))
                }
            }
            .navigationDestination(item:$groupProfileDestination) { route in
                if authorizedGroupProfile == route { NativeGroupProfile(route:route) }
            }
            .navigationDestination(item:$quickReplyPresentation.route) { route in
                NativeQuickRepliesView(route: route, store: quickReplyStore,
                    presentation: quickReplyPresentation,
                    currentRoom: { quickReplyAdmissionRoom },
                    insert: { insertQuickReply($0, route: route) })
            }
            .toolbar(.hidden,for:.tabBar)
            // The scroll surface can underlap the real material header. Do not
            // paint an opaque OLED navigation-bar slab behind its three controls.
            .toolbarBackground(appearance == .oled ? .hidden : .automatic,for:.navigationBar)
    }

    @ViewBuilder private func toolboxSheet(_ item:NativeProMaxTools.Review) -> some View {
        if item.isCurrent(room:draftRoom,ledger:session.draftLedger,enabled:toolboxEnabled,active:toolboxActive) {
            NativeProMaxToolsPreview(output:item.output) {
                if case .text(let value) = item.output,
                   toolboxReview?.id == item.id, item.isCurrent(room:draftRoom,ledger:session.draftLedger,enabled:toolboxEnabled,active:toolboxActive) {
                    session.editDraft(value,in:item.room)
                }
                toolboxReview = nil
            }
        } else {
            ContentUnavailableView("Черновик недоступен",systemImage:"lock")
        }
    }

    private var presentedTranscript: some View {
        navigableTranscript
            .sheet(item:$toolboxReview) { item in toolboxSheet(item) }
            .onChange(of:toolboxActive) { _,active in if !active { toolboxReview = nil } }
            .onChange(of:toolboxEnabled) { _,enabled in if !enabled { toolboxReview = nil } }
            .sheet(isPresented:$delayedList) { DelayedList(chat:chat.id).proMaxPresentation() }
            .onChange(of:quickReplyAdmissionRoom) { _, room in
                quickReplyPresentation.reconcile(currentRoom: room)
            }
    }

    private var notePresentedTranscript: some View {
        presentedTranscript
            .sheet(item:$chatNotePresentation.route) { route in
                // The presented editor reads the live nonce and room in
                // every admission check. Do not select the sheet structure
                // from a transient parent render before onAppear.
                if let store=chatNoteStore {
                    NativeChatNoteView(route:route,store:store,allowed:{ allowsChatNote(route) })
                } else { ContentUnavailableView("Чат недоступен",systemImage:"lock") }
            }
            .onChange(of:currentChatNoteRoom) { _,room in
                if let route=chatNotePresentation.route,route.room != room { chatNotePresentation.route=nil }
            }
    }

    private var draftLifecycle: some View {
        notePresentedTranscript
            .onAppear {
                quickReplyPresentation.presenterDidAppear()
                visible = true; refreshDraft()
            }
            .onChange(of:text) { _,value in
                if let review = toolboxReview, review.source != value { toolboxReview = nil }
                if !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { recording.cancel() }
            }
            .onDisappear {
                // A pushed quick-reply destination owns its own mounting and
                // dismissal. Other composer actions still require this view.
                visible = false; quickReplyPresentation.presenterDidDisappear()
                chatNotePresentation.route = nil; recording.cancel(); cancelRemoteSearch()
            }
            .onChange(of:scenePhase) { _, phase in
                if phase != .active {
                    quickReplyPresentation.reconcile(currentRoom: nil)
                    recording.cancel(); cancelRemoteSearch()
                }
            }
    }

    private var connectionLifecycle: some View {
        draftLifecycle
            .onChange(of:session.account) { _,_ in
                profileDestination = nil
                groupProfileDestination = nil
                recording.cancel()
                resetConfirmation()
            }
            .onChange(of:session.stage) { _, stage in
                if stage != .ready {
                    profileDestination = nil
                    groupProfileDestination = nil
                    recording.cancel()
                    resetConfirmation()
                } else { refreshDraft() }
            }
            .onChange(of:authorizedProfileDestination) { _, current in
                if let destination = profileDestination, current != destination { profileDestination = nil }
            }
            .onChange(of:authorizedGroupProfile) { _, current in
                if let destination = groupProfileDestination, current != destination { groupProfileDestination = nil }
            }
            .onChange(of:session.callInbox.current?.id) { _, id in if id != nil { recording.cancel() } }
            .task { await session.history(chat.id); if !Task.isCancelled { checkedBookmarkPage=true } }
    }

    private var confirmationMessage: String {
        releasingWarning
            ? "Предыдущее сообщение могло быть доставлено. Черновик останется; повторная отправка может создать дубль."
            : (retryConfirmation != nil ? "Предыдущее сообщение могло быть доставлено. Проверьте историю: при повторе возможен дубль.\n\n" : "") +
              (planning ? when.formatted() + " · " : "") + String(text.prefix(160))
    }

    private func cancelRemoteSearch() {
        searchPermission = nil
        askSearch = false
        queryID = UUID()
        searching = false
    }

    private func searchServer(_ scope: NativeRemoteDeletionLedger.Scope) {
        let term = search.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, !searching, visible, scenePhase == .active, session.remoteMessageScope(chat.id) == scope else { return }
        let current = UUID()
        queryID = current
        searching = true
        searchError = false
        Task {
            let hits = try? await session.searchMessages(term,in:chat.id) {
                visible && scenePhase == .active && queryID == current && session.remoteMessageScope(chat.id) == scope
            }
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
    @State private var wallpaper: NativeWallpaperRoute?

    private var options: some View {
        Menu {
            Button("Быстрые ответы", systemImage: "text.bubble") {
                guard let room = currentQuickReplyRoom else { return }
                // Retire the chat's keyboard and push through its existing
                // navigation stack; do not present a sheet from a native menu.
                composerFocused = false
                quickReplyPresentation.request(currentRoom: room)
            }
            .disabled(currentQuickReplyRoom == nil)
            .accessibilityIdentifier("composer-quick-replies")
            if chatNoteAdmission != nil,chatNoteStore != nil {
                Button("Личная заметка",systemImage:"note.text") {
                    if let room=currentChatNoteRoom { chatNotePresentation.route=NativeChatNoteRoute(room:room) }
                }
                .disabled(currentChatNoteRoom == nil)
                .accessibilityIdentifier("chat-note-open")
            }
            Button("Фото, файл или вставка", systemImage:"paperclip") {
                if let draftRoom,
                   session.attachmentReviewAllowed(account:draftRoom.account,generation:draftRoom.generation,chat:draftRoom.chat) {
                    attachmentReview = AttachmentScope(room:draftRoom, notify:!quiet)
                }
            }
            .disabled(!canCompose || sending || sendUnconfirmed || planning || reply != nil || recording.busy || session.callInbox.current != nil)
            if let route = NativeWallpaperRoute(chat:chat.id,room:draftRoom), session.allowsWallpaper(route) {
                Menu("Обои",systemImage:"photo") {
                    Button("Для этого чата") { if session.allowsWallpaper(route) { wallpaper = route } }
                    Button("Для всех чатов аккаунта") { if session.allowsWallpaper(route) { wallpaper = route.global } }
                }
            }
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
        .sheet(item:$wallpaper) { route in
            NativeWallpaperEditor(route:route).id(route).proMaxPresentation()
        }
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
        } else if let route = authorizedGroupProfile,
                  let title = session.chats[route.room.chat]?.verifiedGroupTitle?.title {
            Button {
                guard visible, scenePhase == .active, authorizedGroupProfile == route else { return }
                groupProfileDestination = route
            } label: { ConversationHeaderAvatar(name:title) }
            .buttonStyle(ConversationProfileButtonStyle()).controlSize(.large)
            .accessibilityLabel("Информация о чате")
            .accessibilityIdentifier("conversation-group-profile")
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
            .frame(width:NativeChatSurfaceMetrics.composerControlDiameter,
                   height:NativeChatSurfaceMetrics.composerControlDiameter)
            .background(filled ? themePreset.controlFill(fallback:.accentColor) : composerFill,in:Circle())
            .overlay(Circle().strokeBorder(composerBorder,lineWidth:filled ? 0 : 0.8))
            .contentShape(Circle())
    }
    @AppStorage(NativeProMaxTools.enabledKey) private var toolboxEnabled = false
    @State private var toolboxReview: NativeProMaxTools.Review?
    private var toolboxActive: Bool {
        visible && scenePhase == .active && !recording.busy && session.stage == .ready
            && session.callInbox.current == nil && session.account > 0 && draftRoom?.account == session.account
            && draftRoom?.chat == chat.id
    }

    // One minimum-height capsule and one baseline. The field grows upward
    // with text; the outside touch targets retain their 44pt dimensions.
    private var composerField: some View {
        HStack(alignment:.bottom,spacing:NativeChatSurfaceMetrics.composerInnerSpacing) {
            TextField("Сообщение",text:textBinding,prompt:composerPrompt,axis:.vertical)
                .focused($composerFocused)
                .lineLimit(1...6).padding(.leading,NativeChatSurfaceMetrics.composerInputLeading)
                .padding(.vertical,NativeChatSurfaceMetrics.composerInputVertical)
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
                    .frame(width:NativeChatSurfaceMetrics.composerControlDiameter,
                           height:NativeChatSurfaceMetrics.composerControlDiameter)
                    .contentShape(Rectangle())
            }.disabled(!canCompose || recording.busy).accessibilityLabel("Добавить эмодзи")
        }.padding(.vertical,NativeChatSurfaceMetrics.composerBaselineInset)
            .frame(minHeight:NativeChatSurfaceMetrics.composerMinimumHeight)
            .background(composerFill,in:RoundedRectangle(cornerRadius:NativeChatSurfaceMetrics.composerCornerRadius))
            .overlay(RoundedRectangle(cornerRadius:NativeChatSurfaceMetrics.composerCornerRadius)
                .strokeBorder(composerBorder,lineWidth:0.8))
    }

    private var composer: some View {
        let hasText = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        return HStack(alignment:.bottom,spacing:NativeChatSurfaceMetrics.composerOuterSpacing) {
            options.padding(.bottom,NativeChatSurfaceMetrics.composerBaselineInset)
            composerField
            if toolboxEnabled && NativeProMaxTools.command(in:text) != nil {
                Button {
                    toolboxReview = .open(draft:text,room:draftRoom,ledger:session.draftLedger,
                                          enabled:toolboxEnabled,active:toolboxActive)
                } label: { composerIcon("wand.and.stars",filled:true) }
                .disabled(!toolboxActive || draftStatus != .editing)
                .accessibilityLabel("Предпросмотр команды ProMax Tools")
                .accessibilityIdentifier("toolbox-preview")
                .padding(.bottom,NativeChatSurfaceMetrics.composerBaselineInset)
            } else if hasText {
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
                .padding(.bottom,NativeChatSurfaceMetrics.composerBaselineInset)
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
                    .padding(.bottom,NativeChatSurfaceMetrics.composerBaselineInset)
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
        guard !(toolboxEnabled && NativeProMaxTools.command(in:text) != nil) else { return }
        guard let draftRoom, let submission = session.claimDraft(draftRoom,explicitlyRetrying:previous) else { return }
        // The text/options and the unique claim are captured *before* creating
        // a Task. The session, not this view, settles and persists the result.
        Task {
            let result = await session.sendDraft(submission)
            if result != .ignored, !submission.scheduled, visible, scenePhase == .active,
               session.draftLedger.room(chat:chat.id) == draftRoom,
               self.draftRoom == draftRoom, transcriptSnapshot.admitted, !transcriptSnapshot.suspended {
                transcriptJump = .init(scope:transcriptSnapshot.scope)
            }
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
                if let scope = session.chatListConnectionScope {
                    Section(ScreenshotFixture.active ? "MAX · тестовая сцена" : "MAX") {
                        if let id = MaxContactMetadata.parseID(query) {
                            Button("Найти пользователя MAX по ID \(id)") {
                                guard session.chatListConnectionScope == scope else { return }
                                lookupContact = ContactLookupID(id:id,connection:scope)
                            }
                        }
                        ForEach(matches,id:\.self) { id in
                            let label = session.names[id] ?? String(id)
                            NavigationLink { MaxContactProfile(id:id,knownName:label,scope:scope) } label: {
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
                if let scope = session.chatListConnectionScope, let id = MaxContactMetadata.parseID(query) { lookupContact = ContactLookupID(id:id,connection:scope) }
            }
        }.sheet(isPresented:$local) { PeopleView().proMaxPresentation() }
         .sheet(item:$lookupContact) { MaxContactLookupSheet(id:$0.id,scope:$0.connection).proMaxPresentation() }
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
