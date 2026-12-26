import SwiftUI
import WebKit

@main
struct ProMaxApp: App {
    @AppStorage("started") private var started = false
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("desktop") private var desktop = false
    @State private var online = false
    @State private var updates = Updates()
    var body: some Scene {
        WindowGroup {
            Group {
                if started {
                    TabView {
                        ChatsView(openWeb: { online = true }).tabItem { Label("Чаты", systemImage: "bubble.left.and.bubble.right.fill") }
                        PeopleView().tabItem { Label("Контакты", systemImage: "person.crop.circle.fill") }
                        CallsView().tabItem { Label("Звонки", systemImage: "phone.fill") }
                        Preferences().tabItem { Label("Настройки", systemImage: "gearshape.fill") }
                    }.task { if UserDefaults.standard.bool(forKey: "autoCheck") { await updates.check() } }
                } else {
                    Welcome { open in started = true; online = open }
                }
            }
            .environment(updates)
            .tint(.indigo)
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
            .sheet(isPresented: $online) { WebSession(desktop: desktop) }
        }
    }
}

private struct Welcome: View {
    @AppStorage("desktop") var desktop = false
    let finish: (Bool) -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image("Mark").resizable().frame(width: 104, height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: 26)).shadow(color: .indigo.opacity(0.23), radius: 25, y: 12)
                Text("ProMax").font(.system(size: 48, weight: .bold, design: .rounded))
                Text("Ваши записи и контакты на iPhone").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 16) {
                    Label("Профиль браузера", systemImage: "iphone").font(.headline)
                    Picker("Профиль", selection: $desktop) {
                        Text("Без подмены").tag(false)
                        Text("Компьютер").tag(true)
                    }.pickerStyle(.segmented)
                    Text("Меняет только режим отображения сайта MAX. Этот выбор доступен и в настройках.").font(.subheadline).foregroundStyle(.secondary)
                }.padding(20).background(.background, in: RoundedRectangle(cornerRadius: 24))
                Button { finish(true) } label: { Text("Перейти к входу в MAX").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                Button("Продолжить локально") { finish(false) }
                Text("Вход проходит на web.max.ru. История MAX не копируется в локальные чаты ProMax.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(.horizontal, 22).padding(.top, 65)
        }.background(Color(uiColor: .systemGroupedBackground))
    }
}

private struct WebSession: View {
    let desktop: Bool
    @Environment(\.dismiss) var dismiss
    @State private var revision = 0
    var body: some View {
        NavigationStack {
            MaxPage(desktop: desktop).id(revision)
                .navigationTitle("MAX Web").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Обновить", systemImage: "arrow.clockwise") { revision += 1 }
                        Link(destination: URL(string: "https://web.max.ru/")!) { Image(systemName: "safari") }
                    }
                }
        }
    }
}

private struct MaxPage: UIViewRepresentable {
    let desktop: Bool
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = desktop ? .desktop : .mobile
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: URL(string: "https://web.max.ru/")!))
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct Preferences: View {
    @Environment(Updates.self) var updates
    @AppStorage("appearance") var appearance = 0
    @AppStorage("desktop") var desktop = false
    @State var search = ""
    @AppStorage("showGreeting") var greeting = false
    @AppStorage("confirmFirst") var protect = true
    @AppStorage("confirmCalls") var calls = true
    @State var clear = false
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
                                    Text("Для локальных чатов и набора номера в ProMax. Стикер добавляется в черновик. MAX Web работает отдельно.")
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
                    if match("MAX Web") {
                        Toggle(isOn: $desktop) { row("Настольный сайт", "desktopcomputer", .indigo) }
                        Button("Очистить данные MAX Web", role: .destructive) { clear = true }
                            .confirmationDialog("Выйти из веб-сессии на этом iPhone?", isPresented: $clear) {
                                Button("Очистить", role: .destructive) {
                                    WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                                }
                            }
                    }
                } footer: { Text("ProMax не собирает телеметрию. У MAX Web и ElevenLabs свои правила обработки данных.") }
            }.navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
             .searchable(text: $search, prompt: "Поиск в настройках")
        }
    }
}
