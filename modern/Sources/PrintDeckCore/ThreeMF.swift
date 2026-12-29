import Foundation

/// 3MF models: a zip of XML, as Claude 3D Builds, OrcaSlicer, ElegooSlicer and most CAD programs write it. Everything on
/// its plate comes in as one set of triangles, in mm with Z up. Colours aren't read.
enum ThreeMF {
    /// Most a file inside may unpack to, and most triangles it may make: a small zip can hold a huge one.
    private static let maxUnpacked = 300_000_000
    private static let maxFloats = 2_000_000 * 9
    /// Parts inside parts inside parts…
    private static let maxDepth = 8
    private static let maxParts = 20_000

    static let damaged = DesignError("That 3MF file is damaged, or isn't a 3MF.")
    static let empty = DesignError("That 3MF has no shapes in it that PrintDeck can read.")
    static let tooBig = DesignError("That 3MF is too detailed to open here.")

    static func read(_ d: Data) throws -> [Float] {
        guard let zip = ZipArchive(d) else { throw damaged }
        // The package says which of its files is the model.
        var start = "/3D/3dmodel.model"
        if let rels = try text(zip, "_rels/.rels") {
            rels.withUnsafeBufferPointer { b in
                var x = Tags(b)
                while let t = x.next() {
                    if t.isNamed("Relationship"), t.string("Type")?.hasSuffix("/3dmodel") == true, let to = t.string("Target") { start = full(to) }
                }
            }
        }
        var package = Package()
        guard let main = try text(zip, start) else { throw damaged }
        let (plate, mm) = try package.add(main, path: start)
        // Slicers keep each object's shape in a file of its own.
        var done: Set<String> = [start]
        for path in plate.map(\.path) + package.things.flatMap({ $0.parts.map(\.path) }) where done.insert(path).inserted {
            guard done.count <= 500 else { throw tooBig }
            guard let more = try text(zip, path) else { throw damaged }
            _ = try package.add(more, path: path)
        }
        if let marks = try text(zip, "Metadata/model_settings.config") { package.leaveOut(marks) }
        var out: [Float] = [], left = maxParts
        // Everything in the package is in its unit, the moves too.
        for p in plate { try package.gather(p, p.to.map { $0 * mm }, 0, &left, &out) }
        guard !out.isEmpty else { throw empty }
        return out
    }

    private static func text(_ zip: ZipArchive, _ name: String) throws -> [UInt8]? {
        guard let e = zip.entry(name) else { return nil }
        guard e.fullSize <= maxUnpacked else { throw tooBig }
        guard let t = zip.contents(e) else { throw damaged }
        return t
    }

    private static func full(_ path: String) -> String { path.hasPrefix("/") ? path : "/" + path }

    /// Something placed on the plate or in an object: three rows that turn and size it, then the move.
    private struct Part { var path: String, id: String, to: [Double] }

    /// An object: its own triangles, or the parts it's made of.
    private struct Thing {
        var id: String, printed: Bool
        var points: [Float] = [], corners: [UInt32] = []
        var parts: [Part] = []
    }

    private struct Package {
        var things: [Thing] = []
        private var index: [String: Int] = [:]
        private var unprinted: Set<String> = []

        /// Reads one model file: its objects, what it puts on the plate, and its unit in mm.
        mutating func add(_ xml: [UInt8], path: String) throws -> (plate: [Part], mm: Double) {
            var plate: [Part] = [], mm = 1.0
            var thing: Thing?
            func close(_ t: Thing?, _ s: inout Package) {
                guard let t else { return }
                let key = path + "\u{0}" + t.id
                if s.index[key] == nil { s.index[key] = s.things.count }
                s.things.append(t)
            }
            try xml.withUnsafeBufferPointer { b in
                var x = Tags(b)
                while let t = x.next() {
                    if t.closes {
                        if t.isNamed("object") { close(thing, &self); thing = nil }
                    } else if t.isNamed("vertex") {
                        guard let px = t.number("x"), let py = t.number("y"), let pz = t.number("z") else { throw damaged }
                        thing?.points.append(Float(px))
                        thing?.points.append(Float(py))
                        thing?.points.append(Float(pz))
                    } else if t.isNamed("triangle") {
                        guard thing != nil else { continue }
                        let n = Double(thing!.points.count / 3)
                        for v in ["v1", "v2", "v3"] as [StaticString] {
                            guard let i = t.number(v), i >= 0, i < n else { throw damaged }
                            thing!.corners.append(UInt32(i))
                        }
                        if thing!.corners.count > maxFloats / 3 { throw tooBig }
                    } else if t.isNamed("object") {
                        close(thing, &self)
                        let kind = t.string("type")
                        thing = Thing(id: t.string("id") ?? "", printed: kind != "support" && kind != "solidsupport" && kind != "surface")
                        if t.whole { close(thing, &self); thing = nil }
                    } else if t.isNamed("component") || t.isNamed("item") {
                        guard let to = matrix(t.string("transform") ?? "") else { throw damaged }
                        let p = Part(path: t.string("path").map(full) ?? path, id: t.string("objectid") ?? "", to: to)
                        if t.isNamed("item") {
                            if t.string("printable") != "0" { plate.append(p) }
                        } else { thing?.parts.append(p) }
                    } else if t.isNamed("model") {
                        mm = ["micron": 0.001, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][t.string("unit") ?? ""] ?? 1
                    }
                }
            }
            close(thing, &self)
            return (plate, mm)
        }

        /// Marks the parts that OrcaSlicer and ElegooSlicer keep in the file but don't print: modifiers and support blockers.
        mutating func leaveOut(_ xml: [UInt8]) {
            xml.withUnsafeBufferPointer { b in
                var x = Tags(b), of = ""
                while let t = x.next() {
                    if t.closes { continue }
                    if t.isNamed("object") { of = t.string("id") ?? "" }
                    if t.isNamed("part"), let kind = t.string("subtype"), kind != "normal_part" { unprinted.insert(of + "/" + (t.string("id") ?? "")) }
                }
            }
        }

        /// Adds what `p` stands for to `out`, placed by `to`.
        func gather(_ p: Part, _ to: [Double], _ depth: Int, _ left: inout Int, _ out: inout [Float]) throws {
            guard depth <= maxDepth, left > 0 else { throw damaged }
            left -= 1
            guard let i = index[p.path + "\u{0}" + p.id] else { throw damaged }
            let o = things[i]
            guard o.printed else { return }
            guard out.count + o.corners.count * 3 <= maxFloats else { throw tooBig }
            // Turned inside out by a mirror, so its triangles go the other way round.
            let turned = to[0] * (to[4] * to[8] - to[5] * to[7]) - to[1] * (to[3] * to[8] - to[5] * to[6]) + to[2] * (to[3] * to[7] - to[4] * to[6]) < 0
            for t in stride(from: 0, to: o.corners.count - 2, by: 3) {
                for k in turned ? [0, 2, 1] : [0, 1, 2] {
                    let q = Int(o.corners[t + k]) * 3
                    let x = Double(o.points[q]), y = Double(o.points[q + 1]), z = Double(o.points[q + 2])
                    for c in 0..<3 {
                        let v = Float(x * to[c] + y * to[3 + c] + z * to[6 + c] + to[9 + c])
                        guard abs(v) < 1e6 else { throw damaged }
                        out.append(v)
                    }
                }
            }
            for c in o.parts where !unprinted.contains(o.id + "/" + c.id) {
                try gather(c, ThreeMF.after(c.to, to), depth + 1, &left, &out)
            }
        }
    }

    private static func matrix(_ s: String) -> [Double]? {
        let w = s.split(whereSeparator: \.isWhitespace)
        if w.isEmpty { return [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0] }
        let m = w.compactMap { Double($0) }.filter { abs($0) < 1e9 }
        return w.count == 12 && m.count == 12 ? m : nil
    }

    /// First `a`, then `b`.
    private static func after(_ a: [Double], _ b: [Double]) -> [Double] {
        var o = [Double](repeating: 0, count: 12)
        for r in 0..<4 {
            for c in 0..<3 { o[r * 3 + c] = a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c] + (r == 3 ? b[9 + c] : 0) }
        }
        return o
    }
}

/// The tags of an XML file, one after another. `XMLParser` makes strings and a dictionary for every one, which takes
/// seconds and much memory with a model's hundreds of thousands.
private struct Tags {
    private let b: UnsafeBufferPointer<UInt8>
    private var at = 0

    init(_ b: UnsafeBufferPointer<UInt8>) { self.b = b }

    struct Tag {
        fileprivate let b: UnsafeBufferPointer<UInt8>
        /// Its name without a prefix is name..<stop, and its attributes stop..<end.
        fileprivate var name = 0, stop = 0, end = 0
        /// `</name>`, and `<name/>`.
        var closes = false, whole = false

        func isNamed(_ s: StaticString) -> Bool { same(name, stop, s) }

        private func same(_ from: Int, _ to: Int, _ s: StaticString) -> Bool {
            guard to - from == s.utf8CodeUnitCount else { return false }
            for i in 0..<(to - from) where b[from + i] != s.utf8Start[i] { return false }
            return true
        }

        /// Where an attribute's value is, whatever its prefix (`path` finds `p:path`).
        private func value(_ s: StaticString) -> Range<Int>? {
            var i = stop
            while i < end {
                while i < end, b[i] <= 32 || b[i] == UInt8(ascii: "/") { i += 1 }
                var from = i
                while i < end, b[i] > 32, b[i] != UInt8(ascii: "=") { if b[i] == UInt8(ascii: ":") { from = i + 1 }; i += 1 }
                let to = i
                while i < end, b[i] != UInt8(ascii: "\""), b[i] != UInt8(ascii: "'") { i += 1 }
                guard i < end else { return nil }
                let quote = b[i]
                i += 1
                let start = i
                while i < end, b[i] != quote { i += 1 }
                if same(from, to, s) { return start..<i }
                i += 1
            }
            return nil
        }

        func string(_ s: StaticString) -> String? {
            guard let r = value(s) else { return nil }
            let t = String(decoding: b[r], as: UTF8.self)
            guard t.contains("&") else { return t }
            return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")].reduce(t) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }

        func number(_ s: StaticString) -> Double? {
            guard let r = value(s), !r.isEmpty, r.upperBound < b.count else { return nil }
            // It stops at the closing quote at the latest.
            return b.baseAddress!.withMemoryRebound(to: CChar.self, capacity: b.count) { p in
                var stopped: UnsafeMutablePointer<CChar>?
                let v = strtod(p + r.lowerBound, &stopped)
                guard let stopped, UnsafePointer(stopped) > p + r.lowerBound, v.isFinite, abs(v) < 1e9 else { return nil }
                return v
            }
        }
    }

    mutating func next() -> Tag? {
        let n = b.count
        while true {
            while at < n, b[at] != UInt8(ascii: "<") { at += 1 }
            guard at + 1 < n else { return nil }
            at += 1
            if at + 3 <= n, b[at] == UInt8(ascii: "!"), b[at + 1] == UInt8(ascii: "-"), b[at + 2] == UInt8(ascii: "-") {
                at += 3
                while at + 3 <= n, !(b[at] == UInt8(ascii: "-") && b[at + 1] == UInt8(ascii: "-") && b[at + 2] == UInt8(ascii: ">")) { at += 1 }
                continue
            }
            var t = Tag(b: b)
            if b[at] == UInt8(ascii: "/") { t.closes = true; at += 1 }
            t.name = at
            while at < n, b[at] > 32, b[at] != UInt8(ascii: ">"), b[at] != UInt8(ascii: "/") { if b[at] == UInt8(ascii: ":") { t.name = at + 1 }; at += 1 }
            t.stop = at
            var quote: UInt8 = 0
            while at < n {
                let c = b[at]
                if quote != 0 { if c == quote { quote = 0 } }
                else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") { quote = c }
                else if c == UInt8(ascii: ">") { break }
                at += 1
            }
            guard at < n else { return nil }
            t.whole = b[at - 1] == UInt8(ascii: "/")
            t.end = at
            at += 1
            return t
        }
    }
}
