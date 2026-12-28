import Foundation

/// What the machine is allowed to do right now, as Klipper reports it.
public struct MachineLimits: Sendable, Equatable {
    /// The print speed setting (M220), 1 = 100 %.
    public var speedFactor: Float = 1
    public var velocity: Float = 500, acceleration: Float = 5000
    public var cornerVelocity: Float = 5, minimumCruiseRatio: Float = 0.5
    public init() {}
}

/// The next couple of seconds of movement along a toolpath, worked out the way Klipper plans it: every line at its
/// G-code speed times the print speed, speeding up and slowing down within the acceleration limit, taking each corner
/// at the speed its angle allows, and standing still for retractions. From where the nozzle was seen and how fast it
/// was going, this says where it is now.
struct MotionPlan: Sendable {
    /// One element of the path, or a stop before it.
    private struct Leg {
        var element: Int, from: Float, length: Float   // mm
        var start: Double, duration: Float             // s after the plan's start
        var v0: Float, v1: Float, v2: Float, a: Float  // speeds in, cruising, out
    }

    private var legs: [Leg] = []
    let time: Double
    private let origin: PathPoint

    init(_ tp: Toolpath, from p: PathPoint, speed: Float, time: Double, limits: MachineLimits, seconds: Double = 1.5) {
        self.time = time
        origin = p
        struct Move {
            var element: Int, length: Float, dx: Float, dy: Float, cruise2: Float, pause: Float
            var maxStart2: Float = 0, maxSmoothed2: Float = 0, delta2: Float = 0, smooth2: Float = 0
            var start2: Float = 0, top2: Float = 0, end2: Float = 0
        }
        let a = max(100, limits.acceleration), smoothA = a * (1 - min(0.99, max(0, limits.minimumCruiseRatio)))
        let junction = limits.cornerVelocity * limits.cornerVelocity * 0.41421356 / a
        let last = tp.segmentCount * 2 - 1
        // The moves from a little before the nozzle (they set the speed into this one) to well past the time wanted.
        var moves: [Move] = [], ahead: Float = 0, pause: Float = 0, e = max(0, p.element - 4)
        let horizon = Float(seconds) + 0.6
        while e <= last, moves.count < 1500 {
            let s = e / 2, len = tp.elementLength(e), printing = e % 2 == 1
            if !printing { pause += Float(tp.pauses[s]) / 1000 / max(0.05, limits.speedFactor) }
            if len > 1e-4 || e == p.element {
                let v = max(1, min(limits.velocity, Float(printing ? tp.feeds[s] : tp.hopFeeds[s]) / 10 * limits.speedFactor))
                let q0 = tp.position(PathPoint(element: e, along: 0)), q1 = tp.position(PathPoint(element: e, along: len))
                let k = len > 1e-4 ? 1 / len : 0
                var m = Move(element: e, length: len, dx: (q1.x - q0.x) * k, dy: (q1.y - q0.y) * k, cruise2: v * v, pause: pause)
                pause = 0
                m.delta2 = 2 * len * a
                m.smooth2 = 2 * len * smoothA
                if let b = moves.last, m.pause == 0, len > 1e-4, b.length > 1e-4 {
                    // Klipper's junction speed: the corner as an arc that strays no further than the limit allows.
                    let cosT = -(b.dx * m.dx + b.dy * m.dy)
                    var v2 = min(m.cruise2, b.cruise2, b.maxStart2 + b.delta2)
                    if cosT > 0.999999 { v2 = 0 } else {
                        let sinHalf = (0.5 * max(0, 1 - cosT)).squareRoot(), cosHalf = (0.5 * max(0, 1 + cosT)).squareRoot()
                        if 1 - sinHalf > 1e-6, cosHalf > 1e-6 {
                            let quarterTan = 0.25 * sinHalf / cosHalf
                            v2 = min(v2, sinHalf / (1 - sinHalf) * junction * a, m.delta2 * quarterTan, b.delta2 * quarterTan)
                        }
                    }
                    if printing != (b.element % 2 == 1) { v2 = min(v2, 22 * 22) }   // the extruder starts or stops
                    m.maxStart2 = max(0, v2)
                    m.maxSmoothed2 = min(m.maxStart2, b.maxSmoothed2 + b.smooth2)
                }
                moves.append(m)
                if e >= p.element { ahead += (e == p.element ? max(0, len - p.along) : len) / v + m.pause }
                if ahead > horizon { break }
            }
            e += 1
        }
        // Klipper's look-ahead, from the last move back: how fast each one can start, and the speed worth reaching.
        var nextEnd2: Float = 0, nextSmoothed2: Float = 0, peak2: Float = 0, delayed: [(i: Int, start: Float, end: Float)] = []
        func set(_ i: Int, _ s: Float, _ c: Float, _ e: Float) { moves[i].start2 = min(s, c); moves[i].top2 = c; moves[i].end2 = min(e, c) }
        for i in moves.indices.reversed() {
            let m = moves[i]
            let reachable = nextEnd2 + m.delta2, start = min(m.maxStart2, reachable)
            let reachableSmoothed = nextSmoothed2 + m.smooth2, smoothed = min(m.maxSmoothed2, reachableSmoothed)
            if smoothed < reachableSmoothed {   // this move can speed up
                if smoothed + m.smooth2 > nextSmoothed2 || !delayed.isEmpty {
                    peak2 = min(m.cruise2, (smoothed + reachableSmoothed) * 0.5)
                    var c = peak2
                    for d in delayed.reversed() {
                        c = min(c, d.start)
                        set(d.i, d.start, c, d.end)
                    }
                    delayed = []
                }
                set(i, start, min((start + reachable) * 0.5, m.cruise2, peak2), nextEnd2)
            } else { delayed.append((i, start, nextEnd2)) }
            nextEnd2 = start
            nextSmoothed2 = smoothed
        }
        for d in delayed { set(d.i, d.start, min(moves[d.i].cruise2, max(d.start, d.end)), d.end) }

        // From the nozzle on, as legs in time.
        var t = 0.0, v = max(0, speed)
        for m in moves where m.element >= p.element {
            let first = m.element == p.element
            if !first, m.pause > 0 {
                legs.append(Leg(element: m.element, from: 0, length: 0, start: t, duration: m.pause, v0: 0, v1: 0, v2: 0, a: a))
                t += Double(m.pause)
                v = 0
            }
            let from = first ? min(m.length, max(0, p.along)) : 0, len = m.length - from
            guard len > 1e-4 else { continue }
            // The speed seen counts for more than the plan on the line it was seen on.
            let v0 = first ? v : min(v, m.top2.squareRoot())
            let top = max(m.top2.squareRoot(), v0, 1), v2 = min(m.end2.squareRoot(), (v0 * v0 + 2 * a * len).squareRoot())
            let v1 = max(v0, v2, min(top, ((2 * a * len + v0 * v0 + v2 * v2) / 2).squareRoot()))
            let up = (v1 * v1 - v0 * v0) / (2 * a), down = (v1 * v1 - v2 * v2) / (2 * a)
            let duration = (v1 - v0) / a + (v1 - v2) / a + max(0, len - up - down) / v1
            legs.append(Leg(element: m.element, from: from, length: len, start: t, duration: duration, v0: v0, v1: v1, v2: v2, a: a))
            t += Double(duration)
            v = v2
            if t > seconds { break }
        }
    }

    /// Where the nozzle is `at` a time on the printer's clock.
    func point(at: Double) -> PathPoint {
        let t = at - time
        guard t > 0, let i = legs.lastIndex(where: { $0.start <= t }) else { return origin }
        let l = legs[i], s = Float(t - l.start)
        guard l.length > 0 else { return PathPoint(element: l.element, along: 0) }
        if s >= l.duration { return PathPoint(element: l.element, along: l.from + l.length) }
        let up = (l.v1 - l.v0) / l.a, down = (l.v1 - l.v2) / l.a, left = l.duration - s
        let mm: Float
        if s < up { mm = l.v0 * s + l.a * s * s / 2 }
        else if left < down { mm = l.length - l.v2 * left - l.a * left * left / 2 }
        else { mm = (l.v1 * l.v1 - l.v0 * l.v0) / (2 * l.a) + l.v1 * (s - up) }
        return PathPoint(element: l.element, along: l.from + min(l.length, max(0, mm)))
    }
}

/// The nozzle to draw, on time: `NozzleTracker` says where the machine is by its plan, and each new reading corrects
/// that. The corrections are eased in over about a tenth of a second and never move the nozzle backwards.
public struct NozzleFollower: Sendable {
    public var tracker: NozzleTracker
    private var shown: PathPoint?, last = 0.0
    /// Left over from a jump between the path and somewhere else.
    private var driftX: Float = 0, driftY: Float = 0
    private var drawn: NozzleTracker.State?

    public init(_ toolpath: Toolpath) { tracker = NozzleTracker(toolpath) }

    /// Moves on to `time` on the printer's clock, and says what to draw.
    public mutating func step(to time: Double) -> NozzleTracker.State? {
        guard var target = tracker.state(at: time) else { return nil }
        let tp = tracker.toolpath, dt = Float(max(0, min(0.5, time - last)))
        let ease = 1 - exp(-dt / 0.12)
        if target.onPath, let from = shown, let before = tracker.state(at: last), before.onPath, time >= last {
            let error = tp.distance(from, before.progress) - tp.distance(before.progress, from)
            if abs(error) < 80 {
                let move = tp.distance(before.progress, target.progress) + error * ease
                let p = tp.advance(from, by: max(0, move), limit: PathPoint(element: tp.segmentCount * 2 - 1, along: .infinity))
                let q = tp.position(p)
                target = NozzleTracker.State(x: q.x, y: q.y, z: q.z, progress: p, onPath: true)
            }
        }
        if let d = drawn, d.onPath != target.onPath {
            driftX = d.x - target.x
            driftY = d.y - target.y
        }
        driftX *= 1 - ease
        driftY *= 1 - ease
        if abs(driftX) + abs(driftY) < 0.01 { driftX = 0; driftY = 0 }
        shown = target.progress
        last = time
        target.x += driftX
        target.y += driftY
        drawn = target
        return target
    }
}
