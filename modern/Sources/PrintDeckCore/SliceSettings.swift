import Foundation

// The Slice page's settings, presets and filament slots, ported from the iPad app (legacy/Sources/Slice/PDSlicer.m
// and PDFilaments.m) with the same keys and UserDefaults names, so settings read the same way in both apps.
//
// Settings are a flat dictionary of numbers (Double) and a few strings ("material", "filamentName",
// "filamentColor"). The rows below describe them for the editors: three editors (printer, filament, process) as
// in OrcaSlicer / ElegooSlicer, each with tabs of titled groups; rows marked advanced show only with Advanced on.

// MARK: - Rows

public struct SliceRow: Sendable, Identifiable {
    public enum Kind: Sendable { case number(min: Double, max: Double, step: Double, unit: String, decimals: Int)
                                 case slider(min: Double, max: Double, step: Double, unit: String)
                                 case choice(options: [String], values: [SliceValue])
                                 case toggle }
    public let key: String, title: String, kind: Kind
    public var hint: String?
    /// The row applies only when this key is on (non-zero), or equals `whenValue`.
    public var when: String?
    public var whenValue: Double?
    public var advanced = false
    public var id: String { key }

    public var range: ClosedRange<Double>? {
        switch kind {
        case .number(let lo, let hi, _, _, _), .slider(let lo, let hi, _, _): lo...hi
        default: nil
        }
    }
}

public enum SliceValue: Sendable, Equatable, Hashable {
    case number(Double), text(String)
    public var double: Double { if case .number(let d) = self { return d }; return 0 }
    public var string: String? { if case .text(let s) = self { return s }; return nil }
    var plist: Any { switch self { case .number(let d): d; case .text(let s): s } }
    init?(_ any: Any?) {
        if let s = any as? String { self = .text(s) }
        else if let d = any as? Double { self = .number(d) }
        else if let n = any as? NSNumber { self = .number(n.doubleValue) }
        else if let i = any as? Int { self = .number(Double(i)) }
        else { return nil }
    }
}

public struct SliceSection: Sendable, Identifiable {
    public let editor: String, tab: String, title: String
    public var rows: [SliceRow]
    public var id: String { editor + "/" + tab + "/" + title }
}

public enum SliceSettings {
    static let key = "PDSliceSettings"
    nonisolated(unsafe) public static var defaultsStore: UserDefaults = .standard
    static var ud: UserDefaults { defaultsStore }

    static func num(_ k: String, _ t: String, _ lo: Double, _ hi: Double, _ step: Double, _ unit: String = "", _ dec: Int = 0, _ hint: String? = nil) -> SliceRow {
        SliceRow(key: k, title: t, kind: .number(min: lo, max: hi, step: step, unit: unit, decimals: dec), hint: hint)
    }
    static func slider(_ k: String, _ t: String, _ lo: Double, _ hi: Double, _ step: Double, _ unit: String, _ hint: String? = nil) -> SliceRow {
        SliceRow(key: k, title: t, kind: .slider(min: lo, max: hi, step: step, unit: unit), hint: hint)
    }
    static func choice(_ k: String, _ t: String, _ o: [String], _ v: [Double], _ hint: String? = nil) -> SliceRow {
        SliceRow(key: k, title: t, kind: .choice(options: o, values: v.map { .number($0) }), hint: hint)
    }
    static func toggle(_ k: String, _ t: String, _ hint: String? = nil) -> SliceRow { SliceRow(key: k, title: t, kind: .toggle, hint: hint) }
    static func adv(_ r: SliceRow) -> SliceRow { var r = r; r.advanced = true; return r }
    static func when(_ r: SliceRow, _ k: String, _ v: Double? = nil) -> SliceRow { var r = r; r.when = k; r.whenValue = v; return r }

    public static let sections: [SliceSection] = {
        let P = "process", F = "filament", M = "printer"
        let mats = ["PLA", "PETG", "ABS", "ASA", "PC", "PA", "TPU"]
        return [
            SliceSection(editor: M, tab: "Extruder", title: "Nozzle", rows: [
                choice("nozzle", "Nozzle diameter", ["0.2 mm", "0.4 mm", "0.6 mm", "0.8 mm"], [0.2, 0.4, 0.6, 0.8],
                       "Sets line width and first layer; picks that nozzle's stock printer")]),
            SliceSection(editor: M, tab: "Extruder", title: "Retraction", rows: [
                toggle("retract", "Retract on travel"),
                when(num("retractDistance", "Length", 0.2, 3.0, 0.1, "mm", 1), "retract"),
                when(num("retractSpeed", "Retraction speed", 10, 60, 5, "mm/s"), "retract"),
                when(num("zHop", "Z hop when retracting", 0, 3.0, 0.1, "mm", 1), "retract"),
                when(num("retractMinTravel", "Travel distance threshold", 0.4, 5, 0.2, "mm", 1, "Shorter travels don't retract"), "retract"),
                adv(when(num("retractMinExtrude", "Minimum extrusion", 0, 2, 0.1, "mm", 1, "Filament between two retractions"), "retract")),
                adv(when(num("retractPrime", "Extra length on restart", 0, 0.5, 0.05, "mm", 2), "retract"))]),
            SliceSection(editor: F, tab: "Filament", title: "Basic information", rows: [
                SliceRow(key: "material", title: "Type", kind: .choice(options: mats, values: mats.map { .text($0) }),
                         hint: "Picking a type loads its typical temperatures and fans"),
                choice("filamentDiameter", "Diameter", ["1.75", "2.85"], [1.75, 2.85], "mm"),
                slider("flow", "Flow ratio", 80, 120, 1, "%")]),
            SliceSection(editor: F, tab: "Filament", title: "Temperature", rows: [
                num("nozzleTemp", "Nozzle", 170, 300, 5, "°C"),
                num("bedTemp", "Bed (high temp plate)", 0, 110, 5, "°C")]),
            SliceSection(editor: F, tab: "Cooling", title: "Part cooling fan", rows: [
                slider("fan", "Fan speed", 0, 100, 5, "%", "Normal layers"),
                slider("fanMax", "Fan speed, short layers", 0, 100, 5, "%", "Rises to this as layers slow down to cool"),
                num("fanFullLayer", "Full fan speed at layer", 1, 10, 1)]),
            SliceSection(editor: F, tab: "Cooling", title: "Cooling slowdown", rows: [
                num("minLayerTime", "Layer time", 1, 30, 1, "s", 0, "Layers faster than this slow down"),
                adv(num("minSpeed", "Min print speed", 5, 50, 5, "mm/s")),
                adv(toggle("liftHead", "Lift head", "If still too fast at min speed, wait beside the part"))]),
            SliceSection(editor: F, tab: "Cooling", title: "Auxiliary fans", rows: [
                slider("auxFan", "Aux (side) fan", 0, 100, 5, "%"),
                choice("chamberFanPct", "Exhaust (chamber) fan", ["Auto", "Off", "30 %", "50 %", "70 %", "100 %"], [-1, 0, 30, 50, 70, 100],
                       "Auto: on for PLA on a hot bed")]),
            SliceSection(editor: P, tab: "Quality", title: "Layer height", rows: [
                num("layerHeight", "Layer height", 0.04, 0.64, 0.02, "mm", 2, "At most 75 % of the nozzle"),
                num("firstLayerHeight", "First layer height", 0.10, 0.60, 0.02, "mm", 2)]),
            SliceSection(editor: P, tab: "Quality", title: "Line width", rows: [
                num("lineWidth", "Default", 0.20, 1.20, 0.02, "mm", 2),
                adv(slider("firstLayerWidth", "First layer", 100, 160, 5, "%", "Of the default width"))]),
            SliceSection(editor: P, tab: "Strength", title: "Walls", rows: [
                num("walls", "Wall loops", 1, 20, 1),
                adv(toggle("wallsFirst", "Walls before infill"))]),
            SliceSection(editor: P, tab: "Strength", title: "Top/bottom shells", rows: [
                num("topLayers", "Top shell layers", 0, 15, 1),
                num("bottomLayers", "Bottom shell layers", 0, 15, 1)]),
            SliceSection(editor: P, tab: "Strength", title: "Sparse infill", rows: [
                slider("infill", "Sparse infill density", 0, 100, 5, "%"),
                choice("infillPattern", "Sparse infill pattern", ["Auto", "Grid", "Lines", "Concentric", "Gyroid"], [0, 1, 2, 3, 4]),
                adv(slider("infillOverlap", "Infill/wall overlap", 0, 50, 5, "%"))]),
            SliceSection(editor: P, tab: "Speed", title: "First layer speed", rows: [
                num("firstLayerSpeed", "Initial layer", 10, 80, 5, "mm/s"),
                adv(num("slowLayers", "Number of slow layers", 1, 10, 1))]),
            SliceSection(editor: P, tab: "Speed", title: "Other layers speed", rows: [
                num("outerWallSpeed", "Outer wall", 20, 300, 10, "mm/s"),
                num("innerWallSpeed", "Inner wall", 20, 300, 10, "mm/s"),
                num("infillSpeed", "Sparse infill", 20, 300, 10, "mm/s"),
                num("skinSpeed", "Top / solid infill", 20, 300, 10, "mm/s"),
                num("printSpeed", "Support / other", 20, 300, 10, "mm/s")]),
            SliceSection(editor: P, tab: "Speed", title: "Travel and acceleration", rows: [
                num("travelSpeed", "Travel", 50, 500, 25, "mm/s"),
                num("acceleration", "Acceleration", 1000, 20000, 1000, "mm/s²", 0, "Sent as M204; also used for the time estimate")]),
            SliceSection(editor: P, tab: "Speed", title: "Speeds follow layer height", rows: [
                toggle("flowLimit", "Cap to the hotend's flow", "Thicker layers print slower, so the hotend keeps up"),
                when(num("maxFlow", "Max volumetric speed", 2, 40, 0.5, "mm³/s", 1, "Set by the filament type; lower it if walls look thin"), "flowLimit"),
                when(toggle("flowRaise", "Speed up thin layers", "Inner walls and infill rise to the limit (up to 300 mm/s)"), "flowLimit")]),
            SliceSection(editor: P, tab: "Support", title: "Support", rows: [
                choice("support", "Enable support", ["Off", "On build plate only", "Everywhere"], [0, 1, 2]),
                when(num("supportAngle", "Overhang angle", 30, 85, 5, "°", 0, "From vertical: steeper overhangs get support"), "support"),
                when(slider("supportDensity", "Density", 5, 40, 5, "%"), "support"),
                when(choice("supportPattern", "Pattern", ["Grid", "Lines"], [0, 1]), "support"),
                when(num("supportGap", "Top Z distance", 0.10, 0.50, 0.05, "mm", 2), "support"),
                adv(when(num("supportXY", "Support/object XY distance", 0.3, 2.0, 0.05, "mm", 2), "support"))]),
            SliceSection(editor: P, tab: "Support", title: "Smart supports (beta)", rows: [
                toggle("smartSupports", "Smart supports", "Tree-style supports built from the overhangs; replaces the support above"),
                when(num("smartSpacing", "Tip spacing", 2, 10, 0.5, "mm", 1), "smartSupports"),
                when(num("smartTip", "Tip diameter", 0.6, 3, 0.1, "mm", 1, "Thinner snaps off more easily"), "smartSupports")]),
            SliceSection(editor: P, tab: "Support", title: "Raft", rows: [
                when(num("raftLayers", "Raft top layers", 1, 4, 1, "", 0, "Turn the raft on in Others → Bed adhesion"), "adhesion", 3),
                when(num("raftMargin", "Raft expansion", 1, 15, 1, "mm"), "adhesion", 3),
                when(num("raftGap", "Raft contact Z distance", 0, 0.5, 0.05, "mm", 2), "adhesion", 3)]),
            SliceSection(editor: P, tab: "Others", title: "Bed adhesion", rows: [
                choice("adhesion", "Type", ["None", "Skirt", "Brim", "Raft"], [0, 1, 2, 3]),
                when(num("skirtLines", "Skirt loops", 1, 5, 1), "adhesion", 1),
                when(num("skirtDistance", "Skirt distance", 1, 10, 0.5, "mm", 1), "adhesion", 1),
                adv(when(num("skirtMinLength", "Skirt minimum length", 0, 500, 50, "mm", 0, "Filament primed by the skirt"), "adhesion", 1)),
                when(num("brimLines", "Brim loops", 1, 30, 1), "adhesion", 2)]),
            SliceSection(editor: P, tab: "Others", title: "Special mode", rows: [
                toggle("vase", "Spiral vase", "One spiralled outer wall; no infill or top")]),
            SliceSection(editor: P, tab: "Others", title: "Advanced", rows: [
                adv(choice("combing", "Avoid crossing walls", ["Off", "On", "Not on skins"], [0, 1, 2], "Travel inside the part instead of retracting")),
                adv(choice("repair", "Mesh repair", ["Off", "Union overlaps", "Stitch holes"], [0, 1, 8])),
                adv(num("sink", "Sink into bed", 0, 10, 0.5, "mm", 1, "Cut this much off the bottom"))]),
        ]
    }()

    public static func tabs(_ editor: String) -> [String] {
        var t: [String] = []
        for s in sections where s.editor == editor && !t.contains(s.tab) { t.append(s.tab) }
        return t
    }

    public static func sections(_ editor: String, tab: String, advanced: Bool) -> [SliceSection] {
        sections.compactMap { s in
            guard s.editor == editor, s.tab == tab else { return nil }
            var c = s
            c.rows = s.rows.filter { advanced || !$0.advanced }
            return c.rows.isEmpty ? nil : c
        }
    }

    public static func editor(for key: String) -> String {
        if key.hasPrefix("filament") { return "filament" }
        for s in sections where s.rows.contains(where: { $0.key == key }) { return s.editor }
        return "process"
    }

    public static func keys(for editor: String) -> [String] { defaults.keys.filter { self.editor(for: $0) == editor } }

    public static func row(_ key: String) -> SliceRow? {
        for s in sections { if let r = s.rows.first(where: { $0.key == key }) { return r } }
        return nil
    }

    /// Layer height for a quality preset: 30 … 70 % of the nozzle, rounded to 0.02 mm.
    static func presetLayer(_ nozzle: Double, _ preset: Int) -> Double {
        let f = 0.3 + 0.1 * Double(max(0, min(4, preset)))
        return max(0.04, (nozzle * f / 0.02).rounded() * 0.02)
    }

    public static let defaults: [String: SliceValue] = {
        let d: [String: Double] = [
            "nozzle": 0.6, "filamentDiameter": 1.75, "acceleration": 5000, "nozzleTemp": 220, "bedTemp": 60, "flow": 100,
            "quality": 1, "layerHeight": 0.24, "firstLayerHeight": 0.30, "lineWidth": 0.62, "firstLayerWidth": 120,
            "walls": 2, "topLayers": 4, "bottomLayers": 3, "infill": 15, "infillPattern": 0, "infillOverlap": 15, "wallsFirst": 0,
            "support": 0, "supportAngle": 50, "supportDensity": 15, "supportPattern": 1, "supportGap": 0.20, "supportXY": 0.7,
            "adhesion": 1, "skirtDistance": 3, "skirtLines": 1, "skirtMinLength": 0, "brimLines": 8,
            "raftMargin": 5, "raftGap": 0.25, "raftLayers": 2,
            "printSpeed": 120, "outerWallSpeed": 80, "innerWallSpeed": 120, "infillSpeed": 140, "skinSpeed": 100,
            "firstLayerSpeed": 30, "slowLayers": 4, "travelSpeed": 300,
            "fan": 100, "fanMax": 100, "fanFullLayer": 3, "minLayerTime": 6, "minSpeed": 10, "liftHead": 0,
            "auxFan": 0, "chamberFanPct": -1, "filamentDensity": 0,
            "retract": 1, "retractDistance": 0.8, "retractSpeed": 40, "zHop": 0, "retractMinTravel": 1.5,
            "retractMinExtrude": 0.1, "retractPrime": 0, "combing": 1, "vase": 0, "repair": 0, "sink": 0,
            "flowLimit": 1, "maxFlow": 21, "flowRaise": 0, "smartSupports": 0, "smartSpacing": 4, "smartTip": 1.0,
        ]
        var out = d.mapValues { SliceValue.number($0) }
        out["material"] = .text("PLA")
        out["filamentName"] = .text("")
        out["filamentColor"] = .text("#3C8CE6")
        return out
    }()

    static func stored() -> [String: Any] { ud.dictionary(forKey: key) ?? [:] }

    /// Defaults overlaid with the user's values.
    public static var current: [String: SliceValue] {
        var d = defaults
        for (k, v) in stored() where d[k] != nil { if let sv = SliceValue(v) { d[k] = sv } }
        return d
    }

    public static func number(_ k: String) -> Double { current[k]?.double ?? 0 }
    public static func string(_ k: String) -> String { current[k]?.string ?? "" }

    /// Picking a filament type loads its usual temperatures, fan and speeds (and forgets the stock profile's name and density).
    static func applyMaterial(_ m: String, into d: inout [String: Any]) {
        var noz = 220.0, bed = 60.0, fan = 100.0, outer = 80.0, all = 120.0
        switch m {
        case "PETG": noz = 240; bed = 70; fan = 40
        case "ABS": noz = 250; bed = 90; fan = 0
        case "ASA": noz = 260; bed = 100; fan = 20
        case "PC": noz = 270; bed = 110; fan = 0
        case "PA": noz = 290; bed = 80; fan = 0
        case "TPU": noz = 225; bed = 40; fan = 60; outer = 25; all = 30
        default: break
        }
        d["filamentName"] = ""
        d["filamentDensity"] = 0.0
        d["nozzleTemp"] = noz
        d["bedTemp"] = bed
        d["fan"] = fan
        let hot = ["ABS", "ASA", "PC", "PA"].contains(m)
        d["fanMax"] = max(fan, hot ? 30 : 100)
        d["maxFlow"] = SpeedPlan.typicalFlow(m)
        d["outerWallSpeed"] = outer
        for k in ["printSpeed", "innerWallSpeed", "infillSpeed", "skinSpeed"] { d[k] = m == "TPU" ? all : defaults[k]!.double }
    }

    /// One value, as the user changed it (with its side effects: material, nozzle, quality rules).
    public static func set(_ value: SliceValue, for k: String) {
        guard defaults[k] != nil else { return }
        if k == "nozzle", let p = SliceProfiles.printers.first(where: { abs(($0["nozzle"] as? Double ?? 0) - value.double) < 1e-6 }) {
            SliceProfiles.applyPrinter(p)
            return
        }
        var mine = stored()
        mine[k] = value.plist
        if k == "material", let m = value.string { applyMaterial(m, into: &mine) }
        applyNozzleRules(k, into: &mine)
        ud.set(mine, forKey: key)
        SliceProfiles.noteEdited(k)
    }

    /// Many values at once (a profile): clamped to each row's range, no side effects.
    static func apply(_ values: [String: Any], replacingAll: Bool = false) {
        var mine = replacingAll ? [:] : stored()
        for (k, raw) in values {
            guard let def = defaults[k], let v = SliceValue(raw) else { continue }
            switch (def, v) {
            case (.number, .number(let d)):
                if let r = row(k)?.range { mine[k] = max(r.lowerBound, min(r.upperBound, d)) } else { mine[k] = d }
            case (.text, .text(let s)): mine[k] = s
            default: continue
            }
        }
        applyNozzleRules("layerHeight", into: &mine)
        ud.set(mine, forKey: key)
    }

    static func applyNozzleRules(_ k: String, into mine: inout [String: Any]) {
        var cur = defaults
        for (kk, v) in mine { if let sv = SliceValue(v) { cur[kk] = sv } }
        let nozzle = cur["nozzle"]!.double
        if k == "nozzle" {
            mine["lineWidth"] = (nozzle * 1.05 / 0.02).rounded() * 0.02
            mine["firstLayerHeight"] = (nozzle * 0.5 / 0.02).rounded() * 0.02
            var q = Int(cur["quality"]!.double)
            if q < 0 { q = 2 }
            mine["quality"] = Double(q)
            mine["layerHeight"] = presetLayer(nozzle, q)
        } else if k == "quality" {
            mine["layerHeight"] = presetLayer(nozzle, Int(cur["quality"]!.double))
        } else if k == "layerHeight" {
            let lh = min(cur["layerHeight"]!.double, (nozzle * 0.75 / 0.02 + 1e-6).rounded(.down) * 0.02)
            mine["layerHeight"] = lh
            var match = -1
            for q in 0..<5 where abs(presetLayer(nozzle, q) - lh) < 1e-6 { match = q }
            mine["quality"] = Double(match)
        }
    }

    public static func resetToDefaults() { ud.removeObject(forKey: key) }

    public static func display(_ r: SliceRow) -> String {
        let v = current[r.key]
        switch r.kind {
        case .toggle: return (v?.double ?? 0) != 0 ? "On" : "Off"
        case .choice(let o, let vals):
            if let i = vals.firstIndex(where: { $0 == v || (v?.string == nil && abs($0.double - (v?.double ?? .nan)) < 1e-6) }) { return o[i] }
            return v?.string ?? String(v?.double ?? 0)
        case .number(_, _, _, let unit, let dec):
            let n = String(format: "%.\(dec)f", v?.double ?? 0)
            return unit.isEmpty ? n : "\(n) \(unit)"
        case .slider(_, _, _, let unit):
            let n = String(format: "%.0f", v?.double ?? 0)
            return unit.isEmpty ? n : "\(n) \(unit)"
        }
    }

    /// Whether a row applies with the current values (its `when` key).
    public static func applies(_ r: SliceRow) -> Bool {
        guard let w = r.when else { return true }
        let v = number(w)
        if let want = r.whenValue { return abs(v - want) < 1e-6 }
        return v != 0
    }
}

// MARK: - Profiles

/// ElegooSlicer's stock Centauri Carbon profiles (StockProfiles.plist, bundled) and the user's own presets.
/// Profile dictionaries: name, title, settings, and printers (stock) or printer (user presets).
public enum SliceProfiles {
    static let stateKey = "PDSliceProfile", presetsKey = "PDSlicePresets"
    public static let defaultPrinter = "Elegoo Centauri Carbon 0.6 nozzle"
    static let defaultProcess = "0.24mm Optimal @Elegoo CC 0.6 nozzle"
    static let defaultFilament = "Elegoo PLA @ECC"
    static var ud: UserDefaults { SliceSettings.defaultsStore }

    /// Where StockProfiles.plist is (the app sets this from its resource bundle).
    nonisolated(unsafe) public static var stockURL: URL?
    nonisolated(unsafe) private static var cache: [String: Any]?
    public static var stock: [String: Any] {
        if let cache { return cache }
        guard let u = stockURL, let d = NSDictionary(contentsOf: u) as? [String: Any] else { return [:] }
        cache = d
        return d
    }
    public typealias Profile = [String: Any]
    public static var printers: [Profile] { stock["printers"] as? [Profile] ?? [] }
    static func named(_ n: String?, in list: String) -> Profile? {
        guard let n else { return nil }
        return (stock[list] as? [Profile])?.first { $0["name"] as? String == n }
    }
    static func list(_ l: String, for printer: String?) -> [Profile] {
        (stock[l] as? [Profile] ?? []).filter { ($0["printers"] as? [String] ?? []).contains(printer ?? "") }
    }
    public static func processes(for printer: String?) -> [Profile] { list("processes", for: printer) }
    public static func filaments(for printer: String?) -> [Profile] { list("filaments", for: printer) }

    public static var state: [String: Any] { ud.dictionary(forKey: stateKey) ?? ["printer": defaultPrinter] }
    static func setState(_ s: [String: Any]) { ud.set(s, forKey: stateKey) }
    static func update(_ f: (inout [String: Any]) -> Void) { var s = state; f(&s); setState(s) }
    static func select(_ name: String?, editor: String, user: Bool) {
        update { st in
            st[editor] = name
            st["user" + editor] = user
            st["edited" + editor] = nil
        }
    }

    public static var currentPrinter: Profile? {
        let st = state
        var p = named(st["printer"] as? String, in: "printers")
        if p == nil, st["userprinter"] as? Bool == true { p = named(userPreset(st["printer"] as? String, editor: "printer")?["printer"] as? String, in: "printers") }
        let nozzle = SliceSettings.number("nozzle")
        if let p, abs((p["nozzle"] as? Double ?? 0) - nozzle) < 1e-6 { return p }
        return printers.first { abs(($0["nozzle"] as? Double ?? 0) - nozzle) < 1e-6 } ?? p
    }

    static func noteEdited(_ key: String) {
        let e = SliceSettings.editor(for: key)
        update { $0["edited" + e] = true }
    }

    public static func applyPrinter(_ printer: Profile) {
        guard let name = printer["name"] as? String else { return }
        let process = named(printer["defaultProcess"] as? String, in: "processes")
        var filament = named(state["filament"] as? String, in: "filaments")
        if !((filament?["printers"] as? [String])?.contains(name) ?? false) { filament = named(printer["defaultFilament"] as? String, in: "filaments") }
        var v: [String: Any] = printer["settings"] as? [String: Any] ?? [:]
        v.merge(process?["settings"] as? [String: Any] ?? [:]) { $1 }
        if var fv = filament?["settings"] as? [String: Any] {
            fv["filamentColor"] = nil   // keep the spool colour the user picked
            v.merge(fv) { $1 }
        }
        let keepUser = state["userfilament"] as? Bool ?? false
        let kept = state["filament"] as? String
        setState(["printer": name, "process": process?["name"] as? String ?? "",
                  "filament": (filament?["name"] as? String) ?? kept ?? "", "userfilament": filament == nil && keepUser])
        SliceSettings.apply(v)
    }

    public static func applyProcess(_ p: Profile) {
        select(p["name"] as? String, editor: "process", user: false)
        SliceSettings.apply(p["settings"] as? [String: Any] ?? [:])
    }

    public static func applyFilament(_ f: Profile) {
        select(f["name"] as? String, editor: "filament", user: false)
        var v = f["settings"] as? [String: Any] ?? [:]
        let ps = currentPrinter?["settings"] as? [String: Any] ?? [:]
        for k in ["retractDistance", "retractSpeed", "retractMinTravel", "zHop"] where v[k] == nil { if let x = ps[k] { v[k] = x } }
        SliceSettings.apply(v)
    }

    /// Where ImportedPresets.plist is, if the build has one (the app sets this).
    nonisolated(unsafe) public static var importedURL: URL?
    nonisolated(unsafe) private static var imported = false

    /// The user presets from ElegooSlicer / OrcaSlicer on the build computer (legacy/tools/import-user-presets.py)
    /// join the user presets once: each is added the first time a build carries it, unless one of that name exists;
    /// deleting one keeps it deleted. As the iPad app does.
    static func importBundledPresets() {
        guard !imported else { return }
        imported = true
        guard let u = importedURL else { return }
        importPresets(from: u, into: ud)
    }

    /// Adds the presets in an ImportedPresets.plist to the user presets in `ud`; returns how many were added.
    @discardableResult
    public static func importPresets(from u: URL, into ud: UserDefaults) -> Int {
        guard let d = NSDictionary(contentsOf: u) as? [String: Any],
              let incoming = d["presets"] as? [Profile], !incoming.isEmpty else { return 0 }
        var done = ud.array(forKey: "PDSliceImported") as? [String] ?? []
        var all = ud.array(forKey: presetsKey) as? [Profile] ?? []
        var added = 0
        for p in incoming {
            guard let name = p["name"] as? String, !name.isEmpty, let editor = p["editor"] as? String else { continue }
            let ident = "\(p["from"] as? String ?? "")|\(editor)|\(name)"
            if done.contains(ident) { continue }
            done.append(ident)
            if all.contains(where: { $0["name"] as? String == name && ($0["editor"] as? String ?? "process") == editor }) { continue }
            var m = p
            m["date"] = Date()
            all.append(m)
            added += 1
        }
        ud.set(done, forKey: "PDSliceImported")
        if added > 0 { ud.set(all, forKey: presetsKey) }
        return added
    }

    static var allUserPresets: [Profile] {
        importBundledPresets()
        return (ud.array(forKey: presetsKey) as? [Profile] ?? []).sorted {
            ($0["name"] as? String ?? "").localizedCaseInsensitiveCompare($1["name"] as? String ?? "") == .orderedAscending
        }
    }

    /// Printer presets are for any printer; filament and process presets belong to the printer they were saved on.
    public static func userPresets(_ editor: String) -> [Profile] {
        let printer = currentPrinter?["name"] as? String
        return allUserPresets.filter { p in
            guard (p["editor"] as? String ?? "process") == editor else { return false }
            return editor == "printer" || printer == nil || p["printer"] as? String == printer
                || ((p["printers"] as? [String])?.contains(printer!) ?? false)
        }
    }

    static func userPreset(_ name: String?, editor: String) -> Profile? {
        allUserPresets.first { $0["name"] as? String == name && ($0["editor"] as? String ?? "process") == editor }
    }

    public static func saveUserPreset(_ name: String, editor: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let printer = currentPrinter?["name"] as? String ?? defaultPrinter
        let cur = SliceSettings.current
        var values: [String: Any] = [:]
        for k in SliceSettings.keys(for: editor) { if let v = cur[k] { values[k] = v.plist } }
        var all = allUserPresets.filter { !($0["name"] as? String == name && ($0["editor"] as? String ?? "process") == editor) }
        all.append(["name": name, "editor": editor, "printer": printer, "date": Date(), "settings": values])
        ud.set(all, forKey: presetsKey)
        select(name, editor: editor, user: true)
    }

    public static func applyUserPreset(_ p: Profile) {
        let editor = p["editor"] as? String ?? "process"
        select(p["name"] as? String, editor: editor, user: true)
        SliceSettings.apply(p["settings"] as? [String: Any] ?? [:])
    }

    public static func deleteUserPreset(_ p: Profile) {
        let editor = p["editor"] as? String ?? "process"
        let all = allUserPresets.filter { !($0["name"] as? String == p["name"] as? String && ($0["editor"] as? String ?? "process") == editor) }
        ud.set(all, forKey: presetsKey)
        let st = state
        if st["user" + editor] as? Bool == true, st[editor] as? String == p["name"] as? String { update { $0["edited" + editor] = true } }
    }

    public static func resetToDefaults() {
        ud.removeObject(forKey: SliceSettings.key)
        setState(["printer": defaultPrinter, "filament": defaultFilament])
        guard let printer = named(defaultPrinter, in: "printers") else { return }
        applyPrinter(printer)
        if let p = named(defaultProcess, in: "processes") { applyProcess(p) }
    }

    /// What an editor's picker shows: the stock profile's title, or the user preset's name.
    public static func selectedTitle(_ editor: String) -> String? {
        let st = state
        guard let name = st[editor] as? String, !name.isEmpty else { return nil }
        if st["user" + editor] as? Bool == true { return name }
        let list = editor == "printer" ? "printers" : editor == "filament" ? "filaments" : "processes"
        let d = named(name, in: list)
        return d?["title"] as? String ?? d?["name"] as? String ?? name
    }
    public static func isEdited(_ editor: String) -> Bool { state["edited" + editor] as? Bool ?? false }
    public static func isUser(_ editor: String) -> Bool { state["user" + editor] as? Bool ?? false }

    /// "0.24mm Optimal · Elegoo PLA*"
    public static var summary: String {
        ["process", "filament"].map { e in
            let t = selectedTitle(e) ?? (e == "process" ? "Custom" : SliceSettings.string("material"))
            return isEdited(e) ? t + "*" : t
        }.joined(separator: " · ")
    }
}

// MARK: - Filament slots (CANVAS)

/// The four filament slots of a CANVAS print and the flushing volumes between them, as ElegooSlicer keeps them.
/// The model prints with the active slot, which mirrors the Filament editor.
public enum FilamentSlots {
    public static let count = 4
    static let slotsKey = "PDFilamentSlots", activeKey = "PDFilamentActiveSlot", flushKey = "PDFlushMatrix"
    static let mulKey = "PDFlushMultiplier", autoKey = "PDFlushAuto"
    static var ud: UserDefaults { SliceSettings.defaultsStore }
    public typealias Slot = [String: Any]

    static var defaultSlots: [Slot] {
        ["#000000", "#FFFF00", "#FF0000", "#00FF00"].map {
            ["title": "Generic PLA", "type": "PLA", "color": $0, "profile": "", "user": false, "nozzleTemp": 220]
        }
    }
    public static var slots: [Slot] {
        let a = ud.array(forKey: slotsKey) as? [Slot] ?? []
        return a.count == count ? a : defaultSlots
    }
    public static func slot(_ i: Int) -> Slot { slots[max(0, min(count - 1, i))] }
    public static var activeSlot: Int { max(0, min(count - 1, ud.integer(forKey: activeKey))) }

    @discardableResult static func store(_ i: Int, _ values: Slot) -> Bool {
        guard (0..<count).contains(i) else { return false }
        var a = slots
        var d = a[i]
        let oldColor = d["color"] as? String
        for (k, v) in values { d[k] = v }
        if NSDictionary(dictionary: d).isEqual(to: a[i]) { return false }
        a[i] = d
        ud.set(a, forKey: slotsKey)
        if autoFlush, oldColor != d["color"] as? String { recalculateFlush() }
        return true
    }

    public static func setSlot(_ i: Int, _ values: Slot) {
        guard store(i, values) else { return }
        if i == activeSlot, let c = values["color"] as? String { SliceSettings.set(.text(c), for: "filamentColor") }
    }

    public static func syncActiveFromSettings() {
        let s = SliceSettings.current
        let material = s["material"]?.string ?? "PLA"
        var title = SliceProfiles.selectedTitle("filament") ?? ""
        if title.isEmpty { title = (s["filamentName"]?.string ?? "").isEmpty ? "Generic " + material : s["filamentName"]!.string! }
        store(activeSlot, ["title": title, "type": material, "color": s["filamentColor"]?.string ?? "#3C8CE6",
                           "profile": SliceProfiles.state["filament"] as? String ?? "", "user": SliceProfiles.isUser("filament"),
                           "nozzleTemp": Int((s["nozzleTemp"]?.double ?? 220).rounded())])
    }

    static func genericFilament(_ type: String) -> SliceProfiles.Profile? {
        guard !type.isEmpty else { return nil }
        let printer = SliceProfiles.currentPrinter?["name"] as? String
        var any: SliceProfiles.Profile?
        for f in SliceProfiles.stock["filaments"] as? [SliceProfiles.Profile] ?? [] {
            guard f["vendor"] as? String == "Generic", (f["type"] as? String ?? "").caseInsensitiveCompare(type) == .orderedSame else { continue }
            if printer == nil || (f["printers"] as? [String] ?? []).contains(printer!) { return f }
            if any == nil { any = f }
        }
        return any
    }

    public static func setActiveSlot(_ i: Int) {
        guard (0..<count).contains(i), i != activeSlot else { return }
        syncActiveFromSettings()
        let s = slot(i)
        ud.set(i, forKey: activeKey)
        var user = s["user"] as? Bool ?? false
        let profile = s["profile"] as? String ?? ""
        var preset = profile.isEmpty ? nil : user ? SliceProfiles.userPreset(profile, editor: "filament") : SliceProfiles.named(profile, in: "filaments")
        if preset == nil { user = false; preset = genericFilament(s["type"] as? String ?? "") }
        if let preset { if user { SliceProfiles.applyUserPreset(preset) } else { SliceProfiles.applyFilament(preset) } }
        else if let t = s["type"] as? String, !t.isEmpty, t != SliceSettings.string("material") { SliceSettings.set(.text(t), for: "material") }
        if let c = s["color"] as? String, !c.isEmpty { SliceSettings.set(.text(c), for: "filamentColor") }
        syncActiveFromSettings()
    }

    public static func assign(_ profile: SliceProfiles.Profile, user: Bool, to i: Int) {
        guard (0..<count).contains(i) else { return }
        if i == activeSlot {
            if user { SliceProfiles.applyUserPreset(profile) } else { SliceProfiles.applyFilament(profile) }
            syncActiveFromSettings()
            return
        }
        let fs = profile["settings"] as? [String: Any] ?? [:]
        let title = user ? profile["name"] as? String : (profile["title"] as? String ?? profile["name"] as? String)
        let type = fs["material"] as? String ?? profile["type"] as? String ?? "PLA"
        let temp = (fs["nozzleTemp"] as? Double).map { Int($0) } ?? 0
        var v: Slot = ["title": title ?? "Filament", "type": type, "profile": profile["name"] as? String ?? "", "user": user,
                       "nozzleTemp": temp > 0 ? temp : 220]
        if user, let c = fs["filamentColor"] as? String, !c.isEmpty { v["color"] = c }
        store(i, v)
    }

    /// Copies each loaded CANVAS lane's type, colour and name into the slot with the same number. Returns how many.
    public static func fill(from lanes: [Lane]) -> Int {
        var n = 0, activeColor = false
        let active = activeSlot
        for lane in lanes where lane.hasFilament {
            let i = lane.number - 1
            guard (0..<count).contains(i) else { continue }
            var v: Slot = [:]
            if lane.color.count == 7 { v["color"] = lane.color.uppercased() }
            if i != active {
                let old = slot(i)
                let title = "\(lane.vendor) \(lane.filamentName.isEmpty ? lane.material : lane.filamentName)".trimmingCharacters(in: .whitespaces)
                if !lane.material.isEmpty { v["type"] = lane.material }
                if !title.isEmpty { v["title"] = title }
                if old["type"] as? String != lane.material || (!title.isEmpty && old["title"] as? String != title) || (old["profile"] as? String ?? "").isEmpty {
                    v["profile"] = ""; v["user"] = false
                }
            } else if v["color"] != nil { activeColor = true }
            store(i, v)
            n += 1
        }
        if activeColor, let c = slot(active)["color"] as? String { SliceSettings.set(.text(c), for: "filamentColor") }
        return n
    }

    // Flushing

    static let flushData: [(UInt32, UInt32, Int)] = [
        (0x000000,0x545454,236), (0x000000,0xF4EE2A,386), (0x000000,0x5E43B7,266), (0x000000,0x0A2989,236), (0xC12E1F,0x000000,26),
        (0xC12E1F,0x00AE42,326), (0xC12E1F,0xF4EE2A,356), (0xC12E1F,0xFF6A13,146), (0x00AE42,0x000000,26), (0x00AE42,0xC12E1F,146),
        (0x00AE42,0x545454,56), (0x00AE42,0xD1D3D5,266), (0x00AE42,0xF4EE2A,176), (0x00AE42,0x9D432C,86), (0x00AE42,0xFF6A13,206),
        (0x00AE42,0x8E9089,206), (0x545454,0xC12E1F,146), (0x545454,0x00AE42,116), (0x545454,0xD1D3D5,176), (0x545454,0x5B6579,86),
        (0x545454,0xF4EE2A,206), (0x545454,0x9D432C,86), (0x545454,0x5E43B7,56), (0x545454,0xFF6A13,236), (0x545454,0x8E9089,56),
        (0xD1D3D5,0xC12E1F,116), (0xD1D3D5,0x00AE42,116), (0xD1D3D5,0xF4EE2A,56), (0xD1D3D5,0x9D432C,86), (0xD1D3D5,0x5E43B7,86),
        (0xD1D3D5,0xFF6A13,86), (0x5B6579,0x000000,26), (0x5B6579,0xC12E1F,56), (0x5B6579,0x00AE42,26), (0x5B6579,0x545454,26),
        (0x5B6579,0xD1D3D5,56), (0x5B6579,0xF4EE2A,116), (0x5B6579,0x9D432C,56), (0x5B6579,0x5E43B7,26), (0x5B6579,0x0A2989,26),
        (0x5B6579,0xFF6A13,116), (0x5B6579,0x8E9089,26), (0xF4EE2A,0x000000,56), (0xF4EE2A,0xC12E1F,26), (0xF4EE2A,0x00AE42,86),
        (0xF4EE2A,0x545454,146), (0xF4EE2A,0x9D432C,86), (0xF4EE2A,0x5E43B7,146), (0xF4EE2A,0xFF6A13,26), (0x9D432C,0x000000,56),
        (0x9D432C,0xC12E1F,56), (0x9D432C,0x00AE42,176), (0x9D432C,0x545454,86), (0x9D432C,0xD1D3D5,236), (0x9D432C,0xF4EE2A,206),
        (0x9D432C,0x5E43B7,116), (0x9D432C,0x0A2989,86), (0x9D432C,0xFF6A13,116), (0x9D432C,0x8E9089,146), (0x5E43B7,0xC12E1F,176),
        (0x5E43B7,0x00AE42,116), (0x5E43B7,0x545454,56), (0x5E43B7,0xD1D3D5,206), (0x5E43B7,0x5B6579,116), (0x5E43B7,0xF4EE2A,206),
        (0x5E43B7,0x9D432C,86), (0x5E43B7,0x0A2989,56), (0x5E43B7,0xFF6A13,206), (0x5E43B7,0x8E9089,146), (0x0A2989,0x000000,26),
        (0x0A2989,0xC12E1F,266), (0x0A2989,0x00AE42,146), (0x0A2989,0x545454,86), (0x0A2989,0xD1D3D5,386), (0x0A2989,0x5B6579,176),
        (0x0A2989,0xF4EE2A,566), (0x0A2989,0x9D432C,206), (0x0A2989,0x5E43B7,116), (0x0A2989,0xFF6A13,326), (0x0A2989,0x8E9089,206),
        (0xFF6A13,0x000000,56), (0xFF6A13,0xC12E1F,26), (0xFF6A13,0x545454,86), (0xFF6A13,0xD1D3D5,146), (0xFF6A13,0xF4EE2A,146),
        (0xFF6A13,0x9D432C,56), (0xFF6A13,0x5E43B7,146), (0xFF6A13,0x0A2989,146), (0xFF6A13,0x8E9089,116), (0x8E9089,0xC12E1F,86),
        (0x8E9089,0x00AE42,56), (0x8E9089,0xD1D3D5,86), (0x8E9089,0xF4EE2A,206), (0x8E9089,0x9D432C,86), (0x8E9089,0xFF6A13,86),
    ]

    public static func rgb(_ hex: String) -> UInt32 {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else { return 0x808080 }
        return v
    }

    static func hsv(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        guard d > 0 else { return (0, mx > 0 ? d / mx : 0, mx) }
        var h: Float = mx == r ? fmodf((g - b) / d, 6) : mx == g ? (b - r) / d + 2 : (r - g) / d + 4
        h *= 60
        if h < 0 { h += 360 }
        return (h, d / mx, mx)
    }

    /// ElegooSlicer 1.5's FlushVolCalculator::calc_flush_vol_rgb.
    static func flushRGB(_ from: UInt32, _ to: UInt32) -> Int {
        func c(_ v: UInt32, _ s: UInt32) -> Float { Float((v >> s) & 255) / 255 }
        let (r1, g1, b1, r2, g2, b2) = (c(from, 16), c(from, 8), c(from, 0), c(to, 16), c(to, 8), c(to, 0))
        let (h1, s1, v1) = hsv(r1, g1, b1), (h2, s2, v2) = hsv(r2, g2, b2)
        let a1 = h1 / 180 * .pi, a2 = h2 / 180 * .pi
        let dx = cos(a1) * s1 * v1 - cos(a2) * s2 * v2, dy = sin(a1) * s1 * v1 - sin(a2) * s2 * v2
        var hs = min((dx * dx + dy * dy).squareRoot(), 1.2)
        let l1 = 0.3 * r1 + 0.59 * g1 + 0.11 * b1, l2 = 0.3 * r2 + 0.59 * g2 + 0.11 * b2
        let lf: Float
        if l2 >= l1 { lf = powf(l2 - l1, 0.7) * 560 } else { lf = (l1 - l2) * 80; hs = min(hs, 0.67 * v2 + 0.33 * v1) }
        let hf = 230 * hs
        return Int(max((lf * lf + hf * hf + hf * lf).squareRoot(), 60))
    }

    public static func flushVolume(from: String, to: String) -> Int {
        let a = rgb(from), b = rgb(to)
        if a == b { return 0 }
        let f = flushData.first { $0.0 == a && $0.1 == b }?.2 ?? flushRGB(a, b)
        return min(800, max(0, f))
    }

    public static var flushMatrix: [Double] {
        let a = ud.array(forKey: flushKey) as? [Double] ?? []
        return a.count == 16 ? a : [0, 145, 165, 210, 120, 0, 165, 115, 180, 135, 0, 165, 120, 155, 175, 0]
    }
    public static func flush(from a: Int, to b: Int) -> Double {
        guard a != b, (0..<count).contains(a), (0..<count).contains(b) else { return 0 }
        return flushMatrix[a * count + b]
    }
    public static func setFlush(_ mm3: Double, from a: Int, to b: Int) {
        guard a != b, (0..<count).contains(a), (0..<count).contains(b) else { return }
        var m = flushMatrix
        m[a * count + b] = max(0, min(900, mm3.rounded()))
        ud.set(m, forKey: flushKey)
        ud.set(false, forKey: autoKey)
    }
    public static var flushMultiplier: Double {
        get { ud.object(forKey: mulKey) == nil ? 1 : max(0, min(3, ud.double(forKey: mulKey))) }
        set { ud.set(max(0, min(3, (newValue * 10).rounded() / 10)), forKey: mulKey) }
    }
    public static var autoFlush: Bool {
        get { ud.bool(forKey: autoKey) }
        set { ud.set(newValue, forKey: autoKey); if newValue { recalculateFlush() } }
    }
    public static func recalculateFlush() {
        let s = slots
        var m: [Double] = []
        for a in 0..<count { for b in 0..<count { m.append(a == b ? 0 : Double(flushVolume(from: s[a]["color"] as? String ?? "", to: s[b]["color"] as? String ?? ""))) } }
        ud.set(m, forKey: flushKey)
    }

    public static var signature: String {
        let p = slots.map { "\($0["title"] ?? "")/\($0["type"] ?? "")/\($0["color"] ?? "")/\($0["nozzleTemp"] ?? "")" }
        return "T\(activeSlot)|\(p.joined(separator: ";"))|\(flushMatrix.map { String($0) }.joined(separator: ","))|\(flushMultiplier)"
    }
}
