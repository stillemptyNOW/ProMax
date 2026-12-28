import SwiftUI

/// Separate ProMax relationship UI; not a MAX profile, check mark, E2EE or
/// activity indicator. Production remains disabled until an authorized adapter
/// exists. Only the explicit DEBUG simulator test flag admits synthetic data.
struct NativeProMaxBadgeSettings: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.proMaxAppearance) private var appearance
    @State private var policy = ProMaxBadgePolicy()
    @State private var scope = ProMaxBadgePolicy.Scope(viewer:"pm_11111111111111111111111111111111",epoch:UUID())
    private let peer = "pm_22222222222222222222222222222222"
    private let fixtureResponse = Data(#"{"kind":"promax-fox","color":"white","max_mapping_verified":false,"ttl":30}"#.utf8)
    private var fixture: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ScreenshotFixture.active && ProcessInfo.processInfo.arguments.contains("--promax-badge-fixture")
        #else
        false
        #endif
    }
    private var canvas:Color { appearance == .oled ? .black : Color(uiColor:.systemGroupedBackground) }
    private var panel:Color { appearance == .oled ? Color(white:0.065) : Color(uiColor:.secondarySystemGroupedBackground) }
    private func turnOnFixture() {
        guard fixture,phase == .active else { return }
        policy.bind(scope)
        policy.confirmedConsent(true,scope:scope)
    }
    private func previewConnection() {
        guard fixture,phase == .active else { return }
        if let ticket = policy.begin(owner:peer,scope:scope,online:true,now:ProcessInfo.processInfo.systemUptime) {
            policy.accept(ticket,json:fixtureResponse,online:true,now:ProcessInfo.processInfo.systemUptime)
        }
    }
    private func clear() { policy.reset(); scope = .init(viewer:scope.viewer,epoch:UUID()) }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if fixture {
                    Label("Тестовая сцена · без сервера",systemImage:"info.circle")
                        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("promax-badge-fixture-marker")
                }
                VStack(alignment:.leading,spacing:8) {
                    Text("Значок ProMax").font(.title2.weight(.semibold))
                    Text("Белая лиса для участников ProMax. Не подтверждает личность MAX, статус онлайн или безопасность общения.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(16).background(panel,in:RoundedRectangle(cornerRadius:18))
                VStack(alignment:.leading,spacing:12) {
                    if fixture {
                        Toggle("Показывать участникам",isOn:Binding(get:{ policy.consent },set:{ value in
                            guard fixture,phase == .active else { return }
                            if value { turnOnFixture() } else { policy.confirmedConsent(false,scope:scope) }
                        })).accessibilityIdentifier("promax-badge-consent")
                        Text("Только приглашённые участники. Ваши контакты MAX не передаются.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Label("Значок выключен",systemImage:"info.circle")
                        Text("Авторизация на сервере ProMax недоступна. Данные не отправляются.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if fixture && policy.consent {
                        Button("Принять тестовое приглашение",action:previewConnection)
                            .accessibilityIdentifier("promax-badge-preview-accept")
                    }
                }.padding(16).background(panel,in:RoundedRectangle(cornerRadius:18))
                if fixture && policy.consent {
                    TimelineView(.periodic(from:.now,by:1)) { _ in
                        VStack(alignment:.leading,spacing:12) {
                            Text("Тестовый участник ProMax").font(.subheadline.weight(.semibold))
                            if policy.visible(owner:peer,scope:scope,online:phase == .active,now:ProcessInfo.processInfo.systemUptime) {
                                HStack(spacing:8) {
                                    Image("Mark").renderingMode(.original).resizable().scaledToFit().frame(width:24,height:24).accessibilityHidden(true)
                                    Text("Участник ProMax").font(.caption.weight(.medium))
                                }.padding(.horizontal,10).padding(.vertical,6)
                                 .background(.black,in:Capsule()).foregroundStyle(.white)
                                 .overlay { Capsule().strokeBorder(.white.opacity(0.25),lineWidth:1) }
                                 .accessibilityElement(children:.ignore)
                                 .accessibilityLabel("Значок ProMax, не проверка личности MAX")
                                 .accessibilityIdentifier("promax-badge-relationship")
                                Button("Отозвать тестовую связь",role:.destructive) { policy.invalidateLease() }
                                    .accessibilityIdentifier("promax-badge-preview-revoke")
                            } else {
                                Text("Значок недоступен").font(.footnote).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("promax-badge-hidden")
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
                         .background(panel,in:RoundedRectangle(cornerRadius:18))
                    }
                }
            }.padding(16)
        }.background(canvas).navigationTitle("Значок ProMax").navigationBarTitleDisplayMode(.inline)
         .privacySensitive()
         .onChange(of:phase) { _,next in if next != .active { clear() } }
         .onDisappear { clear() }
    }
}
