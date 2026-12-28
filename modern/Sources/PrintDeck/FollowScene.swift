#if os(iOS)
import SwiftUI
import SceneKit
import PrintDeckCore

/// The running job in 3D, for "Follow in 3D": what's printed as solid, lit lines; the layer being printed in a bright
/// colour; the shape still to come as a light outline; and a nozzle that moves as the machine's does (`FollowMotion`).
/// For firmware without a live position it glides along the lines between the printer's reports, every second or two.
/// (`ToolpathScene` draws files and the slicer's preview.)
struct FollowScene: UIViewRepresentable {
    let toolpath: Toolpath
    let coloring: ToolpathColoring
    let ranges: ToolpathRanges
    /// The machine's own movement.
    let motion: FollowMotion
    /// Draw the outline of what's left.
    let showsRest: Bool
    let viewpoint: FollowViewpoint
    /// Changing this puts the view back to `viewpoint`, however it has been turned since.
    var resetToken = 0

    private static func firstFilament(_ tp: Toolpath) -> (Float, Float, Float) {
        tp.segmentCount > 0 ? ToolpathScene.filament(tp, tp.tool(0)) : (0, 0, 0)
    }

    /// The colour of the layer being printed; nil when it keeps its line types' colours.
    static func highlight(_ tp: Toolpath, _ coloring: ToolpathColoring) -> UIColor? {
        switch coloring {
        case .lineType: return nil
        case .height: return .white
        case .filament:
            let c = FollowColors.highlight(on: firstFilament(tp))
            return UIColor(red: CGFloat(c.0), green: CGFloat(c.1), blue: CGFloat(c.2), alpha: 1)
        }
    }

    /// The colour of printed lines, for the legend; nil when there isn't a single one.
    static func printedColor(_ tp: Toolpath, _ coloring: ToolpathColoring) -> UIColor? {
        guard coloring == .filament, tp.filamentColors.count < 2 else { return nil }
        let c = FollowColors.visible(firstFilament(tp))
        return UIColor(red: CGFloat(c.0), green: CGFloat(c.1), blue: CGFloat(c.2), alpha: 1)
    }

    /// Sets the angle of view so that what has to fit does, upright and sideways.
    final class FittingView: SCNView {
        var half = CGSize(width: 0.364, height: 0.364)   // ViewPose.halfWidth, halfHeight

        func fit(_ cam: SCNCamera) {
            let across = bounds.width * half.height < bounds.height * half.width
            cam.projectionDirection = across ? .horizontal : .vertical
            cam.fieldOfView = 2 * atan(across ? half.width : half.height) * 180 / .pi
        }

        private var fitted = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != fitted, let cam = pointOfView?.camera else { return }
            fitted = bounds.size
            fit(cam)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FittingView {
        let v = FittingView()
        v.backgroundColor = UIColor(white: 0.08, alpha: 1)
        v.antialiasingMode = .multisampling4X
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.inertiaEnabled = true
        update(v, context.coordinator)
        return v
    }

    func updateUIView(_ v: FittingView, context: Context) { update(v, context.coordinator) }

    static func dismantleUIView(_ v: FittingView, coordinator: Coordinator) { coordinator.stop() }

    private func update(_ v: FittingView, _ c: Coordinator) {
        if c.scene == nil || c.toolpath.segmentCount != toolpath.segmentCount || c.toolpath.fileBytes != toolpath.fileBytes {
            c.build(toolpath)
            v.scene = c.scene
            c.resetToken = nil
        }
        c.motion = motion
        c.show(coloring: coloring, ranges: ranges, rest: showsRest)
        if c.resetToken != resetToken || c.viewpoint != viewpoint {
            let first = c.resetToken == nil
            c.resetToken = resetToken
            c.viewpoint = viewpoint
            c.placeCamera(v, animated: !first)
        }
    }

    @MainActor final class Coordinator: NSObject {
        private(set) var scene: SCNScene?
        private(set) var toolpath = Toolpath()
        var resetToken: Int?
        var viewpoint = FollowViewpoint.overview

        // The whole file's vertices; a run of segments is a slice of these with the start of the indices.
        private var solid = true, width: Float = 0.45
        private var vertexBytes = 0, indexBytes = 0, indicesPerSegment = 0   // per segment
        private var positions = Data(), normals = Data(), colors = Data(), indices = Data()

        private var printedNode = SCNNode(), currentNode = SCNNode(), partialNode = SCNNode(), restNode = SCNNode()
        private var nozzle = SCNNode()
        private var center = SCNVector3Zero
        private let camera = SCNNode()
        private var shownLayer = 0
        private let printed = SCNMaterial(), current = SCNMaterial(), rest = SCNMaterial()

        // What's on screen
        private var coloring: ToolpathColoring?
        private var ranges: ToolpathRanges?
        private var showsRest = true
        private var printedTo = -1
        private var layerRun = 0..<0, currentRun = 0..<0
        private var layerSources: [SCNGeometrySource] = []
        private var restLayer: Int?

        // Following
        var motion: FollowMotion?
        private var live: NozzleTracker.State?   // as last drawn
        private var head = ToolpathPlayhead(done: 0)
        private var isFollowing = false
        private var target = 0
        private var targetAt: CFTimeInterval = 0
        private var speed: Float = 0   // mm/s on screen
        private var link: CADisplayLink?

        // MARK: Scene

        func build(_ tp: Toolpath) {
            stop()
            toolpath = tp
            width = tp.lineSpacing() * 1.04
            let mesh = ToolpathMesh(tp, width: width)
            solid = mesh.solid
            vertexBytes = mesh.verticesPerSegment * 12
            indicesPerSegment = mesh.indicesPerSegment
            indexBytes = mesh.indicesPerSegment * 4
            positions = Self.data(mesh.positions)
            normals = Self.data(mesh.normals)
            indices = mesh.indices.withUnsafeBufferPointer { Data(buffer: $0) }
            coloring = nil
            ranges = nil
            isFollowing = false
            live = nil

            for m in [printed, current] {
                m.lightingModel = solid ? .lambert : .constant
                m.isDoubleSided = true
            }
            rest.lightingModel = .constant
            rest.diffuse.contents = UIColor(white: 1, alpha: 0.3)
            rest.blendMode = .alpha
            rest.writesToDepthBuffer = false

            let s = SCNScene()
            printedNode = SCNNode(); currentNode = SCNNode(); partialNode = SCNNode(); restNode = SCNNode()
            for n in [printedNode, currentNode, partialNode, restNode] { s.rootNode.addChildNode(n) }
            s.rootNode.addChildNode(ToolpathScene.plate())
            center = ToolpathScene.pt((tp.minX + tp.maxX) / 2, (tp.minY + tp.maxY) / 2, tp.maxZ / 3)
            let radius = max(40, max(tp.maxX - tp.minX, tp.maxY - tp.minY, tp.maxZ) * 0.75)
            nozzle = Self.makeNozzle(scale: min(1.4, max(0.5, radius / 110)))
            nozzle.isHidden = true
            s.rootNode.addChildNode(nozzle)

            // Light from the front left, above; a weak one from behind; and some everywhere. Tops, fronts and sides
            // each get their own shade, which is what makes the lines read as solid.
            func light(_ type: SCNLight.LightType, _ intensity: CGFloat, toward d: SCNVector3 = SCNVector3Zero) {
                let n = SCNNode()
                n.light = SCNLight()
                n.light?.type = type
                n.light?.intensity = intensity
                if type == .directional { n.look(at: d, up: SCNVector3(0, 0, -1), localFront: SCNVector3(0, 0, -1)) }
                s.rootNode.addChildNode(n)
            }
            light(.ambient, 380)
            light(.directional, 720, toward: SCNVector3(-0.35, -1, -0.6))
            light(.directional, 220, toward: SCNVector3(0.6, -0.3, 0.8))

            camera.camera = SCNCamera()
            camera.camera?.zNear = 2
            camera.camera?.zFar = 3000
            s.rootNode.addChildNode(camera)
            scene = s
        }

        func placeCamera(_ v: FittingView, animated: Bool) {
            guard let lens = camera.camera else { return }
            let pose = aim()
            if animated, let now = v.pointOfView, now !== camera {   // turned by hand: start from there
                camera.transform = now.presentation.worldTransform
                if let c = now.camera { lens.fieldOfView = c.fieldOfView }
            }
            v.pointOfView = camera
            v.half = CGSize(width: CGFloat(pose.halfWidth), height: CGFloat(pose.halfHeight))
            SCNTransaction.begin()
            SCNTransaction.animationDuration = animated ? 0.6 : 0
            look(pose)
            v.fit(lens)
            SCNTransaction.commit()
            v.defaultCameraController.target = center
        }

        private func aim() -> ViewPose {
            viewpoint.pose(for: toolpath, nozzleZ: toolpath.layerZ.isEmpty ? 0 : toolpath.layerZ[min(shownLayer, toolpath.layerCount - 1)])
        }

        private func look(_ p: ViewPose) {
            func scene(_ d: SIMD3<Float>) -> SCNVector3 { SCNVector3(d.x, d.z, -d.y) }
            let at = p.eye + p.forward
            camera.position = ToolpathScene.pt(p.eye.x, p.eye.y, p.eye.z)
            camera.look(at: ToolpathScene.pt(at.x, at.y, at.z), up: scene(p.up), localFront: SCNVector3(0, 0, -1))
        }

        /// A brass nozzle with its tip at the node's origin.
        private static func makeNozzle(scale: Float) -> SCNNode {
            func part(_ g: SCNGeometry, _ color: UIColor, y: Float) -> SCNNode {
                g.firstMaterial?.lightingModel = .lambert
                g.firstMaterial?.diffuse.contents = color
                g.firstMaterial?.emission.contents = color.withAlphaComponent(1)
                g.firstMaterial?.emission.intensity = 0.25
                let n = SCNNode(geometry: g)
                n.position = SCNVector3(0, y, 0)
                return n
            }
            let node = SCNNode()
            node.addChildNode(part(SCNCone(topRadius: 3.6, bottomRadius: 0.5, height: 7), UIColor(red: 0.95, green: 0.78, blue: 0.4, alpha: 1), y: 3.5))
            node.addChildNode(part(SCNCylinder(radius: 4.4, height: 5), UIColor(red: 0.8, green: 0.62, blue: 0.28, alpha: 1), y: 9.5))
            node.addChildNode(part(SCNCylinder(radius: 2.6, height: 8), UIColor(white: 0.7, alpha: 1), y: 16))
            node.scale = SCNVector3(scale, scale, scale)
            return node
        }

        // MARK: What to show

        func show(coloring new: ToolpathColoring, ranges r: ToolpathRanges, rest showRest: Bool) {
            let recolor = coloring != new, redraw = recolor || showsRest != showRest
            guard redraw || ranges != r else { return }
            if recolor {
                coloring = new
                paint(new)
            }
            if redraw {
                showsRest = showRest
                printedTo = -1
                layerRun = 0..<0
                currentNode.geometry = nil
                restLayer = nil
            }
            let changed = ranges != r
            ranges = r
            guard r.nozzleAt != nil else {   // finished, or looking through the layers
                isFollowing = false
                live = nil
                stop()
                nozzle.isHidden = true
                partialNode.geometry = nil
                draw(printed: r.printedEnd, upTo: r.highlightEnd)
                return
            }
            if changed { follow(to: r.highlightEnd) }
            if link == nil {
                let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                l.add(to: .main, forMode: .common)
                link = l
            }
            if live == nil || redraw { drawHead(at: live.map { ($0.x, $0.y, $0.z) } ?? head.position(in: toolpath)) }
        }

        /// Notes how far the printer says it is, for gliding there when there's no live position.
        private func follow(to done: Int) {
            let now = CACurrentMediaTime()
            let layersAhead = toolpath.layer(ofSegment: max(0, done - 1)) - toolpath.layer(ofSegment: max(0, head.done - 1))
            if !isFollowing || done < head.done || layersAhead > 2 {   // just opened, or far behind: go straight there
                head = ToolpathPlayhead(done: done)
                target = done
                targetAt = now
                speed = 0
                isFollowing = true
                return
            }
            guard done != target else { return }
            // Spread the way there over the time the printer took to report the last stretch.
            let interval = min(6, max(1.6, now - targetAt))
            target = done
            targetAt = now
            speed = head.distance(to: done, in: toolpath) / Float(interval)
        }

        @objc private func tick(_ l: CADisplayLink) {
            if let s = motion?.state(at: l.targetTimestamp) {
                guard s != live else { return }   // standing still
                live = s
                head = ToolpathPlayhead(done: s.progress.segmentsDone, along: s.progress.isPrinting ? s.progress.along : 0)
                drawHead(at: (s.x, s.y, s.z))
                return
            }
            live = nil
            guard head.done < target else { return }
            head.advance(speed * Float(min(0.25, l.targetTimestamp - l.timestamp)), in: toolpath, to: target)
            drawHead(at: head.position(in: toolpath))
        }

        /// Also breaks the display link's hold on this object.
        func stop() {
            link?.invalidate()
            link = nil
        }

        private func drawHead(at position: (x: Float, y: Float, z: Float)?) {
            guard isFollowing, let p = position else { return }
            let l = toolpath.layer(ofSegment: head.along > 0 ? head.done : max(0, head.done - 1))
            let start = toolpath.layerStart[l]
            draw(printed: start, upTo: max(start, head.done))
            partialNode.geometry = ToolpathMesh(toolpath, upTo: head, solid: solid, width: width).map { m in
                var sources = [Self.source(Self.data(m.positions), .vertex)]
                if solid { sources.append(Self.source(Self.data(m.normals), .normal)) }
                if coloring == .lineType { sources.append(Self.source(Self.data(m.colors { _ in FollowColors.linear(toolpath.lineType(head.done).rgb) }), .color)) }
                return geometry(sources, segments: 1, current)
            }
            nozzle.position = ToolpathScene.pt(p.x, p.y, p.z)
            nozzle.isHidden = false
        }

        /// Segments [0, a) as printed, [a, b) as the current layer, and the outline of the layers above.
        private func draw(printed a0: Int, upTo b0: Int) {
            let n = toolpath.segmentCount
            let a = min(max(0, a0), n), b = min(max(a, b0), n)
            if a != printedTo {
                printedTo = a
                printedNode.geometry = a > 0 ? geometry(sources(0..<a, colored: true), segments: a, printed) : nil
            }
            if b > a, layerRun.lowerBound != a || layerRun.upperBound < b {
                // The whole layer's vertices once; how much of it is drawn is up to the indices.
                layerRun = a..<max(b, toolpath.layerStart[toolpath.layer(ofSegment: a) + 1])
                layerSources = sources(layerRun, colored: coloring == .lineType)
            }
            if a..<b != currentRun || currentNode.geometry == nil {
                currentRun = a..<b
                currentNode.geometry = b > a ? geometry(layerSources, segments: b - a, current) : nil
            }
            let top = toolpath.layer(ofSegment: max(0, b - 1))
            if shownLayer != top {
                shownLayer = top
                if viewpoint == .camera {   // it stays level with the nozzle; the bed goes down
                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = 0.4
                    look(aim())
                    SCNTransaction.commit()
                }
            }
            if restLayer != top {
                restLayer = top
                restNode.geometry = showsRest ? outline(above: top) : nil
            }
        }

        // MARK: Geometry

        private func paint(_ coloring: ToolpathColoring) {
            let tp = toolpath, top = max(0.01, tp.maxZ)
            let tools = (0..<16).map { FollowColors.visible(ToolpathScene.filament(tp, $0)) }
            let n = tp.segmentCount
            var perSegment = [(Float, Float, Float)](repeating: (0, 0, 0), count: n)
            for s in 0..<n {
                let p = s * 6, t = tp.points[p + 2] / top
                let c: (Float, Float, Float) = switch coloring {
                case .filament: tools[tp.tool(s)]
                case .lineType: tp.lineType(s).rgb
                case .height: (0.2 + 0.8 * t, 0.45 + 0.1 * t, 1.0 - 0.9 * t)
                }
                // Lines along X a touch lighter than lines along Y, so the weave shows on flat areas.
                let len = tp.length(s), k = 0.86 + 0.14 * (len > 0 ? abs(tp.points[p + 3] - tp.points[p]) / len : 1)
                perSegment[s] = FollowColors.linear((c.0 * k, c.1 * k, c.2 * k))
            }
            let per = vertexBytes / 12
            var out = [Float]()
            out.reserveCapacity(n * per * 3)
            for c in perSegment { for _ in 0..<per { out.append(c.0); out.append(c.1); out.append(c.2) } }
            colors = Self.data(out)

            // Colouring by line type, the current layer keeps its colours and what's under it steps back.
            printed.multiply.contents = UIColor(white: coloring == .lineType ? 0.5 : 1, alpha: 1)
            let hi = FollowScene.highlight(tp, coloring)
            current.diffuse.contents = hi ?? .white
            current.emission.contents = hi ?? .white
            current.emission.intensity = hi == nil ? 0.08 : 0.18
        }

        private func sources(_ run: Range<Int>, colored: Bool) -> [SCNGeometrySource] {
            let bytes = (run.lowerBound * vertexBytes)..<(run.upperBound * vertexBytes)
            var s = [Self.source(positions.subdata(in: bytes), .vertex)]
            if solid { s.append(Self.source(normals.subdata(in: bytes), .normal)) }
            if colored { s.append(Self.source(colors.subdata(in: bytes), .color)) }
            return s
        }

        private func geometry(_ sources: [SCNGeometrySource], segments: Int, _ material: SCNMaterial) -> SCNGeometry {
            let e = SCNGeometryElement(data: indices.subdata(in: 0..<(segments * indexBytes)),
                                       primitiveType: solid ? .triangles : .line,
                                       primitiveCount: segments * indicesPerSegment / (solid ? 3 : 2), bytesPerIndex: 4)
            let g = SCNGeometry(sources: sources, elements: [e])
            g.materials = [material]
            return g
        }

        private func outline(above layer: Int) -> SCNGeometry? {
            let tp = toolpath, segments = tp.outline(above: layer)
            guard !segments.isEmpty else { return nil }
            var v: [SCNVector3] = []
            v.reserveCapacity(segments.count * 2)
            for s in segments {
                let p = s * 6
                v.append(ToolpathScene.pt(tp.points[p], tp.points[p + 1], tp.points[p + 2]))
                v.append(ToolpathScene.pt(tp.points[p + 3], tp.points[p + 4], tp.points[p + 5]))
            }
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v)],
                                elements: [SCNGeometryElement(indices: (0..<UInt32(v.count)).map { $0 }, primitiveType: .line)])
            g.materials = [rest]
            return g
        }

        private static func data(_ a: [Float]) -> Data { a.withUnsafeBufferPointer { Data(buffer: $0) } }

        private static func source(_ d: Data, _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data: d, semantic: semantic, vectorCount: d.count / 12, usesFloatComponents: true,
                              componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        }
    }
}
#endif
