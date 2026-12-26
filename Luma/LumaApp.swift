import SwiftUI
import UIKit

// Keep a UIKit cover above the actual application window before iOS takes its
// task-switcher snapshot. A SwiftUI scenePhase overlay is also present at the
// root as a conservative fallback. Neither mechanism claims to block active
// screenshots or recordings.
private struct PrivacySnapshotAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> PrivacySnapshotAnchorView {
        PrivacySnapshotAnchorView(frame: .zero)
    }

    func updateUIView(_ uiView: PrivacySnapshotAnchorView, context: Context) {
        uiView.maintainCover()
    }
}

private final class PrivacySnapshotAnchorView: UIView {
    private weak var observedWindow: UIWindow?
    private var covering = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillHide(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillHide(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillHide(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillHide(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard observedWindow !== window else { return }
        observedWindow = window
        guard let window else { return }
        // A newly attached window starts covered unless it is already active.
        covering = !isActuallyActive(window)
        if covering { maintainCover() } else { removeCover(from: window) }
    }

    // willResignActive occurs before the state has necessarily changed. This
    // installation is immediate, without waiting for a SwiftUI render pass.
    @objc private func appWillHide(_ notification: Notification) {
        covering = true
        maintainCover()
    }

    @objc private func appDidActivate(_ notification: Notification) {
        revealIfActuallyActive()
    }

    @objc private func sceneWillHide(_ notification: Notification) {
        guard let scene = observedWindow?.windowScene,
              let source = notification.object as? UIWindowScene, source === scene else { return }
        covering = true
        maintainCover()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = observedWindow?.windowScene,
              let source = notification.object as? UIWindowScene, source === scene else { return }
        revealIfActuallyActive()
    }

    private func isActuallyActive(_ window: UIWindow) -> Bool {
        UIApplication.shared.applicationState == .active &&
            window.windowScene?.activationState == .foregroundActive
    }

    private func revealIfActuallyActive() {
        guard let window = observedWindow, isActuallyActive(window) else { return }
        covering = false
        removeCover(from: window)
    }

    fileprivate func maintainCover() {
        guard covering, let window = observedWindow else { return }
        UIView.performWithoutAnimation {
            // Search the current window rather than retaining a cover from an
            // older SwiftUI representable. Rebuilding the root must not create
            // stacked privacy views.
            let shield = window.subviews.compactMap { $0 as? PrivacySnapshotCoverView }.first
                ?? PrivacySnapshotCoverView(frame: window.bounds)
            shield.frame = window.bounds
            if shield.superview !== window { window.addSubview(shield) }
            window.bringSubviewToFront(shield)
            shield.setNeedsLayout()
            shield.layoutIfNeeded()
        }
    }

    private func removeCover(from window: UIWindow) {
        UIView.performWithoutAnimation {
            for cover in window.subviews where cover is PrivacySnapshotCoverView {
                cover.removeFromSuperview()
            }
        }
    }
}

private final class PrivacySnapshotCoverView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        // Use an opaque color, never a blur (which can still reveal content).
        isOpaque = true
        backgroundColor = .systemBackground
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Содержимое ProMax скрыто"
        accessibilityViewIsModal = true

        let title = UILabel()
        title.text = "ProMax"
        title.font = .preferredFont(forTextStyle: .title1)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .label
        title.textAlignment = .center

        let message = UILabel()
        message.text = "Содержимое скрыто"
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [title, message])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.accessibilityElementsHidden = true
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }
}

@main
struct ProMaxApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = ScreenshotFixture.makeSession()
    @AppStorage("appearance") private var appearance = 0
    @State private var updates = Updates()
    private var effectiveAppearance: NativeAppearance { ScreenshotFixture.appearanceOverride ?? NativeAppearance(storageValue:appearance) }
    var body: some Scene {
        WindowGroup {
            Group {
                if session.stage == .ready {
                    TabView {
                        MaxHome().tabItem { Label("Чаты", systemImage: "bubble.left.and.bubble.right.fill") }
                        MaxDirectory().tabItem { Label("Контакты", systemImage: "person.crop.circle.fill") }
                        MaxCallLog().tabItem { Label("Звонки", systemImage: "phone.fill") }
                        Preferences().tabItem { Label("Настройки", systemImage: "gearshape.fill") }
                    }
                    .alert(item: $session.callInbox.current) { call in
                        let name = session.names[call.caller] ?? "MAX \(call.caller)"
                        return Alert(title: Text("Входящий звонок MAX"), message: Text("\(name). Для ответа откройте MAX."), dismissButton: .default(Text("Закрыть")))
                    }
                    .task { await ScreenshotFixture.presentCall(session) }
                    .task(id: session.callInbox.current?.id) {
                        guard let id = session.callInbox.current?.id else { return }
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        if session.callInbox.current?.id == id { session.callInbox.current = nil }
                    }
                } else {
                    Access()
                        .task { await ScreenshotFixture.prepareAccess(session) }
                        .alert("ProMax",isPresented:Binding(get:{ session.issue != nil },set:{ if !$0 { session.issue = nil } })) {
                            Button("Закрыть") { session.issue = nil }
                        } message: { Text(session.issue ?? "") }
                }
            }
            .background {
                PrivacySnapshotAnchor()
                    .accessibilityHidden(true)
            }
            .overlay {
                if phase != .active {
                    Color(uiColor: .systemBackground)
                        .ignoresSafeArea()
                        .overlay {
                            VStack(spacing: 8) {
                                Text("ProMax").font(.title)
                                Text("Содержимое скрыто").foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Содержимое ProMax скрыто")
                }
            }
            .onChange(of:phase) { _, value in
                if !ScreenshotFixture.active && value == .active && session.stage == .offline { Task { await session.authenticate() } }
            }
            .environmentObject(session)
            .task { if !ScreenshotFixture.active && UserDefaults.standard.bool(forKey:"autoCheck") { await updates.check() } }
            .environment(updates)
            .tint(.indigo)
            .environment(\.locale, Locale(identifier:"ru_RU"))
            .proMaxCanvas()
            .environment(\.proMaxAppearance,effectiveAppearance)
            .preferredColorScheme(effectiveAppearance.colorScheme)
        }
    }
}

private struct Preferences: View {
    @Environment(Updates.self) var updates
    @Environment(\.proMaxAppearance) private var effectiveAppearance
    @AppStorage("appearance") var appearance = 0
    @State var search = ""
    @AppStorage("showGreeting") var greeting = false
    @AppStorage("confirmFirst") var protect = true
    @AppStorage("confirmCalls") var calls = true
    func match(_ title: String) -> Bool { search.isEmpty || title.localizedCaseInsensitiveContains(search) }
    func row(_ title: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(title).foregroundStyle(.primary) } icon: {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(color, in: RoundedRectangle(cornerRadius: 8))
        }.padding(.vertical, 4)
    }
    var body: some View {
        NavigationStack {
            List {
                if match("Мой профиль") {
                    NavigationLink { MyProfile() } label: { row("Мой профиль", "person.fill", .indigo) }.proMaxRow()
                    Section {
                        HStack(spacing: 15) {
                            Image("Mark").resizable().frame(width: 62, height: 62).clipShape(RoundedRectangle(cornerRadius: 17))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("ProMax").font(.title2.bold())
                                Text("0.1.0 Beta · На этом iPhone").font(.subheadline).foregroundStyle(.secondary)
                                #if DEBUG && targetEnvironment(simulator)
                                if ScreenshotFixture.active {
                                    Text("Снимок: " + effectiveAppearance.title).font(.caption).foregroundStyle(.secondary)
                                }
                                #endif
                            }
                        }.padding(.vertical, 6).proMaxRow()
                    }
                }
                Section {
                    if match("Архив историй") { NavigationLink { StoryArchive() } label: { row("Архив историй", "clock.arrow.circlepath", .blue) } }
                    if match("Голосовая студия ElevenLabs") { NavigationLink { VoiceStudio() } label: { row("Голосовая студия", "waveform", .purple) } }
                    if match("Обновления сертификат") {
                        NavigationLink { UpdateScreen() } label: { row("Обновления", "arrow.down.circle.fill", .green) }.badge(updates.asset == nil ? 0 : 1)
                    }
                }
                Section {
                    if match("Чаты стикер звонок сообщение защита") {
                        NavigationLink {
                            Form {
                                Section {
                                    Toggle("Приветственный стикер", isOn: $greeting)
                                    Toggle("Подтверждать первое сообщение", isOn: $protect)
                                    Toggle("Подтверждать звонки", isOn: $calls)
                                } footer: {
                                    Text("Приветствие добавляется в черновик. Подтверждение звонков относится к набору номера.")
                                }
                            }.proMaxList().proMaxBars().navigationTitle("Чаты и звонки")
                        } label: { row("Чаты и звонки", "bubble.left.fill", .green) }
                    }
                    if match("Сайт проекта ProMax") {
                        Link(destination: URL(string: "https://proma-x.xyz/")!) { row("Сайт ProMax", "globe", .blue) }
                    }
                    if match("Настройки по ссылке экспорт импорт перенос") {
                        NavigationLink { NativeSettingsTransferView() } label: { row("Настройки по ссылке", "link", .indigo) }
                    }
                    if match("Иконка приложения") { NavigationLink { IconPicker() } label: { row("Иконка приложения", "app.fill", .gray) } }
                    if match("Оформление OLED Black клавиатура") {
                        Picker(selection: Binding(get:{ effectiveAppearance.storageValue },set:{ if ScreenshotFixture.appearanceOverride == nil { appearance=$0 } })) {
                            Text("Система").tag(0)
                            Text("Светлая").tag(1)
                            Text("Тёмная").tag(2)
                            Text(NativeAppearance.oled.title).tag(3)
                        } label: { row("Оформление", "paintbrush.fill", .pink) }.disabled(ScreenshotFixture.appearanceOverride != nil).proMaxRow()
                        if effectiveAppearance == .oled {
                            Text("ProMax использует тёмный стиль интерфейса. Цвет клавиатуры задаёт iOS или выбранная клавиатура.")
                                .font(.caption).foregroundStyle(.secondary).proMaxRow()
                        }
                    }
                } footer: { Text("ProMax не собирает телеметрию. У MAX и ElevenLabs свои правила обработки данных.") }
            }.proMaxList().proMaxBars(tabBar:true).navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
             .searchable(text: $search, prompt: "Поиск в настройках")
        }
    }
}
