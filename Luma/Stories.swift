import SwiftUI
import PhotosUI
import ImageIO

/// Intent mapping only. A server may identify a sender even without a view receipt.
struct StoryPolicy {
    var sendViewReceipts = false
    enum Action { case open, like, reply(String) }
    enum Command: Equatable { case markViewed, like, reply(String) }

    func commands(for action: Action) -> [Command] {
        switch action {
        case .open: return sendViewReceipts ? [.markViewed] : []
        case .like: return [.like]
        case .reply(let text): return [.reply(text)]
        }
    }
}

struct SavedStory: Codable, Identifiable {
    var id = UUID()
    var added = Date()
    func isActive(at time: Date) -> Bool { (0..<86400).contains(time.timeIntervalSince(added)) }
    var liked = false
    var notes: [String] = []

    static let root = URL.applicationSupportDirectory.appending(path: "PrivateStories")
    var folder: URL { Self.root.appending(path: id.uuidString) }
    var metadata: URL { folder.appending(path: "story.json") }
    var photo: URL { folder.appending(path: "photo.jpg") }
    var preview: URL { folder.appending(path: "small.jpg") }

    func save() throws {
        try JSONEncoder().encode(self).write(to: metadata, options: [.atomic, .completeFileProtection])
    }

    static func load() throws -> (items: [SavedStory], incomplete: Bool) {
        var root = Self.root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try root.setResourceValues(options)
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let valid = folders.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        let items = valid.compactMap { folder -> SavedStory? in
            do {
                let data = try Data(contentsOf: folder.appending(path: "story.json"))
                let record = try JSONDecoder().decode(Self.self, from: data)
                return record.id == UUID(uuidString: folder.lastPathComponent) ? record : nil
            } catch { return nil }
        }.sorted { $0.added > $1.added }
        return (items, items.count != valid.count)
    }

    static func store(_ data: Data) async throws -> SavedStory {
        let item = SavedStory()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.createDirectory(at: item.folder, withIntermediateDirectories: true)
        do {
            for (size, url) in [(2048, item.photo), (480, item.preview)] {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: size
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                      let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
            }
            try item.save()
            return item
        } catch {
            try? FileManager.default.removeItem(at: item.folder)
            throw error
        }
    }
}

struct StoryArchive: View {
    @State private var stories: [SavedStory] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var opened: SavedStory?
    @State private var selected: Set<UUID> = []
    @State private var selecting = false
    @State private var confirming = false
    @State private var importing = false
    @State private var failed = false

    private var months: [Date: [SavedStory]] {
        Dictionary(grouping: stories) { Calendar.current.dateInterval(of: .month, for: $0.added)?.start ?? $0.added }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("Фотографии, лайки и комментарии видны только на этом устройстве. Истории сгруппированы по дате добавления.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
                if importing { ProgressView("Добавление фото…").padding() }
                if stories.isEmpty && !importing {
                    ContentUnavailableView {
                        Label("В архиве пока пусто", systemImage: "photo.stack")
                    } description: {
                        Text("Добавьте фото из медиатеки.")
                    } actions: {
                        PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                            Text("Выбрать фото")
                        }.buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 60)
                }
                let groups = months
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(groups.keys.sorted(by: >), id: \.self) { date in
                        Section {
                            ForEach(groups[date] ?? []) { story in
                                tile(story)
                            }
                        } header: {
                            Text(date.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "ru_RU"))).capitalized)
                                .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal).padding(.vertical, 10)
                                .background(Color(uiColor: .secondarySystemBackground))
                        }
                    }
                }
            }
        }
        .navigationTitle("Архив историй")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selecting {
                    Button(role: .destructive) { confirming = true } label: { Label("Удалить", systemImage: "trash") }
                        .disabled(selected.isEmpty)
                        .confirmationDialog("Удалить выбранные истории из ProMax?", isPresented: $confirming,
                                            titleVisibility: .visible) {
                            Button("Удалить из архива", role: .destructive) { deleteSelected() }
                        }
                } else {
                    PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                        Label("Добавить фото", systemImage: "plus")
                    }.disabled(importing)
                }
                if !stories.isEmpty {
                    Button(selecting ? "Отмена" : "Выбрать") {
                        selected.removeAll()
                        selecting.toggle()
                    }.disabled(importing)
                }
            }
        }
        .task {
            do {
                let archive = try SavedStory.load()
                stories = archive.items
                failed = archive.incomplete
            } catch { failed = true }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            importing = true
            picked = []
            Task {
                for item in items {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        let saved = try await SavedStory.store(data)
                        stories.insert(saved, at: 0)
                    } catch { failed = true }
                }
                importing = false
            }
        }
        .fullScreenCover(item: $opened) { story in
            StoryReader(story: story) { updated in
                if let index = stories.firstIndex(where: { $0.id == updated.id }) {
                    stories[index] = updated
                }
            }
        }
        .alert("Не удалось обработать часть архива", isPresented: $failed) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text("Проверьте доступность файлов и свободное место на устройстве.") }
    }

    private func tile(_ story: SavedStory) -> some View {
        Button {
            if selecting {
                if !selected.insert(story.id).inserted { selected.remove(story.id) }
            } else {
                opened = story
            }
        } label: {
            Color.secondary.opacity(0.1).aspectRatio(0.65, contentMode: .fit)
                .overlay {
                    if let image = UIImage(contentsOfFile: story.preview.path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    HStack {
                        if story.liked { Image(systemName: "heart.fill") }
                        if !story.notes.isEmpty { Label("\(story.notes.count)", systemImage: "bubble.left.fill") }
                    }.font(.caption.bold()).padding(8).shadow(radius: 3)
                }
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: selected.contains(story.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).shadow(radius: 3).padding(8)
                    }
                }
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Фото от \(story.added.formatted())")
        .accessibilityAddTraits(selected.contains(story.id) ? .isSelected : [])
    }

    private func deleteSelected() {
        for id in selected {
            guard let story = stories.first(where: { $0.id == id }) else { continue }
            do {
                try FileManager.default.removeItem(at: story.folder)
                stories.removeAll { $0.id == id }
            } catch { failed = true }
        }
        selecting = false
        selected.removeAll()
    }
}

struct StoryReader: View {
    @State var story: SavedStory
    let changed: (SavedStory) -> Void
    @State private var text = ""
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Только на устройстве", systemImage: "lock.fill").font(.footnote)
                Spacer()
                Button("Закрыть", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).font(.title)
            }
            if let image = UIImage(contentsOfFile: story.photo.path) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView("Фото недоступно", systemImage: "photo")
            }
            if !story.notes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(story.notes.indices, id: \.self) { index in
                            Text(story.notes[index]).frame(maxWidth: .infinity, alignment: .leading)
                                .contextMenu {
                                    Button("Удалить комментарий", role: .destructive) {
                                        _ = save { $0.notes.remove(at: index) }
                                    }
                                }
                        }
                    }
                }.frame(maxHeight: 120)
            }
            HStack {
                Button { _ = save { $0.liked.toggle() } } label: {
                    Image(systemName: story.liked ? "heart.fill" : "heart")
                        .foregroundStyle(story.liked ? Color.pink : Color.white)
                }.accessibilityLabel(story.liked ? "Убрать лайк" : "Поставить лайк")
                TextField("Личный комментарий", text: $text).textFieldStyle(.roundedBorder)
                Button("Сохранить", systemImage: "plus.circle.fill") {
                    let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if save({ $0.notes.insert(note, at: 0) }) { text = "" }
                }.labelStyle(.iconOnly).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.font(.title2)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .preferredColorScheme(.dark)
        .tint(.white)
        .alert("Не удалось сохранить изменения", isPresented: $failed) {
            Button("Закрыть", role: .cancel) {}
        }
    }

    private func save(_ edit: (inout SavedStory) -> Void) -> Bool {
        var copy = story
        edit(&copy)
        do {
            try copy.save()
            story = copy
            changed(copy)
            return true
        } catch {
            failed = true
            return false
        }
    }
}
