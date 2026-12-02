#if os(iOS)
import SwiftUI
import SceneKit
import PrintDeckCore

/// The Slice page's plate, as in the iPad app and OrcaSlicer: the Centauri's 256 mm plate in 3D with the model
/// placed the way the slicer will place it. Drag the model to move it, drag elsewhere to turn the view, two fingers
/// to pan, pinch to zoom, twist with two fingers to turn the model; in Lay on face mode, tap a face to put it down.
final class PlateCanvas: UIView, UIGestureRecognizerDelegate {
    var onMove: ((Float, Float, Bool) -> Void)?
    var onTwist: ((Float, Bool) -> Void)?
    var onFace: ((SIMD3<Float>) -> Void)?
    var layMode = false

    private let scnView = SCNView()
    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let modelNode = SCNNode()
    private let shadowNode = SCNNode()
    /// The model and its copies (clones sharing its mesh).
    private let groupNode = SCNNode()
    private var offsets: [SIMD2<Float>] = [.zero]
    private var source = ""
    private var model: SliceModel?
    private var placedKey = ""
    private var centre = SIMD3<Float>(0, 0, 0)   // bbox centre (x, y) and bottom (z) of matrix · tris
    private var colorHex = ""
    private var fits = true

    private var target = SIMD3<Float>(bedSize / 2, bedSize / 2, 0)
    private var distance: Float = 420
    private var azimuth: Float = -0.45
    private var elevation: Float = 0.75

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
        let head = SCNLight(); head.type = .directional; head.intensity = 780
        cameraNode.light = head
        scene.rootNode.addChildNode(cameraNode)
        let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 360
        scene.rootNode.addChildNode(amb)
        scene.rootNode.addChildNode(makePlate())
        scene.rootNode.addChildNode(shadowNode)
        scene.rootNode.addChildNode(groupNode)
        groupNode.addChildNode(modelNode)

        let one = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: self, action: #selector(pan2(_:)))
        two.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(twist(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        let dtap = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        dtap.numberOfTapsRequired = 2
        for g in [two, pinch, twist] as [UIGestureRecognizer] { g.delegate = self }
        for g in [one, two, pinch, twist, tap, dtap] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        updateCamera()
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

    override func layoutSubviews() { super.layoutSubviews(); updateCamera() }

    // MARK: Scene

    private func makePlate() -> SCNNode {
        let n = SCNNode()
        let plate = SCNPlane(width: CGFloat(bedSize), height: CGFloat(bedSize))
        plate.cornerRadius = 4
        plate.materials = [flat(UIColor(white: 0.24, alpha: 1))]
        let p = SCNNode(geometry: plate)
        p.position = SCNVector3(bedSize / 2, bedSize / 2, -0.05)
        n.addChildNode(p)
        var v: [SCNVector3] = []
        var i: Float = 0
        while i <= bedSize {
            v += [SCNVector3(i, 0, 0), SCNVector3(i, bedSize, 0), SCNVector3(0, i, 0), SCNVector3(bedSize, i, 0)]
            i += 16
        }
        n.addChildNode(SCNNode(geometry: lines(v, UIColor(white: 0.36, alpha: 1))))
        let b: [SCNVector3] = [SCNVector3(0, 0, 0.02), SCNVector3(bedSize, 0, 0.02), SCNVector3(bedSize, 0, 0.02), SCNVector3(bedSize, bedSize, 0.02),
                               SCNVector3(bedSize, bedSize, 0.02), SCNVector3(0, bedSize, 0.02), SCNVector3(0, bedSize, 0.02), SCNVector3(0, 0, 0.02)]
        n.addChildNode(SCNNode(geometry: lines(b, UIColor(white: 0.6, alpha: 1))))
        // "FRONT" along the front edge, as printed on the Centauri's plate.
        let t = SCNText(string: "FRONT", extrusionDepth: 0)
        t.font = UIFont.boldSystemFont(ofSize: 9)
        t.flatness = 0.2
        t.materials = [flat(UIColor(white: 0.55, alpha: 1))]
        let tn = SCNNode(geometry: t)
        let (lo, hi) = tn.boundingBox
        tn.position = SCNVector3(bedSize / 2 - (hi.x - lo.x) / 2, -14, 0.03)
        n.addChildNode(tn)
        return n
    }

    private func lines(_ v: [SCNVector3], _ c: UIColor) -> SCNGeometry {
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)],
                            elements: [SCNGeometryElement(indices: (0..<Int32(v.count)).map { $0 }, primitiveType: .line)])
        g.materials = [flat(c)]
        return g
    }

    private func flat(_ c: UIColor) -> SCNMaterial {
        let m = SCNMaterial(); m.diffuse.contents = c; m.lightingModel = .constant; m.isDoubleSided = true
        return m
    }

    /// Shows a model (rebuilding the mesh only when it's a different file).
    func show(_ m: SliceModel?, color hex: String) {
        guard let m else {
            modelNode.geometry = nil; shadowNode.geometry = nil; model = nil
            for c in groupNode.childNodes where c !== modelNode { c.removeFromParentNode() }
            return
        }
        let newModel = m.source != source || m.triangleCount != model?.triangleCount
        model = m
        if newModel {
            source = m.source
            modelNode.geometry = Self.geometry(m.tris)
            placedKey = ""
        }
        let ok = m.fits
        if newModel || hex != colorHex || ok != fits {
            colorHex = hex; fits = ok
            let mat = SCNMaterial()
            mat.lightingModel = .lambert
            mat.isDoubleSided = true
            mat.diffuse.contents = ok ? Self.color(hex) : UIColor(red: 0.85, green: 0.25, blue: 0.22, alpha: 1)
            modelNode.geometry?.materials = [mat]
        }
        // The bounding box of the transformed mesh, only when the rotation or size changed.
        let mx = m.matrix
        let key = mx.map { String($0) }.joined(separator: ",") + "|\(m.copies)|\(m.gap)"
        if key != placedKey {
            placedKey = key
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            let t = m.tris
            var i = 0
            while i < t.count {
                let x = t[i], y = t[i + 1], z = t[i + 2]
                let p = SIMD3(mx[0] * x + mx[1] * y + mx[2] * z, mx[3] * x + mx[4] * y + mx[5] * z, mx[6] * x + mx[7] * y + mx[8] * z)
                lo = simd_min(lo, p); hi = simd_max(hi, p)
                i += 3
            }
            centre = SIMD3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z)
            let w = hi - lo
            offsets = m.copyOffsets(w)
            let g = m.groupSize(w)
            let sh = SCNPlane(width: CGFloat(g.x), height: CGFloat(g.y))
            sh.materials = [flat(UIColor(white: 0, alpha: 0.35))]
            shadowNode.geometry = sh
        }
        // One node per copy: the model's own, then clones that share its mesh and colour.
        let clones = groupNode.childNodes.filter { $0 !== modelNode }
        for c in clones.dropFirst(max(0, offsets.count - 1)) { c.removeFromParentNode() }
        var nodes = [modelNode] + clones.prefix(max(0, offsets.count - 1))
        while nodes.count < offsets.count { let c = SCNNode(); groupNode.addChildNode(c); nodes.append(c) }
        for (node, o) in zip(nodes, offsets) {
            if node !== modelNode { node.geometry = modelNode.geometry }
            node.simdTransform = simd_float4x4(columns: (
                SIMD4(mx[0], mx[3], mx[6], 0), SIMD4(mx[1], mx[4], mx[7], 0), SIMD4(mx[2], mx[5], mx[8], 0),
                SIMD4(m.x + o.x - centre.x, m.y + o.y - centre.y, -centre.z, 1)))
        }
        shadowNode.position = SCNVector3(m.x, m.y, 0.04)
    }

    static func color(_ hex: String) -> UIColor {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0x3C8CE6
        var r = CGFloat((v >> 16) & 255) / 255, g = CGFloat((v >> 8) & 255) / 255, b = CGFloat(v & 255) / 255
        let lum = 0.3 * r + 0.59 * g + 0.11 * b
        if lum < 0.3 { let k = 0.3 - lum; r += k; g += k; b += k }   // dark filament: still show the shape
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// Flat-shaded geometry in the file's own frame; very big meshes are thinned for display only.
    static func geometry(_ t: [Float]) -> SCNGeometry {
        let n = t.count / 9, step = max(1, n / 250_000)
        var pos = [SCNVector3](), nrm = [SCNVector3]()
        pos.reserveCapacity(n / step * 3); nrm.reserveCapacity(n / step * 3)
        var i = 0
        while i < n {
            let b = i * 9
            let a = SIMD3(t[b], t[b + 1], t[b + 2]), p = SIMD3(t[b + 3], t[b + 4], t[b + 5]), c = SIMD3(t[b + 6], t[b + 7], t[b + 8])
            var nr = simd_cross(p - a, c - a)
            let l = simd_length(nr)
            nr = l > 0 ? nr / l : SIMD3(0, 0, 1)
            for q in [a, p, c] { pos.append(SCNVector3(q.x, q.y, q.z)); nrm.append(SCNVector3(nr.x, nr.y, nr.z)) }
            i += step
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm)],
                           elements: [SCNGeometryElement(indices: (0..<Int32(pos.count)).map { $0 }, primitiveType: .triangles)])
    }

    // MARK: Camera

    func home() { target = SIMD3(bedSize / 2, bedSize / 2, 0); distance = 420; azimuth = -0.45; elevation = 0.75; updateCamera() }

    func look(azimuth az: Float, elevation el: Float) { azimuth = az; elevation = el; updateCamera() }

    /// Fills the view with the model.
    func fit() {
        guard let m = model else { home(); return }
        let s = m.size, g = m.groupSize(s)
        target = SIMD3(m.x, m.y, s.z / 2)
        distance = max(40, simd_length(SIMD3(g.x, g.y, s.z)) * 1.9)
        updateCamera()
    }

    private var eye: SIMD3<Float> {
        let ce = cos(elevation)
        return SIMD3(target.x + distance * ce * sin(azimuth), target.y - distance * ce * cos(azimuth), target.z + distance * sin(elevation))
    }

    private func updateCamera() {
        let e = eye
        cameraNode.position = SCNVector3(e.x, e.y, e.z)
        cameraNode.look(at: SCNVector3(target.x, target.y, target.z), up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
        cameraNode.camera?.zNear = Double(max(1, distance * 0.05))
        cameraNode.camera?.zFar = Double(distance * 4 + bedSize * 3)
    }

    /// Where a screen point meets the plate (z = 0).
    private func onPlate(_ p: CGPoint) -> SIMD2<Float>? {
        let a = scnView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0)), b = scnView.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let o = SIMD3(a.x, a.y, a.z), d = SIMD3(b.x - a.x, b.y - a.y, b.z - a.z)
        guard abs(d.z) > 1e-6 else { return nil }
        let t = -o.z / d.z
        guard t > 0 else { return nil }
        return SIMD2(o.x + d.x * t, o.y + d.y * t)
    }

    private func hitsModel(_ p: CGPoint) -> SCNHitTestResult? {
        scnView.hitTest(p, options: [.rootNode: groupNode, .ignoreHiddenNodes: true, .searchMode: SCNHitTestSearchMode.closest.rawValue]).first
    }

    // MARK: Gestures

    private var dragging = false
    private var grab = SIMD2<Float>(0, 0)
    private var start = SIMD2<Float>(0, 0)
    private var last = CGPoint.zero

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            dragging = false
            if !layMode, let m = model, hitsModel(p) != nil, let q = onPlate(p) {
                dragging = true; grab = q; start = SIMD2(m.x, m.y)
            }
            last = p
        case .changed:
            if dragging, let q = onPlate(p) {
                let to = start + (q - grab)
                onMove?(to.x, to.y, false)
            } else if !dragging {
                azimuth -= Float(p.x - last.x) * 0.008
                elevation = max(0.05, min(1.55, elevation + Float(p.y - last.y) * 0.008))
                updateCamera()
            }
            last = p
        default:
            if dragging, let m = model { onMove?(m.x, m.y, true) }
            dragging = false
        }
    }

    @objc private func pan2(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let k = distance / Float(max(200, bounds.height)) * 1.1
        let right = SIMD3(cos(azimuth), sin(azimuth), 0), fwd = SIMD3(-sin(azimuth), cos(azimuth), 0)
        target -= right * Float(t.x) * k
        target += fwd * Float(t.y) * k
        target.x = max(-60, min(bedSize + 60, target.x)); target.y = max(-60, min(bedSize + 60, target.y))
        updateCamera()
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        distance = max(30, min(1400, distance / Float(g.scale)))
        g.scale = 1
        updateCamera()
    }

    private var twistStart: Float = 0
    @objc private func twist(_ g: UIRotationGestureRecognizer) {
        guard let m = model, !layMode else { return }
        switch g.state {
        case .began: twistStart = m.rotZ
        case .changed: onTwist?(twistStart - Float(g.rotation) * 180 / .pi, false)
        default: onTwist?(m.rotZ, true)
        }
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        guard layMode, let h = hitsModel(g.location(in: self)) else { return }
        let n = h.localNormal
        onFace?(SIMD3(n.x, n.y, n.z))
    }

    @objc private func doubleTap() { home() }
}

struct SlicePlate: UIViewRepresentable {
    let model: SliceModel?
    let color: String
    let layMode: Bool
    let command: PlateCommand?
    let onMove: (Float, Float, Bool) -> Void
    let onTwist: (Float, Bool) -> Void
    let onFace: (SIMD3<Float>) -> Void

    func makeUIView(context: Context) -> PlateCanvas { PlateCanvas() }

    func updateUIView(_ v: PlateCanvas, context: Context) {
        v.onMove = onMove; v.onTwist = onTwist; v.onFace = onFace
        v.layMode = layMode
        v.show(model, color: color)
        if let c = command, c.id != context.coordinator.lastCommand {
            context.coordinator.lastCommand = c.id
            switch c.kind {
            case .home: v.home()
            case .fit: v.fit()
            case .top: v.look(azimuth: 0, elevation: 1.55)
            case .front: v.look(azimuth: 0, elevation: 0.12)
            case .side: v.look(azimuth: .pi / 2, elevation: 0.12)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastCommand = -1 }
}

struct PlateCommand: Equatable {
    enum Kind { case home, fit, top, front, side }
    var kind: Kind
    var id: Int
}
#endif
