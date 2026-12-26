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

enum DeviceProfile: String, CaseIterable {
    case standard = "Без подмены"
    case duo = "iPhone Duo"
    case pro = "iPhone 15 Pro"
    var screen: String? {
        switch self {
        case .standard: nil
        case .duo: "626x890 3.0x"
        case .pro: "852x393 3.0x"
        }
    }
}

struct Access: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.colorScheme) var scheme
    @Environment(\.proMaxAppearance) private var appearance
    @AppStorage("session.profile") private var model = DeviceProfile.standard
    @State private var input = ""
    @State private var confirm = false
    @State private var confirmReset = false
    private var phone: Bool { session.stage == .initial }
    private var code: Bool { session.stage == .code }
    private var headline: String {
        switch session.stage {
        case .code: "Код подтверждения"
        case .password: "Второй пароль"
        case .offline: "Нет соединения"
        default: "Вход в MAX"
        }
    }
    private func send() {
        let value = input
        input = ""
        Task { await session.authenticate(value) }
    }
    var body: some View {
        ScrollView {
            VStack(spacing:18) {
                Image("Mark").resizable().frame(width:94,height:94)
                    .clipShape(RoundedRectangle(cornerRadius:23,style:.continuous))
                    .shadow(color:.indigo.opacity(0.24),radius:28,y:10)
                    .padding(.top,40)
                VStack(spacing:6) {
                    Text("ProMax").font(.system(size:36,weight:.bold,design:.rounded))
                    Text(headline).font(.headline).foregroundStyle(.secondary)
                }.padding(.bottom,8)
                if session.busy {
                    ProgressView(session.stage == .syncing ? "Загрузка чатов…" : "Подключение…")
                } else if let failure = session.removalFailure {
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
                    HStack {
                        Image(systemName:phone ? "phone" : "lock").foregroundStyle(.secondary)
                        if phone {
                            TextField("+7 000 000-00-00",text:$input).textContentType(.telephoneNumber).keyboardType(.phonePad)
                        } else if code {
                            TextField("Код",text:$input).keyboardType(.numberPad).textContentType(.oneTimeCode)
                        } else {
                            SecureField("Пароль MAX",text:$input).textContentType(.password)
                        }
                    }.font(.title3).padding(.horizontal,20).frame(minHeight:56).chatGlass()
                    if phone {
                        Menu {
                            Picker("Device Spoof",selection:$model) {
                                ForEach(DeviceProfile.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            HStack {
                                Label("Device Spoof",systemImage:"iphone")
                                Spacer()
                                Text(model.rawValue).foregroundStyle(.secondary)
                                Image(systemName:"chevron.up.chevron.down").font(.caption)
                            }.font(.subheadline).padding(.horizontal,16).frame(minHeight:50).chatGlass()
                        }.buttonStyle(.plain)
                    }
                    VStack(alignment:.leading,spacing:9) {
                        Label(phone ? "Перед входом" : "Безопасность",systemImage:"exclamationmark.shield.fill")
                            .font(.subheadline.bold()).foregroundStyle(scheme == .dark ? Color.yellow : Color.brown)
                        Text(phone ? "ProMax — экспериментальный клиент. Без двухэтапной проверки вход может завершить другие сеансы MAX." : code ? "Проверьте сообщения в MAX. Код может прийти туда вместо SMS. Никому его не сообщайте." : "Введите пароль двухэтапной проверки MAX. Не передавайте его другим людям.")
                        if phone && model != .standard {
                            Text("Подмена меняет имя и параметры экрана в сессии. IP и часовой пояс остаются видимыми. MAX может запросить дополнительную проверку.")
                        }
                    }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading).padding(16)
                        .background(.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:22))
                    Button {
                        if phone { confirm = true } else { send() }
                    } label: {
                        Text(phone ? "Получить код" : "Продолжить").font(.headline).frame(maxWidth:.infinity,minHeight:28)
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                        .disabled(phone ? !(7...15).contains(input.filter { $0.isASCII && $0.isNumber }.count) : input.isEmpty)
                    Text("Данные отправляются напрямую в MAX. Сессия WEB сохраняется в Связке ключей iPhone.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if !phone && !session.busy {
                    Button("Начать заново") { confirmReset = true }
                        .confirmLocalSessionRemoval($confirmReset) { input = ""; session.clear() }
                }
            }.frame(maxWidth:440).padding(.horizontal,22).padding(.bottom,24).frame(maxWidth:.infinity)
        }.scrollDismissesKeyboard(.interactively)
        .background {
            if appearance == .oled { ProMaxOLEDPalette.canvas.ignoresSafeArea() }
            else { RadialGradient(colors:[.indigo.opacity(0.19),Color(uiColor:.systemBackground)],center:.top,startRadius:5,endRadius:470).ignoresSafeArea() }
        }
        .confirmationDialog("Без 2FA другие сеансы MAX могут завершиться. Запросить код?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Запросить код") { send() }
            Button("Отмена",role:.cancel) {}
        }
    }
}
