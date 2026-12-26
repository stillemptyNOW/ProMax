import SwiftUI
import Contacts
import ContactsUI
import PhotosUI
import ImageIO

private struct PersonEntry: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var phone = ""

    var surname: String?
    var notes: String?
    var birthday: DateComponents?
    var photo: Data?

    var fullName: String { [name, surname ?? ""].filter { !$0.isEmpty }.joined(separator: " ") }
    var title: String { fullName.isEmpty ? phone : fullName }

    func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = query.filter(\.isNumber)
        return query.isEmpty || fullName.localizedCaseInsensitiveContains(query)
            || (!digits.isEmpty && phone.filter(\.isNumber).contains(digits))
    }
}

private struct CallAttempt: Codable, Identifiable {
    var id = UUID()
    let phone: String
    var date = Date()
}

private func normalizedPhone(_ text: String) -> String? {
    let compact = text.filter { !$0.isWhitespace && !"()-.".contains($0) }
    let digits = compact.hasPrefix("+") ? compact.dropFirst() : compact[...]
    guard (3...15).contains(digits.count),
          digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return compact
}

@MainActor
private final class LocalDirectory: ObservableObject {
    static let shared = LocalDirectory()
    private struct Records: Codable {
        var people: [PersonEntry] = []
        var attempts: [CallAttempt] = []
    }

    @Published private var records = Records()
    @Published var error: String?
    private let folder = URL.applicationSupportDirectory.appending(path: "LocalDirectory")
    private var file: URL { folder.appending(path: "records.json") }
    private var readable = true

    var people: [PersonEntry] { records.people }
    var attempts: [CallAttempt] { records.attempts }

    private init() {
        do {
            records = try JSONDecoder().decode(Records.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // The first save creates the file.
        } catch {
            readable = false
            self.error = "Не удалось открыть контакты и историю звонков. Перезапустите ProMax."
        }
    }

    @discardableResult
    private func update(_ change: (inout Records) -> Void) -> Bool {
        guard readable else {
            error = "Хранилище недоступно. Перезапустите ProMax."
            return false
        }
        var copy = records
        change(&copy)
        do {
            var directory = folder
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try directory.setResourceValues(options)
            try JSONEncoder().encode(copy).write(to: file, options: [.atomic, .completeFileProtection])
            records = copy
            return true
        } catch {
            self.error = "Не удалось сохранить изменения на устройстве."
            return false
        }
    }

    func save(_ entry: PersonEntry) -> Bool {
        update {
            $0.people.removeAll { $0.id == entry.id }
            $0.people.append(entry)
            $0.people.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    @discardableResult
    func removePerson(_ id: UUID) -> Bool {
        update { $0.people.removeAll { $0.id == id } }
    }

    func removeAttempts(_ offsets: IndexSet) {
        update { $0.attempts.remove(atOffsets: offsets) }
    }

    func clearAttempts() {
        update { $0.attempts.removeAll() }
    }

    func dial(_ phone: String) {
        guard let number = normalizedPhone(phone), let url = URL(string: "tel:" + number) else {
            error = "Проверьте номер телефона."
            return
        }
        update {
            $0.attempts.insert(CallAttempt(phone: number), at: 0)
            $0.attempts = Array($0.attempts.prefix(100))
        }
        UIApplication.shared.open(url) { success in
            if !success { self.error = "Не удалось открыть приложение «Телефон»." }
        }
    }
}

private struct DirectoryAlert: ViewModifier {
    @ObservedObject var directory: LocalDirectory

    @Binding var pending: String?
    @AppStorage("confirmCalls") private var confirmCalls = true
    func body(content: Content) -> some View {
        content.onChange(of: pending) { _, number in
            if !confirmCalls, let number { pending = nil; directory.dial(number) }
        }.alert("Позвонить?", isPresented: Binding(
            get: { confirmCalls && pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { number in
            Button("Позвонить") { directory.dial(number) }
            Button("Отмена", role: .cancel) {}
        } message: { number in Text(number) }
        .alert("ProMax", isPresented: Binding(
            get: { directory.error != nil },
            set: { if !$0 { directory.error = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(directory.error ?? "")
        }
    }
}

@MainActor
struct PeopleView: View {
    @State private var pendingCall: String?
    @ObservedObject private var directory = LocalDirectory.shared
    @State private var query = ""
    @State private var draft: PersonEntry?
    @State private var picking = false
    @State private var selection: PersonEntry?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { draft = PersonEntry(phone: normalizedPhone(query) ?? "") } label: {
                        Label("Добавить по номеру", systemImage: "phone.badge.plus")
                    }
                    Button { picking = true } label: {
                        Label("Найти в телефонной книге", systemImage: "person.crop.rectangle.stack")
                    }
                    ShareLink(item: "Попробуй ProMax для iPhone! В приложении можно хранить контакты и набирать номера.") {
                        Label("Пригласить друзей", systemImage: "square.and.arrow.up")
                    }
                }
                .foregroundStyle(.tint)
                .environment(\.defaultMinListRowHeight, 52)

                let matches = directory.people.filter { $0.matches(query) }
                if matches.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("Нет контактов", systemImage: "person.2",
                            description: Text("Здесь появятся люди, которых вы добавите."))
                            .listRowBackground(Color.clear)
                    } else {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section("Мои контакты") {
                        ForEach(matches) { person in
                            HStack {
                                Button { draft = person } label: {
                                    HStack {
                                        ContactAvatar(entry: person, size: 42)
                                        VStack(alignment: .leading) {
                                            Text(person.title).font(.headline)
                                            if !person.fullName.isEmpty {
                                                Text(person.phone).font(.subheadline).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button { pendingCall = (person.phone) } label: {
                                    Image(systemName: "phone.fill").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Позвонить — \(person.title)")
                            }
                            .swipeActions {
                                Button("Удалить", role: .destructive) { directory.removePerson(person.id) }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Контакты")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Имя или номер телефона")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Добавить контакт", systemImage: "person.badge.plus") { draft = PersonEntry() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Выбрать из телефонной книги", systemImage: "person.crop.rectangle.stack") {
                        picking = true
                    }
                }
            }
            .sheet(isPresented: $picking, onDismiss: {
                draft = selection
                selection = nil
            }) {
                PhonePicker { person in
                    selection = person
                    picking = false
                }
            }
            .fullScreenCover(item: $draft) { item in
                PersonEditor(directory: directory, entry: item) { query = "" }
            }
            .modifier(DirectoryAlert(directory: directory, pending: $pendingCall))
        }
    }
}

private struct ContactAvatar: View {
    let entry: PersonEntry
    let size: CGFloat

    var body: some View {
        ZStack {
            if let data = entry.photo, let avatar = UIImage(data: data) {
                Image(uiImage: avatar).resizable().scaledToFill()
            } else {
                Circle().fill(Color.indigo.gradient)
                if entry.fullName.isEmpty {
                    Image(systemName: "person.fill")
                } else {
                    Text(String(entry.fullName.prefix(1)).uppercased())
                }
            }
        }
        .font(.system(size: size * 0.4, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

private struct PersonEditor: View {
    @State private var pendingCall: String?
    @ObservedObject var directory: LocalDirectory
    @State var entry: PersonEntry
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var changing = false
    @State private var confirming = false
    @State private var pickingPhoto = false
    @State private var picked: PhotosPickerItem?
    @State private var loading = false
    @State private var copied = false

    init(directory: LocalDirectory, entry: PersonEntry, saved: @escaping () -> Void) {
        self.directory = directory
        _entry = State(initialValue: entry)
        self.saved = saved
    }

    private var original: PersonEntry? { directory.people.first { $0.id == entry.id } }
    private var editing: Bool { original == nil || changing }
    private var number: String? { normalizedPhone(entry.phone) }
    private var duplicate: Bool { directory.people.contains { $0.id != entry.id && $0.phone == number } }
    private var birthday: Binding<Date> {
        Binding(get: { entry.birthday.flatMap { Calendar.current.date(from: $0) } ?? Date() },
                set: { entry.birthday = Calendar.current.dateComponents([.year, .month, .day], from: $0) })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    Button { pickingPhoto = true } label: {
                        ContactAvatar(entry: entry, size: 108)
                            .overlay { if loading { ProgressView() } }
                    }
                    .disabled(!editing || loading)
                    .accessibilityLabel("Выбрать фото")
                    .padding(.top, 12)
                    controls
                }
                if editing { fields } else { profile }
            }
            .padding(.horizontal, 15).padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Color.black
                LinearGradient(colors: [Color(red: 0.20, green: 0.25, blue: 0.30),
                                        Color(red: 0.31, green: 0.37, blue: 0.42), .black],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 450)
                RadialGradient(colors: [.white.opacity(0.19), .clear], center: .center,
                               startRadius: 40, endRadius: 130).frame(height: 255)
            }.ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .buttonStyle(.plain)
        .tint(.white)
        .photosPicker(isPresented: $pickingPhoto, selection: $picked, matching: .images)
        .task(id: picked) {
            guard let item = picked else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let jpeg = await PhotoScaler.thumbnail(data) else { throw CocoaError(.fileReadCorruptFile) }
                if !Task.isCancelled { entry.photo = jpeg }
            } catch {
                if !Task.isCancelled { directory.error = "Не удалось открыть выбранное фото." }
            }
        }
        .modifier(DirectoryAlert(directory: directory, pending: $pendingCall))
    }

    private var controls: some View {
        HStack {
            Button {
                if changing, let original {
                    picked = nil
                    loading = false
                    entry = original
                    changing = false
                } else { dismiss() }
            } label: {
                Image(systemName: editing ? "xmark" : "chevron.left")
                    .font(.title2).frame(width: 44, height: 44).contactGlass()
            }.accessibilityLabel(editing ? "Отмена" : "Назад")
            Spacer()
            if editing {
                Button(action: save) {
                    Image(systemName: "checkmark").font(.title2).foregroundStyle(.black)
                        .frame(width: 44, height: 44).background(.white, in: Circle())
                }
                .disabled(number == nil || duplicate || loading)
                .opacity(number == nil || duplicate || loading ? 0.45 : 1)
                .accessibilityLabel("Сохранить")
            } else {
                Button { changing = true } label: {
                    Text("Править").font(.headline).padding(.horizontal, 12).frame(height: 44).contactGlass()
                }
            }
        }
    }

    private func save() {
        guard let number else { return }
        let isNew = original == nil
        entry.phone = number
        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.surname = entry.surname?.trimmingCharacters(in: .whitespacesAndNewlines)
        if directory.save(entry) {
            saved()
            picked = nil
            copied = false
            if isNew { dismiss() } else { changing = false }
        }
    }

    private func action(_ symbol: String, _ label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3).frame(width: 50, height: 50).contactGlass()
            Text(label).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity)
    }

    private var profile: some View {
        VStack(spacing: 9) {
            Text(entry.title).font(.title.bold()).multilineTextAlignment(.center)
            if !entry.fullName.isEmpty {
                Text(entry.phone).foregroundStyle(.white.opacity(0.75)).textSelection(.enabled)
            }
            HStack(spacing: 3) {
                Button { pendingCall = (entry.phone) } label: { action("phone.fill", "Звонок") }
                Button {
                    if let url = URL(string: "sms:" + entry.phone) {
                        UIApplication.shared.open(url) { success in
                            if !success { directory.error = "Не удалось открыть «Сообщения»." }
                        }
                    }
                } label: { action("message.fill", "SMS") }
                Button {
                    UIPasteboard.general.string = entry.phone
                    copied = true
                } label: { action(copied ? "checkmark" : "doc.on.doc", copied ? "Скопировано" : "Копировать") }
                ShareLink(item: [entry.fullName, entry.phone].filter { !$0.isEmpty }.joined(separator: "\n")) {
                    action("square.and.arrow.up", "Поделиться")
                }
            }.padding(.vertical, 16)
            if entry.birthday != nil {
                Label(birthday.wrappedValue.formatted(date: .long, time: .omitted), systemImage: "birthday.cake")
                    .contactPanel()
            }
            if let notes = entry.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Личная заметка", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                    Text(notes).textSelection(.enabled)
                }.padding(.vertical, 14).contactPanel()
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(spacing: 0) {
                TextField("Имя", text: $entry.name).textContentType(.givenName).frame(minHeight: 46)
                Divider()
                TextField("Фамилия", text: Binding(get: { entry.surname ?? "" }, set: { entry.surname = $0 }))
                    .textContentType(.familyName).frame(minHeight: 46)
                Divider()
                TextField("Номер телефона", text: $entry.phone)
                    .keyboardType(.phonePad).textContentType(.telephoneNumber).frame(minHeight: 46)
            }.contactPanel()
            if duplicate {
                Text("Этот номер уже есть в контактах.").font(.footnote)
            } else if number == nil && !entry.phone.isEmpty {
                Text("Введите от 3 до 15 цифр. Можно добавить + в начале.").font(.footnote)
            }
            VStack(alignment: .leading, spacing: 7) {
                TextField("Добавить заметку", text: Binding(get: { entry.notes ?? "" }, set: { entry.notes = $0 }),
                          axis: .vertical).lineLimit(1...8).padding(.vertical, 12).contactPanel()
                Text("Заметка видна только вам.").font(.footnote).foregroundStyle(.secondary).padding(.leading, 14)
            }
            VStack(spacing: 0) {
                if entry.birthday != nil {
                    HStack {
                        DatePicker("День рождения", selection: birthday, in: ...Date(), displayedComponents: .date)
                        Button { entry.birthday = nil } label: { Image(systemName: "minus.circle").foregroundStyle(.red) }
                            .accessibilityLabel("Удалить дату")
                    }.frame(minHeight: 50)
                } else {
                    Button { birthday.wrappedValue = Date() } label: {
                        Label("Добавить день рождения", systemImage: "birthday.cake").contactRow()
                    }
                }
                Divider()
                Button { pickingPhoto = true } label: {
                    Label(entry.photo == nil ? "Установить фото" : "Изменить фото", systemImage: "camera").contactRow()
                }.disabled(loading)
                if entry.photo != nil {
                    Divider()
                    Button { picked = nil; entry.photo = nil } label: {
                        Label("Убрать фото", systemImage: "photo.badge.minus").contactRow()
                    }.disabled(loading)
                }
            }.contactPanel()
            Text("Фото и данные контакта сохраняются только в ProMax на этом устройстве.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 14)
            if original != nil {
                Button {
                    confirming = true
                } label: {
                    Text("Удалить контакт").foregroundStyle(.red).contactRow().contactPanel()
                }.confirmationDialog("Удалить контакт из ProMax?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Удалить", role: .destructive) {
                        if directory.removePerson(entry.id) { dismiss() }
                    }
                }
            }
        }.font(.body.weight(.medium))
    }
}

private extension View {
    func contactGlass() -> some View {
        background(.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.6))
    }
    func contactPanel() -> some View {
        padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(Color(white: 0.055), in: RoundedRectangle(cornerRadius: 25, style: .continuous))
    }
    func contactRow() -> some View {
        frame(maxWidth: .infinity, minHeight: 47, alignment: .leading).contentShape(Rectangle())
    }
}
private struct PhonePicker: UIViewControllerRepresentable {
    let finish: (PersonEntry?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        picker.predicateForSelectionOfContact = NSPredicate(value: false)
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@", CNContactPhoneNumbersKey)
        return picker
    }
    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let finish: (PersonEntry?) -> Void
        init(_ finish: @escaping (PersonEntry?) -> Void) { self.finish = finish }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { finish(nil) }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            guard let phone = property.value as? CNPhoneNumber else { finish(nil); return }
            let name = CNContactFormatter.string(from: property.contact, style: .fullName) ?? ""
            finish(PersonEntry(name: name, phone: phone.stringValue))
        }
    }
}

@MainActor
struct CallsView: View {
    @State private var pendingCall: String?
    @ObservedObject private var directory = LocalDirectory.shared
    @State private var number = ""
    @State private var confirming = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Номер телефона", text: $number)
                            .keyboardType(.phonePad).focused($typing)
                        Button("Позвонить", systemImage: "phone.fill") {
                            typing = false
                            pendingCall = (number)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderedProminent)
                        .buttonBorderShape(.circle).disabled(normalizedPhone(number) == nil)
                    }
                } footer: {
                    Text("Вызов через приложение «Телефон» по тарифу оператора.")
                }
                Section {
                    if directory.attempts.isEmpty {
                        ContentUnavailableView("Нет вызовов", systemImage: "phone.arrow.up.right")
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(directory.attempts) { attempt in
                            Button {
                                typing = false
                                pendingCall = (attempt.phone)
                            } label: {
                                HStack {
                                    Image(systemName: "phone.arrow.up.right")
                                    VStack(alignment: .leading) {
                                        Text(directory.people.first { $0.phone == attempt.phone }?.title ?? attempt.phone)
                                            .foregroundStyle(.primary)
                                        Text(attempt.date, format: .dateTime.day().month().hour().minute())
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "phone.fill")
                                }
                            }.accessibilityHint("Позвонить ещё раз")
                        }
                        .onDelete { directory.removeAttempts($0) }
                    }
                } header: {
                    Text("Исходящие попытки из ProMax")
                } footer: {
                    Text("Здесь сохраняются до 100 последних попыток набора из ProMax, включая отменённые. Результат вызова неизвестен.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Звонки")
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if typing {
                        Button("Готово") { typing = false }
                    } else if !directory.attempts.isEmpty {
                        Button("Очистить") { confirming = true }
                            .confirmationDialog("Удалить историю звонков ProMax?", isPresented: $confirming,
                                                titleVisibility: .visible) {
                                Button("Удалить историю", role: .destructive) { directory.clearAttempts() }
                            }
                    }
                }
            }
            .modifier(DirectoryAlert(directory: directory, pending: $pendingCall))
        }
    }
}

enum PhotoScaler {
    nonisolated static func thumbnail(_ data: Data) async -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.8)
    }

}
