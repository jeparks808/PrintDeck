import Foundation

// Shape generators for the Design page (Tinkercad's "Shape Generators"): stars, hearts, twisted prisms, springs and
// bent pipes, made in Swift; and flat outlines (text from the app's fonts) extruded into solids.
// Meshes are triangles in mm, wound counter-clockwise seen from outside, and closed.

// Small vector helpers (simd's functions aren't on Linux).
@inline(__always) func dist2(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { let d = a - b; return d.x * d.x + d.y * d.y }
@inline(__always) func dot3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inline(__always) func cross3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inline(__always) func norm3(_ a: SIMD3<Float>) -> SIMD3<Float> { let l = dot3(a, a).squareRoot(); return l > 0 ? a / l : a }

/// Closed 2D outlines → triangles. Outlines can come in any direction; one inside another is a hole (and one inside
/// that a solid again), as a font draws "O" or "8".
public enum Polygon2D {
    public typealias P = SIMD2<Float>

    static func cross(_ a: P, _ b: P) -> Float { a.x * b.y - a.y * b.x }

    public static func area(_ c: [P]) -> Float {
        var a: Float = 0
        for i in c.indices { a += cross(c[i], c[(i + 1) % c.count]) }
        return a / 2
    }

    static func inside(_ p: P, _ c: [P]) -> Bool {
        var r = false
        var j = c.count - 1
        for i in c.indices {
            let a = c[i], b = c[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { r.toggle() }
            j = i
        }
        return r
    }

    /// Drops repeated points (and the closing copy of the first).
    static func clean(_ c: [P]) -> [P] {
        var out: [P] = []
        for p in c where out.last.map({ dist2($0, p) > 1e-10 }) ?? true { out.append(p) }
        while out.count > 1, dist2(out[0], out[out.count - 1]) <= 1e-10 { out.removeLast() }
        return out
    }

    /// Outlines grouped as solids with their holes: solids counter-clockwise, holes clockwise.
    public static func nest(_ contours: [[P]]) -> [(outer: [P], holes: [[P]])] {
        let cs = contours.map(clean).filter { $0.count >= 3 && abs(area($0)) > 1e-6 }
        var depth = [Int](repeating: 0, count: cs.count), parent = [Int](repeating: -1, count: cs.count)
        for i in cs.indices {
            var best: Float = .infinity
            for j in cs.indices where j != i && inside(cs[i][0], cs[j]) {
                depth[i] += 1
                let a = abs(area(cs[j]))
                if a < best { best = a; parent[i] = j }
            }
        }
        var slot: [Int: Int] = [:]
        var out: [(outer: [P], holes: [[P]])] = []
        for i in cs.indices where depth[i] % 2 == 0 {
            slot[i] = out.count
            out.append((area(cs[i]) > 0 ? cs[i] : cs[i].reversed(), []))
        }
        for i in cs.indices where depth[i] % 2 == 1 {
            guard let k = slot[parent[i]] else { continue }
            out[k].holes.append(area(cs[i]) < 0 ? cs[i] : cs[i].reversed())
        }
        return out
    }

    static func segmentsCross(_ a: P, _ b: P, _ c: P, _ d: P) -> Bool {
        let d1 = cross(b - a, c - a), d2 = cross(b - a, d - a), d3 = cross(d - c, a - c), d4 = cross(d - c, b - c)
        return ((d1 > 1e-9 && d2 < -1e-9) || (d1 < -1e-9 && d2 > 1e-9)) && ((d3 > 1e-9 && d4 < -1e-9) || (d3 < -1e-9 && d4 > 1e-9))
    }

    /// One outline: each hole joined to the solid by a cut, so ear clipping sees a single loop.
    static func bridge(_ outer: [P], _ holes: [[P]]) -> [P] {
        var poly = outer
        var rest = holes.sorted { ($0.map(\.x).max() ?? 0) > ($1.map(\.x).max() ?? 0) }
        while !rest.isEmpty {
            let h = rest.removeFirst()
            let mi = h.indices.max { h[$0].x < h[$1].x }!
            let m = h[mi]
            func blocked(_ v: P) -> Bool {
                for loop in [poly, h] + rest {
                    for i in loop.indices {
                        let a = loop[i], b = loop[(i + 1) % loop.count]
                        if a == v || b == v || a == m || b == m { continue }
                        if segmentsCross(m, v, a, b) { return true }
                    }
                }
                return false
            }
            var best = -1
            var bestD = Float.infinity
            for pass in 0..<2 {   // prefer vertices to the right (as earcut does), then anything visible
                for (i, v) in poly.enumerated() where pass == 1 || v.x >= m.x {
                    let d = dist2(v, m)
                    if d < bestD, !blocked(v) { bestD = d; best = i }
                }
                if best >= 0 { break }
            }
            if best < 0 { best = poly.indices.min(by: { dist2(poly[$0], m) < dist2(poly[$1], m) })! }
            var loop = Array(poly[0...best])
            loop += h[mi...] + h[..<mi]
            loop += [m, poly[best]]
            loop += poly[(best + 1)...]
            poly = loop
        }
        return poly
    }

    static func inTriangle(_ p: P, _ a: P, _ b: P, _ c: P) -> Bool {
        cross(b - a, p - a) >= -1e-9 && cross(c - b, p - b) >= -1e-9 && cross(a - c, p - c) >= -1e-9
    }

    /// Ear clipping of one counter-clockwise loop (it may touch itself at bridge cuts). Triangles as point triples.
    static func earClip(_ pts: [P]) -> [P] {
        var idx = Array(pts.indices)
        var out: [P] = []
        var k = 0, misses = 0
        while idx.count > 3 {
            let n = idx.count
            let ia = idx[(k + n - 1) % n], ib = idx[k % n], ic = idx[(k + 1) % n]
            let a = pts[ia], b = pts[ib], c = pts[ic]
            let turn = cross(b - a, c - b)
            var ear = turn > 1e-12
            if ear {
                for j in idx where j != ia && j != ib && j != ic {
                    let p = pts[j]
                    if p == a || p == b || p == c { continue }
                    if inTriangle(p, a, b, c) { ear = false; break }
                }
            }
            if ear || abs(turn) <= 1e-12 || misses > n {   // an ear, a straight run, or stuck: take it
                if abs(turn) > 1e-12 { out += [a, b, c] }
                idx.remove(at: k % n)
                misses = 0
                k = max(0, (k % n) - 1)
            } else {
                k = (k + 1) % n
                misses += 1
            }
        }
        if idx.count == 3, cross(pts[idx[1]] - pts[idx[0]], pts[idx[2]] - pts[idx[1]]) > 1e-12 {
            out += [pts[idx[0]], pts[idx[1]], pts[idx[2]]]
        }
        return out
    }

    /// Triangles covering the outlines (holes left out), counter-clockwise.
    public static func triangulate(_ contours: [[P]]) -> [P] {
        nest(contours).flatMap { earClip(bridge($0.outer, $0.holes)) }
    }

    /// The outlines as a solid `height` mm tall, standing on z = 0.
    public static func extrude(_ contours: [[P]], height h: Float) -> [Float] {
        var t: [Float] = []
        func put(_ p: P, _ z: Float) { t += [p.x, p.y, z] }
        for (outer, holes) in nest(contours) {
            let tri = earClip(bridge(outer, holes))
            var i = 0
            while i + 2 < tri.count {
                put(tri[i], h); put(tri[i + 1], h); put(tri[i + 2], h)   // top, facing up
                put(tri[i], 0); put(tri[i + 2], 0); put(tri[i + 1], 0)   // bottom, facing down
                i += 3
            }
            for ring in [outer] + holes {   // walls: the solid is on the left of every edge
                for j in ring.indices {
                    let p = ring[j], q = ring[(j + 1) % ring.count]
                    put(p, 0); put(q, 0); put(q, h)
                    put(p, 0); put(q, h); put(p, h)
                }
            }
        }
        return t
    }
}

public enum Generators {
    public static let types = ["star", "heart", "twist", "spring", "pipe"]

    static func title(_ t: String) -> String? {
        ["star": "Star", "heart": "Heart", "twist": "Twisted prism", "spring": "Spring", "pipe": "Bent pipe"][t]
    }

    static func spec(_ t: String) -> [DesignParts.Param]? {
        typealias D = DesignParts
        switch t {
        case "star": return [D.num("points", "Points", 3, 24, 1, ""), D.num("diameter", "Diameter", 2, 256, 1),
                             D.num("inner", "Inner", 10, 95, 5, "%"), D.num("height", "Height", 0.4, 200, 0.5)]
        case "heart": return [D.num("width", "Width", 4, 256, 1), D.num("height", "Height", 0.4, 200, 0.5)]
        case "twist": return [D.num("sides", "Sides", 3, 24, 1, ""), D.num("diameter", "Diameter", 2, 256, 1),
                              D.num("height", "Height", 1, 256, 1), D.num("twist", "Twist", -720, 720, 15, "°"),
                              D.num("top", "Top size", 10, 200, 5, "%")]
        case "spring": return [D.num("diameter", "Coil Ø", 3, 200, 1), D.num("wire", "Wire Ø", 0.4, 20, 0.2),
                               D.num("turns", "Turns", 0.5, 40, 0.5, ""), D.num("pitch", "Pitch", 0.6, 60, 0.5)]
        case "pipe": return [D.num("bend", "Bend radius", 2, 200, 1), D.num("diameter", "Pipe Ø", 1, 100, 0.5),
                             D.num("wall", "Wall (0 solid)", 0, 20, 0.2), D.num("angle", "Angle", 10, 360, 5, "°")]
        default: return nil
        }
    }

    static func stock(_ t: String) -> [String: Double]? {
        switch t {
        case "star": return ["points": 5, "diameter": 40, "inner": 45, "height": 5]
        case "heart": return ["width": 40, "height": 5]
        case "twist": return ["sides": 6, "diameter": 30, "height": 40, "twist": 90, "top": 100]
        case "spring": return ["diameter": 20, "wire": 2, "turns": 5, "pitch": 5]
        case "pipe": return ["bend": 20, "diameter": 10, "wall": 1.5, "angle": 90]
        default: return nil
        }
    }

    static func describe(_ t: String, _ p: [String: Double]) -> String? {
        let g = DesignParts.g, v = DesignParts.v, i = DesignParts.i
        switch t {
        case "star": return "\(i(p, "points"))-point star, Ø\(g(v(p, "diameter"))) mm"
        case "heart": return "Heart, \(g(v(p, "width"))) mm wide"
        case "twist": return "\(i(p, "sides"))-sided prism, \(g(v(p, "twist")))° twist"
        case "spring": return "Spring Ø\(g(v(p, "diameter"))) mm, \(g(v(p, "turns"))) turns"
        case "pipe": return "Ø\(g(v(p, "diameter"))) mm pipe, \(g(v(p, "angle")))° bend"
        default: return nil
        }
    }

    static func make(_ t: String, _ p: [String: Double]) -> [Float]? {
        let f = { (k: String) in Float(DesignParts.v(p, k)) }
        switch t {
        case "star":
            let n = max(3, min(24, Int(f("points").rounded()))), R = f("diameter") / 2, r = R * max(0.1, min(0.95, f("inner") / 100))
            let c = (0..<(2 * n)).map { k -> SIMD2<Float> in
                let a = Float.pi / 2 + Float(k) * .pi / Float(n), rr = k % 2 == 0 ? R : r
                return SIMD2(rr * cos(a), rr * sin(a))
            }
            return Polygon2D.extrude([c], height: max(0.2, f("height")))
        case "heart":
            var c: [SIMD2<Float>] = []
            for k in 0..<120 {
                let a = 2 * Float.pi * Float(k) / 120, s = sin(a)
                c.append(SIMD2(16 * s * s * s, 13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)))
            }
            let k = max(2, f("width")) / 32
            return Polygon2D.extrude([c.map { $0 * k }], height: max(0.2, f("height")))
        case "twist": return twist(sides: Int(f("sides").rounded()), r: f("diameter") / 2, h: f("height"), twist: f("twist"), top: f("top") / 100)
        case "spring":
            let wire = max(0.4, f("wire"))
            return spring(R: max(wire, f("diameter") / 2 - wire / 2), r: wire / 2, turns: max(0.5, f("turns")), pitch: max(wire + 0.2, f("pitch")))
        case "pipe":
            let r = max(0.5, f("diameter") / 2)
            return pipe(R: max(r + 0.5, f("bend")), r: r, wall: min(f("wall"), r - 0.2), angle: max(10, min(360, f("angle"))))
        default: return nil
        }
    }

    // MARK: Builders

    static func twist(sides: Int, r: Float, h: Float, twist: Float, top: Float) -> [Float] {
        let n = max(3, min(24, sides)), layers = max(1, Int(abs(twist) / 3))
        var rings: [[SIMD3<Float>]] = []
        for l in 0...layers {
            let f = Float(l) / Float(layers), rr = r * (1 + (max(0.1, top) - 1) * f), a0 = twist * f * .pi / 180
            rings.append((0..<n).map { k in
                let a = a0 + 2 * .pi * Float(k) / Float(n)
                return SIMD3(rr * cos(a), rr * sin(a), h * f)
            })
        }
        var t: [Float] = []
        func put(_ ps: SIMD3<Float>...) { for p in ps { t += [p.x, p.y, p.z] } }
        for l in 0..<layers {
            let a = rings[l], b = rings[l + 1]
            for k in 0..<n {
                let k1 = (k + 1) % n
                put(a[k], a[k1], b[k1]); put(a[k], b[k1], b[k])
            }
        }
        let bot = SIMD3<Float>(0, 0, 0), top = SIMD3<Float>(0, 0, h)
        for k in 0..<n {
            let k1 = (k + 1) % n
            put(bot, rings[0][k1], rings[0][k])
            put(top, rings[layers][k], rings[layers][k1])
        }
        return t
    }

    /// A tube swept along a path: rings of `sides` points, each around a path point in its (n, b) plane.
    /// `inner`: a second, inner wall (a hollow pipe) of that radius; ends are capped.
    static func sweep(_ path: [SIMD3<Float>], frames: [(SIMD3<Float>, SIMD3<Float>)], r: Float, inner: Float? = nil, sides: Int = 16) -> [Float] {
        func ring(_ i: Int, _ rad: Float) -> [SIMD3<Float>] {
            let (n, b) = frames[i]
            return (0..<sides).map { k in let a = 2 * Float.pi * Float(k) / Float(sides); return path[i] + (n * cos(a) + b * sin(a)) * rad }
        }
        let outer = path.indices.map { ring($0, r) }
        let inn = inner.map { ri in path.indices.map { ring($0, ri) } }
        var t: [Float] = []
        func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, facing want: SIMD3<Float>) {
            let nrm = cross3(b - a, c - a)
            for p in dot3(nrm, want) >= 0 ? [a, b, c] : [a, c, b] { t += [p.x, p.y, p.z] }
        }
        for i in 0..<(path.count - 1) {
            for k in 0..<sides {
                let k1 = (k + 1) % sides
                let o = outer
                tri(o[i][k], o[i][k1], o[i + 1][k1], facing: o[i][k] - path[i])
                tri(o[i][k], o[i + 1][k1], o[i + 1][k], facing: o[i][k] - path[i])
                if let w = inn {
                    tri(w[i][k], w[i][k1], w[i + 1][k1], facing: path[i] - w[i][k])
                    tri(w[i][k], w[i + 1][k1], w[i + 1][k], facing: path[i] - w[i][k])
                }
            }
        }
        let last = path.count - 1
        for (i, out) in [(0, path[0] - path[1]), (last, path[last] - path[last - 1])] {
            for k in 0..<sides {
                let k1 = (k + 1) % sides
                if let w = inn {
                    tri(outer[i][k], outer[i][k1], w[i][k1], facing: out)
                    tri(outer[i][k], w[i][k1], w[i][k], facing: out)
                } else {
                    tri(path[i], outer[i][k], outer[i][k1], facing: out)
                }
            }
        }
        return t
    }

    static func spring(R: Float, r: Float, turns: Float, pitch: Float) -> [Float] {
        let steps = max(8, Int(turns * 36))
        var path: [SIMD3<Float>] = [], frames: [(SIMD3<Float>, SIMD3<Float>)] = []
        let rise = pitch / (2 * .pi)
        for s in 0...steps {
            let a = 2 * .pi * turns * Float(s) / Float(steps)
            path.append(SIMD3(R * cos(a), R * sin(a), r + rise * a))
            let tangent = norm3(SIMD3(-R * sin(a), R * cos(a), rise))
            let n = SIMD3<Float>(cos(a), sin(a), 0)
            frames.append((n, norm3(cross3(tangent, n))))
        }
        return sweep(path, frames: frames, r: r, sides: 12)
    }

    static func pipe(R: Float, r: Float, wall: Float, angle: Float) -> [Float] {
        let full = angle >= 359.9
        let steps = max(4, Int(angle / 5))
        var path: [SIMD3<Float>] = [], frames: [(SIMD3<Float>, SIMD3<Float>)] = []
        let sweepAngle = (full ? 359.0 : angle) * .pi / 180
        for s in 0...steps {
            let a = sweepAngle * Float(s) / Float(steps)
            path.append(SIMD3(R * cos(a), R * sin(a), r))
            frames.append((SIMD3(cos(a), sin(a), 0), SIMD3(0, 0, 1)))
        }
        return sweep(path, frames: frames, r: r, inner: wall > 0.1 ? r - wall : nil, sides: 20)
    }
}

extension DesignParts {
    /// Fonts' outlines for Letters & numbers, supplied by the app (CoreText): text, font name, letter height in mm
    /// → closed outlines in mm. Nil on Linux.
    nonisolated(unsafe) public static var textOutlines: ((_ text: String, _ font: String, _ size: Float) -> [[SIMD2<Float>]])?

    /// Text as a solid, `depth` mm thick. Nil when there's no font support or nothing to draw.
    public static func text(_ s: String, font: String, size: Float, depth: Float) -> [Float]? {
        guard let outlines = textOutlines?(s, font, size), !outlines.isEmpty else { return nil }
        let t = Polygon2D.extrude(outlines, height: max(0.2, depth))
        return t.isEmpty ? nil : t
    }
}
