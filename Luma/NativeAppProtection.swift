import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Install-wide protection. A grant is temporary and keyed to the exact
/// authenticated connection (or the unauthenticated entry screen), not a user
/// name, saved token, or another account's previous grant.
struct NativeAppProtectionPolicy {
    enum Configuration: Equatable, Sendable { case unknown, disabled, enabled }
    enum Scene: Equatable, Sendable { case active, inactive, background }
    enum Purpose: Equatable, Sendable { case unlock, enable, disable, repair }
    // Access is a genuinely unauthenticated entry route. A transient ready
    // session without a verified connection must never borrow that grant.
    enum Scope: Equatable, Sendable {
        case access
        case awaitingVerifiedConnection
        case authenticated(owner: Int, generation: Int)

        init(owner: Int, generation: Int) {
            self = .authenticated(owner:owner,generation:generation)
        }
        var valid: Bool {
            if case let .authenticated(owner,generation) = self { return owner > 0 && generation >= 0 }
            return true
        }
        var admitsProtectedUI: Bool {
            valid && self != .awaitingVerifiedConnection
        }
    }
    struct Ticket: Equatable, Sendable {
        let id = UUID()
        let purpose: Purpose
        let scope: Scope
    }
    private(set) var configuration: Configuration = .unknown
    private(set) var scene: Scene = .inactive
    private(set) var scope: Scope = .access
    private(set) var pending: Ticket?
    private(set) var approval: Ticket?
    private var grant = false

    mutating func select(_ value: Scope) {
        guard scope != value else { return }
        scope = value
        revoke()
    }
    mutating func load(_ value: Configuration) {
        revoke()
        configuration = value
    }
    mutating func setScene(_ value: Scene) {
        scene = value
        if value == .background { revoke() }
    }
    mutating func revoke() { pending = nil; approval = nil; grant = false }
    private func granted(_ current: Scope, actuallyActive: Bool) -> Bool {
        configuration == .enabled && scene == .active && actuallyActive && scope == current && current.valid && grant
    }
    func permits(_ current: Scope, actuallyActive: Bool) -> Bool {
        if configuration == .disabled { return current.admitsProtectedUI }
        return current.admitsProtectedUI && granted(current,actuallyActive:actuallyActive)
    }
    // Fresh device-owner authentication may unlock only an opaque retry
    // shell in this state; it cannot admit old account content.
    func permitsConnectionRecovery(_ current: Scope, actuallyActive: Bool) -> Bool {
        guard current == .awaitingVerifiedConnection, scope == current, scene == .active, actuallyActive else { return false }
        return configuration == .disabled || granted(current,actuallyActive:actuallyActive)
    }
    mutating func begin(_ purpose: Purpose, current: Scope) -> Ticket? {
        guard scene == .active, scope == current, current.valid, pending == nil, approval == nil else { return nil }
        switch purpose {
        case .unlock: guard configuration == .enabled && !grant else { return nil }
        case .enable: guard configuration == .disabled && current.admitsProtectedUI else { return nil }
        case .disable: guard configuration == .enabled && grant && current.admitsProtectedUI else { return nil }
        case .repair: guard configuration == .unknown else { return nil }
        }
        let ticket = Ticket(purpose:purpose,scope:scope)
        pending = ticket
        return ticket
    }
    mutating func complete(_ ticket: Ticket, verified: Bool) {
        guard pending == ticket else { return }
        pending = nil
        guard verified, scene != .background, scope == ticket.scope else { return }
        approval = ticket
    }
    func approved(current: Scope) -> Ticket? {
        guard scene == .active, scope == current, let approval, approval.scope == current else { return nil }
        return approval
    }
    mutating func consume(_ ticket: Ticket, current: Scope, persisted: Configuration? = nil) -> Bool {
        guard approved(current:current) == ticket else { return false }
        approval = nil
        switch ticket.purpose {
        case .unlock:
            guard configuration == .enabled else { revoke(); return false }
            grant = true
        case .enable,.repair:
            guard persisted == .enabled else { load(.unknown); return false }
            configuration = .enabled; grant = true
        case .disable:
            guard persisted == .disabled else { load(.unknown); return false }
            configuration = .disabled; grant = false
        }
        return true
    }
}

// Presence of this install-wide App Support marker is monotonic. It is not
// authentication and contains no identifiers/secrets. Missing Keychain state
// cannot mean "disabled" once a protection preference has ever been recorded.
struct NativeAppProtectionMarker {
    let url: URL

    static func application() throws -> Self {
        let directory = try FileManager.default.url(for:.applicationSupportDirectory,
            in:.userDomainMask,appropriateFor:nil,create:true)
        return Self(url:directory.appendingPathComponent("promax-app-lock.ever-configured-v1"))
    }

    func exists() throws -> Bool {
        var info = stat()
        if lstat(url.path,&info) == 0 { return true } // never follow links
        guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
        return false
    }

    func establish() throws {
        // Exclusive, no-follow creation. Never erase/traverse any existing
        // inode: even an unexpected entry is a conservative presence marker.
        let fd = open(url.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        if fd >= 0 {
            let flushed = fsync(fd)
            let closed = close(fd)
            guard flushed == 0 && closed == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else if errno != EEXIST { throw CocoaError(.fileWriteUnknown) }
        // Flush the parent directory where supported. Some iOS filesystems
        // reject directory fsync; a new marker has already been file-synced,
        // and existence is still read back. Other failures remain fail-closed.
        let parent = open(url.deletingLastPathComponent().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let flushed = fsync(parent), syncError = errno
        let closed = close(parent)
        guard closed == 0, flushed == 0 || syncError == EINVAL || syncError == ENOTSUP else { throw CocoaError(.fileWriteUnknown) }
        guard try exists() else { throw CocoaError(.fileWriteUnknown) }
    }
}

// Auditable orchestration for production adapters and independent tests.
// A verified disabled Keychain record is legitimate; absence never is after
// configuration. Do not remove the marker after disable, logout or repair.
enum NativeAppProtectionStorageRule {
    typealias Configuration = NativeAppProtectionPolicy.Configuration
    enum Failure: Error, Equatable { case unavailable }

    static func read(markerExists: () throws -> Bool,
                     establishMarker: () throws -> Void,
                     record: () throws -> Configuration?) throws -> Configuration {
        let witnessed = try markerExists()
        guard let value = try record() else {
            guard !witnessed, try !markerExists() else { throw Failure.unavailable }
            return .disabled // clean install, both witnesses absent
        }
        guard value != .unknown else { throw Failure.unavailable }
        // Earlier candidate installs may have a valid explicit record without
        // the new marker. Establish it before exposing that configuration.
        if !witnessed {
            try establishMarker()
            guard try markerExists() else { throw Failure.unavailable }
        }
        return value
    }

    static func save(_ value: Configuration,
                     markerExists: () throws -> Bool,
                     establishMarker: () throws -> Void,
                     write: (Configuration) throws -> Void,
                     record: () throws -> Configuration?) throws {
        guard value != .unknown else { throw Failure.unavailable }
        try establishMarker()
        guard try markerExists() else { throw Failure.unavailable }
        // The independent marker is established and read back BEFORE writing
        // any enabled/repair/explicit-disable Keychain configuration.
        try write(value)
        guard try record() == value, try markerExists() else { throw Failure.unavailable }
    }
}

#if canImport(UIKit) && canImport(LocalAuthentication) && canImport(Security)
import UIKit
import LocalAuthentication
import Security
import Combine
import SwiftUI

/// Dedicated, device-only record, no MAX token, PIN or biometric material.
private enum NativeAppProtectionStorage {
    static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"io.github.stillemptynow.promax.whole-app-lock-v1",
         kSecAttrAccount as String:"installation", kSecAttrSynchronizable as String:false]
    }
    private static let on = Data("promax-app-lock-v1:enabled".utf8)
    private static let off = Data("promax-app-lock-v1:disabled".utf8)
    enum Failure: Error { case unavailable }
    static func readRecord() throws -> NativeAppProtectionPolicy.Configuration? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let attributes = item as? [String:Any],
              attributes[kSecAttrService as String] as? String == query[kSecAttrService as String] as? String,
              attributes[kSecAttrAccount as String] as? String == query[kSecAttrAccount as String] as? String,
              attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              let value = attributes[kSecValueData as String] as? Data else { throw Failure.unavailable }
        if value == on { return .enabled }; if value == off { return .disabled }
        throw Failure.unavailable
    }
    static func writeRecord(_ value: NativeAppProtectionPolicy.Configuration) throws {
        guard value != .unknown else { throw Failure.unavailable }
        let data = value == .enabled ? on : off
        let values:[String:Any] = [kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,kSecValueData as String:data]
        let result = SecItemUpdate(query as CFDictionary,values as CFDictionary)
        if result == errSecItemNotFound {
            guard SecItemAdd(query.merging(values) { _, rhs in rhs } as CFDictionary,nil) == errSecSuccess else { throw Failure.unavailable }
        } else if result != errSecSuccess { throw Failure.unavailable }
    }
    static func read() throws -> NativeAppProtectionPolicy.Configuration {
        let marker = try NativeAppProtectionMarker.application()
        return try NativeAppProtectionStorageRule.read(markerExists:marker.exists,
            establishMarker:marker.establish,record:readRecord)
    }
    static func save(_ value: NativeAppProtectionPolicy.Configuration) throws {
        let marker = try NativeAppProtectionMarker.application()
        try NativeAppProtectionStorageRule.save(value,markerExists:marker.exists,
            establishMarker:marker.establish,write:writeRecord,record:readRecord)
    }
}

@MainActor final class NativeAppProtection: NSObject, ObservableObject {
    @Published private(set) var policy = NativeAppProtectionPolicy()
    @Published private(set) var issue: String?
    private var context: LAContext?
    private var loaded = false
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(appDidEnterBackground(_:)),name:UIApplication.didEnterBackgroundNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(appWillResignActive(_:)),name:UIApplication.willResignActiveNotification,object:nil)
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    private func cancelContext() { let previous = context; context = nil; previous?.invalidate() }
    @objc private func appDidEnterBackground(_ notification: Notification) { background() }
    @objc private func appWillResignActive(_ notification: Notification) {
        if policy.scene != .background { policy.setScene(.inactive) }
    }
    private func background() { policy.setScene(.background); cancelContext() }
    func prepare(scope: NativeAppProtectionPolicy.Scope, scene: ScenePhase) {
        // Existing simulator test fixtures must not touch Keychain or LA.
        guard !ScreenshotFixture.active else { return }
        if !loaded { reload() }
        select(scope); updateScene(scene,current:scope)
    }
    func reload() {
        guard !ScreenshotFixture.active else { return }
        loaded = true; cancelContext()
        do { policy.load(try NativeAppProtectionStorage.read()); issue = nil }
        catch { policy.load(.unknown); issue = "Не удалось прочитать защиту ProMax. Повторите проверку или восстановите включённую блокировку с помощью кода-пароля iPhone." }
    }
    func select(_ scope: NativeAppProtectionPolicy.Scope) {
        guard policy.scope != scope else { return }
        policy.select(scope); cancelContext()
    }
    func updateScene(_ phase: ScenePhase, current: NativeAppProtectionPolicy.Scope) {
        select(current)
        switch phase {
        case .active: policy.setScene(.active); consume(current:current)
        case .inactive: policy.setScene(.inactive)
        case .background: background()
        @unknown default: background()
        }
    }
    func permits(_ scope: NativeAppProtectionPolicy.Scope, active: Bool) -> Bool {
        ScreenshotFixture.active || policy.permits(scope,actuallyActive:active && UIApplication.shared.applicationState == .active)
    }
    func permitsConnectionRecovery(_ scope: NativeAppProtectionPolicy.Scope, active: Bool) -> Bool {
        !ScreenshotFixture.active && policy.permitsConnectionRecovery(scope,actuallyActive:active && UIApplication.shared.applicationState == .active)
    }
    var busy: Bool { policy.pending != nil || policy.approval != nil }

    func authenticate(_ purpose: NativeAppProtectionPolicy.Purpose,
                      current: @MainActor () -> NativeAppProtectionPolicy.Scope) async {
        guard !ScreenshotFixture.active, !Task.isCancelled, UIApplication.shared.applicationState == .active,
              let ticket = policy.begin(purpose,current:current()) else { return }
        issue = nil
        guard let description = Bundle.main.object(forInfoDictionaryKey:"NSFaceIDUsageDescription") as? String,
              !description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            policy.complete(ticket,verified:false); issue = "Защита недоступна в этой сборке."; return
        }
        let attempt = LAContext(); context = attempt
        attempt.touchIDAuthenticationAllowableReuseDuration = 0
        // Native system biometrics OR device passcode, never an app-owned PIN.
        let systemPolicy = LAPolicy.deviceOwnerAuthentication
        var availability: NSError?
        guard attempt.canEvaluatePolicy(systemPolicy,error:&availability) else {
            if context === attempt { cancelContext() }
            policy.complete(ticket,verified:false)
            issue = "Включите код-пароль в настройках iPhone и повторите попытку."; return
        }
        let verified: Bool = await withTaskCancellationHandler(operation: {
            if Task.isCancelled { return false }
            do { return try await attempt.evaluatePolicy(systemPolicy,localizedReason:"Подтвердите доступ к ProMax") }
            catch { return false }
        }, onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.policy.pending == ticket else { return }
                self.cancelContext()
                self.policy.complete(ticket,verified:false)
            }
        })
        guard context === attempt else { return }
        cancelContext()
        guard !Task.isCancelled, current() == ticket.scope else { policy.complete(ticket,verified:false); return }
        policy.complete(ticket,verified:verified)
        if !verified { issue = "Не удалось подтвердить доступ. Повторите попытку." }
        consume(current:current())
    }
    private func consume(current: NativeAppProtectionPolicy.Scope) {
        guard UIApplication.shared.applicationState == .active,
              let ticket = policy.approved(current:current) else { return }
        if ticket.purpose == .unlock { _ = policy.consume(ticket,current:current); return }
        let desired: NativeAppProtectionPolicy.Configuration = ticket.purpose == .disable ? .disabled : .enabled
        do {
            try NativeAppProtectionStorage.save(desired)
            guard policy.consume(ticket,current:current,persisted:desired) else { policy.load(.unknown); return }
            issue = nil
        } catch { policy.load(.unknown); issue = "Не удалось подтвердить сохранение. Содержимое скрыто; повторите проверку." }
    }
}

@MainActor struct NativeAppLockScreen: View {
    @ObservedObject var protection: NativeAppProtection
    let current: @MainActor () -> NativeAppProtectionPolicy.Scope
    let recoverConnection: (() -> Void)?
    var body: some View {
        VStack(spacing:18) {
            Image("PrivacyFox").resizable().scaledToFit().frame(width:96,height:96).accessibilityHidden(true)
            Text(protection.policy.configuration == .disabled ? "Проверка соединения" : "ProMax защищён").font(.title2.bold())
            let canRecover = protection.permitsConnectionRecovery(current(),active:UIApplication.shared.applicationState == .active)
            Text(protection.issue ?? (canRecover ? "Содержимое скрыто до подтверждения текущей сессии MAX." : "Подтвердите доступ с помощью Face ID, Touch ID или кода-пароля iPhone.")).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if protection.policy.configuration == .unknown {
                Button("Повторить проверку") { protection.reload() }.buttonStyle(.bordered)
                Button("Восстановить включённую блокировку") { Task { await protection.authenticate(.repair,current:current) } }.buttonStyle(.bordered)
            } else if canRecover {
                if let recoverConnection {
                    Button("Повторить подключение",action:recoverConnection).buttonStyle(.borderedProminent)
                } else { ProgressView() }
            } else if protection.policy.configuration == .disabled {
                ProgressView()
            } else {
                Button("Разблокировать") { Task { await protection.authenticate(.unlock,current:current) } }.buttonStyle(.borderedProminent)
            }
        }.disabled(protection.busy).padding(28).frame(maxWidth:.infinity,maxHeight:.infinity)
         .background(Color(uiColor:.systemBackground).ignoresSafeArea())
    }
}
#endif
