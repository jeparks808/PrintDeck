#if os(iOS)
import SwiftUI
import SceneKit
import PrintDeckCore

// MARK: Loading

/// Parsed toolpaths kept on the device, one per viewer ("job" and "file"), as the iPad app does: reopening a file
/// doesn't download it again. Keyed by the file's path and size.
enum ToolpathCache {
    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("toolpaths")
    }

    static func load(slot: String, path: String, size: Int64) -> Toolpath? {
        let info = folder.appendingPathComponent(slot + ".json")
        guard let d = try? Data(contentsOf: info),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              j["path"] as? String == path,
              size <= 0 || (j["size"] as? NSNumber)?.int64Value == size,
              let raw = try? Data(contentsOf: folder.appendingPathComponent(slot + ".tp"), options: .alwaysMapped)
        else { return nil }
        return Toolpath(serialized: raw)
    }

    static func save(_ tp: Toolpath, slot: String, path: String, size: Int64) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? tp.serialized().write(to: folder.appendingPathComponent(slot + ".tp"))
        let info = try? JSONSerialization.data(withJSONObject: ["path": path, "size": size])
        try? info?.write(to: folder.appendingPathComponent(slot + ".json"))
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }
}

/// Downloads a G-code file from the printer and turns it into a `Toolpath`, off the main thread.
/// One loader per place it's shown (the running job, and a file opened in Files), each keeping the last one.
@MainActor @Observable
final class ToolpathLoader {
    let slot: String
    init(slot: String) { self.slot = slot }
    private(set) var path: String?
    private(set) var toolpath: Toolpath?
    /// 0…1 while downloading and reading; nil when idle.
    private(set) var progress: Double?
    private(set) var error: String?
    private var task: Task<Void, Never>?

    func load(_ path: String, from client: (any PrinterClient)?, size: Int64 = 0) {
        guard path != self.path || (toolpath == nil && progress == nil) else { return }
        task?.cancel()
        self.path = path
        toolpath = nil
        error = nil
        let slot = slot
        progress = 0
        task = Task { [weak self] in
            // The copy saved on the device, if it's this file.
            let cached = await Task.detached(priority: .userInitiated) { ToolpathCache.load(slot: slot, path: path, size: size) }.value
            if let cached {
                guard let self, self.path == path else { return }
                self.toolpath = cached
                self.progress = nil
                return
            }
            guard let client else {
                self?.progress = nil
                self?.error = "Not connected to the printer."
                return
            }
            let url = client.fileURL(path)
            do {
                let file = try await Downloader.fetch(url) { p in
                    Task { @MainActor in if self?.path == path { self?.progress = p * 0.8 } }
                }
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                let tp = try await Task.detached(priority: .userInitiated) { () throws -> Toolpath in
                    let data = try Data(contentsOf: file, options: .alwaysMapped)
                    return Toolpath.parse(data) { p in
                        Task { @MainActor in if self?.path == path { self?.progress = 0.8 + p * 0.2 } }
                    }
                }.value
                guard let self, self.path == path else { return }
                self.toolpath = tp
                self.progress = nil
                if tp.segmentCount == 0 { self.error = "No extrusions found in this file." }
                else { Task.detached(priority: .utility) { ToolpathCache.save(tp, slot: slot, path: path, size: size) } }
            } catch {
                guard let self, self.path == path, !(error is CancellationError) else { return }
                self.progress = nil
                if case PrinterError.http(500, _) = error, client.kind == .sdcp {
                    // Elegoo's web server answers "device busy" while a job is being prepared or printed.
                    self.error = "The printer won't send files while it's busy printing. Trying again every 20 s…"
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    if self.path == path, self.toolpath == nil, self.error != nil {
                        self.path = nil
                        self.error = nil
                        self.load(path, from: client, size: size)
                    }
                    return
                }
                self.error = "Couldn't load the file: \(error.localizedDescription)"
            }
        }
    }

    func reload() {
        guard let p = path else { return }
        path = nil
        toolpath = nil
        progress = nil
        try? FileManager.default.removeItem(at: ToolpathCache.folder.appendingPathComponent(slot + ".json"))
        load(p, from: lastClient)
    }

    var lastClient: (any PrinterClient)?
}

/// A file download that reports progress (big G-code files take a minute over the printer's Wi-Fi).
private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var cont: CheckedContinuation<URL, Error>?
    private let onProgress: @Sendable (Double) -> Void

    private init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

    static func fetch(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = Downloader(progress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                d.cont = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is deleted when this returns: move it somewhere of ours first.
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { cont?.resume(throwing: PrinterError.http(code, "")); cont = nil; return }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gcode")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            cont?.resume(returning: dest)
        } catch { cont?.resume(throwing: error) }
        cont = nil
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont?.resume(throwing: error); cont = nil }
    }
}

// MARK: Drawing

enum ToolpathColoring: String, CaseIterable, Identifiable {
    case filament = "Filament", lineType = "Line type", height = "Height"
    var id: String { rawValue }
}

/// What to draw: segments [0, printedEnd) as printed, [printedEnd, highlightEnd) bright (the current layer),
/// the rest as a faint ghost; and the nozzle at the end of `nozzleAt` (a segment index), if any.
struct ToolpathRanges: Equatable {
    var printedEnd = 0
    var highlightEnd = 0
    var nozzleAt: Int?
}

struct ToolpathScene: UIViewRepresentable {
    let toolpath: Toolpath
    let coloring: ToolpathColoring
    let ranges: ToolpathRanges
    /// Changing this puts the camera back where it started.
    var resetToken = 0

    final class Coordinator {
        var scene: SCNScene?
        var shownCount = -1, shownBytes = -1
        var coloring: ToolpathColoring?
        var ranges: ToolpathRanges?
        var resetToken = -1
        var vertices: SCNGeometrySource?
        var colors: SCNGeometrySource?
        var indices = Data()
        var node = SCNNode()
        var nozzle = SCNNode()
        var center = SCNVector3Zero
        var radius: Float = 100
        let printed = SCNMaterial(), current = SCNMaterial(), ghost = SCNMaterial()

        init() {
            for m in [printed, current, ghost] {
                m.lightingModel = .constant
                m.isDoubleSided = true
            }
            printed.diffuse.contents = UIColor(white: 0.82, alpha: 1)
            current.diffuse.contents = UIColor.white
            ghost.diffuse.contents = UIColor(white: 1, alpha: 0.10)
            ghost.writesToDepthBuffer = false
            ghost.blendMode = .alpha
            let ball = SCNSphere(radius: 1.6)
            ball.firstMaterial?.lightingModel = .constant
            ball.firstMaterial?.diffuse.contents = UIColor.orange
            nozzle.geometry = ball
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = UIColor(white: 0.08, alpha: 1)
        v.antialiasingMode = .multisampling4X
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        update(v, context.coordinator)
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) { update(v, context.coordinator) }

    private func update(_ v: SCNView, _ c: Coordinator) {
        let tp = toolpath
        if c.shownCount != tp.segmentCount || c.shownBytes != tp.fileBytes || c.scene == nil {
            c.shownCount = tp.segmentCount
            c.shownBytes = tp.fileBytes
            c.coloring = nil
            c.ranges = nil
            build(c)
            v.scene = c.scene
            c.resetToken = -1
        }
        if c.coloring != coloring {
            c.coloring = coloring
            c.colors = colorSource(tp)
            c.ranges = nil
        }
        if c.ranges != ranges {
            c.ranges = ranges
            applyRanges(c)
        }
        if c.resetToken != resetToken {
            c.resetToken = resetToken
            placeCamera(v, c)
        }
    }

    /// Printer mm → scene: x right, y up (print height), bed Y toward the back is away from the camera (−z).
    private static let half = Float(CentauriPlate.printable / 2)
    static func pt(_ x: Float, _ y: Float, _ z: Float) -> SCNVector3 { SCNVector3(x - half, z, half - y) }

    private func build(_ c: Coordinator) {
        let tp = toolpath
        let scene = SCNScene()
        // Vertices, two per segment.
        var verts = [Float](repeating: 0, count: tp.points.count)
        let h = Self.half
        for i in stride(from: 0, to: tp.points.count, by: 3) {
            verts[i] = tp.points[i] - h
            verts[i + 1] = tp.points[i + 2]
            verts[i + 2] = h - tp.points[i + 1]
        }
        let n = tp.segmentCount * 2
        c.vertices = SCNGeometrySource(data: verts.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .vertex,
                                       vectorCount: n, usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let idx = (0..<UInt32(n)).map { $0 }
        c.indices = idx.withUnsafeBufferPointer { Data(buffer: $0) }
        c.node = SCNNode()
        scene.rootNode.addChildNode(c.node)
        c.nozzle.isHidden = true
        scene.rootNode.addChildNode(c.nozzle)
        scene.rootNode.addChildNode(Self.plate())
        c.center = Self.pt((tp.minX + tp.maxX) / 2, (tp.minY + tp.maxY) / 2, tp.maxZ / 3)
        c.radius = max(40, max(tp.maxX - tp.minX, tp.maxY - tp.minY, tp.maxZ) * 0.75)
        let cam = SCNNode()
        cam.name = "camera"
        cam.camera = SCNCamera()
        cam.camera?.zNear = 1
        cam.camera?.zFar = 3000
        cam.camera?.fieldOfView = 40
        scene.rootNode.addChildNode(cam)
        c.scene = scene
    }

    private func placeCamera(_ v: SCNView, _ c: Coordinator) {
        guard let cam = c.scene?.rootNode.childNode(withName: "camera", recursively: false) else { return }
        let d = c.radius * 2.6
        cam.position = SCNVector3(c.center.x + d * 0.35, c.center.y + d * 0.6, c.center.z + d * 0.75)
        cam.look(at: c.center, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        v.pointOfView = cam
        v.defaultCameraController.target = c.center
    }

    private func applyRanges(_ c: Coordinator) {
        guard let vs = c.vertices, let cs = c.colors else { return }
        let n = toolpath.segmentCount
        let a = min(max(0, ranges.printedEnd), n), b = min(max(a, ranges.highlightEnd), n)
        var elements: [SCNGeometryElement] = [], materials: [SCNMaterial] = []
        func add(_ from: Int, _ to: Int, _ m: SCNMaterial) {
            guard to > from else { return }
            elements.append(SCNGeometryElement(data: c.indices.subdata(in: (from * 8)..<(to * 8)), primitiveType: .line,
                                               primitiveCount: to - from, bytesPerIndex: 4))
            materials.append(m)
        }
        add(0, a, c.printed)
        add(a, b, c.current)
        add(b, n, c.ghost)
        let g = SCNGeometry(sources: [vs, cs], elements: elements)
        g.materials = materials
        c.node.geometry = g
        if let s = ranges.nozzleAt, s >= 0, s < n {
            let p = toolpath.points
            c.nozzle.position = Self.pt(p[s * 6 + 3], p[s * 6 + 4], p[s * 6 + 5] + 1.2)
            c.nozzle.isHidden = false
        } else {
            c.nozzle.isHidden = true
        }
    }

    /// A tool's filament colour from the file, r g b 0…1.
    static func filament(_ tp: Toolpath, _ tool: Int) -> (Float, Float, Float) {
        let colors = tp.filamentColors
        guard !colors.isEmpty else { return (1.0, 0.58, 0.2) }
        let v = colors[min(tool, colors.count - 1)]
        return (Float((v >> 16) & 255) / 255, Float((v >> 8) & 255) / 255, Float(v & 255) / 255)
    }

    private func colorSource(_ tp: Toolpath) -> SCNGeometrySource {
        var out = [Float](repeating: 0, count: tp.segmentCount * 6)
        let top = max(0.01, tp.maxZ)
        for s in 0..<tp.segmentCount {
            let t = tp.points[s * 6 + 2] / top   // 0 at the bed, 1 at the top
            var rgb: (Float, Float, Float)
            switch coloring {
            case .filament:
                var f = Self.filament(tp, tp.tool(s))
                // Lift dark filament so it shows on the dark background, then shade by height.
                let lum = 0.3 * f.0 + 0.59 * f.1 + 0.11 * f.2
                if lum < 0.25 { let l = 0.25 - lum; f = (f.0 + l, f.1 + l, f.2 + l) }
                let k = 0.45 + 0.55 * t
                rgb = (f.0 * k, f.1 * k, f.2 * k)
            case .lineType:
                let f = tp.lineType(s).rgb
                let k = 0.6 + 0.4 * t
                rgb = (f.0 * k, f.1 * k, f.2 * k)
            case .height:
                rgb = (0.2 + 0.8 * t, 0.45 + 0.1 * t, 1.0 - 0.9 * t)
            }
            for v in 0..<2 {
                out[s * 6 + v * 3] = rgb.0
                out[s * 6 + v * 3 + 1] = rgb.1
                out[s * 6 + v * 3 + 2] = rgb.2
            }
        }
        return SCNGeometrySource(data: out.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color,
                                 vectorCount: tp.segmentCount * 2, usesFloatComponents: true, componentsPerVector: 3,
                                 bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
    }

    /// The Centauri Carbon's plate and its printable square, just under the first layer.
    static func plate() -> SCNNode {
        let node = SCNNode()
        let t = CentauriPlate.triangles
        let tv = stride(from: 0, to: t.count, by: 2).map { Self.pt(t[$0], t[$0 + 1], -0.3) }
        let tri = SCNGeometry(sources: [SCNGeometrySource(vertices: tv)],
                              elements: [SCNGeometryElement(indices: (0..<Int32(tv.count)).map { $0 }, primitiveType: .triangles)])
        tri.firstMaterial?.lightingModel = .constant
        tri.firstMaterial?.diffuse.contents = UIColor(white: 0.17, alpha: 1)
        tri.firstMaterial?.isDoubleSided = true
        node.addChildNode(SCNNode(geometry: tri))
        let p = Float(CentauriPlate.printable)
        let sq = [(0, 0), (p, 0), (p, 0), (p, p), (p, p), (0, p), (0, p), (0, 0)].map { Self.pt($0.0, $0.1, -0.2) }
        let lines = SCNGeometry(sources: [SCNGeometrySource(vertices: sq)],
                                elements: [SCNGeometryElement(indices: (0..<Int32(sq.count)).map { $0 }, primitiveType: .line)])
        lines.firstMaterial?.lightingModel = .constant
        lines.firstMaterial?.diffuse.contents = UIColor(white: 0.35, alpha: 1)
        node.addChildNode(SCNNode(geometry: lines))
        return node
    }
}

// MARK: Page

/// How Follow in 3D shows the print and the camera.
enum FollowLayout: String, CaseIterable, Identifiable {
    case modelWithCamera, cameraWithModel, sideBySide, modelOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .modelWithCamera: "3D large, camera small"
        case .cameraWithModel: "Camera large, 3D small"
        case .sideBySide: "Side by side"
        case .modelOnly: "3D only"
        }
    }
    var icon: String {
        switch self {
        case .modelWithCamera: "pip"
        case .cameraWithModel: "pip.fill"
        case .sideBySide: "rectangle.split.2x1"
        case .modelOnly: "cube"
        }
    }
}

/// A file's toolpath in 3D. For the running job (`live`), it follows the print: everything printed so far, the
/// current layer up to the nozzle, and an outline of the rest (`FollowScene`). Drag the slider to look through the
/// layers.
struct ToolpathView: View {
    let path: String
    let live: Bool
    @Environment(PrinterStore.self) private var store
    @AppStorage("PDToolpathColoring") private var coloring: ToolpathColoring = .filament
    @AppStorage("PDFollowRest") private var showRest = true
    @AppStorage("PDFollowView") private var viewpoint: FollowViewpoint = .camera
    @AppStorage("PDFollowLayout") private var layout: FollowLayout = .modelWithCamera
    @AppStorage("PDFollowPipCorner") private var corner = 3   // as in ScreenMirrorView
    @AppStorage("PDCameraOn") private var cameraOn = true
    @State private var motion = FollowMotion()
    @State private var following = true
    @State private var layer: Double = 0
    @State private var reset = 0

    private var loader: ToolpathLoader { live ? store.jobToolpath : store.fileToolpath }

    var body: some View {
        let l = loader
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.08)
                if let tp = l.toolpath, l.path == path, tp.segmentCount > 0 {
                    if live {
                        follow(tp)
                    } else {
                        ToolpathScene(toolpath: tp, coloring: coloring, ranges: ranges(tp), resetToken: reset)
                    }
                } else if let e = l.error, l.path == path {
                    VStack(spacing: 10) {
                        Label(e, systemImage: "exclamationmark.triangle").multilineTextAlignment(.center)
                        Button("Try again") { l.lastClient = store.client; l.reload() }.buttonStyle(.bordered)
                    }
                    .padding()
                } else {
                    VStack(spacing: 10) {
                        ProgressView(value: l.progress ?? 0).frame(maxWidth: 240)
                        Text((l.progress ?? 0) < 0.8 ? "Downloading from the printer… \(Int(((l.progress ?? 0) / 0.8) * 100))%"
                             : "Reading the G-code…")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let tp = l.toolpath, l.path == path, tp.layerCount > 0 { controls(tp) }
        }
        .navigationTitle(PrintFile(path: path, modified: .now, size: 0).displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if live, hasCamera {
                Menu {
                    Picker("Layout", selection: $layout) {
                        ForEach(FollowLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                } label: { Label("Layout", systemImage: layout.icon) }
            }
            Menu {
                Picker("Colour by", selection: $coloring) {
                    ForEach(ToolpathColoring.allCases) { Text($0.rawValue).tag($0) }
                }
                if live { Toggle("Show what's left", isOn: $showRest) }
                Button("Reset view", systemImage: "arrow.counterclockwise") { reset += 1 }
            } label: { Label("View", systemImage: "paintpalette") }
        }
        .onAppear {
            l.lastClient = store.client
            l.load(path, from: store.client, size: store.files.first { $0.path == path }?.size ?? 0)
            if !live, let tp = l.toolpath, l.path == path { layer = Double(tp.layerCount) }
        }
        .task(id: motionKey) {
            guard motionKey != nil, let client = store.client, let tp = l.toolpath else { return }
            await motion.run(client, tp)
        }
        .onChange(of: l.toolpath?.layerCount) { _, n in if !live, let n { layer = Double(n) } }
    }

    private var hasCamera: Bool { cameraOn && store.cameraStream != nil }

    /// The running job in 3D with the live camera, as on the Printer screen page: tap the small window to swap them,
    /// drag it to another corner.
    private func follow(_ tp: Toolpath) -> some View {
        let scene = FollowScene(toolpath: tp, coloring: coloring, ranges: ranges(tp), motion: motion, showsRest: showRest,
                                viewpoint: viewpoint, resetToken: reset)
        let camera = CameraView(url: store.cameraStream, showsFPS: false)
        return GeometryReader { geo in
            switch hasCamera ? layout : .modelOnly {
            case .modelOnly:
                scene
            case .modelWithCamera:
                PictureInPicture(corner: $corner, size: geo.size, swap: { withAnimation(.snappy) { layout = .cameraWithModel } }) {
                    scene
                } small: { camera }
            case .cameraWithModel:
                PictureInPicture(corner: $corner, size: geo.size, swap: { withAnimation(.snappy) { layout = .modelWithCamera } }) {
                    ZoomableCamera()
                } small: { scene.aspectRatio(4 / 3, contentMode: .fit) }
            case .sideBySide:
                let stack = geo.size.width > geo.size.height ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
                stack {
                    scene
                    camera
                }
            }
        }
    }

    /// Whether the running job is this file.
    private var jobIsThis: Bool { live && store.snapshot?.filename == path }

    /// Set while there's a machine to follow: this job is running and its toolpath is here.
    private var motionKey: String? {
        guard jobIsThis, store.snapshot?.state.isActive == true, loader.path == path, let tp = loader.toolpath, tp.segmentCount > 0
        else { return nil }
        return "\(store.client?.host ?? "") \(path) \(tp.fileBytes)"
    }

    private func liveSegments(_ tp: Toolpath) -> Int? {
        guard jobIsThis, let s = store.snapshot else { return nil }
        if s.state == .complete { return tp.segmentCount }
        guard s.state.isActive || s.state == .cancelled || s.state == .error else { return nil }
        if s.filePosition > 0 { return tp.segmentsDone(at: s.filePosition) }
        // Elegoo's firmware says the layer, not the position in the file: show the layers up to the current one
        // (the printer's count scaled to the file's, as they can differ by one or two).
        guard let cur = s.currentLayer, let total = s.totalLayer, total > 0, tp.layerCount > 0 else { return nil }
        let l = min(tp.layerCount, max(1, Int((Double(cur) * Double(tp.layerCount) / Double(total)).rounded())))
        return tp.layerStart[l]
    }

    private func ranges(_ tp: Toolpath) -> ToolpathRanges {
        if following, let done = liveSegments(tp) {
            let active = store.snapshot?.state.isActive == true
            let cur = tp.layer(ofSegment: max(0, done - 1))
            let start = tp.layerStart[cur]
            return ToolpathRanges(printedEnd: active ? start : done, highlightEnd: done,
                                  nozzleAt: active && done > 0 ? done - 1 : nil)
        }
        let n = max(1, min(tp.layerCount, Int(layer.rounded())))
        return ToolpathRanges(printedEnd: tp.layerStart[n - 1], highlightEnd: tp.layerStart[n], nozzleAt: nil)
    }

    @ViewBuilder private func controls(_ tp: Toolpath) -> some View {
        let canFollow = liveSegments(tp) != nil
        let r = ranges(tp)
        let shownLayer = following && canFollow ? tp.layer(ofSegment: max(0, r.highlightEnd - 1)) + 1
            : max(1, min(tp.layerCount, Int(layer.rounded())))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Layer \(shownLayer) of \(tp.layerCount) · Z \(String(format: "%.2f", tp.layerZ[shownLayer - 1])) mm")
                    .font(.subheadline.monospacedDigit())
                Spacer()
                if canFollow {
                    Button(following ? "Following" : "Follow print", systemImage: following ? "dot.radiowaves.left.and.right" : "play") {
                        following.toggle()
                        if !following { layer = Double(shownLayer) }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .tint(following ? .orange : .gray)
                }
            }
            Slider(value: Binding(get: { following && canFollow ? Double(shownLayer) : layer },
                                  set: { following = false; layer = $0 }),
                   in: 1...Double(max(2, tp.layerCount)), step: 1)
            if live { viewpoints }
            if coloring == .lineType { legend(tp) }
            if live {
                if coloring != .lineType { followLegend(tp, printing: canFollow && store.snapshot?.state.isActive == true) }
                if let s = store.snapshot, jobIsThis, s.state.isActive {
                    Text(["\(Int((s.progress * 100).rounded(.down)))%",
                          store.remaining.map { "\(formatDuration($0)) left" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else {
                Text(String(format: "%d lines (merged to ≥%.1f mm) · %.1f MB of G-code · %.1f mm tall",
                            tp.segmentCount, tp.minLength, Double(tp.fileBytes) / 1e6, tp.maxZ))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(white: 0.11))
    }

    /// Where to look from. Tapping the one that's on goes back to it after turning the view by hand.
    private var viewpoints: some View {
        let row = HStack(spacing: 6) {
            ForEach(FollowViewpoint.allCases) { v in
                Button(v.label) {
                    viewpoint = v
                    reset += 1
                }
                .tint(viewpoint == v ? .orange : .gray)
                .accessibilityAddTraits(viewpoint == v ? .isSelected : [])
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }   // large text, small phones
        }
    }

    /// What the colours mean while following: this layer, what's printed, and what's left.
    private func followLegend(_ tp: Toolpath, printing: Bool) -> some View {
        func item(_ name: String, _ color: UIColor) -> some View {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(Color(uiColor: color)).frame(width: 12, height: 8)
                Text(name).font(.caption2)
            }
        }
        return HStack(spacing: 12) {
            if let c = FollowScene.highlight(tp, coloring) { item(printing && following ? "Printing now" : "This layer", c) }
            if let c = FollowScene.printedColor(tp, coloring) { item("Printed", c) }
            if showRest { item("Still to print", UIColor(white: 0.32, alpha: 1)) }
        }
    }

    private func legend(_ tp: Toolpath) -> some View {
        let types = tp.lineTypesPresent
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(types, id: \.rawValue) { t in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: Double(t.rgb.0), green: Double(t.rgb.1), blue: Double(t.rgb.2)))
                            .frame(width: 12, height: 8)
                        Text(t.name).font(.caption2)
                    }
                }
            }
        }
    }
}
#endif
