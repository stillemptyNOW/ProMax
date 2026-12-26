import SwiftUI
import CryptoKit

struct ReleaseFile: Decodable {
    let name: String
    let digest: String?
    let browser_download_url: URL
    let size: Int
}

struct Release: Decodable {
    let tag_name: String
    let assets: [ReleaseFile]
    let draft: Bool

    var parsed: (version: String, build: Int)? {
        let parts = tag_name.split(separator: "+")
        guard parts.count == 2, parts[0].hasSuffix("-beta"), parts[0].first == "v",
              let build = Int(parts[1]), build > 0 else { return nil }
        let version = String(parts[0].dropFirst().dropLast(5))
        guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        return (version, build)
    }

    var trusted: ReleaseFile? {
        guard !draft, parsed != nil else { return nil }
        return assets.first { file in
            let url = file.browser_download_url
            return file.name == "ProMax-ios-unsigned.ipa" && file.size > 0 && file.size < 300_000_000 &&
                file.digest?.range(of: #"^sha256:[a-f0-9]{64}$"#, options: .regularExpression) != nil &&
                url.scheme == "https" && url.host == "github.com" && url.user == nil &&
                url.password == nil && url.port == nil && url.query == nil && url.fragment == nil &&
                url.pathComponents == ["/","stillemptyNOW","ProMax","releases","download",tag_name,file.name]
        }
    }
}

@MainActor @Observable final class Updates {
    var asset: Release?
    var note = ""
    var busy = false
    var signed: URL?
    var ready = false

    func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let url = URL(string: "https://api.github.com/repos/stillemptyNOW/ProMax/releases?per_page=30")!
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let catalog = try JSONDecoder().decode([Release].self, from: data)
            let current = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1") ?? 1
            asset = catalog.filter { ($0.parsed?.build ?? 0) > current && $0.trusted != nil }
                .max { ($0.parsed?.build ?? 0) < ($1.parsed?.build ?? 0) }
            note = asset.map { "Доступна \($0.tag_name)" } ?? "Новых сборок нет"
        } catch { note = "Не удалось проверить GitHub. Повторите позже." }
    }

    func download() async {
        guard !busy, let release = asset, let item = release.trusted, let info = release.parsed,
              let hash = item.digest?.dropFirst(7) else { return }
        busy = true
        defer { busy = false }
        do {
            note = "Загружаем обновление…"
            let (file, response) = try await URLSession.shared.download(from: item.browser_download_url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == item.size else { throw URLError(.badServerResponse) }
            let destination = URL.cachesDirectory.appending(path: "promax-update-\(UUID()).ipa")
            try FileManager.default.moveItem(at: file, to: destination)
            defer { try? FileManager.default.removeItem(at: destination) }
            note = "Проверяем и подписываем IPA…"
            await withCheckedContinuation { (finish: CheckedContinuation<Void, Never>) in
                UpdateSigner.shared.handle("sign", args: ["path":destination.path, "sha256":String(hash),
                                                        "build":info.build, "version":info.version]) { path, error in
                    if let path {
                        self.signed = URL(fileURLWithPath: path)
                        self.note = "IPA подписан. Передайте файл своему установщику."
                        self.ready = true
                    } else { self.note = error ?? "Сначала добавьте сертификат и профиль." }
                    finish.resume()
                }
            }
        } catch { note = "Загрузка прервалась. Проверьте соединение и свободное место." }
    }
}

struct UpdateScreen: View {
    @Environment(Updates.self) var updates
    @AppStorage("autoCheck") var autoCheck = false
    @State private var status = "Нет сертификата"
    @State private var confirm = false
    @State private var pending = false
    private func key(_ action: String) {
        pending = true
        UpdateSigner.shared.handle(action) { value, error in
            pending = false
            if let error { status = error }
            else if let value { status = value }
            else if action != "import" { status = "Нет сертификата" }
            if action == "remove", let url = updates.signed {
                try? FileManager.default.removeItem(at: url)
                updates.signed = nil
            }
        }
    }
    var body: some View {
        @Bindable var updates = updates
        Form {
            Section("ProMax 0.1.0 Beta") {
                Toggle("Проверять при запуске", isOn: $autoCheck)
                Button("Проверить обновления") { Task { await updates.check() } }
                if !updates.note.isEmpty { Text(updates.note).foregroundStyle(.secondary) }
                if updates.busy { ProgressView() }
                if updates.asset != nil { Button("Обновить") { Task { await updates.download() } } }
                if let url = updates.signed { ShareLink(item: url) { Text("Передать установщику") } }
            }
            Section {
                Text(status)
                Button("Выбрать P12 и mobileprovision") { key("import") }
                Button("Удалить сертификат", role: .destructive) { confirm = true }
            } header: { Text("Подпись на iPhone") } footer: {
                Text("Выберите оба файла одновременно. Нужен профиль той же команды с точным идентификатором приложения. Ключ и пароль хранятся на iPhone. Установку нужно подтвердить отдельно.")
            }
        }.disabled(updates.busy || pending)
        .onAppear { key("status") }
        .navigationTitle("Обновления")
        .confirmationDialog("Удалить ключ и профиль?", isPresented: $confirm) {
            Button("Удалить", role: .destructive) { key("remove") }
        }
        .sheet(isPresented: $updates.ready) {
            if let url = updates.signed { ShareUpdate(url: url) }
        }
    }
}

private struct ShareUpdate: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
