import SwiftUI

struct LogoMotion: Equatable {
    enum Phase { case idle, spinning, paused, fast, completing, discarding, results }
    let phase: Phase
    let started: TimeInterval
    let initialTurns: Double
    let initialTilt: Double
    static let finale = 2.15
    static let settle = 0.16
    static let flight = 0.88

    init(_ phase: Phase = .idle, from prior: LogoMotion? = nil, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.phase = phase
        started = now
        initialTilt = prior?.tilt(at: now) ?? 0
        initialTurns = prior?.turns(at: now).truncatingRemainder(dividingBy: 1) ?? 0
    }

    var transitioning: Bool { phase == .completing || phase == .discarding }
    var shatterTime: Double { phase == .completing ? Self.finale + Self.settle : 0 }

    func tilt(at now: TimeInterval) -> Double {
        let seconds = max(0, now - started)
        switch phase {
        case .paused: return initialTilt
        case .spinning, .fast: return min(1, initialTilt + seconds * 3)
        case .completing: return initialTilt * max(0, 1 - seconds / Self.finale)
        default: return 0
        }
    }

    func turns(at now: TimeInterval) -> Double {
        let seconds = max(0, now - started)
        switch phase {
        case .spinning: return initialTurns + seconds / 4
        case .fast: return initialTurns + seconds / 2
        case .completing:
            let t = min(1, seconds / Self.finale)
            let eased = t * t * (3 - 2 * t)
            let alignment = initialTurns == 0 ? 0 : 1 - initialTurns
            return initialTurns + (5 + alignment) * eased
        case .paused, .discarding: return initialTurns
        case .idle, .results: return 0
        }
    }
}

struct SolverLogo: View {
    let motion: LogoMotion
    let side: CGFloat
    let top: CGFloat
    let reduced: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced || motion.phase == .idle || motion.phase == .paused)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - motion.started)
            let degrees = reduced ? 0 : motion.turns(at: now) * 360
            if motion.transitioning && elapsed >= motion.shatterTime && !reduced {
                let fraction = min(1, (elapsed - motion.shatterTime) / LogoMotion.flight)
                LogoFragments(side: side, top: top, fraction: fraction, angle: degrees * .pi / 180)
            } else if !reduced || !motion.transitioning {
                Image("SolverLogo")
                    .resizable()
                    .frame(width: side, height: side)
                    .rotation3DEffect(.degrees(degrees), axis: (0, 1, 0), perspective: 0.32)
                    .rotation3DEffect(.degrees(reduced ? 0 : -10 * motion.tilt(at: now)), axis: (1, 0, 0), perspective: 0.32)
                    .padding(.top, top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LogoFragments: View {
    let side: CGFloat
    let top: CGFloat
    let fraction: Double
    let angle: Double

    private struct Shard {
        let outline: Path
        let center: CGPoint
        let direction: Double
        let speed: Double
        let roll: Double
        let tumble: Double
    }

    private static let shards: [Shard] = {
        var seed: UInt64 = 2821541
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 32) / 4294967296
        }
        let n = 6
        var points = [CGPoint]()
        for y in 0...n {
            for x in 0...n {
                let dx = x == 0 || x == n ? 0 : (random() - 0.5) * 0.72
                let dy = y == 0 || y == n ? 0 : (random() - 0.5) * 0.72
                points.append(CGPoint(x: (Double(x) + dx) / Double(n), y: (Double(y) + dy) / Double(n)))
            }
        }
        var pieces = [Shard]()
        func triangle(_ i: Int, _ j: Int, _ k: Int) {
            let a = points[i], b = points[j], c = points[k]
            let center = CGPoint(x: (a.x + b.x + c.x) / 3, y: (a.y + b.y + c.y) / 3)
            var outline = Path()
            outline.addLines([a, b, c])
            outline.closeSubpath()
            let direction = atan2(center.y - 0.5, center.x - 0.5) + (random() - 0.5) * 0.48
            pieces.append(Shard(outline: outline, center: center, direction: direction,
                                speed: 1.14 + random() * 0.86, roll: (random() - 0.5) * 14, tumble: 4 + random() * 12))
        }
        for y in 0..<n {
            for x in 0..<n {
                let i = y * (n + 1) + x
                let j = i + n + 1
                if random() > 0.5 {
                    triangle(i, i+1, j)
                    triangle(j, i+1, j+1)
                } else {
                    triangle(i, i+1, j+1)
                    triangle(i, j+1, j)
                }
            }
        }
        return pieces
    }()

    var body: some View {
        Canvas { context, size in
            let texture = context.resolve(Image("SolverLogo"))
            let radius = hypot(size.width, size.height)
            let gravity = 0.55 * radius * fraction * fraction
            let facing = cos(angle)
            for shard in Self.shards {
                let distance = radius * shard.speed * fraction
                let x = size.width / 2 + (shard.center.x - 0.5) * side * facing + cos(shard.direction) * distance
                let y = top + side / 2 + (shard.center.y - 0.5) * side + sin(shard.direction) * distance + gravity
                let flip = cos(angle + shard.tumble * fraction)
                if abs(flip) < 0.005 { continue }
                var layer = context
                layer.opacity = min(1, (1 - fraction) * 4)
                layer.translateBy(x: x, y: y)
                layer.rotate(by: .radians(shard.roll * fraction))
                layer.scaleBy(x: side * flip, y: side)
                layer.translateBy(x: -shard.center.x, y: -shard.center.y)
                layer.clip(to: shard.outline)
                layer.draw(texture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
    }
}
