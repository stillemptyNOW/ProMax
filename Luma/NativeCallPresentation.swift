import AVFoundation
import Combine
import Foundation

// UI and runtime use the same monotonic clock. Ringing, negotiation and
// reconnecting never accumulate elapsed call time.
struct NativeVoiceElapsedClock: Equatable {
    private(set) var hasConnected = false
    private var start: ContinuousClock.Instant?
    private var accumulated: Duration = .zero

    mutating func setConnected(_ connected: Bool, at now: ContinuousClock.Instant) {
        if connected {
            hasConnected = true
            if start == nil { start = now }
        } else if let start {
            let duration = start.duration(to: now)
            if duration > .zero { accumulated += duration }
            self.start = nil
        }
    }

    func seconds(at now: ContinuousClock.Instant) -> Int64 {
        let current = start.map { max(.zero, $0.duration(to: now)) } ?? .zero
        return max(0, (accumulated + current).components.seconds)
    }
}

struct NativeCallIdentity: Equatable {
    let name: String
    let initials: String?

    // Only the authenticated caller/contact lookup is allowed to supply a
    // display name. No header from an unverified push is interpreted here.
    init(verifiedDisplayName: String?) {
        let cleaned = verifiedDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleaned.isEmpty {
            name = "Контакт MAX"
            initials = nil
        } else {
            // Keep the entire name readable through VoiceOver, but bound
            // pathological wire-sized strings in the foreground presentation.
            name = String(cleaned.prefix(120))
            let parts = name.split(whereSeparator: \.isWhitespace).prefix(2)
            let letters = parts.compactMap { $0.first }.map(String.init).joined().uppercased()
            initials = letters.isEmpty ? nil : String(letters.prefix(2))
        }
    }
}

enum NativeVoiceEffect: Int, CaseIterable {
    case normal = 0, deep, helium, robot, radio
    var title: String {
        switch self {
        case .normal: return "Обычный"
        case .deep: return "Низкий"
        case .helium: return "Гелий"
        case .robot: return "Робот"
        case .radio: return "Радио"
        }
    }
}

enum NativeCallSurfaceAction: Hashable {
    case answer, decline, cancel, end, mute, unmute, speakerOn, speakerOff

    var endsCall: Bool { self == .decline || self == .cancel || self == .end }
}

struct NativeCallSurfaceState: Equatable {
    let identity: NativeCallIdentity
    let role: NativeVoiceCallRole
    let phase: NativeVoiceCallPhase
    let elapsed: NativeVoiceElapsedClock
    let interactive: Bool
    let muted: Bool
    let output: NativeVoiceOutputRoute?
    let pending: NativeCallSurfaceAction?
    let error: String?
    var answerAllowed = true

    var actions: [NativeCallSurfaceAction] {
        guard interactive else { return [] }
        switch phase {
        case .prepared:
            if role == .callee { return answerAllowed ? [.decline, .answer] : [.decline] }
            return [.cancel]
        case .connecting, .ringing:
            return [role == .caller && !elapsed.hasConnected ? .cancel : .end]
        case .active:
            var result: [NativeCallSurfaceAction] = [muted ? .unmute : .mute]
            switch output {
            case .speaker?: result.append(.speakerOff)
            case .receiver?: result.append(.speakerOn)
            default: break // Respect wired/Bluetooth routes and unavailable audio.
            }
            result.append(.end)
            return result
        case .ending, .ended: return []
        }
    }

    func canPerform(_ action: NativeCallSurfaceAction) -> Bool {
        guard actions.contains(action) else { return false }
        guard let pending else { return true }
        // Hanging up must not be blocked by a pending route/mute/answer.
        return action.endsCall && !pending.endsCall
    }

    var canDismiss: Bool {
        if case .ended = phase { return true }
        return false
    }

    var status: String {
        switch phase {
        case .prepared: return role == .callee ? "Входящий звонок" : "Подготовка звонка"
        case .connecting:
            if elapsed.hasConnected { return "Восстанавливаем связь" }
            return "Подключение"
        case .ringing: return "Ожидаем ответа"
        case .active: return "На связи"
        case .ending: return "Завершение звонка"
        case .ended(let reason):
            switch reason {
            case .local, .remote: return "Звонок завершён"
            case .unanswered: return "Нет ответа"
            case .failed: return "Не удалось соединиться"
            case .unsupported: return "Этот тип звонка недоступен"
            }
        }
    }

    var isConnecting: Bool {
        phase == .connecting || phase == .ringing || phase == .ending ||
            (phase == .prepared && role == .caller)
    }

    var activeElapsed: Bool {
        phase == .active && elapsed.hasConnected
    }

    static func durationText(_ seconds: Int64) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return String(format: "%lld:%02lld:%02lld", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%02lld:%02lld", s / 60, s % 60)
    }
}

// Foreground surface owner. Construct only after a genuine authenticated
// service invite/outgoing bootstrap and explicit microphone authorization.
// It does not create MAX credentials, connect at startup, or report a call
// until its caller explicitly invokes present(). System CallKit remains the
// owner of answer/end/mute and audio activation.
@MainActor final class NativeCallPresentation: ObservableObject {
    @Published private(set) var state: NativeCallSurfaceState
    @Published private(set) var voiceEffect: NativeVoiceEffect?
    private let kit: NativeVoiceCallKit
    private let session: NativeVoiceDirectCallSession
    private let identity: NativeCallIdentity
    private let handle: String
    private var bound = false
    private var attempted = false
    private var retired = false
    private var pending: NativeCallSurfaceAction?
    private var pendingToken: UUID?
    private var issue: String?
    private var presentationFailure = false
    private var routeObserver: AnyCancellable?

    init(kit: NativeVoiceCallKit, session: NativeVoiceDirectCallSession,
         verifiedDisplayName: String?, verifiedHandle: String) {
        self.kit = kit
        self.session = session
        let identity = NativeCallIdentity(verifiedDisplayName: verifiedDisplayName)
        self.identity = identity
        self.handle = verifiedHandle
        state = .init(identity: identity, role: session.bootstrap.role, phase: session.phase,
                      elapsed: session.elapsed, interactive: false, muted: session.muted,
                      output: nil, pending: nil, error: nil, answerAllowed:session.canAnswerOrStart)
    }

    func present() async {
        guard !attempted, !retired else { return }
        attempted = true
        // A separate lifetime owner should hold this presentation and the real
        // CallKit object until the system has ended the call.
        do {
            if session.bootstrap.role == .callee {
                _ = try await kit.reportIncoming(session: session, callerName: identity.name, contactHandle: handle)
            } else {
                _ = try await kit.startOutgoing(session: session, contactHandle: handle)
            }
            guard !retired else { return }
            bound = kit.isBound(to: session)
            if bound {
                // A failed second-call report must never replace the first
                // call's UI observer. Bind only the actually accepted owner.
                kit.onPhase = { [weak self] _ in self?.refresh() }
                session.onControlsChanged = { [weak self] in self?.refresh() }
                routeObserver = NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                    .sink { [weak self] _ in Task { @MainActor in self?.refresh() } }
            }
            refresh()
        } catch {
            guard !retired else { return }
            // Do not fabricate a remote hangup or success if CallKit could not
            // present a verified call. The native session retains actual state.
            presentationFailure = true
            issue = "Не удалось открыть звонок. Проверьте подключение и доступ к микрофону."
            refresh()
        }
    }

    // Explicit, idempotent lifetime teardown before a coordinator drops
    // this owner on logout, reconnect or replacement.
    func retire() {
        guard !retired else { return }
        retired = true
        pendingToken = nil; pending = nil
        bound = false
        routeObserver?.cancel(); routeObserver = nil
        session.onControlsChanged = nil
        kit.onPhase = nil
        kit.retire(session: session)
        refresh()
    }

    private func refresh() {
        let phase: NativeVoiceCallPhase = presentationFailure ? .ended(.failed) : session.phase
        state = .init(identity: identity, role: session.bootstrap.role, phase: phase,
                      elapsed: session.elapsed, interactive: bound && !presentationFailure && kit.isBound(to: session), muted: session.muted,
                      output: session.outputRoute, pending: pending,
                      error: issue ?? (phase == .prepared && session.bootstrap.role == .callee &&
                                      !session.microphoneAuthorized ? "Нет доступа к микрофону." : nil),
                      answerAllowed:session.canAnswerOrStart)
        updateVoiceEffect()
    }

    // UI shows only the mode actually processed by the outgoing callback,
    // not the user's pending selection. No synthetic preview uses this owner.
    func updateVoiceEffect() {
        let current = kit.isBound(to: session) ? session.appliedVoiceEffect : nil
        if voiceEffect != current { voiceEffect = current }
    }

    func selectVoiceEffect(_ effect: NativeVoiceEffect) {
        guard kit.isBound(to: session), session.requestVoiceEffect(effect) else {
            issue = "Изменение голоса сейчас недоступно."
            refresh()
            return
        }
        issue = nil
        refresh()
    }

    func perform(_ action: NativeCallSurfaceAction) async {
        guard kit.isBound(to: session), state.canPerform(action) else { refresh(); return }
        let token = UUID()
        pendingToken = token
        pending = action
        issue = nil
        refresh()
        defer {
            if pendingToken == token { pending = nil; pendingToken = nil; refresh() }
        }
        do {
            switch action {
            case .answer: try await kit.requestAnswer()
            case .decline, .cancel, .end: try await kit.requestEnd()
            case .mute: try await kit.requestMute(true)
            case .unmute: try await kit.requestMute(false)
            case .speakerOn: try kit.requestSpeaker(true)
            case .speakerOff: try kit.requestSpeaker(false)
            }
            // CXCallController.request only enqueues an action. Show the real
            // state that follows from the provider/media, not its request ack.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(12))
            while pendingToken == token && !completed(action) && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if pendingToken == token && !completed(action) { issue = "Действие не подтверждено. Попробуйте ещё раз." }
        } catch {
            if pendingToken == token { issue = "Не удалось выполнить действие. Попробуйте ещё раз." }
        }
    }

    private func completed(_ action: NativeCallSurfaceAction) -> Bool {
        if case .ended = session.phase { return true }
        switch action {
        case .answer: return session.phase != .prepared
        case .decline, .cancel, .end: return session.phase == .ending
        case .mute: return session.muted || session.phase != .active
        case .unmute: return !session.muted || session.phase != .active
        case .speakerOn: return session.outputRoute == .speaker || session.phase != .active
        case .speakerOff: return session.outputRoute == .receiver || session.phase != .active
        }
    }
}
