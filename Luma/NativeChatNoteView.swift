import SwiftUI

// Sheet content may retain an earlier SwiftUI value-view snapshot. The
// admission nonce lives in one main-actor reference for the conversation,
// never in a captured render's optional presentation value.
@MainActor
final class NativeChatNotePresentation: ObservableObject {
    @Published var route: NativeChatNoteRoute? = nil

    func owns(_ candidate: NativeChatNoteRoute) -> Bool { route == candidate }
}

@MainActor
struct NativeChatNoteView: View {
    let route: NativeChatNoteRoute
    let store: NativeChatNoteStore
    let allowed: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: NativeChatNoteSnapshot?
    @State private var text = ""
    @State private var problem: String?
    @State private var status: String?
    @State private var confirmingDelete = false
    @State private var confirmingClose = false

    private var active: Bool { phase == .active && allowed() }
    private var dirty: Bool { snapshot != nil && text != (snapshot?.text ?? "") }
    private var canSave: Bool { active && dirty && NativeChatNoteStore.validText(text) }

    var body: some View {
        NavigationStack { navigationContent }
            .proMaxPresentation()
            .privacySensitive()
            .interactiveDismissDisabled(dirty)
            .onAppear(perform: reload)
            .onChange(of:active) { _,valid in if !valid { retire() } }
            .onDisappear(perform:clear)
    }

    private var navigationContent: some View {
        Group {
            if active { form }
            else { ContentUnavailableView("Чат недоступен",systemImage:"lock") }
        }
        .navigationTitle("Личная заметка").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button("Закрыть") {
                    if dirty { confirmingClose=true } else { dismiss() }
                }
            }
            // This is an ordinary Save button, not an unconditional system
            // confirmation action. Its actual enabled state follows the
            // current admitted, dirty and valid local draft.
            ToolbarItem(placement:.topBarTrailing) {
                Button("Сохранить",action:save)
                    .accessibilityIdentifier("chat-note-save")
                    .disabled(!canSave)
            }
        }
        .alert("Удалить личную заметку?",isPresented:$confirmingDelete) {
            Button("Удалить",role:.destructive,action:delete)
            Button("Отмена",role:.cancel) {}
        } message: { Text("Будет удалена только ваша заметка на этом iPhone.") }
        .alert("Закрыть без сохранения?",isPresented:$confirmingClose) {
            Button("Закрыть без сохранения",role:.destructive) { dismiss() }
            Button("Продолжить редактирование",role:.cancel) {}
        }
    }

    private var form: some View {
        Form {
            if snapshot != nil {
                Section {
                    TextEditor(text:editorBinding)
                        .frame(minHeight:180)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("Текст личной заметки")
                        .accessibilityIdentifier("chat-note-editor")
                } footer: {
                    Text("Только на этом iPhone. Заметка не отправляется в MAX. Изменения сохраняются только кнопкой «Сохранить».")
                }
                if snapshot?.text != nil {
                    Section {
                        Button("Удалить заметку",role:.destructive) { confirmingDelete=true }
                            .accessibilityIdentifier("chat-note-delete")
                    }
                }
            }
            if let problem {
                Section {
                    Text(problem).foregroundStyle(.secondary)
                        .accessibilityIdentifier("chat-note-error")
                    Button(dirty ? "Отбросить изменения и перечитать" : "Перечитать заметку",action:reload)
                }
            } else if let status {
                Section { Text(status).foregroundStyle(.secondary).accessibilityIdentifier("chat-note-status") }
            }
        }.proMaxList().proMaxBars()
    }

    private var editorBinding: Binding<String> {
        Binding(get:{ active ? text : "" },set:{ value in
            guard active,snapshot != nil else { return }
            if value.utf8.count <= NativeChatNoteStore.maxTextBytes {
                text=value; status=nil
            } else { problem=NativeChatNoteError.invalid.message }
        })
    }

    private func reload() {
        clear()
        guard active else { retire(); return }
        do {
            let loaded=try store.load(route,allowed:{ active })
            guard active else { retire(); return }
            snapshot=loaded; text=loaded.text ?? ""
        } catch { failure(error) }
    }

    private func save() {
        guard let snapshot,canSave else { return }
        do {
            let saved=try store.save(text,expected:snapshot,route:route,allowed:{ active })
            guard active else { retire(); return }
            self.snapshot=saved; text=saved.text ?? ""
            problem=nil; status="Сохранено только на этом iPhone."
        } catch { failure(error) }
    }

    private func delete() {
        guard let snapshot,active else { retire(); return }
        do {
            let removed=try store.delete(expected:snapshot,route:route,confirmed:true,allowed:{ active })
            guard active else { retire(); return }
            self.snapshot=removed; text=""; problem=nil; status="Заметка удалена."
        } catch { failure(error) }
    }

    private func failure(_ error:Error) {
        guard active else { retire(); return }
        status=nil
        problem=(error as? NativeChatNoteError)?.message ?? NativeChatNoteError.unconfirmed.message
    }

    private func clear() {
        snapshot=nil; text=""; problem=nil; status=nil
        confirmingDelete=false; confirmingClose=false
    }

    private func retire() { clear(); dismiss() }
}
