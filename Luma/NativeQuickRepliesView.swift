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
    @State private var editor: Editor?
    @State private var pendingDelete: NativeQuickReply?

    private struct Editor {
        let id: UUID
        let isNew: Bool
        var title: String
        var text: String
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
                if editor == nil { templatesSection(snapshot) }
                else { editorSection }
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
                guard active else { return }
                editor = Editor(id: UUID(), isNew: true, title: "", text: "")
            }
            .disabled(snapshot.items.count >= NativeQuickReplyStore.maxItems)
            .accessibilityIdentifier("quick-reply-add")
        } footer: {
            Text("Шаблоны доступны в чатах этого аккаунта на этом устройстве. Нажатие добавляет текст в черновик с новой строки и не отправляет сообщение.")
        }
    }

    private var editorSection: some View {
        Section {
            TextField("Название", text: binding(\.title))
                .accessibilityIdentifier("quick-reply-title")
            TextField("Текст сообщения", text: binding(\.text), axis: .vertical)
                .lineLimit(3...8)
                .accessibilityIdentifier("quick-reply-text")
            Button("Сохранить шаблон", action: save)
                .disabled(!canSave)
                .accessibilityIdentifier("quick-reply-save")
            Button("Отмена", role: .cancel) { editor = nil; problem = nil }
        } header: {
            Text("Шаблон")
        } footer: {
            Text("Название — до 120 байт, текст — до 2048 байт.")
        }
    }

    private func row(_ item: NativeQuickReply) -> some View {
        HStack(spacing: 8) {
            Button {
                guard let snapshot, active else { return }
                do {
                    let text = try store.selected(item, expected: snapshot, route: route, allowed: { active })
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
                guard active else { return }
                editor = Editor(id: item.id, isNew: false, title: item.title, text: item.text)
            } label: {
                Image(systemName: "pencil").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Изменить шаблон " + item.title)
            Button(role: .destructive) {
                guard active else { return }
                pendingDelete = item
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Удалить шаблон " + item.title)
        }
    }

    private func binding(_ key: WritableKeyPath<Editor, String>) -> Binding<String> {
        Binding(get: { editor?[keyPath: key] ?? "" }, set: {
            guard active else { return }
            editor?[keyPath: key] = $0
        })
    }

    private var canSave: Bool {
        guard let editor else { return false }
        return (try? NativeQuickReply.make(id: editor.id, title: editor.title, text: editor.text)) != nil
    }

    private func save() {
        guard let editor, active else { return }
        do {
            let item = try NativeQuickReply.make(id: editor.id, title: editor.title, text: editor.text)
            change(.save(item, new: editor.isNew))
        } catch { failure(error) }
    }

    private func change(_ change: NativeQuickReplyStore.Change) {
        guard let snapshot, active else { return }
        do {
            self.snapshot = try store.change(change, expected: snapshot, route: route, allowed: { active })
            editor = nil
            problem = nil
        } catch { failure(error) }
    }

    private func reload() {
        clear()
        guard active else { return }
        do { snapshot = try store.load(route, allowed: { active }) }
        catch { failure(error) }
    }

    private func clear() {
        snapshot = nil; problem = nil; editor = nil; pendingDelete = nil
    }

    private func failure(_ error: Error) {
        problem = (error as? NativeQuickReplyError)?.message ?? "Не удалось прочитать или сохранить шаблоны."
    }
}
