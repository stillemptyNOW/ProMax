import SwiftUI

extension View {
    func confirmLocalSessionRemoval(_ shown: Binding<Bool>, onRemove: @escaping () -> Void) -> some View {
        confirmationDialog("Удалить сессию только с этого iPhone?",isPresented:shown,titleVisibility:.visible) {
            Button("Удалить локальную сессию",role:.destructive,action:onRemove)
            Button("Отмена",role:.cancel) {}
        } message: {
            Text("Web Push и удалённая сессия MAX не отключаются. Если подписка была подключена, уведомления могут продолжить приходить. Сначала отключите Web Push в ProMax. Если вход недоступен, отключите уведомления веб-приложения в настройках iPhone. Сессию можно завершить в MAX.")
        }
    }
}

struct Access: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.colorScheme) var scheme
    @Environment(\.proMaxAppearance) private var appearance
    @AppStorage(LoginDevice.key) private var storedDevice = LoginDevice.standard.name
    @State private var previewDevice = LoginDevice.standard
    private var model: LoginDevice { ScreenshotFixture.active ? previewDevice : LoginDevice.restore(storedDevice) }
    @State private var country = LoginCountry.catalog["RU"]!
    @State private var digits = ""
    @State private var choosingCountry = false
    @State private var editingDevice = false
    @State private var createAccount = false
    private var registering: Bool { session.stage == .registration }
    private var validName: Bool {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        return !name.isEmpty && name.count <= 64 && name.rangeOfCharacter(from:.controlCharacters) == nil
    }
    @State private var input = ""
    @State private var confirm = false
    @State private var confirmReset = false
    private var phone: Bool { session.stage == .initial }
    private var code: Bool { session.stage == .code }
    private var headline: String {
        switch session.stage {
        case .registration: "Создание аккаунта MAX"
        case .code: "Код подтверждения"
        case .password: "Второй пароль"
        case .offline: "Нет соединения"
        default: "Вход в MAX"
        }
    }
    private func send(register:Bool = false) {
        let selected = phone ? country : nil
        let value: String
        if let selected {
            guard let number = selected.number(digits) else { return }
            value = number
        } else { value = input }
        let stage = session.stage
        input = ""
        Task {
            guard session.stage == stage, !session.busy else { return }
            await session.authenticate(value,country:selected,confirmRegistration:register)
        }
    }
    @ViewBuilder private var credentialsInput: some View {
        if phone {
            HStack(spacing:10) {
                Button {
                    Task {
                        await session.loadLoginCountries()
                        choosingCountry = session.stage == .initial && !session.loginCountries.isEmpty
                    }
                } label: {
                    HStack(spacing:5) {
                        Text(country.flag).font(.title2)
                        Text(country.prefix).monospacedDigit()
                        Image(systemName:"chevron.down").font(.caption2)
                    }.frame(minHeight:44)
                }.buttonStyle(.plain).accessibilityLabel(country.name + " " + country.prefix)
                    .accessibilityIdentifier("login-country")
                Divider().frame(height:24)
                LoginPhoneField(country:country,digits:$digits).frame(height:48)
            }.padding(.horizontal,16).frame(minHeight:56).chatGlass()
            Button { editingDevice = true } label: {
                HStack {
                    Label("Device Spoof",systemImage:"iphone")
                    Spacer()
                    Text(model.name).lineLimit(1).foregroundStyle(.secondary)
                    Image(systemName:"chevron.right").font(.caption)
                }.font(.subheadline).padding(.horizontal,16).frame(minHeight:50).chatGlass()
            }.buttonStyle(.plain).accessibilityIdentifier("login-device")
        } else {
            HStack {
                Image(systemName:registering ? "person" : "lock").foregroundStyle(.secondary)
                if registering {
                    TextField("Имя",text:$input).textContentType(.givenName)
                } else if code {
                    TextField("Код",text:$input).keyboardType(.numberPad).textContentType(.oneTimeCode)
                } else {
                    SecureField("Пароль MAX",text:$input).textContentType(.password)
                }
            }.font(.title3).padding(.horizontal,20).frame(minHeight:56).chatGlass()
        }
    }

    var body: some View {
        Group {
            if session.busy { LoadingFox(syncing: session.stage == .syncing) }
            else { form }
        }
        .onChange(of:session.stage) { _,_ in input = "" }
    }

    private var form: some View {
        ScrollView {
            VStack(spacing:18) {
                VStack(spacing:16) {
                    ProMaxBrandCapsule()
                    Text(headline).font(.headline).foregroundStyle(.secondary)
                }.padding(.top,40).padding(.bottom,8)
                if let failure = session.removalFailure {
                    Text(failure.message).multilineTextAlignment(.center)
                    if failure == .unavailable {
                        Button("Повторить проверку") { Task { await session.authenticate() } }
                    } else {
                        Button("Повторить удаление", role: .destructive) { confirmReset = true }
                            .accessibilityIdentifier("retry-local-logout")
                            .confirmLocalSessionRemoval($confirmReset) { input = ""; session.clear() }
                    }
                } else if session.stage == .offline {
                    Button("Повторить подключение") { Task { await session.authenticate() } }.buttonStyle(.borderedProminent)
                } else {
                    credentialsInput
                    VStack(alignment:.leading,spacing:9) {
                        Label(phone ? "Перед входом" : "Безопасность",systemImage:"exclamationmark.shield.fill")
                            .font(.subheadline.bold()).foregroundStyle(scheme == .dark ? Color.yellow : Color.brown)
                        Text(registering ? "MAX предложил создать новый аккаунт. Проверьте имя перед подтверждением." : phone ? "ProMax — экспериментальный клиент. Без двухэтапной проверки вход может завершить другие сеансы MAX." : code ? "Проверьте сообщения в MAX. Код может прийти туда вместо SMS. Никому его не сообщайте." : "Введите пароль двухэтапной проверки MAX. Не передавайте его другим людям.")
                        if phone && model != .standard {
                            Text("Подмена меняет имя, ОС и параметры экрана в сессии. Часовой пояс — UTC. IP остаётся видимым. MAX может запросить дополнительную проверку.")
                        }
                    }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading).padding(16)
                        .background(.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:22))
                    Button {
                        if phone { confirm = true } else if registering { createAccount = true } else { send() }
                    } label: {
                        Text(phone ? "Получить код" : registering ? "Создать аккаунт" : "Продолжить").font(.headline).frame(maxWidth:.infinity,minHeight:28)
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .disabled(phone ? country.number(digits) == nil : registering ? !validName : input.isEmpty)
                    if code {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            if let left = session.secondsUntilCodeResend {
                                Button(left == 0 ? "Отправить код повторно" : "Повторить запрос через \(left) с") {
                                    Task { await session.resendLoginCode() }
                                }
                                .disabled(left != 0 || session.busy)
                                .accessibilityIdentifier("login-code-resend")
                            }
                        }
                    }
                    Text("MAX видит IP и идентификатор установки. Точная версия iOS и местный часовой пояс не отправляются. Сессия WEB хранится в Связке ключей.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if code || registering || session.stage == .password {
                    Button("Вернуться к номеру") { input = ""; session.cancelLoginChallenge() }
                        .accessibilityIdentifier("login-change-phone")
                } else if !phone {
                    Button("Начать заново") { confirmReset = true }
                        .confirmLocalSessionRemoval($confirmReset) { input = ""; session.clear() }
                }
            }.frame(maxWidth:440).padding(.horizontal,22).padding(.bottom,24).frame(maxWidth:.infinity)
        }.scrollDismissesKeyboard(.interactively)
        .background {
            if appearance == .oled { ProMaxOLEDPalette.canvas.ignoresSafeArea() }
            else { RadialGradient(colors:[.indigo.opacity(0.19),Color(uiColor:.systemBackground)],center:.top,startRadius:5,endRadius:470).ignoresSafeArea() }
        }
        .sheet(isPresented:$choosingCountry) {
            LoginCountriesView(list:session.loginCountries,selected:country) { next in
                if country != next { digits = ""; country = next }
            }
        }
        .sheet(isPresented:$editingDevice) {
            LoginDeviceEditor(draft:model) { next in
                if ScreenshotFixture.active { previewDevice = next } else { storedDevice = next.encoded }
            }
        }
        .confirmationDialog("Создать новый аккаунт MAX?",isPresented:$createAccount,titleVisibility:.visible) {
            Button("Создать аккаунт MAX") { send(register:true) }
            Button("Отмена",role:.cancel) {}
        }
        // A compact confirmationDialog may omit the cancel button in iOS 26.
        // This is a consequential request, so provide an explicit, accessible
        // cancellation action in the real modal alert.
        .alert("Запросить код MAX?",isPresented:$confirm) {
            Button("Запросить код") { send() }
            Button("Отмена",role:.cancel) {}
        } message: {
            Text("Без 2FA другие сеансы MAX могут завершиться.")
        }
    }
}
