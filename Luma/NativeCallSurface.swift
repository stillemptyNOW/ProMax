import SwiftUI

// In-app ProMax voice-call screen. Deep black is intentional, including in
// light app appearance: the identity and the two critical controls must be
// immediately legible. The view itself never opens a socket or microphone.
struct NativeCallSurface: View {
    let state: NativeCallSurfaceState
    var avatar: Image? = nil
    var isFixture = false
    var now: () -> ContinuousClock.Instant = { ContinuousClock().now }
    let onAction: (NativeCallSurfaceAction) -> Void
    let onDismiss: () -> Void
    var voiceEffect: NativeVoiceEffect? = nil
    var onVoiceEffect: ((NativeVoiceEffect) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var scaledAvatar: CGFloat = 118
    @ScaledMetric(relativeTo: .body) private var scaledControl: CGFloat = 62

    private let subdued = Color(red: 0.66, green: 0.69, blue: 0.73)
    private let green = Color(red: 0.08, green: 0.48, blue: 0.23)
    private let red = Color(red: 0.75, green: 0.17, blue: 0.20)
    private let connected = Color(red: 0.48, green: 0.85, blue: 0.63)

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height && !typeSize.isAccessibilitySize
            ScrollView {
                VStack(spacing: landscape ? 16 : 28) {
                    header
                    if landscape {
                        HStack(alignment: .center, spacing: 40) {
                            identity(avatarSize: min(scaledAvatar, 90))
                                .frame(maxWidth: .infinity)
                            controls.frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: 790)
                    } else {
                        Spacer(minLength: 12)
                        identity(avatarSize: min(scaledAvatar, 168))
                        Spacer(minLength: 24)
                        controls
                    }
                    if isFixture {
                        Text("Демо интерфейса · без сети и микрофона")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(subdued)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, landscape ? 32 : 24)
                .padding(.vertical, landscape ? 10 : 24)
                .frame(maxWidth: landscape ? 900 : 540)
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("promax.nativeCall")
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("ProMax").font(.headline.weight(.semibold))
                Spacer(minLength: 10)
                Label("Голосовой звонок", systemImage: "phone.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(subdued)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("ProMax").font(.headline.weight(.semibold))
                Label("Голосовой звонок", systemImage: "phone.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(subdued)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.13)).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private func identity(avatarSize: CGFloat) -> some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .strokeBorder(state.activeElapsed ? connected.opacity(0.55) : Color.white.opacity(0.18), lineWidth: 1)
                    .frame(width: avatarSize + 18, height: avatarSize + 18)
                ZStack {
                    Circle().fill(Color(white: 0.12))
                    if let avatar {
                        avatar.resizable().scaledToFill()
                    } else if let initials = state.identity.initials {
                        Text(initials)
                            .font(.system(size: avatarSize * 0.33, weight: .medium, design: .rounded))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: avatarSize * 0.36, weight: .light))
                            .foregroundStyle(subdued)
                    }
                }
                .frame(width: avatarSize, height: avatarSize)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            }
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(state.identity.name)
                    .font(.largeTitle.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("promax.nativeCall.identity")

                HStack(spacing: 8) {
                    if state.activeElapsed {
                        Circle().fill(connected).frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    } else if state.isConnecting && !reduceMotion {
                        ProgressView().tint(subdued).controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text(state.status)
                        .font(.body.weight(.medium))
                        .foregroundStyle(state.activeElapsed ? connected : subdued)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("promax.nativeCall.status")
                }

                if state.activeElapsed {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let duration = NativeCallSurfaceState.durationText(state.elapsed.seconds(at: now()))
                        Text(duration)
                            .font(.system(.title2, design: .monospaced).weight(.medium))
                            .foregroundStyle(.white)
                            .accessibilityLabel("Длительность разговора: \(duration)")
                            .accessibilityIdentifier("promax.nativeCall.elapsed")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        VStack(spacing: 20) {
            if state.canDismiss {
                Button(action: onDismiss) {
                    Text("Закрыть")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: 280, minHeight: 52)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("promax.nativeCall.dismiss")
            } else if !state.actions.isEmpty {
                // In accessibility sizes stack the labelled targets rather than
                // shrink names or force clipped controls onto a single line.
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 20) {
                        ForEach(state.actions, id: \.self) { action in control(action) }
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(state.actions, id: \.self) { action in
                            control(action).frame(maxWidth: 125)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if state.phase != .ending {
                Text("Подготавливаем управление звонком")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(subdued)
                    .multilineTextAlignment(.center)
            }

            // Do not display camera, screen sharing, filters or a fake route
            // picker. Only actually supported controls are actionable.
            if state.phase == .active {
                if state.interactive, let voiceEffect, let onVoiceEffect {
                    Menu {
                        ForEach(NativeVoiceEffect.allCases, id: \.rawValue) { effect in
                            Button { onVoiceEffect(effect) } label: {
                                Label(effect.title, systemImage: effect == voiceEffect ? "checkmark" : "waveform")
                            }
                        }
                    } label: {
                        Label("Изменить голос · \(voiceEffect.title)", systemImage: "waveform")
                    }
                    .accessibilityIdentifier("promax.nativeCall.voiceEffect")
                }
                if state.output == .external {
                    Label("Выход звука управляется через iOS", systemImage: "headphones")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(subdued)
                        .multilineTextAlignment(.center)
                }
                if state.output == nil {
                    Text("Управление выходом звука недоступно")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(subdued)
                }
                Text("Только голос. Видео и демонстрация экрана недоступны.")
                    .font(.footnote)
                    .foregroundStyle(subdued)
                    .multilineTextAlignment(.center)
            }
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color(red: 1, green: 0.59, blue: 0.57))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("promax.nativeCall.error")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ action: NativeCallSurfaceAction) -> some View {
        let detail = description(action)
        let selected = action == .unmute || action == .speakerOff
        let primary = action.endsCall || action == .answer
        let diameter = primary ? max(66, min(scaledControl + 6, 90)) : max(58, min(scaledControl, 84))
        let fill = action == .answer ? green : action.endsCall ? red : selected ? Color.white : Color(white: 0.15)
        let foreground = selected && !primary ? Color.black : Color.white
        let enabled = state.canPerform(action)
        let busy = state.pending == action

        return Button {
            onAction(action)
        } label: {
            VStack(spacing: 10) {
                ZStack {
                    if primary || selected {
                        Circle().fill(fill)
                    } else {
                        Circle().fill(.ultraThinMaterial)
                            .overlay(Circle().fill(fill.opacity(0.34)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                    }
                    if busy && !reduceMotion {
                        ProgressView().tint(foreground)
                    } else {
                        Image(systemName: detail.symbol)
                            .font(.system(size: primary ? 25 : 23, weight: .medium))
                            .foregroundStyle(foreground)
                    }
                }
                .frame(width: diameter, height: diameter)
                Text(detail.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
            }
            .frame(minWidth: 76, minHeight: 90)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || busy ? 1 : 0.48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.label)
        .accessibilityValue(detail.value)
        .accessibilityHint(busy ? "Действие выполняется" : "")
        .accessibilityIdentifier(detail.identifier)
    }

    private func description(_ action: NativeCallSurfaceAction)
        -> (title: String, symbol: String, label: String, value: String, identifier: String) {
        switch action {
        case .answer: return ("Принять", "phone.fill", "Принять звонок", "", "promax.nativeCall.answer")
        case .decline: return ("Отклонить", "phone.down.fill", "Отклонить звонок", "", "promax.nativeCall.decline")
        case .cancel: return ("Отменить", "phone.down.fill", "Отменить вызов", "", "promax.nativeCall.cancel")
        case .end: return ("Завершить", "phone.down.fill", "Завершить звонок", "", "promax.nativeCall.end")
        case .mute: return ("Микрофон", "mic.fill", "Выключить микрофон", "Включён", "promax.nativeCall.mic")
        case .unmute: return ("Микрофон", "mic.slash.fill", "Включить микрофон", "Выключен", "promax.nativeCall.mic")
        case .speakerOn: return ("Динамик", "speaker.wave.2", "Включить громкую связь", "Выключена", "promax.nativeCall.speaker")
        case .speakerOff: return ("Динамик", "speaker.wave.2.fill", "Выключить громкую связь", "Включена", "promax.nativeCall.speaker")
        }
    }
}

// Foreground view for a genuine CallKit/media owner. It does not create or
// report a call during rendering, or stop an active call on view disappearance.
@MainActor struct NativeCallScreen: View {
    @ObservedObject var presentation: NativeCallPresentation
    var avatar: Image? = nil
    let onDismiss: () -> Void
    var body: some View {
        NativeCallSurface(state: presentation.state, avatar: avatar,
                          onAction: { action in Task { await presentation.perform(action) } },
                          onDismiss: onDismiss, voiceEffect: presentation.voiceEffect,
                          onVoiceEffect: { presentation.selectVoiceEffect($0) })
        .task {
            while !Task.isCancelled {
                presentation.updateVoiceEffect()
                do { try await Task.sleep(for: .milliseconds(300)) } catch { break }
            }
        }
        .interactiveDismissDisabled(!presentation.state.canDismiss)
    }
}

#if DEBUG && targetEnvironment(simulator)
enum NativeCallPreviewScenario: String {
    case nativeCallIncoming, nativeCallOutgoing, nativeCallActive

    static var current: Self? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--promax-preview"),
              args.indices.contains(index + 1) else { return nil }
        return Self(rawValue: args[index + 1])
    }
}

// The same SwiftUI surface, with a visibly labelled synthetic state only.
// No CallKit/URLSession/RTCPeerConnection/microphone used in captures.
private struct NativeCallSurfacePreview: View {
    let scenario: NativeCallPreviewScenario
    private let captureTime = ContinuousClock().now
    @State private var phase: NativeVoiceCallPhase
    @State private var muted = false
    @State private var output: NativeVoiceOutputRoute? = .receiver
    @State private var closed = false

    init(scenario: NativeCallPreviewScenario) {
        self.scenario = scenario
        _phase = State(initialValue: scenario == .nativeCallIncoming ? .prepared :
                        scenario == .nativeCallOutgoing ? .ringing : .active)
    }

    private var role: NativeVoiceCallRole { scenario == .nativeCallOutgoing ? .caller : .callee }
    private var state: NativeCallSurfaceState {
        var elapsed = NativeVoiceElapsedClock()
        if phase == .active { elapsed.setConnected(true, at: captureTime.advanced(by: .seconds(-74))) }
        return .init(identity: .init(verifiedDisplayName: "Алекс Мельников"), role: role,
                     phase: phase, elapsed: elapsed, interactive: true, muted: muted,
                     output: output, pending: nil, error: nil)
    }

    var body: some View {
        if closed {
            Color.black.ignoresSafeArea().overlay {
                Text("Демо завершено").foregroundStyle(.white)
            }
        } else {
            NativeCallSurface(state: state, isFixture: true, now: { captureTime },
                              onAction: advance, onDismiss: { closed = true })
        }
    }

    private func advance(_ action: NativeCallSurfaceAction) {
        // Only deterministic debug-simulator interaction; never live calling.
        switch action {
        case .answer: phase = .active
        case .decline, .cancel, .end: phase = .ended(.local)
        case .mute: muted = true
        case .unmute: muted = false
        case .speakerOn: output = .speaker
        case .speakerOff: output = .receiver
        }
    }
}
#endif

extension View {
    @ViewBuilder func proMaxNativeCallFixture() -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = NativeCallPreviewScenario.current {
            NativeCallSurfacePreview(scenario: scenario)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
