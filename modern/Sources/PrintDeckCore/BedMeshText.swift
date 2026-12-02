import Foundation

/// Bed meshes from text, for printers without Moonraker (Elegoo's firmware keeps its meshes in Klipper's config
/// files but has no network API for them): the meshbridge helper's JSON (legacy/meshbridge), a Moonraker `bed_mesh`
/// object, a Klipper `[bed_mesh …]` block (the Centauri's one-line `points :` or standard Klipper's rows) or a
/// `BED_MESH_OUTPUT` dump. A port of the iPad app's PDMesh parsers.
public enum BedMeshText {
    public static func parse(_ text: String) -> BedMesh? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{"), let j = (try? J.parse(Data(t.utf8))) as? [String: Any] { return fromJSON(j) }
        // Klipper's SAVE_CONFIG section of printer.cfg puts "#*# " before every line.
        let plain = t.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            let l = line.drop { $0 == " " }
            return l.hasPrefix("#*#") ? l.dropFirst(3) : line
        }.joined(separator: "\n")
        return fromKlipper(plain)
    }

    static func rows(_ v: Any?) -> [[Double]]? {
        guard let a = v as? [Any], a.count >= 2 else { return nil }
        var out: [[Double]] = []
        for r in a {
            guard let row = r as? [Any], row.count >= 2 else { return nil }
            out.append(row.map { J.double($0) ?? 0 })
        }
        return out
    }

    static func fromJSON(_ j: [String: Any]) -> BedMesh? {
        // Moonraker's reply to /printer/objects/query?bed_mesh, or the object itself.
        if let bm = J.dict(J.dict(J.dict(j, "result"), "status"), "bed_mesh") { return fromJSON(bm) }
        if let z = rows(j["z"]) {   // meshbridge
            let mn = (J.array(j, "min") ?? []).compactMap { J.double($0) }, mx = (J.array(j, "max") ?? []).compactMap { J.double($0) }
            return BedMesh(profile: J.string(j, "profile") ?? "", probed: z, mesh: [],
                           minX: mn.first ?? 0, minY: mn.count > 1 ? mn[1] : 0,
                           maxX: mx.first ?? Double(z[0].count - 1), maxY: mx.count > 1 ? mx[1] : Double(z.count - 1))
        }
        if let probed = rows(j["probed_matrix"]) ?? rows(j["mesh_matrix"]) {
            let mn = (J.array(j, "mesh_min") ?? []).compactMap { J.double($0) }, mx = (J.array(j, "mesh_max") ?? []).compactMap { J.double($0) }
            return BedMesh(profile: J.string(j, "profile_name") ?? "", probed: probed, mesh: rows(j["mesh_matrix"]) ?? [],
                           minX: mn.first ?? 0, minY: mn.count > 1 ? mn[1] : 0,
                           maxX: mx.first ?? Double(probed[0].count - 1), maxY: mx.count > 1 ? mx[1] : Double(probed.count - 1))
        }
        return nil
    }

    /// A line's numbers (comma or space separated, after a "//" or "Recv:"), or nil when it has a word in it.
    static func numbers(_ line: Substring) -> [Double]? {
        var l = line.trimmingCharacters(in: .whitespaces)
        for p in ["//", "Recv:"] where l.hasPrefix(p) { l = String(l.dropFirst(p.count)).trimmingCharacters(in: .whitespaces) }
        let parts = l.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" })
        var out: [Double] = []
        for p in parts {
            guard let v = Double(p) else { return nil }
            out.append(v)
        }
        return out.count >= 2 ? out : nil
    }

    static func value(_ text: String, _ key: String) -> [Double]? {
        guard let r = text.range(of: key) else { return nil }
        var rest = text[r.upperBound...]
        if let nl = rest.firstIndex(where: \.isNewline) { rest = rest[..<nl] }
        let s = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t=:"))
        let n = s.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).compactMap { Double($0) }
        return n.isEmpty ? nil : n
    }

    static func fromKlipper(_ text: String) -> BedMesh? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(where: {
            let l = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return l.hasPrefix("points") && (l.contains(":") || l.contains("="))
        }) else { return fromDump(lines, text) }
        var pts: [Double] = []
        let first = lines[start]
        if let d = first.firstIndex(where: { $0 == ":" || $0 == "=" }), let n = numbers(first[first.index(after: d)...]) { pts += n }
        var end = lines.count
        for i in (start + 1)..<lines.count {
            if let n = numbers(lines[i]) { pts += n } else { end = i; break }
        }
        guard pts.count >= 4 else { return nil }
        var scopeEnd = lines.count
        for i in end..<lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces).lowercased()
            if (l.hasPrefix("points") && l.contains(":")) || l.hasPrefix("[bed_mesh") { scopeEnd = i; break }
        }
        let scope = lines[start..<scopeEnd].joined(separator: "\n")
        var xc = Int(value(scope, "x_count")?.first ?? 0), yc = Int(value(scope, "y_count")?.first ?? 0)
        if xc <= 0 && yc <= 0 { xc = Int(Double(pts.count).squareRoot().rounded()); yc = xc }
        else if xc <= 0 { xc = pts.count / max(1, yc) }
        else if yc <= 0 { yc = pts.count / max(1, xc) }
        guard xc >= 2, yc >= 2, xc * yc <= pts.count else { return nil }
        let mn = value(scope, "mesh_min") ?? [value(scope, "min_x")?.first ?? 0, value(scope, "min_y")?.first ?? 0]
        let mx = value(scope, "mesh_max") ?? [value(scope, "max_x")?.first ?? Double(xc - 1), value(scope, "max_y")?.first ?? Double(yc - 1)]
        let grid = (0..<yc).map { r in (0..<xc).map { c in pts[r * xc + c] } }
        return BedMesh(profile: "pasted", probed: grid, mesh: [], minX: mn[0], minY: mn.count > 1 ? mn[1] : 0,
                       maxX: mx[0], maxY: mx.count > 1 ? mx[1] : Double(yc - 1))
    }

    /// Rows of numbers with no "points" keyword (a BED_MESH_OUTPUT dump).
    static func fromDump(_ lines: [Substring], _ text: String) -> BedMesh? {
        var grid: [[Double]] = []
        for l in lines {
            if let n = numbers(l) { grid.append(n) }
            else if grid.count >= 2 { break }
            else { grid = [] }
        }
        guard grid.count >= 2, let w = grid.first?.count, grid.allSatisfy({ $0.count == w }) else { return nil }
        return BedMesh(profile: "pasted", probed: grid, mesh: [],
                       minX: value(text, "min_x")?.first ?? 0, minY: value(text, "min_y")?.first ?? 0,
                       maxX: value(text, "max_x")?.first ?? Double(w - 1), maxY: value(text, "max_y")?.first ?? Double(grid.count - 1))
    }

    /// A mesh as meshbridge JSON (what `parse` reads back), for keeping the last one on the phone.
    public static func json(_ m: BedMesh) -> String {
        let o: [String: Any] = ["nx": m.probed.first?.count ?? 0, "ny": m.probed.count, "min": [m.minX, m.minY],
                                "max": [m.maxX, m.maxY], "z": m.probed, "profile": m.profile]
        return (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// A made-up mesh (a gentle saddle with one high corner) for seeing how the page works without a printer's mesh.
    public static let demo: BedMesh = {
        let n = 9
        let z = (0..<n).map { gy in (0..<n).map { gx -> Double in
            let u = Double(gx) / Double(n - 1) * 2 - 1, v = Double(gy) / Double(n - 1) * 2 - 1
            return (0.06 * (u * u - v * v) + 0.05 * max(0, u + v - 1)).rounded(toPlaces: 4)
        } }
        return BedMesh(profile: "demo", probed: z, mesh: [], minX: 20, minY: 20, maxX: 236, maxY: 236)
    }()
}

private extension Double {
    func rounded(toPlaces p: Int) -> Double { let f = pow(10, Double(p)); return (self * f).rounded() / f }
}
