import Foundation
import PDGeometry

// The Design page's document, ported from the iPad app (legacy/Sources/Design/PDDesign.m) and saved in the same
// `.pddesign` format, so designs move between the two apps.
//
// Every shape is a unit mesh (filling [-0.5, 0.5]³) and a matrix that stretches, turns and places it in mm, with
// z up and the plate at z = 0. A shape is solid or a hole. Holes cut only inside a group: grouping makes one shape
// whose mesh is the union of its solids minus the union of its holes (PDCSG), and keeps the members (in the
// group's unit frame) so it can be ungrouped. Copies share their meshes.

// MARK: - Matrices

/// A 4 × 4 matrix, column-major like GLKit's (m[12], m[13], m[14] are the translation).
public struct Mat4: Equatable, Sendable {
    public var m: [Float]

    public init(_ m: [Float]) { self.m = m.count == 16 ? m : Mat4.identity.m }
    public static let identity = Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    public static func translation(_ x: Float, _ y: Float, _ z: Float) -> Mat4 {
        Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1])
    }
    public static func scale(_ x: Float, _ y: Float, _ z: Float) -> Mat4 {
        Mat4([x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1])
    }
    /// A turn of `radians` about the unit axis (x, y, z).
    public static func rotation(_ radians: Float, _ x: Float, _ y: Float, _ z: Float) -> Mat4 {
        let l = (x * x + y * y + z * z).squareRoot()
        guard l > 0 else { return .identity }
        let (x, y, z) = (x / l, y / l, z / l)
        let c = cos(radians), s = sin(radians), k = 1 - c
        return Mat4([c + x * x * k, y * x * k + z * s, z * x * k - y * s, 0,
                     x * y * k - z * s, c + y * y * k, z * y * k + x * s, 0,
                     x * z * k + y * s, y * z * k - x * s, c + z * z * k, 0,
                     0, 0, 0, 1])
    }

    public static func * (a: Mat4, b: Mat4) -> Mat4 {
        var r = [Float](repeating: 0, count: 16)
        for c in 0..<4 {
            for row in 0..<4 {
                var v: Float = 0
                for k in 0..<4 { v += a.m[k * 4 + row] * b.m[c * 4 + k] }
                r[c * 4 + row] = v
            }
        }
        return Mat4(r)
    }

    public func apply(_ p: Vec3) -> Vec3 {
        Vec3(m[0] * p.x + m[4] * p.y + m[8] * p.z + m[12],
             m[1] * p.x + m[5] * p.y + m[9] * p.z + m[13],
             m[2] * p.x + m[6] * p.y + m[10] * p.z + m[14])
    }

    public func column(_ i: Int) -> Vec3 { Vec3(m[i * 4], m[i * 4 + 1], m[i * 4 + 2]) }
    public mutating func setColumn(_ i: Int, _ v: Vec3) { m[i * 4] = v.x; m[i * 4 + 1] = v.y; m[i * 4 + 2] = v.z }
    public var translation: Vec3 {
        get { Vec3(m[12], m[13], m[14]) }
        set { m[12] = newValue.x; m[13] = newValue.y; m[14] = newValue.z }
    }

    /// Determinant of the upper 3 × 3: negative when the matrix mirrors.
    public var determinant3: Float {
        m[0] * (m[5] * m[10] - m[9] * m[6]) - m[4] * (m[1] * m[10] - m[9] * m[2]) + m[8] * (m[1] * m[6] - m[5] * m[2])
    }

    public var inverse: Mat4? {
        let a = m
        var inv = [Float](repeating: 0, count: 16)
        inv[0] = a[5] * a[10] * a[15] - a[5] * a[11] * a[14] - a[9] * a[6] * a[15] + a[9] * a[7] * a[14] + a[13] * a[6] * a[11] - a[13] * a[7] * a[10]
        inv[4] = -a[4] * a[10] * a[15] + a[4] * a[11] * a[14] + a[8] * a[6] * a[15] - a[8] * a[7] * a[14] - a[12] * a[6] * a[11] + a[12] * a[7] * a[10]
        inv[8] = a[4] * a[9] * a[15] - a[4] * a[11] * a[13] - a[8] * a[5] * a[15] + a[8] * a[7] * a[13] + a[12] * a[5] * a[11] - a[12] * a[7] * a[9]
        inv[12] = -a[4] * a[9] * a[14] + a[4] * a[10] * a[13] + a[8] * a[5] * a[14] - a[8] * a[6] * a[13] - a[12] * a[5] * a[10] + a[12] * a[6] * a[9]
        inv[1] = -a[1] * a[10] * a[15] + a[1] * a[11] * a[14] + a[9] * a[2] * a[15] - a[9] * a[3] * a[14] - a[13] * a[2] * a[11] + a[13] * a[3] * a[10]
        inv[5] = a[0] * a[10] * a[15] - a[0] * a[11] * a[14] - a[8] * a[2] * a[15] + a[8] * a[3] * a[14] + a[12] * a[2] * a[11] - a[12] * a[3] * a[10]
        inv[9] = -a[0] * a[9] * a[15] + a[0] * a[11] * a[13] + a[8] * a[1] * a[15] - a[8] * a[3] * a[13] - a[12] * a[1] * a[11] + a[12] * a[3] * a[9]
        inv[13] = a[0] * a[9] * a[14] - a[0] * a[10] * a[13] - a[8] * a[1] * a[14] + a[8] * a[2] * a[13] + a[12] * a[1] * a[10] - a[12] * a[2] * a[9]
        inv[2] = a[1] * a[6] * a[15] - a[1] * a[7] * a[14] - a[5] * a[2] * a[15] + a[5] * a[3] * a[14] + a[13] * a[2] * a[7] - a[13] * a[3] * a[6]
        inv[6] = -a[0] * a[6] * a[15] + a[0] * a[7] * a[14] + a[4] * a[2] * a[15] - a[4] * a[3] * a[14] - a[12] * a[2] * a[7] + a[12] * a[3] * a[6]
        inv[10] = a[0] * a[5] * a[15] - a[0] * a[7] * a[13] - a[4] * a[1] * a[15] + a[4] * a[3] * a[13] + a[12] * a[1] * a[7] - a[12] * a[3] * a[5]
        inv[14] = -a[0] * a[5] * a[14] + a[0] * a[6] * a[13] + a[4] * a[1] * a[14] - a[4] * a[2] * a[13] - a[12] * a[1] * a[6] + a[12] * a[2] * a[5]
        inv[3] = -a[1] * a[6] * a[11] + a[1] * a[7] * a[10] + a[5] * a[2] * a[11] - a[5] * a[3] * a[10] - a[9] * a[2] * a[7] + a[9] * a[3] * a[6]
        inv[7] = a[0] * a[6] * a[11] - a[0] * a[7] * a[10] - a[4] * a[2] * a[11] + a[4] * a[3] * a[10] + a[8] * a[2] * a[7] - a[8] * a[3] * a[6]
        inv[11] = -a[0] * a[5] * a[11] + a[0] * a[7] * a[9] + a[4] * a[1] * a[11] - a[4] * a[3] * a[9] - a[8] * a[1] * a[7] + a[8] * a[3] * a[5]
        inv[15] = a[0] * a[5] * a[10] - a[0] * a[6] * a[9] - a[4] * a[1] * a[10] + a[4] * a[2] * a[9] + a[8] * a[1] * a[6] - a[8] * a[2] * a[5]
        let det = a[0] * inv[0] + a[1] * inv[4] + a[2] * inv[8] + a[3] * inv[12]
        guard abs(det) > 1e-12 else { return nil }
        return Mat4(inv.map { $0 / det })
    }
}

public struct Vec3: Equatable, Sendable {
    public var x: Float, y: Float, z: Float
    public init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }
    public static let zero = Vec3(0, 0, 0)
    public subscript(i: Int) -> Float {
        get { i == 0 ? x : i == 1 ? y : z }
        set { if i == 0 { x = newValue } else if i == 1 { y = newValue } else { z = newValue } }
    }
    public var length: Float { (x * x + y * y + z * z).squareRoot() }
    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, k: Float) -> Vec3 { Vec3(a.x * k, a.y * k, a.z * k) }
    public func dot(_ b: Vec3) -> Float { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 { Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    public static func min(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(Swift.min(a.x, b.x), Swift.min(a.y, b.y), Swift.min(a.z, b.z)) }
    public static func max(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(Swift.max(a.x, b.x), Swift.max(a.y, b.y), Swift.max(a.z, b.z)) }
}

// MARK: - Meshes

/// A unit mesh's triangles (9 floats each), shared by every copy of a shape.
public final class MeshData: @unchecked Sendable {
    public let tris: [Float]
    public var count: Int { tris.count / 9 }
    public init(_ tris: [Float]) { self.tris = tris }
}

/// Takes a C mesh (freeing it) as a Swift array.
func takeMesh(_ m: inout PDCSGMesh) -> [Float] {
    defer { PDCSGFree(&m) }
    guard let t = m.tris, m.count > 0 else { return [] }
    return Array(UnsafeBufferPointer(start: t, count: Int(m.count) * 9))
}

/// Triangles in mm → a unit mesh (its bounding box becomes [-0.5, 0.5]³), and the box's size.
func unitMesh(_ tris: [Float]) -> (MeshData, Vec3) {
    var lo = Vec3(1e30, 1e30, 1e30), hi = Vec3(-1e30, -1e30, -1e30)
    var i = 0
    while i < tris.count {
        let p = Vec3(tris[i], tris[i + 1], tris[i + 2])
        lo = .min(lo, p); hi = .max(hi, p)
        i += 3
    }
    let size = Vec3.max(hi - lo, Vec3(0.01, 0.01, 0.01))
    let c = (lo + hi) * 0.5
    var out = tris
    i = 0
    while i < out.count {
        out[i] = (out[i] - c.x) / size.x
        out[i + 1] = (out[i + 1] - c.y) / size.y
        out[i + 2] = (out[i + 2] - c.z) / size.z
        i += 3
    }
    return (MeshData(out), size)
}

/// A small thread-safe cache of meshes made from parameters (parts and shape options are slow to make).
final class MeshCache: @unchecked Sendable {
    private var items: [String: (MeshData, Vec3)] = [:]
    private var order: [String] = []
    private let limit: Int
    private let lock = NSLock()
    init(limit: Int) { self.limit = limit }
    func get(_ k: String) -> (MeshData, Vec3)? { lock.lock(); defer { lock.unlock() }; return items[k] }
    func set(_ k: String, _ v: (MeshData, Vec3)) {
        lock.lock(); defer { lock.unlock() }
        if items[k] == nil { order.append(k) }
        items[k] = v
        while order.count > limit { items[order.removeFirst()] = nil }
    }
    func clear() { lock.lock(); items = [:]; order = []; lock.unlock() }
}

// MARK: - Shapes

public struct DesignShape: Sendable, Identifiable {
    public let id = UUID()
    /// A primitive kind ("box" …), "group", "part" or "mesh".
    public internal(set) var kind: String
    /// A group's members, their matrices in its unit frame.
    public internal(set) var children: [DesignShape]?
    public internal(set) var mesh: MeshData
    public var hole = false
    /// Hidden (Tinkercad's light bulb): not drawn, not picked, not sent to the slicer, until Show all.
    public var hidden = false
    /// Locked (Tinkercad's padlock): it can be picked, but not moved, sized or turned by hand.
    public var locked = false
    /// 0xRRGGBB
    public var color: UInt32 = 0x3B8FE0
    public var matrix: Mat4 { didSet { bounds = Bounds() } }
    public internal(set) var partType: String?
    public internal(set) var parameters: [String: Double]?
    public internal(set) var meshName: String?
    var meshId: String?
    /// Shape options (fillets, sides…) with the size they were made at (w, d, h); nil for a plain primitive.
    public internal(set) var options: [String: Double]?

    final class Bounds: @unchecked Sendable { var lo: Vec3?, hi: Vec3? }
    private var bounds = Bounds()

    init(kind: String, mesh: MeshData, matrix: Mat4) {
        self.kind = kind
        self.mesh = mesh
        self.matrix = matrix
    }

    /// A fresh identity (a duplicate is a new shape).
    public func duplicated() -> DesignShape {
        var s = DesignShape(kind: kind, mesh: mesh, matrix: matrix)
        s.children = children; s.hole = hole; s.color = color; s.partType = partType; s.parameters = parameters
        s.meshName = meshName; s.meshId = meshId; s.options = options; s.locked = locked
        return s
    }

    public static let kinds = ["box", "cylinder", "sphere", "dome", "cone", "pyramid", "roof", "wedge", "tube", "torus"]

    public static func title(forKind k: String) -> String {
        k == "group" ? "Group" : k == "dome" ? "Half sphere" : k.capitalized
    }

    public var title: String {
        switch kind {
        case "part": DesignParts.shortTitle(partType ?? "", parameters ?? [:])
        case "mesh": meshName ?? "Model"
        default: Self.title(forKind: kind)
        }
    }

    // One mesh per primitive kind, made on first use.
    nonisolated(unsafe) private static var primitives: [String: MeshData] = [:]
    private static let primitiveLock = NSLock()
    static func primitive(_ kind: String) -> MeshData? {
        primitiveLock.lock(); defer { primitiveLock.unlock() }
        if let m = primitives[kind] { return m }
        var pm = PDCSGMesh()
        guard PDPrimitiveMesh(kind, &pm) == 0 else { return nil }
        let m = MeshData(takeMesh(&pm))
        primitives[kind] = m
        return m
    }

    /// A new shape standing on the plate with its footprint centred at (x, y).
    public static func make(kind: String, size: Vec3, x: Float, y: Float) -> DesignShape? {
        guard let m = primitive(kind) else { return nil }
        return DesignShape(kind: kind, mesh: m, matrix: .translation(x, y, size.z / 2) * .scale(size.x, size.y, size.z))
    }

    /// The world triangles (mm), facing outward even when mirrored.
    public func worldTriangles() -> [Float] {
        let t = mesh.tris
        var out = [Float](repeating: 0, count: t.count)
        let mirrored = matrix.determinant3 < 0
        let m = matrix.m
        for i in 0..<(t.count / 9) {
            for v in 0..<3 {
                let src = mirrored && v > 0 ? 3 - v : v
                let b = i * 9 + src * 3
                let x = t[b], y = t[b + 1], z = t[b + 2]
                let o = i * 9 + v * 3
                out[o] = m[0] * x + m[4] * y + m[8] * z + m[12]
                out[o + 1] = m[1] * x + m[5] * y + m[9] * z + m[13]
                out[o + 2] = m[2] * x + m[6] * y + m[10] * z + m[14]
            }
        }
        return out
    }

    private func updateBounds() {
        guard bounds.lo == nil else { return }
        var lo = Vec3(1e30, 1e30, 1e30), hi = Vec3(-1e30, -1e30, -1e30)
        let t = mesh.tris, m = matrix.m
        var i = 0
        while i < t.count {
            let x = t[i], y = t[i + 1], z = t[i + 2]
            let p = Vec3(m[0] * x + m[4] * y + m[8] * z + m[12], m[1] * x + m[5] * y + m[9] * z + m[13],
                         m[2] * x + m[6] * y + m[10] * z + m[14])
            lo = .min(lo, p); hi = .max(hi, p)
            i += 3
        }
        if t.isEmpty { lo = matrix.translation; hi = lo }
        bounds.lo = lo; bounds.hi = hi
    }
    public var worldMin: Vec3 { updateBounds(); return bounds.lo! }
    public var worldMax: Vec3 { updateBounds(); return bounds.hi! }

    /// Its size along its own axes (W, D, H), mm.
    public var axisLengths: Vec3 { Vec3(matrix.column(0).length, matrix.column(1).length, matrix.column(2).length) }

    /// Its turn from its own original axes: angles about X, then Y, then Z (degrees, -180…180); mirroring ignored.
    public var rotationDegrees: Vec3 {
        var c = (0..<3).map { i -> Vec3 in
            let v = matrix.column(i), l = v.length
            return l > 0 ? v * (1 / l) : v
        }
        if c[0].dot(c[1].cross(c[2])) < 0 {   // mirrored: undo it along the axis pointing most backwards
            var flip = 0, worst: Float = 2
            for i in 0..<3 where c[i][i] < worst { worst = c[i][i]; flip = i }
            c[flip] = c[flip] * -1
        }
        let sy = max(-1, min(1, -c[0].z))
        let y = asin(sy)
        var x: Float, z: Float
        if abs(sy) < 0.9999 { x = atan2(c[1].z, c[2].z); z = atan2(c[0].y, c[0].x) } else { x = atan2(-c[2].y, c[1].y); z = 0 }
        var d = Vec3(x * 180 / .pi, y * 180 / .pi, z * 180 / .pi)
        for i in 0..<3 {
            d[i] = (d[i] * 10).rounded() / 10
            if abs(d[i]) < 0.05 { d[i] = 0 } else if d[i] <= -179.95 { d[i] = 180 }
        }
        return d
    }

    public static func rotationText(_ shapes: [DesignShape]) -> String {
        guard let r = shapes.first?.rotationDegrees else { return "" }
        for s in shapes {
            let q = s.rotationDegrees
            for i in 0..<3 where abs(q[i] - r[i]) > 0.05 { return "mixed" }
        }
        func f(_ v: Float) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        return "X \(f(r.x))°  Y \(f(r.y))°  Z \(f(r.z))°"
    }

    /// A group's members placed in the world.
    public func ungrouped() -> [DesignShape] {
        (children ?? []).map { k in
            var c = k.duplicated()
            c.matrix = matrix * k.matrix
            return c
        }
    }
}

// MARK: - Groups

/// Called on the CSG thread: fraction 0…1, step k of n.
public typealias CSGProgress = @Sendable (Float, Int, Int) -> Void

private final class ProgressBox { let fn: CSGProgress; init(_ fn: @escaping CSGProgress) { self.fn = fn } }

extension DesignShape {
    /// The members' world meshes combined (solids minus holes), and whether they were all holes. Nil when empty.
    static func combine(_ shapes: [DesignShape], progress: CSGProgress? = nil) -> (tris: [Float], allHoles: Bool)? {
        var solids: [[Float]] = [], holes: [[Float]] = []
        for s in shapes {
            let t = s.worldTriangles()
            guard !t.isEmpty else { continue }
            if s.hole { holes.append(t) } else { solids.append(t) }
        }
        var out = PDCSGMesh()
        let r: Int32 = withMeshes(solids) { sp, sn in
            withMeshes(holes) { hp, hn in
                if let progress {
                    let box = Unmanaged.passRetained(ProgressBox(progress))
                    defer { box.release() }
                    return PDCSGCombineProgress(sp, sn, hp, hn, &out, { user, f, step, steps in
                        guard let user else { return }
                        Unmanaged<ProgressBox>.fromOpaque(user).takeUnretainedValue().fn(f, Int(step), Int(steps))
                    }, box.toOpaque())
                }
                return PDCSGCombine(sp, sn, hp, hn, &out)
            }
        }
        let tris = takeMesh(&out)
        guard r == 0, !tris.isEmpty else { return nil }
        return (tris, solids.isEmpty)
    }

    /// Gives C a PDCSGMesh array pointing at copies of the meshes for the duration of `body`. (Plain allocations: nested
    /// withUnsafeMutableBufferPointer calls on one array's elements overlap and trip Swift's exclusivity check.)
    private static func withMeshes<R>(_ meshes: [[Float]], _ body: (UnsafePointer<PDCSGMesh>?, Int32) -> R) -> R {
        let bufs = meshes.map { m -> UnsafeMutableBufferPointer<Float> in
            let b = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(1, m.count))
            _ = b.initialize(from: m)
            return b
        }
        defer { for b in bufs { b.deallocate() } }
        let structs = bufs.enumerated().map { PDCSGMesh(tris: $0.element.baseAddress, count: Int32(meshes[$0.offset].count / 9)) }
        return structs.withUnsafeBufferPointer { body(structs.isEmpty ? nil : $0.baseAddress, Int32(structs.count)) }
    }

    /// A group of the shapes (slow for big meshes: call it off the main thread). Nil when holes cut everything away.
    public static func group(_ shapes: [DesignShape], progress: CSGProgress? = nil) -> DesignShape? {
        guard !shapes.isEmpty, let (tris, allHoles) = combine(shapes, progress: progress) else { return nil }
        let (mesh, size) = unitMesh(tris)
        var lo = Vec3(1e30, 1e30, 1e30), hi = Vec3(-1e30, -1e30, -1e30)
        var i = 0
        while i < tris.count { let p = Vec3(tris[i], tris[i + 1], tris[i + 2]); lo = .min(lo, p); hi = .max(hi, p); i += 3 }
        let c = (lo + hi) * 0.5
        // The group's frame: its bounding box is the unit cube.
        let g = Mat4.translation(c.x, c.y, c.z) * .scale(size.x, size.y, size.z)
        let gi = g.inverse ?? .identity
        var group = DesignShape(kind: "group", mesh: mesh, matrix: g)
        group.children = shapes.map { s in
            var k = s.duplicated()
            k.matrix = gi * s.matrix
            return k
        }
        group.hole = allHoles
        group.color = (shapes.first { !$0.hole } ?? shapes[0]).color
        return group
    }
}

// MARK: - Library parts and shape options

public enum DesignParts {
    public static let types = ["bolt", "nut", "threadedHole", "screwHole", "edgeHole", "roundedBox", "roundedCylinder", "gear"]

    public static func title(_ t: String) -> String {
        if t.hasPrefix("shape.") { return DesignShape.title(forKind: String(t.dropFirst(6))) + " options" }
        return ["bolt": "Bolt", "nut": "Nut", "threadedHole": "Threaded hole", "screwHole": "Screw hole",
                "edgeHole": "Rounded-rim hole", "roundedBox": "Rounded box", "roundedCylinder": "Rounded cylinder",
                "gear": "Gear"][t] ?? Generators.title(t) ?? t
    }

    public static func isHole(_ t: String) -> Bool { ["threadedHole", "screwHole", "edgeHole"].contains(t) }

    public enum ParamKind: Sendable, Equatable { case number(min: Double, max: Double, step: Double, unit: String), choice([String]), toggle }
    public struct Param: Sendable, Identifiable {
        public let key: String, title: String, kind: ParamKind
        public var id: String { key }
    }

    static func num(_ k: String, _ t: String, _ lo: Double, _ hi: Double, _ step: Double, _ unit: String = "mm") -> Param {
        Param(key: k, title: t, kind: .number(min: lo, max: hi, step: step, unit: unit))
    }
    static func choice(_ k: String, _ t: String, _ c: [String]) -> Param { Param(key: k, title: t, kind: .choice(c)) }
    static func toggle(_ k: String, _ t: String) -> Param { Param(key: k, title: t, kind: .toggle) }

    public static var sizeNames: [String] {
        (0..<Int(PDMetricCount())).compactMap { PDMetricSize(Int32($0)).map { String(cString: $0.pointee.name) } }
    }

    public static func spec(_ t: String) -> [Param] {
        if t.hasPrefix("shape.") { return optionSpec(String(t.dropFirst(6))) }
        let edges = ["Fillet", "Chamfer", "None"]
        switch t {
        case "bolt": return [choice("size", "Size", sizeNames), num("length", "Length", 2, 200, 1),
                             choice("head", "Head", ["Hex", "Socket", "Flat", "None"]), toggle("threaded", "Threaded"),
                             num("clearance", "Clearance", 0, 0.6, 0.05)]
        case "nut": return [choice("size", "Size", sizeNames), choice("height", "Height", ["Standard", "Thin", "Thick"]),
                            toggle("threaded", "Threaded"), num("clearance", "Clearance", 0, 0.6, 0.05)]
        case "threadedHole": return [choice("size", "Size", sizeNames), num("depth", "Depth", 1, 200, 1),
                                     num("clearance", "Clearance", 0, 0.6, 0.05)]
        case "screwHole": return [choice("size", "Size", sizeNames), choice("head", "Head", ["Countersink", "Counterbore", "Plain"]),
                                  num("depth", "Depth", 1, 200, 1)]
        case "edgeHole": return [num("diameter", "Diameter", 0.5, 200, 0.5), num("depth", "Depth", 0.5, 200, 1),
                                 choice("edge", "Rim", ["Fillet", "Chamfer"]), num("edgeSize", "Rim size", 0.2, 30, 0.2),
                                 toggle("bothEnds", "Both ends")]
        case "roundedBox": return [num("width", "Width", 1, 256, 1), num("depth", "Depth", 1, 256, 1), num("height", "Height", 1, 256, 1),
                                   choice("edge", "Edges", edges), num("radius", "Radius", 0.2, 50, 0.5)]
        case "roundedCylinder": return [num("diameter", "Diameter", 1, 256, 1), num("height", "Height", 1, 256, 1),
                                        choice("topEdge", "Top", edges), num("topSize", "Top size", 0.2, 50, 0.5),
                                        choice("bottomEdge", "Bottom", edges), num("bottomSize", "Bottom size", 0.2, 50, 0.5)]
        case "gear": return [num("teeth", "Teeth", 6, 150, 1, ""), num("module", "Module", 0.5, 6, 0.25),
                             num("thickness", "Thickness", 1, 100, 1), num("bore", "Bore", 0, 100, 0.5)]
        default: return Generators.spec(t) ?? []
        }
    }

    public static func stock(_ t: String) -> [String: Double] {
        if t.hasPrefix("shape.") { return stockOptions(String(t.dropFirst(6))) }
        switch t {
        case "bolt": return ["size": 2, "length": 12, "head": 0, "threaded": 1, "clearance": 0.15]
        case "nut": return ["size": 2, "height": 0, "threaded": 1, "clearance": 0.2]
        case "threadedHole": return ["size": 2, "depth": 10, "clearance": 0.2]
        case "screwHole": return ["size": 2, "head": 0, "depth": 10]
        case "edgeHole": return ["diameter": 8, "depth": 10, "edge": 0, "edgeSize": 1.5, "bothEnds": 0]
        case "roundedBox": return ["width": 30, "depth": 20, "height": 15, "edge": 0, "radius": 3]
        case "roundedCylinder": return ["diameter": 20, "height": 20, "topEdge": 0, "topSize": 2, "bottomEdge": 1, "bottomSize": 1]
        case "gear": return ["teeth": 20, "module": 1, "thickness": 6, "bore": 5]
        default: return Generators.stock(t) ?? [:]
        }
    }

    /// The last parameters used for a part (same defaults key as the iPad), or the stock ones.
    public static func defaults(_ t: String) -> [String: Double] {
        var d = stock(t)
        if let last = UserDefaults.standard.dictionary(forKey: "PDPartLast." + t) {
            for k in d.keys { if let v = last[k] as? Double { d[k] = v } else if let v = last[k] as? Int { d[k] = Double(v) } }
        }
        return d
    }

    public static func remember(_ p: [String: Double], for t: String) { UserDefaults.standard.set(p, forKey: "PDPartLast." + t) }

    static func i(_ p: [String: Double], _ k: String) -> Int { Int((p[k] ?? 0).rounded()) }
    static func v(_ p: [String: Double], _ k: String) -> Double { p[k] ?? 0 }
    static func g(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%g", x) }
    static func sizeName(_ p: [String: Double]) -> String {
        PDMetricSize(Int32(i(p, "size"))).map { String(cString: $0.pointee.name) } ?? "M?"
    }
    static func edgeWord(_ e: Int) -> String { e == 0 ? "rounded" : e == 1 ? "chamfered" : "plain" }

    public static func describe(_ t: String, _ p: [String: Double]) -> String {
        if t.hasPrefix("shape.") { return describeOptions(String(t.dropFirst(6)), p) }
        switch t {
        case "bolt":
            let h = i(p, "head")
            let kind = h == 3 ? "threaded rod" : "\(["hex", "socket", "flat", ""][max(0, min(3, h))]) head bolt"
            return "\(sizeName(p)) × \(g(v(p, "length"))) \(kind)\(i(p, "threaded") != 0 ? "" : " (unthreaded)")"
        case "nut":
            let h = i(p, "height")
            return "\(sizeName(p)) \(h == 1 ? "thin " : h == 2 ? "thick " : "")nut\(i(p, "threaded") != 0 ? "" : " (plain hole)")"
        case "threadedHole": return "\(sizeName(p)) threaded hole, \(g(v(p, "depth"))) mm deep"
        case "screwHole": return "\(sizeName(p)) \(["countersunk", "counterbored", "plain"][max(0, min(2, i(p, "head")))]) screw hole, \(g(v(p, "depth"))) mm deep"
        case "edgeHole": return "Ø\(g(v(p, "diameter"))) mm hole, \(edgeWord(i(p, "edge"))) rim\(i(p, "bothEnds") != 0 ? "s" : "")"
        case "roundedBox": return "\(g(v(p, "width"))) × \(g(v(p, "depth"))) × \(g(v(p, "height"))) mm box, \(edgeWord(i(p, "edge"))) edges"
        case "roundedCylinder": return "Ø\(g(v(p, "diameter"))) × \(g(v(p, "height"))) mm cylinder"
        case "gear": return String(format: "%d-tooth gear, module %@, Ø%.1f mm", i(p, "teeth"), g(v(p, "module")), v(p, "module") * Double(i(p, "teeth") + 2))
        default: return Generators.describe(t, p) ?? title(t)
        }
    }

    public static func shortTitle(_ t: String, _ p: [String: Double]) -> String {
        switch t {
        case "bolt": return "\(sizeName(p)) \(i(p, "head") == 3 ? "rod" : "bolt")"
        case "nut": return "\(sizeName(p)) nut"
        case "threadedHole": return "\(sizeName(p)) threaded"
        case "screwHole": return "\(sizeName(p)) screw"
        case "edgeHole": return i(p, "edge") == 1 ? "Chamfered" : "Rounded"
        case "roundedBox": return i(p, "edge") == 1 ? "Chamfered box" : i(p, "edge") == 2 ? "Box" : "Rounded box"
        case "roundedCylinder": return "Rounded cylinder"
        case "gear": return "\(i(p, "teeth"))-tooth gear"
        default: return title(t)
        }
    }

    /// The part's mesh in mm (PDParts.c).
    static func makePart(_ t: String, _ p: [String: Double]) -> [Float]? {
        var m = PDCSGMesh()
        let edgeMap: [Int32] = [Int32(PDEdgeFillet), Int32(PDEdgeChamfer), Int32(PDEdgeNone)]
        func edge(_ k: String) -> Int32 { edgeMap[max(0, min(2, i(p, k)))] }
        func f(_ k: String) -> Float { Float(v(p, k)) }
        func n(_ k: String) -> Int32 { Int32(i(p, k)) }
        let r: Int32
        switch t {
        case "bolt": r = PDPartBolt(n("size"), f("length"), n("head"), n("threaded"), f("clearance"), &m)
        case "nut":
            guard let mm = PDMetricSize(n("size")) else { return nil }
            let h = mm.pointee.nutH * (i(p, "height") == 1 ? 0.6 : i(p, "height") == 2 ? 1.5 : 1)
            r = PDPartNut(n("size"), h, n("threaded"), f("clearance"), &m)
        case "threadedHole": r = PDPartThreadedHole(n("size"), f("depth"), f("clearance"), &m)
        case "screwHole": r = PDPartScrewHole(n("size"), f("depth"), n("head"), &m)
        case "edgeHole": r = PDPartEdgeHole(f("diameter"), f("depth"), i(p, "edge") == 1 ? Int32(PDEdgeChamfer) : Int32(PDEdgeFillet),
                                            f("edgeSize"), n("bothEnds"), &m)
        case "roundedBox": r = PDPartRoundedBox(f("width"), f("depth"), f("height"), f("radius"), edge("edge"), &m)
        case "roundedCylinder": r = PDPartRoundedCylinder(f("diameter"), f("height"), edge("topEdge"), f("topSize"), edge("bottomEdge"), f("bottomSize"), &m)
        case "gear": r = PDPartGear(n("teeth"), f("module"), f("thickness"), f("bore"), &m)
        default: return Generators.make(t, p)
        }
        let tris = takeMesh(&m)
        return r == 0 && !tris.isEmpty ? tris : nil
    }

    static let partCache = MeshCache(limit: 40)
    static let optionCache = MeshCache(limit: 60)

    static func key(_ t: String, _ p: [String: Double]) -> String {
        t + p.keys.sorted().map { "|\($0)=\(p[$0]!)" }.joined()
    }

    static func partMesh(_ t: String, _ p: [String: Double]) -> (MeshData, Vec3)? {
        let k = key(t, p)
        if let hit = partCache.get(k) { return hit }
        guard let tris = makePart(t, p) else { return nil }
        let r = unitMesh(tris)
        partCache.set(k, r)
        return r
    }

    /// A new part standing on the plate with its footprint centred at (x, y). Any thread (threaded parts are slow).
    public static func part(_ t: String, _ p: [String: Double], x: Float, y: Float) -> DesignShape? {
        guard let (m, size) = partMesh(t, p) else { return nil }
        var s = DesignShape(kind: "part", mesh: m, matrix: .translation(x, y, size.z / 2) * .scale(size.x, size.y, size.z))
        s.partType = t
        s.parameters = p
        s.hole = isHole(t)
        return s
    }

    // Shape options

    public static func kindHasOptions(_ k: String) -> Bool {
        ["box", "cylinder", "cone", "tube", "pyramid", "sphere", "dome", "torus"].contains(k)
    }

    static func sideChoices(_ smooth: Bool) -> [String] { (smooth ? ["Smooth"] : []) + ["3", "4", "5", "6", "8", "12", "16"] }
    static func sides(_ p: [String: Double], _ k: String, smooth: Bool) -> Int32 {
        let v: [Int32] = [0, 3, 4, 5, 6, 8, 12, 16]
        let idx = i(p, k) + (smooth ? 0 : 1)
        return v[max(smooth ? 0 : 1, min(7, idx))]
    }
    static let smoothSegments: [Int32] = [24, 48, 72, 96]

    static func optionSpec(_ k: String) -> [Param] {
        let edges = ["None", "Fillet", "Chamfer"]
        let smooth = ["Low", "Medium", "High", "Finest"]
        switch k {
        case "box": return [choice("edge", "Edges", edges), num("radius", "Size", 0.2, 100, 0.5),
                            choice("which", "Which", ["All", "Not bottom", "Upright"])]
        case "cylinder": return [choice("sides", "Sides", sideChoices(true)), choice("topEdge", "Top edge", edges),
                                 num("topSize", "Top size", 0.2, 100, 0.5), choice("bottomEdge", "Bottom edge", edges),
                                 num("bottomSize", "Bottom size", 0.2, 100, 0.5)]
        case "cone": return [choice("sides", "Sides", sideChoices(true)), num("top", "Top Ø", 0, 256, 1)]
        case "tube": return [num("wall", "Wall", 0.4, 128, 0.5), choice("sides", "Sides", sideChoices(true)),
                             choice("edge", "Rim edges", edges), num("edgeSize", "Rim size", 0.2, 50, 0.2), toggle("bothEnds", "Both ends")]
        case "pyramid": return [choice("sides", "Sides", sideChoices(false))]
        case "sphere", "dome": return [choice("smooth", "Smoothness", smooth)]
        case "torus": return [num("tube", "Tube Ø", 0.5, 200, 0.5), choice("sides", "Sides", sideChoices(true)), choice("smooth", "Tube", smooth)]
        default: return []
        }
    }

    static func stockOptions(_ k: String) -> [String: Double] {
        switch k {
        case "box": return ["edge": 0, "radius": 2, "which": 0]
        case "cylinder": return ["sides": 0, "topEdge": 0, "topSize": 2, "bottomEdge": 0, "bottomSize": 1]
        case "cone": return ["sides": 0, "top": 0]
        case "tube": return ["wall": 2, "sides": 0, "edge": 0, "edgeSize": 0.6, "bothEnds": 0]
        case "pyramid": return ["sides": 1]
        case "sphere", "dome": return ["smooth": 1]
        case "torus": return ["tube": 5, "sides": 0, "smooth": 1]
        default: return [:]
        }
    }

    static func describeOptions(_ k: String, _ p: [String: Double]) -> String {
        func edge(_ ek: String, _ sk: String, _ wh: String) -> String {
            let e = i(p, ek)
            return e == 0 ? "sharp \(wh)" : "\(g(v(p, sk))) mm \(e == 1 ? "fillet" : "chamfer") \(wh)"
        }
        func sidesText(_ smooth: Bool) -> String { let n = sides(p, "sides", smooth: smooth); return n != 0 ? "\(n) sides" : "round" }
        switch k {
        case "box": return edge("edge", "radius", ["on every edge", "on all but the bottom edges", "on the upright edges"][max(0, min(2, i(p, "which")))])
        case "cylinder": return "\(sidesText(true).capitalized): \(edge("topEdge", "topSize", "top")), \(edge("bottomEdge", "bottomSize", "bottom"))"
        case "cone": return "\(sidesText(true).capitalized), \(v(p, "top") > 0 ? "Ø\(g(v(p, "top"))) mm flat top" : "pointed")"
        case "tube": return "\(g(v(p, "wall"))) mm wall, \(sidesText(true)), \(edge("edge", "edgeSize", i(p, "bothEnds") != 0 ? "rims" : "top rim"))"
        case "pyramid": return "\(sides(p, "sides", smooth: false))-sided base"
        case "sphere", "dome": return "\(smoothSegments[max(0, min(3, i(p, "smooth")))]) segments round"
        case "torus": return "Ø\(g(v(p, "tube"))) mm tube, \(sidesText(true))"
        default: return DesignShape.title(forKind: k)
        }
    }

    /// The shape in mm at the options' w × d × h.
    static func makeShape(_ k: String, _ p: [String: Double]) -> [Float]? {
        let w = Float(v(p, "w")), d = Float(v(p, "d")), h = Float(v(p, "h")), dia = min(w, d)
        let seg = smoothSegments[max(0, min(3, i(p, "smooth")))]
        guard w > 0, d > 0, h > 0 else { return nil }
        var m = PDCSGMesh()
        func f(_ k: String) -> Float { Float(v(p, k)) }
        func n(_ k: String) -> Int32 { Int32(i(p, k)) }
        let r: Int32
        switch k {
        case "box": r = PDShapeBox(w, d, h, n("edge"), f("radius"), n("which"), &m)
        case "cylinder": r = PDShapeCylinder(dia, h, sides(p, "sides", smooth: true), n("topEdge"), f("topSize"), n("bottomEdge"), f("bottomSize"), &m)
        case "cone": r = PDShapeCone(dia, f("top"), h, sides(p, "sides", smooth: true), &m)
        case "tube": r = PDShapeTube(dia, h, f("wall"), sides(p, "sides", smooth: true), n("edge"), f("edgeSize"), n("bothEnds"), &m)
        case "pyramid": r = PDShapePyramid(dia, h, sides(p, "sides", smooth: false), &m)
        case "sphere", "dome": r = PDShapeSphere(dia, seg, k == "dome" ? 1 : 0, &m)
        case "torus": r = PDShapeTorus(dia, f("tube"), sides(p, "sides", smooth: true), seg / 3, &m)
        default: return nil
        }
        let tris = takeMesh(&m)
        return r == 0 && !tris.isEmpty ? tris : nil
    }

    static func optionMesh(_ k: String, _ p: [String: Double]) -> MeshData? {
        let key = key(k, p)
        if let hit = optionCache.get(key) { return hit.0 }
        guard let tris = makeShape(k, p) else { return nil }
        let r = unitMesh(tris)
        optionCache.set(key, r)
        return r.0
    }

    public static func clearMemoryCaches() { partCache.clear(); optionCache.clear() }
}

extension DesignShape {
    /// The same part made with new parameters, standing where this one stands (same centre, bottom and turn).
    public func withParameters(_ p: [String: Double]) -> DesignShape? {
        guard let t = partType, let (m, size) = DesignParts.partMesh(t, p) else { return nil }
        var s = self
        s.mesh = m
        s.parameters = p
        var n = matrix
        for c in 0..<3 {   // same turn (and mirroring), new size
            let col = n.column(c), l = col.length
            if l > 0 { n.setColumn(c, col * (size[c] / l)) }
        }
        s.matrix = n
        n.m[14] += worldMin.z - s.worldMin.z   // same bottom
        s.matrix = n
        return s
    }

    /// The options, or the stock ones for a plain shape (as it stands).
    public var editableOptions: [String: Double] {
        if let options { return options }
        var d = DesignParts.stockOptions(kind)
        let sz = axisLengths
        if kind == "torus" { d["tube"] = Double((sz.z * 2).rounded() / 2) }
        if kind == "tube" { d["wall"] = Double(max(0.5, (min(sz.x, sz.y) * 0.2 * 2).rounded() / 2)) }
        return d
    }

    func options(_ o: [String: Double], at sz: Vec3) -> [String: Double] {
        var d = o
        d["w"] = Double((sz.x * 100).rounded() / 100)
        d["d"] = Double((sz.y * 100).rounded() / 100)
        d["h"] = Double((sz.z * 100).rounded() / 100)
        return d
    }

    /// The same shape made with these options at its present size. Nil if they make nothing.
    public func withOptions(_ o: [String: Double]) -> DesignShape? {
        guard DesignParts.kindHasOptions(kind) else { return nil }
        var sz = axisLengths
        let torusHeight = kind == "torus" && (o["tube"] ?? 0) > 0
        if torusHeight { sz.z = Float(min(o["tube"]!, Double(min(sz.x, sz.y)) * 0.98)) }
        let full = options(o, at: sz)
        guard let m = DesignParts.optionMesh(kind, full) else { return nil }
        var s = self
        s.mesh = m
        s.options = full
        if torusHeight {   // the tube's thickness is the torus's height; same bottom
            var n = s.matrix
            let l = n.column(2).length
            if l > 0 { n.setColumn(2, n.column(2) * (sz.z / l)) }
            s.matrix = n
            n.m[14] += worldMin.z - s.worldMin.z
            s.matrix = n
        }
        return s
    }

    /// After a resize: remake the mesh at the new size so edge sizes stay in mm. False if it couldn't be made.
    public mutating func remakeOptionsMesh() -> Bool {
        guard let o = options else { return true }
        let full = options(o, at: axisLengths)
        guard let m = DesignParts.optionMesh(kind, full) else { return false }
        mesh = m
        options = full
        bounds = Bounds()
        return true
    }
}

// MARK: - Files

public enum DesignFiles {
    /// Documents/PrintDeck (the models for slicing), as on the iPad.
    public static var root: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PrintDeck")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    public static var designs: URL { sub("Designs") }
    public static var meshes: URL { sub("Designs/Meshes") }
    public static var library: URL { sub("Library") }
    static func sub(_ p: String) -> URL {
        let d = root.appendingPathComponent(p)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    public static func safe(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    /// Copies a model into `folder`, unless it is there, and says where the copy is: the file we were handed may be
    /// temporary. Another file with the same name stays, and this one gets a number ("clip 2.3mf").
    public static func keep(_ url: URL, in folder: URL = root) throws -> URL {
        let fm = FileManager.default
        if url.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path { return url }
        let name = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 1...999 {
            let file = (n == 1 ? name : "\(name) \(n)") + (ext.isEmpty ? "" : "." + ext)
            let to = folder.appendingPathComponent(file)
            if !fm.fileExists(atPath: to.path) { try fm.copyItem(at: url, to: to); return to }
            if fm.contentsEqual(atPath: to.path, andPath: url.path) { return to }
        }
        throw DesignError("There are too many models named \(name).")
    }

    nonisolated(unsafe) static var meshMemory: [String: MeshData] = [:]
    static let meshLock = NSLock()

    static func storedMesh(_ id: String) -> MeshData? {
        meshLock.lock(); defer { meshLock.unlock() }
        if let m = meshMemory[id] { return m }
        guard let d = try? Data(contentsOf: meshes.appendingPathComponent(id + ".mesh")), d.count >= 4 else { return nil }
        let n = Int(d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard n > 0, d.count >= 4 + n * 36 else { return nil }
        let tris = d.withUnsafeBytes { raw in (0..<(n * 9)).map { raw.loadUnaligned(fromByteOffset: 4 + $0 * 4, as: Float.self) } }
        let m = MeshData(tris)
        meshMemory[id] = m
        return m
    }

    /// Keeps a mesh in Designs/Meshes (count as UInt32, then the floats), as the iPad does. Returns its id.
    static func storeMesh(_ m: MeshData) -> String? {
        let id = UUID().uuidString
        var d = Data()
        withUnsafeBytes(of: UInt32(m.count)) { d.append(contentsOf: $0) }
        m.tris.withUnsafeBytes { d.append(contentsOf: $0) }
        guard (try? d.write(to: meshes.appendingPathComponent(id + ".mesh"), options: .atomic)) != nil else { return nil }
        meshLock.lock(); meshMemory[id] = m; meshLock.unlock()
        return id
    }

    public static func clearMemoryCaches() { meshLock.lock(); meshMemory = [:]; meshLock.unlock() }
}

extension DesignShape {
    /// The shape as the iPad's plist dictionary. Groups and imported meshes keep their mesh in Designs/Meshes.
    public mutating func plist() -> [String: Any] {
        var d: [String: Any] = ["kind": kind, "hole": hole, "color": NSNumber(value: color),
                                "matrix": matrix.m.map { NSNumber(value: $0) }]
        if let t = partType { d["partType"] = t; d["parameters"] = parameters ?? [:] }
        if kind == "group", meshId == nil { meshId = DesignFiles.storeMesh(mesh) }
        if let id = meshId { d["meshId"] = id; if children == nil { d["meshName"] = meshName ?? "Model" } }
        if let o = options { d["options"] = o }
        if locked { d["locked"] = true }
        if hidden { d["hidden"] = true }
        if var kids = children {
            d["children"] = kids.indices.map { kids[$0].plist() }
            children = kids
        }
        return d
    }

    static func doubles(_ any: Any?) -> [String: Double]? {
        guard let d = any as? [String: Any] else { return nil }
        var out: [String: Double] = [:]
        for (k, v) in d {
            if let n = v as? NSNumber { out[k] = n.doubleValue } else if let x = v as? Double { out[k] = x } else if let x = v as? Int { out[k] = Double(x) }
        }
        return out
    }

    /// Reads a shape from the plist. Groups whose mesh isn't stored recombine their members (slow).
    public static func from(plist d: [String: Any]) -> DesignShape? {
        guard let kind = d["kind"] as? String else { return nil }
        var s: DesignShape
        switch kind {
        case "group":
            let kids = (d["children"] as? [[String: Any]] ?? []).compactMap { from(plist: $0) }
            guard !kids.isEmpty else { return nil }
            var mid = d["meshId"] as? String
            var mesh = mid.flatMap { DesignFiles.storedMesh($0) }
            if mesh == nil {
                guard let (tris, _) = combine(kids) else { return nil }   // members are already in the unit frame
                mesh = MeshData(tris)
                mid = nil
            }
            s = DesignShape(kind: kind, mesh: mesh!, matrix: .identity)
            s.children = kids
            s.meshId = mid
        case "part":
            guard let t = d["partType"] as? String, let p = doubles(d["parameters"]), let (m, _) = DesignParts.partMesh(t, p) else { return nil }
            s = DesignShape(kind: kind, mesh: m, matrix: .identity)
            s.partType = t
            s.parameters = p
        case "mesh":
            guard let id = d["meshId"] as? String, let m = DesignFiles.storedMesh(id) else { return nil }
            s = DesignShape(kind: kind, mesh: m, matrix: .identity)
            s.meshId = id
            s.meshName = d["meshName"] as? String
        default:
            var o = doubles(d["options"])
            if !DesignParts.kindHasOptions(kind) { o = nil }
            var m = o.flatMap { DesignParts.optionMesh(kind, $0) }
            if m == nil { m = primitive(kind); o = nil }
            guard let m else { return nil }
            s = DesignShape(kind: kind, mesh: m, matrix: .identity)
            s.options = o
        }
        s.hole = (d["hole"] as? Bool) ?? ((d["hole"] as? NSNumber)?.boolValue ?? false)
        s.color = (d["color"] as? NSNumber)?.uint32Value ?? 0x3B8FE0
        s.locked = (d["locked"] as? Bool) ?? ((d["locked"] as? NSNumber)?.boolValue ?? false)
        s.hidden = (d["hidden"] as? Bool) ?? ((d["hidden"] as? NSNumber)?.boolValue ?? false)
        if let a = d["matrix"] as? [Any], a.count == 16 {
            s.matrix = Mat4(a.map { ($0 as? NSNumber)?.floatValue ?? Float(($0 as? Double) ?? 0) })
        }
        return s
    }

    /// A model in mm as a shape (kind "mesh"), its mesh kept in Designs/Meshes.
    public static func fromTriangles(_ tris: [Float], name: String, x: Float, y: Float) throws -> DesignShape {
        guard tris.count >= 9 else { throw DesignError("The model has no triangles.") }
        let (m, size) = unitMesh(tris)
        guard let id = DesignFiles.storeMesh(m) else { throw DesignError("Couldn't store the model.") }
        var s = DesignShape(kind: "mesh", mesh: m, matrix: .translation(x, y, size.z / 2) * .scale(size.x, size.y, size.z))
        s.meshId = id
        s.meshName = name.isEmpty ? "Model" : name
        return s
    }

    /// Reads an STL (binary or ASCII), OBJ or 3MF file into a mesh shape.
    public static func fromModelFile(_ url: URL, x: Float, y: Float) throws -> DesignShape {
        let tris = try ModelFile.read(url)
        guard tris.count / 9 <= 400_000 else { throw DesignError("The model has \(tris.count / 9) triangles; the Design page takes up to 400,000.") }
        return try fromTriangles(tris, name: url.deletingPathExtension().lastPathComponent, x: x, y: y)
    }

    /// This shape's world mesh as a binary STL standing on z = 0.
    public func writeSTL(to url: URL) throws {
        var t = worldTriangles()
        var lo: Float = 1e30
        var i = 2
        while i < t.count { lo = min(lo, t[i]); i += 3 }
        i = 2
        while i < t.count { t[i] -= lo; i += 3 }
        try ModelFile.writeSTL(t, to: url)
    }
}

public struct DesignError: Error, LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

// MARK: - Design documents

public struct Design: Sendable {
    public var name: String
    /// Back to front in drawing order.
    public var shapes: [DesignShape]

    public init(name: String, shapes: [DesignShape] = []) { self.name = name; self.shapes = shapes }

    static func file(_ name: String) -> URL { DesignFiles.designs.appendingPathComponent(DesignFiles.safe(name) + ".pddesign") }

    /// Saved design names, newest first.
    public static func savedNames() -> [String] {
        let fm = FileManager.default
        let dir = DesignFiles.designs
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension == "pddesign" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .map { $0.0.deletingPathExtension().lastPathComponent }
    }

    /// Any thread (groups without a stored mesh recombine).
    public static func load(_ name: String) -> Design? {
        guard let data = try? Data(contentsOf: file(name)),
              let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let shapes = (d["shapes"] as? [[String: Any]] ?? []).compactMap { DesignShape.from(plist: $0) }
        var g = Design(name: name, shapes: shapes)
        if hasUnstoredGroup(d["shapes"]) { _ = g.save() }   // keep the meshes now
        return g
    }

    static func hasUnstoredGroup(_ any: Any?) -> Bool {
        for s in any as? [[String: Any]] ?? [] where s["kind"] as? String == "group" {
            if s["meshId"] == nil || hasUnstoredGroup(s["children"]) { return true }
        }
        return false
    }

    @discardableResult public mutating func save() -> Bool {
        let a = shapes.indices.map { shapes[$0].plist() }
        let d: [String: Any] = ["version": 1, "shapes": a]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) else { return false }
        return (try? data.write(to: Self.file(name), options: .atomic)) != nil
    }

    public static func delete(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }

    public static func unusedName(_ base: String) -> String {
        let names = Set(savedNames())
        if !names.contains(base), !base.hasPrefix("Design") { return base }
        var i = 1
        while names.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    public static func rename(_ from: String, to: String) -> Bool {
        if from == to { return true }
        guard !FileManager.default.fileExists(atPath: file(to).path) else { return false }
        return (try? FileManager.default.moveItem(at: file(from), to: file(to))) != nil
    }

    /// The solid shapes' union as one binary STL, "<name> (design).stl" in Documents/PrintDeck. Ungrouped holes cut
    /// nothing; their number is returned. Hidden shapes are left out. Any thread.
    public func exportSTL(progress: (@Sendable (Float) -> Void)? = nil) throws -> (url: URL, looseHoles: Int) {
        let shown = shapes.filter { !$0.hidden }
        let solids = shown.filter { !$0.hole }
        let loose = shown.count - solids.count
        guard !solids.isEmpty else { throw DesignError("There are no solid shapes to slice.") }
        let tris: [Float]
        if solids.count == 1 { tris = solids[0].worldTriangles() }
        else {
            var cb: CSGProgress?
            if let progress { cb = { f, _, _ in progress(f) } }
            guard let r = DesignShape.combine(solids, progress: cb) else {
                throw DesignError("Couldn't combine the shapes.")
            }
            tris = r.tris
        }
        guard !tris.isEmpty else { throw DesignError("The design is empty.") }
        let url = DesignFiles.root.appendingPathComponent(DesignFiles.safe(name) + " (design).stl")
        try ModelFile.writeSTL(tris, to: url)
        return (url, loose)
    }
}

// MARK: - STL, OBJ and 3MF

public enum ModelFile {
    /// The kinds of model that can be opened, by their file name extensions.
    public static let extensions = ["stl", "obj", "3mf"]
    public static func isModel(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// Triangles (9 floats each, mm) from an STL (binary or ASCII), OBJ or 3MF file.
    public static func read(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        // Going by what it is: a download can have lost its name.
        if is3MF(data) || url.pathExtension.lowercased() == "3mf" { return try ThreeMF.read(data) }
        if url.pathExtension.lowercased() == "obj" { return try readOBJ(data) }
        return try readSTL(data)
    }

    /// Whether it is a zip, which of the models only 3MF is.
    public static func is3MF(_ d: Data) -> Bool { ZipArchive.isZip(d) }

    public static func readSTL(_ d: Data) throws -> [Float] {
        if d.count >= 84 {
            let n = Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) })
            if n > 0, d.count == 84 + n * 50 {   // binary
                return d.withUnsafeBytes { raw in
                    var out = [Float](repeating: 0, count: n * 9)
                    for i in 0..<n {
                        for k in 0..<9 { out[i * 9 + k] = raw.loadUnaligned(fromByteOffset: 84 + i * 50 + 12 + k * 4, as: Float.self) }
                    }
                    return out
                }
            }
        }
        // ASCII: every "vertex x y z"
        var out: [Float] = []
        let text = String(decoding: d, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count == 4, parts[0] == "vertex", let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                out += [x, y, z]
            }
        }
        out.removeLast(out.count % 9)
        guard !out.isEmpty else { throw DesignError("No triangles found in the STL file.") }
        return out
    }

    /// v and f lines (polygons fanned; "v/vt/vn" and negative indexes allowed).
    public static func readOBJ(_ d: Data) throws -> [Float] {
        var v: [Float] = [], out: [Float] = []
        let text = String(decoding: d, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            if head == "v", parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                v += [x, y, z]
            } else if head == "f" {
                let nv = v.count / 3
                let idx = parts.dropFirst().compactMap { p -> Int? in
                    guard let k = Int(p.split(separator: "/").first ?? "") else { return nil }
                    return (k < 0 ? nv + k + 1 : k) - 1
                }
                guard idx.count >= 3 else { continue }
                for i in 1..<(idx.count - 1) {
                    let tri = [idx[0], idx[i], idx[i + 1]]
                    guard tri.allSatisfy({ $0 >= 0 && $0 < nv }) else { continue }
                    for k in tri { out += [v[k * 3], v[k * 3 + 1], v[k * 3 + 2]] }
                }
            }
        }
        guard !out.isEmpty else { throw DesignError("No faces found in the OBJ file.") }
        return out
    }

    public static func writeSTL(_ tris: [Float], to url: URL) throws {
        let n = tris.count / 9
        var d = Data(count: 80)
        withUnsafeBytes(of: UInt32(n)) { d.append(contentsOf: $0) }
        d.reserveCapacity(84 + n * 50)
        for i in 0..<n {
            let t = Array(tris[(i * 9)..<(i * 9 + 9)])
            let a = Vec3(t[0], t[1], t[2]), b = Vec3(t[3], t[4], t[5]), c = Vec3(t[6], t[7], t[8])
            var nr = (b - a).cross(c - a)
            let l = nr.length
            nr = l > 0 ? nr * (1 / l) : Vec3(0, 0, 1)
            for f in [nr.x, nr.y, nr.z] + t { withUnsafeBytes(of: f) { d.append(contentsOf: $0) } }
            d.append(contentsOf: [0, 0])
        }
        try d.write(to: url, options: .atomic)
    }
}
