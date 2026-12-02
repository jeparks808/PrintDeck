import Foundation
import CuraEngine

// On-device slicing for the Centauri Carbon (256 × 256 × 256 mm), ported from the iPad app's PDSlicer: CuraEngine
// 15.04 (linked in, see Sources/CuraEngine) slices the placed model with the current settings, and the G-code is
// wrapped in ElegooSlicer-style metadata (header, 144 × 144 thumbnail, totals, config) so the printer lists its
// layers, time and weight.

public let bedSize: Float = 256

// MARK: - Model

/// An STL / OBJ or a built-in test shape, with a placement (quarter turns about X / Y, any angle about Z, a uniform
/// scale) that the preview and the slice share.
public struct SliceModel: Sendable {
    public let name: String
    /// File path, or "builtin:<name>".
    public let source: String
    /// 9 floats per triangle, mm.
    public let tris: [Float]
    public var quarterX = 0 { didSet { quarterX = ((quarterX % 4) + 4) % 4 } }
    public var quarterY = 0 { didSet { quarterY = ((quarterY % 4) + 4) % 4 } }
    public var rotZ: Float = 0 { didSet { rotZ = fmodf(fmodf(rotZ, 360) + 360, 360) } }
    public var scale: Float = 1 { didSet { scale = max(0.01, min(100, scale)) } }
    /// Free orientation (3 × 3, row-major) applied before the turn about Z: lay on face, auto-orient, tips.
    public var orient: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    /// Extra scale along the plate's X, Y, Z (non-uniform sizing), on top of `scale`.
    public var stretch = SIMD3<Float>(1, 1, 1)
    /// Where the footprint's centre sits on the plate (mm; the plate runs 0…256).
    public var x: Float = bedSize / 2, y: Float = bedSize / 2
    /// How many of it go on the plate, laid out in rows of about √n, `gap` mm apart; (x, y) is the group's centre.
    public var copies = 1 { didSet { copies = max(1, min(Self.maxCopies, copies)) } }
    public var gap: Float = 6 { didSet { gap = max(0, min(50, gap)) } }
    public static let maxCopies = 64
    public var triangleCount: Int { tris.count / 9 }

    public init(name: String, source: String, tris: [Float]) { self.name = name; self.source = source; self.tris = tris }

    public static let maxTriangles = 400_000

    public static func load(_ url: URL) throws -> SliceModel {
        let t = try ModelFile.read(url)
        guard t.count / 9 <= maxTriangles else { throw DesignError("Too detailed: \(t.count / 9) triangles (up to \(maxTriangles)).") }
        return SliceModel(name: url.deletingPathExtension().lastPathComponent, source: url.path, tris: t)
    }

    public static let builtinNames = ["Calibration cube", "Cylinder", "Sphere", "Support test"]

    public static func builtin(_ name: String) -> SliceModel? {
        var t: [Float] = []
        func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) { t += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z] }
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) { tri(a, b, c); tri(a, c, d) }
        func box(_ x0: Float, _ y0: Float, _ z0: Float, _ x1: Float, _ y1: Float, _ z1: Float) {
            let v = (0..<8).map { SIMD3<Float>($0 & 1 != 0 ? x1 : x0, $0 & 2 != 0 ? y1 : y0, $0 & 4 != 0 ? z1 : z0) }
            quad(v[0], v[2], v[3], v[1]); quad(v[4], v[5], v[7], v[6]); quad(v[0], v[1], v[5], v[4])
            quad(v[2], v[6], v[7], v[3]); quad(v[0], v[4], v[6], v[2]); quad(v[1], v[3], v[7], v[5])
        }
        switch name {
        case "Calibration cube": box(0, 0, 0, 20, 20, 20)
        case "Cylinder":
            let n = 72, r: Float = 10, h: Float = 20
            for i in 0..<n {
                let a0 = 2 * Float.pi * Float(i) / Float(n), a1 = 2 * Float.pi * Float(i + 1) / Float(n)
                let p0 = SIMD3(r * cos(a0), r * sin(a0), 0), p1 = SIMD3(r * cos(a1), r * sin(a1), 0)
                let q0 = SIMD3(p0.x, p0.y, h), q1 = SIMD3(p1.x, p1.y, h)
                quad(p0, p1, q1, q0)
                tri(SIMD3(0, 0, 0), p1, p0)
                tri(SIMD3(0, 0, h), q0, q1)
            }
        case "Sphere":
            let seg = 64, rings = 32, r: Float = 15, lo = 3
            func P(_ i: Int, _ j: Int) -> SIMD3<Float> {
                let th = Float.pi * Float(i) / Float(rings), ph = 2 * Float.pi * Float(j) / Float(seg)
                return SIMD3(r * sin(th) * cos(ph), r * sin(th) * sin(ph), -r * cos(th))
            }
            for i in lo..<rings {
                for j in 0..<seg {
                    let a = P(i, j), c = P(i + 1, j + 1), d = P(i + 1, j), b = P(i, j + 1)
                    if i + 1 == rings { tri(a, b, c) } else { quad(a, b, c, d) }
                }
            }
            let centre = SIMD3<Float>(0, 0, P(lo, 0).z)
            for j in 0..<seg { tri(centre, P(lo, j + 1), P(lo, j)) }
        case "Support test":
            box(20, 0, 0, 30, 10, 20)
            box(0, 0, 20, 50, 10, 25)
        default: return nil
        }
        return SliceModel(name: name, source: "builtin:" + name, tris: t)
    }

    static func mul(_ a: [Float], _ b: [Float]) -> [Float] {
        (0..<9).map { k in let r = k / 3, c = k % 3; return (0..<3).reduce(0) { $0 + a[r * 3 + $1] * b[$1 * 3 + c] } }
    }
    static func rz(_ deg: Float) -> [Float] { let a = deg * .pi / 180; return [cos(a), -sin(a), 0, sin(a), cos(a), 0, 0, 0, 1] }
    static func rx(_ deg: Float) -> [Float] { let a = deg * .pi / 180; return [1, 0, 0, 0, cos(a), -sin(a), 0, sin(a), cos(a)] }
    static func ry(_ deg: Float) -> [Float] { let a = deg * .pi / 180; return [cos(a), 0, sin(a), 0, 1, 0, -sin(a), 0, cos(a)] }
    static func transpose(_ m: [Float]) -> [Float] { [m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]] }

    /// The rotation only: Rz(rotZ) · orient · Ry(90°·quarterY) · Rx(90°·quarterX).
    public var rotation: [Float] {
        Self.mul(Self.rz(rotZ), Self.mul(orient, Self.mul(Self.ry(90 * Float(quarterY)), Self.rx(90 * Float(quarterX)))))
    }

    /// diag(scale · stretch) · rotation, as a 3 × 3 row-major matrix.
    public var matrix: [Float] {
        let r = rotation, k = stretch * scale
        return (0..<9).map { r[$0] * k[$0 / 3] }
    }

    /// Turns the model about the plate's X or Y axis (Z turns use rotZ), keeping it on the plate.
    public mutating func rotate(axis: Int, degrees d: Float) {
        if axis == 2 { rotZ += d; return }
        let w = axis == 0 ? Self.rx(d) : Self.ry(d)
        orient = Self.mul(Self.transpose(Self.rz(rotZ)), Self.mul(w, Self.mul(Self.rz(rotZ), orient)))
    }

    /// Puts the face with this normal (in the file's own frame) down on the plate.
    public mutating func layFlat(localNormal n: SIMD3<Float>) {
        let q = Self.mul(Self.ry(90 * Float(quarterY)), Self.rx(90 * Float(quarterX)))
        let m = Self.mul(Self.rz(rotZ), Self.mul(orient, q))
        var v = SIMD3(m[0] * n.x + m[1] * n.y + m[2] * n.z, m[3] * n.x + m[4] * n.y + m[5] * n.z, m[6] * n.x + m[7] * n.y + m[8] * n.z)
        let l = (v * v).sum().squareRoot()
        guard l > 1e-6 else { return }
        v /= l
        let r = Self.rotationTaking(v, to: SIMD3(0, 0, -1))
        orient = Self.mul(Self.transpose(Self.rz(rotZ)), Self.mul(r, Self.mul(Self.rz(rotZ), orient)))
    }

    /// The smallest rotation taking unit vector a onto unit vector b (row-major 3 × 3).
    static func rotationTaking(_ a: SIMD3<Float>, to b: SIMD3<Float>) -> [Float] {
        let c = (a * b).sum()
        if c > 0.99999 { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        if c < -0.99999 {   // opposite: half a turn about any axis across a
            let ax: SIMD3<Float> = abs(a.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
            var k = SliceCheck.cross(a, ax); k /= (k * k).sum().squareRoot()
            return [2 * k.x * k.x - 1, 2 * k.x * k.y, 2 * k.x * k.z, 2 * k.y * k.x, 2 * k.y * k.y - 1, 2 * k.y * k.z, 2 * k.z * k.x, 2 * k.z * k.y, 2 * k.z * k.z - 1]
        }
        let v = SliceCheck.cross(a, b), f = 1 / (1 + c)
        // Rodrigues: I + [v]× + [v]×² / (1 + c)
        return [1 - f * (v.y * v.y + v.z * v.z), -v.z + f * v.x * v.y, v.y + f * v.x * v.z,
                v.z + f * v.x * v.y, 1 - f * (v.x * v.x + v.z * v.z), -v.x + f * v.y * v.z,
                -v.y + f * v.x * v.z, v.x + f * v.y * v.z, 1 - f * (v.x * v.x + v.y * v.y)]
    }

    /// Back to as loaded: upright as in the file, unscaled, in the middle of the plate.
    public mutating func resetPlacement() {
        quarterX = 0; quarterY = 0; rotZ = 0; scale = 1
        orient = [1, 0, 0, 0, 1, 0, 0, 0, 1]; stretch = SIMD3(1, 1, 1); x = bedSize / 2; y = bedSize / 2
    }

    public var isAsLoaded: Bool {
        quarterX == 0 && quarterY == 0 && rotZ == 0 && scale == 1 && orient == [1, 0, 0, 0, 1, 0, 0, 0, 1]
            && stretch == SIMD3(1, 1, 1) && x == bedSize / 2 && y == bedSize / 2
    }

    /// Turns it to the side down that needs the least support and sits best on the plate (any thread).
    /// Tries each axis and the normals of its biggest flat faces; keeps the turn about Z.
    public func autoOriented(supportAngle: Float = 50) -> SliceModel {
        // Candidate "down" directions in the file's frame.
        var areas: [SIMD3<Float>: Float] = [:]
        var i = 0
        while i + 8 < tris.count {
            let a = SIMD3(tris[i], tris[i + 1], tris[i + 2]), b = SIMD3(tris[i + 3], tris[i + 4], tris[i + 5]), c = SIMD3(tris[i + 6], tris[i + 7], tris[i + 8])
            let n = SliceCheck.cross(b - a, c - a), l = (n * n).sum().squareRoot()
            if l > 0 { areas[((n / l) * 20).rounded(.toNearestOrEven) / 20, default: 0] += l / 2 }
            i += 9
        }
        var cands: [SIMD3<Float>] = [SIMD3(0, 0, -1), SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0)]
        for (n, _) in areas.sorted(by: { $0.value > $1.value }).prefix(14) {
            let l = (n * n).sum().squareRoot()
            if l > 0.5 { cands.append(n / l) }
        }
        var best = self, bestScore = Float.infinity
        let base = SliceModel(name: name, source: source, tris: tris)
        for n in cands {
            var m = base
            m.layFlat(localNormal: n)
            m.scale = scale; m.stretch = stretch
            let r = SliceCheck.report(m.placedTriangles(), supportAngle: supportAngle)
            // Support needed counts most; then contact with the plate; then height (time, wobble).
            let score = r.overhangArea - 0.6 * min(r.baseArea, 2000) + 0.5 * r.size.z * min(r.size.x, r.size.y) / max(1, max(r.size.x, r.size.y))
            if score < bestScore - 1e-3 { bestScore = score; best = m }
        }
        var out = self
        out.orient = best.orient; out.quarterX = 0; out.quarterY = 0
        return out
    }

    /// The footprint of all the copies on the plate (min and max x, y in plate coordinates).
    public var footprint: (lo: SIMD2<Float>, hi: SIMD2<Float>) {
        let g = groupSize(size)
        return (SIMD2(x - g.x / 2, y - g.y / 2), SIMD2(x + g.x / 2, y + g.y / 2))
    }

    /// Where each copy's centre sits relative to (x, y): rows of about √n (the last one centred), front row last.
    public func copyOffsets(_ s: SIMD3<Float>) -> [SIMD2<Float>] {
        guard copies > 1 else { return [.zero] }
        let cols = Int(Double(copies).squareRoot().rounded(.up)), rows = (copies + cols - 1) / cols
        let cw = s.x + gap, ch = s.y + gap
        return (0..<copies).map { k in
            let r = k / cols, c = k % cols
            let inRow = r == rows - 1 ? copies - r * cols : cols
            return SIMD2((Float(c) - Float(inRow - 1) / 2) * cw, (Float(rows - 1) / 2 - Float(r)) * ch)
        }
    }

    /// The width and depth of all the copies together.
    public func groupSize(_ s: SIMD3<Float>) -> SIMD2<Float> {
        guard copies > 1 else { return SIMD2(s.x, s.y) }
        let cols = Int(Double(copies).squareRoot().rounded(.up)), rows = (copies + cols - 1) / cols
        return SIMD2(Float(cols) * s.x + Float(cols - 1) * gap, Float(rows) * s.y + Float(rows - 1) * gap)
    }

    /// Every copy's placed triangles, around (0, 0) and standing on z = 0: what the slicer gets.
    public func plateTriangles() -> [Float] {
        let one = placedTriangles()
        guard copies > 1 else { return one }
        var lo = SIMD2<Float>(repeating: 1e30), hi = SIMD2<Float>(repeating: -1e30)
        var i = 0
        while i < one.count { lo = pointwiseMin(lo, SIMD2(one[i], one[i + 1])); hi = pointwiseMax(hi, SIMD2(one[i], one[i + 1])); i += 3 }
        var out: [Float] = []
        out.reserveCapacity(one.count * copies)
        for o in copyOffsets(SIMD3(hi.x - lo.x, hi.y - lo.y, 0)) {
            i = 0
            while i < one.count { out += [one[i] + o.x, one[i + 1] + o.y, one[i + 2]]; i += 3 }
        }
        return out
    }

    /// The placed triangles: transformed, centred on (0, 0) and standing on z = 0.
    public func placedTriangles() -> [Float] {
        let m = matrix
        var out = [Float](repeating: 0, count: tris.count)
        var lo = SIMD3<Float>(repeating: 1e30), hi = SIMD3<Float>(repeating: -1e30)
        var i = 0
        while i < tris.count {
            let x = tris[i], y = tris[i + 1], z = tris[i + 2]
            let p = SIMD3(m[0] * x + m[1] * y + m[2] * z, m[3] * x + m[4] * y + m[5] * z, m[6] * x + m[7] * y + m[8] * z)
            out[i] = p.x; out[i + 1] = p.y; out[i + 2] = p.z
            lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
            i += 3
        }
        let off = SIMD3(-(lo.x + hi.x) / 2, -(lo.y + hi.y) / 2, -lo.z)
        i = 0
        while i < out.count { out[i] += off.x; out[i + 1] += off.y; out[i + 2] += off.z; i += 3 }
        return out
    }

    /// The placed size, mm.
    public var size: SIMD3<Float> {
        let m = matrix
        var lo = SIMD3<Float>(repeating: 1e30), hi = SIMD3<Float>(repeating: -1e30)
        var i = 0
        while i < tris.count {
            let x = tris[i], y = tris[i + 1], z = tris[i + 2]
            let p = SIMD3(m[0] * x + m[1] * y + m[2] * z, m[3] * x + m[4] * y + m[5] * z, m[6] * x + m[7] * y + m[8] * z)
            lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
            i += 3
        }
        return tris.isEmpty ? .zero : hi - lo
    }

    /// On the plate (with a little tolerance) and not too tall.
    public var fits: Bool {
        let f = footprint, s = size
        return f.lo.x >= -0.01 && f.lo.y >= -0.01 && f.hi.x <= bedSize + 0.01 && f.hi.y <= bedSize + 0.01 && s.z <= bedSize
    }

    /// Moves it back onto the plate if it hangs off an edge (when it's small enough to fit).
    public mutating func keepOnPlate() {
        let s = groupSize(size)
        x = s.x >= bedSize ? bedSize / 2 : min(bedSize - s.x / 2, max(s.x / 2, x))
        y = s.y >= bedSize ? bedSize / 2 : min(bedSize - s.y / 2, max(s.y / 2, y))
    }

    /// The most copies that fit on the plate at this size and gap.
    public var maxCopiesThatFit: Int {
        let s = size
        guard s.x > 0, s.y > 0 else { return 1 }
        var m = self
        var best = 1
        for n in 2...Self.maxCopies {
            m.copies = n
            let g = m.groupSize(s)
            if g.x <= bedSize && g.y <= bedSize { best = n }
        }
        return best
    }

    public var signature: String {
        "\(source)|\(triangleCount)|\(quarterX)|\(quarterY)|\(String(format: "%.2f", rotZ))|\(String(format: "%.4f", scale))|"
            + orient.map { String(format: "%.4f", $0) }.joined(separator: ",") + "|\(stretch.x),\(stretch.y),\(stretch.z)|\(String(format: "%.2f,%.2f", x, y))"
            + (copies > 1 ? "|x\(copies)|\(gap)" : "")
    }

    /// The placement as a plist dictionary (to remember it), and back.
    public var placement: [String: Any] {
        ["qx": quarterX, "qy": quarterY, "rz": Double(rotZ), "scale": Double(scale), "orient": orient.map(Double.init),
         "stretch": [Double(stretch.x), Double(stretch.y), Double(stretch.z)], "x": Double(x), "y": Double(y),
         "copies": copies, "gap": Double(gap)]
    }

    public mutating func restore(_ d: [String: Any]) {
        func f(_ v: Any?) -> Float? { (v as? NSNumber)?.floatValue ?? (v as? Double).map(Float.init) }
        quarterX = (d["qx"] as? NSNumber)?.intValue ?? (d["qx"] as? Int) ?? 0
        quarterY = (d["qy"] as? NSNumber)?.intValue ?? (d["qy"] as? Int) ?? 0
        rotZ = f(d["rz"]) ?? 0
        scale = f(d["scale"]) ?? 1
        if let o = d["orient"] as? [Any], o.count == 9 { orient = o.map { f($0) ?? 0 } }
        if let st = d["stretch"] as? [Any], st.count == 3 { stretch = SIMD3(f(st[0]) ?? 1, f(st[1]) ?? 1, f(st[2]) ?? 1) }
        x = f(d["x"]) ?? bedSize / 2
        y = f(d["y"]) ?? bedSize / 2
        copies = (d["copies"] as? NSNumber)?.intValue ?? (d["copies"] as? Int) ?? 1
        gap = f(d["gap"]) ?? 6
    }
}

// MARK: - Results

/// The printer's own naming and fans (COSMOS / Klipper differs from Elegoo's stock firmware).
public struct SlicePrinter: Sendable {
    public var cosmos: Bool
    public var auxFan: String?, chamberFan: String?, caseLed: String?
    public init(cosmos: Bool, auxFan: String? = nil, chamberFan: String? = nil, caseLed: String? = nil) {
        self.cosmos = cosmos; self.auxFan = auxFan; self.chamberFan = chamberFan; self.caseLed = caseLed
    }
}

public struct SliceResult: Sendable {
    public let file: URL
    /// The file name on the printer, e.g. "ECC_0.6_Benchy_PLA_0.24_1h12m.gcode".
    public let name: String
    public let signature: String
    public let layers: Int
    public let seconds: Double, filamentMM: Double, grams: Double, sliceTime: Double
}

public struct SliceProgress: Sendable {
    public var fraction: Double
    public var phase: String
    public init(fraction: Double, phase: String) { self.fraction = fraction; self.phase = phase }
}

/// A cancel switch the engine checks at each progress report.
public final class SliceCancel: @unchecked Sendable {
    let flag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    public init() { flag.pointee = 0 }
    deinit { flag.deallocate() }
    public func cancel() { flag.pointee = 1 }
    public var isCancelled: Bool { flag.pointee != 0 }
}

// MARK: - Slicer

public enum Slicer {
    public static let engineVersion = "CuraEngine 15.04.6"

    /// Encodes RGBA pixels as PNG (the app sets this; without it the G-code has no thumbnail).
    nonisolated(unsafe) public static var pngEncoder: (@Sendable (_ rgba: [UInt8], _ size: Int) -> Data?)?

    public static var workDirectory: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("slicer")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Changes whenever the model, its placement, a setting or a slot changes: a result made from another is stale.
    public static func signature(_ model: SliceModel?) -> String {
        let s = SliceSettings.current
        let parts = s.keys.sorted().map { k -> String in
            switch s[k]! { case .number(let d): "\(k)=\(d)"; case .text(let t): "\(k)=\(t)" }
        }
        return "\(model?.signature ?? "")#\(parts.joined(separator: ","))#\(FilamentSlots.signature)"
    }

    static func um(_ mm: Double) -> Int { Int((mm * 1000).rounded()) }

    /// The CuraEngine config (microns, mm/s) for the settings, with the Centauri's start / end G-code.
    public static func configText(_ s: [String: SliceValue], model: SliceModel, printer pr: SlicePrinter, activeSlot: Int) -> String {
        func V(_ k: String) -> Double { s[k]?.double ?? 0 }
        func r(_ d: Double) -> Int { Int(d.rounded()) }
        let material = s["material"]?.string ?? "PLA"
        let nozzle = Int(V("nozzleTemp")), bed = Int(V("bedTemp"))
        let lw = V("lineWidth")
        let vase = V("vase") > 0
        var c = ""
        func set(_ k: String, _ v: Int) { c += "\(k) = \(v)\n" }

        let nz = V("nozzle") > 0 ? V("nozzle") : 0.6, k = nz / 0.6
        set("nozzleSize", um(nz))
        set("filamentDiameter", um(V("filamentDiameter")))
        set("filamentFlow", r(V("flow")))
        set("layerThickness", um(V("layerHeight")))
        set("initialLayerThickness", um(V("firstLayerHeight")))
        set("extrusionWidth", um(lw))
        set("layer0extrusionWidth", um(lw * V("firstLayerWidth") / 100))
        set("insetCount", vase ? 1 : r(V("walls")))
        let infill = r(V("infill"))
        var down = r(V("bottomLayers")), up = r(V("topLayers")), sparse: Int
        if infill <= 0 { sparse = -1 } else if infill >= 100 { sparse = -1; down = 10000; up = 10000 } else { sparse = Int((100.0 * Double(um(lw)) / Double(infill)).rounded()) }
        if vase { sparse = -1; up = 0 }
        set("downSkinCount", down)
        set("upSkinCount", up)
        set("sparseInfillLineDistance", sparse)
        set("infillOverlap", r(V("infillOverlap")))
        set("perimeterBeforeInfill", V("wallsFirst") > 0 ? 1 : 0)
        set("infillPattern", r(V("infillPattern")))
        set("spiralizeMode", vase ? 1 : 0)

        let adhesion = Int(V("adhesion"))
        set("skirtDistance", adhesion == 2 ? 0 : um(V("skirtDistance")))
        set("skirtLineCount", adhesion == 0 ? 0 : adhesion == 2 ? r(V("brimLines")) : adhesion == 3 ? 1 : r(V("skirtLines")))
        set("skirtMinLength", adhesion == 1 ? um(V("skirtMinLength")) : 0)
        if adhesion == 3 {   // raft: Cura 15.04's defaults, sized for the 0.6 mm nozzle and scaled by k for others
            set("raftMargin", um(V("raftMargin"))); set("raftLineSpacing", r(3000 * k))
            set("raftBaseThickness", r(360 * k)); set("raftBaseLinewidth", r(1200 * k)); set("raftBaseSpeed", 20)
            set("raftInterfaceThickness", r(270 * k)); set("raftInterfaceLinewidth", r(600 * k)); set("raftInterfaceLineSpacing", r(1200 * k))
            set("raftAirGap", 0); set("raftAirGapLayer0", um(V("raftGap")))
            set("raftSurfaceLayers", r(V("raftLayers"))); set("raftSurfaceThickness", um(V("layerHeight"))); set("raftSurfaceLinewidth", um(lw))
            set("raftSurfaceLineSpacing", um(lw)); set("raftSurfaceSpeed", 30); set("raftFanSpeed", 0)
        }

        let smart = V("smartSupports") > 0
        let support = smart ? 0 : Int(V("support"))
        set("supportAngle", support != 0 ? r(V("supportAngle")) : -1)
        set("supportEverywhere", support == 2 ? 1 : 0)
        set("supportType", r(V("supportPattern")))
        set("supportLineDistance", Int((100.0 * Double(um(lw)) / max(1, V("supportDensity"))).rounded()))
        set("supportXYDistance", um(V("supportXY")))
        set("supportZDistance", um(V("supportGap")))

        // Speeds follow the layer height: capped (and maybe raised) to the hotend's flow (SpeedPlan).
        let sp = SpeedPlan.effective(s)
        set("printSpeed", r(sp["printSpeed"]!))
        set("inset0Speed", r(sp["outerWallSpeed"]!))
        set("insetXSpeed", r(sp["innerWallSpeed"]!))
        set("infillSpeed", r(sp["infillSpeed"]!))
        set("skinSpeed", r(sp["skinSpeed"]!))
        set("initialLayerSpeed", r(sp["firstLayerSpeed"]!))
        set("initialSpeedupLayers", r(V("slowLayers")))
        set("moveSpeed", r(V("travelSpeed")))

        set("fanSpeedMin", r(V("fan")))
        set("fanSpeedMax", r(max(V("fan"), V("fanMax"))))
        set("fanFullOnLayerNr", r(V("fanFullLayer")))
        set("minimalLayerTime", r(V("minLayerTime")))
        set("minimalFeedrate", r(V("minSpeed")))
        set("coolHeadLift", V("liftHead") > 0 ? 1 : 0)

        let retract = V("retract") > 0
        set("retractionAmount", retract ? um(V("retractDistance")) : 0)
        set("retractionSpeed", r(V("retractSpeed")))
        set("retractionMinimalDistance", um(V("retractMinTravel")))
        set("minimalExtrusionBeforeRetraction", um(V("retractMinExtrude")))
        set("retractionAmountPrime", retract ? um(V("retractPrime")) : 0)
        set("retractionZHop", retract ? um(V("zHop")) : 0)

        set("enableCombing", r(V("combing")))
        // Overlapping solids (Design exports, smart supports) need their outlines joined.
        set("fixHorrible", r(V("repair")) | (model.source.hasSuffix(" (design).stl") || smart ? 1 : 0))
        set("posx", um(Double(model.x)))   // CuraEngine centres the model's footprint here
        set("posy", um(Double(model.y)))
        set("autoCenter", 1)
        set("objectSink", um(V("sink")))
        set("acceleration", r(V("acceleration") * 1000))   // time estimate only; the start G-code sends M204
        set("gcodeFlavor", 0)

        // Start: ElegooSlicer's CC_START_GCODE for the Centauri Carbon (heat, home, nozzle wipe, prime line), ending in
        // M82 because CuraEngine writes absolute E values. Tagged ;TYPE:Custom so viewers don't count it as the part.
        let cosmos = pr.cosmos
        func fan(_ idx: Int, _ pct: Double, _ note: String) -> String {
            let name = idx == 3 ? pr.chamberFan : pr.auxFan
            if !cosmos { return "M106 P\(idx) S\(Int((pct * 2.55).rounded())) ;\(note)\n" }
            return name.map { "SET_FAN_SPEED FAN=\($0) SPEED=\(String(format: "%.2f", pct / 100)) ;\(note)\n" } ?? ""
        }
        var start = ";TYPE:Custom\n;===== PrintDeck start (Centauri Carbon) =====\n;printer_model:Elegoo Centauri Carbon\n;initial_filament:\(material)\n"
        start += "M400\nM220 S100\nM221 S100\nM104 S140\n"
        // A bare G28 with no comment: COSMOS's [homing_override] reads G28's raw text, comment included.
        start += "M140 S\(bed)\nG90\nM83\nG28\n\(cosmos ? "" : "M729 ;clean nozzle\n")"
        if cosmos, let led = pr.caseLed { start += "SET_LED LED=\(led) WHITE=1\n" }
        if bed > 0 { start += "M190 S\(bed)\n" }
        // COSMOS's RESUME reheats to _global_var.target_extruder, which its START_PRINT sets and this doesn't call.
        if cosmos { start += "M109 S\(nozzle)\nSET_GCODE_VARIABLE MACRO=_global_var VARIABLE=target_extruder VALUE=\(nozzle)\n" }
        else { start += "M109 S\(nozzle)\nM6211 A1 L200 T\(activeSlot) Q\(nozzle) R\(nozzle) S\(nozzle)\nT\(activeSlot)\n" }
        let chamber = V("chamberFanPct")
        if chamber < 0 && material == "PLA" { start += bed > 50 ? fan(3, 100, "chamber fan, keeps PLA from jamming") : bed > 45 ? fan(3, 180 / 2.55, "chamber fan") : "" }
        else if chamber > 0 { start += fan(3, chamber, "chamber fan") }
        if V("auxFan") > 0 { start += fan(2, V("auxFan"), "aux fan") }
        start += "M204 S\(r(V("acceleration")))\n"
        start += "G1 X128 Y-1.2 F20000\nG1 Z0.3 F900\nG90\nM83\nG92 E0\nG1 F4800\n"
            + "G1 X0 E10.156 ;prime line\nG1 Y98.8 E7.934\nG1 X0.9 Y100 E0.1\nG1 Y-0.3 E7.934\nG1 X78 E6.284\n"
            + "\(cosmos ? "G1 Z0.6 F1200" : "G3 I-1 J0 Z0.6 F1200.0")\nG1 F20000\nG92 E0\nG21\nM82 ;CuraEngine writes absolute E\nG92 E0"
        let end = ";TYPE:Custom\n;===== PrintDeck end (Centauri Carbon) =====\nM400\nM140 S0\nM106 S255\nM83\nG92 E0\nG1 E-0.8 F1800\n"
            + "G91\nG1 Z0.5 F3000\nG90\nG1 Z100 F20000\nM204 S5000\n\(cosmos ? "" : "M749\n")M400\nG1 X202 F20000\nM400\nG1 Y250 F20000\nG1 Y264.5 F1200\nM400\n"
            + "G92 E0\nM104 S0\nM140 S0\nM106 S0\n\(fan(2, 0, "aux fan off"))\(fan(3, 0, "chamber fan off"))M84"
        c += "startCode = \"\"\"\n\(start)\n\"\"\"\nendCode = \"\"\"\n\(end)\n\"\"\"\n"
        return c
    }

    static func timeTag(_ secs: Double) -> String {
        let s = Int(secs.rounded())
        return s >= 3600 ? "\(s / 3600)h\((s % 3600) / 60)m" : "\(s / 60)m\(s % 60)s"
    }

    static func safeName(_ n: String) -> String {
        var o = ""
        for ch in n where o.count < 60 { o.append("/\\:\"%".contains(ch) || ch.asciiValue.map { $0 < 32 } == true ? "-" : ch) }
        let t = o.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Model" : t
    }

    private final class Box: @unchecked Sendable {
        var log = ""
        var printSecs = 0.0, filament = 0.0
        var last = -1.0
        let progress: @Sendable (SliceProgress) -> Void
        init(_ p: @escaping @Sendable (SliceProgress) -> Void) { progress = p }
    }

    /// Slices a model with these settings (any thread; one at a time). Throws a DesignError with a readable message.
    private static let sliceLock = NSLock()

    public static func slice(_ model: SliceModel, settings s: [String: SliceValue], printer: SlicePrinter,
                             cancel: SliceCancel, progress: @escaping @Sendable (SliceProgress) -> Void) throws -> SliceResult {
        guard model.fits else { throw DesignError("The model doesn't fit on the bed.") }
        // CuraEngine and the work folder are shared: one slice at a time.
        sliceLock.lock()
        defer { sliceLock.unlock() }
        let t0 = Date()
        let dir = workDirectory
        let stl = dir.appendingPathComponent("input.stl"), cfg = dir.appendingPathComponent("job.cfg"), raw = dir.appendingPathComponent("raw.gcode")
        let signature = Self.signature(model)
        progress(SliceProgress(fraction: 0, phase: "Preparing"))
        do {
            var tris = model.plateTriangles()
            if (s["smartSupports"]?.double ?? 0) > 0 {
                progress(SliceProgress(fraction: 0, phase: "Building smart supports"))
                let lh = Float(s["layerHeight"]?.double ?? 0.2)
                let sup = SmartSupports.build(tris, angle: s["supportAngle"]?.double ?? 50,
                                              gap: max(lh * 1.5, Float(s["supportGap"]?.double ?? 0.2) + lh),
                                              spacing: Float(s["smartSpacing"]?.double ?? 4), tipDiameter: Float(s["smartTip"]?.double ?? 1))
                tris += sup.tris
            }
            try ModelFile.writeSTL(tris, to: stl)
            try configText(s, model: model, printer: printer, activeSlot: FilamentSlots.activeSlot).write(to: cfg, atomically: true, encoding: .utf8)
        } catch { throw DesignError("Couldn't write the slicer's input files.") }
        try? FileManager.default.removeItem(at: raw)

        let box = Box(progress)
        let user = Unmanaged.passRetained(box)
        defer { user.release() }
        let rc = PDCuraSlice(cfg.path, stl.path, raw.path, { u, line in
            guard let u, let line else { return }
            let b = Unmanaged<Box>.fromOpaque(u).takeUnretainedValue()
            let s = String(cString: line)
            if s.hasPrefix("Print time: ") { b.printSecs = Double(s.dropFirst(12).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
            else if s.hasPrefix("Filament: ") { b.filament = Double(s.dropFirst(10).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
            else { b.log += s; if b.log.count > 2000 { b.log = String(b.log.suffix(2000)) } }
        }, { u, type, v, n in
            guard let u, let type, n > 0 else { return }
            let b = Unmanaged<Box>.fromOpaque(u).takeUnretainedValue()
            // Phases and the share of the time they take (measured on the iPad).
            let names = ["optimized", "process", "inset", "skin", "export"]
            let from = [0.00, 0.03, 0.08, 0.30, 0.65], to = [0.03, 0.08, 0.30, 0.65, 0.98]
            let titles = ["Loading", "Slicing", "Walls", "Skins & infill", "Writing G-code"]
            guard let i = names.firstIndex(of: String(cString: type)) else { return }
            let p = from[i] + (to[i] - from[i]) * Double(v) / Double(n)
            if p - b.last >= 0.005 || v == n {
                b.last = p
                b.progress(SliceProgress(fraction: p, phase: i >= 2 ? "\(titles[i]) \(v)/\(n)" : titles[i]))
            }
        }, user.toOpaque(), cancel.flag)
        if rc == 2 || cancel.isCancelled { throw CancellationError() }
        guard rc == 0, FileManager.default.fileExists(atPath: raw.path) else {
            let last = box.log.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").last ?? ""
            throw DesignError("Slicing failed" + (last.isEmpty ? "." : ": " + last))
        }

        progress(SliceProgress(fraction: 0.99, phase: "Finishing"))
        let material = s["material"]?.string ?? "PLA"
        var density = s["filamentDensity"]?.double ?? 0
        if density <= 0 { density = ["PETG": 1.27, "ABS": 1.04, "ASA": 1.07, "PC": 1.20, "PA": 1.14, "TPU": 1.21][material] ?? 1.24 }
        let rad = (s["filamentDiameter"]?.double ?? 1.75) / 2
        let grams = box.filament * .pi * rad * rad / 1000 * density
        let name = "ECC_\(fmt(s["nozzle"]?.double ?? 0.6))_\(safeName(model.name))_\(material)_\(String(format: "%.2f", s["layerHeight"]?.double ?? 0))_\(timeTag(box.printSecs)).gcode"
        let final = dir.appendingPathComponent(name)
        for old in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where old.pathExtension == "gcode" && old.lastPathComponent != raw.lastPathComponent {   // by name: iOS lists /private/var for /var
            try? FileManager.default.removeItem(at: old)
        }
        let layers = try wrap(raw, into: final, model: model, settings: s, seconds: box.printSecs, filament: box.filament, grams: grams)
        try? FileManager.default.removeItem(at: raw)
        return SliceResult(file: final, name: name, signature: signature, layers: layers, seconds: box.printSecs,
                           filamentMM: box.filament, grams: grams, sliceTime: Date().timeIntervalSince(t0))
    }

    static func fmt(_ d: Double) -> String { String(format: "%g", d) }

    /// ElegooSlicer-style metadata around CuraEngine's G-code. The Centauri's firmware only reads layers / time /
    /// weight when the "; generated by" line mentions ElegooSlicer, hence the "compatible" wording.
    static func wrap(_ raw: URL, into final: URL, model: SliceModel, settings s: [String: SliceValue], seconds secs: Double,
                     filament mm: Double, grams g: Double) throws -> Int {
        var layers = 0, maxZ = 0.0
        guard let data = try? Data(contentsOf: raw, options: .alwaysMapped) else { throw DesignError("The slicer's output is missing.") }
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var i = 0
            let n = p.count
            while i < n {
                var j = i
                while j < n && p[j] != 10 { j += 1 }
                if j - i >= 13, p[i] == 59, p[i + 1] == 76, String(decoding: p[i..<(i + 13)], as: UTF8.self) == ";LAYER_CHANGE" { layers += 1 }
                else if j - i > 3, p[i] == 59, p[i + 1] == 90, p[i + 2] == 58 { maxZ = max(maxZ, Double(String(decoding: p[(i + 3)..<j], as: UTF8.self).trimmingCharacters(in: .whitespaces)) ?? 0) }
                i = j + 1
            }
        }
        guard layers > 0 else { throw DesignError("Nothing to print: the model produced no layers.") }
        let material = s["material"]?.string ?? "PLA"
        var fr = (s["filamentDiameter"]?.double ?? 1.75) / 2
        if fr <= 0 { fr = 0.875 }
        let S = Int(secs.rounded())
        let hms = S >= 3600 ? "\(S / 3600)h \((S % 3600) / 60)m \(S % 60)s" : "\(S / 60)m \(S % 60)s"
        var out = Data()
        out.append(Data(("; HEADER_BLOCK_START\n; generated by PrintDeck \(engineVersion) (ElegooSlicer compatible)\n"
            + "; total layer number: \(layers)\n; filament_density: \(String(format: "%.2f", g > 0 && mm > 0 ? g / (mm * .pi * fr * fr / 1000) : 1.24))\n"
            + "; filament_diameter: \(fmt(2 * fr))\n; max_z_height: \(String(format: "%.2f", maxZ))\n; HEADER_BLOCK_END\n\n").utf8))
        let color = s["filamentColor"]?.string ?? "#3C8CE6"
        if let png = thumbnail(model, size: 144, hex: color).flatMap({ pngEncoder?($0, 144) }) {
            var t = "; THUMBNAIL_BLOCK_START\n\n;\n"
            let b64 = png.base64EncodedString()
            t += "; thumbnail begin 144x144 \(b64.count)\n"
            var idx = b64.startIndex
            while idx < b64.endIndex {
                let e = b64.index(idx, offsetBy: 78, limitedBy: b64.endIndex) ?? b64.endIndex
                t += "; \(b64[idx..<e])\n"
                idx = e
            }
            t += "; thumbnail end\n; THUMBNAIL_BLOCK_END\n\n"
            out.append(Data(t.utf8))
        }
        out.append(Data("; EXECUTABLE_BLOCK_START\n".utf8))
        out.append(data)
        let slots = FilamentSlots.slots
        let ids = slots.map { "\"\(($0["title"] as? String ?? "").replacingOccurrences(of: "\"", with: "'"))\"" }
        let slotConfig = "; filament_slots_colour = \(slots.map { $0["color"] as? String ?? "#808080" }.joined(separator: ";"))\n"
            + "; filament_slots_settings_id = \(ids.joined(separator: ";"))\n"
            + "; filament_slots_type = \(slots.map { $0["type"] as? String ?? "PLA" }.joined(separator: ";"))\n"
            + "; filament_slots_nozzle_temperature = \(slots.map { String(($0["nozzleTemp"] as? Int) ?? 220) }.joined(separator: ","))\n"
            + "; initial_extruder = \(FilamentSlots.activeSlot)\n; flush_volumes_matrix = \(FilamentSlots.flushMatrix.map(fmt).joined(separator: ","))\n"
            + "; flush_multiplier = \(fmt(FilamentSlots.flushMultiplier))\n; filament_map = \(slots.map { _ in "1" }.joined(separator: ","))\n"
        let cm3 = mm * .pi * fr * fr / 1000
        let name = s["filamentName"]?.string ?? ""
        let foot = "\n; EXECUTABLE_BLOCK_END\n\n; filament used [mm] = \(String(format: "%.2f", mm))\n; filament used [cm3] = \(String(format: "%.2f", cm3))\n"
            + "; filament used [g] = \(String(format: "%.2f", g))\n; total filament used [g] = \(String(format: "%.2f", g))\n; total layers count = \(layers)\n"
            + "; estimated printing time (normal mode) = \(hms)\n\n"
            + "; CONFIG_BLOCK_START\n; layer_height = \(String(format: "%.2f", s["layerHeight"]?.double ?? 0))\n; nozzle_diameter = \(fmt(s["nozzle"]?.double ?? 0.6))\n"
            + "; filament_diameter = \(fmt(2 * fr))\n; printer_model = Elegoo Centauri Carbon\n; filament_type = \(material)\n"
            + "; filament_colour = \(color)\n; filament_settings_id = \"\(name.isEmpty ? material : name)\"\n"
            + "; print_settings_id = \"\(SliceProfiles.selectedTitle("process") ?? "PrintDeck")\"\n"
            + "; sparse_infill_density = \(String(format: "%.0f", s["infill"]?.double ?? 0))%\n; wall_loops = \(String(format: "%.0f", s["walls"]?.double ?? 0))\n"
            + "; nozzle_temperature = \(String(format: "%.0f", s["nozzleTemp"]?.double ?? 0))\n; hot_plate_temp = \(String(format: "%.0f", s["bedTemp"]?.double ?? 0))\n"
            + slotConfig + "; CONFIG_BLOCK_END\n"
        out.append(Data(foot.utf8))
        do { try out.write(to: final, options: .atomic) } catch { throw DesignError("Couldn't write the G-code.") }
        return layers
    }

    /// A shaded picture of the placed model (RGBA, size × size), orthographic from the front right and above, like
    /// the slicers' plate thumbnails; drawn at 2× and averaged down for smooth edges. Background transparent.
    public static func thumbnail(_ model: SliceModel, size: Int, hex: String) -> [UInt8]? {
        let t = model.copies > 1 && model.triangleCount * model.copies <= 400_000 ? model.plateTriangles() : model.placedTriangles()
        let n = t.count / 9
        guard n > 0, size >= 8 else { return nil }
        let rgb = FilamentSlots.rgb(hex)
        var cr = Float((rgb >> 16) & 255) / 255, cg = Float((rgb >> 8) & 255) / 255, cb = Float(rgb & 255) / 255
        let lum = 0.3 * cr + 0.59 * cg + 0.11 * cb
        if lum < 0.3 { let k = 0.3 - lum; cr += k; cg += k; cb += k }   // dark filament: still show the shape
        let az: Float = 35 * .pi / 180, el: Float = 30 * .pi / 180
        let ca = cos(az), sa = sin(az), ce = cos(el), se = sin(el)
        var v = [Float](repeating: 0, count: t.count)
        var lo: (Float, Float) = (.infinity, .infinity), hi: (Float, Float) = (-.infinity, -.infinity)
        var i = 0
        while i < t.count {
            let x1 = t[i] * ca + t[i + 1] * sa, y1 = -t[i] * sa + t[i + 1] * ca
            v[i] = x1; v[i + 1] = t[i + 2] * ce + y1 * se; v[i + 2] = -y1 * ce + t[i + 2] * se
            lo = (min(lo.0, v[i]), min(lo.1, v[i + 1])); hi = (max(hi.0, v[i]), max(hi.1, v[i + 1]))
            i += 3
        }
        let W = size * 2
        let span = max(hi.0 - lo.0, hi.1 - lo.1)
        guard span > 0 else { return nil }
        let sc = Float(W) * 0.86 / span, ox = Float(W) / 2 - (lo.0 + hi.0) / 2 * sc, oy = Float(W) / 2 + (lo.1 + hi.1) / 2 * sc
        var zb = [Float](repeating: -.infinity, count: W * W)
        var px = [UInt8](repeating: 0, count: W * W * 4)
        let L: (Float, Float, Float) = (-0.35, 0.55, 0.76)
        for f in 0..<n {
            let a = f * 9
            let ux = v[a + 3] - v[a], uy = v[a + 4] - v[a + 1], uz = v[a + 5] - v[a + 2]
            let wx = v[a + 6] - v[a], wy = v[a + 7] - v[a + 1], wz = v[a + 8] - v[a + 2]
            var nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx
            let nl = (nx * nx + ny * ny + nz * nz).squareRoot()
            guard nl > 0 else { continue }
            if nz < 0 { nx = -nx; ny = -ny; nz = -nz }
            let d = (nx * L.0 + ny * L.1 + nz * L.2) / nl
            let shade = 0.38 + 0.62 * max(0, d)
            let sx = [ox + v[a] * sc, ox + v[a + 3] * sc, ox + v[a + 6] * sc]
            let sy = [oy - v[a + 1] * sc, oy - v[a + 4] * sc, oy - v[a + 7] * sc]
            let sz = [v[a + 2], v[a + 5], v[a + 8]]
            let area = (sx[1] - sx[0]) * (sy[2] - sy[0]) - (sx[2] - sx[0]) * (sy[1] - sy[0])
            guard abs(area) >= 1e-6 else { continue }
            let x0 = max(0, Int(sx.min()!.rounded(.down))), x1 = min(W - 1, Int(sx.max()!.rounded(.up)))
            let y0 = max(0, Int(sy.min()!.rounded(.down))), y1 = min(W - 1, Int(sy.max()!.rounded(.up)))
            guard x0 <= x1, y0 <= y1 else { continue }
            let R = UInt8(min(255, cr * shade * 255)), G = UInt8(min(255, cg * shade * 255)), B = UInt8(min(255, cb * shade * 255))
            for y in y0...y1 {
                for x in x0...x1 {
                    let qx = Float(x) + 0.5, qy = Float(y) + 0.5
                    let w0 = ((sx[1] - qx) * (sy[2] - qy) - (sx[2] - qx) * (sy[1] - qy)) / area
                    let w1 = ((sx[2] - qx) * (sy[0] - qy) - (sx[0] - qx) * (sy[2] - qy)) / area
                    let w2 = 1 - w0 - w1
                    if w0 < 0 || w1 < 0 || w2 < 0 { continue }
                    let z = w0 * sz[0] + w1 * sz[1] + w2 * sz[2]
                    let k = y * W + x
                    if z <= zb[k] { continue }
                    zb[k] = z
                    px[k * 4] = R; px[k * 4 + 1] = G; px[k * 4 + 2] = B; px[k * 4 + 3] = 255
                }
            }
        }
        // 2 × 2 average down to size × size (premultiplied by coverage)
        var outPx = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                var acc = [Int](repeating: 0, count: 4)
                for dy in 0..<2 { for dx in 0..<2 { let k = ((y * 2 + dy) * W + x * 2 + dx) * 4; for c in 0..<4 { acc[c] += Int(px[k + c]) } } }
                let o = (y * size + x) * 4
                for c in 0..<4 { outPx[o + c] = UInt8(acc[c] / 4) }
            }
        }
        return outPx
    }
}
