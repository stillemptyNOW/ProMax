import SwiftUI
import UIKit
import UserNotifications

private struct NativeHomeLease:Hashable {
    let connection:NativeChatListConnectionScope
    let store:NativeChatListStore.Scope
}
private struct NativeChatListRoute:Hashable {
    let chatID:Int
    let lease:NativeHomeLease
    var bookmark:BookmarkJump? = nil
}
private enum NativeHomeSheetKind:Hashable {
    case notes, push, deviceContacts, lookup(Int), storyArchive, bookmarks, maxLink(NativeMaxLink?)
}
private struct NativeHomeSheetRoute:Identifiable,Hashable {
    let kind:NativeHomeSheetKind
    let lease:NativeHomeLease
    var archivedLookupAcknowledged:Bool = false
    var id:Self { self }
}
private struct NativeHomeStoryRoute:Identifiable {
    let story:SavedStory
    let lease:NativeHomeLease
    var id:UUID { story.id }
}

@MainActor
struct NativeMaxHome: View {
    @EnvironmentObject private var session:MaxSession
    @EnvironmentObject private var protection:NativeAppProtection
    @Environment(\.scenePhase) private var phase
    @StateObject private var listStore=NativeChatListStore()
    @State private var activeConnection:NativeChatListConnectionScope?
    @State private var route:NativeChatListRoute?
    @State private var brandSuppressedLease:NativeHomeLease?
    @State private var search=""
    @State private var signOut=false
    @State private var pendingSignOut:NativeHomeLease?
    @State private var presentation:NativeHomeSheetRoute?
    @State private var pendingLink:(NativeHomeLease,NativeMaxLink.Target)?
    @State private var pendingBookmark:NativeChatListRoute?
    @State private var pendingArchivedLookup:NativeHomeSheetRoute?
    @State private var showLocalStories=false
    @State private var localStories:[SavedStory] = []
    @State private var localThumbnails:[UUID:UIImage] = [:]
    @State private var openedStory:NativeHomeStoryRoute?
    @State private var storyIssue=false
    @State private var alertRequest:UUID?
    // Synthetic UI tests never touch the device Keychain. Production only
    // uses this store through the current, verified root chat route.
    @State private var previewChatNotes:[String:String] = [:]
    private var chatNoteStore:NativeChatNoteStore {
        NativeChatNoteStore(read:{ key in
            if ScreenshotFixture.active { return previewChatNotes[key] }
            return try NativeChatNoteKeychain.read(key)
        },write:{ key,value in
            if ScreenshotFixture.active { previewChatNotes[key]=value; return }
            try NativeChatNoteKeychain.write(value,key:key)
        })
    }

    private func admitsChatNote(_ captured:NativeChatListRoute) -> Bool {
        // A queued editor callback must also respect the live root lock,
        // not just a home view whose disappearance may still be pending.
        let scope = NativeAppProtectionPolicy.Scope(owner:captured.lease.connection.owner,
                                                     generation:captured.lease.connection.generation)
        return protection.permits(scope,active:phase == .active) &&
            phase == .active && route == captured && presentation == nil &&
            isCurrent(captured.lease) && listStore.archiveReady && session.chats[captured.chatID] != nil
    }
    @AppStorage("max.alerts") private var alerts=false

    private var validLease:NativeHomeLease? {
        guard let live=session.chatListConnectionScope,live==activeConnection,
              let scope=listStore.scope else { return nil }
        return NativeHomeLease(connection:live,store:scope)
    }
    private func isCurrent(_ lease:NativeHomeLease) -> Bool { validLease == lease }

    private var rows:[NativeListChatRow] {
        guard validLease != nil,listStore.archiveReady else { return [] }
        return session.chats.values.sorted {
            $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time
        }.map { chat in
            let time = MaxReadReceiptPolicy.mark(chat.time).map { Date(timeIntervalSince1970:Double($0)/1000) }
            // Current preview comes exclusively from MaxSession, including
            // V3's remove-only reconciliation. No second preview cache.
            // There is no verified cross-route chat-lock integration; never
            // invent a protected state or a server avatar from a name.
            return NativeListChatRow(id:chat.id,title:chat.title,
                peerID:chat.knownMetadata.contains(.peer) ? chat.peer:nil,
                preview:chat.preview.isEmpty ? nil:chat.preview,time:time,
                unread:chat.knownMetadata.contains(.unread) && chat.unread >= 0 ? chat.unread:nil,
                muted:chat.knownMetadata.contains(.muted) ? chat.muted:nil,
                kind:chat.kind,protected:false)
        }
    }

    private var people:[NativeListPerson] {
        guard validLease != nil,listStore.archiveReady else { return [] }
        var seen=Set<Int>()
        return rows.compactMap { chat in
            // Known exact dialog peers only. The local archive stays hidden
            // in the new-message list/search as well as ordinary folders.
            guard !listStore.archived.contains(chat.id),chat.kind == .dialog,
                  let peer=chat.peerID,peer > 0,peer != session.account,
                  seen.insert(peer).inserted else { return nil }
            return NativeListPerson(id:peer,name:session.names[peer] ?? chat.title,
                                    existingChatID:chat.id,lastSeen:nil)
        }
    }

    private var storyTiles:[NativeListStory] {
        guard let lease=validLease,showLocalStories,phase == .active,!ScreenshotFixture.active else { return [] }
        return localStories.map { story in
            NativeListStory(id:story.id.uuidString,
                name:localStories.count == 1 ? "Моя история":story.added.formatted(date:.omitted,time:.shortened),
                local:true,thumbnail:localThumbnails[story.id],open:{
                    guard isCurrent(lease),showLocalStories,phase == .active,
                          localStories.contains(where:{$0.id==story.id}) else { return }
                    openedStory=NativeHomeStoryRoute(story:story,lease:lease)
                })
        }
    }

    private var showsRootBrand:Bool {
        guard let lease=validLease,listStore.archiveReady,route == nil else { return false }
        return brandSuppressedLease != lease
    }

    var body:some View {
        // The app owns this small safe-area sibling, above the real native
        // navigation stack. No overlay, no system Island or status-bar art.
        // Keep the NavigationStack mounted at all times so pushing a chat
        // cannot replace its identity or lose its real back-stack.
        VStack(spacing:0) {
            if showsRootBrand {
                HStack(spacing:0) {
                    Spacer(minLength:0)
                    ProMaxBrandCapsule()
                    Spacer(minLength:0)
                }.padding(.vertical,4)
            }
            NavigationStack {
                homeContent
                .navigationDestination(item:$route) { route in
                    Group {
                        if isCurrent(route.lease),listStore.archiveReady,let chat=session.chats[route.chatID] {
                            MaxConversation(chat:chat,bookmarkJump:route.bookmark,
                                chatNoteAdmission:{ admitsChatNote(route) },chatNoteStore:chatNoteStore)
                                .id(route.chatID)
                                .environment(\.reviewMaxLink, { link in
                                    guard phase == .active,self.route == route,presentation == nil else { return }
                                    present(.maxLink(link),lease:route.lease)
                                })
                        } else {
                            ContentUnavailableView("Подключение изменилось",systemImage:"lock")
                        }
                    }
                    // The retained list root and destination agree while pushed,
                    // including a stale-route placeholder and nested profile.
                    .toolbar(.hidden,for:.tabBar)
                }
                .confirmLocalSessionRemoval($signOut) {
                    guard let lease=pendingSignOut,isCurrent(lease) else { pendingSignOut=nil;return }
                    pendingSignOut=nil
                    session.clear()
                    resetPresentation()
                }
            }
        }
        .task(id:session.chatListConnectionScope) {
            await configure(for:session.chatListConnectionScope)
        }
        .onChange(of:session.chatListConnectionScope) { _,next in
            if next != activeConnection { resetPresentation() }
        }
        .onChange(of:session.chatFolderRevision) { _,_ in
            if let lease=validLease {
                Task { await listStore.refresh(scope:lease.store) }
            }
        }
        .onChange(of:phase) { _,next in
            if next != .active {
                pendingLink=nil
                if case .maxLink? = presentation?.kind { presentation=nil }
            }
            if next == .active && showLocalStories { reloadLocalStories() }
            else if next != .active { localThumbnails.removeAll();openedStory=nil }
        }
        .sheet(item:$presentation,onDismiss:finishHomeSheet) { route in
            sheetContent(route).proMaxPresentation()
        }
        .confirmationDialog("Диалог находится в локальном архиве",isPresented:Binding(
            get:{ pendingArchivedLookup != nil },set:{ if !$0 { pendingArchivedLookup=nil } }),
            titleVisibility:.visible,presenting:pendingArchivedLookup) { captured in
                Button("Открыть профиль MAX") {
                    guard isCurrent(captured.lease),listStore.archiveReady,
                          case .lookup(let id)=captured.kind,id > 0 else { return }
                    pendingArchivedLookup=nil
                    Task { @MainActor in
                        await Task.yield()
                        guard isCurrent(captured.lease),listStore.archiveReady,
                              presentation == nil,pendingArchivedLookup == nil else { return }
                        presentation=NativeHomeSheetRoute(kind:captured.kind,lease:captured.lease,
                                                          archivedLookupAcknowledged:true)
                    }
                }
                Button("Отмена",role:.cancel) {}
            } message:{ _ in
                Text("Профиль и чат можно открыть по вашему выбору. Диалог останется в архиве на этом iPhone; архив не блокирует доступ.")
            }
        .fullScreenCover(item:$openedStory,onDismiss:reloadLocalStories) { route in
            if isCurrent(route.lease),showLocalStories,phase == .active {
                StoryReader(story:route.story,changed:{ changed in
                    guard isCurrent(route.lease),showLocalStories else { return }
                    if let index=localStories.firstIndex(where:{ $0.id==changed.id }) { localStories[index]=changed }
                })
            } else {
                ContentUnavailableView("История недоступна",systemImage:"lock")
            }
        }
        .alert("Локальные истории недоступны",isPresented:$storyIssue) { Button("Закрыть",role:.cancel) {} }
        .alert("ProMax",isPresented:Binding(get:{ session.issue != nil },set:{ if !$0 { session.issue=nil } })) {
            Button("Закрыть") { session.issue=nil }
        } message:{ Text(session.issue ?? "") }
    }

    @ViewBuilder private var homeContent:some View {
        if let lease=validLease {
            chatList(lease:lease)
        } else {
            VStack(spacing:8) {
                if session.stage == .ready {
                    ProgressView("Подготовка списка чатов…")
                } else {
                    ContentUnavailableView("Нет подключения",systemImage:"wifi.slash")
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).proMaxCanvas()
        }
    }

    private func chatList(lease:NativeHomeLease) -> some View {
        let localContacts:(()->Void)? = ScreenshotFixture.active ? nil : {
            present(.deviceContacts,lease:lease)
        }
        return NativeChatListContent(store:listStore,query:$search,scope:lease.store,rows:rows,people:people,
            stories:storyTiles,navigationPushed:route != nil,
            openChat:{ id in openChat(id,lease:lease) },
            openNotes:{ present(.notes,lease:lease) },
            openDeviceContacts:localContacts,
            searchID:{ id in present(.lookup(id),lease:lease) },
            refreshChats:{ await refreshChats(lease:lease) },
            brandSuppressionChanged:{ hidden in
                guard isCurrent(lease) else { return }
                if hidden { brandSuppressedLease=lease }
                else if brandSuppressedLease == lease { brandSuppressedLease=nil }
            }) {
                extraMenu(lease:lease)
            }
            .id(lease)
    }

    @ViewBuilder private func sheetContent(_ route:NativeHomeSheetRoute) -> some View {
        if isCurrent(route.lease),listStore.archiveReady {
            switch route.kind {
            case .lookup(let id):
                if isArchivedPeer(id,lease:route.lease) && !route.archivedLookupAcknowledged {
                    ContentUnavailableView("Диалог в локальном архиве",systemImage:"archivebox")
                } else {
                    MaxContactLookupSheet(id:id,scope:route.lease.connection)
                        .safeAreaInset(edge:.bottom,spacing:0) {
                            if isArchivedPeer(id,lease:route.lease) {
                                Label("Диалог в архиве на iPhone",systemImage:"archivebox")
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .frame(maxWidth:.infinity).padding(10).proMaxCanvas()
                                    .accessibilityIdentifier("native-archived-lookup-warning")
                            }
                        }
                }
            case .maxLink(let seed):
                NativeMaxLinkSheet(seed:seed,resolve:{ resolveLink($0,lease:route.lease) }) { target in
                    guard presentation == route,phase == .active,
                          resolveLink(target.link,lease:route.lease) == target else { return }
                    pendingLink=(route.lease,target)
                    presentation=nil
                }
            case .bookmarks:
                let owner=BookmarkLease(owner:route.lease.connection.owner,generation:route.lease.connection.generation)
                MessageBookmarkList(lease:owner,visibleChats:Set(session.chats.keys).subtracting(listStore.archived)) { jump in
                    guard presentation == route,phase == .active,isCurrent(route.lease),listStore.archiveReady,
                          jump.lease == owner,!listStore.archived.contains(jump.ref.chat),
                          session.chats[jump.ref.chat] != nil,session.bookmarkStillSaved(jump) else { return }
                    pendingBookmark=NativeChatListRoute(chatID:jump.ref.chat,lease:route.lease,bookmark:jump)
                    presentation=nil
                }
            case .notes:
                if !ScreenshotFixture.active { ChatsView() }
            case .push:
                if !ScreenshotFixture.active { PushSetup() }
            case .deviceContacts:
                if !ScreenshotFixture.active { PeopleView() }
            case .storyArchive:
                if !ScreenshotFixture.active {
                    NavigationStack {
                        StoryArchive()
                            .toolbar {
                                ToolbarItem(placement:.cancellationAction) {
                                    Button("Закрыть") {
                                        if presentation == route { presentation=nil }
                                    }
                                }
                            }
                    }
                }
            }
        } else {
            ContentUnavailableView("Подключение изменилось",systemImage:"lock")
        }
    }

    private func isArchivedPeer(_ id:Int,lease:NativeHomeLease) -> Bool {
        guard isCurrent(lease),listStore.archiveReady,id > 0 else { return false }
        return session.chats.values.contains {
            $0.knownMetadata.contains(.peer) && $0.peer == id && listStore.archived.contains($0.id)
        }
    }

    private func present(_ kind:NativeHomeSheetKind,lease:NativeHomeLease) {
        guard isCurrent(lease),listStore.archiveReady else { return }
        let route=NativeHomeSheetRoute(kind:kind,lease:lease)
        switch kind {
        case .bookmarks: break // fixture reads only its own in-memory index
        case .lookup(let id):
            guard id > 0 else { return }
            // The archive is a local list decision, not a security lock.
            // An explicit numeric directory lookup is still allowed, but
            // accessing a known archived dialog via profile is deliberate.
            if isArchivedPeer(id,lease:lease) {
                pendingArchivedLookup=route
                return
            }
        default:
            guard !ScreenshotFixture.active else { return }
        }
        presentation=route
    }

    @ViewBuilder private func extraMenu(lease:NativeHomeLease)->some View {
        Button("Открыть ссылку MAX",systemImage:"link") { present(.maxLink(nil),lease:lease) }
            .disabled(phase != .active || !isCurrent(lease) || !listStore.archiveReady || ScreenshotFixture.active)
            .accessibilityIdentifier("open-max-link")
        Button("Закладки сообщений",systemImage:"bookmark") { present(.bookmarks,lease:lease) }
            .disabled(phase != .active || !isCurrent(lease) || !listStore.archiveReady)
            .accessibilityIdentifier("open-message-bookmarks")
        Button("Локальные заметки") { present(.notes,lease:lease) }
            .disabled(!isCurrent(lease) || !listStore.archiveReady || ScreenshotFixture.active)
        Button("Архив локальных историй") { present(.storyArchive,lease:lease) }
            .disabled(!isCurrent(lease) || !listStore.archiveReady || ScreenshotFixture.active)
        Button(showLocalStories ? "Скрыть локальные истории":"Показать локальные истории") {
            guard isCurrent(lease),listStore.archiveReady,!ScreenshotFixture.active else { return }
            showLocalStories.toggle()
            reloadLocalStories()
        }.disabled(!isCurrent(lease) || !listStore.archiveReady || ScreenshotFixture.active)
        Button("Web Push для закрытого приложения") { present(.push,lease:lease) }
            .disabled(!isCurrent(lease) || !listStore.archiveReady || ScreenshotFixture.active)
        Button(alerts ? "Отключить оповещения":"Оповещения при подключении") {
            guard isCurrent(lease),!ScreenshotFixture.active,alertRequest == nil else { return }
            if alerts { alerts=false; return }
            let ticket=UUID()
            alertRequest=ticket
            Task { @MainActor in
                let granted=try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                guard alertRequest == ticket else { return }
                alertRequest=nil
                guard isCurrent(lease),!Task.isCancelled else { return }
                if granted == true { alerts=true }
                else if session.issue == nil {
                    session.issue = granted == false
                        ? "Уведомления запрещены. Разрешите их в настройках iPhone для ProMax и повторите включение."
                        : "Не удалось запросить разрешение на уведомления. Повторите попытку."
                }
            }
        }.disabled(!isCurrent(lease) || ScreenshotFixture.active || alertRequest != nil)
        Button("Удалить сессию с устройства",role:.destructive) {
            guard isCurrent(lease),!session.busy else { return }
            pendingSignOut=lease;signOut=true
        }.disabled(!isCurrent(lease) || session.busy)
    }

    private func configure(for connection:NativeChatListConnectionScope?) async {
        // A cancelled older .task must never clear a newer account's store.
        guard !Task.isCancelled,connection == session.chatListConnectionScope else { return }
        if activeConnection != connection { resetPresentation() }
        guard let connection else {
            activeConnection=nil
            listStore.configure(owner:nil,transport:nil)
            return
        }
        if activeConnection != connection || listStore.scope == nil {
            listStore.configure(owner:connection.owner,transport:{ [weak session] opcode,payload in
                guard let session else { throw WireError.disconnected }
                return try await session.requestNativeFolder(opcode,payload:payload,scope:connection)
            },fixtureArchive:ScreenshotFixture.nativeListArchiveIDs,current:{ [weak session] in
                session?.chatListConnectionScope == connection
            },knownChatIDs:{ [weak session] in
                guard let session,session.chatListConnectionScope == connection else { return [] }
                return Set(session.chats.keys)
            })
            activeConnection=connection
        }
        guard let lease=validLease else { return }
        await listStore.refresh(scope:lease.store)
    }

    private func resolveLink(_ link:NativeMaxLink,lease:NativeHomeLease) -> NativeMaxLink.Target? {
        guard isCurrent(lease),listStore.archiveReady,!ScreenshotFixture.active else { return nil }
        return link.resolve(in:session.chats,connection:session.chatListConnectionScope,archived:listStore.archived)
    }

    private func finishHomeSheet() {
        defer { reloadLocalStories() }
        if let (lease,target)=pendingLink {
            pendingLink=nil
            guard phase == .active,presentation == nil,isCurrent(lease) else { return }
            guard resolveLink(target.link,lease:lease) == target else {
                session.issue="Канал больше недоступен."
                return
            }
            openChat(target.chat,lease:lease)
            return
        }
        guard let candidate=pendingBookmark else { return }
        pendingBookmark=nil
        guard phase == .active,route == nil,presentation == nil,isCurrent(candidate.lease),listStore.archiveReady,
              !listStore.archived.contains(candidate.chatID),session.chats[candidate.chatID] != nil,
              let jump=candidate.bookmark,session.bookmarkStillSaved(jump) else { return }
        // Use the ordinary room route, including any chat gate on that route.
        route=candidate
    }

    private func openChat(_ id:Int,lease:NativeHomeLease) {
        guard isCurrent(lease),listStore.archiveReady,session.chats[id] != nil else { return }
        route=NativeChatListRoute(chatID:id,lease:lease)
    }

    private func refreshChats(lease:NativeHomeLease) async {
        guard isCurrent(lease),!ScreenshotFixture.active else { return }
        await session.authenticate()
        // The new connection's .task configures a fresh folder scope.
    }

    private func resetPresentation() {
        alertRequest=nil
        pendingLink=nil;route=nil;brandSuppressedLease=nil;pendingBookmark=nil;search="";signOut=false;pendingSignOut=nil;presentation=nil;pendingArchivedLookup=nil
        showLocalStories=false;openedStory=nil;localStories=[];localThumbnails=[:];storyIssue=false
    }

    private func reloadLocalStories() {
        // Device-only photos are private, not MAX profiles/stories. Load
        // thumbnails ONLY after this session's explicit shelf opt-in.
        guard showLocalStories,validLease != nil,listStore.archiveReady,phase == .active,!ScreenshotFixture.active else {
            localStories=[];localThumbnails=[:];return
        }
        do {
            let loaded=try SavedStory.load()
            let now=Date()
            localStories=Array(loaded.items.filter { $0.isActive(at:now) }.prefix(8))
            localThumbnails=Dictionary(uniqueKeysWithValues:localStories.compactMap { story in
                guard let image=UIImage(contentsOfFile:story.preview.path) else { return nil }
                return (story.id,image)
            })
            if loaded.incomplete { storyIssue=true }
        } catch { localStories=[];localThumbnails=[:];storyIssue=true }
    }
}
