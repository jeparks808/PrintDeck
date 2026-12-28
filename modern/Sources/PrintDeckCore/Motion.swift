import Foundation

/// Where the toolhead really was at one moment, from Klipper's `motion_report` (worked out from the steppers' moves,
/// not from the G-code being read, which runs a couple of seconds ahead).
public struct MotionSample: Sendable, Equatable {
    /// The printer's clock, in seconds (Klipper's `eventtime`).
    public var time: Double
    /// G-code coordinates: any X / Y G-code offset is taken off. Z still has the bed mesh in it.
    public var x: Float, y: Float, z: Float
    /// The toolhead's speed, mm/s.
    public var velocity: Float
    /// How far the printer has read the file, in bytes: always at or ahead of the nozzle.
    public var filePosition: Int
    /// The print speed and the machine's limits.
    public var limits = MachineLimits()
    /// When it arrived, on this device's clock (`ProcessInfo.systemUptime`).
    public var received = 0.0

    public init(time: Double, x: Float, y: Float, z: Float, velocity: Float, filePosition: Int) {
        self.time = time
        self.x = x
        self.y = y
        self.z = z
        self.velocity = velocity
        self.filePosition = filePosition
    }
}

/// Puts Moonraker's status messages together into samples. Only fields that changed are sent, so a sample is made
/// exactly when there's a new position, with that message's time.
struct MotionParser {
    private var offsetX = 0.0, offsetY = 0.0, velocity = 0.0, filePosition = 0, limits = MachineLimits()

    static let objects: [String: [String]] = [
        "motion_report": ["live_position", "live_velocity"], "virtual_sdcard": ["file_position"], "gcode_move": ["homing_origin", "speed_factor"],
        "toolhead": ["max_velocity", "max_accel", "minimum_cruise_ratio", "square_corner_velocity"],
    ]

    mutating func sample(from text: String) -> MotionSample? {
        guard let root = J.dict(try? J.parse(Data(text.utf8))) else { return nil }
        if let r = J.dict(root, "result") { return sample(J.dict(r, "status"), J.double(r, "eventtime")) }
        guard J.string(root, "method") == "notify_status_update", let p = J.array(root, "params"), p.count >= 2 else { return nil }
        return sample(J.dict(p[0]), J.double(p[1]))
    }

    private mutating func sample(_ status: [String: Any]?, _ time: Double?) -> MotionSample? {
        guard let status, let time else { return nil }
        if let o = J.array(J.dict(status, "gcode_move"), "homing_origin"), o.count >= 2 {
            offsetX = J.double(o[0]) ?? 0
            offsetY = J.double(o[1]) ?? 0
        }
        let g = J.dict(status, "gcode_move"), th = J.dict(status, "toolhead")
        if let v = J.double(g, "speed_factor") { limits.speedFactor = Float(v) }
        if let v = J.double(th, "max_velocity") { limits.velocity = Float(v) }
        if let v = J.double(th, "max_accel") { limits.acceleration = Float(v) }
        if let v = J.double(th, "minimum_cruise_ratio") { limits.minimumCruiseRatio = Float(v) }
        if let v = J.double(th, "square_corner_velocity") { limits.cornerVelocity = Float(v) }
        if let f = J.int(J.dict(status, "virtual_sdcard"), "file_position") { filePosition = f }
        let m = J.dict(status, "motion_report")
        if let v = J.double(m, "live_velocity") { velocity = v }
        guard let p = J.array(m, "live_position"), p.count >= 3,
              let x = J.double(p[0]), let y = J.double(p[1]), let z = J.double(p[2]) else { return nil }
        var s = MotionSample(time: time, x: Float(x - offsetX), y: Float(y - offsetY), z: Float(z),
                             velocity: Float(velocity), filePosition: filePosition)
        s.limits = limits
        return s
    }
}

extension PrinterClient {
    /// The toolhead's live position, about four times a second; nil when the firmware doesn't report one.
    public func motion() -> AsyncThrowingStream<MotionSample, Error>? {
        guard let m = self as? MoonrakerClient else { return nil }
        return m.motionStream()
    }
}

extension MoonrakerClient {
    /// Subscribes over Moonraker's websocket, as the printer's own web page does. It only listens.
    func motionStream() -> AsyncThrowingStream<MotionSample, Error> {
        let host = host, port = baseURL.port ?? 80, session = session
        return AsyncThrowingStream { out in
            let task = Task.detached {
                do {
                    let ws = try makeWebSocket(host: host, port: port, path: "/websocket", session: session)
                    defer { ws.close() }
                    let ask: [String: Any] = ["jsonrpc": "2.0", "method": "printer.objects.subscribe", "id": 1,
                                              "params": ["objects": MotionParser.objects]]
                    try await ws.send(String(decoding: try JSONSerialization.data(withJSONObject: ask), as: UTF8.self))
                    var parser = MotionParser()
                    try await withTaskCancellationHandler {
                        while !Task.isCancelled {
                            let text = try await ws.receive(), now = ProcessInfo.processInfo.systemUptime
                            if var s = parser.sample(from: text) {
                                s.received = now
                                out.yield(s)
                            }
                        }
                    } onCancel: { ws.close() }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// A place along everything the nozzle does in a toolpath: the lines, and the hops between them. Element 2i is the
/// hop to segment i, element 2i + 1 is segment i itself.
public struct PathPoint: Sendable, Equatable, Comparable {
    public var element: Int
    /// mm into the element.
    public var along: Float

    public init(element: Int, along: Float) {
        self.element = element
        self.along = along
    }

    /// Whole segments printed before this place.
    public var segmentsDone: Int { element / 2 }
    /// Printing segment `segmentsDone`, rather than travelling to it.
    public var isPrinting: Bool { element % 2 == 1 }

    public static func < (a: PathPoint, b: PathPoint) -> Bool { (a.element, a.along) < (b.element, b.along) }
}

extension Toolpath {
    private func ends(_ e: Int) -> (ax: Float, ay: Float, az: Float, bx: Float, by: Float, bz: Float) {
        let s = e / 2, p = s * 6
        if e % 2 == 1 { return (points[p], points[p + 1], points[p + 2], points[p + 3], points[p + 4], points[p + 5]) }
        guard s > 0 else { return (points[0], points[1], points[2], points[0], points[1], points[2]) }
        return (points[p - 3], points[p - 2], points[p - 1], points[p], points[p + 1], points[p + 2])
    }

    func elementLength(_ e: Int) -> Float {
        let q = ends(e)
        return ((q.bx - q.ax) * (q.bx - q.ax) + (q.by - q.ay) * (q.by - q.ay)).squareRoot()
    }

    public func position(_ p: PathPoint) -> (x: Float, y: Float, z: Float) {
        let q = ends(min(p.element, segmentCount * 2 - 1)), len = elementLength(min(p.element, segmentCount * 2 - 1))
        let t = len > 0 ? min(1, max(0, p.along / len)) : 1
        return (q.ax + (q.bx - q.ax) * t, q.ay + (q.by - q.ay) * t, q.az + (q.bz - q.az) * t)
    }

    /// `mm` further along, but not past `limit`.
    func advance(_ p: PathPoint, by mm: Float, limit: PathPoint) -> PathPoint {
        guard mm > 0 else { return min(p, limit) }
        var q = p, left = mm
        while q < limit {
            let len = elementLength(q.element)
            if q.along + left < len || q.element >= segmentCount * 2 - 1 { q.along = min(len, q.along + left); break }
            left -= len - q.along
            q = PathPoint(element: q.element + 1, along: 0)
        }
        return min(q, limit)
    }

    func distance(_ a: PathPoint, _ b: PathPoint) -> Float {
        guard a < b else { return 0 }
        if a.element == b.element { return b.along - a.along }
        return (a.element + 1..<b.element).reduce(elementLength(a.element) - a.along + b.along) { $0 + elementLength($1) }
    }
}

/// Follows the real nozzle along a known toolpath. Each sample of the machine's position is matched to the line (or
/// the hop between lines) it is on; between samples the nozzle moves along that path, at the speeds the machine
/// reported, so corners are taken as corners. Off the path (a purge, a parked head) it goes where the machine goes.
public struct NozzleTracker: Sendable {
    public struct State: Sendable, Equatable {
        public var x: Float, y: Float, z: Float
        /// How much is printed.
        public var progress: PathPoint
        /// Whether the machine is on the toolpath here.
        public var onPath: Bool
    }

    private struct Key: Sendable {
        var time: Double
        var x: Float, y: Float
        var velocity: Float
        var onPath: Bool
        /// The place on the path, or the last known one while off it.
        var progress: PathPoint?
        var limit: PathPoint
    }

    public let toolpath: Toolpath
    private var keys: [Key] = []
    private var misses = 0
    /// Where it goes from the newest sample on.
    private var plan: MotionPlan?
    /// Print speeds and when they were set: a new one only reaches the nozzle once the moves already planned are done.
    private var speeds: [(time: Double, factor: Float)] = []
    /// How far the last matched sample was from the toolpath, in mm (for tests).
    public private(set) var lastOffset: Float?

    public init(_ toolpath: Toolpath) { self.toolpath = toolpath }

    public var newest: Double? { keys.last?.time }

    public mutating func add(_ s: MotionSample) {
        let n = toolpath.segmentCount
        guard n > 0 else { return }
        if let l = keys.last {
            if s.time < l.time - 1 { keys = [] }          // the printer restarted
            else if s.time <= l.time { return }
        }
        // The nozzle can't be past what the printer has read (a merged segment ends a little later).
        let read = min(n, toolpath.segmentsDone(at: s.filePosition) + 2)
        let limit = PathPoint(element: read * 2 - 1, along: toolpath.length(read - 1))
        if let p = keys.last?.progress, p.segmentsDone > read { keys = [] }   // another print of the same file
        let last = keys.last
        var match: (point: PathPoint, off: Float)?
        if let last, let from = last.progress, misses < 4 {
            let travelled = (last.velocity + s.velocity) / 2 * Float(min(1, s.time - last.time))
            match = nearest(s, from: from, to: limit, expected: travelled, reach: travelled * 3 + 40)
        } else {
            // Not placed yet: look back from what has been read; Klipper plans about two seconds ahead.
            var e = max(1, toolpath.segmentsDone(at: s.filePosition)) * 2 - 1
            var back = toolpath.elementLength(e)
            let window = max(150, s.velocity * 4)
            while e > 0, back < window { e -= 1; back += toolpath.elementLength(e) }
            match = nearest(s, from: PathPoint(element: e, along: 0), to: limit, expected: max(0, back - s.velocity * 2), reach: .infinity)
        }
        misses = match == nil ? misses + 1 : 0
        lastOffset = match?.off
        // Standing still sends nothing: hold the old place until just before it moved again.
        if let last, s.time - last.time > 0.6 {
            var hold = last
            hold.time = s.time - 0.25
            hold.velocity = 0
            keys.append(hold)
        }
        keys.append(Key(time: s.time, x: s.x, y: s.y, velocity: s.velocity, onPath: match != nil,
                        progress: match?.point ?? last?.progress, limit: limit))
        if keys.count > 16 { keys.removeFirst(keys.count - 16) }
        if speeds.last?.factor != s.limits.speedFactor { speeds.append((s.time, s.limits.speedFactor)) }
        while speeds.count > 1, speeds[1].time < s.time - 2 { speeds.removeFirst() }
        plan = nil
        if let p = match?.point, s.velocity > 0 {
            var now = s.limits
            now.speedFactor = speeds[0].factor
            plan = MotionPlan(toolpath, from: p, speed: s.velocity, time: s.time, limits: now)
        }
    }

    /// The place on the path between `from` and `to` that is within reach of the sample and best fits how far the
    /// machine can have gone (the path passes close to itself all the time).
    private func nearest(_ s: MotionSample, from: PathPoint, to: PathPoint, expected: Float, reach: Float) -> (point: PathPoint, off: Float)? {
        guard from <= to else { return nil }
        let onLine = max(0.35, toolpath.minLength * 0.6)
        var best: (point: PathPoint, off: Float)?, bestScore = Float.infinity
        var before = -from.along   // from `from` to the start of element e
        for e in from.element...to.element {
            let a = toolpath.position(PathPoint(element: e, along: 0)), len = toolpath.elementLength(e)
            if len > 0 || e % 2 == 1 {
                let b = toolpath.position(PathPoint(element: e, along: len))
                let ux = len > 0 ? (b.x - a.x) / len : 0, uy = len > 0 ? (b.y - a.y) / len : 0
                var t = min(len, max(0, (s.x - a.x) * ux + (s.y - a.y) * uy))
                if e == from.element { t = max(t, min(len, from.along)) }
                let dx = a.x + ux * t - s.x, dy = a.y + uy * t - s.y
                let off = (dx * dx + dy * dy).squareRoot()
                if off <= (e % 2 == 1 ? onLine : max(1, onLine)) {
                    let score = abs(before + t - expected) + off * 8 + (e % 2 == 1 ? 0 : 0.5)
                    if score < bestScore { bestScore = score; best = (PathPoint(element: e, along: t), off) }
                }
            }
            before += len
            if before > reach { break }
        }
        return best
    }

    /// Where the nozzle is at `time` on the printer's clock. Past the newest sample it goes on as the machine plans to
    /// (`MotionPlan`) for up to 1.5 s (messages can be over a second late), then waits; a machine that stops says so,
    /// with a speed of 0.
    public func state(at time: Double) -> State? {
        guard let first = keys.first(where: { $0.progress != nil }) else { return nil }
        guard let i = keys.lastIndex(where: { $0.time <= time && $0.progress != nil }) else { return place(first) }
        let a = keys[i], from = a.progress!
        guard i + 1 < keys.count else {
            guard a.onPath else { return place(a) }
            return place(min(a.limit, plan?.point(at: min(time, a.time + 1.5)) ?? from))
        }
        let b = keys[i + 1], dt = Float(b.time - a.time), f = Float(time - a.time) / max(1e-3, dt)
        guard a.onPath, b.onPath, let to = b.progress, from <= to else {
            var s = place(a)
            s.x = a.x + (b.x - a.x) * f
            s.y = a.y + (b.y - a.y) * f
            s.onPath = false
            return s
        }
        // Distance along the path as a cubic that leaves and arrives at the reported speeds.
        let d = toolpath.distance(from, to), v0 = min(a.velocity * dt, 3 * d), v1 = min(b.velocity * dt, 3 * d)
        let f2 = f * f, f3 = f2 * f
        let mm = d * (3 * f2 - 2 * f3) + v0 * (f3 - 2 * f2 + f) + v1 * (f3 - f2)
        return place(toolpath.advance(from, by: min(d, max(0, mm)), limit: to))
    }

    private func place(_ p: PathPoint) -> State {
        let q = toolpath.position(p)
        return State(x: q.x, y: q.y, z: q.z, progress: p, onPath: true)
    }

    private func place(_ k: Key) -> State {
        var s = place(k.progress!)
        if !k.onPath { s.x = k.x; s.y = k.y; s.onPath = false }
        return s
    }
}
