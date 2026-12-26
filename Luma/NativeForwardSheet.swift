import SwiftUI

/// The caller supplies only current-account chats with safe/redacted previews.
struct NativeForwardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: NativeForwardSource
    let recipients: [NativeForwardRecipient]
    let selectSingle: (NativeForwardRecipient) -> Void
    let sendMany: @MainActor ([NativeForwardRecipient]) async -> NativeForwardReport
    let completed: (NativeForwardReport) -> Void

    @State private var search = ""
    @State private var contactsOnly = false
    @State private var multi = false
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
                        Text("Контакты").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    List(visible) { recipient in
                        Button {
                            if multi {
                                guard !sending else { return }
                                if selected.contains(recipient.id) { selected.remove(recipient.id) }
                                else if selected.count < 50 { selected.insert(recipient.id) }
                            } else {
                                selectSingle(recipient)
                                dismiss()
                            }
                        } label: { row(recipient) }
                        .buttonStyle(.plain)
                        .disabled(sending)
                    }
                    .listStyle(.plain)
                    .overlay {
                        if visible.isEmpty {
                            ContentUnavailableView("Чаты не найдены", systemImage: "magnifyingglass")
                        }
                    }
                    .searchable(text: $search, prompt: "Поиск")
                }
                if multi && report == nil {
                    footer
                }
            }
            .navigationTitle("Переслать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Закрыть")
                        .disabled(sending)
                }
                if report == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(multi ? "Отмена" : "Выбрать") {
                            multi.toggle()
                            if !multi { selected.removeAll() }
                        }.disabled(sending)
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(sending)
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
            if multi {
                Image(systemName: selected.contains(recipient.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected.contains(recipient.id) ? Color.accentColor : Color.secondary)
                    .accessibilityLabel(selected.contains(recipient.id) ? "Выбран" : "Не выбран")
            }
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
            Text(selected.count == 50 ? "Выбрано максимально 50 чатов" : source.summary)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .padding(.horizontal)
            Button {
                let targets = choices
                guard !targets.isEmpty, !sending else { return }
                sending = true
                Task { @MainActor in
                    let outcome = await sendMany(targets)
                    sending = false
                    report = outcome
                    completed(outcome)
                    if outcome.allConfirmed { dismiss() }
                }
            } label: {
                HStack {
                    if sending { ProgressView().tint(.white) }
                    Text(sending ? "Пересылка…" : sendTitle).font(.headline)
                }.frame(maxWidth: .infinity).padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .disabled(choices.isEmpty || sending)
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
                Text("Не подтверждённые операции нельзя автоматически повторять: сначала проверьте историю соответствующих чатов.")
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

/// A real forward is separate from the user's editable composer text.
struct NativeForwardComposerStrip: View {
    let source: NativeForwardSource
    let showPreview: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: showPreview) {
                HStack(spacing: 10) {
                    Image(systemName: "arrowshape.turn.up.right").font(.title3).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Пересылка: \(source.author)").font(.caption.bold()).foregroundStyle(Color.accentColor)
                        Text(source.summary).font(.subheadline).lineLimit(1).foregroundStyle(.primary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
            }.accessibilityLabel("Отменить пересылку")
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Full screen preview only. Hiding an author or caption would require a
/// different, permission-checked copy operation, so the real forward keeps them.
struct NativeForwardPreview: View {
    @Environment(\.dismiss) private var dismiss
    let source: NativeForwardSource
    let changeRecipient: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(source.author).font(.headline)
                    ForEach(source.records) { record in
                        VStack(alignment: .leading, spacing: 8) {
                            if let origin = record.attribution {
                                NativeForwardedHeader(attribution: origin, senderName: nil)
                            }
                            Text(record.summary).textSelection(.disabled)
                            if !record.kinds.isEmpty {
                                Label(NativeForwardRecord.mediaSummary(record.kinds), systemImage: "paperclip")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    }
                    Text("Автор, текст и вложения сохраняются в серверной пересылке. Скрытие автора и подписей пока не поддерживается.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button { dismiss(); changeRecipient() } label: {
                        Label("Изменить получателя", systemImage: "arrow.left.arrow.right")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.bordered)
                    Button(role: .destructive) { dismiss(); cancel() } label: {
                        Label("Не пересылать", systemImage: "xmark")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.bordered)
                }.padding()
            }
            .navigationTitle("Пересылаемое сообщение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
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
