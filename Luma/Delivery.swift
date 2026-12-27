import SwiftUI
import CryptoKit

struct PushBinding {
    let endpoint: String
    let secret: String
    let key: String

    init?(_ text: String) {
        guard text.utf8.count <= 4096,
              let url = URLComponents(string:text), url.scheme == "promax", url.host == "webpush",
              url.user == nil, url.password == nil, url.port == nil, url.path.isEmpty, url.fragment == nil,
              let items = url.queryItems, items.count == 3,
              let endpoint = items.first(where:{ $0.name == "endpoint" })?.value,
              Self.validAppleEndpoint(endpoint),
              let key = items.first(where:{ $0.name == "p256dh" })?.value,
              let secret = items.first(where:{ $0.name == "auth" })?.value,
              let bytes = Self.decode(key), bytes.count == 65,
              (try? P256.KeyAgreement.PublicKey(x963Representation:bytes)) != nil,
              Self.decode(secret)?.count == 16 else { return nil }
        self.endpoint = endpoint
        self.secret = secret
        self.key = key
    }
    static func validAppleEndpoint(_ value:String) -> Bool {
        guard let match = value.range(of:"^https://web\\.push\\.apple\\.com/[a-zA-Z0-9_/-]{12,2048}$",options:.regularExpression) else { return false }
        return match == value.startIndex..<value.endIndex
    }

    private static func decode(_ value:String) -> Data? {
        let bytes = value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        return Data(base64Encoded:bytes + String(repeating:"=",count:(4-bytes.count%4)%4))
    }
}

struct PushSetup: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.dismiss) var dismiss
    @State private var link = ""
    @State private var confirm = false
    @State private var working = false
    @State private var linked = false
    @State private var pending = false
    @State private var status = ""
    var body: some View {
        NavigationStack {
            List {
                Section("На этом iPhone") {
                    Link("1. Открыть сайт уведомлений",destination:URL(string:"https://proma-x.xyz/notifications/")!)
                    Text("2. В Safari выберите «Поделиться» → «На экран Домой». Откройте новую иконку и разрешите уведомления.")
                    Text("3. Создайте подписку. Выберите «Скопировать ссылку привязки» и вставьте её здесь. Используйте только свою ссылку с этого iPhone.")
                    SecureField("Ссылка привязки",text:$link).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Подключить уведомления") { confirm = true }.disabled(working || PushBinding(link) == nil || linked)
                    if !link.isEmpty && PushBinding(link) == nil { Text("Проверьте ссылку подписки Apple.").foregroundStyle(.secondary) }
                    if working { ProgressView() }
                    if !status.isEmpty { Text(status) }
                }
                if linked {
                    Section {
                        if pending { Text("MAX не подтвердил состояние подписки. Можно повторить отключение.") }
                        Button("Отключить Web Push",role:.destructive) { change(nil) }.disabled(working)
                    } footer: {
                        Text("Отключите подписку перед удалением сессии. При отсутствии сети отключите уведомления веб-приложения в настройках iPhone.")
                    }
                }
                Section("Проверка доставки") {
                    Text("Закройте ProMax и заблокируйте iPhone. Попросите отправить сообщение. Время последней доставки видно в веб-приложении. Оставьте его на экране «Домой».")
                }
            }.navigationTitle("Web Push").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() }.disabled(working) }
            .onAppear { linked = session.hasPush; pending = session.pushPending }
            .confirmationDialog("Это ваша подписка с этого iPhone? На указанный адрес будут приходить уведомления MAX.",isPresented:$confirm,titleVisibility:.visible) {
                Button("Это моя подписка") { if let binding = PushBinding(link) { change(binding) } }
            }
        }.interactiveDismissDisabled(working)
    }
    private func change(_ binding:PushBinding?) {
        working = true
        link = ""
        Task {
            do {
                try await session.bindPush(binding)
                status = binding == nil ? "Подписка отключена." : "MAX подтвердил регистрацию. Проверьте доставку."
            } catch { status = "Не удалось подтвердить изменение подписки. Проверьте подключение и разрешения." }
            linked = session.hasPush
            pending = session.pushPending
            working = false
        }
    }
}

struct ConferenceLink: View {
    @EnvironmentObject var session: MaxSession
    @State private var confirm = false
    @State private var creating = false
    @State private var url: URL?
    @State private var failed = false
    var body: some View {
        Section {
            if let url {
                Link("Открыть конференцию в MAX",destination:url)
                ShareLink(item:url) { Label("Поделиться приглашением",systemImage:"square.and.arrow.up") }
            }
            Button { confirm = true } label: { Label("Создать ссылку на звонок",systemImage:"video.badge.plus") }
                .disabled(creating || session.stage != .ready)
                .confirmationDialog("Создать конференцию MAX? Ссылка останется у вас, пока вы ей не поделитесь.",isPresented:$confirm,titleVisibility:.visible) {
                    Button("Создать") {
                        creating = true
                        Task {
                            url = try? await session.conference()
                            failed = url == nil
                            creating = false
                        }
                    }
                }
            if creating { ProgressView() }
            if failed { Text("Не удалось получить ссылку конференции.").foregroundStyle(.secondary) }
        } footer: { Text("Разговор по ссылке открывается в MAX.") }
    }
}
