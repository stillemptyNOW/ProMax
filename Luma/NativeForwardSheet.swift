import SwiftUI

/// The caller supplies only current-account chats with safe/redacted previews.
struct NativeForwardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: NativeForwardSource
    let recipients: [NativeForwardRecipient]
    let sendMany: @MainActor ([NativeForwardRecipient]) async -> NativeForwardReport
    @State private var task: Task<Void,Never>?

    @State private var search = ""
    @State private var contactsOnly = false
    @State private var confirm = false
    @State private var selected = Set<Int>()
    @State private var sending = false
    @State private var report: NativeForwardReport?

    private var visible: [NativeForwardRecipient] {
        recipients.filter {
            (!contactsOnly || $0.isContact) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }
    }

    private var choices: [NativeForwardRecipient] { recipients.filter { selected.contains($0.id) } }

    private var sendTitle: String {
        if selected.count == 1 { return "Переслать в 1 чат" }
        return "Переслать в \(selected.count) чатов"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let report {
                    results(report)
                } else {
                    Picker("Получатели", selection: $contactsOnly) {
                        Text("Чаты").tag(false)
                        Text("Личные").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    List(visible) { recipient in
                        Button {
                            guard !sending else { return }
                            if selected.contains(recipient.id) { selected.remove(recipient.id) }
                            else if selected.count < NativeForwardService.recipientLimit { selected.insert(recipient.id) }
                        } label: { row(recipient) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("forward-recipient-\(recipient.id)")
                        .disabled(sending || (!selected.contains(recipient.id) && selected.count >= NativeForwardService.recipientLimit))
                    }
                    .listStyle(.plain)
                    .overlay {
                        if visible.isEmpty {
                            ContentUnavailableView("Чаты не найдены", systemImage: "magnifyingglass")
                        }
                    }
                    .searchable(text: $search, prompt: "Поиск")
                }
                if report == nil {
                    footer
                }
            }
            .navigationTitle("Переслать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if sending {
                        Button("Остановить") { task?.cancel(); dismiss() }
                    } else {
                        Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Закрыть")
                            .accessibilityIdentifier("forward-close")
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(sending)
        .onDisappear { task?.cancel() }
    }

    private func row(_ recipient: NativeForwardRecipient) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.indigo.gradient).frame(width: 48, height: 48)
                Text(String(recipient.title.prefix(1))).font(.title2.bold()).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(recipient.title).font(.headline).lineLimit(1)
                if !recipient.preview.isEmpty {
                    Text(recipient.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: selected.contains(recipient.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected.contains(recipient.id) ? Color.accentColor : Color.secondary)
                .accessibilityLabel(selected.contains(recipient.id) ? "Выбран" : "Не выбран")
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if !choices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(choices) { recipient in
                            Button {
                                selected.remove(recipient.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Text(recipient.title).lineLimit(1)
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(.secondary.opacity(0.12), in: Capsule())
                            }.disabled(sending)
                        }
                    }.padding(.horizontal)
                }
            }
            Text(selected.count == NativeForwardService.recipientLimit ? "Выбрано максимально 50 чатов" : source.summary)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .padding(.horizontal)
            Button { confirm = true } label: {
                HStack {
                    if sending { ProgressView().tint(.white) }
                    Text(sending ? "Пересылка…" : sendTitle).font(.headline)
                }.frame(maxWidth: .infinity).padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("forward-review")
            .disabled(choices.isEmpty || sending)
            // iOS 26 compact confirmation dialogs can omit their cancel button.
            // Forwarding is consequential; keep both actions explicit in an alert.
            .alert("Переслать сообщение?",isPresented:$confirm) {
                Button("Переслать сейчас") {
                    let targets = choices
                    guard !targets.isEmpty, !sending, task == nil else { return }
                    sending = true
                    task = Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        let outcome = await sendMany(targets)
                        guard !Task.isCancelled else { return }
                        report = outcome
                        sending = false
                    }
                }
                Button("Отмена",role:.cancel) {}
            } message: { Text(choices.map(\.title).joined(separator:", ")) }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .background(.regularMaterial)
    }

    private func results(_ result: NativeForwardReport) -> some View {
        List {
            Section {
                Text("Подтверждено чатов: \(result.confirmedDestinations.count) из \(choices.count)")
                    .font(.headline)
                Text("Перед повторной отправкой проверьте историю чатов.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(choices) { recipient in
                Section(recipient.title) {
                    ForEach(result.units.filter { $0.destination == recipient.id }) { unit in
                        HStack {
                            switch unit.status {
                            case .confirmed:
                                Label("Отправлено", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            case .notSent(let problem):
                                Label(problem.explanation, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                            case .rejected:
                                Label("MAX отклонил запрос", systemImage: "xmark.circle")
                            case .uncertain:
                                Label("Доставка не подтверждена", systemImage: "questionmark.circle").foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
        }.listStyle(.insetGrouped)
    }
}

struct NativeForwardedHeader: View {
    let attribution: NativeForwardAttribution
    let senderName: String?
    var tint: Color = .accentColor

    private var heading: String {
        if let name = attribution.originalChatName { return "Переслано из \(name)" }
        if let senderName, !senderName.isEmpty { return "Переслано от \(senderName)" }
        return "Пересланное сообщение"
    }

    var body: some View {
        Label(heading, systemImage: "arrowshape.turn.up.right.fill")
            .font(.caption.bold())
            .foregroundStyle(tint)
            .lineLimit(2)
    }
}
