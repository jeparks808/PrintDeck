#if os(iOS)
import SwiftUI
import CoreText
import PrintDeckCore

/// The Design page's state: the open design, the selection, undo / redo, the canvas and the long jobs (grouping,
/// making parts, importing, sending to the slicer). Designs save themselves a moment after each change.
@Observable @MainActor
final class DesignModel {
    static let colors: [UInt32] = [0x3B8FE0, 0xE0503B, 0xF0A030, 0xF0D040, 0x50C060, 0x9A60D0, 0xE8E8E8, 0x505860]
    static let colorNames = ["Blue", "Red", "Orange", "Yellow", "Green", "Purple", "White", "Grey"]

    @ObservationIgnored let canvas = DesignCanvas()
    var name = "Design 1"
    private(set) var shapes: [DesignShape] = []
    private(set) var selection = IndexSet()
    private var undoStack: [[DesignShape]] = []
    private var redoStack: [[DesignShape]] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// "Combining shapes…" while a long job runs (the page is locked), nil when idle.
    var busy: String?
    var progress: Double?
    var readout: String?
    /// The canvas tool waiting for a tap (workplane, ruler, align, mirror).
    var tool = DesignCanvas.Tool.none { didSet { if canvas.tool != tool { canvas.tool = tool } } }
    private(set) var hasWorkplane = false
    private(set) var hasRuler = false
    var hiddenCount: Int { shapes.filter(\.hidden).count }
    var alert: (title: String, message: String)?
    /// Send to slicer's result.
    var exported: URL?
    /// Tinkercad-style sizes beside the selection while a Select handle is dragged.
    var labels: [CanvasLabel] = []
    /// A tapped Select handle asking for its number (DesignView shows the prompt).
    var valueRequest: DesignPrompt?
    /// Bumped whenever shapes move, so the inspector's numbers refresh during drags.
    var revision = 0

    var gizmo: Int { didSet { canvas.gizmo = gizmo; UserDefaults.standard.set(gizmo, forKey: "PDDesignGizmo") } }
    var snap: Float { didSet { canvas.snap = snap; UserDefaults.standard.set(snap, forKey: "PDDesignSnap") } }
    var multiSelect = false { didSet { canvas.multiSelect = multiSelect } }
    var uniformScale: Bool { didSet { canvas.uniformScale = uniformScale; UserDefaults.standard.set(uniformScale, forKey: "PDDesignUniformScale") } }
    var fromCentre: Bool { didSet { canvas.fromCentre = fromCentre; UserDefaults.standard.set(fromCentre, forKey: "PDDesignFromCentre") } }
    var turnStep: Float = 15
    /// The last model Claude made, so "Change it" can send it back (and replace it, if it's still as it came).
    var aiLast: (design: AIDesign, prompt: String, shapes: [DesignShape])?
    private var nextColor = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        gizmo = d.integer(forKey: "PDDesignGizmo")
        snap = d.object(forKey: "PDDesignSnap") == nil ? 1 : d.float(forKey: "PDDesignSnap")
        uniformScale = d.bool(forKey: "PDDesignUniformScale")
        fromCentre = d.bool(forKey: "PDDesignFromCentre")
        canvas.fromCentre = fromCentre
        canvas.gizmo = gizmo
        canvas.snap = snap
        canvas.uniformScale = uniformScale
        canvas.selectionChanged = { [weak self] sel in self?.selection = sel }
        canvas.willMove = { [weak self] in self?.remember() }
        canvas.moved = { [weak self] done in
            guard let self else { return }
            shapes = canvas.shapes
            revision += 1
            if done { scheduleSave() }
        }
        canvas.readoutChanged = { [weak self] t in self?.readout = t }
        canvas.labelsChanged = { [weak self] l in self?.labels = l }
        canvas.toolChanged = { [weak self] t in if self?.tool != t { self?.tool = t } }
        canvas.workplaneChanged = { [weak self] on in self?.hasWorkplane = on }
        canvas.rulerChanged = { [weak self] on in self?.hasRuler = on }
        canvas.alignTapped = { [weak self] a, m in self?.align(axis: a, mode: m) }
        canvas.mirrorTapped = { [weak self] a in self?.mirror(a) }
        Self.setUpText()
        canvas.handleTapped = { [weak self] kind, axis in self?.valueRequest = kind == 0 ? .size(axis) : .position(axis) }
        Self.installTestHouse()
        let last = d.string(forKey: "PDDesignLast")
        if let last, Design.savedNames().contains(last) { open(last) } else { newDesign() }
    }

    var selected: [DesignShape] { selection.filter { $0 < shapes.count }.map { shapes[$0] } }
    var single: DesignShape? { selection.count == 1 ? selected.first : nil }

    // MARK: Changes

    /// Takes an undo snapshot (call before changing the shapes).
    func remember() {
        undoStack.append(shapes)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack = []
    }

    private func set(_ s: [DesignShape], selecting sel: IndexSet? = nil) {
        shapes = s
        selection = (sel ?? selection).filteredIndexSet { $0 < s.count }
        canvas.shapes = s
        canvas.selection = selection
        revision += 1
        scheduleSave()
    }

    /// Changes the selected shapes (with an undo step).
    func edit(_ f: (inout DesignShape) -> Void) {
        guard !selection.isEmpty, busy == nil else { return }
        remember()
        var s = shapes
        for k in selection where k < s.count { f(&s[k]) }
        set(s)
    }

    func select(_ sel: IndexSet) {
        selection = sel
        canvas.selection = sel
    }

    func undo() {
        guard let prev = undoStack.popLast(), busy == nil else { return }
        redoStack.append(shapes)
        set(prev, selecting: [])
    }

    func redo() {
        guard let next = redoStack.popLast(), busy == nil else { return }
        undoStack.append(shapes)
        set(next, selecting: [])
    }

    // MARK: Designs

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        var d = Design(name: name, shapes: shapes)
        d.save()
        shapes = d.shapes   // groups now carry their stored mesh ids
        canvas.shapes = shapes
        UserDefaults.standard.set(name, forKey: "PDDesignLast")
    }

    func newDesign() {
        if !shapes.isEmpty { save() }
        name = Design.unusedName("Design")
        undoStack = []; redoStack = []
        set([], selecting: [])
        canvas.fitView()
        save()
    }

    func open(_ n: String) {
        if !shapes.isEmpty, n != name { save() }
        busy = "Opening…"
        Task {
            let d = await Task.detached { Design.load(n) }.value
            busy = nil
            guard let d else { alert = ("Couldn't open \(n)", "The file may be damaged."); return }
            name = d.name
            undoStack = []; redoStack = []
            set(d.shapes, selecting: [])
            canvas.fitView()
            UserDefaults.standard.set(name, forKey: "PDDesignLast")
        }
    }

    func duplicateDesign() {
        save()
        name = Design.unusedName(name + " copy")
        save()
    }

    func rename(_ to: String) {
        let to = to.trimmingCharacters(in: .whitespaces)
        guard !to.isEmpty, to != name else { return }
        save()
        if Design.rename(name, to: to) { name = to; save() } else { alert = ("Couldn't rename", "There is already a design called \(to).") }
    }

    func deleteDesign() {
        saveTask?.cancel()
        Design.delete(name)
        shapes = []
        if let next = Design.savedNames().first { open(next) } else { newDesign() }
    }

    func delete(named n: String) {
        if n == name { deleteDesign() } else { Design.delete(n) }
    }

    /// Writes "Test - house" (walls, roof, chimney, door, windows, step) once, for testing Send to slicer and slicing.
    static func installTestHouse() {
        guard !UserDefaults.standard.bool(forKey: "PDTestHouseInstalled") else { return }
        UserDefaults.standard.set(true, forKey: "PDTestHouseInstalled")
        guard !Design.savedNames().contains("Test - house") else { return }
        func shape(_ k: String, _ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32) -> DesignShape? {
            guard var s = DesignShape.make(kind: k, size: Vec3(w, d, h), x: x, y: y) else { return nil }
            var m = s.matrix
            m.m[14] = z + h / 2
            s.matrix = m
            s.color = c
            return s
        }
        let cx: Float = 128, cy: Float = 128
        var d = Design(name: "Test - house", shapes: [
            shape("box", cx, cy, 0, 40, 30, 24, 0xE8D8B0),           // walls
            shape("roof", cx, cy, 24, 46, 36, 16, 0xC04030),         // roof
            shape("box", cx + 12, cy + 6, 28, 6, 6, 18, 0x806050),   // chimney
            shape("box", cx, cy - 15, 0, 10, 3, 16, 0x704020),       // door
            shape("box", cx - 13, cy - 15, 9, 8, 2, 8, 0x60A0E0),    // window, left
            shape("box", cx + 13, cy - 15, 9, 8, 2, 8, 0x60A0E0),    // window, right
            shape("cylinder", cx, cy - 18, 0, 14, 8, 2, 0x909090),   // front step
            shape("sphere", cx + 12, cy + 6, 45, 6, 6, 6, 0xDDDDDD), // smoke puff on the chimney
        ].compactMap { $0 })
        d.save()
    }

    // MARK: Adding

    /// A spot near the middle of the view not already taken by a shape's centre.
    private func freeSpot() -> (Float, Float) {
        let f = canvas.focusPoint, s = max(1, snap)
        var x = (f.x / s).rounded() * s, y = (f.y / s).rounded() * s
        for _ in 0..<20 {
            let taken = shapes.contains { o in abs((o.worldMin.x + o.worldMax.x) / 2 - x) < 1 && abs((o.worldMin.y + o.worldMax.y) / 2 - y) < 1 }
            if !taken { break }
            x += 10; y += 10
        }
        return (x, y)
    }

    private func add(_ sh: DesignShape) {
        var sh = sh
        if !sh.hole { sh.color = Self.colors[nextColor % 6]; nextColor += 1 }
        if let w = canvas.workplane {   // stand it on the workplane instead of the plate, centred where it meets the face
            let c = (sh.worldMin + sh.worldMax) * 0.5
            sh.matrix = w * .translation(-c.x, -c.y, -sh.worldMin.z) * sh.matrix
        }
        remember()
        set(shapes + [sh], selecting: [shapes.count])
    }

    func addShape(_ kind: String, hole: Bool) {
        guard busy == nil else { return }
        var size = Vec3(20, 20, 20)
        if kind == "dome" { size.z = 10 } else if kind == "torus" { size = Vec3(30, 30, 8) }
        let (x, y) = freeSpot()
        guard var s = DesignShape.make(kind: kind, size: size, x: x, y: y) else { return }
        s.hole = hole
        add(s)
    }

    /// Makes a library part (or remakes `replacing` with new parameters) in the background.
    func makePart(_ type: String, _ p: [String: Double], replacing: Int? = nil) {
        guard busy == nil else { return }
        DesignParts.remember(p, for: type)
        busy = replacing == nil ? "Making the part…" : "Updating the part…"
        let (x, y) = freeSpot()
        let old = replacing.map { shapes[$0] }
        Task {
            let made = await Task.detached { () -> DesignShape? in
                if let old { return old.withParameters(p) }
                return DesignParts.part(type, p, x: x, y: y)
            }.value
            busy = nil
            guard let made else { alert = ("Couldn't make the part", "Try other sizes."); return }
            if let k = replacing, k < shapes.count {
                remember()
                var s = shapes
                s[k] = made
                set(s, selecting: [k])
            } else { add(made) }
        }
    }

    func setOptions(_ o: [String: Double], for k: Int) {
        guard k < shapes.count, busy == nil else { return }
        DesignParts.remember(o, for: "shape." + shapes[k].kind)
        let s0 = shapes[k]
        busy = "Remaking the shape…"
        Task {
            let made = await Task.detached { s0.withOptions(o) }.value
            busy = nil
            guard let made, k < shapes.count else { alert = ("Couldn't make that", "Try other options."); return }
            remember()
            var s = shapes
            s[k] = made
            set(s)
        }
    }

    func importModel(_ url: URL) {
        guard busy == nil else { return }
        busy = "Bringing in the model…"
        let (x, y) = freeSpot()
        Task {
            let access = url.startAccessingSecurityScopedResource()
            let r = await Task.detached { Result { try DesignShape.fromModelFile(url, x: x, y: y) } }.value
            if access { url.stopAccessingSecurityScopedResource() }
            busy = nil
            switch r {
            case .success(let s): add(s); canvas.fitView()
            case .failure(let e): alert = ("Couldn't bring in the model", e.localizedDescription)
            }
        }
    }

    func download(_ link: String) {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            alert = ("Not a link", "Paste a link to an STL, OBJ or 3MF file."); return
        }
        busy = "Downloading…"
        Task {
            do {
                let (tmp, resp) = try await URLSession.shared.download(from: url)
                var name = resp.suggestedFilename ?? url.lastPathComponent
                if !ModelFile.extensions.contains((name as NSString).pathExtension.lowercased()) {
                    let zip = (try? Data(contentsOf: tmp, options: .alwaysMapped)).map(ModelFile.is3MF) ?? false
                    name += zip ? ".3mf" : ".stl"
                }
                let dest = DesignFiles.root.appendingPathComponent(DesignFiles.safe(name))
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                busy = nil
                importModel(dest)
            } catch {
                busy = nil
                alert = ("Download failed", error.localizedDescription)
            }
        }
    }

    func saveToLibrary(name: String) {
        guard let s = single else { return }
        let dir = DesignFiles.library
        var base = DesignFiles.safe(name.trimmingCharacters(in: .whitespaces))
        if base.isEmpty { base = "Part" }
        var url = dir.appendingPathComponent(base + ".stl")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent("\(base) \(i).stl"); i += 1 }
        do { try s.writeSTL(to: url) } catch { alert = ("Couldn't save the part", error.localizedDescription) }
    }

    // MARK: Inspector

    private func keepBottom(_ z: Float, _ s: inout [DesignShape], _ idx: IndexSet) {
        var lo: Float = 1e30
        for k in idx { lo = min(lo, s[k].worldMin.z) }
        guard lo < 1e29 else { return }
        for k in idx { var m = s[k].matrix; m.m[14] += z - lo; s[k].matrix = m }
    }

    var bounds: (Vec3, Vec3)? {
        guard !selected.isEmpty else { return nil }
        var lo = Vec3(1e30, 1e30, 1e30), hi = Vec3(-1e30, -1e30, -1e30)
        for s in selected { lo = .min(lo, s.worldMin); hi = .max(hi, s.worldMax) }
        return (lo, hi)
    }

    func setSize(_ v: Float, axis a: Int) {
        guard let k = selection.first, selection.count == 1 else { return }
        let old = shapes[k].axisLengths[a], v = max(0.1, min(1000, v))
        guard old > 0, abs(v - old) > 1e-4 else { return }
        remember()
        var s = shapes
        let bottom = s[k].worldMin.z
        var m = s[k].matrix
        for i in 0..<3 { m.m[a * 4 + i] *= v / old }
        s[k].matrix = m
        _ = s[k].remakeOptionsMesh()
        keepBottom(bottom, &s, [k])
        set(s)
    }

    func stepSize(_ a: Int, _ dir: Int) {
        guard let s = single else { return }
        let st = snap, cur = s.axisLengths[a]
        let v = dir > 0 ? (cur / st + 1e-3).rounded(.down) * st + st : (cur / st - 1e-3).rounded(.up) * st - st
        setSize(max(st, v), axis: a)
    }

    func position(_ a: Int) -> Float {
        guard let (lo, hi) = bounds else { return 0 }
        return a == 2 ? lo.z : (lo[a] + hi[a]) / 2
    }

    func setPosition(_ v: Float, axis a: Int) {
        let d = v - position(a)
        guard abs(d) > 1e-4 else { return }
        edit { var m = $0.matrix; m.m[12 + a] += d; $0.matrix = m }
    }

    func stepPosition(_ a: Int, _ dir: Int) {
        let st = snap, cur = position(a)
        setPosition(dir > 0 ? (cur / st + 1e-3).rounded(.down) * st + st : (cur / st - 1e-3).rounded(.up) * st - st, axis: a)
    }

    private func aboutCentre(_ t: Mat4) -> Mat4 {
        guard let (lo, hi) = bounds else { return .identity }
        let c = (lo + hi) * 0.5
        return .translation(c.x, c.y, c.z) * t * .translation(-c.x, -c.y, -c.z)
    }

    func turn(_ axis: Int, _ dir: Int) {
        guard let (lo, _) = bounds, busy == nil else { return }
        let ang = turnStep * .pi / 180 * Float(dir)
        let t = aboutCentre(.rotation(ang, axis == 0 ? 1 : 0, axis == 1 ? 1 : 0, axis == 2 ? 1 : 0))
        remember()
        var s = shapes
        for k in selection { s[k].matrix = t * s[k].matrix }
        keepBottom(lo.z, &s, selection)
        set(s)
    }

    func cycleTurnStep() { turnStep = turnStep == 15 ? 45 : turnStep == 45 ? 90 : turnStep == 90 ? 5 : 15 }

    func mirror(_ axis: Int) {
        let t = aboutCentre(.scale(axis == 0 ? -1 : 1, axis == 1 ? -1 : 1, axis == 2 ? -1 : 1))
        edit { $0.matrix = t * $0.matrix }
    }

    func resetRotation() {
        edit { s in
            let bottom = s.worldMin.z
            var m = s.matrix
            let c = (0..<3).map { m.column($0) }
            var flip = -1   // a mirrored shape stays mirrored: along the axis that points most backwards
            if c[0].dot(c[1].cross(c[2])) < 0 {
                var worst: Float = 2
                for i in 0..<3 { let l = c[i].length, k = l > 0 ? c[i][i] / l : 0; if k < worst { worst = k; flip = i } }
            }
            for i in 0..<3 {
                let l = c[i].length * (i == flip ? -1 : 1)
                m.setColumn(i, Vec3(i == 0 ? l : 0, i == 1 ? l : 0, i == 2 ? l : 0))
            }
            s.matrix = m
            if abs(bottom) < 0.05 { var n = s.matrix; n.m[14] -= s.worldMin.z; s.matrix = n }
        }
    }

    func setScale(_ v: Float, axis a: Int) {
        guard let cur = canvas.scalePercent(), abs(max(0.1, min(200, v)) - cur[a]) >= 0.05, busy == nil else { return }
        remember()
        canvas.setScalePercent(v, axis: a)
        shapes = canvas.shapes
        revision += 1
        scheduleSave()
    }

    func stepScale(_ a: Int, _ dir: Int) {
        guard let cur = canvas.scalePercent() else { return }
        let st: Float = cur[a] <= 10 && dir < 0 ? 1 : 5
        let v = dir > 0 ? (cur[a] / st + 1e-3).rounded(.down) * st + st : (cur[a] / st - 1e-3).rounded(.up) * st - st
        setScale(max(0.1, v), axis: a)
    }

    func setHole(_ hole: Bool) { edit { $0.hole = hole } }
    var selectionLocked: Bool { selected.contains(where: \.locked) }
    func setLocked(_ on: Bool) { edit { $0.locked = on } }
    func setColor(_ c: UInt32) { edit { $0.color = c; $0.hole = false } }

    func duplicate() {
        guard !selection.isEmpty, busy == nil else { return }
        remember()
        var s = shapes, sel = IndexSet()
        for k in selection {
            var c = s[k].duplicated()
            var m = c.matrix
            m.m[12] += 10; m.m[13] += 10
            c.matrix = m
            s.append(c)
            sel.insert(s.count - 1)
        }
        set(s, selecting: sel)
    }

    func deleteSelection() {
        guard !selection.isEmpty, busy == nil else { return }
        remember()
        var s = shapes
        s.remove(atOffsets: selection)
        set(s, selecting: [])
    }

    func dropToPlate() { edit { var m = $0.matrix; m.m[14] -= $0.worldMin.z; $0.matrix = m } }

    func selectAll() { select(IndexSet(shapes.indices.filter { !shapes[$0].hidden })) }

    // MARK: Hide, ruler

    /// Hides the selection (Tinkercad's light bulb): not drawn, not picked, not sent to the slicer.
    func hideSelection() {
        edit { $0.hidden = true }
        select([])
    }

    func showAll() {
        guard hiddenCount > 0 else { return }
        remember()
        let was = Set(shapes.indices.filter { shapes[$0].hidden })
        set(shapes.map { var x = $0; x.hidden = false; return x }, selecting: IndexSet(was))
    }

    /// A ruler number tapped: type it (10/11 distance from the ruler in X/Y, 12–14 size, 15 lift).
    func labelTapped(_ id: Int) {
        switch id {
        case 10, 11: valueRequest = .ruler(id - 10)
        case 12, 13, 14: if single != nil { valueRequest = .size(id - 12) }
        case 15: valueRequest = .position(2)
        default: break
        }
    }

    func rulerOffset(_ a: Int) -> Float {
        guard let r = canvas.ruler, let (lo, _) = bounds else { return 0 }
        return lo[a] - r[a]
    }

    func setRulerOffset(_ v: Float, axis a: Int) {
        let d = v - rulerOffset(a)
        guard abs(d) > 1e-4 else { return }
        edit { var m = $0.matrix; m.m[12 + a] += d; $0.matrix = m }
    }

    func clearWorkplane() { canvas.workplane = nil }
    func putRulerAway() { canvas.ruler = nil }

    // MARK: Text

    static let fonts: [(name: String, title: String)] = [("HelveticaNeue-Bold", "Sans"), ("AvenirNext-Heavy", "Round"),
        ("Georgia-Bold", "Serif"), ("Courier-Bold", "Typewriter"), ("MarkerFelt-Wide", "Marker"), ("Futura-CondensedExtraBold", "Condensed")]

    /// Letters & numbers: the text's outlines from CoreText, extruded, as a shape on the plate.
    func addText(_ text: String, font: String, height: Float, depth: Float) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil, !t.isEmpty else { return }
        busy = "Making the text…"
        let (x, y) = freeSpot()
        Task {
            let r = await Task.detached { () -> Result<DesignShape, Error> in
                Result {
                    guard let tris = DesignParts.text(t, font: font, size: height, depth: depth) else { throw DesignError("Nothing to draw.") }
                    return try DesignShape.fromTriangles(tris, name: "“\(t.prefix(24))”", x: x, y: y)
                }
            }.value
            busy = nil
            switch r {
            case .success(let s): add(s)
            case .failure(let e): alert = ("Couldn't make the text", e.localizedDescription)
            }
        }
    }

    private static func setUpText() {
        guard DesignParts.textOutlines == nil else { return }
        DesignParts.textOutlines = { text, font, size in
            // size is the capital letters' height in mm
            let probe = CTFontCreateWithName(font as CFString, 100, nil)
            let cap = max(1, CTFontGetCapHeight(probe))
            let f = CTFontCreateWithName(font as CFString, CGFloat(size) * 100 / cap, nil)
            var out: [[SIMD2<Float>]] = []
            let lines = text.components(separatedBy: "\n")
            for (row, str) in lines.enumerated() {
                let attr = NSAttributedString(string: str, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f])
                let line = CTLineCreateWithAttributedString(attr)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                let baseY = -CGFloat(row) * CGFloat(size) * 1.5
                for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                    let n = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
                    CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    let runFont = (attrs[kCTFontAttributeName as String] as! CTFont?) ?? f
                    for k in 0..<n {
                        var tr = CGAffineTransform(translationX: pos[k].x - width / 2, y: pos[k].y + baseY)
                        guard let path = CTFontCreatePathForGlyph(runFont, glyphs[k], &tr) else { continue }
                        out += Self.flatten(path)
                    }
                }
            }
            return out
        }
    }

    /// A glyph's path as closed polylines (curves in short steps).
    nonisolated static func flatten(_ path: CGPath) -> [[SIMD2<Float>]] {
        var out: [[SIMD2<Float>]] = [], cur: [SIMD2<Float>] = []
        var last = CGPoint.zero
        func pt(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x), Float(p.y)) }
        path.applyWithBlock { e in
            let el = e.pointee, ps = el.points
            switch el.type {
            case .moveToPoint:
                if cur.count >= 3 { out.append(cur) }
                cur = [pt(ps[0])]; last = ps[0]
            case .addLineToPoint:
                cur.append(pt(ps[0])); last = ps[0]
            case .addQuadCurveToPoint:
                for i in 1...6 {
                    let t = CGFloat(i) / 6, u = 1 - t
                    cur.append(pt(CGPoint(x: u * u * last.x + 2 * u * t * ps[0].x + t * t * ps[1].x,
                                          y: u * u * last.y + 2 * u * t * ps[0].y + t * t * ps[1].y)))
                }
                last = ps[1]
            case .addCurveToPoint:
                for i in 1...8 {
                    let t = CGFloat(i) / 8, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    cur.append(pt(CGPoint(x: a * last.x + b * ps[0].x + c * ps[1].x + d * ps[2].x,
                                          y: a * last.y + b * ps[0].y + c * ps[1].y + d * ps[2].y)))
                }
                last = ps[2]
            case .closeSubpath:
                if cur.count >= 3 { out.append(cur) }
                cur = []
            @unknown default: break
            }
        }
        if cur.count >= 3 { out.append(cur) }
        return out
    }

    // MARK: Group

    func group() {
        guard selection.count >= 2, busy == nil else { return }
        let members = selected, was = selection
        busy = "Combining shapes…"
        progress = 0
        Task {
            let g = await Task.detached {
                DesignShape.group(members) { f, step, steps in
                    Task { @MainActor in
                        guard self.busy != nil else { return }
                        self.busy = "Combining shapes…  step \(max(1, min(step, steps))) of \(steps)"
                        self.progress = Double(f)
                    }
                }
            }.value
            busy = nil; progress = nil
            guard let g else { alert = ("Nothing left", "The holes cut those shapes away completely, so there's nothing to group."); return }
            multiSelect = false
            remember()
            var s = shapes
            let at = min(was.first ?? 0, s.count - was.count)
            s.remove(atOffsets: was)
            s.insert(g, at: max(0, at))
            set(s, selecting: [max(0, at)])
        }
    }

    func ungroup() {
        guard !selection.isEmpty, busy == nil else { return }
        remember()
        var out: [DesignShape] = [], sel = IndexSet()
        for (i, s) in shapes.enumerated() {
            let picked = selection.contains(i)
            if picked, s.kind == "group" {
                for c in s.ungrouped() { out.append(c); sel.insert(out.count - 1) }
            } else {
                out.append(s)
                if picked { sel.insert(out.count - 1) }
            }
        }
        set(out, selecting: sel)
    }

    // MARK: Align, space, grid

    /// Lines the selected shapes up on one axis: mode 0 their low sides, 1 centres, 2 high sides, to the selection's box.
    func align(axis: Int, mode: Int) {
        guard selection.count >= 2, let (lo, hi) = bounds else { return }
        let target = mode == 0 ? lo[axis] : mode == 2 ? hi[axis] : (lo[axis] + hi[axis]) / 2
        edit { s in
            let a = s.worldMin[axis], z = s.worldMax[axis]
            let cur = mode == 0 ? a : mode == 2 ? z : (a + z) / 2
            var m = s.matrix; m.m[12 + axis] += target - cur; s.matrix = m
        }
    }

    /// Equal gaps between the selected shapes along X or Y, keeping the outermost two where they are.
    func spaceEvenly(axis: Int) {
        guard selection.count >= 3 else { alert = ("Space evenly", "Select three or more shapes to space them evenly."); return }
        guard let (lo, hi) = bounds else { return }
        let order = selection.sorted { shapes[$0].worldMin[axis] + shapes[$0].worldMax[axis] < shapes[$1].worldMin[axis] + shapes[$1].worldMax[axis] }
        let total = order.reduce(Float(0)) { $0 + shapes[$1].worldMax[axis] - shapes[$1].worldMin[axis] }
        let gap = (hi[axis] - lo[axis] - total) / Float(order.count - 1)
        remember()
        var s = shapes, at = lo[axis]
        for k in order {
            let a = s[k].worldMin[axis], size = s[k].worldMax[axis] - a
            var m = s[k].matrix; m.m[12 + axis] += at - a; s[k].matrix = m
            at += size + gap
        }
        set(s)
    }

    /// A grid of about √n columns in the shapes' front-to-back, left-to-right order; columns as wide as their widest
    /// shape and rows as deep as their deepest, each shape centred in its cell.
    func arrangeGrid(gap: Float) {
        let n = selection.count
        guard n >= 2, let (lo, _) = bounds else { return }
        let cols = Int(Double(n).squareRoot().rounded(.up)), rows = (n + cols - 1) / cols
        let order = selection.sorted { p, q in
            let py = shapes[p].worldMin.y + shapes[p].worldMax.y, qy = shapes[q].worldMin.y + shapes[q].worldMax.y
            if abs(py - qy) > 10 { return py < qy }
            return shapes[p].worldMin.x + shapes[p].worldMax.x < shapes[q].worldMin.x + shapes[q].worldMax.x
        }
        var colW = [Float](repeating: 0, count: cols), rowD = [Float](repeating: 0, count: rows)
        for (i, k) in order.enumerated() {
            let a = shapes[k].worldMin, z = shapes[k].worldMax
            colW[i % cols] = max(colW[i % cols], z.x - a.x)
            rowD[i / cols] = max(rowD[i / cols], z.y - a.y)
        }
        remember()
        var s = shapes
        for (i, k) in order.enumerated() {
            let c = i % cols, r = i / cols
            let x0 = lo.x + colW[..<c].reduce(0, +) + Float(c) * gap, y0 = lo.y + rowD[..<r].reduce(0, +) + Float(r) * gap
            let a = s[k].worldMin, z = s[k].worldMax
            var m = s[k].matrix
            m.m[12] += x0 + (colW[c] - (z.x - a.x)) / 2 - a.x
            m.m[13] += y0 + (rowD[r] - (z.y - a.y)) / 2 - a.y
            s[k].matrix = m
        }
        set(s)
    }

    // MARK: Send to slicer

    var looseHoles: Int { shapes.filter { $0.hole && !$0.hidden }.count }

    func sendToSlicer() {
        guard busy == nil, !shapes.isEmpty else { return }
        guard shapes.contains(where: { !$0.hole && !$0.hidden }) else {
            alert = ("Nothing to print", "The design only has holes. Make a shape solid, or group the holes with the shapes they should cut.")
            return
        }
        save()
        let d = Design(name: name, shapes: shapes)
        busy = "Sending to the slicer…"
        progress = 0
        Task {
            let r = await Task.detached {
                Result {
                    try d.exportSTL { f in Task { @MainActor in if self.busy != nil { self.progress = Double(f) } } }
                }
            }.value
            busy = nil; progress = nil
            switch r {
            case .success(let out): exported = out.url
            case .failure(let e): alert = ("Couldn't send it", e.localizedDescription)
            }
        }
    }

    // MARK: Models

    static var handyModels: [(url: URL, note: String)] {
        let spec: [(String, String)] = [
            ("Overhang test 20-70", "Fins at 20° to 70° from vertical, 10° apart"),
            ("All-in-one test (KSR FDM)", "Overhangs, bridges, stringing, tolerances, text in one"),
            ("Elegoo test cube", "Elegoo's calibration piece"),
            ("Orca test cube", "OrcaSlicer's 30 mm calibration cube"),
            ("Voron design cube", "30 mm dimensional cube"),
            ("Elegoo tolerance test", "Peg fit from loose to tight"),
            ("Orca tolerance test", "Peg fit from loose to tight"),
            ("Elegoo stringing test", "Towers for retraction tuning"),
            ("Orca stringing test", "Towers for retraction tuning"),
            ("Calicat", "Calibration cat: dimensions and overhangs"),
            ("Stanford bunny", "Organic shape, 118 mm tall"),
        ]
        guard let dir = handyFolder else { return [] }
        return spec.compactMap { name, note in
            let u = dir.appendingPathComponent(name + ".stl")
            return FileManager.default.fileExists(atPath: u.path) ? (u, note) : nil
        }
    }

    /// HandyModels, wherever the package's resource bundle landed in the app.
    static var handyFolder: URL? {
        let fm = FileManager.default
        var places = [Bundle.main.bundleURL]
        if let r = Bundle.main.resourceURL { places.append(r) }
        for p in places {
            let direct = p.appendingPathComponent("HandyModels")
            if fm.fileExists(atPath: direct.path) { return direct }
            for b in (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil)) ?? [] where b.pathExtension == "bundle" {
                for c in [b.appendingPathComponent("HandyModels"), b.appendingPathComponent("Contents/Resources/HandyModels")] where fm.fileExists(atPath: c.path) {
                    return c
                }
            }
        }
        return nil
    }

    static func modelFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter(ModelFile.isModel)
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
    }
}

// MARK: - Describe it, get it (Claude)

extension DesignModel {
    /// Asks Claude (or the printer's relay) for a model, or for a change to the last one, and adds it as shapes.
    func askAI(_ prompt: String, change: Bool, printer: String) {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, busy == nil else { return }
        let last = change ? aiLast : nil
        busy = last == nil ? "Claude is designing it… (up to a minute or two)" : "Claude is changing it…"
        progress = nil
        Task {
            do {
                let d = try await AIService.shared.design(prompt: p, previous: last?.design, previousPrompt: last?.prompt, printer: printer)
                busy = "Building \(d.name)…"
                // Replace the last AI model when it's still on the plate, untouched; else add beside the others.
                let old = last.map { l in l.shapes.compactMap { o in shapes.firstIndex { $0.kind == o.kind && $0.matrix == o.matrix && $0.color == o.color } } }
                let replacing = old.flatMap { $0.count == last?.shapes.count && !$0.isEmpty ? IndexSet($0) : nil }
                var centre = freeSpot()
                if let r = replacing {
                    let ss = r.map { shapes[$0] }
                    let lo = ss.map(\.worldMin).reduce(Vec3(1e30, 1e30, 1e30)) { .min($0, $1) }, hi = ss.map(\.worldMax).reduce(Vec3(-1e30, -1e30, -1e30)) { .max($0, $1) }
                    centre = ((lo.x + hi.x) / 2, (lo.y + hi.y) / 2)
                }
                let c = centre
                let made = await Task.detached { DesignAI.shapes(d, centre: c) }.value
                busy = nil
                guard !made.isEmpty else { alert = ("Nothing to add", "Claude's shapes cut each other away. Try describing it differently."); return }
                var placed = made
                if replacing == nil, let w = canvas.workplane {   // stand it on the workplane, like any new shape
                    let lo = made.map(\.worldMin).reduce(Vec3(1e30, 1e30, 1e30)) { .min($0, $1) }, hi = made.map(\.worldMax).reduce(Vec3(-1e30, -1e30, -1e30)) { .max($0, $1) }
                    let m = w * .translation(-(lo.x + hi.x) / 2, -(lo.y + hi.y) / 2, -lo.z)
                    placed = made.map { var x = $0; x.matrix = m * x.matrix; return x }
                }
                remember()
                var s = shapes
                if let r = replacing { s.remove(atOffsets: r) }
                let first = s.count
                s += placed
                set(s, selecting: IndexSet(first..<s.count))
                aiLast = (d, last.map { $0.prompt + "; then: " + p } ?? p, placed)
                if placed.count > 1 { multiSelect = true }
            } catch {
                busy = nil
                if !(error is CancellationError) { alert = ("Claude couldn't make it", error.localizedDescription) }
            }
        }
    }
}
#endif
