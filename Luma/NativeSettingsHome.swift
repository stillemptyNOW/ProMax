import SwiftUI
import UserNotifications

/// Search only real, locally exposed settings. All words must match a row.
enum NativeSettingsSearch {
    static func matches(_ query: String, in text: String) -> Bool {
        query.split(whereSeparator: { $0.isWhitespace }).allSatisfy {
            text.localizedCaseInsensitiveContains(String($0))
        }
    }
}

private enum SettingsItem: CaseIterable, Hashable {
    case profile, confirmations, notifications, chats, appearance, archive, studio, transfer, updates, website

    var title: String {
        switch self {
        case .profile: "Мой профиль"
        case .confirmations: "Подтверждения"
        case .notifications: "Уведомления"
        case .chats: "Чаты"
        case .appearance: "Оформление"
        case .archive: "Архив историй"
        case .studio: "Голосовая студия"
        case .transfer: "Настройки по ссылке"
        case .updates: "Обновления"
        case .website: "Сайт ProMax"
        }
    }
    var detail: String {
        switch self {
        case .profile: "Аккаунт MAX"
        case .confirmations: "Первое сообщение, звонки"
        case .notifications: "Оповещения, Web Push"
        case .chats: "Приветственный стикер"
        case .appearance: "Тема, OLED Black, иконка"
        case .archive: "Локальные фотоистории"
        case .studio: "ElevenLabs"
        case .transfer: "Экспорт и импорт"
        case .updates: "Версия приложения"
        case .website: "Информация о проекте"
        }
    }
    var keywords: String {
        switch self {
        case .profile: "ID дата регистрации локальный профиль iPhone"
        case .confirmations: "защита чаты и звонки безопасность"
        case .notifications: "звук фон доставка уведомлений"
        case .chats: "приветствие сообщения"
        case .appearance: "светлая тёмная темная системная клавиатура иконка приложения"
        case .archive: "альбом фото истории"
        case .studio: "голос аудио звук"
        case .transfer: "перенос данных настройки ссылка"
        case .updates: "сертификат"
        case .website: "проект"
        }
    }
    var symbol: String {
        switch self {
        case .profile: "person.fill"
        case .confirmations: "shield.fill"
        case .notifications: "bell.fill"
        case .chats: "bubble.left.fill"
        case .appearance: "paintbrush.fill"
        case .archive: "clock.arrow.circlepath"
        case .studio: "waveform"
        case .transfer: "link"
        case .updates: "arrow.down.circle.fill"
        case .website: "globe"
        }
    }
    var tint: Color {
        switch self {
        case .profile: .indigo
        case .confirmations: Color(red:0.16,green:0.36,blue:0.61)
        case .notifications: Color(red:0.70,green:0.28,blue:0.23)
        case .chats: Color(red:0.14,green:0.42,blue:0.32)
        case .appearance: .indigo
        case .archive: Color(red:0.20,green:0.41,blue:0.56)
        case .studio: Color(red:0.39,green:0.29,blue:0.60)
        case .transfer: Color(red:0.22,green:0.39,blue:0.53)
        case .updates: Color(red:0.16,green:0.42,blue:0.31)
        case .website: .gray
        }
    }
    var searchText: String { "\(title) \(detail) \(keywords)" }
}

struct NativeSettingsHome: View {
    @Environment(Updates.self) private var updates
    @Environment(\.proMaxAppearance) private var appearance
    @EnvironmentObject private var session: MaxSession
    @State private var search = ""
    private var visible: [SettingsItem] {
        SettingsItem.allCases.filter { NativeSettingsSearch.matches(search, in:$0.searchText) }
    }
    private var searching: Bool { !search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if visible.contains(.profile) {
                    Section {
                        NavigationLink { MyProfile() } label: { profileHero }
                            .accessibilityLabel("Мой профиль")
                            .accessibilityValue(profileAccessibilityValue)
                            .proMaxRow()
                        if !searching {
                            HStack(spacing:10) {
                                ProMaxBrandCapsule()
                                Text("0.1.0 Beta · На этом iPhone")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.proMaxRow()
                            #if DEBUG && targetEnvironment(simulator)
                            if ScreenshotFixture.active {
                                Text("Снимок: " + appearance.title)
                                    .font(.caption).foregroundStyle(.secondary).proMaxRow()
                            }
                            #endif
                        }
                    }
                }
                group("Общение", items:[.confirmations,.notifications,.chats,.appearance])
                group("Инструменты", items:[.archive,.studio])
                group("Данные и приложение", items:[.transfer,.updates,.website])
                if !searching {
                    Section {
                        Text("ProMax не собирает телеметрию. У MAX и ElevenLabs свои правила обработки данных.")
                            .font(.footnote).foregroundStyle(.secondary).proMaxRow()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .proMaxList().proMaxBars(tabBar:true)
            .navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
            .searchable(text:$search,prompt:"Поиск в настройках")
            .overlay {
                if visible.isEmpty {
                    ContentUnavailableView("Ничего не найдено",systemImage:"magnifyingglass",
                                           description:Text("Попробуйте другое слово."))
                }
            }
        }
    }

    private var profileAccessibilityValue: String {
        guard session.stage == .ready, session.account > 0 else { return "Данные аккаунта недоступны" }
        let name = session.names[session.account]?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "ID \(session.account)" : "\(name), ID \(session.account)"
    }

    private var profileHero: some View {
        let own = session.stage == .ready && session.account > 0
        let name = own ? session.names[session.account]?.trimmingCharacters(in:.whitespacesAndNewlines) : nil
        let shown = name.flatMap { $0.isEmpty ? nil : $0 }
        let initials = shown.map {
            $0.split(whereSeparator:{ $0.isWhitespace }).prefix(2)
                .compactMap(\.first).map { String($0).uppercased() }.joined()
        } ?? ""
        return VStack(spacing:6) {
            ZStack {
                Circle().fill(Color(red:0.20,green:0.25,blue:0.35))
                if !initials.isEmpty {
                    Text(initials).font(.title2.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(.white)
                } else {
                    Image(systemName:"person.fill").font(.title2).foregroundStyle(.white)
                }
            }.frame(width:58,height:58).accessibilityHidden(true)
            Text(shown ?? "Мой профиль").font(.title3.weight(.semibold))
                .foregroundStyle(.primary).multilineTextAlignment(.center)
            Text(own ? "Аккаунт MAX · ID \(session.account)" : "Данные аккаунта недоступны")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if shown != nil {
                Text("Мой профиль").font(.caption.weight(.medium)).foregroundStyle(.tint)
            }
        }
        .frame(maxWidth:.infinity).padding(.vertical,8)
    }

    @ViewBuilder private func group(_ title: String, items: [SettingsItem]) -> some View {
        let rows = items.filter { visible.contains($0) }
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows,id:\.self) { item in
                    destination(item).proMaxRow()
                }
            }
        }
    }

    @ViewBuilder private func destination(_ item: SettingsItem) -> some View {
        switch item {
        case .profile:
            NavigationLink { MyProfile() } label: { row(item) }
        case .confirmations:
            NavigationLink { NativeConfirmationSettings() } label: { row(item) }
        case .notifications:
            NavigationLink { NativeNotificationSettings() } label: { row(item) }
        case .chats:
            NavigationLink { NativeChatSettings() } label: { row(item) }
        case .appearance:
            NavigationLink { NativeAppearanceSettings() } label: { row(item) }
        case .archive:
            NavigationLink { StoryArchive() } label: { row(item) }
        case .studio:
            NavigationLink { VoiceStudio() } label: { row(item) }
        case .transfer:
            NavigationLink { NativeSettingsTransferView() } label: { row(item) }
        case .updates:
            NavigationLink { UpdateScreen() } label: { row(item) }
                .badge(updates.asset == nil ? 0 : 1)
        case .website:
            Link(destination:URL(string:"https://proma-x.xyz/")!) { row(item) }
        }
    }

    private func row(_ item: SettingsItem) -> some View {
        HStack(spacing:11) {
            Image(systemName:item.symbol)
                .font(.system(size:15,weight:.semibold)).foregroundStyle(.white)
                .frame(width:30,height:30)
                .background(item.tint,in:RoundedRectangle(cornerRadius:8))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(item.title).font(.body).foregroundStyle(.primary)
                Text(item.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
        }.frame(minHeight:44).padding(.vertical,2)
    }
}

private struct NativeConfirmationSettings: View {
    @AppStorage("confirmFirst") private var first = true
    @AppStorage("confirmCalls") private var calls = true
    var body: some View {
        Form {
            Section {
                Toggle("Подтверждать первое сообщение",isOn:$first).proMaxRow()
                Toggle("Подтверждать звонки",isOn:$calls).proMaxRow()
            } footer: {
                Text("Локальная защита от случайных действий. Подтверждение звонков относится к набору номера. Эти переключатели не изменяют настройки приватности MAX.")
            }
        }.proMaxList().proMaxBars().navigationTitle("Подтверждения")
    }
}

private struct NativeChatSettings: View {
    @AppStorage("showGreeting") private var greeting = false
    var body: some View {
        Form {
            Section {
                Toggle("Приветственный стикер",isOn:$greeting).proMaxRow()
            } footer: { Text("Приветствие добавляется в черновик. Оно не отправляется автоматически.") }
        }.proMaxList().proMaxBars().navigationTitle("Чаты")
    }
}

private struct NativeAppearanceSettings: View {
    @Environment(\.proMaxAppearance) private var effectiveAppearance
    @AppStorage("appearance") private var appearance = 0

    var body: some View {
        Form {
            Section("Тема") {
                Picker("Оформление",selection:Binding(
                    get:{ effectiveAppearance.storageValue },
                    set:{ if ScreenshotFixture.appearanceOverride == nil { appearance=$0 } }
                )) {
                    Text("Система").tag(0)
                    Text("Светлая").tag(1)
                    Text("Тёмная").tag(2)
                    Text(NativeAppearance.oled.title).tag(3)
                }.pickerStyle(.inline)
                 .disabled(ScreenshotFixture.appearanceOverride != nil).proMaxRow()
                if effectiveAppearance == .oled {
                    Text("Цвет клавиатуры задаёт iOS или выбранная клавиатура.")
                        .font(.caption).foregroundStyle(.secondary).proMaxRow()
                }
            }
            Section {
                NavigationLink("Иконка приложения") { IconPicker() }.proMaxRow()
            }
        }.proMaxList().proMaxBars().navigationTitle("Оформление")
    }
}

private struct NativeNotificationSettings: View {
    @EnvironmentObject private var session: MaxSession
    @AppStorage("max.alerts") private var alerts = false
    @State private var asking = false
    @State private var denied = false
    @State private var push = false
    var body: some View {
        Form {
            Section {
                Button {
                    if alerts { alerts = false; denied = false }
                    else {
                        let viewer = session.account
                        asking = true
                        Task {
                            let granted = (try? await UNUserNotificationCenter.current()
                                .requestAuthorization(options:[.alert,.sound])) == true
                            if session.account == viewer && session.stage == .ready {
                                alerts = granted; denied = !granted
                            }
                            asking = false
                        }
                    }
                } label: {
                    HStack {
                        Text("Оповещения при подключении").foregroundStyle(.primary)
                        Spacer()
                        Text(alerts ? "Вкл." : "Выкл.").foregroundStyle(.secondary)
                    }
                }.disabled(asking || ScreenshotFixture.active || session.stage != .ready).proMaxRow()
                if asking { ProgressView().proMaxRow() }
                if denied {
                    Text("Разрешите уведомления в настройках iOS.")
                        .font(.footnote).foregroundStyle(.secondary).proMaxRow()
                }
            } footer: { Text("Оповещения при активном соединении ProMax с MAX.") }
            Section {
                Button("Web Push для закрытого приложения") { push = true }
                    .disabled(ScreenshotFixture.active || session.stage != .ready).proMaxRow()
            } footer: { Text("Отдельное подключение через веб-приложение на этом iPhone.") }
        }.proMaxList().proMaxBars().navigationTitle("Уведомления")
        .sheet(isPresented:$push) { PushSetup().proMaxPresentation() }
    }
}
