import SwiftUI
import Combine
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
    case profile, deviceProfile, confirmations, notifications, chats, appearance, archive, studio, toolbox, badge, transfer, updates, website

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
        case .toolbox: "Плагины"
        case .badge: "Значок ProMax"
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
        case .chats: "Приветствие эмодзи"
        case .appearance: "Тема, OLED Black, иконка, панель вкладок"
        case .archive: "Локальные фотоистории"
        case .studio: "ElevenLabs"
        case .toolbox: "Встроенные инструменты текста"
        case .badge: "Видимость для приглашённых участников"
        case .transfer: "Экспорт и импорт"
        case .updates: "Версия приложения"
        case .website: "Информация о проекте"
        }
    }
    // The two adjacent profile routes affect different places. Explain that
    // distinction before a tap, not only in search results.
    var explainsScope: Bool { self == .profile || self == .deviceProfile }

    var keywords: String {
        switch self {
        case .profile: "ID дата регистрации MAX"
        case .deviceProfile: "редактировать поменять фотографию локальный профиль имя цвет iPhone"
        case .confirmations: "защита чаты и звонки безопасность"
        case .notifications: "звук фон доставка уведомлений"
        case .chats: "приветствие сообщения жесты двойное касание редактирование"
        case .appearance: "светлая тёмная темная системная клавиатура иконка приложения"
        case .archive: "альбом фото истории"
        case .studio: "голос аудио звук"
        case .toolbox: "команды плагины ProMax Tools раскладка чек-лист"
        case .badge: "белая лиса приватность приглашения ProMax"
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
        case .toolbox: "puzzlepiece.extension"
        case .badge: "person.crop.circle.badge.plus"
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
        case .toolbox: .indigo
        case .badge: Color(white:0.4)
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

// Captured at rendering time; a new account or a new connection never
// inherits an old tap. The optional draft room is a real generation witness
// when one already exists; opening settings never opens or reads a draft.
struct SettingsOwnProfileLease: Hashable {
    let owner: Int
    let token: UUID
    let witness: NativeDraftSendLedger.Room?
}

struct SettingsOwnProfileGate {
    private(set) var lease: SettingsOwnProfileLease?

    mutating func revoke() { lease = nil }

    mutating func observe(owner:Int,ready:Bool,busy:Bool,witness:NativeDraftSendLedger.Room?) {
        guard ready, !busy, owner > 0 else { revoke(); return }
        let verifiedWitness = witness.flatMap { $0.account == owner ? $0 : nil }
        if let current = lease, current.owner == owner {
            if let original = current.witness {
                // A missing/replaced verified room revokes the existing
                // scope. Only an observed authenticated state grants again.
                if original != verifiedWitness { revoke() }
                return
            }
            if verifiedWitness == nil { return }
        }
        lease = .init(owner:owner,token:UUID(),witness:verifiedWitness)
    }

    func permits(_ captured:SettingsOwnProfileLease?,owner:Int,ready:Bool,busy:Bool,
                 currentWitness:NativeDraftSendLedger.Room?) -> Bool {
        guard ready, !busy, owner > 0, let captured, captured == lease,
              captured.owner == owner else { return false }
        if let original = captured.witness { return currentWitness == original }
        return true
    }
}

// MaxSession's raw socket generation is private. Subscribe synchronously to
// its real auth publishers (busy becomes true before any reconnect/close;
// loss and logout publish non-ready), rather than coalesced view onChange
// alone. Retain the genuine existing ledger witness when one is available.
@MainActor private final class SettingsOwnProfileScope: ObservableObject {
    @Published private(set) var lease: SettingsOwnProfileLease?
    private var gate = SettingsOwnProfileGate()
    private weak var session: MaxSession?
    private var observers = Set<AnyCancellable>()

    func bind(_ session:MaxSession) {
        guard self.session !== session else { return }
        observers.removeAll()
        self.session = session
        gate.revoke()
        publish()

        session.$busy.sink { [weak self,weak session] busy in
            guard let self,let session,self.session === session else { return }
            // @Published emits before the property's stored value changes.
            self.observe(session:session,ready:session.stage == .ready,busy:busy)
        }.store(in:&observers)
        session.$stage.sink { [weak self,weak session] stage in
            guard let self,let session,self.session === session else { return }
            self.observe(session:session,ready:stage == .ready,busy:session.busy)
        }.store(in:&observers)
        session.$draftLedger.sink { [weak self,weak session] ledger in
            guard let self,let session,self.session === session,
                  let active = self.gate.lease else { return }
            if let witness = active.witness {
                if ledger.room(chat:witness.chat) != witness {
                    self.gate.revoke()
                    self.publish()
                }
            } else if let witness = self.firstWitness(session:session,ledger:ledger) {
                // Upgrade to a real existing generation anchor without
                // preserving a previously captured weaker lease.
                self.gate.observe(owner:session.account,ready:session.stage == .ready,
                                  busy:session.busy,witness:witness)
                self.publish()
            }
        }.store(in:&observers)
    }

    func unbind(_ session:MaxSession) {
        guard self.session === session else { return }
        observers.removeAll()
        self.session = nil
        gate.revoke()
        publish()
    }

    private func firstWitness(session:MaxSession,ledger:NativeDraftSendLedger) -> NativeDraftSendLedger.Room? {
        for id in session.chats.keys {
            if let room = ledger.room(chat:id),room.account == session.account { return room }
        }
        return nil
    }

    private func observe(session:MaxSession,ready:Bool,busy:Bool) {
        let witness: NativeDraftSendLedger.Room?
        if let original = gate.lease?.witness {
            witness = session.draftLedger.room(chat:original.chat)
        } else if ready && !busy {
            witness = firstWitness(session:session,ledger:session.draftLedger)
        } else { witness = nil }
        gate.observe(owner:session.account,ready:ready,busy:busy,witness:witness)
        publish()
    }

    private func publish() {
        if lease != gate.lease { lease = gate.lease }
    }

    func permits(_ captured:SettingsOwnProfileLease?,session:MaxSession) -> Bool {
        guard self.session === session else { return false }
        let witness = captured.flatMap { $0.witness }.flatMap { session.draftLedger.room(chat:$0.chat) }
        return gate.permits(captured,owner:session.account,ready:session.stage == .ready,
                            busy:session.busy,currentWitness:witness)
    }
}

private enum SettingsRoute: Hashable {
    case search, proMax, item(SettingsItem), ownProfile(SettingsOwnProfileLease)
    case chatSettings(NativeChatListConnectionScope?)
    case badge(SettingsOwnProfileLease)
}

struct NativeSettingsHome: View {
    @Environment(Updates.self) private var updates
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.proMaxThemePreset) private var themePreset
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var session: MaxSession
    @State private var compact = false
    @State private var path: [SettingsRoute] = []
    @StateObject private var ownProfileScope = SettingsOwnProfileScope()
    @State private var resolved: MaxContactMetadata?
    @State private var resolvedLease: SettingsOwnProfileLease?
    private static let scrollSpace = "settings-home-scroll"
    private var canvas: Color {
        if appearance == .oled { return .black }
        return Color(uiColor:.systemGroupedBackground)
    }
    private var panel: Color {
        scheme == .dark ? Color(red:0.095,green:0.095,blue:0.105) : Color(uiColor:.secondarySystemGroupedBackground)
    }
    private var heroGlow: Color {
        // A faint graphite wash, not an opaque, full-width colored cover.
        if appearance == .oled { return .black }
        if themePreset != .system { return themePreset.accent(fallback:.indigo).opacity(scheme == .dark ? 0.18 : 0.14) }
        return scheme == .dark ? Color(red:0.12,green:0.15,blue:0.19) : Color(red:0.36,green:0.42,blue:0.50).opacity(0.16)
    }
    private var profileAccessibilityValue: String { "\(heroTitle) · \(heroDetail)" }
    private var ready: Bool { ownProfileScope.permits(ownProfileScope.lease,session:session) }
    private var displayName: String? {
        guard ready else { return nil }
        let cached = NativeSettingsIdentity.trimmed(session.names[session.account])
        let scoped = resolvedLease == ownProfileScope.lease && resolved?.id == session.account
        return cached ?? (scoped ? NativeSettingsIdentity.trimmed(resolved?.name) : nil)
    }
    private var heroTitle: String { displayName ?? "Мой профиль" }
    private var heroDetail: String { ready ? "MAX · ID \(session.account)" : "Аккаунт MAX недоступен" }
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some View {
        NavigationStack(path:$path) {
            // The header owns its own fixed-height layout lane. Neither
            // the scroll view nor an offscreen hero can overlap its controls.
            VStack(spacing:0) {
                headerControls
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
                            VStack(spacing:12) {
                                card([.profile,.deviceProfile])
                                brandRow
                                card([.notifications,.confirmations,.chats,.appearance])
                                card([.archive,.studio])
                                card([.transfer])
                            }.padding(.horizontal,16).padding(.top,8)
                             // Even short lists can scroll the hero clear of the pinned toolbar.
                             .frame(minHeight:max(0,viewport.size.height),alignment:.top)
                        }
                    }
                    .coordinateSpace(name:Self.scrollSpace)
                    .safeAreaInset(edge:.bottom,spacing:0) { Color.clear.frame(height:20).accessibilityHidden(true) }
                    .onPreferenceChange(SettingsHeroBottom.self) { y in
                        let next = NativeSettingsHeaderMotion.compact(current:compact,heroBottomInScroll:y)
                        guard compact != next else { return }
                        withAnimation(reduceMotion ? nil : .spring(response:0.28,dampingFraction:0.94)) { compact = next }
                    }
                }
            }
            .background(canvas.ignoresSafeArea())
            .navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden,for:.navigationBar)
            .navigationDestination(for:SettingsRoute.self) { route in
                page(route)
                    .toolbar(route == .item(.deviceProfile) ? .hidden : .visible,for:.navigationBar)
                    .toolbar(.hidden,for:.tabBar)
            }
            .task(id:ownProfileScope.lease) {
                resolved = nil
                resolvedLease = nil
                guard let captured = ownProfileScope.lease, ownProfileScope.permits(captured,session:session),
                      NativeSettingsIdentity.trimmed(session.names[captured.owner]) == nil else { return }
                let identity = try? await session.contactMetadata(captured.owner)
                guard !Task.isCancelled, ownProfileScope.permits(captured,session:session),
                      identity?.id == captured.owner else { return }
                resolved = identity
                resolvedLease = captured
            }
        }
        // Bind to the entire settings navigation stack, not its root page:
        // pushing the actual profile must not cancel the lease. Leaving the
        // stack or its tab cancels all observers and invalidates old taps.
        .onAppear { ownProfileScope.bind(session) }
        .onDisappear {
            ownProfileScope.unbind(session)
            clearStaleProfileRoutes()
        }
        .onChange(of:ownProfileScope.lease) { _,_ in clearStaleProfileRoutes() }
        .onChange(of:session.account) { _,_ in clearStaleProfileRoutes() }
        .onChange(of:session.stage) { _,_ in clearStaleProfileRoutes() }
        .onChange(of:session.busy) { _,_ in clearStaleProfileRoutes() }
    }

    private func openOwnProfile(_ captured:SettingsOwnProfileLease?) {
        guard let captured, ownProfileScope.permits(captured,session:session) else { return }
        path.append(.ownProfile(captured))
    }

    private func clearStaleProfileRoutes() {
        if let index = path.firstIndex(where:{ route in
            switch route {
            case .ownProfile(let captured), .badge(let captured): return !ownProfileScope.permits(captured,session:session)
            default: break
            }
            return false
        }) {
            path.removeSubrange(index...)
        }
    }

    private func avatar(side:CGFloat) -> some View {
        let initials = NativeSettingsIdentity.initials(displayName)
        // No local profile photo or unverified server avatar is substituted
        // for MAX identity. The neutral name-derived fallback stays honest.
        return ZStack {
            Circle().fill(LinearGradient(
                colors:[Color(red:0.25,green:0.28,blue:0.32),Color(red:0.12,green:0.14,blue:0.17)],
                startPoint:.topLeading,endPoint:.bottomTrailing))
            Circle().strokeBorder(LinearGradient(
                colors:[.white.opacity(0.30),.white.opacity(0.07)],
                startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:0.8)
            if initials.isEmpty {
                Image(systemName:"person.fill").font(.system(size:side * 0.43,weight:.medium))
            } else {
                Text(initials).font(.system(size:side * 0.37,weight:.semibold,design:.rounded))
                    .minimumScaleFactor(0.7).lineLimit(1)
            }
        }.frame(width:side,height:side).foregroundStyle(.white).accessibilityHidden(true)
    }

    private var heroBackdrop: some View {
        ZStack {
            LinearGradient(colors:[heroGlow,heroGlow.opacity(0.22),.clear],
                           startPoint:.top,endPoint:.bottom)
            RadialGradient(colors:[heroGlow.opacity(0.62),.clear],
                           center:.init(x:0.5,y:0.26),startRadius:0,endRadius:128)
        }
        // A real transparent bottom edge blends with the black/grouped
        // canvas in both themes; no abrupt rectangular cover boundary.
        .mask(LinearGradient(stops:[.init(color:.black,location:0),
                                    .init(color:.black,location:0.48),
                                    .init(color:.clear,location:1)],
                             startPoint:.top,endPoint:.bottom))
        .ignoresSafeArea(edges:.top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glass<S:InsettableShape>(_ shape:S) -> some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(scheme == .dark ? Color(white:0.15).opacity(0.58) : Color.white.opacity(0.55))
        }
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.16),lineWidth:0.8)
                .allowsHitTesting(false)
        }
    }

    private var identityHero: some View {
        let captured = ownProfileScope.lease
        let enabled = !compact && ownProfileScope.permits(captured,session:session)
        return VStack(spacing:0) {
            Button {
                guard !compact else { return }
                openOwnProfile(captured)
            } label: {
                VStack(spacing:4) {
                    avatar(side:64)
                    HStack(spacing:5) {
                        Text(heroTitle).font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Image(systemName:"chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }.foregroundStyle(.primary)
                    Text(heroDetail).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal,24).padding(.vertical,2)
                .frame(maxWidth:.infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .allowsHitTesting(enabled)
            .accessibilityLabel("Открыть профиль MAX")
            .accessibilityValue(Text(profileAccessibilityValue))
            .accessibilityIdentifier("settings-open-profile")
        }
        // The fixed header is now a sibling above this scroll content,
        // so the hero no longer needs a padding spacer beneath an overlay.
        .padding(.bottom,6)
        .background { heroBackdrop }
        .accessibilityHidden(compact)
    }

    private var pinnedProfile: some View {
        let captured = ownProfileScope.lease
        let enabled = compact && ownProfileScope.permits(captured,session:session)
        return HStack(spacing:0) {
            Button {
                guard compact else { return }
                openOwnProfile(captured)
            } label: {
                HStack(spacing:7) {
                    avatar(side:24)
                    Text(heroTitle).font(.subheadline.weight(.semibold))
                        .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8)
                    Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal,14)
                .frame(minHeight:38)
                .background { glass(Capsule()).allowsHitTesting(false).accessibilityHidden(true) }
                .frame(minHeight:44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .allowsHitTesting(enabled)
            .accessibilityLabel("Открыть профиль MAX")
            .accessibilityValue(Text(profileAccessibilityValue))
            .accessibilityIdentifier("settings-compact-title")
        }
        .frame(maxWidth:216)
        .transition(.opacity)
    }

    private var headerControls: some View {
        // Equal side lanes keep the title centered without using an
        // overlay. Search remains a stable independent 44pt Button even
        // while the middle lane animates between the expanded and pinned
        // title. The button appends the same actual navigation route.
        HStack(spacing:8) {
            Color.clear.frame(width:NativeSettingsHeaderMotion.controlSize,
                              height:NativeSettingsHeaderMotion.controlSize)
                .allowsHitTesting(false).accessibilityHidden(true)
            Group {
                if compact {
                    pinnedProfile
                } else {
                    Text("Настройки").font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("settings-expanded-title")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth:.infinity)
            Button {
                path.append(.search)
            } label: {
                Image(systemName:"magnifyingglass").font(.system(size:17,weight:.semibold))
                    .foregroundStyle(.primary)
                    .frame(width:40,height:40)
                    .background { glass(Circle()).allowsHitTesting(false).accessibilityHidden(true) }
                    .frame(width:NativeSettingsHeaderMotion.controlSize,
                           height:NativeSettingsHeaderMotion.controlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Поиск в настройках")
            .accessibilityIdentifier("settings-open-search")
        }
        .padding(.horizontal,12)
        .frame(height:NativeSettingsHeaderMotion.headerHeight)
        .background {
            if compact {
                Rectangle().fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges:.top).allowsHitTesting(false).accessibilityHidden(true)
            } else {
                heroGlow.ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false).accessibilityHidden(true)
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
                    card([.appearance,.studio,.toolbox,.badge,.transfer])
                    card([.updates,.website])
                    Text("ProMax не собирает телеметрию. У MAX и ElevenLabs свои правила обработки данных.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,4)
                }.padding(16)
            }.background(canvas).navigationTitle("ProMax")
        case .ownProfile(let captured):
            if ownProfileScope.permits(captured,session:session), let scope = session.chatListConnectionScope {
                MyProfile(ownScope:scope)
            } else {
                unavailableProfile
            }
        case .chatSettings(let captured):
            NativeChatSettings(scope:captured)
        case .badge(let captured):
            if ownProfileScope.permits(captured,session:session) {
                NativeProMaxBadgeSettings().id(captured.token)
            } else { unavailableProfile }
        case .item(let item):
            switch item {
            // Profile entry points use a captured .ownProfile lease, never
            // an unscoped route that could display a newly signed-in account.
            case .profile: unavailableProfile
            case .deviceProfile: LocalProfile()
            case .confirmations: NativeConfirmationSettings()
            case .notifications: NativeNotificationSettings()
            case .chats: NativeChatSettings(scope:nil)
            case .appearance: NativeAppearanceSettings()
            case .archive: StoryArchive()
            case .studio: VoiceStudio()
            case .toolbox: NativeProMaxToolsSettings()
            case .badge: unavailableProfile
            case .transfer: NativeSettingsTransferView()
            case .updates: UpdateScreen()
            case .website:
                // External site is always a Link, including in search.
                Link("Открыть сайт ProMax",destination:Self.websiteURL)
            }
        }
    }

    private var unavailableProfile: some View {
        ContentUnavailableView("Аккаунт MAX недоступен",systemImage:"person.crop.circle.badge.exclamationmark")
            .navigationTitle("Мой профиль MAX")
            .background(canvas)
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
            .foregroundStyle(.secondary).accessibilityHidden(true)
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
        let detail = subtitle || item.explainsScope ? item.detail : ""
        Group {
            if item == .website {
                Link(destination:Self.websiteURL) { row(item,subtitle:subtitle) }
                    .buttonStyle(.plain).accessibilityLabel(Text(item.title))
            } else if item == .profile {
                let captured = ownProfileScope.lease
                Button { openOwnProfile(captured) } label: { row(item,subtitle:subtitle) }
                    .buttonStyle(.plain)
                    .disabled(!ownProfileScope.permits(captured,session:session))
                    .accessibilityLabel(Text(item.title))
            } else if item == .badge {
                let captured = ownProfileScope.lease
                Button {
                    if let captured, ownProfileScope.permits(captured,session:session) { path.append(.badge(captured)) }
                } label: { row(item,subtitle:subtitle) }
                    .buttonStyle(.plain).disabled(!ownProfileScope.permits(captured,session:session))
                    .accessibilityLabel(Text(item.title)).accessibilityIdentifier("promax-badge-open")
            } else if item == .chats {
                // Capture the exact verified account and connection on this
                // navigation action, not the account later shown in settings.
                NavigationLink(value:SettingsRoute.chatSettings(session.chatListConnectionScope)) { row(item,subtitle:subtitle) }
                    .buttonStyle(.plain).accessibilityLabel(Text(item.title))
            } else {
                NavigationLink(value:SettingsRoute.item(item)) { row(item,subtitle:subtitle) }
                    .buttonStyle(.plain).accessibilityLabel(Text(item.title))
            }
        }.accessibilityValue(Text(detail))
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
                if subtitle || item.explainsScope {
                    Text(item.detail).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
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
    @EnvironmentObject private var protection: NativeAppProtection
    @EnvironmentObject private var session: MaxSession
    private var scope: NativeAppProtectionPolicy.Scope {
        guard session.stage == .ready else { return .access }
        guard let scope = session.chatListConnectionScope else { return .awaitingVerifiedConnection }
        return .init(owner:scope.owner,generation:scope.generation)
    }
    private var verifiedScope: Bool {
        if case .authenticated = scope { return scope.valid }
        return false
    }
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
            if !ScreenshotFixture.active {
                Section {
                    Button(protection.policy.configuration == .enabled ? "Отключить блокировку ProMax" : "Включить блокировку ProMax") {
                        let action: NativeAppProtectionPolicy.Purpose = protection.policy.configuration == .enabled ? .disable : .enable
                        Task { await protection.authenticate(action,current:{ scope }) }
                    }.disabled(protection.busy || !verifiedScope || protection.policy.configuration == .unknown)
                    if let issue = protection.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("Блокировка приложения")
                } footer: {
                    Text("Face ID, Touch ID или код-пароль iPhone. Защита действует на всё приложение и все аккаунты на этом устройстве. После ухода в фон и смены сессии доступ нужно подтвердить снова. Она не шифрует данные и не скрывает системные уведомления.")
                }
            }
        }.proMaxList().proMaxBars().navigationTitle("Подтверждения")
    }
}

private struct NativeChatSettings: View {
    @EnvironmentObject private var session:MaxSession
    @Environment(\.scenePhase) private var phase
    @State private var active=false
    @AppStorage private var taps:String
    let scope:NativeChatListConnectionScope?

    init(scope:NativeChatListConnectionScope?) {
        self.scope=scope
        _taps=AppStorage(wrappedValue:MessageTapPreferences().encoded,
            MessageTapPreferences.storageKey(owner:scope?.owner ?? 0) ?? MessageTapPreferences.unavailableStorageKey)
    }

    private var canConfigure:Bool {
        active && phase == .active && !ScreenshotFixture.active &&
        scope != nil && session.chatListConnectionScope == scope
    }
    private var doubleEdit: Binding<Bool> {
        Binding(get: { canConfigure && MessageTapPreferences(restoring:taps).doubleTap == .edit }, set: { enabled in
            guard canConfigure,let scope else { return }
            session.setEditorTapEnabled(enabled,for:scope)
        })
    }
    @AppStorage(NativeLinkPreview.key) private var linkCards = NativeLinkPreview.defaultValue
    @AppStorage("showGreeting") private var greeting = false
    var body: some View {
        Form {
            Section {
                Toggle("Карточки ссылок",isOn:$linkCards).proMaxRow()
                    .accessibilityIdentifier("settings-link-cards")
            } footer: {
                Text("Для всех аккаунтов на этом iPhone. Заголовок запрашивается у сайта только по вашей команде.")
            }
            Section {
                Toggle("Приветствие эмодзи",isOn:$greeting).proMaxRow()
            } footer: { Text("Приветствие добавляется в черновик. Оно не отправляется автоматически.") }
            Section {
                Toggle("Редактировать двойным касанием",isOn:doubleEdit).proMaxRow()
                    .disabled(!canConfigure)
                    .accessibilityHint("Открывает редактор своего текста в MAX. Сохранение вручную.")
            } header: { Text("Жесты в MAX") } footer: {
                Text("Настройка действует только для этого аккаунта на iPhone. Дважды коснитесь своего текстового сообщения; для отправки правки нажмите «Сохранить». Удаление у всех тройным касанием пока недоступно.")
                if !canConfigure { Text("Для изменения подключитесь к аккаунту MAX и заново откройте эту страницу.") }
            }
        }.proMaxList().proMaxBars().navigationTitle("Чаты")
            .onAppear { active=true }
            .onDisappear { active=false }
    }
}

private struct NativeAppearanceSettings: View {
    @Environment(\.proMaxAppearance) private var effectiveAppearance
    @Environment(\.nativeTabEditorLayout) private var tabEditorLayout
    @Environment(\.proMaxThemePreset) private var themePreset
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
                NavigationLink("Панель вкладок") {
                    if let tabEditorLayout { NativeTabSettings(encoded:tabEditorLayout) }
                }
                    .disabled(tabEditorLayout == nil).proMaxRow()
                    .accessibilityIdentifier("native-tab-editor-open")
                NavigationLink("Иконка приложения") { IconPicker() }.proMaxRow()
            }
            Section {
                NavigationLink { NativeThemePresetSettings() } label: {
                    HStack {
                        Text("Палитра ProMax")
                        Spacer()
                        Text(themePreset.title).foregroundStyle(.secondary)
                    }
                }.proMaxRow().accessibilityLabel("Палитра ProMax").accessibilityValue(Text(themePreset.title))
                    .accessibilityIdentifier("native-theme-presets-open")
            } header: {
                Text("Цветовая тема")
            } footer: {
                Text("Цвета акцентов и сообщений. Светлая, тёмная и OLED выбираются отдельно.")
            }
        }.proMaxList().proMaxBars().navigationTitle("Оформление")
    }
}

private struct NativeThemePresetSettings: View {
    @Environment(\.proMaxThemeSelection) private var selection

    var body: some View {
        Form {
            Section {
                ForEach(NativeThemePreset.allCases,id:\.self) { preset in
                    Button { if let selection { selection.wrappedValue = preset } } label: {
                        HStack(spacing:12) {
                            RoundedRectangle(cornerRadius:10)
                                .fill(LinearGradient(colors:preset.previewColors,startPoint:.topLeading,endPoint:.bottomTrailing))
                                .frame(width:44,height:32)
                                .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(Color.primary.opacity(0.16)) }
                                .accessibilityHidden(true)
                            Text(preset.title).foregroundStyle(.primary)
                            Spacer()
                            if selection?.wrappedValue == preset {
                                Image(systemName:"checkmark").foregroundStyle(.primary).accessibilityHidden(true)
                            }
                        }.frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(selection == nil).proMaxRow()
                        .accessibilityAddTraits(selection?.wrappedValue == preset ? .isSelected : [])
                        .accessibilityValue(selection?.wrappedValue == preset ? "Выбрана" : "Не выбрана")
                        .accessibilityIdentifier("native-theme-preset-" + preset.rawValue)
                }
            } footer: {
                Text("Палитра применяется сразу и хранится на этом iPhone. Системная возвращает исходные цвета ProMax. Атмосфера, анимированные эффекты и пользовательская настройка стекла пока не перенесены.")
            }
        }.proMaxList().proMaxBars().navigationTitle("Цветовая тема")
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
                        guard !asking, let connection = session.chatListConnectionScope else { return }
                        asking = true
                        Task {
                            let granted = (try? await UNUserNotificationCenter.current()
                                .requestAuthorization(options:[.alert,.sound])) == true
                            if session.chatListConnectionScope == connection && !Task.isCancelled {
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
                }.disabled(asking || ScreenshotFixture.active || session.chatListConnectionScope == nil).proMaxRow()
                if asking { ProgressView().proMaxRow() }
                if denied {
                    Text("Разрешите уведомления в настройках iOS.")
                        .font(.footnote).foregroundStyle(.secondary).proMaxRow()
                }
            } footer: { Text("Оповещения при активном соединении ProMax с MAX.") }
            Section {
                NavigationLink("Напоминания о сообщениях") {
                    PendingMessageRemindersView(scope:session.chatListConnectionScope)
                        .id(session.chatListConnectionScope)
                }.disabled(session.chatListConnectionScope == nil).proMaxRow()
                    .accessibilityIdentifier("message-reminder-list")
            }
            Section {
                Button("Web Push для закрытого приложения") { push = true }
                    .disabled(ScreenshotFixture.active || session.stage != .ready).proMaxRow()
            } footer: { Text("Отдельное подключение через веб-приложение на этом iPhone.") }
        }.proMaxList().proMaxBars().navigationTitle("Уведомления")
        .sheet(isPresented:$push) { PushSetup().proMaxPresentation() }
    }
}
