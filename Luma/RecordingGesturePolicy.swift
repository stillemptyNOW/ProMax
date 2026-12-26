import Foundation

/// Local interaction only: a recording is never implicitly sent by a gesture.
/// All transitions belong to one explicitly started recording.
struct RecordingGesturePolicy {
    enum Phase: Equatable { case idle, requesting, held, locked, finishing, review }
    enum Action: Equatable { case none, requestPermission(UUID), startCapture, cancel, finishForReview }
    private(set) var phase: Phase = .idle
    private(set) var epoch: UUID?

    mutating func begin() -> Action {
        guard phase == .idle else { return .none }
        let id = UUID()
        epoch = id; phase = .requesting
        return .requestPermission(id)
    }
    mutating func permission(_ id: UUID, granted: Bool) -> Action {
        guard phase == .requesting, epoch == id else { return .none }
        if !granted { return reset(.cancel) }
        phase = .held
        return .startCapture
    }
    mutating func drag(x: Double, y: Double) -> Action {
        guard phase == .held, x.isFinite, y.isFinite else { return .none }
        if x <= -85, abs(x) > abs(y) { return reset(.cancel) }
        if y <= -65, abs(y) >= abs(x) { phase = .locked }
        return .none
    }
    mutating func release() -> Action {
        if phase == .requesting { return reset(.cancel) }
        if phase == .held { return finish() }
        return .none
    }
    mutating func finish() -> Action {
        guard phase == .held || phase == .locked else { return .none }
        phase = .finishing
        return .finishForReview
    }
    mutating func finished(_ id: UUID, valid: Bool) -> Action {
        guard phase == .finishing, epoch == id else { return .none }
        if !valid { return reset(.cancel) }
        phase = .review
        return .none
    }
    mutating func cancel() -> Action { phase == .idle ? .none : reset(.cancel) }
    mutating func resetAfterExplicitSend() { _ = reset(.none) }
    private mutating func reset(_ action: Action) -> Action {
        phase = .idle; epoch = nil
        return action
    }
}

/// Normalized real metering values collected during capture, never fabricated.
struct RecordingWaveform {
    private(set) var samples: [Double] = []
    mutating func add(decibels: Double) {
        guard decibels.isFinite, samples.count < 2400 else { return }
        samples.append(max(0, min(1, (decibels + 60) / 60)))
    }
    func bars(count: Int = 80) -> [Double] {
        guard count > 0, count <= 160, !samples.isEmpty else { return [] }
        let sampleCount: Int = samples.count
        let barCount: Int = min(count, sampleCount)
        var peaks: [Double] = []
        peaks.reserveCapacity(barCount)
        for i in 0..<barCount {
            let start: Int = i * sampleCount / barCount
            let end: Int = (i + 1) * sampleCount / barCount
            let peak: Double = samples[start..<end].max() ?? 0.0
            peaks.append(peak)
        }
        return peaks
    }
}
