import SwiftUI
import UIKit
import Combine

// Keep a UIKit cover above the actual application window before iOS takes its
// task-switcher snapshot. A SwiftUI scenePhase overlay is also present at the
// root as a conservative fallback. Neither mechanism claims to block active
// screenshots or recordings.
private struct PrivacySnapshotAnchor: UIViewRepresentable {
    let mayReveal: @MainActor () -> Bool
    func makeUIView(context: Context) -> PrivacySnapshotAnchorView {
        let view = PrivacySnapshotAnchorView(frame:.zero)
        view.mayReveal = mayReveal
        return view
    }

    func updateUIView(_ uiView: PrivacySnapshotAnchorView, context: Context) {
        uiView.mayReveal = mayReveal
        uiView.refreshAdmission()
    }
}

private final class PrivacySnapshotAnchorView: UIView {
    private weak var observedWindow: UIWindow?
    private var covering = true
    private var lifecycleHidden = true
    var mayReveal: @MainActor () -> Bool = { false }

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
        lifecycleHidden = !isActuallyActive(window)
        covering = lifecycleHidden || !mayReveal()
        if covering { maintainCover() } else { removeCover(from: window) }
    }

    // willResignActive occurs before the state has necessarily changed. This
    // installation is immediate, without waiting for a SwiftUI render pass.
    @objc private func appWillHide(_ notification: Notification) {
        lifecycleHidden = true
        covering = true
        maintainCover()
    }

    @objc private func appDidActivate(_ notification: Notification) {
        activated()
    }

    @objc private func sceneWillHide(_ notification: Notification) {
        guard let scene = observedWindow?.windowScene,
              let source = notification.object as? UIWindowScene, source === scene else { return }
        lifecycleHidden = true
        covering = true
        maintainCover()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = observedWindow?.windowScene,
              let source = notification.object as? UIWindowScene, source === scene else { return }
        activated()
    }

    private func activated() {
        guard let window = observedWindow, isActuallyActive(window) else { return }
        lifecycleHidden = false
        refreshAdmission()
    }

    private func isActuallyActive(_ window: UIWindow) -> Bool {
        UIApplication.shared.applicationState == .active &&
            window.windowScene?.activationState == .foregroundActive
    }

    private func revealIfActuallyActive() {
        guard !lifecycleHidden, let window = observedWindow, isActuallyActive(window), mayReveal() else { return }
        covering = false
        removeCover(from: window)
    }

    fileprivate func refreshAdmission() {
        guard let window = observedWindow else { return }
        if !lifecycleHidden, isActuallyActive(window), mayReveal() { revealIfActuallyActive() }
        else { covering = true; maintainCover() }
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
            if shield.superview !== window {
                window.addSubview(shield)
                // Resign only once, after concealing the app. iOS owns the keyboard.
                window.endEditing(true)
            }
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

final class PrivacySnapshotCoverView: UIView {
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
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Содержимое ProMax скрыто"
        accessibilityViewIsModal = true

        let fox = UIImageView(image:UIImage(named:"PrivacyFox"))
        fox.contentMode = .scaleAspectFit
        fox.isAccessibilityElement = false
        fox.translatesAutoresizingMaskIntoConstraints = false
        fox.widthAnchor.constraint(equalToConstant:116).isActive = true
        fox.heightAnchor.constraint(equalToConstant:116).isActive = true

        let message = UILabel()
        message.text = "Содержимое скрыто"
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .lightGray
        message.textAlignment = .center
        message.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [fox, message])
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
    @StateObject private var incoming = NativeIncomingCoordinator()
    @StateObject private var protection = NativeAppProtection()
    @AppStorage("appearance") private var appearance = 0
    @AppStorage(NativeThemePreset.storageKey) private var themePresetRaw = NativeThemePreset.system.rawValue
    // The existing screenshot fixture always begins at the original native
    // default and edits only transient state, never real device preferences.
    @State private var fixtureThemePreset = NativeThemePreset.system
    private var themeSelection: Binding<NativeThemePreset> {
        Binding(get:{ ScreenshotFixture.active ? fixtureThemePreset : NativeThemePreset.restore(themePresetRaw) },
                set:{ value in
                    if ScreenshotFixture.active { fixtureThemePreset = value }
                    else { themePresetRaw = value.rawValue }
                })
    }
    @State private var updates = Updates()
    private var effectiveAppearance: NativeAppearance { ScreenshotFixture.appearanceOverride ?? NativeAppearance(storageValue:appearance) }
    private var protectionScope: NativeAppProtectionPolicy.Scope {
        guard session.stage == .ready else { return .access }
        guard let scope = session.chatListConnectionScope else { return .awaitingVerifiedConnection }
        return .init(owner:scope.owner,generation:scope.generation)
    }
    private var canRecoverProtectedConnection: Bool {
        session.stage == .ready && !session.busy && protection.permitsConnectionRecovery(protectionScope,active:phase == .active)
    }
    private func recoverProtectedConnection() {
        guard canRecoverProtectedConnection else { return }
        Task {
            guard canRecoverProtectedConnection else { return }
            await session.authenticate()
        }
    }
    var body: some Scene {
        WindowGroup {
            let route = session.incomingCallRoute
            let admitted = protection.permits(protectionScope,active:phase == .active)
            Group {
                if !admitted {
                    NativeAppLockScreen(protection:protection,current:{ protectionScope },
                        recoverConnection:canRecoverProtectedConnection ? { recoverProtectedConnection() } : nil)
                } else if session.stage == .ready {
                    NativePrimaryTabs()
                    .alert(item: incoming.unavailableBinding(session)) { call in
                        let name = session.names[call.caller] ?? "MAX \(call.caller)"
                        return Alert(title: Text("Входящий звонок"), message: Text("\(name). Нативный ответ пока недоступен."), dismissButton: .default(Text("Закрыть")))
                    }
                    .fullScreenCover(item: incoming.presentationBinding(session)) { owner in
                        NativeCallScreen(presentation: owner.presentation,
                                         onDismiss: { incoming.dismiss(owner.id) })
                    }
                    .task { await ScreenshotFixture.presentCall(session) }
                    .task(id: session.callInbox.current?.noticeID) {
                        guard let notice = session.callInbox.current?.noticeID else { return }
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        session.callInbox.expireUnclaimedNotice(notice)
                    }
                } else {
                    Access()
                        .task { await ScreenshotFixture.prepareAccess(session) }
                        .alert("ProMax",isPresented:Binding(get:{ session.issue != nil },set:{ if !$0 { session.issue = nil } })) {
                            Button("Закрыть") { session.issue = nil }
                        } message: { Text(session.issue ?? "") }
                }
            }
            .task(id: route) { await incoming.reconcile(session, route: route) }
            .proMaxNativeCallFixture()
            .background {
                // Do not uncover an old admitted tree on activation after a
                // background relock. A rendered lock shell is safe to reveal.
                PrivacySnapshotAnchor(mayReveal:{ !admitted || protection.permits(protectionScope,active:UIApplication.shared.applicationState == .active) })
                    .accessibilityHidden(true)
            }
            .overlay {
                if phase != .active {
                    Color.black
                        .ignoresSafeArea()
                        .overlay {
                            VStack(spacing: 8) {
                                Image("PrivacyFox").resizable().scaledToFit().frame(width:116,height:116)
                                Text("Содержимое скрыто").foregroundStyle(Color(uiColor:.lightGray))
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Содержимое ProMax скрыто")
                }
            }
            .onChange(of:phase) { _, value in
                protection.updateScene(value,current:protectionScope)
                if !ScreenshotFixture.active && value == .active && session.stage == .offline &&
                    protection.permits(protectionScope,active:true) { Task { await session.authenticate() } }
            }
            .onChange(of:protectionScope) { _, value in protection.select(value) }
            // UIKit and SwiftUI activation can arrive in either order after
            // system authentication; consume only once both are active.
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
                if phase == .active { protection.updateScene(phase,current:protectionScope) }
            }
            .task { protection.prepare(scope:protectionScope,scene:phase) }
            .environmentObject(protection)
            .environmentObject(session)
            .task { if !ScreenshotFixture.active && UserDefaults.standard.bool(forKey:"autoCheck") { await updates.check() } }
            .environment(updates)
            .tint(themeSelection.wrappedValue.accent(fallback:.indigo))
            .environment(\.proMaxThemePreset,themeSelection.wrappedValue)
            .environment(\.proMaxThemeSelection,themeSelection)
            .environment(\.locale, Locale(identifier:"ru_RU"))
            .proMaxCanvas()
            .environment(\.proMaxAppearance,effectiveAppearance)
            .preferredColorScheme(effectiveAppearance.colorScheme)
        }
    }
}

private struct NativePrimaryTabs: View {
    @ViewBuilder var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        if NativeTabEditorFixture.active {
            NativeFixturePrimaryTabs()
        } else if ScreenshotFixture.active {
            // Ordinary screenshot tests always have the default layout.
            NativePrimaryTabSurface(encoded:.constant(TabBarLayout().encoded),editable:false)
        } else {
            NativeStoredPrimaryTabs()
        }
        #else
        NativeStoredPrimaryTabs()
        #endif
    }
}

private struct NativeStoredPrimaryTabs: View {
    @AppStorage(TabBarLayout.storageKey) private var encoded = TabBarLayout().encoded
    var body: some View {
        NativePrimaryTabSurface(encoded:$encoded,editable:true)
    }
}

#if DEBUG && targetEnvironment(simulator)
// Only the explicitly launched synthetic UI regression gets a mutable
// in-memory layout. It creates no UserDefaults suite, reads no stored
// tab preference, and cannot persist changes to a real installation.
private struct NativeFixturePrimaryTabs: View {
    @State private var encoded = TabBarLayout().encoded
    var body: some View {
        NativePrimaryTabSurface(encoded:$encoded,editable:true)
    }
}
#endif

// The fixture and production use the same actual TabView, stable tags,
// selection normalization and editor binding; only the storage differs.
private struct NativePrimaryTabSurface: View {
    @Binding var encoded:String
    let editable:Bool
    @State private var selected: PrimaryTab = .chats

    private var layout: TabBarLayout { TabBarLayout(restoring:encoded) }

    var body: some View {
        TabView(selection:Binding(
            get:{ layout.resolvedSelection(selected) },
            set:{ selected = layout.resolvedSelection($0) }
        )) {
            ForEach(layout.order) { tab in
                root(tab)
                    .tabItem { Label(tab.title,systemImage:tab.symbol) }
                    .tag(tab)
            }
        }
        .environment(\.nativeTabEditorLayout,editable ? $encoded:nil)
        .onChange(of:layout) { _,next in
            selected = next.resolvedSelection(selected)
        }
    }

    @ViewBuilder private func root(_ tab: PrimaryTab) -> some View {
        switch tab {
        case .chats: MaxHome()
        case .contacts: MaxDirectory()
        case .calls: MaxCallLog()
        case .settings: NativeSettingsHome()
        }
    }
}
