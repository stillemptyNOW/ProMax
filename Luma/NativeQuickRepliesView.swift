import SwiftUI

@MainActor struct NativeQuickRepliesView: View {
    let route: NativeQuickReplyRoute
    let store: NativeQuickReplyStore
    let allowed: () -> Bool
    let insert: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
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

    var body: some View {
        NavigationStack {
            Group {
                if allowed() {
                    Form {
                        if let problem {
                            Section {
                                Label(problem, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.secondary)
                                Button("Обновить список", action: reload)
                            }
                        }
                        if let snapshot {
                            if editor == nil {
                                Section {
                                    if snapshot.items.isEmpty {
                                        Text("Создайте первый шаблон для сообщений, которые вы часто отправляете.")
                                            .foregroundStyle(.secondary)
                                    }
                                    ForEach(snapshot.items) { item in
                                        row(item)
                                    }
                                    Button("Новый шаблон", systemImage: "plus") {
                                        guard allowed() else { return }
                                        editor = Editor(id: UUID(), isNew: true, title: "", text: "")
                                    }
                                    .disabled(snapshot.items.count >= NativeQuickReplyStore.maxItems)
                                    .accessibilityIdentifier("quick-reply-add")
                                } footer: {
                                    Text("Шаблоны доступны в чатах этого аккаунта на этом устройстве. Нажатие добавляет текст в черновик с новой строки и не отправляет сообщение.")
                                }
                            } else {
                                Section("Шаблон") {
                                    TextField("Название", text: binding(\.title))
                                        .accessibilityIdentifier("quick-reply-title")
                                    TextField("Текст сообщения", text: binding(\.text), axis: .vertical)
                                        .lineLimit(3...8)
                                        .accessibilityIdentifier("quick-reply-text")
                                    Button("Сохранить шаблон", action: save)
                                        .disabled(!canSave)
                                        .accessibilityIdentifier("quick-reply-save")
                                    Button("Отмена", role: .cancel) { editor = nil; problem = nil }
                                } footer: {
                                    Text("Название — до 120 байт, текст — до 2048 байт.")
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("Чат недоступен", systemImage: "lock")
                }
            }
            .navigationTitle("Быстрые ответы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .onAppear(perform: reload)
            .onChange(of: allowed()) { _, valid in
                if !valid { clear(); dismiss() }
            }
            .onDisappear(perform: clear)
            .alert("Удалить шаблон?", isPresented: Binding(get: { pendingDelete != nil },
                                                            set: { if !$0 { pendingDelete = nil } }),
                   presenting: pendingDelete) { item in
                Button("Удалить", role: .destructive) { change(.remove(item.id)); pendingDelete = nil }
                Button("Отмена", role: .cancel) { pendingDelete = nil }
            } message: { item in Text(item.title) }
        }
        .proMaxPresentation()
    }

    private func row(_ item: NativeQuickReply) -> some View {
        HStack(spacing: 8) {
            Button {
                guard let snapshot, allowed() else { return }
                do {
                    let text = try store.selected(item, expected: snapshot, route: route, allowed: allowed)
                    if insert(text) { dismiss() }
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
                guard allowed() else { return }
                editor = Editor(id: item.id, isNew: false, title: item.title, text: item.text)
            } label: {
                Image(systemName: "pencil").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Изменить шаблон " + item.title)
            Button(role: .destructive) {
                guard allowed() else { return }
                pendingDelete = item
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Удалить шаблон " + item.title)
        }
    }

    private func binding(_ key: WritableKeyPath<Editor, String>) -> Binding<String> {
        Binding(get: { editor?[keyPath: key] ?? "" }, set: {
            guard allowed() else { return }
            editor?[keyPath: key] = $0
        })
    }

    private var canSave: Bool {
        guard let editor else { return false }
        return (try? NativeQuickReply.make(id: editor.id, title: editor.title, text: editor.text)) != nil
    }

    private func save() {
        guard let editor, allowed() else { return }
        do {
            let item = try NativeQuickReply.make(id: editor.id, title: editor.title, text: editor.text)
            change(.save(item, new: editor.isNew))
        } catch { failure(error) }
    }

    private func change(_ change: NativeQuickReplyStore.Change) {
        guard let snapshot, allowed() else { return }
        do {
            self.snapshot = try store.change(change, expected: snapshot, route: route, allowed: allowed)
            editor = nil
            problem = nil
        } catch { failure(error) }
    }

    private func reload() {
        clear()
        guard allowed() else { return }
        do { snapshot = try store.load(route, allowed: allowed) }
        catch { failure(error) }
    }

    private func clear() {
        snapshot = nil; problem = nil; editor = nil; pendingDelete = nil
    }

    private func failure(_ error: Error) {
        problem = (error as? NativeQuickReplyError)?.message ?? "Не удалось прочитать или сохранить шаблоны."
    }
}
