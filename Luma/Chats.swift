import SwiftUI
import UIKit

private struct ProMaxReadReceipt: Codable, Identifiable {
    let id: String
    let name: String
    let avatar: Data?
    let readAt: Date
}

private struct ProMaxNote: Codable, Identifiable {
    var id = UUID()
    var created = Date()
    var text: String
    var replyID: UUID?
    var original: String?
    var reaction: String?
    var forwarded = false
    var sourceTitle: String?
    var receipts: [ProMaxReadReceipt]?
}

private struct ProMaxThread: Codable, Identifiable {
    var id = UUID()
    var title: String
    var modified = Date()
    var notes: [ProMaxNote] = []
    var pinnedID: UUID?
    var favorites: Bool?
    var started: Bool?
    var isNew: Bool { started != true && notes.isEmpty && favorites != true }

    func note(_ id: UUID?) -> ProMaxNote? {
        notes.first { $0.id == id }
    }
}

@MainActor
private final class ProMaxNotebook: ObservableObject {
    @Published private(set) var threads: [ProMaxThread] = []
    @Published var problem: String?
    private var loaded = false
    private let file = URL.applicationSupportDirectory.appending(path: "ProMaxChats.json")

    init() {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: file.path) {
                threads = try JSONDecoder().decode([ProMaxThread].self, from: Data(contentsOf: file))
            }
            loaded = true
        } catch {
            problem = "Не удалось открыть чаты. Существующие данные сохранены. Попробуйте перезапустить приложение."
        }
    }

    @discardableResult
    func save(_ updated: [ProMaxThread]) -> Bool {
        guard loaded else {
            problem = "Хранилище недоступно. Попробуйте перезапустить приложение."
            return false
        }
        do {
            let data = try JSONEncoder().encode(updated)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            threads = updated
            return true
        } catch {
            problem = "Не удалось сохранить изменения. Проверьте свободное место на устройстве."
            return false
        }
    }

    @discardableResult
    func change(_ id: UUID, _ action: (inout ProMaxThread) -> Void) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return false }
        var updated = threads
        var item = updated.remove(at: index)
        if !item.notes.isEmpty { item.started = true }
        action(&item)
        if !item.notes.isEmpty { item.started = true }
        item.modified = Date()
        updated.insert(item, at: 0)
        return save(updated)
    }

    func bookmark(_ text: String) {
        let note = ProMaxNote(text: text)
        if let favorite = threads.first(where: { $0.favorites == true }) {
            change(favorite.id) { $0.notes.append(note) }
        } else {
            save([ProMaxThread(title: "Избранное", notes: [note], favorites: true)] + threads)
        }
    }
}

struct ChatsView: View {
    @StateObject private var book = ProMaxNotebook()
    @State private var path: [UUID] = []
    @State private var query = ""
    @State private var creating = false
    @State private var title = ""
    @State private var deleting: ProMaxThread?
    @State private var target: UUID?

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func match(_ thread: ProMaxThread) -> ProMaxNote? {
        guard !search.isEmpty else { return nil }
        return thread.notes.last { $0.text.localizedCaseInsensitiveContains(search) }
    }

    private var results: [ProMaxThread] {
        book.threads.filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || match($0) != nil
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if book.threads.isEmpty {
                    ContentUnavailableView {
                        Label("Ваши чаты", systemImage: "bubble.left.and.bubble.right")
                            .symbolRenderingMode(.hierarchical).foregroundStyle(.indigo)
                    } description: {
                        Text("Создайте чат для заметок. Записи хранятся на этом устройстве.")
                    } actions: {
                        Button("Создать чат") { creating = true }
                            .buttonStyle(.borderedProminent).tint(.indigo)
                    }
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    List {
                        Section {
                            ForEach(results) { item in
                                let hit = match(item)
                                Button {
                                    target = hit?.id
                                    path.append(item.id)
                                } label: {
                                    threadRow(item, preview: hit ?? item.notes.last)
                                }
                                .buttonStyle(.plain)
                                .swipeActions(allowsFullSwipe: false) {
                                    Button(role: .destructive) { deleting = item } label: {
                                        Label("Удалить", systemImage: "trash")
                                    }
                                }
                            }
                        } footer: {
                            Label("Только на этом устройстве", systemImage: "iphone")
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Локальные заметки")
            .searchable(text: $query, prompt: "Чаты и заметки")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { creating = true } label: {
                        Label("Создать чат", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ProMaxThreadView(book: book, id: id, target: target)
            }
            .alert("Новый чат", isPresented: $creating) {
                TextField("Название", text: $title)
                Button("Отмена", role: .cancel) { title = "" }
                Button("Создать") {
                    let item = ProMaxThread(title: title.trimmingCharacters(in: .whitespacesAndNewlines))
                    if book.save([item] + book.threads) {
                        query = ""
                        title = ""
                        target = nil
                        path.append(item.id)
                    }
                }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("Заметки остаются на устройстве и не отправляются в MAX.")
            }
            .alert("Удалить чат?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { item in
                Button("Удалить", role: .destructive) {
                    book.save(book.threads.filter { $0.id != item.id })
                }
                Button("Отмена", role: .cancel) {}
            } message: { item in
                Text("Все записи в чате «\(item.title)» будут удалены.")
            }
        }
        .tint(.indigo)
        .alert("Локальные чаты", isPresented: Binding(
            get: { book.problem != nil }, set: { if !$0 { book.problem = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(book.problem ?? "") }
    }

    private func threadRow(_ item: ProMaxThread, preview: ProMaxNote?) -> some View {
        HStack(spacing: 12) {
            Group {
                if item.favorites == true { Image(systemName: "bookmark.fill") }
                else { Text(String(item.title.prefix(1)).uppercased()) }
            }
                .font(.title2.bold()).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(.indigo.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.title).font(.headline).lineLimit(1)
                    Spacer()
                    if Calendar.current.isDateInToday(item.modified) {
                        Text(item.modified, style: .time).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(item.modified, format: .dateTime.day().month()).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(preview?.text ?? "Пока нет записей")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
    }
}

private struct ProMaxThreadView: View {
    @ObservedObject var book: ProMaxNotebook
    let id: UUID
    let target: UUID?
    @AppStorage("showGreeting") private var greeting = false
    @AppStorage("confirmFirst") private var protect = true
    @Environment(\.dismiss) private var dismiss
    @State private var ask = false
    @State private var destinationID: UUID?
    @State private var studio = false
    @State private var draft = ""
    @State private var savedDraft = ""
    @State private var reply: UUID?
    @State private var editing: UUID?
    @State private var menu: ProMaxNote?
    @State private var forwarding: ProMaxNote?
    @State private var withoutAuthor = false
    @State private var showingReaders = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectingText: ProMaxNote?
    @State private var selection: Set<UUID> = []
    @State private var pendingDeletion: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceDeletionMotion
    @Environment(\.scenePhase) private var deletionScene
    @State private var deletionBatch = ConfirmedDeletionBatch<UUID>()
    @State private var deletionFrames: [UUID: CGRect] = [:]
    @State private var deletionViewport = CGSize.zero
    @State private var deletionDust: DeletionDustBatch?
    @State private var moreReactions = false
    @State private var highlighted: UUID?
    @FocusState private var focused: Bool
    @State private var searching = false
    @State private var phrase = ""
    @State private var filterDate: Date?
    @State private var calendarDay = Date()
    @State private var calendarShown = false
    @State private var listShown = false
    @State private var jumpID = UUID()
    @FocusState private var searchFocused: Bool

    private var thread: ProMaxThread? { book.threads.first { $0.id == id } }
    private var deletionSpace: String { "local-deletion-" + id.uuidString }
    private var deletionVisible: Bool {
        deletionScene == .active && UIApplication.shared.applicationState == .active
    }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                for i in 1...150 {
                    let x = CGFloat((i * 331) % 997) / 997 * size.width
                    let y = CGFloat((i * i * 31) % 991) / 991 * size.height
                    let r = CGFloat(i % 4 + 1) * 0.45
                    ctx.fill(Path(ellipseIn: CGRect(x:x,y:y,width:r,height:r)), with: .color(.white.opacity(Double(i % 7 + 1) / 11)))
                }
            }.background(.black).ignoresSafeArea().allowsHitTesting(false)
            if let thread {
                timeline(thread)
                    .accessibilityHidden(menu != nil)
                if let menu {
                    contextPanel(menu, in: thread).transition(.opacity)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .sheet(isPresented: $studio) { NavigationStack { VoiceStudio() } }
        .alert("Сохранить первое сообщение в чате «\(thread?.title ?? "")»?", isPresented: $ask) {
            Button("Сохранить") { submit() }
            Button("Отмена", role: .cancel) {}
        } message: { Text(String(trimmed.prefix(160))) }
        .sheet(item: $selectingText) { note in
            NavigationStack {
                ProMaxTextSelection(value: note.text).padding()
                    .navigationTitle("Выбрать текст")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        Button("Готово") { selectingText = nil }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $forwarding) { note in
            NavigationStack {
                List(book.threads) { destination in
                    Button {
                        if protect && destination.isNew { destinationID = destination.id }
                        else { forward(note, to: destination.id) }
                    } label: {
                        Label(destination.title, systemImage: "bubble.left")
                    }
                }
                .alert("Переслать в новый чат?", isPresented: Binding(get: { destinationID != nil },set: { if !$0 { destinationID = nil } }), presenting: destinationID) { id in
                    Button("Переслать") { forward(note, to: id) }
                    Button("Отмена",role:.cancel) {}
                } message: { id in Text(book.threads.first(where: { $0.id == id })?.title ?? "") }
                .navigationTitle("Переслать в локальный чат")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Отмена") { forwarding = nil } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Удалить выбранные записи?", isPresented: Binding(
            get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion.removeAll() } }
        ), presenting: pendingDeletion) { ids in
            Button("Удалить", role: .destructive) { deleteConfirmedNotes(ids) }
            Button("Отмена", role: .cancel) {}
        } message: { ids in
            Text("Количество записей: \(ids.count). Это действие нельзя отменить.")
        }
        .task(id: deletionDust?.id) {
            guard let batch = deletionDust else { return }
            do { try await Task.sleep(for: .milliseconds(460)) } catch { return }
            if !Task.isCancelled, deletionDust?.id == batch.id { deletionDust = nil }
        }
        .onChange(of: deletionScene) { _, phase in
            if phase != .active { deletionDust = nil }
        }
        .onChange(of: reduceDeletionMotion) { _, reduced in
            if reduced { deletionDust = nil }
        }
        .onChange(of: id) { _, _ in
            deletionDust = nil
            deletionFrames = [:]
            deletionViewport = .zero
            selection.removeAll()
            pendingDeletion.removeAll()
            deletionBatch.cancel()
        }
        .onDisappear {
            deletionDust = nil
            deletionFrames = [:]
            deletionViewport = .zero
            deletionBatch.cancel()
        }
    }

    private func deleteConfirmedNotes(_ ids: Set<UUID>) {
        guard let thread, !ids.isEmpty else { return }
        let scope = ConfirmedDeletionScope.localNotes(thread: id)
        let ownNotes = Set(thread.notes.map(\.id))
        guard let ticket = deletionBatch.confirm(scope: scope, requested: ids, eligibleOwnRows: ownNotes) else {
            book.problem = "Состав выбранных записей изменился. Выберите их ещё раз."
            selection.formIntersection(ownNotes)
            return
        }
        let visible = deletionVisible
        let animation: Animation? = visible ? .easeInOut(duration: reduceDeletionMotion ? 0.18 : DeletionDustBatch.duration) : nil
        // Capture geometry before publishing the durable deletion, never text or images.
        let frames = deletionFrames
        let viewport = CGRect(origin: .zero, size: deletionViewport)
        withAnimation(animation) {
            let saved = book.change(id) { item in
                item.notes.removeAll { ids.contains($0.id) }
                if let pinned = item.pinnedID, ids.contains(pinned) { item.pinnedID = nil }
            }
            guard let result = deletionBatch.finish(ticket, successful: saved ? ids : [],
                                                    currentScope: scope, visible: visible && deletionVisible),
                  !result.removed.isEmpty else { return }
            deletionDust = reduceDeletionMotion ? nil : DeletionDustBatch.make(
                confirmed: result.animate, frames: frames, viewport: viewport
            )
            selection.subtract(result.removed)
            if let editing, result.removed.contains(editing) { cancelEdit() }
            if let reply, result.removed.contains(reply) { self.reply = nil }
            if let highlighted, result.removed.contains(highlighted) { self.highlighted = nil }
        }
    }

    private func forward(_ note: ProMaxNote, to dest: UUID) {
        if book.change(dest, { $0.notes.append(ProMaxNote(text: note.text, forwarded: !withoutAuthor, sourceTitle: withoutAuthor ? nil : thread?.title)) }) { forwarding = nil }
    }

    private func header(_ item: ProMaxThread) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName:"chevron.left").font(.title2).frame(width:44,height:44).background(.thinMaterial,in: Circle())
            }.accessibilityLabel("Назад")
            Spacer(minLength: 0)
            if selection.isEmpty {
                Button { focused = false; searching = true } label: {
                    VStack(spacing:1) {
                        Text(item.title).bold().lineLimit(1)
                        Text("Локальный чат · Поиск").font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal,16).frame(minHeight:44).chatGlass()
                }
            } else {
                VStack(spacing:1) {
                    Text("Выбрано: \(selection.count)").bold().lineLimit(1)
                    Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal,16).frame(minHeight:44).chatGlass()
            }
            Spacer(minLength: 0)
            if selection.isEmpty {
                Menu {
                    Button("Поиск по чату") { focused = false; searching = true }
                    Button("Скопировать название") { UIPasteboard.general.string = item.title }
                } label: {
                    Text(String(item.title.prefix(1)).uppercased()).bold().frame(width:44,height:44).background(.indigo.gradient,in:Circle())
                }.accessibilityLabel("Действия чата")
            } else { Button("Готово") { selection.removeAll() } }
        }.buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,6)
    }

    private func timeline(_ item: ProMaxThread) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if searching {
                    searchBar
                } else { header(item) }
                if !searching, let pin = item.note(item.pinnedID) {
                    Button {
                        withAnimation { proxy.scrollTo(pin.id, anchor: .center) }
                    } label: {
                        Label(pin.text, systemImage: "pin.fill").lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }.background(.regularMaterial)
                }
                ScrollView {
                    LazyVStack(alignment: .trailing, spacing: 7) {
                        ForEach(item.notes) { note in
                            HStack {
                                if !selection.isEmpty {
                                    Image(systemName: selection.contains(note.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(.indigo)
                                }
                                Spacer(minLength: 24)
                                bubble(note, in: item)
                                    .deletionDustFrame(id: note.id, space: deletionSpace)
                            }
                            .transition(.asymmetric(insertion: .identity,
                                removal: reduceDeletionMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .trailing))))
                            .background(highlighted == note.id ? Color.indigo.opacity(0.24) : .clear,
                                        in: RoundedRectangle(cornerRadius: 18))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if searching {
                                    searchFocused = false
                                } else if !selection.isEmpty {
                                    if !selection.insert(note.id).inserted { selection.remove(note.id) }
                                } else if let source = item.note(note.replyID) {
                                    withAnimation { proxy.scrollTo(source.id, anchor: .center) }
                                }
                            }
                            .onLongPressGesture { showMenu(note) }
                            .accessibilityAction(named: "Действия") { showMenu(note) }
                            .id(note.id)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12)
                }
                .coordinateSpace(name: deletionSpace)
                .overlay {
                    GeometryReader { geo in
                        ZStack {
                            Color.clear.preference(key: DeletionViewportSize.self, value: geo.size)
                            if let deletionDust, deletionVisible, !reduceDeletionMotion {
                                DeletionDustOverlay(batch: deletionDust, tint: .indigo)
                            }
                        }
                    }.allowsHitTesting(false).accessibilityHidden(true)
                }
                .onPreferenceChange(DeletionBubbleFrames.self) { deletionFrames = $0 }
                .onPreferenceChange(DeletionViewportSize.self) { deletionViewport = $0 }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .overlay {
                    if greeting && item.isNew && !searching && draft.isEmpty {
                        Button { draft = "👋"; focused = true } label: {
                            VStack { Text("👋").font(.system(size:72)); Text("Добавить в черновик").font(.caption) }
                                .padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:24))
                        }
                    }
                }
                .onAppear {
                    if let target, item.note(target) != nil {
                        highlighted = target
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onChange(of: item.notes.last?.id) { previous, latest in
                    // Follow newly appended messages, not deletion of the last row.
                    // SwiftUI can collapse the rows in place without a forced jump.
                    if latest != nil, previous == nil || item.note(previous) != nil {
                        withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
                .onChange(of: jumpID) { _, _ in
                    if let highlighted {
                        withAnimation { proxy.scrollTo(highlighted, anchor: .center) }
                    }
                }
                if searching {
                    searchControls
                } else if selection.isEmpty {
                    composer(item)
                } else {
                    HStack {
                        Text("Выбрано: \(selection.count)")
                        Spacer()
                        Button(role: .destructive) { pendingDeletion = selection } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }.padding().background(.bar)
                }
            }
        }
    }

    private func bubble(_ note: ProMaxNote, in item: ProMaxThread) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if note.forwarded {
                Label(note.sourceTitle.map { "Из чата «\($0)»" } ?? "Переслано",
                      systemImage: "arrowshape.turn.up.right").font(.caption)
            }
            if let source = note.replyID {
                Text(item.note(source)?.text ?? "Запись удалена")
                    .font(.subheadline).lineLimit(2).padding(7)
                    .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
            }
            markedText(note.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                if let reaction = note.reaction {
                    Text(reaction).font(.body).padding(.horizontal, 5)
                        .background(.white.opacity(0.85), in: Capsule())
                }
                if note.original != nil { Text("изм.") }
                if !Calendar.current.isDateInToday(note.created) {
                    Text(note.created, format: .dateTime.day().month())
                }
                Text(note.created, style: .time)
            }.font(.caption2).foregroundStyle(.white.opacity(0.85))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(Color(red: 0.32, green: 0.32, blue: 0.84),
                    in: UnevenRoundedRectangle(cornerRadii: .init(
                        topLeading: 18, bottomLeading: 18, bottomTrailing: 5, topTrailing: 18
                    )))
    }

    private func composer(_ item: ProMaxThread) -> some View {
        VStack(spacing: 8) {
            if let source = item.note(editing ?? reply) {
                HStack {
                    Image(systemName: editing == nil ? "arrowshape.turn.up.left" : "pencil")
                    VStack(alignment: .leading) {
                        Text(editing == nil ? "Ответ" : "Изменение").font(.caption.bold())
                        Text(source.text).font(.subheadline).lineLimit(1)
                    }
                    Spacer()
                    Button { cancelEdit() } label: { Label("Отмена", systemImage: "xmark.circle.fill").labelStyle(.iconOnly) }
                }
            }
            HStack(alignment: .bottom, spacing: 9) {
                TextField("Сообщение", text: $draft, axis: .vertical)
                    .focused($focused).lineLimit(1...6)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .frame(minHeight:44).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 22))
                if trimmed.isEmpty && editing == nil {
                    Button { studio = true } label: { Image(systemName:"mic").font(.title2).frame(width:44,height:44).background(.thinMaterial,in:Circle()) }.accessibilityLabel("Голосовая студия")
                } else {
                Button {
                    if protect && item.isNew && editing == nil { ask = true } else { submit() }
                } label: {
                    Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 36))
                }
                .disabled(trimmed.isEmpty)
                .accessibilityLabel("Сохранить")
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func cancelEdit() {
        if editing != nil {
            draft = savedDraft
            savedDraft = ""
            editing = nil
        }
        reply = nil
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        if let editing {
            if changeNote(editing, { note in
                let original = note.original ?? note.text
                note.text = trimmed
                note.original = original == note.text ? nil : original
            }) { cancelEdit() }
        } else if book.change(id, { $0.notes.append(ProMaxNote(text: trimmed, replyID: reply)) }) {
            draft = ""
            reply = nil
            highlighted = nil
        }
    }

    @discardableResult
    private func changeNote(_ noteID: UUID, _ action: (inout ProMaxNote) -> Void) -> Bool {
        book.change(id) { item in
            if let index = item.notes.firstIndex(where: { $0.id == noteID }) {
                action(&item.notes[index])
            }
        }
    }

    private func showMenu(_ note: ProMaxNote) {
        // A disappearing row can still exist in a SwiftUI removal transition.
        guard selection.isEmpty, !searching, let current = thread?.note(note.id) else { return }
        focused = false
        moreReactions = false
        showingReaders = false
        withAnimation(.easeOut(duration: 0.17)) { menu = current }
    }

    private func contextPanel(_ note: ProMaxNote, in item: ProMaxThread) -> some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .trailing, spacing: 8) {
                    VStack(spacing: 6) {
                        HStack(spacing: 0) {
                            reactionButtons(["🐳", "👍", "🔥", "🤣", "😭", "😍", "🎉"], note)
                            Button { withAnimation { moreReactions.toggle() } } label: {
                                Image(systemName: moreReactions ? "chevron.up" : "chevron.down")
                                    .font(.caption.bold()).frame(width: 30, height: 30)
                                    .background(.secondary.opacity(0.15), in: Circle())
                            }.accessibilityLabel("Ещё реакции")
                        }
                        if moreReactions {
                            HStack(spacing: 0) {
                                reactionButtons(["❤️", "👎", "👏", "🤔", "🤯", "🙏", "🥰", "💯"], note)
                            }
                        }
                    }
                    .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26))
                    bubble(note, in: item).lineLimit(5)
                    if showingReaders, let receipts = note.receipts {
                        readersPanel(receipts)
                    } else {
                        noteActions(note, in: item)
                    }
                }
                .frame(maxWidth: 430).padding(14).frame(maxWidth: .infinity)
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil })
            }
            .defaultScrollAnchor(.bottom)
            .background(Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil })
        }
        .accessibilityAction(.escape) { menu = nil }
    }

    private func noteActions(_ note: ProMaxNote, in item: ProMaxThread) -> some View {
        VStack(spacing: 0) {
            if let receipts = note.receipts, !receipts.isEmpty {
                Button { showingReaders = true } label: {
                    HStack {
                        Image(systemName: "checkmark")
                        Text("Прочитали: \(receipts.count)")
                        Spacer()
                        HStack(spacing: -7) {
                            ForEach(receipts.prefix(3)) { receipt in
                                readerAvatar(receipt)
                            }
                        }
                    }.padding(12)
                }.buttonStyle(.plain)
                Divider()
            }
            menuRow("Ответить", "arrowshape.turn.up.left") {
                cancelEdit()
                reply = note.id
                focused = true
            }
            menuRow("Копировать", "doc.on.doc") { UIPasteboard.general.string = note.text }
            menuRow("Выбрать текст", "text.cursor") { selectingText = note }
            menuRow("Изменить локально", "pencil") {
                cancelEdit()
                savedDraft = draft
                draft = note.text
                editing = note.id
                focused = true
            }
            if let original = note.original {
                menuRow("Восстановить оригинал", "arrow.uturn.backward") {
                    if changeNote(note.id, { $0.text = original; $0.original = nil }),
                       editing == note.id { cancelEdit() }
                }
            }
            menuRow("Переслать", "arrowshape.turn.up.right") {
                withoutAuthor = false
                forwarding = note
            }
            menuRow("Переслать без автора", "arrowshape.turn.up.right") {
                withoutAuthor = true
                forwarding = note
            }
            if item.favorites != true {
                menuRow("Сохранить в Избранное", "bookmark") {
                    book.bookmark(note.text)
                }
            }
            let pinned = item.pinnedID == note.id
            menuRow(pinned ? "Открепить" : "Закрепить", pinned ? "pin.slash" : "pin") {
                book.change(id) { $0.pinnedID = pinned ? nil : note.id }
            }
            menuRow("Выбрать", "checkmark.circle") { selection = [note.id] }
            menuRow("Удалить", "trash", destructive: true) { pendingDeletion = [note.id] }
        }
        .frame(maxWidth: 268)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).stroke(.primary.opacity(0.13)))
        .clipShape(RoundedRectangle(cornerRadius: 23))
    }

    private func readerAvatar(_ receipt: ProMaxReadReceipt) -> some View {
        Group {
            if let data = receipt.avatar, let avatar = UIImage(data: data) {
                Image(uiImage: avatar).resizable().scaledToFill()
            } else {
                Text(String(receipt.name.prefix(1))).foregroundStyle(.white)
            }
        }.frame(width: 30, height: 30).background(.indigo).clipShape(Circle())
    }

    private func readersPanel(_ receipts: [ProMaxReadReceipt]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { showingReaders = false } label: {
                Label("Назад", systemImage: "arrow.left")
            }.buttonStyle(.plain)
            Divider()
            ForEach(receipts.sorted { $0.readAt > $1.readAt }) { receipt in
                HStack {
                    readerAvatar(receipt)
                    VStack(alignment: .leading) {
                        Text(receipt.name).font(.headline)
                        Text(receipt.readAt, format: .dateTime.day().month().year().hour().minute())
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(18).frame(maxWidth: 280, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.primary.opacity(0.13)))
    }

    private func reactionButtons(_ values: [String], _ note: ProMaxNote) -> some View {
        ForEach(values, id: \.self) { emoji in
            Button {
                changeNote(note.id) { $0.reaction = $0.reaction == emoji ? nil : emoji }
                menu = nil
            } label: {
                Text(emoji).font(.system(size: 25)).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(note.reaction == emoji ? Color.indigo.opacity(0.25) : .clear, in: Circle())
            }
        }
    }

    private func menuRow(_ title: String, _ symbol: String, destructive: Bool = false,
                         action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button {
                menu = nil
                action()
            } label: {
                HStack {
                    if colorScheme == .dark { Image(systemName: symbol).frame(width: 24) }
                    Text(title).multilineTextAlignment(.leading)
                    Spacer()
                    if colorScheme != .dark { Image(systemName: symbol) }
                }
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
            }
            if !destructive { Divider() }
        }
    }
}

private struct ProMaxTextSelection: UIViewRepresentable {
    let value: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .clear
        view.text = value
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {}
}

private extension ProMaxThreadView {
    var searchTerm: String { phrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    var matches: [ProMaxNote] {
        let term = searchTerm
        return (thread?.notes ?? []).reversed().filter { note in
            if let filterDate, !Calendar.current.isDate(note.created, inSameDayAs: filterDate) {
                return false
            }
            return term.isEmpty || note.text.localizedCaseInsensitiveContains(term)
        }
    }

    func jump(to note: ProMaxNote?) {
        highlighted = note?.id
        jumpID = UUID()
    }

    func updateMatches() {
        jump(to: searchTerm.isEmpty && filterDate == nil ? nil : matches.first)
    }

    func moveResult(_ step: Int) {
        let notes = matches
        guard !notes.isEmpty else { return }
        let current = notes.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : 0)
        jump(to: notes[(current + step + notes.count) % notes.count])
    }

    var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск по чату", text: $phrase)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        searchFocused = false
                        jump(to: matches.first)
                    }
                if !phrase.isEmpty {
                    Button { phrase = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.accessibilityLabel("Очистить запрос")
                }
            }
            .padding(.horizontal, 15).frame(minHeight: 44)
            .background(.thinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.primary.opacity(0.09)))
            Button {
                searchFocused = false
                searching = false
                phrase = ""
                filterDate = nil
                highlighted = nil
            } label: {
                Image(systemName: "xmark").font(.title3).foregroundStyle(.primary)
                    .frame(width: 44, height: 44).background(.thinMaterial, in: Circle())
                    .overlay(Circle().stroke(.primary.opacity(0.09)))
            }.accessibilityLabel("Закрыть поиск")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .onAppear {
            highlighted = nil
            searchFocused = true
        }
        .onChange(of: phrase) { _, _ in updateMatches() }
        .onChange(of: filterDate) { _, _ in updateMatches() }
    }

    func resultCount(_ notes: [ProMaxNote]) -> String {
        if let index = notes.firstIndex(where: { $0.id == highlighted }) {
            return "\(index + 1) из \(notes.count)"
        }
        let n = notes.count
        if n == 0 { return "Нет записей" }
        if (11...14).contains(n % 100) { return "\(n) записей" }
        switch n % 10 {
        case 1: return "\(n) запись"
        case 2...4: return "\(n) записи"
        default: return "\(n) записей"
        }
    }

    var searchControls: some View {
        let notes = matches
        return VStack(spacing: 6) {
            if let day = filterDate {
                Button {
                    filterDate = nil
                } label: {
                    HStack {
                        Text(day, style: .date)
                        Image(systemName: "xmark.circle.fill")
                    }.font(.subheadline).padding(8).background(.thinMaterial, in: Capsule())
                }.accessibilityHint("Сбросить фильтр по дате")
            }
            if highlighted != nil && notes.count > 1 {
                HStack(spacing: 0) {
                    Button { moveResult(1) } label: {
                        Image(systemName: "chevron.up").frame(width: 46, height: 40)
                    }.accessibilityLabel("Раньше")
                    Button { moveResult(-1) } label: {
                        Image(systemName: "chevron.down").frame(width: 46, height: 40)
                    }.accessibilityLabel("Позже")
                }
                .background(.regularMaterial, in: Capsule())
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack {
                Button {
                    calendarDay = filterDate ?? Date()
                    searchFocused = false
                    calendarShown = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar").font(.title3)
                        Text(resultCount(notes)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 40)
                    .background(.regularMaterial, in: Capsule())
                }.accessibilityHint("Выбрать дату")
                Spacer(minLength: 3)
                Button {
                    searchFocused = false
                    listShown = true
                } label: {
                    Text("Показать списком").fontWeight(.medium)
                        .padding(.horizontal, 12).frame(minHeight: 40)
                        .background(.regularMaterial, in: Capsule())
                }.disabled(notes.isEmpty)
            }
            .font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9).padding(.bottom, 8)
        .sheet(isPresented: $calendarShown) {
            NavigationStack {
                ScrollView {
                    DatePicker("Дата", selection: $calendarDay, displayedComponents: .date)
                        .datePickerStyle(.graphical).padding()
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }
                .navigationTitle("Поиск по дате").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { calendarShown = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Показать") {
                            filterDate = calendarDay
                            calendarShown = false
                        }
                    }
                }
            }.presentationDetents([.fraction(0.65), .large])
        }
        .sheet(isPresented: $listShown) {
            NavigationStack {
                List(notes) { note in
                    Button {
                        listShown = false
                        jump(to: note)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(note.created, format: .dateTime.day().month().year().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                            markedText(note.text).lineLimit(4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .navigationTitle("Результаты (\(notes.count))")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Закрыть") { listShown = false } }
            }
        }
    }

    func markedText(_ value: String) -> Text {
        let term = searchTerm
        guard searching, !term.isEmpty else { return Text(value) }
        var result = AttributedString()
        var remaining = value[...]
        while let range = remaining.range(of: term, options: .caseInsensitive, locale: .current) {
            guard !range.isEmpty else { break }
            result.append(AttributedString(String(remaining[..<range.lowerBound])))
            var found = AttributedString(String(remaining[range]))
            found.backgroundColor = Color.yellow
            found.foregroundColor = Color.black
            result.append(found)
            remaining = remaining[range.upperBound...]
        }
        result.append(AttributedString(String(remaining)))
        return Text(result)
    }
}
