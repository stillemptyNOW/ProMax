import SwiftUI
import Contacts
import ContactsUI

private struct PersonEntry: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var phone = ""

    var title: String { name.isEmpty ? phone : name }

    func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = query.filter(\.isNumber)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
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
            self.error = "Не удалось открыть контакты и историю звонков. Перезапустите Luma."
        }
    }

    @discardableResult
    private func update(_ change: (inout Records) -> Void) -> Bool {
        guard readable else {
            error = "Хранилище недоступно. Перезапустите Luma."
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

    func removePerson(_ id: UUID) {
        update { $0.people.removeAll { $0.id == id } }
    }

    func removeAttempts(_ offsets: IndexSet) {
        update { $0.attempts.remove(atOffsets: offsets) }
    }

    func clearAttempts() {
        update { $0.attempts.removeAll() }
    }

    func call(_ phone: String) {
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

    func body(content: Content) -> some View {
        content.alert("Luma", isPresented: Binding(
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
                    ShareLink(item: "Попробуй Luma для iPhone! В приложении можно хранить контакты и набирать номера.") {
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
                                        Image(systemName: "person.crop.circle.fill")
                                            .font(.largeTitle).foregroundStyle(.tint)
                                        VStack(alignment: .leading) {
                                            Text(person.title).font(.headline)
                                            if !person.name.isEmpty {
                                                Text(person.phone).font(.subheadline).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button { directory.call(person.phone) } label: {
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
            .sheet(item: $draft) { item in
                PersonEditor(directory: directory, entry: item) { query = "" }
            }
            .modifier(DirectoryAlert(directory: directory))
        }
    }
}

private struct PersonEditor: View {
    @ObservedObject var directory: LocalDirectory
    @State var entry: PersonEntry
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let number = normalizedPhone(entry.phone)
        let duplicate = directory.people.contains { $0.id != entry.id && $0.phone == number }
        NavigationStack {
            Form {
                Section {
                    TextField("Имя", text: $entry.name).textContentType(.name)
                    TextField("Номер телефона", text: $entry.phone)
                        .keyboardType(.phonePad).textContentType(.telephoneNumber)
                } footer: {
                    if duplicate {
                        Text("Этот номер уже есть в контактах.")
                    } else if number == nil && !entry.phone.isEmpty {
                        Text("Введите от 3 до 15 цифр. Можно добавить + в начале.")
                    } else {
                        Text("Контакт сохранится только в Luma на этом устройстве.")
                    }
                }
            }
            .navigationTitle(directory.people.contains { $0.id == entry.id } ? "Контакт" : "Новый контакт")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard let number else { return }
                        entry.phone = number
                        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if directory.save(entry) {
                            saved()
                            dismiss()
                        }
                    }.disabled(number == nil || duplicate)
                }
            }
            .modifier(DirectoryAlert(directory: directory))
        }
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
                            directory.call(number)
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
                                directory.call(attempt.phone)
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
                    Text("Исходящие попытки из Luma")
                } footer: {
                    Text("Здесь сохраняются до 100 последних попыток набора из Luma, включая отменённые. Результат вызова неизвестен.")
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
                            .confirmationDialog("Удалить историю звонков Luma?", isPresented: $confirming,
                                                titleVisibility: .visible) {
                                Button("Удалить историю", role: .destructive) { directory.clearAttempts() }
                            }
                    }
                }
            }
            .modifier(DirectoryAlert(directory: directory))
        }
    }
}
