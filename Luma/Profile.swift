import SwiftUI
import PhotosUI

struct IconPicker: View {
    @State private var active = UIApplication.shared.alternateIconName ?? ""
    @State private var failed = false
    private let choices = ["", "Winter", "Love", "Magic"]
    private let titles = ["Классика", "Новый год", "День влюблённых", "Хэллоуин"]
    var body: some View {
        List(choices.indices, id: \.self) { i in
            let key = choices[i]
            Button {
                guard key != active else { return }
                UIApplication.shared.setAlternateIconName(key.isEmpty ? nil : key) { error in
                    DispatchQueue.main.async {
                        if error == nil { active = key } else { failed = true }
                    }
                }
            } label: {
                HStack(spacing: 16) {
                    Image(key.isEmpty ? "Mark" : "Preview" + key).resizable().frame(width: 64,height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                    Text(titles[i]).foregroundStyle(.primary)
                    Spacer()
                    if key == active { Image(systemName: "checkmark.circle.fill") }
                }
            }
        }.navigationTitle("Иконка приложения")
        .alert("iOS не удалось сменить иконку", isPresented: $failed) { Button("OK") {} }
    }
}

private struct Identity: Codable {
    var first = ""
    var last = ""
    var bio = ""
    var phone = ""
    // Legacy storage key for a device-local signature, never an identity on MAX.
    var handle = ""
    var birthday: Date?
    var photo: Data?
    var purple = false
    var name: String {
        let value = (first + " " + last).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Мой профиль" : value
    }
}

// Own MAX profile is read-only and contains only authenticated server data.
struct MyProfile: View {
    @EnvironmentObject private var session: MaxSession
    @State private var serverMetadata: MaxContactMetadata?
    let ownScope: NativeChatListConnectionScope
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    init(ownScope: NativeChatListConnectionScope) { self.ownScope = ownScope }

    private var ownCurrent: Bool {
        session.chatListConnectionScope == ownScope
    }

    private var metadata: MaxContactMetadata? {
        guard ownCurrent, serverMetadata?.id == session.account else { return nil }
        return serverMetadata
    }

    var body: some View {
        List {
            Section("Аккаунт MAX") {
                if ownCurrent && session.account > 0 {
                    if let name = metadata?.name {
                        Text(name).font(.title2.bold()).proMaxRow()
                    }
                    MaxContactMetadataRows(id:session.account,registeredAt:metadata?.registeredAt,
                                           phone:metadata?.phone,about:metadata?.about,
                                           canCopy:{ ownCurrent && visible && scenePhase == .active })
                        .proMaxRow()
                    #if DEBUG && targetEnvironment(simulator)
                    if ScreenshotFixture.active {
                        Text("Тестовый аккаунт · синтетические данные")
                            .font(.footnote).foregroundStyle(.secondary).proMaxRow()
                    }
                    #endif
                } else {
                    Text("Данные аккаунта недоступны без подключения к MAX.")
                        .font(.subheadline).foregroundStyle(.secondary).proMaxRow()
                }
            }
            Section {
                NavigationLink("Локальный профиль iPhone") { LocalProfile() }.proMaxRow()
                Text("Личные заметки профиля и локальные фотоистории не публикуются в MAX.")
                    .font(.footnote).foregroundStyle(.secondary).proMaxRow()
            }
        }
        .proMaxList().proMaxBars().navigationTitle("Мой профиль MAX")
        .onAppear {
            visible = true
        }
        .onDisappear { visible = false }
        .task(id: ownScope) {
            serverMetadata = nil
            guard ownCurrent else { return }
            let scope = ownScope
            let id = scope.owner
            let result = try? await session.contactMetadata(id)
            if session.chatListConnectionScope == scope && !Task.isCancelled {
                serverMetadata = result
            }
        }
    }
}

// Existing local data and editor remain on this iPhone, independent of MAX.
struct LocalProfile: View {
    @Environment(\.dismiss) private var dismiss
    @State private var info = Identity()
    @State private var draft = Identity()
    @State private var editing = false
    @State private var selection: PhotosPickerItem?
    @State private var stories: [SavedStory] = []
    @State private var opened: SavedStory?
    @State private var error = false
    @State private var loading = false
    private let url = URL.applicationSupportDirectory.appending(path: "profile.json")
    private var value: Identity { editing ? draft : info }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZStack(alignment: .top) {
                    TimelineView(.periodic(from: .now, by: 30)) { tick in
                        let live = stories.first { $0.isActive(at: tick.date) }
                        Button { opened = live } label: {
                            Group {
                                if let data = value.photo, let image = UIImage(data: data) {
                                    Image(uiImage: image).resizable().scaledToFill()
                                } else { Image("Mark").resizable() }
                            }.frame(width: 104, height: 104).clipShape(Circle()).padding(4)
                            .overlay {
                                if live != nil && !editing {
                                    Circle().stroke(LinearGradient(colors: [.pink,.purple,.cyan], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                                }
                            }
                        }.disabled(live == nil || editing).accessibilityLabel("Открыть историю")
                    }.padding(.top, 14)
                    HStack {
                        Button {
                            if editing { editing = false; selection = nil; loading = false } else { dismiss() }
                        } label: {
                            Image(systemName: editing ? "xmark" : "chevron.left").frame(width: 44,height: 44).background(.thinMaterial,in: Circle())
                        }.accessibilityLabel(editing ? "Отмена" : "Назад")
                        Spacer()
                        Button(editing ? "Готово" : "Править") {
                            if editing {
                                do {
                                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                    try JSONEncoder().encode(draft).write(to: url,options: [.atomic,.completeFileProtection])
                                    info = draft
                                    editing = false
                                } catch { self.error = true }
                            } else { draft = info; editing = true }
                        }.disabled(loading || ScreenshotFixture.active).font(.headline).padding(.horizontal,12).frame(height:44).background(.thinMaterial,in: Capsule())
                    }
                }
                if editing { fields } else { preview }
            }.padding()
        }.background(LinearGradient(colors: [value.purple ? .purple : Color(red:0.22,green:0.28,blue:0.35),value.purple ? .purple.opacity(0.7) : .gray.opacity(0.55),.black,.black,.black], startPoint: .top,endPoint: .bottom).background(.black).ignoresSafeArea())
        .environment(\.colorScheme,.dark).foregroundStyle(.white).buttonStyle(.plain)
        .toolbar(.hidden,for: .navigationBar,.tabBar)
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotFixture.active {
                var demo = Identity()
                demo.first = "Локальный"
                demo.last = "Профиль (демо)"
                demo.bio = "Демонстрационный локальный профиль ProMax."
                info = demo
                stories = []
                return
            }
            #endif
            do {
                if FileManager.default.fileExists(atPath: url.path) { info = try JSONDecoder().decode(Identity.self,from: Data(contentsOf: url)) }
                stories = try SavedStory.load().items
            } catch { self.error = true }
        }
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            defer { if self.selection == selection { loading = false } }
            guard let data = try? await selection.loadTransferable(type: Data.self),
                  let jpg = await PhotoScaler.thumbnail(data) else { if !Task.isCancelled { error = true }; return }
            if !Task.isCancelled && editing { draft.photo = jpg }
        }
        .fullScreenCover(item: $opened) { story in
            StoryReader(story: story) { updated in
                if let i = stories.firstIndex(where: { $0.id == updated.id }) { stories[i] = updated }
            }
        }
        .alert("Не удалось обработать данные профиля", isPresented: $error) { Button("OK") {} }
    }

    private var fields: some View {
        VStack(spacing: 16) {
            PhotosPicker(selection: $selection, matching: .images) { Text("Изменить фото").bold() }
            if draft.photo != nil { Button("Убрать фото") { draft.photo = nil } }
            GroupBox {
                TextField("Имя",text: $draft.first)
                Divider()
                TextField("Фамилия",text: $draft.last)
            }
            GroupBox { TextField("О себе",text: $draft.bio,axis: .vertical) }
            GroupBox {
                Toggle("Дата рождения", isOn: Binding(get: { draft.birthday != nil },set: { draft.birthday = $0 ? Date() : nil }))
                if draft.birthday != nil {
                    DatePicker("Дата",selection: Binding(get: { draft.birthday ?? Date() }, set: { draft.birthday = $0 }),in: ...Date(),displayedComponents: .date)
                }
                Divider()
                TextField("Телефон",text: $draft.phone).keyboardType(.phonePad)
                Divider()
                TextField("Локальная подпись (не MAX)",text: $draft.handle).textInputAutocapitalization(.never)
                Divider()
                Toggle("Фиолетовый фон",isOn: $draft.purple)
            }
            Text("Изменения видны только на этом iPhone.").font(.footnote)
        }
    }

    private var preview: some View {
        VStack(spacing: 14) {
            Text(info.name).font(.title.bold())
            Text("Локальный профиль iPhone").font(.subheadline).opacity(0.75)
            Text("Только на этом iPhone, не аккаунт MAX.").font(.footnote).opacity(0.75)
            VStack(alignment: .leading,spacing: 10) {
                if !info.phone.isEmpty { Label(info.phone,systemImage:"phone") }
                if !info.handle.isEmpty { LabeledContent("Локальная подпись",value:info.handle) }
                if !info.bio.isEmpty { Text(info.bio) }
                if let date = info.birthday { Label(date.formatted(date: .long,time: .omitted),systemImage:"birthday.cake") }
            }.frame(maxWidth:.infinity,alignment:.leading).padding().background(.black.opacity(0.75),in: RoundedRectangle(cornerRadius:22))
            NavigationLink { StoryArchive() } label: {
                Label("Локальные истории · \(stories.count)", systemImage:"plus.circle").padding().background(.thinMaterial,in:Capsule())
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:2),count:3),spacing:2) {
                ForEach(stories) { story in
                    Button { opened = story } label: {
                        Color.black.aspectRatio(0.7,contentMode:.fit).overlay {
                            if let image = UIImage(contentsOfFile:story.preview.path) { Image(uiImage:image).resizable().scaledToFill() }
                        }.clipped()
                    }
                }
            }
        }
    }
}
