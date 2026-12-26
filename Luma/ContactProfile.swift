import SwiftUI

struct MaxContactMetadataRows: View {
    let id: Int
    let registeredAt: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                UIPasteboard.general.string = String(id)
            } label: {
                HStack {
                    Text("ID MAX")
                    Spacer()
                    Text(String(id)).monospacedDigit()
                    Image(systemName: "doc.on.doc")
                }
                .foregroundStyle(.primary)
            }.accessibilityLabel("Скопировать ID MAX \(id)")
            if let registeredAt {
                LabeledContent("Дата регистрации", value: registeredAt.formatted(date: .numeric, time: .omitted))
            }
        }
    }
}

struct MaxContactProfile: View {
    @EnvironmentObject private var session: MaxSession
    let id: Int
    var knownName: String? = nil
    var showChat = true
    @State private var found: MaxContactMetadata?
    @State private var loading = true
    @State private var failed = false

    init(id: Int, knownName: String? = nil, showChat: Bool = true) {
        self.id = id
        self.knownName = knownName
        self.showChat = showChat
    }

    private var name: String? { found?.name ?? knownName }
    private var hasProfile: Bool { found != nil || knownName != nil }
    var body: some View {
        List {
            if hasProfile {
                Section {
                    #if DEBUG && targetEnvironment(simulator)
                    if ScreenshotFixture.active && id == RichScreenshotDemo.contactID {
                        RichDemoContactHeader()
                    }
                    #endif
                    Text(name ?? "MAX \(id)").font(.title2.bold())
                    MaxContactMetadataRows(id: id, registeredAt: found?.registeredAt)
                }
                if showChat, let chat = session.chats.values.first(where: { $0.peer == id }) {
                    NavigationLink("Открыть чат") { MaxConversation(chat: chat) }
                }
            }
            if loading { ProgressView("Получение данных MAX…") }
            else if failed { Text("Не удалось получить данные MAX.").foregroundStyle(.secondary) }
            else if !hasProfile { ContentUnavailableView("Пользователь не найден", systemImage: "person.crop.circle.badge.questionmark") }
        }
        .proMaxList().proMaxBars().navigationTitle("Профиль MAX")
        .task(id: session.account) {
            found = nil
            loading = true
            failed = false
            let owner = session.account
            defer { if owner == session.account && !Task.isCancelled { loading = false } }
            do {
                let result = try await session.contactMetadata(id)
                if owner == session.account && !Task.isCancelled { found = result }
            } catch {
                if owner == session.account && !Task.isCancelled { failed = true }
            }
        }
    }
}

struct MaxContactLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: MaxSession
    let id: Int
    var body: some View {
        NavigationStack {
            MaxContactProfile(id: id, knownName: session.names[id])
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}
