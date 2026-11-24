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
                            MeshSurface(mesh: m)
                                .overlay(alignment: .bottomLeading) {
                                    Text("Height ×40. Drag to turn, pinch to zoom.")
                                        .font(.caption2).foregroundStyle(.secondary).padding(8)
                                }
                        } else {
                            MeshMap(mesh: m, grid: m.probed, showValues: true)
                                .overlay(alignment: .bottom) {
                                    Text("FRONT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                        .offset(y: 16)
                                }
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, mode == 1 ? 14 : 0)

                    MeshLegend(mesh: m)

                    Card(title: "Flatness") {
                        LabeledContent("Range", value: String(format: "%.3f mm", m.range))
                        LabeledContent("Highest", value: String(format: "%+.3f mm", m.highest))
                        LabeledContent("Lowest", value: String(format: "%+.3f mm", m.lowest))
                        Text(flatness(m.range)).font(.footnote).foregroundStyle(.secondary)
                    }

                    Card(title: "Corners") {
                        let corners = m.cornerOffsets()
                        Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                CornerTile(item: corners[0])
                                CornerTile(item: corners[1])
                            }
                            GridRow {
                                CornerTile(item: corners[2])
                                CornerTile(item: corners[3])
                            }
                        }
                        Text("Relative to the bed's average height. High means the bed is closer to the nozzle there.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    Text("Profile “\(m.profile)”, \(m.probed.first?.count ?? 0) × \(m.probed.count) points over "
                         + String(format: "%.0f–%.0f × %.0f–%.0f mm.", m.minX, m.maxX, m.minY, m.maxY))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
            } else {
                ContentUnavailableView(store.meshLoading ? "Reading the mesh…" : "No bed mesh",
                                       systemImage: "square.grid.3x3",
                                       description: Text("The printer has no mesh loaded. Run a bed mesh calibration on the printer first."))
                    .padding(.top, 80)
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

struct CornerTile: View {
    let item: (corner: BedMesh.Corner, offset: Double)
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.corner.rawValue).font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%+.2f mm", item.offset)).font(.title3.weight(.semibold).monospacedDigit())
            Text(abs(item.offset) < 0.05 ? "level" : item.offset > 0 ? "high" : "low")
                .font(.caption).foregroundStyle(abs(item.offset) < 0.05 ? .green : item.offset > 0 ? .red : .blue)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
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

/// Rotatable 3D surface of the interpolated mesh (SceneKit), with the height exaggerated so it's readable.
struct MeshSurface: UIViewRepresentable {
    let mesh: BedMesh
    var exaggeration: Double = 40

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = UIColor(white: 0.10, alpha: 1)
        v.allowsCameraControl = true
        v.antialiasingMode = .multisampling4X
        v.layer.cornerRadius = 12
        v.clipsToBounds = true
        v.scene = scene()
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        if context.coordinator.shown != mesh {
            context.coordinator.shown = mesh
            v.scene = scene()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(shown: mesh) }
    final class Coordinator { var shown: BedMesh; init(shown: BedMesh) { self.shown = shown } }

    private func scene() -> SCNScene {
        let scene = SCNScene()
        let g = mesh.mesh
        let rows = g.count, cols = g.first?.count ?? 0
        guard rows > 1, cols > 1 else { return scene }
        let spread = MeshColors.spread(mesh)
        // Scene units: printer mm, centred on the mesh; SceneKit's y is up, so bed Y maps to -z (front toward the camera).
        let cx = (mesh.minX + mesh.maxX) / 2, cy = (mesh.minY + mesh.maxY) / 2
        var verts: [SCNVector3] = [], colors: [SCNVector3] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let p = mesh.position(row: r, column: c, in: g)
                let z = g[r][min(c, g[r].count - 1)]
                verts.append(SCNVector3(Float(p.x - cx), Float((z - mesh.mean) * exaggeration), Float(cy - p.y)))
                let col = MeshColors.color(z, mean: mesh.mean, spread: spread)
                colors.append(SCNVector3(Float(col.r), Float(col.g), Float(col.b)))
            }
        }
        var idx: [Int32] = []
        for r in 0..<(rows - 1) {
            for c in 0..<(cols - 1) {
                let a = Int32(r * cols + c), b = a + 1, d = a + Int32(cols), e = d + 1
                idx += [a, d, b, b, d, e]
            }
        }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorSource = SCNGeometrySource(data: colorData, semantic: .color, vectorCount: colors.count,
                                            usesFloatComponents: true, componentsPerVector: 3,
                                            bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                            dataStride: MemoryLayout<SCNVector3>.stride)
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), colorSource],
                              elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let mat = SCNMaterial()
        mat.lightingModel = .lambert
        mat.isDoubleSided = true
        mat.diffuse.contents = UIColor.white
        geo.materials = [mat]
        scene.rootNode.addChildNode(SCNNode(geometry: geo))

        // The plate's outline (256 mm) at the average height, for scale.
        let plate = SCNBox(width: 256, height: 0.5, length: 256, chamferRadius: 0)
        plate.firstMaterial?.diffuse.contents = UIColor(white: 0.35, alpha: 0.35)
        let plateNode = SCNNode(geometry: plate)
        plateNode.position = SCNVector3(Float(128 - cx), Float(-spread * exaggeration - 4), Float(cy - 128))
        scene.rootNode.addChildNode(plateNode)

        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.zFar = 2000
        cam.position = SCNVector3(0, 230, 260)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)

        let light = SCNNode()
        light.light = SCNLight()
        light.light?.type = .directional
        light.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 6, 0)
        scene.rootNode.addChildNode(light)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 450
        scene.rootNode.addChildNode(ambient)
        return scene
    }
}
#endif
