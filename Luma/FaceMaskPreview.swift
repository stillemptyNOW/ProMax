#if DEBUG
import Foundation
import SwiftUI
import UIKit
import ARKit
import AVFoundation
import SceneKit
import QuartzCore
import simd

/// Local camera preview targets. The session only downshifts, never oscillates
/// between tiers: reopening the lab is an explicit new performance trial.
struct FaceMaskBudget {
    enum Tier: Int, Equatable {
        case stopped, economy, balanced, high
        var targetFPS: Int {
            switch self {
            case .high: return 60
            case .balanced: return 30
            case .economy: return 20
            case .stopped: return 0
            }
        }
        var whiskers: Bool { self == .high || self == .balanced }
        var expression: Bool { self == .high }
    }

    private let captureFPS: Int
    private(set) var tier: Tier
    private var slowWindows = 0

    init(captureFPS: Int, thermal: ProcessInfo.ThermalState, lowPower: Bool) {
        self.captureFPS = captureFPS
        self.tier = Self.ceiling(captureFPS: captureFPS, thermal: thermal, lowPower: lowPower)
    }

    private static func ceiling(captureFPS: Int, thermal: ProcessInfo.ThermalState,
                                lowPower: Bool) -> Tier {
        switch thermal {
        case .critical: return .stopped
        case .serious: return .economy
        case .fair: return captureFPS < 30 ? .economy : .balanced
        case .nominal:
            if captureFPS < 30 { return .economy }
            if lowPower || captureFPS < 60 { return .balanced }
            return .high
        @unknown default: return .economy
        }
    }

    /// The caller provides one independent sample over roughly two seconds.
    /// Two consecutive windows below 80% of target are required for downshift.
    @discardableResult
    mutating func update(thermal: ProcessInfo.ThermalState, lowPower: Bool,
                         renderedFPS: Double?) -> Tier {
        let cap = Self.ceiling(captureFPS: captureFPS, thermal: thermal, lowPower: lowPower)
        if cap.rawValue < tier.rawValue {
            tier = cap
            slowWindows = 0
        }
        guard tier == .high || tier == .balanced else { return tier }
        guard let renderedFPS, renderedFPS.isFinite, renderedFPS >= 0 else {
            slowWindows = 0
            return tier
        }
        if renderedFPS < Double(tier.targetFPS) * 0.8 {
            slowWindows += 1
            if slowWindows >= 2 {
                tier = tier == .high ? .balanced : .economy
                slowWindows = 0
            }
        } else {
            slowWindows = 0
        }
        return tier
    }
}

/// Standalone debug screen, deliberately not wired into production navigation.
/// No camera is started merely by opening the screen.
@MainActor
struct FaceMaskPreview: View {
    @Environment(\.scenePhase) private var phase
    @State private var active = false
    @State private var request: Task<Void, Never>?
    @State private var issue: String?

    var body: some View {
        VStack(spacing: 16) {
            if active {
                FaceMaskARSurface { reason in
                    active = false
                    issue = reason
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .frame(minHeight: 280)
            } else {
                RoundedRectangle(cornerRadius: 18)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "cat")
                            .font(.system(size: 66, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 240)
            }
            Text("3D маска «Кот» — локальный эксперимент")
                .font(.headline)
            Text("Камера включается только по вашему нажатию. Лицевые данные не сохраняются и не отправляются.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            Button(active ? "Остановить камеру" : "Включить локальную камеру") {
                if active { stop() } else { start() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(request != nil)
        }
        .padding()
        .onChange(of: phase) { _, value in
            // A system permission dialog may temporarily make the app inactive.
            // Permission completion must still check that the app is active.
            if value == .background || (active && value != .active) { stop() }
        }
        .onDisappear { stop() }
    }

    private func start() {
        guard !active, request == nil, phase == .active else { return }
        guard ARFaceTrackingConfiguration.isSupported else {
            issue = "Отслеживание лица ARKit недоступно на этом устройстве."
            return
        }
        guard let usage = Bundle.main.object(forInfoDictionaryKey:"NSCameraUsageDescription") as? String,
              !usage.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            issue = "Для отдельной тестовой сборки сначала добавьте NSCameraUsageDescription."
            return
        }
        guard ProcessInfo.processInfo.thermalState != .critical else {
            issue = "Устройство перегрето; дождитесь охлаждения."
            return
        }

        issue = nil
        request = Task {
            let allowed: Bool
            switch AVCaptureDevice.authorizationStatus(for:.video) {
            case .authorized: allowed = true
            case .notDetermined:
                allowed = await withCheckedContinuation { continuation in
                    AVCaptureDevice.requestAccess(for:.video) { granted in
                        continuation.resume(returning:granted)
                    }
                }
            default: allowed = false
            }
            guard !Task.isCancelled else { return }
            request = nil
            guard allowed else {
                issue = "Камера недоступна. Разрешение можно изменить в настройках iPhone."
                return
            }
            guard UIApplication.shared.applicationState == .active else {
                issue = "Камера разрешена. Нажмите ещё раз, когда вернётесь в приложение."
                return
            }
            active = true
        }
    }

    private func stop() {
        request?.cancel()
        request = nil
        active = false
    }
}

@MainActor
private struct FaceMaskARSurface: UIViewRepresentable {
    let onStop: @MainActor (String) -> Void

    func makeCoordinator() -> FaceMaskRenderer {
        FaceMaskRenderer(onStop:onStop)
    }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame:.zero)
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: FaceMaskRenderer) {
        coordinator.stop()
    }
}

/// The renderer uses only ephemeral ARKit anchors. The only cross-thread
/// state is the aggregate frame counter and current quality tier.
private final class FaceMaskRenderer: NSObject, ARSCNViewDelegate {
    private let onStop: @MainActor (String) -> Void
    private weak var view: ARSCNView?
    private var monitor: Task<Void, Never>?
    private var budget: FaceMaskBudget?
    private var sampleStart: CFTimeInterval = 0
    private var warmingUp = true

    private let lock = NSLock()
    private var frames = 0
    private var renderTier = FaceMaskBudget.Tier.balanced

    init(onStop: @escaping @MainActor (String) -> Void) {
        self.onStop = onStop
        super.init()
    }

    @MainActor
    func start(_ view: ARSCNView) {
        self.view = view
        guard ARFaceTrackingConfiguration.isSupported,
              AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              Bundle.main.object(forInfoDictionaryKey:"NSCameraUsageDescription") is String,
              UIApplication.shared.applicationState == .active else {
            Task { @MainActor [weak self] in self?.halt("Камера или отслеживание лица недоступны.") }
            return
        }

        let process = ProcessInfo.processInfo
        let config = ARFaceTrackingConfiguration()
        config.maximumNumberOfTrackedFaces = 1
        config.isLightEstimationEnabled = false
        let initial = FaceMaskBudget(captureFPS:60, thermal:process.thermalState,
                                     lowPower:process.isLowPowerModeEnabled)
        guard initial.tier != .stopped else {
            Task { @MainActor [weak self] in self?.halt("Предпросмотр остановлен из-за перегрева.") }
            return
        }
        // Select an available capture format once. Never reset tracking just to
        // change FPS during a session: render tiers are adjusted separately.
        let formats = ARFaceTrackingConfiguration.supportedVideoFormats
        let suitable = formats.filter { $0.framesPerSecond <= initial.tier.targetFPS }
        if let format = (suitable.isEmpty ? formats : suitable).min(by: { a,b in
            if a.framesPerSecond != b.framesPerSecond {
                return suitable.isEmpty
                    ? a.framesPerSecond < b.framesPerSecond
                    : a.framesPerSecond > b.framesPerSecond
            }
            return a.imageResolution.width * a.imageResolution.height
                 < b.imageResolution.width * b.imageResolution.height
        }) { config.videoFormat = format }

        let policy = FaceMaskBudget(captureFPS:config.videoFormat.framesPerSecond,
                                    thermal:process.thermalState, lowPower:process.isLowPowerModeEnabled)
        guard policy.tier != .stopped else {
            Task { @MainActor [weak self] in self?.halt("Предпросмотр остановлен из-за перегрева.") }
            return
        }
        budget = policy
        apply(policy.tier, to:view)
        view.scene = SCNScene()
        view.delegate = self
        view.automaticallyUpdatesLighting = false
        view.antialiasingMode = .none
        view.rendersContinuously = true
        // Debug-only built-in statistics overlay: observed renderer FPS.
        view.showsStatistics = true
        sampleStart = CACurrentMediaTime()
        view.session.run(config, options:[.resetTracking,.removeExistingAnchors])

        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                guard let self else { return }
                self.poll()
            }
        }
    }

    @MainActor
    private func apply(_ tier: FaceMaskBudget.Tier, to view: ARSCNView) {
        lock.lock()
        renderTier = tier
        frames = 0
        lock.unlock()
        sampleStart = CACurrentMediaTime()
        view.preferredFramesPerSecond = tier.targetFPS
    }

    @MainActor
    private func poll() {
        guard let view, var policy = budget else { return }
        let now = CACurrentMediaTime()
        let elapsed = now - sampleStart
        sampleStart = now
        lock.lock()
        let count = frames
        frames = 0
        lock.unlock()
        let measure: Double? = warmingUp || elapsed < 1 || elapsed > 5
            ? nil : Double(count) / elapsed
        warmingUp = false

        let process = ProcessInfo.processInfo
        let old = policy.tier
        let tier = policy.update(thermal:process.thermalState,
                                 lowPower:process.isLowPowerModeEnabled,
                                 renderedFPS:measure)
        budget = policy
        if tier == .stopped {
            halt("Предпросмотр остановлен из-за перегрева.")
        } else if old != tier {
            apply(tier,to:view)
        }
    }

    @MainActor
    private func halt(_ reason: String) {
        guard view != nil else { return }
        stop()
        onStop(reason)
    }

    @MainActor
    func stop() {
        monitor?.cancel()
        monitor = nil
        view?.session.pause()
        view?.rendersContinuously = false
        view?.delegate = nil
        view = nil
        budget = nil
    }

    func sessionWasInterrupted(_ session: ARSession) {
        // This is a deliberate end to the preview, not automatic resumption.
        Task { @MainActor [weak self] in self?.halt("Камера прервана. Включите предпросмотр заново.") }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        // Do not retain or record any session data or error details.
        Task { @MainActor [weak self] in self?.halt("ARKit остановлен. Повторите попытку вручную.") }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        frames += 1
        lock.unlock()
    }

    private func tier() -> FaceMaskBudget.Tier {
        lock.lock()
        defer { lock.unlock() }
        return renderTier
    }

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let face = anchor as? ARFaceAnchor else { return nil }
        let node = makeCat(face)
        updateCat(node,face:face)
        return node
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let face = anchor as? ARFaceAnchor else { return }
        updateCat(node,face:face)
    }

    private func solid(_ shape: SCNGeometry, _ color: UIColor) -> SCNNode {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        shape.firstMaterial = material
        return SCNNode(geometry:shape)
    }

    /// Original geometric accessory; no proprietary avatar or texture assets.
    /// Geometry is created once per detected anchor rather than rebuilt per frame.
    private func makeCat(_ face: ARFaceAnchor) -> SCNNode {
        let root = SCNNode()
        let l = face.leftEyeTransform.columns.3
        let r = face.rightEyeTransform.columns.3
        let distance = simd_length(SIMD3<Float>(l.x-r.x,l.y-r.y,l.z-r.z))
        let scale = distance.isFinite ? min(1.25,max(0.75,distance / 0.064)) : 1
        root.scale = SCNVector3(scale,scale,scale)

        let plum = UIColor(red:0.31,green:0.23,blue:0.44,alpha:1)
        let pink = UIColor(red:1,green:0.55,blue:0.68,alpha:1)
        for side in [Float(-1),Float(1)] {
            let ear = solid(SCNPyramid(width:0.052,height:0.060,length:0.024),plum)
            ear.position = SCNVector3(side*0.070,0.096,0.008)
            ear.eulerAngles.z = -side*0.17
            root.addChildNode(ear)
            let inner = solid(SCNPyramid(width:0.030,height:0.040,length:0.008),pink)
            inner.position = SCNVector3(0,0.008,0.012)
            ear.addChildNode(inner)
        }

        let noseShape = SCNSphere(radius:0.010)
        noseShape.segmentCount = 12
        let nose = solid(noseShape,pink)
        nose.position = SCNVector3(0,-0.030,0.062)
        nose.scale = SCNVector3(1.2,0.75,0.38)
        root.addChildNode(nose)

        let whiskers = SCNNode()
        whiskers.name = "cat-whiskers"
        for side in [Float(-1),Float(1)] {
            for i in 0..<3 {
                let cylinder = SCNCylinder(radius:0.0012,height:0.052)
                cylinder.radialSegmentCount = 6
                let whisker = solid(cylinder,plum)
                whisker.position = SCNVector3(side*0.053,-0.044+Float(i)*0.007,0.051)
                whisker.eulerAngles.z = -side * .pi / 2 + Float(i-1)*0.20
                whiskers.addChildNode(whisker)
            }
        }
        root.addChildNode(whiskers)

        let tongueShape = SCNSphere(radius:0.014)
        tongueShape.segmentCount = 12
        let tongue = solid(tongueShape,pink)
        tongue.name = "cat-tongue"
        tongue.position = SCNVector3(0,-0.075,0.050)
        tongue.scale = SCNVector3(0.8,0.6,0.25)
        tongue.isHidden = true
        root.addChildNode(tongue)
        return root
    }

    private func updateCat(_ node: SCNNode, face: ARFaceAnchor) {
        node.isHidden = !face.isTracked
        guard face.isTracked else { return }
        let quality = tier()
        node.childNode(withName:"cat-whiskers",recursively:false)?.isHidden = !quality.whiskers
        if let tongue = node.childNode(withName:"cat-tongue",recursively:false) {
            let coefficient = face.blendShapes[.jawOpen]?.floatValue ?? 0
            let jaw = coefficient.isFinite ? min(1,max(0,coefficient)) : 0
            tongue.isHidden = !quality.expression || jaw < 0.35
            if !tongue.isHidden {
                tongue.scale.y = 0.6 + jaw * 0.4
                tongue.position.y = -0.075 - jaw * 0.012
            }
        }
    }
}
#endif
