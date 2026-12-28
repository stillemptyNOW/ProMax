import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

private typealias Item = ReviewedAttachment

private extension ReviewedAttachment {
    static func prepare(_ url: URL, type: UTType) throws -> Self {
        let kind: Kind
        switch type {
        case .jpeg: kind = .jpeg
        case .png: kind = .png
        case .plainText, .utf8PlainText: kind = .text
        default: throw Failure.invalid
        }
        let raw = try copy(url, as: kind)
        if kind == .text { return raw }
        guard let source = CGImageSourceCreateWithData(raw.bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == type.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int, (1...12000).contains(w),
              let h = meta[kCGImagePropertyPixelHeight] as? Int, (1...12000).contains(h),
              w <= 40_000_000 / h else { throw Failure.invalid }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:2048]
        let output = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { throw Failure.invalid }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure.invalid }
        let result = try Self(output as Data, as: kind)
        guard UIImage(data: result.bytes) != nil else { throw Failure.invalid }
        return result
    }
}

private let accepted: [UTType] = [.jpeg, .png, .utf8PlainText, .plainText]

@MainActor private final class Selection: ObservableObject {
    @Published var item: Item?
    @Published var error = false
    @Published var loading = false
    private var ticket = UUID()
    private var progress: Progress?
    private var work: Task<Void, Never>?

    func reset() {
        ticket = UUID()
        progress?.cancel()
        work?.cancel()
        progress = nil
        work = nil
        item = nil
        error = false
        loading = false
    }

    private func finish(_ value: Item?, _ id: UUID) {
        guard id == ticket else { return }
        loading = false
        item = value
        error = value == nil
    }

    func pick(_ providers: [NSItemProvider]) {
        reset()
        guard providers.count == 1, let provider = providers.first,
              let type = accepted.first(where: { provider.registeredTypeIdentifiers.contains($0.identifier) })
        else { error = true; return }
        loading = true
        let id = ticket
        progress = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [weak self] url, failure in
            let value = failure == nil ? url.flatMap { try? Item.prepare($0, type: type) } : nil
            Task { @MainActor in self?.finish(value, id) }
        }
    }

    func pick(_ url: URL) {
        reset()
        loading = true
        let id = ticket
        work = Task.detached { [weak self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let value = UTType(filenameExtension: url.pathExtension).flatMap { try? Item.prepare(url, type: $0) }
            await self?.finish(value, id)
        }
    }
}

private struct PasteButton: UIViewRepresentable {
    let pick: ([NSItemProvider]) -> Void
    final class Target: UIView {
        let control = UIPasteControl(configuration: UIPasteControl.Configuration())
        var receive: (([NSItemProvider]) -> Void)?
        override func paste(itemProviders: [NSItemProvider]) { receive?(itemProviders) }
        override func layoutSubviews() { super.layoutSubviews(); control.frame = bounds }
    }
    func makeUIView(context: Context) -> Target {
        let view = Target()
        view.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: accepted.map(\.identifier))
        view.control.target = view
        view.addSubview(view.control)
        return view
    }
    func updateUIView(_ view: Target, context: Context) { view.receive = pick }
}

private struct PhotoSource: UIViewControllerRepresentable {
    let pick: ([NSItemProvider]) -> Void
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let pick: ([NSItemProvider]) -> Void
        init(_ pick: @escaping ([NSItemProvider]) -> Void) { self.pick = pick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            pick(results.map(\.itemProvider))
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func upload(_ request: URLRequest) async throws -> (Int, Data) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 120
        let client = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await client.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url, http.statusCode == 200,
              http.expectedContentLength <= 65536 else { throw Item.Failure.invalid }
        var result = Data()
        for try await byte in bytes {
            guard result.count < 65536 else { throw Item.Failure.invalid }
            result.append(byte)
        }
        return (http.statusCode, result)
    }
}

struct AttachmentReview: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var selection = Selection()
    @State private var photos = false
    @State private var files = false
    @State private var operation: Task<Void,Never>?
    @State private var outcome: String?
    @State private var active = true
    let chat: RemoteChat
    @State private var account: Int
    @State private var generation: Int
    @State private var recipient: Int
    private var room: NativeDraftSendLedger.Room { .init(account:account,generation:generation,chat:recipient) }
    let notify: Bool

    init(chat: RemoteChat, account: Int, generation: Int, notify: Bool) {
        self.chat = chat
        self.notify = notify
        _account = State(initialValue: account)
        _generation = State(initialValue: generation)
        _recipient = State(initialValue: chat.id)
    }

    private var current: Bool {
        active && recipient == chat.id && phase == .active &&
        session.attachmentReviewAllowed(account:account,generation:generation,chat:recipient) &&
        session.chats[chat.id]?.peer == chat.peer && session.chats[chat.id]?.title == chat.title
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text(chat.title).font(.headline)
                    if let outcome { Text(outcome) }
                    else if let item = selection.item {
                        if item.photo, let image = UIImage(data: item.bytes) {
                            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 340)
                        } else if !item.photo {
                            Text(verbatim: String(decoding: item.bytes, as: UTF8.self))
                        }
                        Text("\(item.name) · \(item.bytes.count) Б")
                        if AttachmentTransfer.verifiedHosts.isEmpty {
                            Text("Отправка файла в MAX недоступна. Адреса загрузки не подтверждены.")
                        }
                        if operation != nil { ProgressView("Ожидание подтверждения MAX") }
                        else {
                            if !item.photo {
                                if session.reviewedTextDraft(item,in:room) != nil {
                                    Button("Добавить текст в черновик") {
                                        guard current, !ScreenshotFixture.active, operation == nil,
                                              selection.item?.bytes == item.bytes,
                                              session.appendReviewedText(item,in:room) else { return }
                                        close()
                                    }
                                    .disabled(!current || ScreenshotFixture.active)
                                    .accessibilityIdentifier("attachment-append-text")
                                } else {
                                    Text("Для вставки нужен непустой текст без форматирования. Лимит черновика при вставке — 4096 единиц UTF-16.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            if !AttachmentTransfer.verifiedHosts.isEmpty {
                                Button(notify ? "Отправить отдельно" : "Отправить отдельно без звука") { send(item) }
                                    .disabled(!current || ScreenshotFixture.active)
                            }
                            Button("Выбрать другое") { selection.reset() }
                        }
                    } else if selection.loading { ProgressView() }
                    else {
                        Text("JPEG или PNG до 5 МиБ, TXT в UTF-8 до 256 КиБ. Фото будет сохранено в копии до 2048 пикселей.")
                        if AttachmentTransfer.verifiedHosts.isEmpty {
                            Text("Файлы остаются на устройстве. Текст из TXT можно добавить в черновик после просмотра.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("Фото") { if current && !ScreenshotFixture.active { photos = true } }
                            .disabled(!current || ScreenshotFixture.active)
                        Button("Файл") { if current && !ScreenshotFixture.active { files = true } }
                            .disabled(!current || ScreenshotFixture.active)
                        if ScreenshotFixture.active {
                            Button("Вставить") {}.disabled(true)
                        } else {
                            PasteButton { providers in
                                guard current else { return }
                                selection.pick(providers)
                            }.frame(width: 170, height: 48)
                        }
                        if selection.error { Text("Не удалось прочитать вложение. Проверьте формат и размер.") }
                    }
                }.padding().privacySensitive()
            }
            .navigationTitle("Вложение")
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button(operation == nil ? "Закрыть" : "Прервать") { close() }
            } }
            .sheet(isPresented: $photos) {
                PhotoSource { providers in
                    photos = false
                    if current && !ScreenshotFixture.active && !providers.isEmpty { selection.pick(providers) }
                }
            }
            .fileImporter(isPresented: $files, allowedContentTypes: accepted) { result in
                if current, !ScreenshotFixture.active, case let .success(url) = result { selection.pick(url) }
            }
        }
        .onChange(of: current, initial: true) { _, ok in if !ok { close() } }
        .onDisappear { invalidate() }
        .interactiveDismissDisabled(operation != nil)
    }

    private func invalidate() {
        active = false
        operation?.cancel()
        selection.reset()
    }

    private func close() { invalidate(); dismiss() }

    private func send(_ item: Item) {
        guard !ScreenshotFixture.active, current, operation == nil, outcome == nil else { return }
        let transfer = AttachmentTransfer(item, account: account, chat: chat.id, hosts: AttachmentTransfer.verifiedHosts)
        operation = Task { @MainActor in
            await session.submitAttachment(transfer, in: chat.id, notify: notify, current: { current }, upload: NoRedirect.upload)
            operation = nil
            if transfer.state == .uncertain {
                let warning = "Доставка не подтверждена. Проверьте историю перед повтором."
                if session.account == account { session.issue = warning }
                outcome = warning
            } else if transfer.state == .confirmed, current {
                outcome = "MAX подтвердил отправку."
            } else { outcome = "Сообщение не отправлено." }
            selection.reset()
        }
    }
}
