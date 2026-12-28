import Foundation

/// A `Toolpath` as something to draw: a solid bead per segment (top and both sides, so light gives it depth), or plain
/// lines when the file is too big for that. Every segment takes the same number of vertices and indices, and the
/// indices count up from the first segment, so any run of segments is a slice of the vertices with the start of the
/// indices.
///
/// Positions are in scene axes: x right, y up (the print's height), z toward the viewer (the bed's front), with the
/// bed's centre at 0.
public struct ToolpathMesh: Sendable {
    /// Above this many segments (about 75 MB of vertices) the mesh is plain lines.
    public static let maxSolidSegments = 150_000

    public let solid: Bool
    public var verticesPerSegment: Int { solid ? 12 : 2 }
    public var indicesPerSegment: Int { solid ? 18 : 2 }
    /// x y z per vertex.
    public private(set) var positions: [Float] = []
    /// x y z per vertex; empty for lines.
    public private(set) var normals: [Float] = []
    public private(set) var indices: [UInt32] = []

    private let width: Float, half: Float

    /// - Parameters:
    ///   - width: how wide a bead is drawn, in mm; see `Toolpath.lineSpacing`.
    ///   - bed: the bed's size, in mm.
    public init(_ tp: Toolpath, width: Float, bed: Float = Float(CentauriPlate.printable),
                maxSolidSegments: Int = ToolpathMesh.maxSolidSegments) {
        let n = tp.segmentCount
        self.init(solid: n <= maxSolidSegments, width: width, bed: bed)
        positions.reserveCapacity(n * verticesPerSegment * 3)
        if solid { normals.reserveCapacity(n * verticesPerSegment * 3) }
        indices.reserveCapacity(n * indicesPerSegment)
        for l in 0..<tp.layerCount {
            let h = tp.layerHeight(l)
            for s in tp.layerStart[l]..<tp.layerStart[l + 1] {
                let p = s * 6
                add(tp.points[p], tp.points[p + 1], tp.points[p + 3], tp.points[p + 4], z: tp.points[p + 5], height: h)
            }
        }
    }

    /// Just the first part of segment `s`, up to where the playhead is: the line being laid down right now.
    public init?(_ tp: Toolpath, upTo head: ToolpathPlayhead, solid: Bool, width: Float,
                 bed: Float = Float(CentauriPlate.printable)) {
        guard head.along > 0, head.done < tp.segmentCount, let e = head.position(in: tp) else { return nil }
        self.init(solid: solid, width: width, bed: bed)
        let p = head.done * 6
        add(tp.points[p], tp.points[p + 1], e.x, e.y, z: e.z, height: tp.layerHeight(tp.layer(ofSegment: head.done)))
    }

    private init(solid: Bool, width: Float, bed: Float) {
        self.solid = solid
        self.width = width
        half = bed / 2
    }

    private mutating func add(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, z: Float, height: Float) {
        let first = UInt32(positions.count / 3)
        func vertex(_ x: Float, _ y: Float, _ z: Float) { positions += [x - half, z, half - y] }
        guard solid else {
            vertex(x0, y0, z)
            vertex(x1, y1, z)
            indices += [first, first + 1]
            return
        }
        var dx = x1 - x0, dy = y1 - y0
        let len = (dx * dx + dy * dy).squareRoot()
        if len > 1e-6 { dx /= len; dy /= len } else { dx = 1; dy = 0 }
        // A little past both ends, so corners close; `side` points to the left of the direction of travel.
        let ex = dx * width * 0.35, ey = dy * width * 0.35
        let ax = x0 - ex, ay = y0 - ey, bx = x1 + ex, by = y1 + ey
        let sx = -dy * width / 2, sy = dx * width / 2
        let low = z - height
        // Counterclockwise seen from outside: top, right side, left side.
        vertex(ax - sx, ay - sy, z); vertex(bx - sx, by - sy, z); vertex(bx + sx, by + sy, z); vertex(ax + sx, ay + sy, z)
        vertex(ax - sx, ay - sy, low); vertex(bx - sx, by - sy, low); vertex(bx - sx, by - sy, z); vertex(ax - sx, ay - sy, z)
        vertex(bx + sx, by + sy, low); vertex(ax + sx, ay + sy, low); vertex(ax + sx, ay + sy, z); vertex(bx + sx, by + sy, z)
        for _ in 0..<4 { normals += [0, 1, 0] }
        for _ in 0..<4 { normals += [dy, 0, dx] }
        for _ in 0..<4 { normals += [-dy, 0, -dx] }
        for f in 0..<UInt32(3) {
            let q = first + f * 4
            indices += [q, q + 1, q + 2, q, q + 2, q + 3]
        }
    }

    /// One colour per segment, repeated for each of its vertices (r g b, 0…1).
    public func colors(_ color: (Int) -> (Float, Float, Float)) -> [Float] {
        let n = indices.count / indicesPerSegment
        var out: [Float] = []
        out.reserveCapacity(n * verticesPerSegment * 3)
        for s in 0..<n {
            let c = color(s)
            for _ in 0..<verticesPerSegment { out.append(c.0); out.append(c.1); out.append(c.2) }
        }
        return out
    }
}

/// How far a toolpath is drawn: `done` whole segments, and `along` mm into the next one. `NozzleTracker` places it from
/// the machine's live position; for printers without one, `advance` moves it along the lines between their reports.
public struct ToolpathPlayhead: Sendable, Equatable {
    public private(set) var done: Int
    public private(set) var along: Float = 0

    public init(done: Int, along: Float = 0) {
        self.done = done
        self.along = along
    }

    /// Moves `mm` further along the lines (hops between them take no time), stopping after `target` segments.
    public mutating func advance(_ mm: Float, in tp: Toolpath, to target: Int) {
        let end = min(target, tp.segmentCount)
        guard done < end else { return }
        var left = along + max(0, mm)
        along = 0
        while done < end {
            let len = tp.length(done)
            if left < len { along = left; return }
            left -= len
            done += 1
        }
    }

    /// Millimetres of lines left to `target`.
    public func distance(to target: Int, in tp: Toolpath) -> Float {
        let end = min(target, tp.segmentCount)
        guard done < end else { return 0 }
        return max(0, (done..<end).reduce(Float(0)) { $0 + tp.length($1) } - along)
    }

    public func position(in tp: Toolpath) -> (x: Float, y: Float, z: Float)? {
        guard tp.segmentCount > 0 else { return nil }
        if done >= tp.segmentCount || (along <= 0 && done > 0) {   // the end of the last finished segment
            let p = (min(done, tp.segmentCount) - 1) * 6
            return (tp.points[p + 3], tp.points[p + 4], tp.points[p + 5])
        }
        let p = done * 6, len = tp.length(done), t = len > 0 ? min(1, along / len) : 0
        func mix(_ k: Int) -> Float { tp.points[p + k] + (tp.points[p + 3 + k] - tp.points[p + k]) * t }
        return (mix(0), mix(1), mix(2))
    }
}

extension Toolpath {
    /// A segment's length on the bed, in mm.
    public func length(_ s: Int) -> Float {
        let dx = points[s * 6 + 3] - points[s * 6], dy = points[s * 6 + 4] - points[s * 6 + 1]
        return (dx * dx + dy * dy).squareRoot()
    }

    /// How thick a layer is, from the heights of it and the one under it.
    public func layerHeight(_ l: Int) -> Float {
        min(0.6, max(0.05, layerZ[l] - (l > 0 ? layerZ[l - 1] : 0)))
    }

    /// How far apart the lines of solid areas are, in mm: how wide to draw them so there are no gaps. Measured
    /// between neighbouring long lines, since the file's own line widths aren't kept; 0.45 when there are none.
    public func lineSpacing() -> Float {
        var found: [Float] = []
        var last: Int?, lastLayer = -1
        for l in 0..<layerCount where found.count < 400 {
            for s in layerStart[l]..<layerStart[l + 1] {
                let type = lineType(s)
                guard type == .solidInfill || type == .topSurface, length(s) >= 5 else { continue }
                defer { last = s; lastLayer = l }
                guard let p = last, lastLayer == l else { continue }
                let a = p * 6, b = s * 6, la = length(p), lb = length(s)
                let ux = (points[a + 3] - points[a]) / la, uy = (points[a + 4] - points[a + 1]) / la
                let vx = (points[b + 3] - points[b]) / lb, vy = (points[b + 4] - points[b + 1]) / lb
                guard abs(ux * vy - uy * vx) < 0.02 else { continue }   // parallel, either way along
                let d = abs((points[b] - points[a]) * uy - (points[b + 1] - points[a + 1]) * ux)
                if d > 0.2, d < 1.5 { found.append(d) }
            }
        }
        guard found.count >= 5 else { return 0.45 }
        return found.sorted()[found.count / 2]
    }

    /// The outer walls of about `maxLayers` layers above `layer`, evenly spaced and with the top one: enough to show
    /// the shape still to be printed without hiding what is. All lines of those layers if the file names no walls.
    public func outline(above layer: Int, maxLayers: Int = 12) -> [Int] {
        let left = layerCount - 1 - layer
        guard left > 0, maxLayers > 0 else { return [] }
        let walls = lineTypesPresent.contains(.outerWall)
        let step = (left + maxLayers - 1) / maxLayers
        return stride(from: layerCount - 1, to: layer, by: -step).reversed().flatMap { l in
            (layerStart[l]..<layerStart[l + 1]).filter { !walls || lineType($0) == .outerWall || lineType($0) == .overhang }
        }
    }
}

/// Colours for following a print, r g b 0…1.
public enum FollowColors {
    /// Dark filament lifted to a grey that shows on the dark background; other colours as they are.
    public static func visible(_ c: (Float, Float, Float), minimum: Float = 0.4) -> (Float, Float, Float) {
        let lum = 0.3 * c.0 + 0.59 * c.1 + 0.11 * c.2
        guard lum < minimum else { return c }
        let l = minimum - lum
        return (min(1, c.0 + l), min(1, c.1 + l), min(1, c.2 + l))
    }

    /// Screen colour to the linear light that vertex colours are given in.
    public static func linear(_ c: (Float, Float, Float)) -> (Float, Float, Float) {
        (pow(c.0, 2.2), pow(c.1, 2.2), pow(c.2, 2.2))
    }

    /// The colour of the layer being printed: orange, or light blue when the filament itself is close to orange.
    public static func highlight(on c: (Float, Float, Float)) -> (Float, Float, Float) {
        let warm = c.0 > 0.7 && c.2 < 0.45 && c.1 < 0.8
        return warm ? (0.15, 0.8, 1) : (1, 0.5, 0.05)
    }
}
