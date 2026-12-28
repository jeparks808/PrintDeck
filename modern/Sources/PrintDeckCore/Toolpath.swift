import Foundation

/// What a printed line is, from the slicer's `;TYPE:` comments. Colours as in OrcaSlicer's legend (and the iPad app).
public enum LineType: UInt8, CaseIterable, Sendable {
    case other, outerWall, innerWall, overhang, sparseInfill, solidInfill, topSurface, bridge, gapFill, skirt,
         support, supportInterface

    public var name: String {
        switch self {
        case .other: "Other"
        case .outerWall: "Outer wall"
        case .innerWall: "Inner wall"
        case .overhang: "Overhang wall"
        case .sparseInfill: "Sparse infill"
        case .solidInfill: "Internal solid infill"
        case .topSurface: "Top surface"
        case .bridge: "Bridge"
        case .gapFill: "Gap infill"
        case .skirt: "Skirt / brim"
        case .support: "Support"
        case .supportInterface: "Support interface"
        }
    }

    /// 0…1 red, green, blue.
    public var rgb: (Float, Float, Float) {
        switch self {
        case .other: (0.55, 0.55, 0.55)
        case .outerWall: (1.00, 0.90, 0.30)
        case .innerWall: (1.00, 0.55, 0.15)
        case .overhang: (0.10, 0.40, 1.00)
        case .sparseInfill: (0.70, 0.18, 0.18)
        case .solidInfill: (0.59, 0.33, 0.80)
        case .topSurface: (0.94, 0.25, 0.25)
        case .bridge: (0.30, 0.50, 0.73)
        case .gapFill: (1.00, 1.00, 1.00)
        case .skirt: (0.00, 0.53, 0.43)
        case .support: (0.00, 1.00, 0.00)
        case .supportInterface: (0.12, 0.38, 0.10)
        }
    }

    /// CuraEngine (WALL-OUTER, FILL, SKIN…) and ElegooSlicer / Orca ("Outer wall", "Sparse infill"…) names.
    public init(slicerName t: String) {
        let s = t.lowercased()
        func has(_ w: String) -> Bool { s.contains(w) }
        if has("support") { self = has("interface") ? .supportInterface : .support }
        else if has("skirt") || has("brim") || has("raft") { self = .skirt }
        else if has("bridge") { self = .bridge }
        else if has("overhang") { self = .overhang }
        else if has("outer") { self = .outerWall }
        else if has("inner") || has("wall") || has("perimeter") { self = .innerWall }
        else if has("top") { self = .topSurface }
        else if has("bottom") || has("solid") || has("skin") { self = .solidInfill }
        else if has("gap") { self = .gapFill }
        else if has("fill") { self = .sparseInfill }
        else { self = .other }
    }
}

/// A G-code file's extrusions as line segments, grouped by layer, ready to draw.
///
/// Every extrusion is kept except the start/end `;TYPE:Custom` block (purge lines and the like). Moves in a row are
/// merged into segments of at least `minLength` mm, so a big file stays light; arcs (G2/G3) become short lines.
/// Each segment remembers the byte in the file where it ends, so a running job (Klipper's `virtual_sdcard`
/// `file_position`) maps to the exact line being printed.
public struct Toolpath: Sendable {
    /// x0 y0 z0 x1 y1 z1 per segment, in mm.
    public var points: [Float] = []
    /// Per segment: the line type in the low 4 bits, the tool (T<n>) in the high 4.
    public var kinds: [UInt8] = []
    /// Per segment: the file offset just past the G-code line that drew it.
    public var ends: [UInt32] = []
    /// Per segment: its speed in the G-code, in 0.1 mm/s; that of the travel leading to it; and the milliseconds the
    /// head stands still between the two (retracting, lifting). For working out where the nozzle is (`MotionPlan`).
    public var feeds: [UInt16] = []
    public var hopFeeds: [UInt16] = []
    public var pauses: [UInt16] = []
    /// Layer i owns segments layerStart[i] ..< layerStart[i + 1]; one more entry than layers.
    public var layerStart: [Int] = [0]
    public var layerZ: [Float] = []
    /// The file's filament colours ("; filament_colour = #RRGGBB;#RRGGBB…"), for T0, T1, …
    public var filamentColors: [UInt32] = []
    public var minX: Float = .greatestFiniteMagnitude, minY: Float = .greatestFiniteMagnitude
    public var maxX: Float = -.greatestFiniteMagnitude, maxY: Float = -.greatestFiniteMagnitude, maxZ: Float = 0
    public var minLength: Float = 0
    public var fileBytes = 0
    /// The line types that occur, in legend order.
    public var lineTypesPresent: [LineType] = []

    public var segmentCount: Int { kinds.count }
    public var layerCount: Int { layerZ.count }
    public func lineType(_ segment: Int) -> LineType { LineType(rawValue: kinds[segment] & 15) ?? .other }
    public func tool(_ segment: Int) -> Int { Int(kinds[segment] >> 4) }

    /// How many segments were drawn before the printer reached `filePosition`.
    public func segmentsDone(at filePosition: Int) -> Int {
        var lo = 0, hi = ends.count
        let p = UInt32(clamping: filePosition)
        while lo < hi {
            let mid = (lo + hi) / 2
            if ends[mid] <= p { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The layer a segment belongs to.
    public func layer(ofSegment s: Int) -> Int {
        var lo = 0, hi = layerCount
        while lo < hi {
            let mid = (lo + hi) / 2
            if layerStart[mid + 1] <= s { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, max(0, layerCount - 1))
    }

    public init() {}

    /// Parses G-code in one pass. When more than `maxSegments` pile up, the ones so far are thinned (neighbours
    /// merged) and the merge length doubles, so even a 200 MB file ends up at a size a phone draws smoothly.
    public static func parse(_ data: Data, maxSegments: Int = 1_000_000,
                             progress: (@Sendable (Double) -> Void)? = nil) -> Toolpath {
        var p = Parser(minLength: 0.2, maxSegments: maxSegments)
        data.withUnsafeBytes { p.run($0.bindMemory(to: UInt8.self), progress: progress) }
        return p.finish(fileBytes: data.count)
    }
}

private struct Parser {
    var tp = Toolpath()
    var minLength2: Float
    let maxSegments: Int
    // Machine state
    var x = 0.0, y = 0.0, z = 0.0, e = 0.0
    var absXYZ = true, absE = true
    // Slicer state
    var include = true, type = LineType.other, tool: UInt8 = 0
    var sawLayerMarker = false, sawColors = false
    // A run of short moves being merged
    var chain = false, kx: Float = 0, ky: Float = 0, kz: Float = 0, px: Float = 0, py: Float = 0, pending = false
    var lineEnd = 0
    // Speeds, mm/s, and seconds standing still since the last line
    var feed = 0.0, chainFeed = 0.0, hopFeed = 0.0, segmentFeed = 0.0, pause = 0.0

    init(minLength: Float, maxSegments: Int) {
        tp.minLength = minLength
        minLength2 = minLength * minLength
        self.maxSegments = maxSegments
    }

    mutating func run(_ b: UnsafeBufferPointer<UInt8>, progress: (@Sendable (Double) -> Void)?) {
        var start = 0
        let n = b.count
        var nextReport = 1 << 20
        var i = 0
        while i < n {
            if b[i] == 10 {   // \n
                lineEnd = i + 1
                line(b, start, i)
                start = i + 1
                if tp.kinds.count > maxSegments { thin() }
                if i > nextReport { progress?(Double(i) / Double(n)); nextReport = i + (1 << 20) }
            }
            i += 1
        }
        if start < n { lineEnd = n; line(b, start, n) }
    }

    /// Doubles the merge length and merges neighbouring segments that join end to start (same layer, height and
    /// kind) while both are shorter than it.
    mutating func thin() {
        flush()
        tp.minLength *= 2
        minLength2 = tp.minLength * tp.minLength
        let n = tp.segmentCount
        var out = 0
        var layer = 0
        var newStarts = [Int](repeating: 0, count: tp.layerStart.count)
        func len2(_ i: Int) -> Float {
            let dx = tp.points[i * 6 + 3] - tp.points[i * 6], dy = tp.points[i * 6 + 4] - tp.points[i * 6 + 1]
            return dx * dx + dy * dy
        }
        var i = 0
        while i < n {
            while layer < tp.layerCount, tp.layerStart[layer] == i { newStarts[layer] = out; layer += 1 }
            // Copy segment i to slot `out`.
            if out != i {
                for k in 0..<6 { tp.points[out * 6 + k] = tp.points[i * 6 + k] }
                tp.kinds[out] = tp.kinds[i]
                tp.ends[out] = tp.ends[i]
                tp.feeds[out] = tp.feeds[i]
                tp.hopFeeds[out] = tp.hopFeeds[i]
                tp.pauses[out] = tp.pauses[i]
            }
            // Swallow following segments while they continue this one and it is still short.
            var j = i + 1
            while j < n, layer >= tp.layerCount || tp.layerStart[layer] > j,
                  tp.kinds[j] == tp.kinds[out],
                  tp.points[j * 6] == tp.points[out * 6 + 3], tp.points[j * 6 + 1] == tp.points[out * 6 + 4],
                  tp.points[j * 6 + 2] == tp.points[out * 6 + 2],
                  len2(out) < minLength2 {
                tp.points[out * 6 + 3] = tp.points[j * 6 + 3]
                tp.points[out * 6 + 4] = tp.points[j * 6 + 4]
                tp.ends[out] = tp.ends[j]
                j += 1
            }
            out += 1
            i = j
        }
        while layer < tp.layerCount { newStarts[layer] = out; layer += 1 }
        newStarts[tp.layerCount] = out
        tp.layerStart = newStarts
        tp.points.removeSubrange((out * 6)...)
        tp.kinds.removeSubrange(out...)
        tp.ends.removeSubrange(out...)
        tp.feeds.removeSubrange(out...)
        tp.hopFeeds.removeSubrange(out...)
        tp.pauses.removeSubrange(out...)
    }

    mutating func finish(fileBytes: Int) -> Toolpath {
        flush()
        // Drop an empty last layer.
        while tp.layerCount > 0, tp.layerStart[tp.layerCount] == tp.layerStart[tp.layerCount - 1] {
            tp.layerZ.removeLast()
            tp.layerStart.removeLast()
        }
        tp.fileBytes = fileBytes
        var seen = [Bool](repeating: false, count: 16)
        for k in tp.kinds { seen[Int(k & 15)] = true }
        tp.lineTypesPresent = LineType.allCases.filter { seen[Int($0.rawValue)] }
        if tp.segmentCount == 0 { tp.minX = 0; tp.minY = 0; tp.maxX = 0; tp.maxY = 0 }
        return tp
    }

    // MARK: Lines

    @inline(__always) static func upper(_ c: UInt8) -> UInt8 { c >= 97 && c <= 122 ? c - 32 : c }

    mutating func line(_ b: UnsafeBufferPointer<UInt8>, _ s0: Int, _ end: Int) {
        var s = s0
        while s < end, b[s] == 32 || b[s] == 9 { s += 1 }
        guard s < end else { return }
        let c = Self.upper(b[s])
        if b[s] == 59 {   // ;
            s += 1
            while s < end, b[s] == 32 { s += 1 }
            comment(b, s, end)
            return
        }
        if c == 84, s + 1 < end, b[s + 1] >= 48, b[s + 1] <= 57 {   // T<n>
            var n = 0, k = s + 1
            while k < end, b[k] >= 48, b[k] <= 57 { n = n * 10 + Int(b[k] - 48); k += 1 }
            if n < 16, UInt8(n) != tool { flush(); tool = UInt8(n) }
            return
        }
        guard c == 71 || c == 77 else { return }   // G, M
        var k = s + 1
        let (v, after) = Self.number(b, k, end)
        guard after > k else { return }
        k = after
        let code = Int(v)
        if c == 71 {
            if code >= 0, code <= 3, k >= end || b[k] == 32 || b[k] == 9 || b[k] == 59 { move(code, b, k, end) }
            else if code == 90 { absXYZ = true }
            else if code == 91 { absXYZ = false }
            else if code == 92 { setPosition(b, k, end) }
        } else if code == 82 { absE = true }
        else if code == 83 { absE = false }
    }

    static func number(_ b: UnsafeBufferPointer<UInt8>, _ s0: Int, _ end: Int) -> (Double, Int) {
        var s = s0, neg = false, v = 0.0, f = 0.1, digits = false
        if s < end, b[s] == 45 { neg = true; s += 1 } else if s < end, b[s] == 43 { s += 1 }
        while s < end, b[s] >= 48, b[s] <= 57 { v = v * 10 + Double(b[s] - 48); s += 1; digits = true }
        if s < end, b[s] == 46 {
            s += 1
            while s < end, b[s] >= 48, b[s] <= 57 { v += Double(b[s] - 48) * f; f *= 0.1; s += 1; digits = true }
        }
        return digits ? (neg ? -v : v, s) : (0, s0)
    }

    /// Calls `each` with every letter-number pair up to a comment.
    static func words(_ b: UnsafeBufferPointer<UInt8>, _ s0: Int, _ end: Int, _ each: (UInt8, Double) -> Void) {
        var s = s0
        while s < end {
            let ch = b[s]
            if ch == 59 { return }
            s += 1
            let u = upper(ch)
            guard u >= 65, u <= 90 else { continue }
            let (v, after) = number(b, s, end)
            if after > s { each(u, v); s = after }
        }
    }

    mutating func setPosition(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ end: Int) {
        var nx = x, ny = y, nz = z, ne = e
        Self.words(b, s, end) { k, v in
            switch k {
            case 69: ne = v
            case 88: nx = v
            case 89: ny = v
            case 90: nz = v
            default: break
            }
        }
        x = nx; y = ny; z = nz; e = ne
    }

    mutating func move(_ code: Int, _ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ end: Int) {
        var X = Double.nan, Y = Double.nan, Z = Double.nan, E = Double.nan, I = 0.0, J = 0.0
        Self.words(b, s, end) { k, v in
            switch k {
            case 88: X = v
            case 89: Y = v
            case 90: Z = v
            case 69: E = v
            case 73: I = v
            case 74: J = v
            case 70: if v > 0 { feed = v / 60 }
            default: break
            }
        }
        let ox = x, oy = y, oz = z
        let nx = X.isNaN ? ox : (absXYZ ? X : ox + X)
        let ny = Y.isNaN ? oy : (absXYZ ? Y : oy + Y)
        let nz = Z.isNaN ? oz : (absXYZ ? Z : oz + Z)
        var extruding = false, filament = 0.0
        if !E.isNaN {
            let useAbs = absE && absXYZ   // Klipper: E is relative under G91 or M83
            let de = useAbs ? E - e : E
            e = useAbs ? E : e + E
            extruding = de > 1e-6
            filament = abs(de)
        }
        x = nx; y = ny; z = nz
        let moved = nx != ox || ny != oy
        if !moved, feed > 0 {   // a lift or a retraction: the head stands still over the bed
            let seconds = max(abs(nz - oz), filament) / feed
            if seconds > 0 { flush(); pause += seconds }
        }
        if nz != oz, !moved { flush(); return }
        guard moved else { return }
        guard extruding, include else { flush(); hopFeed = feed; return }
        if code == 2 || code == 3 {
            let cx = ox + I, cy = oy + J, r = hypot(ox - cx, oy - cy)
            let a0 = atan2(oy - cy, ox - cx), a1 = atan2(ny - cy, nx - cx)
            var d = a1 - a0
            if code == 2, d >= 0 { d -= 2 * .pi }
            if code == 3, d <= 0 { d += 2 * .pi }
            let steps = max(1, min(32, Int((abs(d) * r).rounded(.up))))
            var lx = Float(ox), ly = Float(oy)
            for k in 1...steps {
                let a = a0 + d * Double(k) / Double(steps)
                let qx = k == steps ? Float(nx) : Float(cx + r * cos(a))
                let qy = k == steps ? Float(ny) : Float(cy + r * sin(a))
                extrude(lx, ly, qx, qy, Float(nz))
                lx = qx; ly = qy
            }
        } else {
            extrude(Float(ox), Float(oy), Float(nx), Float(ny), Float(nz))
        }
    }

    mutating func comment(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ end: Int) {
        func starts(_ word: String) -> Bool {
            let w = Array(word.utf8)
            guard end - s >= w.count else { return false }
            for i in 0..<w.count where Self.upper(b[s + i]) != Self.upper(w[i]) { return false }
            return true
        }
        if starts("LAYER_CHANGE") {
            sawLayerMarker = true
            newLayer(Float(z))
        } else if starts("Z:") {
            let (v, after) = Self.number(b, s + 2, end)
            if after > s + 2, sawLayerMarker, tp.layerCount > 0 { tp.layerZ[tp.layerCount - 1] = Float(v) }
        } else if starts("LAYER:") {   // CuraEngine: ;LAYER:n before each layer's moves
            sawLayerMarker = true
            pendingCuraLayer = true
        } else if starts("TYPE:") {
            let name = String(decoding: UnsafeBufferPointer(rebasing: b[(s + 5)..<end]), as: UTF8.self)
            let inc = !name.lowercased().contains("custom")
            let t = LineType(slicerName: name)
            if inc != include || t != type { flush() }
            include = inc
            type = t
        } else if !sawColors, starts("filament_colour") {
            sawColors = true
            var i = s + 15
            while i < end, tp.filamentColors.count < 8 {
                guard b[i] == 35 else { i += 1; continue }   // #
                var v: UInt32 = 0, k = 0
                i += 1
                while k < 6, i < end {
                    let ch = b[i] | 0x20
                    let d: UInt32? = ch >= 48 && ch <= 57 ? UInt32(ch - 48) : ch >= 97 && ch <= 102 ? UInt32(ch - 87) : nil
                    guard let d else { break }
                    v = v * 16 + d; k += 1; i += 1
                }
                if k == 6 { tp.filamentColors.append(v) }
            }
        }
    }

    var pendingCuraLayer = false

    mutating func newLayer(_ z: Float) {
        flush()
        let n = tp.layerCount
        if n > 0, tp.layerStart[n - 1] == tp.segmentCount {   // the last layer stayed empty: reuse it
            tp.layerZ[n - 1] = z
            return
        }
        tp.layerZ.append(z)
        tp.layerStart.insert(tp.segmentCount, at: n)
        // layerStart keeps one extra entry (the end), which `emit` keeps current.
    }

    mutating func extrude(_ ox: Float, _ oy: Float, _ nx: Float, _ ny: Float, _ z: Float) {
        if pendingCuraLayer { pendingCuraLayer = false; newLayer(z) }
        else if !sawLayerMarker, tp.layerCount == 0 || z > tp.layerZ[tp.layerCount - 1] + 0.05 { newLayer(z) }
        else if sawLayerMarker, tp.layerCount == 0 { newLayer(z) }
        if tp.layerCount > 0, tp.segmentCount == tp.layerStart[tp.layerCount - 1] { tp.layerZ[tp.layerCount - 1] = max(tp.layerZ[tp.layerCount - 1], z) }
        if !chain || kz != z || chainFeed != feed { flush(); kx = ox; ky = oy; kz = z; chain = true }
        px = nx; py = ny; pending = true
        chainFeed = feed
        let dx = px - kx, dy = py - ky
        if dx * dx + dy * dy >= minLength2 {
            segmentFeed = feed
            emit(kx, ky, px, py, kz)
            kx = px; ky = py; pending = false
        }
    }

    mutating func flush() {
        if chain, pending { segmentFeed = chainFeed; emit(kx, ky, px, py, kz) }
        chain = false
        pending = false
    }

    mutating func emit(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ z: Float) {
        tp.points.append(contentsOf: [x0, y0, z, x1, y1, z])
        tp.kinds.append(type.rawValue | (tool << 4))
        tp.ends.append(UInt32(clamping: lineEnd))
        tp.feeds.append(UInt16(clamping: Int(segmentFeed * 10)))
        tp.hopFeeds.append(UInt16(clamping: Int((hopFeed > 0 ? hopFeed : feed) * 10)))
        tp.pauses.append(UInt16(clamping: Int(pause * 1000)))
        pause = 0
        tp.layerStart[tp.layerStart.count - 1] = tp.segmentCount
        tp.minX = min(tp.minX, x0, x1); tp.maxX = max(tp.maxX, x0, x1)
        tp.minY = min(tp.minY, y0, y1); tp.maxY = max(tp.maxY, y0, y1)
        tp.maxZ = max(tp.maxZ, z)
    }
}

// MARK: Saving

extension Toolpath {
    private static let magic: UInt32 = 0x5044_5450   // "PDTP"
    private static let version: UInt32 = 2

    /// A compact binary copy for the on-device cache (not a stable file format).
    public func serialized() -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func f32(_ v: Float) { u32(v.bitPattern) }
        func raw<T>(_ a: [T]) { a.withUnsafeBytes { d.append(contentsOf: $0) } }
        u32(Self.magic); u32(Self.version)
        u32(UInt32(segmentCount)); u32(UInt32(layerCount)); u32(UInt32(filamentColors.count))
        u32(UInt32(clamping: fileBytes))
        for v in [minX, minY, maxX, maxY, maxZ, minLength] { f32(v) }
        raw(points); raw(kinds); raw(ends); raw(feeds); raw(hopFeeds); raw(pauses)
        raw(layerStart.map { UInt32($0) }); raw(layerZ); raw(filamentColors)
        return d
    }

    public init?(serialized d: Data) {
        var at = 0
        func take(_ n: Int) -> Data? {
            guard at + n <= d.count else { return nil }
            defer { at += n }
            return d.subdata(in: (d.startIndex + at)..<(d.startIndex + at + n))
        }
        func u32() -> UInt32? { take(4).map { $0.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } } }
        func f32() -> Float? { u32().map { Float(bitPattern: $0) } }
        func array<T>(_ n: Int, _: T.Type) -> [T]? {
            take(n * MemoryLayout<T>.stride).map { data in
                data.withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<T>.stride, as: T.self) } }
            }
        }
        guard u32() == Self.magic, u32() == Self.version, let segs = u32().map(Int.init), let layers = u32().map(Int.init),
              let colors = u32().map(Int.init), let bytes = u32().map(Int.init),
              let x0 = f32(), let y0 = f32(), let x1 = f32(), let y1 = f32(), let z1 = f32(), let ml = f32(),
              let pts = array(segs * 6, Float.self), let kinds = array(segs, UInt8.self), let ends = array(segs, UInt32.self),
              let feeds = array(segs, UInt16.self), let hopFeeds = array(segs, UInt16.self), let pauses = array(segs, UInt16.self),
              let starts = array(layers + 1, UInt32.self), let zs = array(layers, Float.self),
              let cols = array(colors, UInt32.self) else { return nil }
        self.init()
        points = pts; self.kinds = kinds; self.ends = ends
        self.feeds = feeds; self.hopFeeds = hopFeeds; self.pauses = pauses
        layerStart = starts.map { Int($0) }; layerZ = zs; filamentColors = cols
        minX = x0; minY = y0; maxX = x1; maxY = y1; maxZ = z1; minLength = ml; fileBytes = bytes
        var seen = [Bool](repeating: false, count: 16)
        for k in kinds { seen[Int(k & 15)] = true }
        lineTypesPresent = LineType.allCases.filter { seen[Int($0.rawValue)] }
    }
}
