import SwiftUI
import UIKit

private struct LumaReadReceipt: Codable, Identifiable {
    let id: String
    let name: String
    let avatar: Data?
    let readAt: Date
}

private struct LumaNote: Codable, Identifiable {
    var id = UUID()
    var created = Date()
    var text: String
    var replyID: UUID?
    var original: String?
    var reaction: String?
    var forwarded = false
    var sourceTitle: String?
    var receipts: [LumaReadReceipt]?
}

private struct LumaThread: Codable, Identifiable {
    var id = UUID()
    var title: String
    var modified = Date()
    var notes: [LumaNote] = []
    var pinnedID: UUID?
    var favorites: Bool?

    func note(_ id: UUID?) -> LumaNote? {
        notes.first { $0.id == id }
    }
}

@MainActor
private final class LumaNotebook: ObservableObject {
    @Published private(set) var threads: [LumaThread] = []
    @Published var problem: String?
    private var loaded = false
    private let file = URL.applicationSupportDirectory.appending(path: "LumaChats.json")

    init() {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: file.path) {
                threads = try JSONDecoder().decode([LumaThread].self, from: Data(contentsOf: file))
            }
            loaded = true
        } catch {
            problem = "Не удалось открыть чаты. Существующие данные сохранены. Попробуйте перезапустить приложение."
        }
    }

    @discardableResult
    func save(_ updated: [LumaThread]) -> Bool {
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
    func change(_ id: UUID, _ action: (inout LumaThread) -> Void) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return false }
        var updated = threads
        var item = updated.remove(at: index)
        action(&item)
        item.modified = Date()
        updated.insert(item, at: 0)
        return save(updated)
    }

    func bookmark(_ text: String) {
        let note = LumaNote(text: text)
        if let favorite = threads.first(where: { $0.favorites == true }) {
            change(favorite.id) { $0.notes.append(note) }
        } else {
            save([LumaThread(title: "Избранное", notes: [note], favorites: true)] + threads)
        }
    }
}

struct ChatsView: View {
    @StateObject private var book = LumaNotebook()
    @State private var path: [UUID] = []
    @State private var query = ""
    @State private var creating = false
    @State private var title = ""
    @State private var deleting: LumaThread?
    @State private var target: UUID?

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func match(_ thread: LumaThread) -> LumaNote? {
        guard !search.isEmpty else { return nil }
        return thread.notes.last { $0.text.localizedCaseInsensitiveContains(search) }
    }

    private var results: [LumaThread] {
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
            .navigationTitle("Чаты")
            .searchable(text: $query, prompt: "Чаты и заметки")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { creating = true } label: {
                        Label("Создать чат", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                LumaThreadView(book: book, id: id, target: target)
            }
            .alert("Новый чат", isPresented: $creating) {
                TextField("Название", text: $title)
                Button("Отмена", role: .cancel) { title = "" }
                Button("Создать") {
                    let item = LumaThread(title: title.trimmingCharacters(in: .whitespacesAndNewlines))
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

    private func threadRow(_ item: LumaThread, preview: LumaNote?) -> some View {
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

private struct LumaThreadView: View {
    @ObservedObject var book: LumaNotebook
    let id: UUID
    let target: UUID?
    @State private var draft = ""
    @State private var savedDraft = ""
    @State private var reply: UUID?
    @State private var editing: UUID?
    @State private var menu: LumaNote?
    @State private var forwarding: LumaNote?
    @State private var withoutAuthor = false
    @State private var showingReaders = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectingText: LumaNote?
    @State private var selection: Set<UUID> = []
    @State private var pendingDeletion: Set<UUID> = []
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

    private var thread: LumaThread? { book.threads.first { $0.id == id } }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo.opacity(0.13), .cyan.opacity(0.05), .purple.opacity(0.13)],
                           startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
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
        .toolbar(menu == nil && !searching ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(thread?.title ?? "").font(.headline).lineLimit(1)
                    Text("Локальные заметки").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !selection.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { selection.removeAll() }
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        focused = false
                        searching = true
                    } label: { Label("Поиск по чату", systemImage: "magnifyingglass") }
                }
            }
        }
        .sheet(item: $selectingText) { note in
            NavigationStack {
                LumaTextSelection(value: note.text).padding()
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
                        if book.change(destination.id, {
                            $0.notes.append(LumaNote(text: note.text, forwarded: !withoutAuthor,
                                sourceTitle: withoutAuthor ? nil : thread?.title))
                        }) { forwarding = nil }
                    } label: {
                        Label(destination.title, systemImage: "bubble.left")
                    }
                }
                .navigationTitle("Переслать в локальный чат")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Отмена") { forwarding = nil } }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Удалить выбранные записи?", isPresented: Binding(
            get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion.removeAll() } }
        ), presenting: pendingDeletion) { ids in
            Button("Удалить", role: .destructive) {
                if book.change(id, { item in
                    item.notes.removeAll { ids.contains($0.id) }
                    if let pinned = item.pinnedID, ids.contains(pinned) { item.pinnedID = nil }
                }) {
                    selection.removeAll()
                    if let editing, ids.contains(editing) { cancelEdit() }
                    if let reply, ids.contains(reply) { self.reply = nil }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { ids in
            Text("Количество записей: \(ids.count). Это действие нельзя отменить.")
        }
    }

    private func timeline(_ item: LumaThread) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if searching {
                    searchBar
                } else if let pin = item.note(item.pinnedID) {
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
                            }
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
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .overlay {
                    if item.notes.isEmpty {
                        ContentUnavailableView("Первая заметка", systemImage: "square.and.pencil",
                                               description: Text("Введите текст ниже, чтобы сохранить его в этом чате."))
                    }
                }
                .onAppear {
                    if let target, item.note(target) != nil {
                        highlighted = target
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onChange(of: item.notes.last?.id) { _, _ in
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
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

    private func bubble(_ note: LumaNote, in item: LumaThread) -> some View {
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

    private func composer(_ item: LumaThread) -> some View {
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
                TextField("Заметка", text: $draft, axis: .vertical)
                    .focused($focused).lineLimit(1...6)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                Button(action: submit) {
                    Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 36))
                }
                .disabled(trimmed.isEmpty)
                .accessibilityLabel("Сохранить")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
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
        } else if book.change(id, { $0.notes.append(LumaNote(text: trimmed, replyID: reply)) }) {
            draft = ""
            reply = nil
            highlighted = nil
        }
    }

    @discardableResult
    private func changeNote(_ noteID: UUID, _ action: (inout LumaNote) -> Void) -> Bool {
        book.change(id) { item in
            if let index = item.notes.firstIndex(where: { $0.id == noteID }) {
                action(&item.notes[index])
            }
        }
    }

    private func showMenu(_ note: LumaNote) {
        guard selection.isEmpty, !searching else { return }
        focused = false
        moreReactions = false
        showingReaders = false
        withAnimation(.easeOut(duration: 0.17)) { menu = note }
    }

    private func contextPanel(_ note: LumaNote, in item: LumaThread) -> some View {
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

    private func noteActions(_ note: LumaNote, in item: LumaThread) -> some View {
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

    private func readerAvatar(_ receipt: LumaReadReceipt) -> some View {
        Group {
            if let data = receipt.avatar, let avatar = UIImage(data: data) {
                Image(uiImage: avatar).resizable().scaledToFill()
            } else {
                Text(String(receipt.name.prefix(1))).foregroundStyle(.white)
            }
        }.frame(width: 30, height: 30).background(.indigo).clipShape(Circle())
    }

    private func readersPanel(_ receipts: [LumaReadReceipt]) -> some View {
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

    private func reactionButtons(_ values: [String], _ note: LumaNote) -> some View {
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

private struct LumaTextSelection: UIViewRepresentable {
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

private extension LumaThreadView {
    var searchTerm: String { phrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    var matches: [LumaNote] {
        let term = searchTerm
        return (thread?.notes ?? []).reversed().filter { note in
            if let filterDate, !Calendar.current.isDate(note.created, inSameDayAs: filterDate) {
                return false
            }
            return term.isEmpty || note.text.localizedCaseInsensitiveContains(term)
        }
    }

    func jump(to note: LumaNote?) {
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

    func resultCount(_ notes: [LumaNote]) -> String {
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
