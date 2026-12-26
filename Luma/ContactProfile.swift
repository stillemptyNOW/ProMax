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

private struct ContactProfileActionLabel: View {
    @Environment(\.proMaxAppearance) private var appearance
    let title: String
    let icon: String
    var enabled = true
    var body: some View {
        VStack(spacing:5) {
            Image(systemName:icon).font(.system(size:20,weight:.medium))
                .frame(width:44,height:44)
                .background(appearance == .oled ? ProMaxOLEDPalette.elevated : Color(uiColor:.tertiarySystemFill),in:Circle())
                .overlay {
                    Circle().strokeBorder(appearance == .oled ? ProMaxOLEDPalette.controlOutline : .clear,lineWidth:1)
                        .allowsHitTesting(false)
                }
            Text(title).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(enabled ? Color.primary : Color.secondary)
        .frame(maxWidth:.infinity,minHeight:52)
        .contentShape(Rectangle())
    }
}

struct MaxContactProfile: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let id: Int
    var knownName: String? = nil
    var showChat = true
    @State private var found: MaxContactMetadata?
    @State private var loading = true
    @State private var failed = false
    @State private var openingChat = false

    init(id: Int, knownName: String? = nil, showChat: Bool = true) {
        self.id = id
        self.knownName = knownName
        self.showChat = showChat
    }

    private var name: String? { found?.name ?? knownName }
    private var hasProfile: Bool { found != nil || knownName != nil }
    private var knownChat: RemoteChat? { session.chats.values.filter { $0.peer == id }.max { $0.time < $1.time } }
    private var canOpenChat: Bool { !showChat || knownChat != nil }
    private var knownMuted: Bool? {
        guard let chat = knownChat, chat.knownMetadata.contains(.muted) else { return nil }
        return chat.muted
    }
    private var initials: String {
        (name ?? "").split(whereSeparator:{ $0.isWhitespace }).prefix(2)
            .map { String($0.prefix(1)) }.joined().uppercased()
    }

    var body: some View {
        List {
            if hasProfile {
                Section {
                    VStack(spacing:10) {
                        #if DEBUG && targetEnvironment(simulator)
                        if ScreenshotFixture.active && id == RichScreenshotDemo.contactID {
                            RichDemoContactHeader()
                        } else {
                            neutralAvatar
                        }
                        #else
                        neutralAvatar
                        #endif
                        Text(name ?? "MAX \(id)").font(.title2.bold()).multilineTextAlignment(.center)
                        actionRow
                        if !canOpenChat {
                            Text("Открытие нового чата из профиля пока недоступно.")
                                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        Text("Звонок и изменение уведомлений пока не подключены.")
                            .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if let knownMuted {
                            Text(knownMuted ? "Уведомления чата отключены" : "Уведомления чата включены")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth:.infinity).padding(.vertical,8).proMaxRow()
                }
                Section("Информация MAX") {
                    MaxContactMetadataRows(id:id,registeredAt:found?.registeredAt).proMaxRow()
                }
                #if DEBUG && targetEnvironment(simulator)
                if ScreenshotFixture.active && id == RichScreenshotDemo.contactID {
                    Section("Демонстрационные данные") {
                        RichDemoContactDetails().proMaxRow()
                    }
                }
                #endif
            }
            if loading { ProgressView("Получение данных MAX…").proMaxRow() }
            else if failed { Text("Не удалось получить данные MAX.").foregroundStyle(.secondary).proMaxRow() }
            else if !hasProfile { ContentUnavailableView("Пользователь не найден", systemImage: "person.crop.circle.badge.questionmark").proMaxRow() }
        }
        .proMaxList().proMaxBars().navigationTitle("Профиль MAX")
        .navigationDestination(isPresented:$openingChat) {
            if let chat = knownChat { MaxConversation(chat:chat) }
        }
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
    private var neutralAvatar: some View {
        ZStack {
            Circle().fill(appearance == .oled ? ProMaxOLEDPalette.elevated : Color(uiColor:.tertiarySystemFill))
            if initials.isEmpty {
                Image(systemName:"person.fill").font(.system(size:42))
            } else {
                Text(initials).font(.system(size:40,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.55)
            }
        }
        .foregroundStyle(Color.primary)
        .frame(width:106,height:106)
        .accessibilityHidden(true)
    }

    private var actionRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing:10) {
                    HStack { messageAction; callAction }
                    HStack { muteAction; moreAction }
                }
            } else {
                HStack(alignment:.top,spacing:4) {
                    messageAction; callAction; muteAction; moreAction
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var messageAction: some View {
        Button {
            if showChat { openingChat = true }
            else { dismiss() }
        } label: {
            ContactProfileActionLabel(title:"Чат",icon:"message.fill",enabled:canOpenChat)
        }
        .disabled(!canOpenChat)
        .accessibilityLabel("Открыть чат")
    }

    private var callAction: some View {
        Button {} label: {
            ContactProfileActionLabel(title:"Звонок",icon:"phone.fill",enabled:false)
        }
        .disabled(true)
        .accessibilityLabel("Звонок пока недоступен")
    }

    private var muteAction: some View {
        Button {} label: {
            ContactProfileActionLabel(title:"Звук",icon:knownMuted == true ? "bell.slash.fill" : "bell.fill",enabled:false)
        }
        .disabled(true)
        .accessibilityLabel("Изменение уведомлений пока недоступно")
    }

    private var moreAction: some View {
        Menu {
            Button("Скопировать ID MAX",systemImage:"doc.on.doc") { UIPasteboard.general.string = String(id) }
            if let name {
                Button("Скопировать имя",systemImage:"person") { UIPasteboard.general.string = name }
            }
        } label: {
            ContactProfileActionLabel(title:"Ещё",icon:"ellipsis")
        }
        .accessibilityLabel("Действия профиля")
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
