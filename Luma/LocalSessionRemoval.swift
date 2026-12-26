import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A zero-byte logout marker independent of Keychain. Only ENOENT permits resume.
/// Never follow links or recursively remove a directory on cleanup.
struct SessionResumeBarrier {
    let url: URL

    static func application() throws -> Self {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return Self(url: directory.appendingPathComponent("max-session.resume-denied"))
    }

    func blocked() throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
        return false
    }

    func block() throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if fd >= 0 {
            guard close(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else if errno != EEXIST { throw CocoaError(.fileWriteUnknown) }
        guard try blocked() else { throw CocoaError(.fileWriteUnknown) }
    }

    func unblock() throws {
        if unlink(url.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
final class LocalSessionRemoval {
    enum Failure: Error, Equatable {
        case pending, notDurable, cleanup, unavailable

        var message: String {
            switch self {
            case .pending: return "Автовход заблокирован. Удаление ключа сессии ещё не подтверждено."
            case .notDurable: return "Чаты скрыты только до перезапуска. Не удалось удалить ключ и заблокировать автовход. Повторите удаление до закрытия приложения."
            case .cleanup: return "Ключ удалён. Повторите очистку, чтобы снова разрешить вход."
            case .unavailable: return "Не удалось проверить запрет автовхода. Разблокируйте устройство и повторите проверку."
            }
        }
    }

    private let barrier: () throws -> SessionResumeBarrier
    private let read: () throws -> String?
    private let write: (String?) throws -> Void
    private(set) var failure: Failure?

    init(barrier: @escaping () throws -> SessionResumeBarrier = SessionResumeBarrier.application,
         read: @escaping () throws -> String?, write: @escaping (String?) throws -> Void) {
        self.barrier = barrier
        self.read = read
        self.write = write
    }

    private func requireAccess() throws {
        if failure == .unavailable { failure = nil }
        if let failure { throw failure }
        do {
            if try barrier().blocked() { failure = .pending }
        } catch { failure = .unavailable }
        if let failure { throw failure }
    }

    func candidate() throws -> String? {
        try requireAccess()
        return try read()
    }

    func saveVerified(_ token: String) throws {
        try requireAccess()
        try write(token)
    }

    func forget() -> Failure? {
        failure = .notDurable
        // Attempt both operations even if one storage backend is unavailable.
        let marker = try? barrier()
        if let marker, (try? marker.block()) != nil { failure = .pending }
        do { try write(nil) } catch { return failure }
        do {
            try marker?.unblock()
            failure = nil
        } catch { failure = .cleanup }
        return failure
    }
}
