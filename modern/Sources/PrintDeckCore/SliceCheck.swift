import Foundation

// The Slice page's checks: what the placed model looks like to a printer (overhangs, contact with the plate,
// slenderness), advice from rules and from Claude, speeds that follow the layer height, smart supports, and two
// beta simulations (strength and print success). Everything here is an estimate; the app labels the
// simulations "Beta — not to be fully trusted".

// MARK: - Model report

public struct MeshReport: Sendable {
    public var size = SIMD3<Float>(0, 0, 0)
    /// mm³ and the centre of mass (mm, placed frame: centred on x = y = 0, standing on z = 0).
    public var volume: Float = 0
    public var centroid = SIMD3<Float>(0, 0, 0)
    /// Area touching the plate (mm²) and the size of its footprint (the smaller and larger side, mm).
    public var baseArea: Float = 0
    public var baseShort: Float = 0, baseLong: Float = 0
    /// Area facing down more steeply than the support angle, above the plate (mm²); and nearly flat ceilings.
    public var overhangArea: Float = 0
    public var ceilingArea: Float = 0
    public var overhangLow: Float = 0, overhangHigh: Float = 0
    public var triangles = 0
    public var supportAngle: Float = 50

    /// Height over the footprint's short side.
    public var slenderness: Float { baseShort > 0 ? size.z / baseShort : (size.z > 0 ? 99 : 0) }

    public init() {}

    /// For Claude: the numbers, in words.
    public var summary: String {
        func f(_ v: Float) -> String { String(format: "%.1f", v) }
        return """
        Size \(f(size.x)) x \(f(size.y)) x \(f(size.z)) mm (x, y, z); volume \(f(volume / 1000)) cm³; \(triangles) triangles.
        Touching the plate: \(f(baseArea)) mm² (footprint \(f(baseShort)) x \(f(baseLong)) mm); height / footprint \(f(slenderness)).
        Centre of mass \(f(centroid.z)) mm up.
        Overhangs steeper than \(Int(supportAngle))° from vertical: \(f(overhangArea)) mm², of which nearly flat ceilings \(f(ceilingArea)) mm²\
        \(overhangArea > 0 ? ", from \(f(overhangLow)) to \(f(overhangHigh)) mm up" : "").
        """
    }
}

public enum SliceCheck {
    /// The placed model's report (any thread).
    public static func report(_ model: SliceModel, supportAngle: Double) -> MeshReport {
        report(model.placedTriangles(), supportAngle: Float(supportAngle))
    }

    public static func report(_ t: [Float], supportAngle: Float) -> MeshReport {
        var r = MeshReport()
        r.triangles = t.count / 9
        r.supportAngle = supportAngle
        guard r.triangles > 0 else { return r }
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        var bLo = SIMD2<Float>(repeating: .infinity), bHi = SIMD2<Float>(repeating: -.infinity)
        var vol: Float = 0, cx: Float = 0, cy: Float = 0, cz: Float = 0
        var oLo: Float = .infinity, oHi: Float = 0
        let limit = sin(supportAngle * .pi / 180)   // a face this far down from vertical (or more) needs support
        for f in 0..<r.triangles {
            let a = SIMD3(t[f * 9], t[f * 9 + 1], t[f * 9 + 2]), b = SIMD3(t[f * 9 + 3], t[f * 9 + 4], t[f * 9 + 5]),
                c = SIMD3(t[f * 9 + 6], t[f * 9 + 7], t[f * 9 + 8])
            lo = pointwiseMin(lo, pointwiseMin(a, pointwiseMin(b, c))); hi = pointwiseMax(hi, pointwiseMax(a, pointwiseMax(b, c)))
            let n = cross(b - a, c - a)
            let len = (n * n).sum().squareRoot()
            guard len > 0 else { continue }
            let area = len / 2, nz = n.z / len
            // Signed volume of the tetrahedron to the origin, and its centre.
            let v = (a * cross(b, c)).sum() / 6
            vol += v
            let m = (a + b + c) / 4
            cx += v * m.x; cy += v * m.y; cz += v * m.z
            let zMin = min(a.z, b.z, c.z), zMax = max(a.z, b.z, c.z)
            if nz < -0.98 && zMax < 0.05 {
                r.baseArea += area
                for p in [a, b, c] { bLo = pointwiseMin(bLo, SIMD2(p.x, p.y)); bHi = pointwiseMax(bHi, SIMD2(p.x, p.y)) }
            } else if -nz > limit && zMin > 0.3 {
                r.overhangArea += area
                if -nz > 0.985 { r.ceilingArea += area }
                oLo = min(oLo, zMin); oHi = max(oHi, zMax)
            }
        }
        r.size = hi - lo
        r.volume = abs(vol)
        if abs(vol) > 0 { r.centroid = SIMD3(cx, cy, cz) / vol }
        if r.baseArea > 0 { let d = bHi - bLo; r.baseShort = min(d.x, d.y); r.baseLong = max(d.x, d.y) }
        if r.overhangArea > 0 { r.overhangLow = oLo; r.overhangHigh = oHi }
        return r
    }

    @inline(__always) static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}

// MARK: - Advice

/// A suggested change (or a note when `key` is nil), from the rules or from Claude.
public struct SliceAdvice: Sendable, Identifiable, Equatable {
    public var key: String?
    public var value: Double?
    public var title: String
    public var why: String
    public var id: String { (key ?? "") + "|" + title }

    public init(key: String?, value: Double?, title: String, why: String) {
        self.key = key; self.value = value; self.title = title; self.why = why
    }

    /// "Brim loops: 8" style, from the setting's row.
    public static func describe(_ key: String, _ v: Double) -> String {
        guard let row = SliceSettings.row(key) else { return "\(key) → \(v)" }
        switch row.kind {
        case .toggle: return "\(row.title): \(v != 0 ? "on" : "off")"
        case .choice(let options, let values):
            let i = values.firstIndex { $0.double == v } ?? 0
            return "\(row.title): \(options[max(0, min(options.count - 1, i))])"
        case .number(_, _, _, let unit, let dec):
            return "\(row.title): \(String(format: "%.\(dec)f", v))\(unit.isEmpty ? "" : " " + unit)"
        case .slider(_, _, _, let unit):
            return "\(row.title): \(String(format: "%.0f", v))\(unit.isEmpty ? "" : " " + unit)"
        }
    }

    /// The value as the setting's row allows it (range, step or one of its choices); nil when it can't be set.
    public static func allowed(_ key: String, _ v: Double) -> Double? {
        guard SliceSettings.defaults[key]?.string == nil, let row = SliceSettings.row(key), v.isFinite else { return nil }
        switch row.kind {
        case .toggle: return v != 0 ? 1 : 0
        case .choice(_, let values):
            let nums = values.map(\.double)
            return nums.min { abs($0 - v) < abs($1 - v) }
        case .number(let lo, let hi, let step, _, _), .slider(let lo, let hi, let step, _):
            let c = max(lo, min(hi, v))
            return step > 0 ? max(lo, min(hi, ((c - lo) / step).rounded() * step + lo)) : c
        }
    }
}

public enum SliceAdvisor {
    /// Advice from rules of thumb (no network).
    public static func rules(_ r: MeshReport, _ s: [String: SliceValue]) -> [SliceAdvice] {
        func V(_ k: String) -> Double { s[k]?.double ?? 0 }
        let material = s["material"]?.string ?? "PLA"
        var out: [SliceAdvice] = []
        let supported = V("support") > 0 || V("smartSupports") > 0
        if r.overhangArea > 20 && !supported {
            out.append(SliceAdvice(key: "smartSupports", value: 1, title: "Turn on smart supports",
                why: String(format: "%.0f mm² faces down steeper than %d° (%.0f–%.0f mm up) and would print in the air.",
                            r.overhangArea, Int(r.supportAngle), r.overhangLow, r.overhangHigh)))
        } else if r.overhangArea < 1 && V("support") > 0 {
            out.append(SliceAdvice(key: "support", value: 0, title: "Turn support off",
                why: "Nothing overhangs past the support angle, so support would only waste filament and time."))
        }
        if r.ceilingArea > 400 && supported && V("supportGap") < 0.2 {
            out.append(SliceAdvice(key: "supportGap", value: 0.2, title: "Leave a bigger gap under flat ceilings",
                why: "Large flat ceilings sit on the support; a 0.2 mm gap peels off more easily."))
        }
        let tippy = r.slenderness > 4 || (r.baseArea < 150 && r.size.z > 40)
        if tippy && V("adhesion") < 2 {
            out.append(SliceAdvice(key: "adhesion", value: 2, title: "Add a brim",
                why: String(format: "It's %.0f mm tall on a %.0f mm² footprint (%.1f× as tall as wide); a brim keeps it from being knocked over.",
                            r.size.z, r.baseArea, r.slenderness)))
        }
        if ["ABS", "ASA", "PC", "PA"].contains(material) && r.baseLong > 80 && V("adhesion") < 2 {
            out.append(SliceAdvice(key: "adhesion", value: 2, title: "Add a brim against warping",
                why: "\(material) shrinks as it cools; a \(Int(r.baseLong)) mm long base tends to lift at the corners."))
        }
        if r.size.z > 60 && r.baseShort < 15 && V("minLayerTime") < 10 {
            out.append(SliceAdvice(key: "minLayerTime", value: 10, title: "Give thin towers time to cool",
                why: "Small layers high up wobble and sag when the next layer arrives too soon."))
        }
        if r.baseArea > 0 && r.baseArea < 40 && V("firstLayerSpeed") > 20 {
            out.append(SliceAdvice(key: "firstLayerSpeed", value: 20, title: "Slower first layer",
                why: String(format: "Only %.0f mm² touches the plate; a slower first layer sticks better.", r.baseArea)))
        }
        if r.baseArea < 1 && r.size.z > 1 {
            out.append(SliceAdvice(key: nil, value: nil, title: "Nothing sits flat on the plate",
                why: "The lowest part is a point or an edge. Turn the model (Placement) so a flat face is down, or add a raft."))
        }
        if V("flowLimit") == 0 {
            let cap = SpeedPlan.cap(s)
            if cap < SpeedPlan.fastest(s) {
                out.append(SliceAdvice(key: "flowLimit", value: 1, title: "Let speeds follow the layer height",
                    why: String(format: "At %.2f mm layers the hotend melts at most %.0f mm/s of line; faster settings under-extrude.", V("layerHeight"), cap)))
            }
        }
        return out
    }

    /// Keys Claude may change, with their rows (so it knows the units, range and choices).
    public static let keys = ["support", "smartSupports", "supportAngle", "supportDensity", "supportPattern", "supportGap", "supportXY",
        "adhesion", "brimLines", "raftLayers", "walls", "topLayers", "bottomLayers", "infill", "infillPattern", "layerHeight",
        "firstLayerHeight", "lineWidth", "outerWallSpeed", "innerWallSpeed", "infillSpeed", "skinSpeed", "printSpeed",
        "firstLayerSpeed", "travelSpeed", "flowLimit", "maxFlow", "flowRaise", "fan", "fanMax", "minLayerTime",
        "nozzleTemp", "bedTemp", "retractDistance", "zHop", "acceleration"]

    public static var schema: [String: Any] { [
        "type": "object", "additionalProperties": false, "required": ["summary", "suggestions", "risks"],
        "properties": [
            "summary": ["type": "string", "description": "Two or three sentences: how this model will print with these settings."],
            "suggestions": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["key", "value", "reason"],
                "properties": [
                    "key": ["type": "string", "enum": keys],
                    "value": ["type": "number"],
                    "reason": ["type": "string", "description": "One sentence."],
                ] as [String: Any],
            ] as [String: Any]],
            "risks": ["type": "array", "items": ["type": "string"], "description": "Short notes on what could still go wrong."],
        ] as [String: Any],
    ] }

    public static let system = """
    You are an expert in FDM 3D printing, advising on slicer settings for one model. The printer is an Elegoo \
    Centauri Carbon (CoreXY, enclosed, 256 x 256 x 256 mm, up to 500 mm/s and 20000 mm/s², hardened nozzle) \
    running Klipper. The slicer is CuraEngine 15.04 inside the PrintDeck app. "Smart supports" are tree-style \
    supports PrintDeck builds from the overhangs (they replace the slicer's support when on). "flowLimit" caps \
    every speed to what the hotend can melt (maxFlow, mm³/s) at the chosen layer height and line width, and \
    "flowRaise" also speeds inner walls and infill up to that limit.

    Suggest only changes that clearly help this model print reliably, look good or print faster without losing \
    quality: support (type and settings), speeds, walls and infill for strength, adhesion, cooling and \
    temperatures. Use only the keys listed, with values inside their ranges (choices are given as value = \
    meaning; give the value). Leave out settings that are already right. Fewer, better suggestions are best; \
    at most 8.
    """

    /// The settings Claude may change, with their meaning, range and current value.
    public static func settingsText(_ s: [String: SliceValue]) -> String {
        keys.compactMap { k -> String? in
            guard let row = SliceSettings.row(k), let v = s[k]?.double else { return nil }
            let what: String
            switch row.kind {
            case .toggle: what = "0 = off, 1 = on"
            case .choice(let o, let vals): what = zip(vals, o).map { "\(SliceAdvice.describeNumber($0.0.double)) = \($0.1)" }.joined(separator: ", ")
            case .number(let lo, let hi, _, let u, _), .slider(let lo, let hi, _, let u):
                what = "\(SliceAdvice.describeNumber(lo))–\(SliceAdvice.describeNumber(hi))\(u.isEmpty ? "" : " " + u)"
            }
            return "- \(k) (\(row.title); \(what)): \(SliceAdvice.describeNumber(v))"
        }.joined(separator: "\n")
    }

    public static func requestBody(report: MeshReport, settings s: [String: SliceValue], rules: [SliceAdvice], modelName: String) -> Data {
        let material = s["material"]?.string ?? "PLA"
        let user = """
        Model: \(modelName)
        \(report.summary)
        Filament: \(material), nozzle \(SliceAdvice.describeNumber(s["nozzle"]?.double ?? 0.6)) mm.
        PrintDeck's own rules already suggest: \(rules.isEmpty ? "nothing" : rules.map { $0.title }.joined(separator: "; ")).

        Current settings:
        \(settingsText(s))
        """
        return ClaudeAPI.body(system: system, messages: [("user", user)], schema: schema, maxTokens: 8000, effort: "medium")
    }

    public struct Answer: Sendable {
        public var summary: String
        public var suggestions: [SliceAdvice]
        public var risks: [String]
    }

    /// Claude's answer, with every value checked against its setting's row (unknown keys and no-op changes dropped).
    public static func parse(_ text: String, current s: [String: SliceValue]) throws -> Answer {
        guard let d = text.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw DesignError("Claude's answer couldn't be read. Try again.")
        }
        var out: [SliceAdvice] = []
        for case let g as [String: Any] in (j["suggestions"] as? [Any]) ?? [] {
            guard let k = g["key"] as? String, keys.contains(k), let raw = (g["value"] as? NSNumber)?.doubleValue,
                  let v = SliceAdvice.allowed(k, raw), abs(v - (s[k]?.double ?? .nan)) > 1e-9,
                  !out.contains(where: { $0.key == k }) else { continue }
            out.append(SliceAdvice(key: k, value: v, title: SliceAdvice.describe(k, v), why: (g["reason"] as? String) ?? ""))
        }
        return Answer(summary: (j["summary"] as? String) ?? "", suggestions: out, risks: ((j["risks"] as? [Any]) ?? []).compactMap { $0 as? String })
    }
}

extension SliceAdvice {
    static func describeNumber(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%g", d) }
}

// MARK: - Speeds that follow the layer height

/// The hotend melts only so much plastic a second (mm³/s). A line's flow is speed × layer height × line width, so
/// thicker layers must go slower, and thinner layers could go faster. With "flowLimit" on, every print speed is
/// capped to maxFlow / (layer height × line width) (the first layers with their own height and width); with
/// "flowRaise" also on, inner walls and infill rise to that limit too (outer walls stay as set, for looks).
public enum SpeedPlan {
    public static let speedKeys = ["outerWallSpeed", "innerWallSpeed", "infillSpeed", "skinSpeed", "printSpeed"]
    public static let raisedKeys: Set<String> = ["innerWallSpeed", "infillSpeed"]
    /// The fastest the Centauri Carbon is set up to print (mm/s).
    public static let printerMax = 300.0

    /// Typical maximum volumetric flow for the Centauri Carbon's hotend, mm³/s.
    public static func typicalFlow(_ material: String) -> Double {
        ["PLA": 21, "PETG": 12, "ABS": 16, "ASA": 16, "PC": 12, "PA": 10, "TPU": 3.6][material] ?? 15
    }

    /// The speed limit for normal layers, mm/s.
    public static func cap(_ s: [String: SliceValue]) -> Double {
        let lh = s["layerHeight"]?.double ?? 0.2, lw = s["lineWidth"]?.double ?? 0.62
        var flow = s["maxFlow"]?.double ?? 0
        if flow <= 0 { flow = typicalFlow(s["material"]?.string ?? "PLA") }
        return flow / max(0.01, lh * lw)
    }

    public static func firstLayerCap(_ s: [String: SliceValue]) -> Double {
        let lh = s["firstLayerHeight"]?.double ?? 0.3, lw = (s["lineWidth"]?.double ?? 0.62) * (s["firstLayerWidth"]?.double ?? 100) / 100
        var flow = s["maxFlow"]?.double ?? 0
        if flow <= 0 { flow = typicalFlow(s["material"]?.string ?? "PLA") }
        return flow / max(0.01, lh * lw)
    }

    public static func fastest(_ s: [String: SliceValue]) -> Double { speedKeys.map { s[$0]?.double ?? 0 }.max() ?? 0 }

    /// The speeds the slicer gets (mm/s), by setting key, plus "firstLayerSpeed".
    public static func effective(_ s: [String: SliceValue]) -> [String: Double] {
        var out: [String: Double] = [:]
        let on = (s["flowLimit"]?.double ?? 0) > 0, raise = on && (s["flowRaise"]?.double ?? 0) > 0
        let c = cap(s)
        for k in speedKeys {
            var v = s[k]?.double ?? 0
            if on { v = min(v, c) }
            if raise && raisedKeys.contains(k) { v = max(v, min(c, printerMax)) }
            out[k] = max(5, v.rounded())
        }
        let first = s["firstLayerSpeed"]?.double ?? 30
        out["firstLayerSpeed"] = max(5, (on ? min(first, firstLayerCap(s)) : first).rounded())
        return out
    }
}

// MARK: - Smart supports (beta)

/// Tree-style supports built from the mesh: points under the overhangs, a thin tip under each, branches leaning at
/// most 40° from vertical joining into trunks that stand on the plate. Tips that hang over another part of the
/// model get a short post standing on it instead. The supports are added to the model's triangles before slicing,
/// with a gap of one layer (or the support Z distance, if larger) below the part so they snap off.
public enum SmartSupports {
    public struct Result: Sendable {
        public var tris: [Float] = []
        public var tips = 0
        public var trunks = 0
    }

    /// `t`: the placed model (centred on x = y = 0, on z = 0).
    public static func build(_ t: [Float], angle: Double, gap: Float, spacing: Float = 4, tipDiameter: Float = 1.0) -> Result {
        var res = Result()
        let n = t.count / 9
        guard n > 0 else { return res }
        let limit = Float(sin(angle * .pi / 180))
        // Triangles bucketed by XY cell, for "what's below this point".
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        var i = 0
        while i < t.count { lo = pointwiseMin(lo, SIMD2(t[i], t[i + 1])); hi = pointwiseMax(hi, SIMD2(t[i], t[i + 1])); i += 3 }
        let cell: Float = 4
        let gw = max(1, Int(((hi.x - lo.x) / cell).rounded(.up)) + 1), gh = max(1, Int(((hi.y - lo.y) / cell).rounded(.up)) + 1)
        var buckets = [[Int32]](repeating: [], count: gw * gh)
        for f in 0..<n {
            let b = f * 9
            let x0 = min(t[b], t[b + 3], t[b + 6]), x1 = max(t[b], t[b + 3], t[b + 6])
            let y0 = min(t[b + 1], t[b + 4], t[b + 7]), y1 = max(t[b + 1], t[b + 4], t[b + 7])
            let cx0 = Int((x0 - lo.x) / cell), cx1 = min(gw - 1, Int((x1 - lo.x) / cell))
            let cy0 = Int((y0 - lo.y) / cell), cy1 = min(gh - 1, Int((y1 - lo.y) / cell))
            guard (cx1 - cx0 + 1) * (cy1 - cy0 + 1) < 4096 else { continue }   // a huge flat face: its own neighbours cover it
            for cy in cy0...cy1 { for cx in cx0...cx1 { buckets[cy * gw + cx].append(Int32(f)) } }
        }
        /// z of face f above (x, y), if (x, y) is inside its footprint.
        func zAt(_ f: Int, _ x: Float, _ y: Float) -> Float? {
            let b = f * 9
            let ax = t[b], ay = t[b + 1], bx = t[b + 3], by = t[b + 4], cx = t[b + 6], cy = t[b + 7]
            let d = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
            guard abs(d) > 1e-9 else { return nil }
            let w0 = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / d
            let w1 = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / d
            let w2 = 1 - w0 - w1
            guard w0 >= -1e-5, w1 >= -1e-5, w2 >= -1e-5 else { return nil }
            return w0 * t[b + 2] + w1 * t[b + 5] + w2 * t[b + 8]
        }
        /// The highest surface below z at (x, y), or nil (the plate).
        func below(_ x: Float, _ y: Float, _ z: Float) -> Float? {
            let cx = Int((x - lo.x) / cell), cy = Int((y - lo.y) / cell)
            guard cx >= 0, cy >= 0, cx < gw, cy < gh else { return nil }
            var best: Float?
            for f in buckets[cy * gw + cx] { if let s = zAt(Int(f), x, y), (s < z), (s > (best ?? 0.05)) { best = s } }
            return best
        }
        // Points under the overhangs, on a lattice shared by every face so neighbours don't double up.
        struct Tip { var x: Float, y: Float, z: Float, base: Float? }
        var tips: [Tip] = []
        var seen = Set<Int64>()
        for f in 0..<n {
            let b = f * 9
            let a = SIMD3(t[b], t[b + 1], t[b + 2]), bb = SIMD3(t[b + 3], t[b + 4], t[b + 5]), c = SIMD3(t[b + 6], t[b + 7], t[b + 8])
            let nn = SliceCheck.cross(bb - a, c - a)
            let len = (nn * nn).sum().squareRoot()
            guard len > 0, -nn.z / len > limit, min(a.z, bb.z, c.z) > 0.6 else { continue }
            let x0 = min(a.x, bb.x, c.x), x1 = max(a.x, bb.x, c.x), y0 = min(a.y, bb.y, c.y), y1 = max(a.y, bb.y, c.y)
            var gx = (x0 / spacing).rounded(.up)
            while gx * spacing <= x1 {
                var gy = (y0 / spacing).rounded(.up)
                while gy * spacing <= y1 {
                    let x = gx * spacing, y = gy * spacing
                    if let z = zAt(f, x, y), z > 0.6 {
                        let key = Int64(Int32(gx)) << 40 ^ Int64(Int32(gy)) << 20 ^ Int64(Int32((z * 2).rounded()))
                        if !seen.contains(key) {
                            seen.insert(key)
                            let s = below(x, y, z - 0.3)
                            if s.map({ z - $0 >= 2 * gap + 1.5 }) ?? true { tips.append(Tip(x: x, y: y, z: z, base: s)) }
                        }
                    }
                    gy += 1
                }
                gx += 1
            }
        }
        res.tips = tips.count
        guard !tips.isEmpty else { return res }

        let tipR = max(0.3, tipDiameter / 2), postR: Float = 1.0
        let lean = tan(Float(40) * .pi / 180)
        var mesh: [Float] = []
        // A post from the plate or the model straight up to a tip.
        func post(_ p: Tip) {
            let top = p.z - gap
            let bottom = p.base.map { $0 + gap } ?? 0
            guard top - bottom > 0.8 else { return }
            let coneStart = max(bottom, top - 2)
            if coneStart > bottom { frustum(&mesh, SIMD3(p.x, p.y, bottom), SIMD3(p.x, p.y, coneStart), p.base == nil ? postR * 1.4 : postR, postR) }
            frustum(&mesh, SIMD3(p.x, p.y, coneStart), SIMD3(p.x, p.y, top), postR, tipR)
            if p.base == nil { frustum(&mesh, SIMD3(p.x, p.y, 0), SIMD3(p.x, p.y, min(0.6, top)), 2.5, 2.0) }   // a foot
        }
        // Tips over the plate: cluster in 12 mm cells; each cluster shares a trunk when there's room for the branches.
        let onModel = tips.filter { $0.base != nil }, onPlate = tips.filter { $0.base == nil }
        onModel.forEach(post)
        var clusters: [Int64: [Tip]] = [:]
        for p in onPlate { clusters[Int64(Int32((p.x / 12).rounded(.down))) << 32 | Int64(UInt32(bitPattern: Int32((p.y / 12).rounded(.down)))), default: []].append(p) }
        for (_, ps) in clusters.sorted(by: { $0.key < $1.key }) {
            guard ps.count > 1 else { ps.forEach(post); continue }
            let cx = ps.map(\.x).reduce(0, +) / Float(ps.count), cy = ps.map(\.y).reduce(0, +) / Float(ps.count)
            // The trunk's top: low enough that every branch leans at most 40°.
            var top = Float.infinity
            for p in ps { top = min(top, p.z - gap - 2 - ((p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)).squareRoot() / lean) }
            if top < 3 || below(cx, cy, top + 1) != nil { ps.forEach(post); continue }   // no room, or the trunk would go through the model
            let trunkR = min(3.5, 1.2 + 0.35 * Float(ps.count).squareRoot())
            frustum(&mesh, SIMD3(cx, cy, 0), SIMD3(cx, cy, top), trunkR * 1.3, trunkR)
            frustum(&mesh, SIMD3(cx, cy, 0), SIMD3(cx, cy, min(0.6, top)), trunkR + 2, trunkR + 1.5)
            for p in ps {
                let tipTop = p.z - gap, knee = tipTop - 2
                frustum(&mesh, SIMD3(cx, cy, top - trunkR * 0.5), SIMD3(p.x, p.y, knee), trunkR * 0.8, postR)
                frustum(&mesh, SIMD3(p.x, p.y, knee), SIMD3(p.x, p.y, tipTop), postR, tipR)
            }
            res.trunks += 1
        }
        res.tris = mesh
        return res
    }

    /// A closed frustum (8 sides) from a (radius ra) to b (radius rb).
    static func frustum(_ out: inout [Float], _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ra: Float, _ rb: Float) {
        let d = b - a
        let len = (d * d).sum().squareRoot()
        guard len > 0.05 else { return }
        let w = d / len
        let helper: SIMD3<Float> = abs(w.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
        var u = SliceCheck.cross(helper, w); u /= (u * u).sum().squareRoot()
        let v = SliceCheck.cross(w, u)
        let k = 8
        func ring(_ c: SIMD3<Float>, _ r: Float) -> [SIMD3<Float>] {
            (0..<k).map { i in let t = Float(i) * 2 * .pi / Float(k); return c + u * (r * cos(t)) + v * (r * sin(t)) }
        }
        let A = ring(a, ra), B = ring(b, rb)
        func tri(_ p: SIMD3<Float>, _ q: SIMD3<Float>, _ r: SIMD3<Float>) { out += [p.x, p.y, p.z, q.x, q.y, q.z, r.x, r.y, r.z] }
        for i in 0..<k {
            let j = (i + 1) % k
            tri(A[i], A[j], B[j]); tri(A[i], B[j], B[i])
            tri(a, A[j], A[i]); tri(b, B[i], B[j])
        }
    }
}

// MARK: - Strength test (beta)

/// A rough strength estimate from the sliced toolpath: each layer's printed lines make its cross-section (walls and
/// infill as they really are), and the load is checked against how well layers stick together, which is where FDM
/// parts usually break. Beam theory with one material number per filament: an estimate, not a simulation.
public enum StrengthTest {
    public enum Load: String, CaseIterable, Sendable, Identifiable {
        case push = "Push sideways at the top", pull = "Pull straight up", squash = "Press down on top"
        public var id: String { rawValue }
    }

    public struct Layer: Sendable {
        public var z: Float
        public var area: Float          // mm² of plastic crossing the layer
        public var stress: Float        // MPa under the load
        public var safety: Float        // strength / stress
    }

    public struct Report: Sendable {
        public var layers: [Layer] = []
        public var weakest = 0
        public var safety: Float = 0
        public var strengthMPa: Float = 0
        public var breakingForce: Float = 0   // N, where the weakest layer reaches its strength
        public var bucklingForce: Float?      // N, for squash
        public var notes: [String] = []
    }

    /// Layer bond (Z) and compressive strengths for printed parts, MPa: typical datasheet values, lowered a little.
    public static func strength(_ material: String) -> (bond: Float, compress: Float, modulus: Float) {
        switch material {
        case "PETG": (22, 55, 2000)
        case "ABS": (18, 50, 2000)
        case "ASA": (20, 50, 2000)
        case "PC": (28, 75, 2200)
        case "PA": (24, 60, 1500)
        case "TPU": (12, 15, 50)
        default: (25, 60, 3200)   // PLA
        }
    }

    /// `newtons` along `angle` degrees (0 = +x, 90 = +y) for a push. Any thread.
    public static func run(_ tp: Toolpath, lineWidth: Float, material: String, load: Load, newtons: Float, angle: Float = 0) -> Report {
        var rep = Report()
        let m = strength(material)
        rep.strengthMPa = load == .squash ? m.compress : m.bond
        let dir = SIMD2<Float>(cos(angle * .pi / 180), sin(angle * .pi / 180))
        let w = lineWidth * 0.85   // lines touch over a little less than their width
        let top = tp.layerZ.last ?? 0
        var minI = Float.infinity
        for L in 0..<tp.layerCount {
            var A: Float = 0, Sx: Float = 0, Sy: Float = 0, Sxx: Float = 0, Syy: Float = 0, Sxy: Float = 0
            var pts: [SIMD2<Float>] = []
            for s in tp.layerStart[L]..<tp.layerStart[L + 1] {
                switch tp.lineType(s) { case .skirt, .support, .supportInterface, .other: continue; default: break }
                let b = s * 6
                let p = SIMD2(tp.points[b], tp.points[b + 1]), q = SIMD2(tp.points[b + 3], tp.points[b + 4])
                let d = q - p
                let len = (d * d).sum().squareRoot()
                guard len > 0 else { continue }
                let a = len * w
                A += a
                Sx += a * (p.x + q.x) / 2; Sy += a * (p.y + q.y) / 2
                // ∫ over the segment of x², y², xy (exact for a straight line).
                Sxx += a * (p.x * p.x + p.x * q.x + q.x * q.x) / 3
                Syy += a * (p.y * p.y + p.y * q.y + q.y * q.y) / 3
                Sxy += a * (2 * p.x * p.y + p.x * q.y + q.x * p.y + 2 * q.x * q.y) / 6
                pts.append(p); pts.append(q)
            }
            guard A > 0 else { continue }
            let cx = Sx / A, cy = Sy / A
            let Ixx = Sxx - A * cx * cx, Iyy = Syy - A * cy * cy, Ixy = Sxy - A * cx * cy
            let z = tp.layerZ[L]
            var stress: Float
            switch load {
            case .push:
                // Bending about the axis across the push: I along the push direction, c the farthest line from the centre.
                let I = max(1e-6, Ixx * dir.x * dir.x + 2 * Ixy * dir.x * dir.y + Iyy * dir.y * dir.y)
                var c: Float = 0
                for p in pts { c = max(c, abs((p.x - cx) * dir.x + (p.y - cy) * dir.y)) }
                stress = newtons * max(0, top - z) * (c + w / 2) / I
            case .pull, .squash:
                stress = newtons / A
            }
            if load == .squash {
                // Principal (smallest) second moment, for buckling.
                let avg = (Ixx + Iyy) / 2, r = (((Ixx - Iyy) / 2) * ((Ixx - Iyy) / 2) + Ixy * Ixy).squareRoot()
                minI = min(minI, max(0, avg - r))
            }
            let safety = stress > 0 ? rep.strengthMPa / stress : .infinity
            rep.layers.append(Layer(z: z, area: A, stress: stress, safety: safety))
        }
        guard !rep.layers.isEmpty else { rep.notes.append("No printed lines to test."); return rep }
        // The bottom layer is held by the plate, not by a layer below it: skip it for push and pull.
        let range = load == .squash || rep.layers.count < 2 ? 0..<rep.layers.count : 1..<rep.layers.count
        var worst = range.lowerBound
        for i in range where rep.layers[i].safety < rep.layers[worst].safety { worst = i }
        rep.weakest = worst
        rep.safety = rep.layers[worst].safety
        rep.breakingForce = rep.layers[worst].stress > 0 ? newtons * rep.safety : .infinity
        if load == .squash, minI.isFinite, top > 0 {
            // Euler, standing on the plate and free at the top: P = π² E I / (2 L)².
            let p = Float.pi * Float.pi * m.modulus * minI / (4 * top * top)
            rep.bucklingForce = p
            if p < rep.breakingForce { rep.notes.append(String(format: "It's slender: it would bend sideways (buckle) at about %.0f N, before the plastic gives.", p)) }
        }
        if load == .push { rep.notes.append("Layers are weakest pulled apart; a push at the top bends the part and opens the layers on the far side.") }
        rep.notes.append("Estimated from the toolpath with typical \(material) numbers. Real parts vary with temperature, cooling, moisture and the printer.")
        return rep
    }
}

// MARK: - Will it print? (beta)

/// A success estimate from the slice: plastic laid down with nothing under it, tipping, thin towers, warping,
/// first-layer contact and size. Each finding costs points; the score is never 100, it's an estimate.
public enum PrintCheck {
    public struct Finding: Sendable, Identifiable {
        public enum Level: Int, Sendable { case note, warning, risk }
        public var level: Level
        public var title: String
        public var detail: String
        public var fix: SliceAdvice?
        public var id: String { title }
    }

    public struct Report: Sendable {
        public var score = 0
        public var findings: [Finding] = []
        /// mm² printed in the air per layer (layers with any), and the first such layer.
        public var floatingArea: Float = 0
        public var firstFloatingLayer: Int?
    }

    public static func run(_ tp: Toolpath, report r: MeshReport, settings s: [String: SliceValue], grams: Double, seconds: Double) -> Report {
        func V(_ k: String) -> Double { s[k]?.double ?? 0 }
        var rep = Report()
        let material = s["material"]?.string ?? "PLA"
        // 1 mm cells over the print: the last layer each cell had plastic in (support included). A line is held up
        // when something lies within `reach` of it in the last few layers (the support gap is a layer or two of
        // nothing; short spans between supports or walls bridge fine). The rest is printed in the air.
        let cell: Float = 1, reach = 3
        let ox = (tp.minX.isFinite ? tp.minX : 0) - 6, oy = (tp.minY.isFinite ? tp.minY : 0) - 6
        let GW = max(8, Int(((tp.maxX.isFinite ? tp.maxX : 0) - ox) / cell) + 7), GH = max(8, Int(((tp.maxY.isFinite ? tp.maxY : 0) - oy) / cell) + 7)
        var last = [Int32](repeating: -1000, count: GW * GH)
        var held = [UInt8](repeating: 0, count: GW * GH), rowSum = [Int32](repeating: 0, count: GW * GH)
        var mark = [Int32](repeating: -1, count: GW * GH)
        var floating = 0, firstArea: Float = 0, firstLo = SIMD2<Float>(repeating: .infinity), firstHi = SIMD2<Float>(repeating: -.infinity)
        var thinHigh = 0
        let lw = Float(V("lineWidth"))
        let lh = max(0.04, V("layerHeight"))
        let lookBack = Int32(max(1, (0.8 / lh).rounded(.up)))
        var cells: [Int] = []
        for L in 0..<tp.layerCount {
            // Held: any plastic within `reach` cells in the last `lookBack` layers (separable box filter on counts).
            if L > 0 {
                for y in 0..<GH {
                    var run: Int32 = 0
                    let row = y * GW
                    for x in 0..<(GW + reach) {
                        if x < GW { run += last[row + x] >= Int32(L) - lookBack ? 1 : 0 }
                        if x - 2 * reach - 1 >= 0 { run -= last[row + x - 2 * reach - 1] >= Int32(L) - lookBack ? 1 : 0 }
                        if x - reach >= 0 && x - reach < GW { rowSum[row + x - reach] = run }
                    }
                }
                for x in 0..<GW {
                    var run: Int32 = 0
                    for y in 0..<(GH + reach) {
                        if y < GH { run += rowSum[y * GW + x] }
                        if y - 2 * reach - 1 >= 0 { run -= rowSum[(y - 2 * reach - 1) * GW + x] }
                        if y - reach >= 0 && y - reach < GH { held[(y - reach) * GW + x] = run > 0 ? 1 : 0 }
                    }
                }
            }
            cells.removeAll(keepingCapacity: true)
            var area: Float = 0
            for sgi in tp.layerStart[L]..<tp.layerStart[L + 1] {
                let type = tp.lineType(sgi)
                if type == .skirt { continue }
                let b = sgi * 6
                let p = SIMD2(tp.points[b], tp.points[b + 1]), q = SIMD2(tp.points[b + 3], tp.points[b + 4])
                let d = q - p, len = (d * d).sum().squareRoot()
                if type != .support && type != .supportInterface { area += len * lw }
                if L == 0 { firstLo = pointwiseMin(firstLo, pointwiseMin(p, q)); firstHi = pointwiseMax(firstHi, pointwiseMax(p, q)) }
                let steps = max(1, Int(len / 0.5))
                for i in 0...steps {
                    let pt = p + d * (Float(i) / Float(steps))
                    let cx = Int((pt.x - ox) / cell), cy = Int((pt.y - oy) / cell)
                    guard cx >= 0, cy >= 0, cx < GW, cy < GH else { continue }
                    let k = cy * GW + cx
                    if mark[k] != Int32(L) { mark[k] = Int32(L); cells.append(k) }
                }
            }
            var air = 0
            if L > 0 { for k in cells where held[k] == 0 { air += 1 } }
            for k in cells { last[k] = Int32(L) }
            if L == 0 { firstArea = area }
            if air >= 4 {   // a few cells is noise (line ends, arcs)
                floating += air
                if rep.firstFloatingLayer == nil { rep.firstFloatingLayer = L }
            }
            if tp.layerZ[L] > 30 && area > 0 && area < 15 { thinHigh += 1 }
        }
        rep.floatingArea = Float(floating) * cell * cell
        var f: [Finding] = []
        let supported = V("support") > 0 || V("smartSupports") > 0
        if rep.floatingArea > 30 {
            let L = rep.firstFloatingLayer ?? 0
            f.append(Finding(level: rep.floatingArea > 200 ? .risk : .warning, title: "Printing in the air",
                detail: String(format: "About %.0f mm² of lines have nothing under them, starting at layer %d (%.1f mm). Short bridges print fine; long ones and hanging edges sag or fail.",
                               rep.floatingArea, L + 1, tp.layerZ[min(L, tp.layerCount - 1)]),
                fix: supported ? nil : SliceAdvice(key: "smartSupports", value: 1, title: "Turn on smart supports", why: "Holds up what would print in the air.")))
        }
        let fw = firstHi - firstLo
        let footShort = firstArea > 0 ? min(fw.x, fw.y) : 0
        let height = tp.maxZ
        if firstArea > 0 && height / max(1, footShort) > 6 && V("adhesion") < 2 {
            f.append(Finding(level: height / max(1, footShort) > 10 ? .risk : .warning, title: "Could tip over",
                detail: String(format: "%.0f mm tall on a %.0f mm wide base. The nozzle brushing it can knock it loose.", height, footShort),
                fix: SliceAdvice(key: "adhesion", value: 2, title: "Add a brim", why: "A wider first layer holds it down.")))
        }
        if firstArea > 0 && firstArea < 60 && height > 15 {
            f.append(Finding(level: .warning, title: "Small first layer",
                detail: String(format: "Only %.0f mm² touches the plate.", firstArea),
                fix: V("adhesion") < 2 ? SliceAdvice(key: "adhesion", value: 2, title: "Add a brim", why: "More grip on the plate.") : nil))
        }
        if thinHigh > 20 {
            f.append(Finding(level: .warning, title: "Thin and tall",
                detail: "\(thinHigh) layers above 30 mm are under 15 mm² — they can wobble, and cool too little between layers.",
                fix: V("minLayerTime") < 10 ? SliceAdvice(key: "minLayerTime", value: 10, title: "Minimum layer time 10 s", why: "Gives each small layer time to set.") : nil))
        }
        if ["ABS", "ASA", "PC", "PA"].contains(material) && max(fw.x, fw.y) > 80 && V("adhesion") < 2 {
            f.append(Finding(level: .warning, title: "May warp",
                detail: "\(material) shrinks as it cools; corners of a \(Int(max(fw.x, fw.y))) mm base often lift. Keep the lid closed.",
                fix: SliceAdvice(key: "adhesion", value: 2, title: "Add a brim", why: "Holds the corners down.")))
        }
        if r.baseArea < 1 && firstArea < 30 {
            f.append(Finding(level: .risk, title: "Balanced on an edge or point",
                detail: "Hardly anything touches the plate. Turn the model so a flat face is down.", fix: nil))
        }
        if material == "PLA" && V("fan") < 50 {
            f.append(Finding(level: .note, title: "Little cooling for PLA",
                detail: "PLA overhangs and bridges look best with the fan at 80–100 %.",
                fix: SliceAdvice(key: "fan", value: 100, title: "Fan 100 %", why: "Crisper overhangs.")))
        }
        if grams > 900 { f.append(Finding(level: .warning, title: "Uses most of a spool", detail: String(format: "%.0f g of filament: check there's enough left.", grams), fix: nil)) }
        if seconds > 24 * 3600 { f.append(Finding(level: .note, title: "Long print", detail: "Over a day: a power cut or tangle is more likely to stop it.", fix: nil)) }
        rep.findings = f.sorted { $0.level.rawValue > $1.level.rawValue }
        var score = 97
        for x in f { score -= x.level == .risk ? 30 : x.level == .warning ? 12 : 2 }
        rep.score = max(3, min(97, score))
        return rep
    }
}
