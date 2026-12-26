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
    case profile, deviceProfile, confirmations, notifications, chats, appearance, archive, studio, transfer, updates, website

    var title: String {
        switch self {
        case .profile: "Мой профиль"
        case .deviceProfile: "Профиль на iPhone"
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
        case .deviceProfile: "Фото, цвет и заметки только на этом устройстве"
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
        case .profile: "ID дата регистрации MAX"
        case .deviceProfile: "редактировать поменять фотографию локальный профиль имя цвет iPhone"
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
        case .deviceProfile: "photo"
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
        case .profile: Color(red:0.88,green:0.28,blue:0.39)
        case .deviceProfile: Color(red:0.35,green:0.40,blue:0.47)
        case .confirmations: Color(red:0.36,green:0.40,blue:0.50)
        case .notifications: Color(red:0.91,green:0.31,blue:0.31)
        case .chats: Color(red:0.10,green:0.55,blue:0.47)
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

// Coordinates are taken from the hero's bottom edge, not the rows. Only the
// two transitions change state; scrolling doesn't invalidate every row.
private struct SettingsHeroBottom: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value,nextValue()) }
}

private enum SettingsRoute: Hashable {
    case search, proMax, item(SettingsItem)
}

struct NativeSettingsHome: View {
    @Environment(Updates.self) private var updates
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var session: MaxSession
    @State private var compact = false
    @State private var resolved: MaxContactMetadata?
    private static let scrollSpace = "settings-home-scroll"
    private var canvas: Color {
        if appearance == .oled { return .black }
        return Color(uiColor:.systemGroupedBackground)
    }
    private var panel: Color {
        scheme == .dark ? Color(red:0.095,green:0.095,blue:0.105) : Color(uiColor:.secondarySystemGroupedBackground)
    }
    private var cover: Color { Color(red:0.22,green:0.26,blue:0.31) }
    private var ready: Bool { session.stage == .ready && session.account > 0 }
    private var displayName: String? {
        guard ready else { return nil }
        let cached = NativeSettingsIdentity.trimmed(session.names[session.account])
        return cached ?? (resolved?.id == session.account ? NativeSettingsIdentity.trimmed(resolved?.name) : nil)
    }
    private var heroTitle: String { displayName ?? "Мой профиль" }
    private var heroDetail: String { ready ? "MAX · ID \(session.account)" : "Аккаунт MAX недоступен" }
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment:.top) {
                GeometryReader { viewport in
                    ScrollView {
                        VStack(spacing:0) {
                            identityHero
                                .background {
                                    GeometryReader { geo in
                                        Color.clear.preference(key:SettingsHeroBottom.self,
                                            value:geo.frame(in:.named(Self.scrollSpace)).maxY)
                                    }
                                }
                            VStack(spacing:14) {
                                card([.deviceProfile])
                                card([.profile])
                                brandRow
                                card([.notifications,.confirmations,.chats,.appearance])
                                card([.archive,.studio])
                                card([.transfer])
                            }.padding(.horizontal,16).padding(.top,14)
                             // Even short lists can scroll the hero clear of the pinned toolbar.
                             .frame(minHeight:max(0,viewport.size.height - 46),alignment:.top)
                        }
                    }
                    .coordinateSpace(name:Self.scrollSpace)
                    .safeAreaInset(edge:.bottom,spacing:0) { Color.clear.frame(height:20).accessibilityHidden(true) }
                    .onPreferenceChange(SettingsHeroBottom.self) { y in
                        let next = NativeSettingsHeaderMotion.compact(current:compact, heroBottom:y)
                        guard compact != next else { return }
                        withAnimation(reduceMotion ? nil : .spring(response:0.28,dampingFraction:0.94)) { compact = next }
                    }
                }
                headerControls
            }
            .background(canvas.ignoresSafeArea())
            .navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden,for:.navigationBar)
            .navigationDestination(for:SettingsRoute.self) { route in
                page(route)
                    .toolbar(route == .item(.deviceProfile) ? .hidden : .visible,for:.navigationBar)
                    .toolbar(.hidden,for:.tabBar)
            }
            .task(id:"\(session.account):\(ready)") {
                resolved = nil
                let account = session.account
                guard ready, NativeSettingsIdentity.trimmed(session.names[account]) == nil else { return }
                let identity = try? await session.contactMetadata(account)
                guard !Task.isCancelled, ready, session.account == account, identity?.id == account else { return }
                resolved = identity
            }
        }
    }

    private func avatar(side:CGFloat) -> some View {
        let initials = NativeSettingsIdentity.initials(displayName)
        return ZStack {
            Circle().fill(Color(red:0.32,green:0.38,blue:0.46))
            Circle().strokeBorder(.white.opacity(0.20),lineWidth:1)
            if initials.isEmpty {
                Image(systemName:"person.fill").font(.system(size:side * 0.43,weight:.medium))
            } else {
                Text(initials).font(.system(size:side * 0.37,weight:.semibold,design:.rounded))
                    .minimumScaleFactor(0.7).lineLimit(1)
            }
        }.frame(width:side,height:side).foregroundStyle(.white).accessibilityHidden(true)
    }

    private var identityHero: some View {
        VStack(spacing:5) {
            avatar(side:72)
            Text(heroTitle).font(.title3.bold()).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(heroDetail).font(.subheadline).foregroundStyle(.white.opacity(0.80))
        }
        .foregroundStyle(.white)
        .padding(.horizontal,16).padding(.top,36).padding(.bottom,19)
        .frame(maxWidth:.infinity)
        .background {
            LinearGradient(colors:[cover,Color(red:0.16,green:0.19,blue:0.23)],
                           startPoint:.topLeading,endPoint:.bottomTrailing)
                .ignoresSafeArea(edges:.top)
        }
        .accessibilityHidden(compact)
    }

    private var headerControls: some View {
        ZStack {
            if compact {
                HStack(spacing:6) {
                    avatar(side:24)
                    Text(heroTitle).font(.subheadline.weight(.semibold))
                        .lineLimit(1).truncationMode(.tail)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal,60)
                .accessibilityElement(children:.combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings-compact-title")
                .transition(.opacity)
            }
            HStack {
                Spacer()
                NavigationLink(value:SettingsRoute.search) {
                    Image(systemName:"magnifyingglass").font(.system(size:16,weight:.semibold))
                        .foregroundStyle(.white)
                        .frame(width:36,height:36)
                        .background(Color(red:0.29,green:0.31,blue:0.35),in:Circle())
                        .overlay { Circle().strokeBorder(.white.opacity(0.24),lineWidth:1) }
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                 .accessibilityLabel("Поиск в настройках")
                 .accessibilityIdentifier("settings-open-search")
            }.padding(.horizontal,12)
        }
        .frame(minHeight:46)
        .background {
            if compact {
                Rectangle().fill(.regularMaterial).ignoresSafeArea(edges:.top)
            }
        }
    }

    @ViewBuilder private func page(_ route:SettingsRoute) -> some View {
        switch route {
        case .search:
            SettingsSearchPage { item in itemButton(item,subtitle:true) }
        case .proMax:
            ScrollView {
                VStack(spacing:14) {
                    card([.appearance,.studio,.transfer])
                    card([.updates,.website])
                    Text("ProMax не собирает телеметрию. У MAX и ElevenLabs свои правила обработки данных.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,4)
                }.padding(16)
            }.background(canvas).navigationTitle("ProMax")
        case .item(let item):
            switch item {
            case .profile: MyProfile()
            case .deviceProfile: LocalProfile()
            case .confirmations: NativeConfirmationSettings()
            case .notifications: NativeNotificationSettings()
            case .chats: NativeChatSettings()
            case .appearance: NativeAppearanceSettings()
            case .archive: StoryArchive()
            case .studio: VoiceStudio()
            case .transfer: NativeSettingsTransferView()
            case .updates: UpdateScreen()
            case .website:
                // External site is always a Link, including in search.
                Link("Открыть сайт ProMax",destination:Self.websiteURL)
            }
        }
    }

    private static let websiteURL = URL(string:"https://proma-x.xyz/")!
    @ViewBuilder private var brandRow: some View {
        let link = NavigationLink(value:SettingsRoute.proMax) {
            HStack(spacing:12) {
                Image("Mark").resizable().scaledToFit().frame(width:28,height:28)
                    .clipShape(RoundedRectangle(cornerRadius:7)).accessibilityHidden(true)
                Text("ProMax").font(.body.weight(.medium))
                Spacer(minLength:4)
                Text(version + " Beta").font(.subheadline).foregroundStyle(.secondary)
                chevron
            }.padding(.horizontal,12).frame(minHeight:48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(panel,in:RoundedRectangle(cornerRadius:17,style:.continuous))
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text("ProMax, \(version) Beta, на этом iPhone"))
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotFixture.active {
            link.accessibilityValue(Text(appearance.title)).accessibilityIdentifier("preview-settings-appearance")
        } else { link }
        #else
        link
        #endif
    }

    private var chevron: some View {
        Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold))
            .foregroundStyle(.tertiary).accessibilityHidden(true)
    }

    private func card(_ items:[SettingsItem]) -> some View {
        VStack(spacing:0) {
            ForEach(items,id:\.self) { item in
                if item != items.first {
                    Divider().padding(.leading,52).accessibilityHidden(true)
                }
                itemButton(item,subtitle:false)
            }
        }
        .background(panel,in:RoundedRectangle(cornerRadius:17,style:.continuous))
    }

    @ViewBuilder private func itemButton(_ item:SettingsItem,subtitle:Bool) -> some View {
        if item == .website {
            Link(destination:Self.websiteURL) { row(item,subtitle:subtitle) }
                .buttonStyle(.plain).accessibilityLabel(Text(item.title))
        } else {
            NavigationLink(value:SettingsRoute.item(item)) { row(item,subtitle:subtitle) }
                .buttonStyle(.plain).accessibilityLabel(Text(item.title))
        }
    }

    private func row(_ item: SettingsItem,subtitle:Bool) -> some View {
        HStack(spacing:12) {
            Image(systemName:item.symbol)
                .font(.system(size:15,weight:.semibold)).foregroundStyle(.white)
                .frame(width:28,height:28)
                .background(item.tint,in:RoundedRectangle(cornerRadius:7,style:.continuous))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(item.title).font(.body).foregroundStyle(.primary)
                if subtitle { Text(item.detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength:2)
            if item == .updates, updates.asset != nil {
                Image(systemName:"arrow.down.circle.fill").foregroundStyle(.tint)
                    .accessibilityLabel("Доступно обновление")
            }
            if !subtitle { chevron }
        }.padding(.horizontal,12).padding(.vertical,4)
         .frame(minHeight:48).contentShape(Rectangle())
    }
}

/// A dedicated search destination keeps the landing screen quiet. Results use
/// the same working navigation links and external link as the root, never copies.
private struct SettingsSearchPage<Row:View>: View {
    @State private var query = ""
    var row: (SettingsItem) -> Row
    private var results:[SettingsItem] {
        SettingsItem.allCases.filter { NativeSettingsSearch.matches(query,in:$0.searchText) }
    }
    var body: some View {
        List {
            ForEach(results,id:\.self) { item in
                row(item).listRowInsets(EdgeInsets(top:0,leading:0,bottom:0,trailing:0))
            }
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView.search(text:query)
            }
        }
        .navigationTitle("Поиск в настройках").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Найти настройку")
        .proMaxList().proMaxBars()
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
