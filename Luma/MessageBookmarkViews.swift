import SwiftUI

@MainActor
extension MaxSession {
    var bookmarkLease: BookmarkLease? {
        chatListConnectionScope.map { BookmarkLease(owner:$0.owner,generation:$0.generation) }
    }
    private var bookmarkIndex: MessageBookmarkIndex {
        #if DEBUG
        if fixture != nil {
            return MessageBookmarkIndex(read:{ self.bookmarkFixture[$0] },
                                        write:{ self.bookmarkFixture[$0] = $1 })
        }
        #endif
        return MessageBookmarkIndex.localFiles {
            try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                        appropriateFor:nil,create:true)
        }
    }

    func saveBookmark(_ target: MessageAction) throws {
        let captured = BookmarkLease(owner:target.room.account,generation:target.room.generation)
        guard bookmarkLease == captured, accepts(target) else { throw MessageBookmarkIndex.Failure.stale }
        let ref = MessageBookmark(chat:target.room.chat,message:target.id,time:target.message.time)
        try bookmarkIndex.set(true,ref,lease:captured,current:{ self.bookmarkLease })
    }

    func savedBookmarks(_ lease: BookmarkLease) throws -> [MessageBookmark] {
        try bookmarkIndex.list(lease,current:{ self.bookmarkLease })
    }
    func forgetBookmark(_ ref: MessageBookmark,lease: BookmarkLease) throws {
        try bookmarkIndex.set(false,ref,lease:lease,current:{ self.bookmarkLease })
    }
    func clearBookmarks(_ lease: BookmarkLease) throws {
        try bookmarkIndex.removeAll(lease,current:{ self.bookmarkLease })
    }

    func bookmarkStillSaved(_ jump: BookmarkJump) -> Bool {
        (try? savedBookmarks(jump.lease).contains(jump.ref)) == true
    }
}

struct MessageBookmarkList: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let lease: BookmarkLease
    let visibleChats: Set<Int>
    let open: (BookmarkJump) -> Void
    @State private var refs: [MessageBookmark] = []
    @State private var failed = false
    @State private var clear = false

    private var current: Bool { phase == .active && session.bookmarkLease == lease }
    private var visible: [MessageBookmark] {
        current ? refs.filter { visibleChats.contains($0.chat) && session.chats[$0.chat] != nil } : []
    }
    private func reload() {
        guard current else { refs = []; return }
        do { refs = try session.savedBookmarks(lease); failed = false }
        catch { refs = []; failed = true }
    }
    var body: some View {
        NavigationStack {
            List {
                if !current {
                    ContentUnavailableView("Закладки скрыты",systemImage:"lock")
                } else if failed {
                    ContentUnavailableView("Не удалось открыть закладки",systemImage:"exclamationmark.triangle")
                    Button("Повторить") { reload() }
                } else if visible.isEmpty {
                    ContentUnavailableView("Нет видимых закладок",systemImage:"bookmark",
                        description:Text("Удерживайте сообщение в чате и выберите «В закладки». Закладки из архива здесь не показываются."))
                } else {
                    Section {
                        ForEach(visible) { ref in
                            Button {
                                let jump = BookmarkJump(lease:lease,ref:ref)
                                guard current, visibleChats.contains(ref.chat),session.chats[ref.chat] != nil,
                                      session.bookmarkStillSaved(jump) else { reload(); return }
                                open(jump)
                            } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(session.chats[ref.chat]?.title ?? "Чат").font(.headline)
                                    Text(Date(timeIntervalSince1970:Double(ref.time)/1000).formatted(date:.abbreviated,time:.shortened))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }.accessibilityIdentifier("bookmark-\(ref.chat)-\(ref.message)")
                             .swipeActions { Button("Убрать",role:.destructive) { remove(ref) } }
                             .accessibilityAction(named:"Убрать закладку") { remove(ref) }
                        }
                    } footer: {
                        Text("На этом iPhone сохраняется ссылка на сообщение, а не его текст. Если сообщение недоступно, копии здесь не будет.")
                    }
                }
            }
            .navigationTitle("Закладки").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Закрыть") { dismiss() } }
                if current && (failed || !refs.isEmpty) {
                    ToolbarItem(placement:.topBarTrailing) {
                        Button("Очистить",role:.destructive) { clear = true }
                    }
                }
            }
            .confirmationDialog("Удалить все закладки этого аккаунта, включая архивные?",isPresented:$clear,titleVisibility:.visible) {
                Button("Удалить закладки",role:.destructive) {
                    guard current else { return }
                    do { try session.clearBookmarks(lease); reload() } catch { failed = true }
                }
            }
        }
        .onAppear { reload() }
        .onChange(of:current) { _,_ in reload() }
    }
    private func remove(_ ref: MessageBookmark) {
        guard current else { return }
        do { try session.forgetBookmark(ref,lease:lease); reload() } catch { failed = true }
    }
}
