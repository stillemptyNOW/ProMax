import Foundation

struct DeletionDustSample: Equatable {
    let x: CGFloat
    let y: CGFloat
    let radius: CGFloat
    let opacity: Double
}

struct DeletionDustParticle: Equatable {
    let origin: CGPoint
    let drift: CGPoint
    let radius: CGFloat
    let delay: Double
    let strength: Double
    let highlight: Bool

    func sample(progress: Double) -> DeletionDustSample? {
        guard progress.isFinite, progress >= delay, progress < 1 else { return nil }
        let t = min(1, max(0, (progress - delay) / (1 - delay)))
        let travel = 1 - (1 - t) * (1 - t)
        let fadeIn = min(1, t * 9)
        let fadeOut = (1 - t) * (1 - t)
        return DeletionDustSample(
            x: origin.x + drift.x * CGFloat(travel),
            y: origin.y + drift.y * CGFloat(travel) - CGFloat(t * 9),
            radius: max(0.35, radius * CGFloat(1 - t * 0.62)),
            opacity: strength * fadeIn * fadeOut
        )
    }
}

struct DeletionDustBurst: Equatable, Identifiable {
    let id: UUID
    let frame: CGRect
    let particles: [DeletionDustParticle]
}

// Only visible bubble geometry is retained, no text, avatar, image, screenshot,
// raster snapshot or other message content. Seeded and bounded across devices.
struct DeletionDustBatch: Identifiable {
    static let duration: TimeInterval = 0.42
    static let maximumBursts = 12
    static let maximumParticlesPerBurst = 48

    let id: UUID
    let started: Date
    let bursts: [DeletionDustBurst]

    static func make(confirmed: Set<UUID>, frames: [UUID: CGRect], viewport: CGRect,
                     started: Date = Date()) -> DeletionDustBatch? {
        guard valid(viewport) else { return nil }
        var visible: [(UUID, CGRect)] = []
        for id in confirmed {
            guard let frame = frames[id], valid(frame) else { continue }
            let clipped = frame.intersection(viewport)
            if valid(clipped), clipped.width >= 4, clipped.height >= 4 {
                visible.append((id, clipped))
            }
        }
        let chosen = visible.sorted {
            if $0.1.minY != $1.1.minY { return $0.1.minY < $1.1.minY }
            if $0.1.minX != $1.1.minX { return $0.1.minX < $1.1.minX }
            return $0.0.uuidString < $1.0.uuidString
        }.prefix(maximumBursts)
        let bursts = chosen.map { makeBurst(id: $0.0, frame: $0.1) }
        guard !bursts.isEmpty else { return nil }
        return DeletionDustBatch(id: UUID(), started: started, bursts: bursts)
    }

    private static func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite && r.minX.isFinite && r.minY.isFinite &&
            r.maxX.isFinite && r.maxY.isFinite && r.width > 0 && r.height > 0
            && r.width <= 10000 && r.height <= 10000
    }

    private static func makeBurst(id: UUID, frame: CGRect) -> DeletionDustBurst {
        var seed: UInt64 = 14695981039346656037
        for byte in id.uuidString.utf8 { seed = (seed ^ UInt64(byte)) &* 1099511628211 }
        var random = DustRandom(state: seed)
        let area = min(frame.width * frame.height, 1000000)
        let count = min(maximumParticlesPerBurst, max(12, Int(area / 160)))
        let particles = (0..<count).map { i -> DeletionDustParticle in
            // Jitter a regular grid for good coverage without filling the whole
            // row with random noise. Particles sample the visible bubble shape.
            let columns = min(count, max(1, Int(sqrt(CGFloat(count) * frame.width / frame.height))))
            let rows = max(1, (count + columns - 1) / columns)
            let u = (CGFloat(i % columns) + CGFloat(random.unit())) / CGFloat(columns)
            let v = (CGFloat(i / columns) + CGFloat(random.unit())) / CGFloat(rows)
            let corner = min(13, min(frame.width, frame.height) / 2)
            let x = corner / 3 + u * max(0, frame.width - 2 * corner / 3)
            let y = corner / 3 + v * max(0, frame.height - 2 * corner / 3)
            let horizontal = (u - 0.5) * 28 + CGFloat(random.unit() * 36 + 8)
            let vertical = CGFloat(random.unit() * 47 - 35)
            return DeletionDustParticle(
                origin: CGPoint(x: frame.minX + x, y: frame.minY + y),
                drift: CGPoint(x: horizontal, y: vertical),
                radius: CGFloat(random.unit() * 1.65 + 0.65),
                delay: min(0.26, Double(u) * 0.18 + random.unit() * 0.08),
                strength: 0.4 + random.unit() * 0.6,
                highlight: random.unit() > 0.52
            )
        }
        return DeletionDustBurst(id: id, frame: frame, particles: particles)
    }

    func progress(at date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(started) / Self.duration))
    }
}

private struct DustRandom {
    var state: UInt64
    mutating func unit() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return Double((z ^ (z >> 31)) >> 11) / 9007199254740992.0
    }
}
