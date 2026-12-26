import SwiftUI
import AVFoundation
import Security

@MainActor
struct VoiceStudio: View {
    @Environment(\.scenePhase) private var phase
    @State private var keyInput = ""
    @State private var hasKey = false
    @State private var selected = "George"
    @State private var customID = ""
    @State private var recorder: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var seconds = 0
    @State private var original: URL?
    @State private var output: URL?
    @State private var resultName = ""
    @State private var permissionTask: Task<Void, Never>?
    @State private var upload: Task<Void, Never>?
    @State private var confirming = false
    @State private var issue: String?

    private static let voices = [
        "George": "JBFqnCBsd6RMkjVDRZzb",
        "Sarah": "EXAVITQu4vr4xnSDxMaL",
        "Daniel": "onwK4e9ZLuTAKqWW03F9",
        "Charlotte": "XB0fDUnXU5powFXDhCwa"
    ]

    private var voiceID: String {
        Self.voices[selected] ?? customID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validID: Bool {
        (1...128).contains(voiceID.count) && voiceID.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    var body: some View {
        Form {
            recording
            if let output {
                Section {
                    playback(output, title: "Результат · \(resultName)")
                    ShareLink(item: output) {
                        Label("Сохранить или поделиться MP3", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("Чтобы оставить копию, выберите «Сохранить в Файлы» до выхода из студии.")
                }
            }
            settings
            conversion
        }
        .navigationTitle("Студия голоса")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { hasKey = StudioKey.read() != nil }
        .onChange(of: phase) { _, value in
            if value == .background {
                permissionTask?.cancel()
                if recorder != nil { finish() }
                stopPlaying()
                keyInput = ""
            }
        }
        .onDisappear {
            permissionTask?.cancel()
            upload?.cancel()
            upload = nil
            keyInput = ""
            clear()
        }
        .task {
            while !Task.isCancelled {
                if let recorder {
                    seconds = Int(recorder.currentTime)
                    if !recorder.isRecording { finish() }
                }
                if let player, !player.isPlaying { stopPlaying() }
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { break }
            }
        }
        .alert("Студия голоса", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }

    private var recording: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(.largeTitle)
                    .foregroundStyle(recorder == nil ? Color.accentColor : .red)
                    .symbolEffect(.variableColor.iterative, isActive: recorder != nil)
                    .accessibilityHidden(true)
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                    .font(.system(.largeTitle, design: .rounded, weight: .medium))
                    .monospacedDigit()
                if original == nil {
                    Button(action: toggleRecording) {
                        Label(recorder == nil ? "Начать запись" : "Остановить",
                              systemImage: recorder == nil ? "mic.fill" : "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(recorder == nil ? Color.accentColor : .red)
                    .disabled(permissionTask != nil)
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            if let original {
                playback(original, title: "Оригинал")
                Button(role: .destructive, action: clear) {
                    Label(output == nil ? "Удалить запись" : "Удалить обе записи", systemImage: "trash")
                }
                .disabled(upload != nil)
            }
        } footer: {
            Text("Запишите свой голос до 5 минут. Временные файлы удаляются при выходе из студии.")
        }
    }

    private var settings: some View {
        Group {
            Section("Новый голос") {
                Picker("Голос", selection: $selected) {
                    ForEach(Self.voices.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    Text("По ID").tag("ID")
                }
                if selected == "ID" {
                    TextField("Voice ID из ElevenLabs", text: $customID)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !customID.isEmpty && !validID {
                        Text("Проверьте ID голоса.").foregroundStyle(.red)
                    }
                }
            }
            Section {
                if hasKey {
                    Label("Ключ сохранён", systemImage: "lock.fill")
                    Button("Удалить ключ с устройства", role: .destructive) {
                        if StudioKey.remove() { hasKey = false }
                        else { issue = "Не удалось удалить ключ." }
                    }
                } else {
                    SecureField("Ваш API-ключ ElevenLabs", text: $keyInput)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Сохранить ключ") {
                        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
                            issue = "Проверьте написание ключа."
                            return
                        }
                        if StudioKey.save(key) {
                            hasKey = true
                            keyInput = ""
                        } else { issue = "Не удалось записать ключ в Связку ключей." }
                    }
                    .disabled(keyInput.isEmpty)
                }
            } header: {
                Text("ElevenLabs")
            } footer: {
                Text("Ключ хранится в Связке ключей только на этом устройстве. Для обработки нужен доступ к Voice Changer.")
            }
        }
        .disabled(upload != nil)
    }

    private var conversion: some View {
        Section {
            if let upload {
                HStack {
                    ProgressView()
                    Text("Меняем голос…")
                }
                Button("Отменить", role: .cancel) { upload.cancel() }
            } else {
                Button {
                    stopPlaying()
                    confirming = true
                } label: {
                    Label("Изменить голос", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!hasKey || !validID || original == nil)
                .confirmationDialog("Отправить запись в ElevenLabs?", isPresented: $confirming,
                                    titleVisibility: .visible) {
                    Button("Подтвердить и отправить") { convert() }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Подтверждаю, что это моя запись и у меня есть право использовать выбранный голос. ElevenLabs получит запись, ID голоса и API-ключ. Сервис может сохранить запись в истории и списать кредиты. Новый результат заменит предыдущий.")
                }
            }
        }
    }

    private func playback(_ file: URL, title: String) -> some View {
        let active = player?.url == file
        return Button {
            stopPlaying()
            guard !active else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback)
                try session.setActive(true)
                let preview = try AVAudioPlayer(contentsOf: file)
                guard preview.play() else { throw StudioError.audio }
                player = preview
            } catch {
                deactivate()
                issue = "Не удалось воспроизвести запись."
            }
        } label: {
            Label(active ? "Остановить · \(title)" : title, systemImage: active ? "stop.circle.fill" : "play.circle.fill")
        }
    }

    private func stopPlaying() {
        guard let player else { return }
        player.stop()
        self.player = nil
        deactivate()
    }

    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func toggleRecording() {
        if recorder != nil { finish(); return }
        permissionTask = Task {
            defer { permissionTask = nil }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                issue = "Разрешите ProMax доступ к микрофону в настройках iOS."
                return
            }
            let file = URL.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record)
                try session.setActive(true)
                let mic = try AVAudioRecorder(url: file, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
                ])
                guard mic.record(forDuration: 299) else { throw StudioError.audio }
                recorder = mic
            } catch {
                deactivate()
                try? FileManager.default.removeItem(at: file)
                issue = "Не удалось начать запись. Проверьте микрофон и свободное место."
            }
        }
    }

    private func finish() {
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        deactivate()
        guard let clip = try? AVAudioPlayer(contentsOf: recorder.url), clip.duration > 0 else {
            try? FileManager.default.removeItem(at: recorder.url)
            seconds = 0
            issue = "Запись не сохранилась. Попробуйте ещё раз."
            return
        }
        seconds = Int(clip.duration.rounded())
        original = recorder.url
    }

    private func clear() {
        stopPlaying()
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            self.recorder = nil
            deactivate()
        }
        for file in [original, output].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: file)
        }
        original = nil
        output = nil
        seconds = 0
    }

    private func convert() {
        guard let original, validID, upload == nil else { return }
        guard let key = StudioKey.read() else {
            hasKey = false
            issue = "Не удалось прочитать API-ключ."
            return
        }
        let id = voiceID
        let name = selected == "ID" ? id : selected
        upload = Task {
            defer { upload = nil }
            do {
                let data = try await StudioAPI.convert(file: original, voice: id, key: key)
                try Task.checkCancellation()
                guard let audio = try? AVAudioPlayer(data: data), audio.duration > 0 else {
                    throw StudioError.audio
                }
                let file = URL.temporaryDirectory.appendingPathComponent("ProMax-\(UUID()).mp3")
                try data.write(to: file, options: [.atomic, .completeFileProtection])
                stopPlaying()
                if let output { try? FileManager.default.removeItem(at: output) }
                output = file
                resultName = name
            } catch {
                if !Task.isCancelled {
                    issue = (error as? StudioError)?.message ?? "Не удалось обработать запись. Проверьте подключение и свободное место."
                }
            }
        }
    }
}

private enum StudioError: Error {
    case audio, http(Int)

    var message: String {
        switch self {
        case .audio: return "Сервис не вернул воспроизводимую запись."
        case .http(401), .http(403): return "Проверьте API-ключ, его права и баланс ElevenLabs."
        case .http(400), .http(404), .http(422): return "Проверьте ID голоса и доступ к нему в ElevenLabs."
        case .http(429): return "Слишком много запросов. Повторите позже."
        case .http(let code): return "Ошибка ElevenLabs (\(code))."
        }
    }
}

// Reject redirects to keep the key and recording on the intended endpoint.
private final class StudioAPI: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func convert(file: URL, voice: String, key: String) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: "https://api.elevenlabs.io/v1/voice-changer/\(voice)?output_format=mp3_44100_128")
        else { throw StudioError.audio }
        let boundary = UUID().uuidString
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model_id\"\r\n\r\neleven_multilingual_sts_v2\r\n".utf8)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"voice.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(try Data(contentsOf: file))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: StudioAPI(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (data, response) = try await session.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse else { throw StudioError.audio }
        guard http.statusCode == 200 else { throw StudioError.http(http.statusCode) }
        return data
    }
}

private enum StudioKey {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "ProMax.VoiceStudio",
         kSecAttrAccount as String: "ElevenLabs"]
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) -> Bool {
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func remove() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}
