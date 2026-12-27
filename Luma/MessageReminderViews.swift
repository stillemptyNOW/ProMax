import SwiftUI

struct NewMessageReminderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminders:MessageReminders
    let owner:Int, chat:Int, message:Int
    let allowed: () -> Bool
    @State private var date = Date().addingTimeInterval(3600)
    @State private var action:Task<Void,Never>?
    @State private var error:String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Когда напомнить",selection:$date,in:Date()...,displayedComponents:[.date,.hourAndMinute])
                        .accessibilityIdentifier("reminder-time")
                } footer: {
                    Text("Только на этом iPhone. В уведомлении не будет текста сообщения или имени собеседника.")
                }
                if let error { Text(error).foregroundStyle(.secondary).accessibilityLabel("Ошибка: " + error) }
            }
            .navigationTitle("Напомнить о сообщении").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Отмена") { action?.cancel(); dismiss() }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Напомнить") {
                        guard action == nil, allowed() else { return }
                        error = nil
                        action = Task { @MainActor in
                            defer { action = nil }
                            do {
                                try await reminders.schedule(account:owner,chat:chat,message:message,date:date,allowed:allowed)
                                if !Task.isCancelled { dismiss() }
                            } catch let reason as MessageReminders.Failure {
                                if !Task.isCancelled { error = reason.hint }
                            } catch { if !Task.isCancelled { self.error = MessageReminders.Failure.unconfirmed.hint } }
                        }
                    }.disabled(action != nil || !allowed()).accessibilityIdentifier("reminder-confirm")
                }
            }
        }
        .onDisappear { action?.cancel() }
        .proMaxPresentation()
    }
}

struct PendingMessageRemindersView: View {
    @EnvironmentObject private var session:MaxSession
    let scope:NativeChatListConnectionScope?
    @Environment(\.scenePhase) private var phase
    @State private var rows = [MessageReminder]()
    @State private var loaded = false
    @State private var refresh:UUID = UUID()

    var body: some View {
        Group {
            if let scope, phase == .active, scope == session.chatListConnectionScope {
                if !loaded { ProgressView() }
                else if rows.isEmpty {
                    ContentUnavailableView("Напоминаний пока нет",systemImage:"bell",
                        description:Text("Удерживайте сообщение в чате и выберите «Напомнить»."))
                } else {
                    List {
                        ForEach(rows) { row in
                            VStack(alignment:.leading,spacing:4) {
                                // Privacy: only the schedule is visible here. A future
                                // per-chat visibility policy must explicitly authorize
                                // metadata before we display titles or coordinates.
                                Text("Напоминание о сообщении")
                                Text(row.date,format:.dateTime.day().month().hour().minute())
                            }.accessibilityElement(children:.combine)
                             .accessibilityIdentifier("message-reminder-row")
                            .swipeActions {
                                Button("Удалить",role:.destructive) { remove(row,scope:scope) }
                            }
                            .accessibilityAction(named:"Удалить") { remove(row,scope:scope) }
                        }
                    }.proMaxList().refreshable { await load(scope) }
                }
            } else {
                ContentUnavailableView("Аккаунт недоступен",systemImage:"person.crop.circle.badge.exclamationmark",
                    description:Text("Вернитесь в настройки после подключения."))
            }
        }
        .navigationTitle("Напоминания").proMaxBars()
        .task(id:refresh) { if let scope { await load(scope) } }
        .onChange(of:session.chatListConnectionScope) { _,_ in rows=[]; loaded=false; refresh=UUID() }
        .onChange(of:phase) { _,value in if value == .active { refresh=UUID() } }
    }

    private func load(_ scope:NativeChatListConnectionScope) async {
        guard phase == .active, session.chatListConnectionScope == scope else { rows=[]; loaded=false; return }
        let fetched = try? await session.messageReminders.list(account:scope.owner,
            allowed:{ phase == .active && session.chatListConnectionScope == scope })
        guard !Task.isCancelled, phase == .active, session.chatListConnectionScope == scope else { return }
        rows = fetched ?? []; loaded = true
    }

    private func remove(_ row:MessageReminder, scope:NativeChatListConnectionScope) {
        do {
            try session.messageReminders.remove(row,account:scope.owner,
                allowed:{phase == .active && session.chatListConnectionScope == scope})
            rows.removeAll { $0.id == row.id }
        } catch { refresh = UUID() }
    }
}
