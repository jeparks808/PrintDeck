#if os(iOS)
import SceneKit
import UIKit
import PrintDeckCore

// The Design page's 3D workplane (SceneKit), ported from the iPad's PDDesignView: the Centauri's 256 mm plate with
// a 10 mm grid, the design's shapes (solids in their colours, holes see-through grey) and a box around the selection.
//
// Touch: tap a shape to select it (tap empty space to deselect; with multiSelect on, taps add and remove). Drag a
// shape to slide the selection across the plate, snapped to `snap`. Drag empty space to orbit, two fingers to pan,
// pinch to zoom, double-tap empty space to fit the view.
//
// gizmo 1 (Move): red / green / blue arrows; drag one to move along that axis (Z too), with a ruler readout.
// gizmo 2 (Rotate): three rings; drag one to turn the selection about that axis through its centre: 30° snaps near
// the ring, 1° steps with the finger out past it (the protractor's outer scale). Shapes on the plate stay on it.
// gizmo 3 (Scale): one shape; a handle along each of its own axes stretches it about its centre, keeping its
// bottom. With uniformScale every axis scales together. Percentages are of its size when picked, 0.1 … 200 %.

let bedMM: Float = 256

@MainActor
final class DesignCanvas: UIView, UIGestureRecognizerDelegate {
    var shapes: [DesignShape] = [] { didSet { rebuild() } }
    var selection = IndexSet() { didSet { if selection != oldValue { scaleShapeID = nil }; redraw() } }
    var gizmo = 0 { didSet { if gizmo == 3 && oldValue != 3 { scaleShapeID = nil }; redraw() } }
    var uniformScale = false { didSet { redraw() } }
    var multiSelect = false
    var snap: Float = 1

    var selectionChanged: ((IndexSet) -> Void)?
    var willMove: (() -> Void)?
    /// Shapes moved (done: the drag ended): the canvas's shapes are the new ones.
    var moved: ((Bool) -> Void)?
    /// The text over the view while dragging a handle ("Move X +12 mm"), nil when not.
    var readoutChanged: ((String?) -> Void)?

    private let scnView = SCNView()
    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let shapesNode = SCNNode()
    private let overlayNode = SCNNode()
    private var geometryCache: [ObjectIdentifier: SCNGeometry] = [:]
    private var nodes: [SCNNode] = []

    private var target = SIMD3<Float>(bedMM / 2, bedMM / 2, 0)
    private var distance: Float = 600
    private var azimuth: Float = -0.55
    private var elevation: Float = 0.62

    override init(frame: CGRect) {
        super.init(frame: frame)
        scnView.frame = bounds
        scnView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scnView.scene = scene
        scnView.backgroundColor = UIColor(white: 0.13, alpha: 1)
        scnView.antialiasingMode = .multisampling4X
        scnView.rendersContinuously = false
        addSubview(scnView)

        let cam = SCNCamera()
        cam.fieldOfView = 36
        cam.projectionDirection = .vertical
        cameraNode.camera = cam
        let headLight = SCNLight()
        headLight.type = .directional
        headLight.intensity = 750
        cameraNode.light = headLight
        scene.rootNode.addChildNode(cameraNode)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light!.type = .ambient
        ambient.light!.intensity = 380
        scene.rootNode.addChildNode(ambient)
        scene.rootNode.addChildNode(makePlate())
        scene.rootNode.addChildNode(shapesNode)
        scene.rootNode.addChildNode(overlayNode)

        let one = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: self, action: #selector(pan2(_:)))
        two.minimumNumberOfTouches = 2
        two.delegate = self
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        let dtap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        dtap.numberOfTapsRequired = 2
        for g in [one, two, pinch, tap, dtap] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        fitView()
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCamera()
    }

    // MARK: Scene

    private func makePlate() -> SCNNode {
        let n = SCNNode()
        let plate = SCNPlane(width: CGFloat(bedMM), height: CGFloat(bedMM))
        let m = SCNMaterial()
        m.diffuse.contents = UIColor(white: 0.26, alpha: 1)
        m.lightingModel = .constant
        m.isDoubleSided = true
        plate.materials = [m]
        let p = SCNNode(geometry: plate)
        p.position = SCNVector3(bedMM / 2, bedMM / 2, -0.05)
        n.addChildNode(p)
        var v: [SCNVector3] = []
        var i: Float = 0
        while i <= bedMM {
            v += [SCNVector3(i, 0, 0), SCNVector3(i, bedMM, 0), SCNVector3(0, i, 0), SCNVector3(bedMM, i, 0)]
            i += 10
        }
        let grid = lines(v, UIColor(white: 0.42, alpha: 1))
        n.addChildNode(SCNNode(geometry: grid))
        return n
    }

    private func lines(_ v: [SCNVector3], _ color: UIColor, onTop: Bool = false) -> SCNGeometry {
        let src = SCNGeometrySource(vertices: v)
        let idx = (0..<Int32(v.count)).map { $0 }
        let g = SCNGeometry(sources: [src], elements: [SCNGeometryElement(indices: idx, primitiveType: .line)])
        g.materials = [flat(color, onTop: onTop)]
        return g
    }

    private func flat(_ color: UIColor, onTop: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        m.isDoubleSided = true
        if onTop { m.readsFromDepthBuffer = false; m.writesToDepthBuffer = false }
        return m
    }

    /// Flat-shaded geometry for a unit mesh (shared by every shape using it).
    private func geometry(for mesh: MeshData) -> SCNGeometry {
        let key = ObjectIdentifier(mesh)
        if let g = geometryCache[key] { return g }
        let t = mesh.tris
        let n = t.count / 9
        var pos = [SCNVector3](), nrm = [SCNVector3]()
        pos.reserveCapacity(n * 3); nrm.reserveCapacity(n * 3)
        for i in 0..<n {
            let b = i * 9
            let a = SIMD3(t[b], t[b + 1], t[b + 2]), p = SIMD3(t[b + 3], t[b + 4], t[b + 5]), c = SIMD3(t[b + 6], t[b + 7], t[b + 8])
            var nr = simd_cross(p - a, c - a)
            let l = simd_length(nr)
            nr = l > 0 ? nr / l : SIMD3(0, 0, 1)
            for q in [a, p, c] { pos.append(SCNVector3(q.x, q.y, q.z)); nrm.append(SCNVector3(nr.x, nr.y, nr.z)) }
        }
        let el = SCNGeometryElement(indices: (0..<Int32(pos.count)).map { $0 }, primitiveType: .triangles)
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm)], elements: [el])
        geometryCache[key] = g
        return g
    }

    static func uiColor(_ c: UInt32, lift: CGFloat = 0, alpha: CGFloat = 1) -> UIColor {
        let r = CGFloat((c >> 16) & 255) / 255, g = CGFloat((c >> 8) & 255) / 255, b = CGFloat(c & 255) / 255
        return UIColor(red: r + (1 - r) * lift, green: g + (1 - g) * lift, blue: b + (1 - b) * lift, alpha: alpha)
    }

    private func rebuild() {
        let used = Set(shapes.map { ObjectIdentifier($0.mesh) })
        geometryCache = geometryCache.filter { used.contains($0.key) }
        while nodes.count > shapes.count { nodes.removeLast().removeFromParentNode() }
        while nodes.count < shapes.count { let n = SCNNode(); shapesNode.addChildNode(n); nodes.append(n) }
        for (i, s) in shapes.enumerated() {
            let base = geometry(for: s.mesh)
            let g = (base.copy() as! SCNGeometry)
            let m = SCNMaterial()
            m.lightingModel = .lambert
            m.isDoubleSided = true
            if s.hole {
                m.diffuse.contents = UIColor(white: 0.7, alpha: 0.38)
                m.transparencyMode = .dualLayer
                m.writesToDepthBuffer = false
            } else {
                m.diffuse.contents = Self.uiColor(s.color)
            }
            g.materials = [m]
            nodes[i].geometry = g
            nodes[i].renderingOrder = s.hole ? 10 : 0
        }
        redraw()
    }

    /// Shapes' matrices or colours changed in place (same meshes).
    func redraw() {
        for (i, s) in shapes.enumerated() where i < nodes.count {
            nodes[i].transform = SCNMatrix4(s.matrix)
            let sel = selection.contains(i)
            if let m = nodes[i].geometry?.firstMaterial {
                if s.hole { m.diffuse.contents = UIColor(white: sel ? 0.85 : 0.7, alpha: sel ? 0.5 : 0.38) }
                else { m.diffuse.contents = Self.uiColor(s.color, lift: sel ? 0.22 : 0) }
            }
        }
        drawOverlay()
    }

    // MARK: Camera

    func fitView() {
        var lo = SIMD3<Float>(repeating: 1e30), hi = SIMD3<Float>(repeating: -1e30)
        for s in shapes { lo = simd_min(lo, s.worldMin.simd); hi = simd_max(hi, s.worldMax.simd) }
        if shapes.isEmpty { lo = .zero; hi = SIMD3(bedMM, bedMM, 10) }
        target = (lo + hi) * 0.5
        let r = max(25, 0.5 * simd_length(hi - lo))
        distance = min(900, shapes.isEmpty ? r * 2.6 : max(30, r) * 3.9)
        azimuth = -0.55
        elevation = 0.62
        updateCamera()
        drawOverlay()
    }

    /// Where the view looks, on the plate (new shapes go here).
    var focusPoint: SIMD3<Float> { SIMD3(max(10, min(bedMM - 10, target.x)), max(10, min(bedMM - 10, target.y)), 0) }

    private var eye: SIMD3<Float> {
        let ce = cos(elevation)
        return SIMD3(target.x + distance * ce * sin(azimuth), target.y - distance * ce * cos(azimuth), target.z + distance * sin(elevation))
    }

    private func updateCamera() {
        let e = eye
        cameraNode.position = SCNVector3(e.x, e.y, e.z)
        cameraNode.look(at: SCNVector3(target.x, target.y, target.z), up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
        cameraNode.camera?.zNear = Double(max(1, distance * 0.05))
        cameraNode.camera?.zFar = Double(distance * 4 + bedMM * 3)
    }

    private func ray(_ p: CGPoint) -> (SIMD3<Float>, SIMD3<Float>) {
        let a = scnView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let b = scnView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let o = SIMD3(a.x, a.y, a.z), d = simd_normalize(SIMD3(b.x - a.x, b.y - a.y, b.z - a.z))
        return (o, d)
    }

    private func project(_ p: SIMD3<Float>) -> CGPoint? {
        let toP = p - eye
        let fwd = simd_normalize(target - eye)
        guard simd_dot(toP, fwd) > 0.5 else { return nil }
        let q = scnView.projectPoint(SCNVector3(p.x, p.y, p.z))
        return CGPoint(x: CGFloat(q.x), y: CGFloat(q.y))
    }

    /// The frontmost shape under a point and where the ray meets it.
    private func shapeAt(_ p: CGPoint) -> (Int, SIMD3<Float>)? {
        let (o, d) = ray(p)
        var best: Float = 1e30, bi = -1
        for (idx, s) in shapes.enumerated() {
            guard let mi = s.matrix.inverse else { continue }
            let lo = mi.apply(Vec3(o.x, o.y, o.z)).simd
            let m = mi.m
            let ld = SIMD3(m[0] * d.x + m[4] * d.y + m[8] * d.z, m[1] * d.x + m[5] * d.y + m[9] * d.z, m[2] * d.x + m[6] * d.y + m[10] * d.z)
            let t = s.mesh.tris
            for i in 0..<(t.count / 9) {   // Möller–Trumbore; the ray parameter is the same in both frames
                let b = i * 9
                let v0 = SIMD3(t[b], t[b + 1], t[b + 2])
                let e1 = SIMD3(t[b + 3], t[b + 4], t[b + 5]) - v0, e2 = SIMD3(t[b + 6], t[b + 7], t[b + 8]) - v0
                let pv = simd_cross(ld, e2)
                let det = simd_dot(e1, pv)
                if abs(det) < 1e-12 { continue }
                let inv = 1 / det
                let tv = lo - v0
                let u = simd_dot(tv, pv) * inv
                if u < 0 || u > 1 { continue }
                let qv = simd_cross(tv, e1)
                let v = simd_dot(ld, qv) * inv
                if v < 0 || u + v > 1 { continue }
                let tt = simd_dot(e2, qv) * inv
                if tt > 0 && tt < best { best = tt; bi = idx }
            }
        }
        return bi >= 0 ? (bi, o + d * best) : nil
    }

    private func planePoint(_ p: CGPoint, z: Float) -> SIMD3<Float>? {
        let (o, d) = ray(p)
        guard abs(d.z) > 1e-4 else { return nil }
        let t = (z - o.z) / d.z
        return t > 0 ? o + d * t : nil
    }

    // MARK: Gizmo geometry

    private static func axis(_ a: Int) -> SIMD3<Float> { SIMD3(a == 0 ? 1 : 0, a == 1 ? 1 : 0, a == 2 ? 1 : 0) }
    private static func basis(_ a: Int) -> (SIMD3<Float>, SIMD3<Float>) { (axis((a + 1) % 3), axis((a + 2) % 3)) }

    func selectionBounds() -> (SIMD3<Float>, SIMD3<Float>)? {
        var lo = SIMD3<Float>(repeating: 1e30), hi = SIMD3<Float>(repeating: -1e30)
        for k in selection where k < shapes.count { lo = simd_min(lo, shapes[k].worldMin.simd); hi = simd_max(hi, shapes[k].worldMax.simd) }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    private struct Handles { var c: SIMD3<Float>; var base: Float; var from: [Float]; var to: [Float]; var ring: Float }

    private func handles() -> Handles? {
        let b = max(4, distance * 0.06)
        if gizmo == 3 {
            guard let s = scaleTarget else { return nil }
            let L = s.axisLengths.simd
            let f = (0..<3).map { L[$0] / 2 + b * 0.15 }
            return Handles(c: s.matrix.translation.simd, base: b, from: f, to: f.map { $0 + b * 1.4 }, ring: b * 2.2)
        }
        guard let (lo, hi) = selectionBounds() else { return nil }
        var c = (lo + hi) * 0.5
        if dragMode == .turn { c = gCentre }
        let h = (hi - lo) * 0.5
        let f = (0..<3).map { h[$0] + b * 0.15 }
        return Handles(c: c, base: b, from: f, to: f.map { $0 + b * 1.6 }, ring: max(simd_length(h) * 1.05, b * 2.2))
    }

    private func dirs() -> [SIMD3<Float>] {
        guard gizmo == 3, let s = scaleTarget else { return (0..<3).map { Self.axis($0) } }
        return (0..<3).map { a in
            let col = s.matrix.column(a).simd, l = simd_length(col)
            return l > 1e-6 ? col / l : Self.axis(a)
        }
    }

    // MARK: Scale

    private var scaleShapeID: UUID?
    private var scaleBase = SIMD3<Float>(repeating: 1)

    var scaleTarget: DesignShape? {
        guard gizmo == 3, selection.count == 1, let k = selection.first, k < shapes.count else { return nil }
        return shapes[k]
    }

    private func scaleBase(for s: DesignShape) -> SIMD3<Float> {
        if s.id != scaleShapeID { scaleShapeID = s.id; scaleBase = s.axisLengths.simd }
        return scaleBase
    }

    func resetScaleBase() { scaleShapeID = nil; drawOverlay() }

    /// The scaled shape's size as a percentage of its base size per axis, or nil when not scaling one shape.
    func scalePercent() -> SIMD3<Float>? {
        guard let s = scaleTarget else { return nil }
        let b = scaleBase(for: s), L = s.axisLengths.simd
        return SIMD3((0..<3).map { b[$0] > 0 ? L[$0] / b[$0] * 100 : 100 })
    }

    private static func clampPct(_ p: Float) -> Float { max(0.1, min(200, p)) }
    private static func roundPct(_ p: Float) -> Float { p < 10 ? (p * 10).rounded() / 10 : p.rounded() }

    private func scaled(_ s: DesignShape, from orig: Mat4, lengths L0: SIMD3<Float>, base: SIMD3<Float>, axis a: Int, percent: Float, bottom: Float) -> DesignShape {
        for k in 0..<3 where L0[k] <= 0 || base[k] <= 0 { return s }
        var L = L0
        let pct = Self.clampPct(percent)
        if uniformScale {
            var f = pct / 100 * base[a] / L0[a], lo: Float = 0, hi: Float = 1e30
            for k in 0..<3 { lo = max(lo, 0.001 * base[k] / L0[k]); hi = min(hi, 2 * base[k] / L0[k]) }
            f = max(lo, min(hi, f))
            L = L0 * f
        } else { L[a] = pct / 100 * base[a] }
        var m = orig
        for c in 0..<3 { for k in 0..<3 { m.m[c * 4 + k] *= L[c] / L0[c] } }
        var out = s
        out.matrix = m
        m.m[14] += bottom - out.worldMin.z
        out.matrix = m
        return out
    }

    /// Sets one axis's percentage (all three in proportion with uniformScale). False if not scaling one shape.
    @discardableResult func setScalePercent(_ pct: Float, axis: Int) -> Bool {
        guard let s = scaleTarget, let k = selection.first, (0..<3).contains(axis) else { return false }
        let base = scaleBase(for: s)
        var n = scaled(s, from: s.matrix, lengths: s.axisLengths.simd, base: base, axis: axis,
                       percent: (Self.clampPct(pct) * 10).rounded() / 10, bottom: s.worldMin.z)
        _ = n.remakeOptionsMesh()   // fillets and walls stay their size in mm
        var all = shapes
        all[k] = n
        shapes = all
        return true
    }

    // MARK: Handles under the finger

    private func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        var t = l > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / l : 0
        t = max(0, min(1, t))
        return hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
    }

    private func handleAt(_ p: CGPoint) -> Int {
        guard gizmo != 0, !selection.isEmpty, let h = handles() else { return -1 }
        var best = -1
        var bestD: CGFloat = gizmo != 2 ? 30 : 22
        let ds = dirs()
        for a in 0..<3 {
            if gizmo != 2 {
                guard let s0 = project(h.c + ds[a] * h.from[a]), let s1 = project(h.c + ds[a] * h.to[a]) else { continue }
                if hypot(s1.x - s0.x, s1.y - s0.y) < 14 { continue }   // pointing at the eye: can't be dragged
                let d = segDist(p, s0, s1)
                if d < bestD { bestD = d; best = a }
            } else {
                let (u, v) = Self.basis(a)
                var prev: CGPoint?
                for k in 0...64 {
                    let t = 2 * Float.pi * Float(k) / 64
                    guard let sp = project(h.c + u * (h.ring * cos(t)) + v * (h.ring * sin(t))) else { prev = nil; continue }
                    if let pr = prev { let d = segDist(p, pr, sp); if d < bestD { bestD = d; best = a } }
                    prev = sp
                }
            }
        }
        return best
    }

    // MARK: Dragging

    private enum DragMode { case none, orbit, slide, move, turn, scale }
    private var dragMode = DragMode.none
    private var dragOriginal: [Int: Mat4] = [:]
    private var dragStart = SIMD3<Float>.zero, dragZ: Float = 0
    private var hotAxis = -1
    private var gAxis = 0, gCentre = SIMD3<Float>.zero, gDir = SIMD3<Float>.zero, gT0: Float = 0
    private var gOnPlane = false, gRing: Float = 0, gRingScreen: Float = 0, gPrev: Float = 0, gTurned: Float = 0
    private var gFine = false, gRest = false, gBottom: Float = 0, gLen0 = SIMD3<Float>.zero, gShown: Float = 0

    private func axisParam(_ p: CGPoint) -> Float? {
        let (o, d) = ray(p)
        let a = gDir, w = gCentre - o
        let b = simd_dot(a, d), den = 1 - b * b
        guard den > 1e-4 else { return nil }
        return (b * simd_dot(d, w) - simd_dot(a, w)) / den
    }

    private func axisAngle(_ p: CGPoint) -> (Float, Float) {
        let a = Self.axis(gAxis), (u, v) = Self.basis(gAxis)
        if gOnPlane {
            let (o, d) = ray(p)
            let den = simd_dot(a, d)
            if abs(den) > 1e-4 {
                let q = o + d * (simd_dot(a, gCentre - o) / den)
                let r = q - gCentre
                return (atan2(simd_dot(r, v), simd_dot(r, u)), gRing > 0 ? simd_length(r) / gRing : 1)
            }
        }
        guard let sc = project(gCentre) else { return (gPrev, 1) }
        let frac = gRingScreen > 0 ? Float(hypot(p.x - sc.x, p.y - sc.y)) / gRingScreen : 1
        let ang = atan2(Float(sc.y - p.y), Float(p.x - sc.x))   // counter-clockwise on screen
        return (simd_dot(a, eye - gCentre) >= 0 ? ang : -ang, frac)
    }

    private func apply(_ f: (Mat4) -> Mat4) {
        var all = shapes
        for (k, m) in dragOriginal where k < all.count { all[k].matrix = f(m) }
        shapes = all
    }

    private func snapshot() {
        dragOriginal = [:]
        for k in selection where k < shapes.count { dragOriginal[k] = shapes[k].matrix }
    }

    private static let names = ["X", "Y", "Z"]

    private func gizmoDrag(_ loc: CGPoint) {
        switch dragMode {
        case .move:
            guard let t = axisParam(loc) else { return }
            let s = snap > 0 ? snap : 1, dt = ((t - gT0) / s).rounded() * s
            let a = gAxis
            apply { var m = $0; m.m[12 + a] += dt; return m }
            readoutChanged?(String(format: s < 1 ? "Move %@  %+.1f mm" : "Move %@  %+.0f mm", Self.names[a], dt))
        case .scale:
            guard let sh = scaleTarget, let k = selection.first, let t = axisParam(loc), let orig = dragOriginal[k] else { return }
            let a = gAxis, base = scaleBase(for: sh)
            let len = gLen0[a] + 2 * (t - gT0)   // both ends move: the grabbed face follows the finger
            let pct = Self.roundPct(Self.clampPct(base[a] > 0 ? len / base[a] * 100 : 100))
            var all = shapes
            all[k] = scaled(sh, from: orig, lengths: gLen0, base: base, axis: a, percent: pct, bottom: gBottom)
            shapes = all
            let now = scalePercent()?[a] ?? pct
            readoutChanged?(uniformScale ? "Scale  \(Self.g(now)) %  (uniform)" : "Scale \(Self.names[a])  \(Self.g(now)) %")
        case .turn:
            let (raw, frac) = axisAngle(loc)
            var d = raw - gPrev
            gFine = frac > 1.1   // inside the disc (to just past the ring): 30° snaps; out beyond it: 1° steps
            while d > .pi { d -= 2 * .pi }
            while d < -.pi { d += 2 * .pi }
            gTurned += d; gPrev = raw
            let step: Float = gFine ? 1 : 30
            let deg = (gTurned * 180 / .pi / step).rounded() * step
            gShown = deg
            let c = gCentre, ax = Self.axis(gAxis)
            let r = Mat4.translation(c.x, c.y, c.z) * .rotation(deg * .pi / 180, ax.x, ax.y, ax.z) * .translation(-c.x, -c.y, -c.z)
            apply { r * $0 }
            if gRest, let (lo, _) = selectionBounds() {   // it stood on the plate: keep it there
                let dz = gBottom - lo.z
                var all = shapes
                for k in selection where k < all.count { var m = all[k].matrix; m.m[14] += dz; all[k].matrix = m }
                shapes = all
            }
            readoutChanged?(String(format: "Turn %@  %+.0f°   %@", Self.names[gAxis], deg.truncatingRemainder(dividingBy: 360), gFine ? "fine (1°)" : "snap 30°"))
        default: return
        }
        moved?(false)
    }

    static func g(_ v: Float) -> String { let r = (v * 10).rounded() / 10; return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r) }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if handleAt(p) >= 0 { return }   // a tap on a handle keeps the selection
        var sel = selection
        if let (i, _) = shapeAt(p) {
            if multiSelect { if sel.contains(i) { sel.remove(i) } else { sel.insert(i) } } else { sel = [i] }
        } else if !multiSelect { sel = [] }
        selection = sel
        selectionChanged?(sel)
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        if shapeAt(g.location(in: self)) == nil { fitView() }
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let loc = g.location(in: self), tr = g.translation(in: self)
        switch g.state {
        case .began:
            let start = CGPoint(x: loc.x - tr.x, y: loc.y - tr.y)
            let axis = handleAt(start)
            if axis >= 0, let h = handles() {
                gAxis = axis; gCentre = h.c; gDir = dirs()[axis]
                var ok = false
                switch gizmo {
                case 1:
                    if let t = axisParam(start) { gT0 = t; ok = true }
                case 3:
                    if let sh = scaleTarget, let t = axisParam(start) {
                        gT0 = t; gLen0 = sh.axisLengths.simd; gBottom = sh.worldMin.z; _ = scaleBase(for: sh); ok = true
                    }
                default:
                    let (_, d) = ray(start)
                    gOnPlane = abs(simd_dot(Self.axis(axis), d)) > 0.25
                    gRing = h.ring; gRingScreen = 0; gShown = 0; gFine = false
                    let (u, v) = Self.basis(axis)
                    if let sc = project(h.c) {
                        for k in 0..<16 {
                            let t = 2 * Float.pi * Float(k) / 16
                            if let sp = project(h.c + u * (h.ring * cos(t)) + v * (h.ring * sin(t))) {
                                gRingScreen = max(gRingScreen, Float(hypot(sp.x - sc.x, sp.y - sc.y)))
                            }
                        }
                    }
                    gPrev = axisAngle(start).0; gTurned = 0
                    if let (lo, _) = selectionBounds() { gBottom = lo.z; gRest = abs(lo.z) < 0.05 }
                    ok = true
                }
                if ok {
                    dragMode = gizmo == 1 ? .move : gizmo == 3 ? .scale : .turn
                    hotAxis = axis
                    willMove?()
                    snapshot()
                    gizmoDrag(loc)
                    return
                }
            }
            dragMode = .orbit
            if let (i, hit) = shapeAt(start), let p = planePoint(start, z: hit.z) {
                if !selection.contains(i) {
                    var sel = multiSelect ? selection : IndexSet()
                    sel.insert(i)
                    selection = sel
                    selectionChanged?(sel)
                }
                dragMode = .slide
                dragStart = p
                dragZ = hit.z
                willMove?()
                snapshot()
            } else { g.setTranslation(.zero, in: self) }
        case .changed, .ended, .cancelled:
            let ending = g.state != .changed
            switch dragMode {
            case .move, .turn, .scale:
                if g.state != .cancelled { gizmoDrag(loc) }
                if ending {
                    if dragMode == .scale, let k = selection.first, k < shapes.count {   // fillets and walls back to their size in mm
                        var all = shapes
                        _ = all[k].remakeOptionsMesh()
                        shapes = all
                    }
                    dragMode = .none; dragOriginal = [:]; hotAxis = -1
                    readoutChanged?(nil)
                    drawOverlay()
                    moved?(true)
                }
            case .slide:
                if let p = planePoint(loc, z: dragZ) {
                    let s = snap > 0 ? snap : 1
                    let dx = ((p.x - dragStart.x) / s).rounded() * s, dy = ((p.y - dragStart.y) / s).rounded() * s
                    apply { var m = $0; m.m[12] += dx; m.m[13] += dy; return m }
                    moved?(false)
                }
                if ending { dragMode = .none; dragOriginal = [:]; moved?(true) }
            default:
                g.setTranslation(.zero, in: self)
                azimuth -= Float(tr.x) * 0.010
                elevation = max(-0.15, min(1.55, elevation + Float(tr.y) * 0.008))
                if ending { dragMode = .none }
                updateCamera()
                drawOverlay()
            }
        default: break
        }
    }

    @objc private func pan2(_ g: UIPanGestureRecognizer) {
        let tr = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let k = distance * 0.0016
        let ca = cos(azimuth), sa = sin(azimuth)
        let right = SIMD3<Float>(ca, sa, 0), fwd = SIMD3<Float>(-sa, ca, 0)
        var t = target - right * (Float(tr.x) * k) + fwd * (Float(tr.y) * k)
        t.x = max(-100, min(bedMM + 100, t.x)); t.y = max(-100, min(bedMM + 100, t.y))
        target = t
        updateCamera()
        drawOverlay()
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        distance = max(20, min(1200, distance / Float(g.scale)))
        g.scale = 1
        updateCamera()
        drawOverlay()
    }

    // MARK: Overlay (selection box, handles, protractor)

    private static let axisColors = [UIColor(red: 0.95, green: 0.32, blue: 0.32, alpha: 1),
                                     UIColor(red: 0.38, green: 0.86, blue: 0.34, alpha: 1),
                                     UIColor(red: 0.36, green: 0.56, blue: 1.0, alpha: 1)]

    private func drawOverlay() {
        overlayNode.childNodes.forEach { $0.removeFromParentNode() }
        guard let (lo, hi) = selectionBounds() else { return }
        // the selection's box
        let c = [SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(lo.x, hi.y, lo.z),
                 SIMD3(lo.x, lo.y, hi.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(lo.x, hi.y, hi.z)]
        let e = [0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7]
        let box = SCNNode(geometry: lines(e.map { SCNVector3(c[$0].x, c[$0].y, c[$0].z) }, UIColor(white: 1, alpha: 0.85), onTop: true))
        box.renderingOrder = 100
        overlayNode.addChildNode(box)
        guard gizmo != 0, let h = handles() else { return }
        let ds = dirs()
        let busy = dragMode == .move || dragMode == .turn || dragMode == .scale
        for a in 0..<3 {
            if busy && a != hotAxis { continue }
            let col = a == hotAxis ? UIColor.systemYellow : Self.axisColors[a]
            if gizmo == 2 {
                let (u, v) = Self.basis(a)
                var pts: [SCNVector3] = []
                for k in 0..<96 {
                    for kk in [k, k + 1] {
                        let t = 2 * Float.pi * Float(kk) / 96
                        let q = h.c + u * (h.ring * cos(t)) + v * (h.ring * sin(t))
                        pts.append(SCNVector3(q.x, q.y, q.z))
                    }
                }
                let ringNode = SCNNode(geometry: tube(pts, col, radius: h.base * 0.05))
                overlayNode.addChildNode(ringNode)
                if busy { drawProtractor(h, axis: a) }
            } else {
                let p0 = h.c + ds[a] * h.from[a], p1 = h.c + ds[a] * h.to[a]
                overlayNode.addChildNode(segment(p0, p1, radius: h.base * 0.07, col))
                let tip: SCNGeometry = gizmo == 3 ? SCNBox(width: CGFloat(h.base * 0.38), height: CGFloat(h.base * 0.38), length: CGFloat(h.base * 0.38), chamferRadius: 0)
                    : SCNCone(topRadius: 0, bottomRadius: CGFloat(h.base * 0.22), height: CGFloat(h.base * 0.5))
                tip.materials = [flat(col, onTop: true)]
                let tn = SCNNode(geometry: tip)
                tn.renderingOrder = 101
                orient(tn, at: p1 + ds[a] * (h.base * 0.25), along: ds[a])
                overlayNode.addChildNode(tn)
                if busy && gizmo == 1 {   // the axis line through the centre: the ruler
                    let far = h.base * 40
                    let line = SCNNode(geometry: lines([SCNVector3(h.c - ds[a] * far), SCNVector3(h.c + ds[a] * far)], col.withAlphaComponent(0.6), onTop: true))
                    line.renderingOrder = 100
                    overlayNode.addChildNode(line)
                    var ticks: [SCNVector3] = []
                    let (u, _) = Self.basis(a)
                    for i in -40...40 {
                        let at = gCentre + ds[a] * (Float(i) * 10)
                        let len: Float = i % 5 == 0 ? h.base * 0.5 : h.base * 0.25
                        ticks += [SCNVector3(at), SCNVector3(at + u * len)]
                    }
                    let tk = SCNNode(geometry: lines(ticks, col.withAlphaComponent(0.7), onTop: true))
                    tk.renderingOrder = 100
                    overlayNode.addChildNode(tk)
                }
            }
        }
    }

    /// While turning: the protractor, ticks every 30° near the ring and every 5° on the outer scale.
    private func drawProtractor(_ h: Handles, axis a: Int) {
        let (u, v) = Self.basis(a)
        var pts: [SCNVector3] = []
        for deg in stride(from: 0, to: 360, by: 5) {
            let t = Float(deg) * .pi / 180
            let dir = u * cos(t) + v * sin(t)
            if deg % 30 == 0 { pts += [SCNVector3(h.c + dir * (h.ring * 0.75)), SCNVector3(h.c + dir * h.ring)] }
            let outer = h.ring * 1.15
            pts += [SCNVector3(h.c + dir * outer), SCNVector3(h.c + dir * (outer + h.base * (deg % 30 == 0 ? 0.6 : 0.3)))]
        }
        // the swept slice, from where the turn started
        let start = gPrev - gTurned
        let steps = max(1, Int(abs(gShown) / 5))
        for i in 0..<steps {
            let t = start + gShown * .pi / 180 * Float(i + 1) / Float(steps)
            pts += [SCNVector3(h.c), SCNVector3(h.c + (u * cos(t) + v * sin(t)) * (h.ring * 0.98))]
        }
        let n = SCNNode(geometry: lines(pts, UIColor(white: 1, alpha: 0.7), onTop: true))
        n.renderingOrder = 100
        overlayNode.addChildNode(n)
    }

    private func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float, _ col: UIColor) -> SCNNode {
        let cyl = SCNCylinder(radius: CGFloat(radius), height: CGFloat(simd_length(b - a)))
        cyl.materials = [flat(col, onTop: true)]
        let n = SCNNode(geometry: cyl)
        n.renderingOrder = 101
        orient(n, at: (a + b) * 0.5, along: simd_normalize(b - a))
        return n
    }

    /// A ring as short cylinders between consecutive points (lines are 1 px, too thin to see on a phone).
    private func tube(_ pts: [SCNVector3], _ col: UIColor, radius: Float) -> SCNGeometry {
        let n = SCNNode()
        var i = 0
        while i + 1 < pts.count {
            n.addChildNode(segment(SIMD3(pts[i]), SIMD3(pts[i + 1]), radius: radius, col))
            i += 2
        }
        return n.flattenedClone().geometry ?? SCNGeometry()
    }

    /// Places a node whose geometry points along +y so it points along `dir` instead.
    private func orient(_ n: SCNNode, at p: SIMD3<Float>, along dir: SIMD3<Float>) {
        n.simdPosition = p
        n.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(dir))
    }
}

extension Vec3 { var simd: SIMD3<Float> { SIMD3(x, y, z) } }
extension SIMD3 where Scalar == Float { init(_ v: SCNVector3) { self.init(v.x, v.y, v.z) } }
extension SCNVector3 { init(_ v: SIMD3<Float>) { self.init(v.x, v.y, v.z) } }
extension SCNMatrix4 {
    init(_ m: Mat4) {
        let a = m.m
        self.init(m11: a[0], m12: a[1], m13: a[2], m14: a[3], m21: a[4], m22: a[5], m23: a[6], m24: a[7],
                  m31: a[8], m32: a[9], m33: a[10], m34: a[11], m41: a[12], m42: a[13], m43: a[14], m44: a[15])
    }
}
#endif
