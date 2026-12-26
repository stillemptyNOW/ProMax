import SwiftUI

@main
struct ProMaxApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session = ScreenshotFixture.makeSession()
    @AppStorage("appearance") private var appearance = 0
    @State private var updates = Updates()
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
            .onChange(of:phase) { _, value in
                if !ScreenshotFixture.active && value == .active && session.stage == .offline { Task { await session.authenticate() } }
            }
            .environmentObject(session)
            .task { if !ScreenshotFixture.active && UserDefaults.standard.bool(forKey:"autoCheck") { await updates.check() } }
            .environment(updates)
            .tint(.indigo)
            .environment(\.locale, Locale(identifier:"ru_RU"))
            .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
        }
    }
}

private struct Preferences: View {
    @Environment(Updates.self) var updates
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
                    NavigationLink { MyProfile() } label: { row("Мой профиль", "person.fill", .indigo) }
                    Section {
                        HStack(spacing: 15) {
                            Image("Mark").resizable().frame(width: 62, height: 62).clipShape(RoundedRectangle(cornerRadius: 17))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("ProMax").font(.title2.bold())
                                Text("0.1.0 Beta · На этом iPhone").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 6)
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
                            }.navigationTitle("Чаты и звонки")
                        } label: { row("Чаты и звонки", "bubble.left.fill", .green) }
                    }
                    if match("Сайт проекта ProMax") {
                        Link(destination: URL(string: "https://proma-x.xyz/")!) { row("Сайт ProMax", "globe", .blue) }
                    }
                    if match("Иконка приложения") { NavigationLink { IconPicker() } label: { row("Иконка приложения", "app.fill", .gray) } }
                    if match("Оформление") {
                        Picker(selection: $appearance) {
                            Text("Система").tag(0)
                            Text("Светлая").tag(1)
                            Text("Тёмная").tag(2)
                        } label: { row("Оформление", "paintbrush.fill", .pink) }
                    }
                } footer: { Text("ProMax не собирает телеметрию. У MAX и ElevenLabs свои правила обработки данных.") }
            }.navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
             .searchable(text: $search, prompt: "Поиск в настройках")
        }
    }
}
