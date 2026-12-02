#if os(iOS)
import SwiftUI
import SceneKit
import PrintDeckCore

/// Diverging colours around the mesh's mean: blue low, green at the mean, red high.
enum MeshColors {
    static func color(_ value: Double, mean: Double, spread: Double) -> (r: Double, g: Double, b: Double) {
        let t = spread > 0 ? max(-1, min(1, (value - mean) / spread)) : 0
        let blue = (0.20, 0.45, 1.00), green = (0.20, 0.80, 0.40), red = (1.00, 0.30, 0.25)
        let (a, b, f) = t < 0 ? (green, blue, -t) : (green, red, t)
        return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, a.2 + (b.2 - a.2) * f)
    }

    static func swiftUI(_ value: Double, mean: Double, spread: Double) -> Color {
        let c = color(value, mean: mean, spread: spread)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    /// Largest distance from the mean: the scale's ends.
    static func spread(_ m: BedMesh) -> Double { max(abs(m.highest - m.mean), abs(m.lowest - m.mean), 0.01) }
}

/// Small dashboard card: a flat colour map of the mesh and its range. Opens the full page.
struct MeshCard: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        NavigationLink(value: Route.bedMesh) {
            Card(title: "Bed mesh") {
                HStack(spacing: 14) {
                    if let m = store.bedMesh {
                        MeshMap(mesh: m, grid: m.mesh, showValues: false)
                            .frame(width: 84, height: 84)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: "%.2f mm", m.range)).font(.title2.weight(.semibold).monospacedDigit())
                            Text("from lowest to highest point").font(.caption).foregroundStyle(.secondary)
                            Text(flatness(m.range)).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Image(systemName: "square.grid.3x3").font(.largeTitle).foregroundStyle(.secondary)
                        Text(store.meshLoading ? "Reading the mesh…" : "No mesh loaded on the printer.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .task { if store.bedMesh == nil { await store.loadBedMesh() } }
    }
}

func flatness(_ range: Double) -> String {
    switch range {
    case ..<0.2: "Very flat."
    case ..<0.5: "Flat enough; the mesh corrects it."
    case ..<1.0: "Uneven; the mesh corrects it, but levelling the bed would help."
    default: "Quite uneven; worth levelling the bed."
    }
}

/// The full bed-mesh page: 3D surface or 2D map, the range, and how far each corner sits from the mean.
struct MeshView: View {
    @Environment(PrinterStore.self) private var store
    @State private var mode = 0
    @AppStorage("PDMeshScrewFlip") private var flipScrews = false

    var body: some View {
        ScrollView {
            if let m = store.bedMesh {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("View", selection: $mode) {
                        Text("3D").tag(0)
                        Text("Map").tag(1)
                    }
                    .pickerStyle(.segmented)

                    Group {
                        if mode == 0 {
                            MeshOrbitView(mesh: m)
                        } else {
                            MeshMap(mesh: m, grid: m.probed, showValues: true)
                                .padding(18)
                                .overlay(alignment: .bottom) { SideLabel("FRONT") }
                                .overlay(alignment: .top) { SideLabel("BACK") }
                                .overlay(alignment: .leading) { SideLabel("LEFT").rotationEffect(.degrees(-90)).fixedSize().frame(width: 18) }
                                .overlay(alignment: .trailing) { SideLabel("RIGHT").rotationEffect(.degrees(90)).fixedSize().frame(width: 18) }
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)

                    if mode == 0 {
                        Text("Height ×\(Int(MeshSurface.exaggeration(m).rounded())). Drag sideways to turn, up and down to tilt, pinch to zoom, double-tap for the front view.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    MeshLegend(mesh: m)

                    Card(title: "Flatness") {
                        LabeledContent("Range", value: String(format: "%.3f mm", m.range))
                        LabeledContent("Highest", value: String(format: "%+.3f mm", m.highest))
                        LabeledContent("Lowest", value: String(format: "%+.3f mm", m.lowest))
                        Text(flatness(m.range)).font(.footnote).foregroundStyle(.secondary)
                    }

                    Card(title: "Corners") {
                        let corners = m.cornerOffsets()
                        let top = corners.map(\.offset).max() ?? 0
                        Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                CornerTile(item: corners[0], highest: top)
                                CornerTile(item: corners[1], highest: top)
                            }
                            GridRow {
                                CornerTile(item: corners[2], highest: top)
                                CornerTile(item: corners[3], highest: top)
                            }
                        }
                        Text("Relative to the bed's average height. High means the bed is closer to the nozzle there. The screw turns bring each corner up to the highest one (M3 screws, 0.5 mm a turn); probe again afterwards.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Toggle("My bed rises when a screw is tightened", isOn: $flipScrews).font(.footnote)
                    }

                    Text("Profile “\(m.profile)”, \(m.probed.first?.count ?? 0) × \(m.probed.count) points over "
                         + String(format: "%.0f–%.0f × %.0f–%.0f mm.", m.minX, m.maxX, m.minY, m.maxY)
                         + (store.meshOrigin.map { " \($0)." } ?? ""))
                        .font(.footnote).foregroundStyle(.secondary)
                    if store.kind == .sdcp { MeshSourceCard() }
                }
                .padding()
            } else {
                ContentUnavailableView(store.meshLoading ? "Reading the mesh…" : "No bed mesh",
                                       systemImage: "square.grid.3x3",
                                       description: Text(store.kind == .sdcp
                                            ? "Elegoo's firmware keeps its mesh in its config files but can't send it over the network. Run the mesh helper on the printer, or paste a mesh."
                                            : "The printer has no mesh loaded. Run a bed mesh calibration on the printer first."))
                    .padding(.top, 60)
                if store.kind == .sdcp {
                    MeshSourceCard().padding()
                    Button("Show a demo mesh", systemImage: "eye") { store.showDemoMesh() }
                        .buttonStyle(.bordered)
                }
            }
        }
        .background(Color(white: 0.06))
        .navigationTitle("Bed mesh")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Reload", systemImage: "arrow.clockwise") { Task { await store.loadBedMesh() } }
                .disabled(store.meshLoading)
        }
        .refreshable { await store.loadBedMesh() }
        .task { await store.loadBedMesh() }
    }
}

/// Where the mesh comes from on Elegoo's firmware: the meshbridge helper on the printer
/// (legacy/tools/install-meshbridge.sh), or a mesh pasted by hand.
struct MeshSourceCard: View {
    @Environment(PrinterStore.self) private var store
    @State private var helper = ""
    @State private var pasting = false
    @State private var pasted = ""
    @State private var pasteFailed = false

    var body: some View {
        Card(title: "Mesh source") {
            TextField("http://printer:7140/mesh", text: $helper)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .textFieldStyle(.roundedBorder)
                .onSubmit { store.meshHelper = helper.trimmingCharacters(in: .whitespaces) }
            HStack {
                Button("Use helper") {
                    store.meshHelper = helper.trimmingCharacters(in: .whitespaces)
                }
                .disabled(helper.trimmingCharacters(in: .whitespaces) == store.meshHelper)
                Spacer()
                Button("Paste a mesh…", systemImage: "doc.on.clipboard") { pasted = UIPasteboard.general.string ?? ""; pasting = true }
            }
            .buttonStyle(.bordered)
            if let e = store.meshError { Text(e).font(.caption).foregroundStyle(.orange) }
            Text("The helper (meshbridge) reads the mesh the printer saved in its config files and serves it on port 7140. "
                 + "Or paste a [bed_mesh] block from printer.cfg, a BED_MESH_OUTPUT dump, or the helper's JSON.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { helper = store.meshHelper.isEmpty ? "http://\(store.client?.host ?? "printer"):7140/mesh" : store.meshHelper }
        .sheet(isPresented: $pasting) {
            NavigationStack {
                TextEditor(text: $pasted)
                    .font(.caption.monospaced())
                    .padding()
                    .navigationTitle("Paste a mesh")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pasting = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Use it") { if store.pasteMesh(pasted) { pasting = false } else { pasteFailed = true } }
                        }
                    }
                    .alert("That isn't a bed mesh", isPresented: $pasteFailed) { Button("OK") {} } message: {
                        Text("Paste a [bed_mesh …] section with its points, a BED_MESH_OUTPUT grid, or JSON.")
                    }
            }
        }
    }
}

struct SideLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(height: 18) }
}

struct CornerTile: View {
    let item: (corner: BedMesh.Corner, offset: Double)
    /// The highest corner's offset: the others are brought up to it with their screws.
    var highest: Double = 0
    /// The ••• Flip switch: some beds rise when the screw is tightened.
    @AppStorage("PDMeshScrewFlip") private var flip = false
    var body: some View {
        let rise = highest - item.offset
        VStack(alignment: .leading, spacing: 2) {
            Text(item.corner.rawValue).font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%+.2f mm", item.offset)).font(.title3.weight(.semibold).monospacedDigit())
            Text(abs(item.offset) < 0.05 ? "level" : item.offset > 0 ? "high" : "low")
                .font(.caption).foregroundStyle(abs(item.offset) < 0.05 ? .green : item.offset > 0 ? .red : .blue)
            Text(rise < 0.02 ? "Reference corner" : Self.screw(rise, flip: flip))
                .font(.caption.weight(.semibold)).foregroundStyle(rise < 0.02 ? Color.secondary : .orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
    }
}

extension CornerTile {
    /// "Raise 0.12 mm: loosen ¼ turn" for an M3 screw (0.5 mm per turn), to the nearest eighth of a turn.
    static func screw(_ rise: Double, flip: Bool) -> String {
        let eighths = Int((rise / 0.5 * 8).rounded())
        let turns = eighths == 0 ? "a touch" : {
            let whole = eighths / 8, part = eighths % 8
            let frac = ["", "⅛", "¼", "⅜", "½", "⅝", "¾", "⅞"][part]
            return (whole > 0 ? "\(whole)" : "") + frac + (eighths <= 8 ? " turn" : " turns")
        }()
        return String(format: "Raise %.2f mm: %@ %@", rise, flip ? "tighten" : "loosen", turns)
    }
}

struct MeshLegend: View {
    let mesh: BedMesh
    var body: some View {
        let spread = MeshColors.spread(mesh)
        VStack(spacing: 4) {
            LinearGradient(colors: stride(from: -1.0, through: 1.0, by: 0.25).map {
                MeshColors.swiftUI(mesh.mean + $0 * spread, mean: mesh.mean, spread: spread)
            }, startPoint: .leading, endPoint: .trailing)
            .frame(height: 8).clipShape(Capsule())
            HStack {
                Text(String(format: "%+.2f low", mesh.mean - spread))
                Spacer()
                Text("average")
                Spacer()
                Text(String(format: "%+.2f high", mesh.mean + spread))
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Flat colour map of a grid, seen from above with the front of the bed at the bottom.
struct MeshMap: View {
    let mesh: BedMesh
    let grid: [[Double]]
    var showValues: Bool

    var body: some View {
        let spread = MeshColors.spread(mesh)
        let rows = grid.count, cols = grid.first?.count ?? 0
        Canvas { ctx, size in
            guard rows > 0, cols > 0 else { return }
            let w = size.width / CGFloat(cols), h = size.height / CGFloat(rows)
            for r in 0..<rows {
                for c in 0..<cols where c < grid[r].count {
                    let v = grid[r][c]
                    // Row 0 is the front: draw it at the bottom.
                    let rect = CGRect(x: CGFloat(c) * w, y: size.height - CGFloat(r + 1) * h, width: w + 0.5, height: h + 0.5)
                    ctx.fill(Path(rect), with: .color(MeshColors.swiftUI(v, mean: mesh.mean, spread: spread)))
                    if showValues {
                        let fontSize = min(w, h) * 0.28
                        ctx.draw(Text(String(format: "%.2f", v)).font(.system(size: fontSize, weight: .medium).monospacedDigit())
                                    .foregroundColor(.black.opacity(0.75)),
                                 at: CGPoint(x: rect.midX, y: rect.midY))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: showValues ? 12 : 8))
    }
}

/// Where the 3D view's camera is: turned round the bed, tilted above it, and how far away.
struct MeshOrbit: Equatable {
    /// Radians round the vertical axis; 0 is in front of the printer.
    var azimuth: Double = 0
    /// Radians above the plate: kept between a low side view and straight down.
    var elevation: Double = 0.62
    var distance: Double = 470
    static let elevationRange = 0.12...1.55
    static let distanceRange = 180.0...900.0
}

/// The 3D view with PrintDeck's own gestures: one-finger drag turns (sideways) and tilts (up and down), pinch zooms,
/// double-tap goes back to the front view. The bed can't tumble or flip.
struct MeshOrbitView: View {
    let mesh: BedMesh
    @State private var orbit = MeshOrbit()
    @State private var dragStart: MeshOrbit?
    @State private var pinchStart: Double?

    var body: some View {
        MeshSurface(mesh: mesh, orbit: orbit)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { g in
                        let start = dragStart ?? orbit
                        if dragStart == nil { dragStart = orbit }
                        var o = start
                        o.azimuth = start.azimuth - Double(g.translation.width) * 0.01
                        o.elevation = min(MeshOrbit.elevationRange.upperBound, max(MeshOrbit.elevationRange.lowerBound,
                                          start.elevation + Double(g.translation.height) * 0.008))
                        orbit = o
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { g in
                        let start = pinchStart ?? orbit.distance
                        if pinchStart == nil { pinchStart = orbit.distance }
                        orbit.distance = min(MeshOrbit.distanceRange.upperBound, max(MeshOrbit.distanceRange.lowerBound,
                                             start / Double(g.magnification)))
                    }
                    .onEnded { _ in pinchStart = nil }
            )
            .onTapGesture(count: 2) { orbit = MeshOrbit() }
            .overlay(alignment: .topTrailing) {
                if orbit != MeshOrbit() {
                    Button("Front view", systemImage: "arrow.counterclockwise") { orbit = MeshOrbit() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .padding(8)
                }
            }
    }
}

/// Rotatable 3D view (SceneKit) of the mesh on the Centauri Carbon's real plate, to scale: the plate's outline with
/// its tabs, the 256 mm printable square, the probed area, and the surface above it with one dot per probe point.
/// Only the height is exaggerated. Front, Back, Left and Right are labelled at the plate's edges.
struct MeshSurface: UIViewRepresentable {
    let mesh: BedMesh
    var orbit = MeshOrbit()

    /// How much the height is stretched: the largest deviation shows as about an eighth of the plate.
    static func exaggeration(_ m: BedMesh) -> Double { 0.12 * CentauriPlate.printable / MeshColors.spread(m) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = UIColor(white: 0.10, alpha: 1)
        v.allowsCameraControl = false
        v.antialiasingMode = .multisampling4X
        v.layer.cornerRadius = 12
        v.clipsToBounds = true
        v.scene = scene()
        place(v)
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        if context.coordinator.shown != mesh {
            context.coordinator.shown = mesh
            v.scene = scene()
        }
        place(v)
    }

    /// Puts the camera on its orbit round the middle of the plate.
    private func place(_ v: SCNView) {
        guard let cam = v.scene?.rootNode.childNode(withName: "camera", recursively: false) else { return }
        let o = orbit
        let ce = cos(o.elevation)
        cam.position = SCNVector3(Float(o.distance * ce * sin(o.azimuth)), Float(o.distance * sin(o.elevation)),
                                  Float(o.distance * ce * cos(o.azimuth)))
        cam.look(at: SCNVector3(0, -8, 0), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        v.pointOfView = cam
    }

    func makeCoordinator() -> Coordinator { Coordinator(shown: mesh) }
    final class Coordinator { var shown: BedMesh; init(shown: BedMesh) { self.shown = shown } }

    private func scene() -> SCNScene {
        let scene = SCNScene()
        let root = scene.rootNode
        let m = mesh
        let k = Self.exaggeration(m)
        let spread = MeshColors.spread(m)
        let half = CentauriPlate.printable / 2
        // Printer mm → scene: x right, y up, and bed Y toward the back is away from the camera (−z).
        func pt(_ x: Double, _ y: Double, _ h: Double) -> SCNVector3 { SCNVector3(Float(x - half), Float(h), Float(half - y)) }
        func height(_ z: Double) -> Double { (z - m.mean) * k }
        let base = -spread * k - 6

        // The plate's top face and outline.
        let t = CentauriPlate.triangles
        let plateVerts = stride(from: 0, to: t.count, by: 2).map { pt(Double(t[$0]), Double(t[$0 + 1]), base) }
        root.addChildNode(SCNNode(geometry: triangles(plateVerts, color: UIColor(white: 0.22, alpha: 1))))
        let o = CentauriPlate.outline
        root.addChildNode(lines(stride(from: 0, to: o.count, by: 2).map { pt(Double(o[$0]), Double(o[$0 + 1]), base + 0.3) },
                                color: UIColor(white: 0.55, alpha: 1)))
        let p = CentauriPlate.printable
        let square = [(0.0, 0.0), (p, 0), (p, 0), (p, p), (p, p), (0, p), (0, p), (0, 0)].map { pt($0.0, $0.1, base + 0.4) }
        root.addChildNode(lines(square, color: UIColor(white: 0.40, alpha: 1)))

        // The probed area on the plate, and posts up to the surface's corners.
        let g = m.probed
        let rows = g.count, cols = g.first?.count ?? 0
        guard rows > 1, cols > 1 else { return scene }
        let fx = [m.minX, m.maxX, m.maxX, m.minX], fy = [m.minY, m.minY, m.maxY, m.maxY]
        let foot = (0..<4).flatMap { i in [pt(fx[i], fy[i], base + 0.5), pt(fx[(i + 1) % 4], fy[(i + 1) % 4], base + 0.5)] }
        root.addChildNode(lines(foot, color: UIColor(white: 0.45, alpha: 1)))
        let corners = [(0, 0), (0, cols - 1), (rows - 1, cols - 1), (rows - 1, 0)]
        let posts = corners.enumerated().flatMap { i, rc in
            [pt(fx[i], fy[i], base + 0.5), pt(fx[i], fy[i], height(g[rc.0][rc.1]))]
        }
        root.addChildNode(lines(posts, color: UIColor(white: 0.35, alpha: 1)))

        // The surface: Klipper's interpolated mesh, coloured by height.
        let s = m.mesh
        let sr = s.count, sc = s.first?.count ?? 0
        var verts: [SCNVector3] = [], colors: [SCNVector3] = []
        for r in 0..<sr {
            for c in 0..<sc {
                let pos = m.position(row: r, column: c, in: s)
                let z = s[r][min(c, s[r].count - 1)]
                verts.append(pt(pos.x, pos.y, height(z)))
                let col = MeshColors.color(z, mean: m.mean, spread: spread)
                colors.append(SCNVector3(Float(col.r), Float(col.g), Float(col.b)))
            }
        }
        var idx: [Int32] = []
        for r in 0..<(sr - 1) {
            for c in 0..<(sc - 1) {
                let a = Int32(r * sc + c), b = a + 1, d = a + Int32(sc), e = d + 1
                idx += [a, b, d, b, e, d]
            }
        }
        let colorSource = SCNGeometrySource(data: colors.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color,
                                            vectorCount: colors.count, usesFloatComponents: true, componentsPerVector: 3,
                                            bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                            dataStride: MemoryLayout<SCNVector3>.stride)
        let surface = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), colorSource],
                                  elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let mat = SCNMaterial()
        mat.lightingModel = .lambert
        mat.isDoubleSided = true
        mat.diffuse.contents = UIColor.white
        surface.materials = [mat]
        root.addChildNode(SCNNode(geometry: surface))

        // One dot per probe point.
        let dot = SCNSphere(radius: 1.6)
        dot.segmentCount = 8
        dot.firstMaterial?.diffuse.contents = UIColor(white: 1, alpha: 0.85)
        dot.firstMaterial?.lightingModel = .constant
        for r in 0..<rows {
            for c in 0..<cols {
                let pos = m.position(row: r, column: c, in: g)
                let n = SCNNode(geometry: dot)
                n.position = pt(pos.x, pos.y, height(g[r][c]) + 0.6)
                root.addChildNode(n)
            }
        }

        // Edge labels on the plate, and the corner letters at the probed corners. They always face the camera.
        let edge: [(String, Double, Double)] = [("FRONT", half, -26), ("BACK", half, p + 26), ("LEFT", -24, half), ("RIGHT", p + 24, half)]
        for (text, x, y) in edge { root.addChildNode(label(text, size: 11, at: pt(x, y, base), alpha: 0.9)) }
        for (i, name) in ["FL", "FR", "BR", "BL"].enumerated() {
            let rc = corners[i]
            root.addChildNode(label(name, size: 8, at: pt(fx[i], fy[i], height(g[rc.0][rc.1]) + 12), alpha: 0.8))
        }

        // Camera in front of the printer, looking down at the plate.
        let cam = SCNNode()
        cam.name = "camera"
        cam.camera = SCNCamera()
        cam.camera?.zNear = 1
        cam.camera?.zFar = 3000
        cam.camera?.fieldOfView = 45
        root.addChildNode(cam)

        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 6, 0)
        root.addChildNode(light)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 450
        root.addChildNode(ambient)
        return scene
    }

    private func triangles(_ v: [SCNVector3], color: UIColor) -> SCNGeometry {
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)],
                            elements: [SCNGeometryElement(indices: (0..<Int32(v.count)).map { $0 }, primitiveType: .triangles)])
        let mat = SCNMaterial()
        mat.diffuse.contents = color
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        g.materials = [mat]
        return g
    }

    private func lines(_ v: [SCNVector3], color: UIColor) -> SCNNode {
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)],
                            elements: [SCNGeometryElement(indices: (0..<Int32(v.count)).map { $0 }, primitiveType: .line)])
        let mat = SCNMaterial()
        mat.diffuse.contents = color
        mat.lightingModel = .constant
        g.materials = [mat]
        return SCNNode(geometry: g)
    }

    private func label(_ text: String, size: CGFloat, at p: SCNVector3, alpha: CGFloat) -> SCNNode {
        let t = SCNText(string: text, extrusionDepth: 0)
        t.font = UIFont.systemFont(ofSize: size, weight: .bold)
        t.flatness = 0.2
        t.firstMaterial?.diffuse.contents = UIColor(white: 1, alpha: alpha)
        t.firstMaterial?.lightingModel = .constant
        t.firstMaterial?.isDoubleSided = true
        let n = SCNNode(geometry: t)
        let (lo, hi) = t.boundingBox
        n.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, 0)
        let holder = SCNNode()
        holder.position = p
        holder.constraints = [SCNBillboardConstraint()]
        holder.addChildNode(n)
        return holder
    }
}
#endif
