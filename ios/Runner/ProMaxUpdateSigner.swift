import Flutter
import UIKit
import Security
import CryptoKit
import UniformTypeIdentifiers
import ZIPFoundation
import ZSign

final class ProMaxUpdateSigner: NSObject, UIDocumentPickerDelegate {
  static let shared = ProMaxUpdateSigner()
  private let queue = DispatchQueue(label: "promax.update.sign", qos: .userInitiated)
  private var completion: FlutterResult?
  private var presenter: UIViewController? {
    var top = UIApplication.shared.windows.first(where: { $0.isKeyWindow })?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
  }

  private struct Credentials: Codable {
    let key: Data
    let profile: Data
    let password: String
  }

  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "io.github.stillemptynow.promax.ipa-signing",
     kSecAttrAccount as String: "local-update",
     kSecAttrSynchronizable as String: false]
  }

  private func store(_ credentials: Credentials) throws {
    let raw = try PropertyListEncoder().encode(credentials)
    let values: [String: Any] = [kSecValueData as String: raw,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure("Не удалось сохранить сертификат в Связке ключей.") }
  }

  private func load() throws -> Credentials? {
    var q = query
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &value)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = value as? Data else {
      throw Failure("Разблокируйте iPhone, чтобы открыть Связку ключей.")
    }
    return try PropertyListDecoder().decode(Credentials.self, from: bytes)
  }

  private func profile(_ bytes: Data) throws -> [String: Any] {
    guard let start = bytes.range(of: Data("<plist".utf8)),
          let end = bytes.range(of: Data("</plist>".utf8), in: start.lowerBound..<bytes.endIndex),
          let result = try PropertyListSerialization.propertyList(
            from: bytes.subdata(in: start.lowerBound..<end.upperBound), format: nil
          ) as? [String: Any] else { throw Failure("Не удалось прочитать профиль mobileprovision.") }
    return result
  }

  private func validate(_ credentials: Credentials) throws -> String {
    let config = try profile(credentials.profile)
    guard let expiry = config["ExpirationDate"] as? Date, expiry > Date() else {
      throw Failure("Срок действия профиля истёк.")
    }
    guard let embedded = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
          let current = try profile(Data(contentsOf: embedded))["TeamIdentifier"] as? [String],
          let team = (config["TeamIdentifier"] as? [String])?.first,
          current.contains(team),
          let bundle = Bundle.main.bundleIdentifier,
          let prefix = (config["ApplicationIdentifierPrefix"] as? [String])?.first,
          let entitlements = config["Entitlements"] as? [String: Any],
          let appID = entitlements["application-identifier"] as? String,
          appID == "\(prefix).\(bundle)" else {
      throw Failure("Для обновления нужен профиль той же команды с точным Bundle ID установленного ProMax. Профили со звёздочкой не поддерживаются.")
    }
    guard (config["ProvisionsAllDevices"] as? Bool == true) ||
            ((config["ProvisionedDevices"] as? [String])?.isEmpty == false) else {
      throw Failure("Нужен профиль для установки на устройство.")
    }
    var items: CFArray?
    let options = [kSecImportExportPassphrase as String: credentials.password]
    guard SecPKCS12Import(credentials.key as CFData, options as CFDictionary, &items) == errSecSuccess,
          let identities = items as? [[String: Any]], identities.count == 1,
          let value = identities.first?[kSecImportItemIdentity as String],
          CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
      throw Failure("Проверьте пароль и файл P12 с закрытым ключом.")
    }
    let identity = value as! SecIdentity
    var certificate: SecCertificate?
    guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let cert = certificate,
          let approved = config["DeveloperCertificates"] as? [Data],
          approved.contains(SecCertificateCopyData(cert) as Data) else {
      throw Failure("Сертификат не соответствует выбранному профилю.")
    }
    let date = DateFormatter.localizedString(from: expiry, dateStyle: .medium, timeStyle: .none)
    return "\(bundle) · профиль до \(date)"
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard completion == nil else {
      result(FlutterError(code: "busy", message: "Подпись уже выполняется.", details: nil))
      return
    }
    completion = result
    switch call.method {
    case "import":
      pick()
    case "remove":
      let status = SecItemDelete(query as CFDictionary)
      if status == errSecSuccess || status == errSecItemNotFound { finish(nil) }
      else { fail("Не удалось удалить сертификат.") }
    case "status":
      run { try self.load().map { try self.validate($0) } }
    case "sign":
      guard let args = call.arguments as? [String: Any] else { fail("Нет данных обновления."); return }
      run {
        guard let credentials = try self.load() else { return nil }
        _ = try self.validate(credentials)
        return try self.sign(args, credentials)
      }
    default:
      finish(FlutterMethodNotImplemented)
    }
  }

  private func run(_ operation: @escaping () throws -> String?) {
    queue.async {
      do {
        let response = try operation()
        DispatchQueue.main.async { self.finish(response) }
      } catch {
        let reason = (error as? Failure)?.errorDescription ?? "Не удалось подготовить IPA. Проверьте файлы и свободное место."
        DispatchQueue.main.async { self.fail(reason) }
      }
    }
  }

  private func finish(_ value: Any?) {
    let callback = completion
    completion = nil
    callback?(value)
  }

  private func fail(_ message: String) {
    finish(FlutterError(code: "signing", message: message, details: nil))
  }

  private func pick() {
    guard let controller = presenter else { fail("Не удалось открыть «Файлы»."); return }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
    picker.delegate = self
    picker.allowsMultipleSelection = true
    controller.present(picker, animated: true)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard urls.count == 2, let keyURL = urls.first(where: { $0.pathExtension.lowercased() == "p12" }),
          let profileURL = urls.first(where: { $0.pathExtension.lowercased() == "mobileprovision" }) else {
      fail("Выберите сразу два файла — .p12 и .mobileprovision.")
      return
    }
    func read(_ url: URL) throws -> Data {
      let granted = url.startAccessingSecurityScopedResource()
      defer { if granted { url.stopAccessingSecurityScopedResource() } }
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      let limit = 4 * 1024 * 1024
      guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit else {
        throw Failure("Некорректный размер файла.")
      }
      return bytes
    }
    do {
      let key = try read(keyURL)
      let provision = try read(profileURL)
      let alert = UIAlertController(title: "Пароль P12", message: "Сертификат, пароль и профиль останутся на этом iPhone в Связке ключей.", preferredStyle: .alert)
      alert.addTextField { field in
        field.isSecureTextEntry = true
        field.placeholder = "Оставьте пустым, если пароля нет"
        field.autocorrectionType = .no
      }
      alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in self.finish(nil) })
      alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak alert] _ in
        let credentials = Credentials(key: key, profile: provision, password: alert?.textFields?.first?.text ?? "")
        self.run {
          let status = try self.validate(credentials)
          try self.store(credentials)
          return status
        }
      })
      let present = {
        guard let presenter = self.presenter else { self.fail("Не удалось открыть ввод пароля."); return }
        presenter.present(alert, animated: true)
      }
      if let transition = controller.transitionCoordinator {
        if !transition.animate(alongsideTransition: nil, completion: { _ in present() }) { present() }
      } else {
        DispatchQueue.main.async { present() }
      }
    } catch { fail("Не удалось прочитать файлы. Сохраните оба файла на iPhone и повторите.") }
  }

  private func sign(_ args: [String: Any], _ credentials: Credentials) throws -> String {
    let fm = FileManager.default
    guard let path = args["path"] as? String, let expected = args["sha256"] as? String,
          let version = args["version"] as? String, let build = args["build"] as? Int,
          let bundle = Bundle.main.bundleIdentifier,
          let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
          let currentBuild = Int(installed), build > currentBuild else {
      throw Failure("Файл не является более новой сборкой ProMax.")
    }
    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard source.lastPathComponent.hasPrefix("promax-update-"), source.pathExtension == "ipa",
          source.path.hasPrefix(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath().path + "/"),
          expected.count == 64 else { throw Failure("Недопустимый источник обновления.") }
    let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
    defer { try? fm.removeItem(at: work) }
    let archiveURL = work.appendingPathComponent("update.ipa")
    try fm.copyItem(at: source, to: archiveURL)
    let digest = SHA256.hash(data: try Data(contentsOf: archiveURL, options: .mappedIfSafe))
    guard digest.map({ String(format: "%02x", $0) }).joined() == expected else {
      throw Failure("Контрольная сумма IPA не совпадает с релизом.")
    }
    let archive = try Archive(url: archiveURL, accessMode: .read)
    var remaining = UInt64(1024 * 1024 * 1024)
    for entry in archive {
      guard entry.path.hasPrefix("Payload/"), !entry.path.split(separator: "/").contains(".."),
            entry.type != .symlink, entry.uncompressedSize <= remaining else {
        throw Failure("Небезопасное содержимое IPA.")
      }
      remaining -= entry.uncompressedSize
    }
    let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
    try fm.unzipItem(at: archiveURL, to: unpacked)
    let payload = unpacked.appendingPathComponent("Payload", isDirectory: true)
    let app = payload.appendingPathComponent("Runner.app", isDirectory: true)
    guard try fm.contentsOfDirectory(atPath: payload.path) == ["Runner.app"],
          let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String: Any],
          info["CFBundleIdentifier"] as? String == "io.github.stillemptynow.promax",
          info["CFBundleExecutable"] as? String == "Runner",
          info["CFBundleShortVersionString"] as? String == version,
          info["CFBundleVersion"] as? String == String(build) else {
      throw Failure("Содержимое IPA не соответствует версии ProMax.")
    }
    let key = work.appendingPathComponent("sign.p12")
    let provision = work.appendingPathComponent("profile.mobileprovision")
    defer { try? fm.removeItem(at: key); try? fm.removeItem(at: provision) }
    try credentials.key.write(to: key, options: .completeFileProtection)
    try credentials.profile.write(to: provision, options: .completeFileProtection)
    guard zsign(app.path, nil, key.path, provision.path, credentials.password, bundle, nil) == 0,
          fm.fileExists(atPath: app.appendingPathComponent("_CodeSignature/CodeResources").path),
          try Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")) == credentials.profile else {
      throw Failure("Не удалось подписать IPA. Проверьте сертификат и профиль.")
    }
    let output = source.deletingLastPathComponent().appendingPathComponent("ProMax-\(build)-signed.ipa")
    let temp = work.appendingPathComponent("signed.ipa")
    try fm.zipItem(at: payload, to: temp, shouldKeepParent: true, compressionMethod: .deflate)
    if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
    try fm.moveItem(at: temp, to: output)
    return output.path
  }
}
