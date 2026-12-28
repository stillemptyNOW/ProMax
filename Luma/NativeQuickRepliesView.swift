import SwiftUI

// A Menu action pushes into the existing chat NavigationStack instead of
// requesting a second modal presentation during menu/keyboard dismissal.
// The request alone does not grant access: the exact destination must appear.
@MainActor final class NativeQuickReplyPresentation: ObservableObject {
    @Published var route: NativeQuickReplyRoute? {
        didSet { if route != oldValue { mounted = nil; presenterDeparted = false } }
    }
    @Published private(set) var mounted: NativeQuickReplyRoute?
    private var presenterDeparted = false
    lazy var previewStorage = NativeQuickReplyPreviewStorage()

    @discardableResult
    func request(currentRoom: NativeDraftSendLedger.Room?) -> Bool {
        guard let currentRoom, route == nil else { return false }
        route = NativeQuickReplyRoute(room: currentRoom)
        return true
    }

    @discardableResult
    func didAppear(_ candidate: NativeQuickReplyRoute, currentRoom: NativeDraftSendLedger.Room?) -> Bool {
        guard route == candidate else { return false }
        guard currentRoom == candidate.room else { close(candidate); return false }
        mounted = candidate
        return true
    }

    func admits(_ candidate: NativeQuickReplyRoute, currentRoom: NativeDraftSendLedger.Room?) -> Bool {
        route == candidate && mounted == candidate && currentRoom == candidate.room
    }

    func close(_ candidate: NativeQuickReplyRoute) {
        guard route == candidate else { return }
        route = nil
    }

    func reconcile(currentRoom: NativeDraftSendLedger.Room?) {
        if let route, route.room != currentRoom { close(route) }
    }

    // Returning after an unmounted/abandoned push may not replay the request.
    // A mounted destination keeps its nonce until it actually disappears
    // (an interactive back gesture can be cancelled).
    func presenterDidDisappear() {
        presenterDeparted = route != nil
    }

    func presenterDidAppear() {
        guard presenterDeparted else { return }
        presenterDeparted = false
        if mounted == nil { route = nil }
    }
}

@MainActor final class NativeQuickReplyEditingState: ObservableObject {
    @Published private(set) var draft: NativeQuickReplyEditingDraft?
    @discardableResult
    func begin(_ item: NativeQuickReply?) -> Bool {
        guard draft == nil else { return false }
        draft = .init(item: item)
        return true
    }
    func current(_ id: UUID) -> NativeQuickReplyEditingDraft? {
        guard draft?.id == id else { return nil }
        return draft
    }
    func matches(_ id: UUID) -> Bool { current(id) != nil }
    func value(_ key: WritableKeyPath<NativeQuickReplyEditingDraft, String>, editID: UUID) -> String {
        current(editID)?[keyPath: key] ?? ""
    }
    func update(_ key: WritableKeyPath<NativeQuickReplyEditingDraft, String>, value: String, editID: UUID) {
        guard var current = current(editID) else { return }
        current[keyPath: key] = value
        draft = current
    }
    func cancel(_ id: UUID) {
        guard matches(id) else { return }
        draft = nil
    }
    func clear() { draft = nil }
}

@MainActor struct NativeQuickRepliesView: View {
    let route: NativeQuickReplyRoute
    let store: NativeQuickReplyStore
    @ObservedObject var presentation: NativeQuickReplyPresentation
    let currentRoom: () -> NativeDraftSendLedger.Room?
    let insert: (String) -> Bool

    @EnvironmentObject private var session: MaxSession
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: NativeQuickReplySnapshot?
    @State private var problem: String?
    @StateObject private var editingState = NativeQuickReplyEditingState()
    @FocusState private var editorFocus: EditorField?
    @State private var pendingDelete: NativeQuickReply?

    private enum EditorField: Hashable {
        case title(UUID), text(UUID)
    }

    private var active: Bool {
        phase == .active && session.stage == .ready && session.account == route.room.account &&
        session.callInbox.current == nil && NativeQuickReplyRoute.allowed(route.room, ledger: session.draftLedger) &&
        presentation.admits(route, currentRoom: currentRoom())
    }

    var body: some View {
        navigationContent
            .toolbar(.hidden, for: .tabBar)
            .proMaxCanvas()
            // Initial graph evaluation may precede the actual navigation.
            // Neither the route request nor an unmounted render can read.
            .onAppear {
                if presentation.didAppear(route, currentRoom: currentRoom()), active {
                    reload()
                } else {
                    // Initial admission can fail before an onChange transition
                    // ever arrives. Retire this nonce instead of allowing an
                    // old pending request to revive when the room returns.
                    clear(); presentation.close(route)
                }
            }
            .onChange(of: active) { _, valid in
                if valid { reload() }
                else { clear(); presentation.close(route) }
            }
            .onDisappear { clear(); presentation.close(route) }
    }

    private var navigationContent: some View {
        authorizedContent
            .navigationTitle("Быстрые ответы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Закрыть") { presentation.close(route) } } }
            .alert("Удалить шаблон?", isPresented: Binding(get: { pendingDelete != nil },
                                                            set: { if !$0 { pendingDelete = nil } }),
                   presenting: pendingDelete) { item in
                Button("Удалить", role: .destructive) { change(.remove(item.id)); pendingDelete = nil }
                Button("Отмена", role: .cancel) { pendingDelete = nil }
            } message: { item in Text(item.title) }
    }

    private var authorizedContent: some View {
        Group {
            if active { quickReplyForm }
            else {
                ContentUnavailableView("Чат недоступен", systemImage: "lock")
                    .accessibilityIdentifier("quick-reply-unavailable")
            }
        }
    }

    private var quickReplyForm: some View {
        Form {
            problemSection
            if let snapshot {
                if let draft = editingState.draft { editorSection(draft).id(draft.id) }
                else { templatesSection(snapshot) }
            }
        }
    }

    @ViewBuilder private var problemSection: some View {
        if let problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Button("Обновить список", action: reload)
            }
        }
    }

    private func templatesSection(_ snapshot:NativeQuickReplySnapshot) -> some View {
        Section {
            if snapshot.items.isEmpty {
                Text("Создайте первый шаблон для сообщений, которые вы часто отправляете.")
                    .foregroundStyle(.secondary)
            }
            ForEach(snapshot.items) { item in
                row(item)
            }
            Button("Новый шаблон", systemImage: "plus") {
                beginEditor()
            }
            .disabled(snapshot.items.count >= NativeQuickReplyStore.maxItems)
            .accessibilityIdentifier("quick-reply-add")
        } footer: {
            Text("Шаблоны доступны в чатах этого аккаунта на этом устройстве. Нажатие добавляет текст в черновик с новой строки и не отправляет сообщение.")
        }
    }

    private func editorSection(_ editing: NativeQuickReplyEditingDraft) -> some View {
        Section {
            TextField("Название", text: binding(\.title, editID: editing.id))
                .focused($editorFocus, equals: .title(editing.id))
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("quick-reply-title")
                .id("title-" + editing.id.uuidString)
            TextField("Текст сообщения", text: binding(\.text, editID: editing.id), axis: .vertical)
                .lineLimit(3...8)
                .focused($editorFocus, equals: .text(editing.id))
                .accessibilityIdentifier("quick-reply-text")
                .id("text-" + editing.id.uuidString)
            Button { save(editID: editing.id) } label: {
                Text("Сохранить шаблон").frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!canSave(editID: editing.id))
            .accessibilityIdentifier("quick-reply-save")
            Button("Отмена", role: .cancel) { cancelEditor(editID: editing.id) }
        } header: {
            Text("Шаблон")
        } footer: {
            Text("Название — до 120 байт, текст — до 2048 байт.")
        }
    }

    private func row(_ item: NativeQuickReply) -> some View {
        HStack(spacing: 8) {
            Button {
                guard let snapshot, permitsChange(nil) else { return }
                do {
                    let text = try store.selected(item, expected: snapshot, route: route, allowed: { permitsChange(nil) })
                    if insert(text) { presentation.close(route) }
                    else { problem = NativeQuickReplyError.unavailable.message }
                } catch { failure(error) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.body.weight(.medium))
                    Text(item.text).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Вставить шаблон " + item.title)
            .accessibilityIdentifier("quick-reply-insert-" + item.title)
            .buttonStyle(.borderless)
            Button {
                beginEditor(item)
            } label: {
                Image(systemName: "pencil").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Изменить шаблон " + item.title)
            Button(role: .destructive) {
                guard permitsChange(nil), snapshot?.items.contains(item) == true else { return }
                pendingDelete = item
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Удалить шаблон " + item.title)
        }
    }

    private func beginEditor(_ item: NativeQuickReply? = nil) {
        guard active, editingState.draft == nil, pendingDelete == nil, let snapshot else { return }
        if let item { guard snapshot.items.contains(item) else { return } }
        else { guard snapshot.items.count < NativeQuickReplyStore.maxItems else { return } }
        editorFocus = nil
        problem = nil
        editingState.begin(item)
    }

    private func cancelEditor(editID: UUID) {
        guard active, editingState.matches(editID) else { return }
        editorFocus = nil
        editingState.cancel(editID)
        problem = nil
    }

    private func binding(_ key: WritableKeyPath<NativeQuickReplyEditingDraft, String>,
                         editID: UUID) -> Binding<String> {
        Binding(get: { active ? editingState.value(key, editID: editID) : "" }, set: {
            guard active else { return }
            editingState.update(key, value: $0, editID: editID)
        })
    }

    private func canSave(editID: UUID) -> Bool {
        guard active, let draft = editingState.current(editID) else { return false }
        return (try? draft.makeItem()) != nil
    }

    private func save(editID: UUID) {
        guard active, let draft = editingState.current(editID) else { return }
        do { change(.save(try draft.makeItem(), new: draft.isNew), editID: editID) }
        catch { failure(error) }
    }

    private func permitsChange(_ editID: UUID?) -> Bool {
        guard active else { return false }
        if let editID { return editingState.matches(editID) }
        return editingState.draft == nil
    }

    private func change(_ change: NativeQuickReplyStore.Change, editID: UUID? = nil) {
        guard let snapshot, permitsChange(editID) else { return }
        do {
            let saved = try store.change(change, expected: snapshot, route: route,
                                         allowed: { permitsChange(editID) })
            guard permitsChange(editID) else { return }
            self.snapshot = saved
            editorFocus = nil
            if let editID { editingState.cancel(editID) }
            problem = nil
        } catch {
            if permitsChange(editID) { failure(error) }
        }
    }

    private func reload() {
        clear()
        guard active else { return }
        do { snapshot = try store.load(route, allowed: { active }) }
        catch { failure(error) }
    }

    private func clear() {
        editingState.clear(); editorFocus = nil
        snapshot = nil; problem = nil; pendingDelete = nil
    }

    private func failure(_ error: Error) {
        problem = (error as? NativeQuickReplyError)?.message ?? "Не удалось прочитать или сохранить шаблоны."
    }
}
