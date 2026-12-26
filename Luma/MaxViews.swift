import SwiftUI
import UserNotifications

extension View {
    @ViewBuilder func chatGlass() -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self.background(.thinMaterial, in: Capsule())
        }
    }
}

struct MaxHome: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.scenePhase) private var phase
    @State private var input = ""
    @State private var search = ""
    @State private var signOut = false
    @State private var notes = false
    @AppStorage("max.alerts") private var alerts = false
    private var list: [RemoteChat] {
        session.chats.values.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.preview.localizedCaseInsensitiveContains(search) }.sorted { $0.time > $1.time }
    }

    var body: some View {
        NavigationStack {
            Group {
                if session.stage == .ready {
                    List(list) { chat in
                        NavigationLink { MaxConversation(chat:chat) } label: {
                            HStack(spacing:12) {
                                Text(String(chat.title.prefix(1))).font(.title2.bold()).frame(width:52,height:52).background(.indigo.gradient,in:Circle()).foregroundStyle(.white)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(chat.title).font(.headline).lineLimit(1)
                                    Text(chat.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                if chat.unread > 0 { Text("\(chat.unread)").font(.caption.bold()).padding(6).background(.indigo,in:Capsule()).foregroundStyle(.white) }
                            }
                        }
                    }.listStyle(.plain)
                    .overlay { if list.isEmpty { ContentUnavailableView("Чаты не найдены",systemImage:"magnifyingglass") } }
                    .searchable(text:$search,prompt:"Чаты и последние сообщения")
                    .refreshable { await session.authenticate() }
                } else { authorization }
            }
            .navigationTitle(session.stage == .ready ? "Чаты" : "")
            .toolbar {
                Menu {
                    Button("Локальные заметки") { notes = true }
                    if session.stage == .ready {
                        Button(alerts ? "Отключить оповещения" : "Оповещения при подключении") {
                            if alerts { alerts = false }
                            else { Task { alerts = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true } }
                        }
                    }
                    if session.stage != .initial {
                        Button("Удалить сессию с устройства",role:.destructive) { signOut = true }.disabled(session.busy)
                    }
                } label: { Label("Меню",systemImage:"ellipsis.circle") }
            }
            .confirmationDialog("Удалить локальную сессию? Активные устройства можно отключить в MAX.",isPresented:$signOut,titleVisibility:.visible) {
                Button("Удалить",role:.destructive) { session.clear(); input = ""; search = "" }
            }
        }
        .sheet(isPresented:$notes) { ChatsView() }
        .task { if session.stage == .initial { await session.authenticate() } }
        .onChange(of:phase) { _, value in
            if value == .active && session.stage == .offline { Task { await session.authenticate() } }
        }
        .alert("ProMax",isPresented:Binding(get:{ session.issue != nil },set:{ if !$0 { session.issue = nil } })) {
            Button("Закрыть") { session.issue = nil }
        } message: { Text(session.issue ?? "") }
        .alert("Входящий звонок MAX",isPresented:$session.incoming) {
            Button("Закрыть") {}
        } message: { Text("Для ответа откройте приложение MAX.") }
    }

    private var authorization: some View {
        ScrollView {
            VStack(spacing:20) {
                Image("Mark").resizable().frame(width:105,height:105).clipShape(RoundedRectangle(cornerRadius:25))
                Text("ProMax").font(.largeTitle.bold())
                if session.busy { ProgressView(session.stage == .syncing ? "Загрузка чатов…" : "Подключение…") }
                else if session.stage == .offline {
                    Button("Повторить подключение") { Task { await session.authenticate() } }.buttonStyle(.borderedProminent)
                } else {
                    Text(session.stage == .initial ? "Вход в MAX" : session.stage == .code ? "Код подтверждения" : "Пароль двухэтапной проверки").font(.title2.bold())
                    Group {
                        if session.stage == .password { SecureField("Пароль MAX",text:$input).textContentType(.password) }
                        else if session.stage == .code { TextField("Код",text:$input).keyboardType(.numberPad).textContentType(.oneTimeCode) }
                        else { TextField("+7 000 000-00-00",text:$input).textContentType(.telephoneNumber).keyboardType(.phonePad) }
                    }.padding().chatGlass()
                    Button {
                        let value = input
                        input = ""
                        Task { await session.authenticate(value) }
                    } label: { Text(session.stage == .initial ? "Получить код" : "Продолжить").frame(maxWidth:.infinity) }
                    .disabled(input.isEmpty).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                    if session.stage != .initial { Button("Начать заново") { input = ""; session.clear() } }
                    Text("Экспериментальный клиент. Данные входа отправляются напрямую в MAX. Сессия сохраняется в Связке ключей этого iPhone.").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(26).padding(.top,40)
        }
    }
}

struct MaxConversation: View {
    @EnvironmentObject var session: MaxSession
    let chat: RemoteChat
    @State private var text = ""
    @State private var search = ""
    @State private var sending = false
    @State private var confirm = false
    @AppStorage("confirmFirst") private var protect = true
    @AppStorage("showGreeting") private var greeting = false
    private var rows: [RemoteMessage] { session.messages[chat.id] ?? [] }
    private var filtered: [RemoteMessage] { rows.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:7) {
                    if session.loading.contains(chat.id) { ProgressView() }
                    else if !session.exhausted.contains(chat.id) {
                        Button("Загрузить ещё") { Task { await session.history(chat.id,older:true) } }
                    }
                    ForEach(filtered) { item in
                        let own = item.sender == session.account
                        HStack {
                            if own { Spacer(minLength:38) }
                            VStack(alignment:.leading,spacing:4) {
                                if !own, let name = session.names[item.sender] { Text(name).font(.caption.bold()).foregroundStyle(.indigo) }
                                Text(item.text).textSelection(.enabled)
                                Text(Date(timeIntervalSince1970:Double(item.time)/1000),style:.time).font(.caption2).opacity(0.7)
                            }.padding(12).background(own ? Color.indigo : Color(uiColor:.secondarySystemBackground),in: RoundedRectangle(cornerRadius:19))
                            .foregroundStyle(own ? Color.white : Color.primary)
                            if !own { Spacer(minLength:38) }
                        }.id(item.id)
                    }
                }.padding(.horizontal,12)
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if greeting && rows.isEmpty && session.exhausted.contains(chat.id) && text.isEmpty {
                    Button("👋") { text = "👋" }.font(.system(size:72))
                }
            }
            .onChange(of:rows.last?.id) { _, last in if let last, search.isEmpty { proxy.scrollTo(last,anchor:.bottom) } }
        }
        .safeAreaInset(edge:.bottom) {
            HStack {
                TextField("Сообщение",text:$text,axis:.vertical).lineLimit(1...6).padding(.horizontal,16).frame(minHeight:46).chatGlass().disabled(sending)
                Button {
                    if protect && rows.isEmpty { confirm = true } else { submit() }
                } label: { Image(systemName:"arrow.up.circle.fill").font(.system(size:42)) }
                .disabled(sending || text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Отправить в MAX")
            }.padding(.horizontal,12).padding(.vertical,6)
        }
        .navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
        .searchable(text:$search,prompt:"Поиск по загруженным сообщениям")
        .toolbar(.hidden,for:.tabBar)
        .task { await session.history(chat.id) }
        .alert("Отправить в «\(chat.title)»?",isPresented:$confirm) {
            Button("Отправить") { submit() }
            Button("Отмена",role:.cancel) {}
        } message: { Text(String(text.prefix(160))) }
    }

    private func submit() {
        guard !sending else { return }
        sending = true
        Task {
            if await session.send(text,to:chat.id) { text = "" }
            sending = false
        }
    }
}

struct MaxCall: Identifiable {
    let id: String
    let time: Int
    let peer: Int
    let outgoing: Bool
    let missed: Bool

    init?(_ raw: Fields, own: Int) {
        guard let msg = raw["message"] as? Fields, let key = msg["id"], let date = msg["time"] as? Int,
              let sender = msg["sender"] as? Int, let items = msg["attaches"] as? [Fields],
              let call = items.first(where: { $0["_type"] as? String == "CALL" }) else { return nil }
        id = String(describing:key)
        time = date
        outgoing = sender == own
        peer = sender == own ? (call["contactIds"] as? [Int])?.first ?? 0 : sender
        missed = (call["duration"] as? Int ?? 0) == 0 || ["REJECTED","MISSED","CANCELED"].contains(call["hangupType"] as? String ?? "")
    }
}

struct MaxDirectory: View {
    @EnvironmentObject var session: MaxSession
    @State private var query = ""
    @State private var local = false
    private var matches: [Int] {
        session.names.keys.filter { id in
            id != session.account && (query.isEmpty || session.names[id]?.localizedCaseInsensitiveContains(query) == true)
        }.sorted { (session.names[$0] ?? "").localizedCaseInsensitiveCompare(session.names[$1] ?? "") == .orderedAscending }
    }
    var body: some View {
        NavigationStack {
            List {
                Button { local = true } label: { Label("Контакты на устройстве",systemImage:"iphone") }
                if session.stage == .ready {
                    Section("MAX") {
                        ForEach(matches,id:\.self) { id in
                            let label = session.names[id] ?? String(id)
                            if let chat = session.chats.values.first(where: { $0.peer == id }) {
                                NavigationLink { MaxConversation(chat:chat) } label: { Label(label,systemImage:"person.circle.fill") }
                            } else { Label(label,systemImage:"person.circle") }
                        }
                    }
                } else { Text("Для загрузки контактов войдите в MAX в разделе «Чаты».") }
            }.navigationTitle("Контакты").searchable(text:$query,prompt:"Имя")
        }.sheet(isPresented:$local) { PeopleView() }
    }
}

struct MaxCallLog: View {
    @EnvironmentObject var session: MaxSession
    @State private var local = false
    var body: some View {
        NavigationStack {
            List {
                Button { local = true } label: { Label("Обычные звонки с iPhone",systemImage:"phone") }
                Section("История MAX") {
                    if session.stage != .ready { Text("Войдите в MAX в разделе «Чаты».") }
                    else if session.loadingCalls { ProgressView() }
                    else if session.callsIssue { Button("Повторить загрузку") { Task { await session.loadCalls() } } }
                    else if session.calls.isEmpty { Text("Нет звонков") }
                    else {
                        ForEach(session.calls) { call in
                            HStack {
                                Image(systemName:call.outgoing ? "phone.arrow.up.right" : "phone.arrow.down.left")
                                VStack(alignment:.leading) {
                                    Text(session.names[call.peer] ?? (call.peer == 0 ? "Групповой звонок" : "MAX \(call.peer)"))
                                    Text(call.missed ? (call.outgoing ? "Отменённый" : "Пропущенный") : (call.outgoing ? "Исходящий" : "Входящий")).font(.caption)
                                }.foregroundStyle(call.missed ? Color.red : Color.primary)
                                Spacer()
                                Text(Date(timeIntervalSince1970:Double(call.time)/1000),style:.relative).font(.caption)
                            }
                        }
                    }
                }
            }.navigationTitle("Звонки")
            .task(id:session.stage) { await session.loadCalls() }
            .refreshable { await session.loadCalls() }
        }.sheet(isPresented:$local) { CallsView() }
    }
}
