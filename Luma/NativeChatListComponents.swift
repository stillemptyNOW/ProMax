import SwiftUI
import UIKit

// The host supplies actual story tiles only (e.g. active on-device photos).
// No empty fake rings for other people.
struct NativeListStory: Identifiable {
    let id:String
    let name:String
    let local:Bool
    let thumbnail:UIImage?
    let open:() -> Void
}

struct NativeListPerson: Identifiable {
    let id:Int
    let name:String
    let existingChatID:Int?
    let lastSeen:Date?
}

private struct ChatListScrollOffsetKey:PreferenceKey {
    static var defaultValue:CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = nextValue() }
}

private enum NativeListPalette {
    static let graphite = Color(red:0.15,green:0.15,blue:0.16)
    static let outline = Color(red:0.27,green:0.27,blue:0.29)
}

private struct ListAvatar:View {
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.proMaxThemePreset) private var themePreset
    let title:String
    let size:CGFloat
    var thumbnail:UIImage? = nil
    var storyRing = false

    var body: some View {
        ZStack {
            Circle().fill(appearance == .oled ? Color(white:0.11) : Color(uiColor:.tertiarySystemFill))
            if let thumbnail {
                Image(uiImage:thumbnail).resizable().scaledToFill().clipShape(Circle())
            } else {
                let initials = ContactDisplayInitials.make(title)
                if initials.isEmpty { Image(systemName:"person.fill").font(.system(size:size*0.36,weight:.medium)) }
                else { Text(initials).font(.system(size:size*0.39,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.65) }
            }
        }
        .foregroundStyle(Color.primary)
        .frame(width:size,height:size)
        .overlay {
            if storyRing { Circle().strokeBorder(themePreset.accent(fallback:.accentColor),lineWidth:1.6).padding(-2) }
        }
        .accessibilityHidden(true)
    }
}

private struct ChatListStoryStrip:View {
    let stories:[NativeListStory]
    var body: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(alignment:.top,spacing:15) {
                ForEach(stories) { story in
                    Button(action:story.open) {
                        VStack(spacing:5) {
                            ListAvatar(title:story.name,size:53,thumbnail:story.thumbnail,storyRing:true)
                            Text(story.name).font(.caption2).lineLimit(1).frame(width:66)
                            if story.local { Text("На устройстве").font(.system(size:8)).foregroundStyle(.secondary).lineLimit(1) }
                        }.padding(.vertical,4)
                    }.buttonStyle(.plain)
                      .accessibilityLabel(Text(story.name + (story.local ? ", локальная история" : ", история")))
                }
            }.padding(.horizontal,15)
        }
    }
}

private struct ChatListCompactTitle:View {
    @Environment(\.proMaxAppearance) private var appearance
    let title:String
    let stories:[NativeListStory]
    let progress:CGFloat
    var body: some View {
        HStack(spacing:8) {
            Text(title).font(.subheadline.weight(.semibold))
            if !stories.isEmpty && progress > 0.02 {
                HStack(spacing:-7) {
                    ForEach(Array(stories.prefix(3))) { story in
                        ListAvatar(title:story.name,size:22,thumbnail:story.thumbnail)
                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.24),lineWidth:1) }
                    }
                }
                .opacity(Double(progress))
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal,13).frame(minHeight:38)
        .background {
            if appearance == .oled {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(NativeListPalette.graphite.opacity(0.54))
                }
            } else { Capsule().fill(.thinMaterial) }
        }
        .overlay {
            if appearance == .oled {
                Capsule().strokeBorder(NativeListPalette.outline,lineWidth:0.7).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children:.combine)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("native-chat-list-title")
    }
}

private struct NativeChatListRowView:View {
    @Environment(\.locale) private var locale
    @Environment(\.proMaxThemePreset) private var themePreset
    let row:NativeListChatRow
    let editing:Bool
    let selected:Bool
    let open:() -> Void
    private var subtitle:String {
        if row.protected { return "Содержимое защищено" }
        return row.preview ?? ""
    }

    var body: some View {
        Button(action:open) {
            HStack(spacing:10) {
                if editing {
                    Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? themePreset.accent(fallback:.accentColor) : Color.secondary)
                        .font(.system(size:22)).frame(width:28)
                }
                ListAvatar(title:row.title,size:45)
                VStack(alignment:.leading,spacing:4) {
                    HStack(spacing:6) {
                        Text(row.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if row.kind == .group { Image(systemName:"person.2").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                        else if row.kind == .channel { Image(systemName:"megaphone").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                        if row.protected { Image(systemName:"lock.fill").font(.caption2).foregroundStyle(.secondary) }
                        else if row.muted == true { Image(systemName:"bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
                        Spacer(minLength:4)
                        if let time = row.time {
                            Text(Calendar.current.isDateInToday(time) ? time.formatted(.dateTime.hour().minute().locale(locale)) :
                                 time.formatted(.dateTime.day().month(.abbreviated).locale(locale)))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    HStack(alignment:.center,spacing:6) {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength:3)
                        if let unread = row.unread,unread > 0 {
                            Text(unread > 999 ? "999+" : String(unread))
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal,6).frame(minHeight:20)
                                .background(themePreset.controlFill(fallback:.accentColor),in:Capsule()).foregroundStyle(.white)
                        }
                    }
                }
            }
            .padding(.horizontal,14).padding(.vertical,8)
            .frame(minHeight:60).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(row.protected ? row.title + ", содержимое защищено" : row.title + ", " + subtitle))
        .accessibilityAddTraits(editing && selected ? .isSelected : [])
        .accessibilityIdentifier("native-chat-row-\(row.id)")
    }
}

struct NativeNewMessageSheet:View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    let people:[NativeListPerson]
    let openExisting:(Int)->Void
    var openDeviceContacts:(()->Void)?
    var searchID:((Int)->Void)?
    @State private var query=""
    @State private var sortBySeen=false

    private var displayed:[NativeListPerson] {
        let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
        let filtered=people.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || String($0.id)==q }
        if sortBySeen {
            return filtered.sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
        }
        return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    var body:some View {
        NavigationStack {
            List {
                if let openDeviceContacts {
                    Button("Контакты на устройстве",systemImage:"iphone") { openDeviceContacts(); dismiss() }
                    Text("Контакты на iPhone открываются отдельно и не передаются в MAX. Доступ только при вашем выборе.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let searchID,let id=MaxContactMetadata.parseID(query) {
                    Button("Найти пользователя MAX по ID \(id)",systemImage:"magnifyingglass") { searchID(id); dismiss() }
                }
                Section("Существующие диалоги MAX") {
                    ForEach(displayed) { person in
                        Button {
                            guard let id=person.existingChatID else { return }
                            openExisting(id); dismiss()
                        } label: {
                            HStack(spacing:10) {
                                ListAvatar(title:person.name,size:40)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(person.name).font(.subheadline.weight(.medium))
                                    if person.existingChatID == nil { Text("Новый диалог пока недоступен").font(.caption2).foregroundStyle(.secondary) }
                                    else if let seen=person.lastSeen { Text(seen.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(locale))).font(.caption2).foregroundStyle(.secondary) }
                                }
                            }
                        }.buttonStyle(.plain).disabled(person.existingChatID == nil)
                    }
                }
            }.proMaxList().proMaxBars().navigationTitle("Новое сообщение").navigationBarTitleDisplayMode(.inline)
                .searchable(text:$query,prompt:"Имя или ID")
                .onSubmit(of:.search) {
                    if let id=MaxContactMetadata.parseID(query),let searchID { searchID(id); dismiss() }
                }
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Закрыть",systemImage:"xmark") { dismiss() }.labelStyle(.iconOnly) }
                    ToolbarItem(placement:.topBarTrailing) {
                        Menu {
                            Button("По имени") { sortBySeen=false }
                            if people.contains(where:{ $0.lastSeen != nil }) { Button("По последней активности") { sortBySeen=true } }
                        } label:{ Image(systemName:"arrow.up.arrow.down").accessibilityLabel("Сортировка") }
                    }
                }
        }.proMaxPresentation()
    }
}

// Keep the OLED tab background styling stable as the navigation route
// changes; a hidden destination should not inherit an explicitly visible
// background, and changing routes must not branch/rebuild the list itself.
private struct NativeListTabBarBackground:ViewModifier {
    @Environment(\.proMaxAppearance) private var appearance
    let hidden:Bool
    @ViewBuilder func body(content:Content)->some View {
        if appearance == .oled {
            content.toolbarBackground(ProMaxOLEDPalette.canvas,for:.tabBar)
                .toolbarBackground(hidden ? .automatic:.visible,for:.tabBar)
        } else { content }
    }
}

// Native list content, for an existing NavigationStack. Host owns navigation
// and real lock policy. Server folders are read-only; only the per-account
// local archive can be changed here.
struct NativeChatListContent<ExtraMenu:View>:View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.proMaxAppearance) private var appearance
    private enum NewMessageRoute { case chat(Int),lookup(Int),deviceContacts }
    @ObservedObject var store:NativeChatListStore
    @Binding var query:String
    // Host keys this view by the exact account/generation scope. An old
    // sheet cannot apply its IDs to a newly authenticated account.
    let scope:NativeChatListStore.Scope
    let rows:[NativeListChatRow]
    let people:[NativeListPerson]
    var stories:[NativeListStory] = []
    let navigationPushed:Bool
    let openChat:(Int)->Void
    var openNotes:(()->Void)?
    var openDeviceContacts:(()->Void)?
    var searchID:((Int)->Void)?
    var refreshChats:(() async -> Void)?
    var brandSuppressionChanged:(Bool)->Void
    @ViewBuilder var extraMenu:()->ExtraMenu

    init(store:NativeChatListStore,query:Binding<String>,scope:NativeChatListStore.Scope,
         rows:[NativeListChatRow],people:[NativeListPerson],stories:[NativeListStory] = [],
         navigationPushed:Bool = false,openChat:@escaping (Int)->Void,openNotes:(()->Void)? = nil,
         openDeviceContacts:(()->Void)? = nil,searchID:((Int)->Void)? = nil,
         refreshChats:(() async -> Void)? = nil,brandSuppressionChanged:@escaping (Bool)->Void = { _ in },
         @ViewBuilder extraMenu:@escaping ()->ExtraMenu) {
        self.store=store; self._query=query; self.scope=scope
        self.rows=rows; self.people=people; self.stories=stories
        self.navigationPushed=navigationPushed; self.openChat=openChat; self.openNotes=openNotes; self.openDeviceContacts=openDeviceContacts
        self.searchID=searchID
        self.refreshChats=refreshChats; self.brandSuppressionChanged=brandSuppressionChanged; self.extraMenu=extraMenu
    }

    @FocusState private var searchFocused:Bool
    @State private var selectedFolder:String?
    @State private var editing=false
    @State private var selected:Set<Int> = []
    @State private var archivedOnly=false
    @State private var unreadOnly=false
    @State private var scrollOffset:CGFloat=0
    @State private var newMessage=false
    @State private var pendingNewMessageRoute:NewMessageRoute?

    private var folder:NativeServerFolder? {
        guard store.foldersVerified else { return nil }
        return selectedFolder.flatMap { store.snapshot?.folder($0) }
    }
    private var folderUnavailable:Bool { !archivedOnly && selectedFolder != nil && folder == nil }
    private var collapse:CGFloat { NativeListStoryMotion.collapse(offset:scrollOffset,reduceMotion:reduceMotion) }
    private var current:Bool { store.scope == scope }
    private var hidesTabBar:Bool { navigationPushed || editing || archivedOnly }
    private var known:Set<Int> { current ? Set(rows.filter { !$0.protected }.map(\.id)) : [] }
    private func match(_ row:NativeListChatRow,folder:NativeServerFolder?) -> NativeFolderMatch {
        if archivedOnly { return store.archived.contains(row.id) ? .included:.excluded }
        if let folder { return folder.matches(row,archived:store.archived.contains(row.id)) }
        return store.archived.contains(row.id) ? .excluded:.included
    }
    private var visible:[NativeListChatRow] {
        guard current,store.archiveReady,!folderUnavailable else { return [] }
        return rows.filter {
            $0.matches(query) && (!unreadOnly || ($0.unread ?? 0)>0) && match($0,folder:folder) == .included
        }
    }
    private var incompleteFolder:Bool {
        guard let folder,!archivedOnly else { return false }
        return rows.contains { folder.matches($0,archived:store.archived.contains($0.id)) == .unknown }
    }
    private var visibleFolders:[NativeServerFolder] {
        guard current,store.archiveReady,store.foldersVerified else { return [] }
        return (store.snapshot?.folders ?? []).filter { f in
            !f.isAll && (!f.hideEmpty || rows.contains { f.matches($0,archived:store.archived.contains($0.id)) != .excluded })
        }
    }

    var body:some View {
        listScroll
        .allowsHitTesting(current)
        .accessibilityHidden(!current)
        .coordinateSpace(name:"native-list-scroll")
        .onPreferenceChange(ChatListScrollOffsetKey.self) { scrollOffset=$0 }
        .refreshable {
            guard current else { return }
            if let refreshChats { await refreshChats() }
            if current { await store.refresh(scope:scope) }
        }
        .proMaxCanvas().proMaxBars()
        .modifier(NativeListTabBarBackground(hidden:hidesTabBar))
        .toolbarBackground(appearance == .oled ? .hidden : .automatic,for:.navigationBar)
        .navigationTitle(archivedOnly ? "Архив чатов":"Чаты").navigationBarTitleDisplayMode(.inline)
        // Never force a visible tab bar from the retained list root while
        // NavigationStack is pushing a conversation. On pop, .automatic
        // gives normal TabView ownership back; archive/edit still hide it.
        .toolbar(hidesTabBar ? .hidden:.automatic,for:.tabBar)
        .toolbar { listToolbar }
        .safeAreaInset(edge:.bottom) {
            if editing { bulkActions }
        }
        // The parent owns a separate safe sibling ABOVE its NavigationStack.
        // Report only our presentation mode, never rebind another account.
        .onChange(of:archivedOnly || editing,initial:true) { _,hidden in
            brandSuppressionChanged(hidden)
        }
        .onChange(of:query) { _,_ in selected.removeAll() }
        .onChange(of:selectedFolder) { _,_ in selected.removeAll() }
        .onChange(of:store.scope) { _,next in
            if next != scope {
                searchFocused=false;selected.removeAll();query="";selectedFolder=nil;archivedOnly=false;editing=false;unreadOnly=false
                newMessage=false;pendingNewMessageRoute=nil
            }
        }
        .onChange(of:store.archived) { _,_ in selected.removeAll() }
        .onChange(of:store.snapshot) { _,state in
            selected.removeAll()
            if let id=selectedFolder,state?.folder(id)==nil { selectedFolder=nil;unreadOnly=false }
        }
        .fullScreenCover(isPresented:$newMessage,onDismiss:finishNewMessageRoute) {
            if current && store.archiveReady { newMessageSheet }
            else { ContentUnavailableView("Подключение изменилось",systemImage:"lock") }
        }
    }

    private var listScroll:some View {
        ScrollView {
            // The scroll offset sentinel stays mounted even after the
            // lazy chat rows scroll off screen, so collapsed stories persist.
            VStack(spacing:0) {
                Color.clear.frame(height:0).background {
                    GeometryReader { g in
                        Color.clear.preference(key:ChatListScrollOffsetKey.self,value:g.frame(in:.named("native-list-scroll")).minY)
                    }
                }
                if !archivedOnly && !editing && !stories.isEmpty {
                    ChatListStoryStrip(stories:stories)
                        .scaleEffect(reduceMotion ? 1 : 1+min(max(0,scrollOffset),25)/500,anchor:.top)
                        .padding(.bottom,8)
                }
                searchPill.padding(.horizontal,13).padding(.bottom,8)
                if current && store.archiveReady,!archivedOnly,
                   let searchID,let id=MaxContactMetadata.parseID(query) {
                    Button("Найти пользователя MAX по ID \(id)") {
                        if current && store.archiveReady { searchFocused=false;searchID(id) }
                    }
                        .font(.subheadline).padding(.horizontal,14).padding(.bottom,5)
                }
                if !archivedOnly { folderShelf.padding(.bottom,5) }
                if let issue=store.issue { issueView(issue) }
                if !store.archiveReady {
                    VStack(spacing:8) {
                        Text("Локальный архив недоступен. Список скрыт до загрузки настроек.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Повторить загрузку") { store.retryArchive(scope:scope) }
                            .disabled(!current)
                    }.padding(20)
                } else {
                    if !archivedOnly && !editing && selectedFolder == nil && query.isEmpty { specialRows }
                    if folderUnavailable {
                        Label("Папка MAX пока недоступна. Обновите список папок.",systemImage:"arrow.clockwise")
                            .font(.caption2).foregroundStyle(.secondary).padding(.horizontal,14).padding(.vertical,7)
                    } else if incompleteFolder {
                        Label("Некоторые правила этой папки пока не поддерживаются.",systemImage:"info.circle")
                            .font(.caption2).foregroundStyle(.secondary).padding(.horizontal,14).padding(.vertical,7)
                    }
                    LazyVStack(spacing:0) {
                        ForEach(visible) { row in
                            NativeChatListRowView(row:row,editing:editing,selected:selected.contains(row.id)) {
                                if editing { toggle(row.id) }
                                else if current && !row.protected && visible.contains(where:{ $0.id==row.id }) {
                                    searchFocused=false
                                    openChat(row.id)
                                }
                            }
                            .contextMenu { rowMenu(row) }
                            Divider().padding(.leading,editing ? 89 : 69)
                        }
                    }
                    if visible.isEmpty && !incompleteFolder && !folderUnavailable {
                        ContentUnavailableView(query.isEmpty ? "Нет чатов" : "Ничего не найдено",systemImage:"bubble.left.and.bubble.right")
                            .padding(.top,30)
                            .accessibilityIdentifier("native-chat-empty")
                    }
                }
            }.padding(.bottom,8)
        }.scrollDismissesKeyboard(.interactively)
    }

    private var listTitle: some View {
        ChatListCompactTitle(title:archivedOnly ? "Архив чатов":"Чаты",stories:archivedOnly ? []:stories,progress:collapse)
    }

    @ToolbarContentBuilder private var listToolbar:some ToolbarContent {
        ToolbarItem(placement:.topBarLeading) {
            if archivedOnly {
                Button("Чаты",systemImage:"chevron.left") {
                    guard current else { return }
                    searchFocused=false;archivedOnly=false;editing=false;selected.removeAll();query=""
                }.labelStyle(.iconOnly).disabled(!current)
                 .accessibilityIdentifier("native-chat-list-back")
            } else {
                editButton
            }
        }
        if #available(iOS 26.0,*),appearance == .oled {
            ToolbarItem(placement:.principal) {
                listTitle
            }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement:.principal) {
                listTitle
            }
        }
        ToolbarItemGroup(placement:.topBarTrailing) {
            if archivedOnly {
                editButton
            } else if !editing {
                Button("Новое сообщение",systemImage:"square.and.pencil") {
                    if current && store.archiveReady { searchFocused=false;newMessage=true }
                }.labelStyle(.iconOnly).disabled(!current || !store.archiveReady)
                 .accessibilityIdentifier("native-chat-compose")
                Menu {
                    Button("Обновить папки",systemImage:"arrow.clockwise") {
                        if current { Task { await store.refresh(scope:scope) } }
                    }.disabled(!current || store.busy)
                    extraMenu()
                } label:{ Image(systemName:"ellipsis.circle").accessibilityLabel("Меню") }
                 .disabled(!current)
            }
        }
    }

    private var editButton:some View {
        Button(editing ? "Готово":"Изм.") {
            guard current && store.archiveReady else { return }
            searchFocused=false;editing.toggle(); selected.removeAll()
        }
        .disabled(!current || !store.archiveReady)
        .accessibilityIdentifier("native-chat-list-edit")
    }

    private var newMessageSheet:some View {
        let localAction:(()->Void)? = current && store.archiveReady && openDeviceContacts != nil
            ? { pendingNewMessageRoute = .deviceContacts } : nil
        let lookupAction:((Int)->Void)? = current && store.archiveReady && searchID != nil
            ? { id in pendingNewMessageRoute = .lookup(id) } : nil
        return NativeNewMessageSheet(people:current && store.archiveReady ? people:[],
            openExisting:{ id in if current && store.archiveReady && !store.archived.contains(id) { pendingNewMessageRoute = .chat(id) } },
            openDeviceContacts:localAction,searchID:lookupAction)
    }

    private func finishNewMessageRoute() {
        let route = pendingNewMessageRoute
        pendingNewMessageRoute = nil
        guard current,store.archiveReady,let route else { return }
        switch route {
        case .chat(let id): if known.contains(id) && !store.archived.contains(id) { openChat(id) }
        case .lookup(let id): searchID?(id)
        case .deviceContacts: openDeviceContacts?()
        }
    }

    private var searchPill:some View {
        HStack(spacing:8) {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("Поиск по чатам или ID",text:$query).font(.subheadline)
                .focused($searchFocused)
                .accessibilityIdentifier("native-chat-search")
                .submitLabel(.search).onSubmit {
                    if current && store.archiveReady && !archivedOnly,let id=MaxContactMetadata.parseID(query) {
                        searchFocused=false;searchID?(id)
                    }
                }
            if !query.isEmpty {
                Button { if current { query="" } } label:{
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary).frame(width:44,height:44)
                }
                    .accessibilityLabel("Очистить поиск")
                    .accessibilityIdentifier("native-chat-search-clear")
            }
        }.padding(.horizontal,13).frame(minHeight:44)
            .background(appearance == .oled ? NativeListPalette.graphite : Color.primary.opacity(0.065),in:Capsule())
            .overlay {
                if appearance == .oled { Capsule().strokeBorder(NativeListPalette.outline,lineWidth:0.7).allowsHitTesting(false) }
            }
    }

    private var folderShelf:some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:5) {
                folderChip("Все",id:"native-folder-all",selected:selectedFolder==nil) {
                    if current && store.archiveReady { selectedFolder=nil; unreadOnly=false }
                }
                ForEach(visibleFolders) { folder in
                    folderChip(folder.title,id:"native-folder-\(folder.id)",selected:selectedFolder==folder.id) {
                        guard current && store.foldersVerified, store.snapshot?.folder(folder.id) == folder else { return }
                        selectedFolder=folder.id; unreadOnly=false
                    }
                    .contextMenu { folderMenu(folder) }
                }
                if store.busy {
                    ProgressView().frame(width:40,height:44)
                        .accessibilityLabel("Обновление папок MAX")
                }
            }.padding(.horizontal,13)
        }
    }

    private func folderChip(_ name:String,id:String,selected:Bool,action:@escaping()->Void)->some View {
        Button(action:action) {
            Text(name).font(.subheadline.weight(selected ? .semibold:.regular)).lineLimit(1)
                .padding(.horizontal,13).padding(.vertical,8)
                .background(selected ? (appearance == .oled ? NativeListPalette.graphite : Color.primary.opacity(0.12)):Color.clear,in:Capsule())
                .frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected:[])
         .accessibilityIdentifier(id).disabled(!current || !store.archiveReady)
    }

    @ViewBuilder private func folderMenu(_ folder:NativeServerFolder)->some View {
        Button(unreadOnly && selectedFolder==folder.id ? "Все сообщения":"Показать непрочитанные",systemImage:"line.3.horizontal.decrease") {
            guard current && store.foldersVerified,store.snapshot?.folder(folder.id)==folder else { return }
            if selectedFolder==folder.id { unreadOnly.toggle() }
            else { selectedFolder=folder.id; unreadOnly=true }
        }
        .disabled(!current || !store.foldersVerified)
    }

    private var specialRows:some View {
        VStack(spacing:0) {
            if store.archiveReady {
                Button {
                    guard current && store.archiveReady else { return }
                    searchFocused=false;archivedOnly=true;selectedFolder=nil;selected.removeAll();unreadOnly=false;query=""
                } label: {
                    HStack(spacing:10) {
                        Image(systemName:"archivebox").font(.system(size:16,weight:.medium)).frame(width:45,height:45)
                            .background(Color.primary.opacity(0.08),in:Circle())
                        VStack(alignment:.leading,spacing:3) {
                            Text("Архив чатов").font(.subheadline.weight(.semibold))
                            Text("На этом iPhone").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(store.archived.intersection(known).count)").font(.caption).foregroundStyle(.secondary)
                        Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }.padding(.horizontal,14).padding(.vertical,6).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Архив чатов")
                  .accessibilityValue(Text("На этом iPhone, \(store.archived.intersection(known).count)"))
                  .accessibilityIdentifier("native-chat-archive")
                Divider().padding(.leading,69)
            }
            if let openNotes {
                Button { if current && store.archiveReady { openNotes() } } label: {
                    HStack(spacing:10) {
                        Image(systemName:"bookmark.fill").font(.system(size:16,weight:.medium)).frame(width:45,height:45)
                            .background(Color.primary.opacity(0.08),in:Circle())
                        VStack(alignment:.leading,spacing:3) {
                            Text("Локальные заметки").font(.subheadline.weight(.semibold))
                            Text("Только на устройстве").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(.horizontal,14).padding(.vertical,6).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(ScreenshotFixture.active || !current)
                Divider().padding(.leading,69)
            }
        }
    }

    @ViewBuilder private func rowMenu(_ row:NativeListChatRow)->some View {
        if store.archiveReady && !row.protected {
            let already=store.archived.contains(row.id)
            Button(already ? "Вернуть из архива":"В архив на iPhone",
                   systemImage:already ? "archivebox.fill":"archivebox") {
                guard current,store.archived.contains(row.id)==already else { return }
                _=store.setArchived([row.id],value:!already,known:known,scope:scope)
            }
            .disabled(!current)
        }
    }
    private var bulkActions:some View {
        let eligible=selected.intersection(Set(visible.filter { !$0.protected }.map(\.id)))
        return HStack {
            Button(archivedOnly ? "Вернуть":"В архив на iPhone",systemImage:"archivebox") {
                if current && !eligible.isEmpty && eligible == selected,
                   store.setArchived(eligible,value:!archivedOnly,known:known,scope:scope) {
                    selected.removeAll();editing=false
                }
            }
            .accessibilityIdentifier("native-chat-list-archive-selection")
            .disabled(!current || eligible.isEmpty || eligible != selected || !store.archiveReady)
            Spacer()
        }.font(.caption).labelStyle(.titleAndIcon).padding(12)
            .background(appearance == .oled ? NativeListPalette.graphite : Color(uiColor:.systemBackground))
    }

    private func toggle(_ id:Int) {
        guard current,visible.contains(where:{ $0.id==id && !$0.protected }) else { return }
        if !selected.insert(id).inserted { selected.remove(id) }
    }
    private func issueView(_ issue:String)->some View {
        HStack {
            Text(issue).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Button("Закрыть") { store.clearIssue(scope:scope) }.font(.caption2)
        }.padding(.horizontal,14).padding(.vertical,8)
    }
}
