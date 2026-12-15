import SwiftUI

struct LogoMotion: Equatable {
    enum Phase { case idle, spinning, paused, fast, completing, discarding, results }
    let phase: Phase
    let started: TimeInterval
    let initialTurns: Double
    let initialTilt: Double
    static let turnsPerSecond = 0.25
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
        case .spinning: return initialTurns + seconds * Self.turnsPerSecond
        case .fast: return initialTurns + seconds * Self.turnsPerSecond * 2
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

struct LogoRotation: Equatable {
    var origin = 0.0
    var distance = 0.0
    var started = 0.0
    var duration = 0.0
    var tapped = false

    func turns(at now: Double) -> Double {
        guard duration > 0 else { return origin }
        let t = min(1, max(0, (now - started) / duration))
        let remaining = 1 - t
        let eased = tapped ? t * t * (3 - 2 * t) : 1 - remaining * remaining * remaining
        return origin + distance * eased
    }

    static func coast(from origin: Double, velocity: Double, at now: Double) -> Self {
        let speed = min(8, max(-8, velocity))
        let duration = min(1.65, 0.48 + abs(speed) * 0.22)
        return Self(origin: origin, distance: speed * duration / 3, started: now, duration: duration)
    }
}

struct SolverLogo: View {
    let motion: LogoMotion
    let side: CGFloat
    let top: CGFloat
    let reduced: Bool
    @Binding var rotation: LogoRotation
    @GestureState private var dragging = false
    @State private var grab: Double?
    @State private var heldTurns = 0.0

    private func spin() {
        let now = ProcessInfo.processInfo.systemUptime
        rotation = LogoRotation(origin: rotation.turns(at: now), distance: 1, started: now, duration: 0.82, tapped: true)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                let now = ProcessInfo.processInfo.systemUptime
                let start = grab ?? (motion.turns(at: now) + rotation.turns(at: now))
                grab = start
                heldTurns = start + value.translation.width / (side * 1.6)
            }
            .onEnded { value in
                guard let start = grab else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let scale = side * 1.6
                let offset = start + value.translation.width / scale - motion.turns(at: now)
                rotation = .coast(from: offset, velocity: value.velocity.width / scale, at: now)
                grab = nil
            }
            .exclusively(before: TapGesture().onEnded { spin() })
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced || (rotation.duration == 0 && (motion.phase == .idle || motion.phase == .paused)))) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - motion.started)
            let turns = grab == nil ? motion.turns(at: now) + rotation.turns(at: now) : heldTurns
            let degrees = reduced ? 0 : turns * 360
            if motion.transitioning && elapsed >= motion.shatterTime && !reduced {
                let fraction = min(1, (elapsed - motion.shatterTime) / LogoMotion.flight)
                LogoFragments(side: side, top: top, fraction: fraction, angle: degrees * .pi / 180)
            } else if !reduced || !motion.transitioning {
                Image("SolverLogo")
                    .resizable()
                    .frame(width: side, height: side)
                    .rotation3DEffect(.degrees(degrees), axis: (0, 1, 0), perspective: 0.32)
                    .rotation3DEffect(.degrees(reduced ? 0 : -10 * motion.tilt(at: now)), axis: (1, 0, 0), perspective: 0.32)
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
                    .gesture(gesture)
                    .accessibilityLabel("TurboFire is a free poker solver")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { spin() }
                    .padding(.top, top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .onChange(of: dragging) { _, active in
            if !active, grab != nil {
                rotation = LogoRotation(origin: heldTurns - motion.turns(at: ProcessInfo.processInfo.systemUptime))
                grab = nil
            }
        }
        .task(id: rotation) {
            let movement = rotation
            guard movement.duration > 0 else { return }
            let end = movement.started + movement.duration
            do { try await Task.sleep(for: .seconds(max(0, end - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            if rotation == movement {
                rotation = LogoRotation(origin: (movement.origin + movement.distance).truncatingRemainder(dividingBy: 1))
            }
        }
        .allowsHitTesting(!reduced && !motion.transitioning)
        .accessibilityHidden(reduced || motion.transitioning)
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
