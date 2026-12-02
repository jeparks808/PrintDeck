import Foundation
import Testing
@testable import PrintDeckCore

/// Replies saved from a real Centauri Carbon running OpenCentauri COSMOS (Moonraker).
func fixture(_ name: String) throws -> Any {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "json"))
    return J.dict(try J.parse(Data(contentsOf: url)))!["result"]!
}

@Test func picksCentauriObjects() throws {
    let names = (J.dict(try fixture("objects-list"))!["objects"] as! [String])
    let o = PrinterObjects(objectNames: names)
    #expect(o.chamberSensor == "temperature_sensor chamber")
    #expect(o.auxFan == "aux_fan")
    #expect(o.caseFan == "case_fan")
    #expect(o.caseLed == "case")
    #expect(o.hasPartFan)
    #expect(o.hasBedMesh)
    #expect(o.queryObjects.contains("fan_generic case_fan"))
}

@Test func parsesIdleSnapshot() throws {
    let names = (J.dict(try fixture("objects-list"))!["objects"] as! [String])
    let status = J.dict(J.dict(try fixture("query-idle"))!, "status")!
    let s = MoonrakerClient.snapshot(status: status, objects: PrinterObjects(objectNames: names))
    #expect(s.state == .standby)
    #expect(s.state.label == "Ready")
    #expect(s.nozzle != nil && s.bed != nil && s.chamber != nil)
    #expect(s.partFan == 0)
    #expect(s.auxFan == 0)
    #expect(s.lightOn == true)       // color_data [[0, 0, 0, 1]]: white on
    #expect(s.speedFactor == 1)
}

@Test func notReadyKlippyWins() {
    let status: [String: Any] = [
        "webhooks": ["state": "shutdown", "state_message": "MCU 'mcu' shutdown"],
        "print_stats": ["state": "printing"],
    ]
    let s = MoonrakerClient.snapshot(status: status, objects: PrinterObjects())
    #expect(s.state == .notReady)
    #expect(s.message == "MCU 'mcu' shutdown")
}

@Test func printingProgressAndLayers() {
    let status: [String: Any] = [
        "webhooks": ["state": "ready"],
        "print_stats": ["state": "printing", "filename": "a/b.gcode", "print_duration": 600.0,
                        "info": ["current_layer": 12, "total_layer": 100]],
        "display_status": ["progress": 0.0],
        "virtual_sdcard": ["progress": 0.25],
    ]
    let s = MoonrakerClient.snapshot(status: status, objects: PrinterObjects())
    #expect(s.state.isActive)
    #expect(s.progress == 0.25)        // no M73 progress, so the file position is used
    #expect(s.currentLayer == 12 && s.totalLayer == 100)
}

@Test func filesNewestFirstGcodeOnly() throws {
    let files = MoonrakerClient.files(from: try fixture("files-list"))
    #expect(!files.isEmpty)
    #expect(files.allSatisfy { $0.path.lowercased().hasSuffix(".gcode") })
    #expect(zip(files, files.dropFirst()).allSatisfy { $0.modified >= $1.modified })
    #expect(PrintFile(path: "x/Cube.gcode", modified: .now, size: 1).displayName == "Cube")
}

@Test func addresses() throws {
    #expect(try MoonrakerClient(address: "192.168.0.185").baseURL.absoluteString == "http://192.168.0.185")
    #expect(try MoonrakerClient(address: " printer.local:7125/ ").baseURL.absoluteString == "http://printer.local:7125")
    #expect(throws: PrinterError.self) { try MoonrakerClient(address: "  ") }
    let c = try MoonrakerClient(address: "10.0.0.2")
    #expect(c.fileURL("sub/My File.gcode").absoluteString == "http://10.0.0.2/server/files/gcodes/sub/My%20File.gcode")
    let q = c.url("/printer/objects/query", [URLQueryItem(name: "fan_generic aux_fan", value: nil)])
    #expect(q.absoluteString == "http://10.0.0.2/printer/objects/query?fan_generic%20aux_fan")
}

@Test func remainingTime() {
    #expect(estimatedRemaining(elapsed: 10, progress: 0.01, slicerTotal: 1000) == 990)
    #expect(estimatedRemaining(elapsed: 10, progress: 0.01, slicerTotal: nil) == nil)
    // Past 25 % the extrapolation alone counts: 1000 s for half → 1000 s left.
    #expect(estimatedRemaining(elapsed: 1000, progress: 0.5, slicerTotal: 5000) == 1000)
    #expect(formatDuration(3725) == "1h 02m")
    #expect(formatDuration(65) == "1m 05s")
}

@Test func mjpegSplitsFramesAcrossChunks() {
    let frame1: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]
    let frame2: [UInt8] = [0xFF, 0xD8, 9, 0xFF, 0xD9]
    let stream = Array("--boundary\r\nContent-Type: image/jpeg\r\n\r\n".utf8) + frame1
        + Array("\r\n--boundary\r\n\r\n".utf8) + frame2
    var s = MJPEGSplitter()
    var frames: [Data] = []
    // Feed it in awkward 3-byte chunks so markers get split.
    var i = 0
    while i < stream.count {
        frames += s.append(Data(stream[i..<min(i + 3, stream.count)]))
        i += 3
    }
    #expect(frames == [Data(frame1), Data(frame2)])
}

@Test func elegooMetadata() throws {
    let m = MoonrakerClient.metadata(from: J.dict(try fixture("metadata-elegoo"))!)
    #expect(m.estimatedTime == 8306)
    #expect(m.layerCount == 291)
    #expect(m.layerHeight == 0.24 && m.nozzleDiameter == 0.6)
    #expect(m.firstLayerNozzle == 220 && m.firstLayerBed == 60)
    #expect(m.filaments.count == 4)
    #expect(m.filaments[1] == Filament(color: "#FFFF00", type: "PLA", name: "SUNLU PLA @System - Yellow"))
    #expect(m.thumbnails.last == ".thumbs/part-144x144.png")   // largest last
}

@Test func canvasLanes() throws {
    let names = (J.dict(try fixture("objects-list"))!["objects"] as! [String])
    let o = PrinterObjects(objectNames: names)
    #expect(o.lanes == ["CANVAS_1", "CANVAS_2", "CANVAS_3", "CANVAS_4"])
    #expect(o.queryObjects.contains("AFC_lane CANVAS_3"))
    let status = J.dict(J.dict(try fixture("query-mesh-canvas"))!, "status")!
    let s = MoonrakerClient.snapshot(status: status, objects: o)
    #expect(s.lanes.count == 4)
    #expect(s.lanes[1] == Lane(name: "CANVAS_2", number: 2, tool: "T1", material: "PLA", color: "#FFF242",
                               filamentName: "", vendor: "", hasFilament: true, inToolhead: false, status: "Ready"))
    #expect(s.currentLane == nil)
    #expect(s.afcState == "Idle")
}

@Test func bedMeshFromPrinter() throws {
    let status = J.dict(J.dict(try fixture("query-mesh-canvas"))!, "status")!
    let m = try #require(MoonrakerClient.bedMesh(from: J.dict(status, "bed_mesh")!))
    #expect(m.profile == "default")
    #expect(m.probed.count == 9 && m.probed[0].count == 9)
    #expect(m.mesh.count == 33)
    #expect(m.minX == 10 && m.maxY == 246)
    #expect(abs(m.lowest - -0.847046) < 1e-9 && abs(m.highest - 0.750801) < 1e-9)
    #expect(m.position(row: 0, column: 8, in: m.probed) == (246, 10))
    #expect(m.cornerOffsets().count == 4)
    #expect(MoonrakerClient.bedMesh(from: ["probed_matrix": [[Double]]()]) == nil)
}

@Test func zOffsetAndMotors() {
    let status: [String: Any] = [
        "gcode_move": ["homing_origin": [0.0, 0.0, -0.04, 0.0], "speed_factor": 1.0],
        "stepper_enable": ["steppers": ["stepper_x": false, "stepper_y": true, "stepper_z": false]],
        "toolhead": ["homed_axes": "xyz", "position": [10.0, 20.0, 5.0, 0.0]],
    ]
    let s = MoonrakerClient.snapshot(status: status, objects: PrinterObjects())
    #expect(s.zOffset == -0.04)
    #expect(s.motorsOn == true)
    #expect(s.homedAxes == "xyz")
    let off = MoonrakerClient.snapshot(status: ["stepper_enable": ["steppers": ["stepper_x": false]]], objects: PrinterObjects())
    #expect(off.motorsOn == false)
    #expect(off.zOffset == nil)
}

@Test func historyAndLifetime() throws {
    let r: [String: Any] = ["jobs": [
        ["job_id": "000007", "filename": "cubes/cube.gcode", "status": "cancelled", "start_time": 1000.0,
         "end_time": 1400.0, "print_duration": 215.3, "filament_used": 426.0, "exists": true,
         "metadata": ["thumbnails": [["width": 144, "relative_path": ".thumbs/cube-144x144.png"],
                                     ["width": 32, "relative_path": ".thumbs/cube-32x32.png"]]]],
        ["job_id": "000006", "filename": "gone.gcode", "status": "completed", "start_time": 500.0, "exists": false],
    ]]
    let h = MoonrakerClient.history(from: r)
    #expect(h.count == 2)
    #expect(h[0].displayName == "cube")
    #expect(h[0].thumbnail == "cubes/.thumbs/cube-144x144.png")
    #expect(h[1].exists == false)
    #expect(h[1].end == nil)
    let t = MoonrakerClient.cumulativeTime("foo : 1\ncumulative_time : 3626837\nbar : 2")
    #expect(t == 3626837)
    #expect(formatLifetime(3626837 + 3140.67) == "1008h 19m")
}

@Test func toolpathLayersTypesAndPosition() {
    let g = """
    ; filament_colour = #FF0000;#00FF00
    G90
    M82
    ;TYPE:Custom
    G1 X0 Y0 Z0.2 E5 ; purge, ignored
    ;LAYER_CHANGE
    ;Z:0.2
    ;TYPE:Outer wall
    G1 X10 Y0 E6
    G1 X10 Y10 E7
    G0 X20 Y20
    ;TYPE:Sparse infill
    G1 X30 Y20 E8
    ;LAYER_CHANGE
    ;Z:0.4
    G1 Z0.4
    T1
    ;TYPE:Inner wall
    G2 X40 Y20 I5 J0 E9
    G1 X40 Y20.1 E9.01
    """
    let tp = Toolpath.parse(Data(g.utf8))
    #expect(tp.filamentColors == [0xFF0000, 0x00FF00])
    #expect(tp.layerCount == 2)
    #expect(tp.layerZ == [0.2, 0.4])
    #expect(tp.layerStart.first == 0)
    #expect(tp.layerStart.last == tp.segmentCount)
    let layer0 = tp.layerStart[1]
    #expect(layer0 == 3)
    #expect(tp.lineType(0) == .outerWall)
    #expect(tp.lineType(2) == .sparseInfill)
    #expect(tp.tool(layer0) == 1)
    #expect(tp.lineType(layer0) == .innerWall)
    #expect(tp.segmentCount > 4)   // the arc became several lines
    #expect(tp.maxZ == 0.4)
    #expect(tp.minX == 0 && tp.maxX == 40)
    // Before the first wall line nothing is printed; at the end of the file everything is.
    let firstWall = Data(g.utf8).range(of: Data("G1 X10 Y0 E6".utf8))!.lowerBound
    #expect(tp.segmentsDone(at: firstWall) == 0)
    #expect(tp.segmentsDone(at: g.utf8.count) == tp.segmentCount)
    #expect(tp.layer(ofSegment: 0) == 0)
    #expect(tp.layer(ofSegment: tp.segmentCount - 1) == 1)
}

@Test func toolpathCuraLayers() {
    let g = """
    ;LAYER_COUNT:2
    ;LAYER:0
    G0 Z0.3
    ;TYPE:WALL-OUTER
    G1 X10 Y0 E1
    ;TYPE:FILL
    G1 X10 Y10 E2
    ;LAYER:1
    G0 Z0.5
    ;TYPE:SKIN
    G1 X0 Y10 E3
    """
    let tp = Toolpath.parse(Data(g.utf8))
    #expect(tp.layerCount == 2)
    #expect(tp.layerZ == [0.3, 0.5])
    #expect(tp.lineType(0) == .outerWall)
    #expect(tp.lineType(1) == .sparseInfill)
    #expect(tp.lineType(2) == .solidInfill)
}

@Test func toolpathRoundTrip() {
    let g = "; filament_colour = #112233\n;LAYER_CHANGE\n;Z:0.2\n;TYPE:Outer wall\nG1 X0 Y0 Z0.2 F100\nG1 X10 Y0 E1\nG1 X10 Y10 E2\n"
    let tp = Toolpath.parse(Data(g.utf8))
    let back = Toolpath(serialized: tp.serialized())
    #expect(back != nil)
    #expect(back?.points == tp.points)
    #expect(back?.layerStart == tp.layerStart)
    #expect(back?.filamentColors == [0x112233])
    #expect(back?.lineTypesPresent == [.outerWall])
    #expect(Toolpath(serialized: Data([1, 2, 3])) == nil)
}

@Test func designGroupCutsHole() throws {
    let box = try #require(DesignShape.make(kind: "box", size: Vec3(20, 20, 10), x: 0, y: 0))
    #expect(abs(box.worldMin.z) < 0.001 && abs(box.worldMax.x - 10) < 0.001)
    var hole = try #require(DesignShape.make(kind: "cylinder", size: Vec3(6, 6, 30), x: 0, y: 0))
    hole.hole = true
    let g = try #require(DesignShape.group([box, hole]))
    #expect(g.kind == "group" && !g.hole && g.children?.count == 2)
    #expect(abs(g.worldMax.x - 10) < 0.01 && abs(g.worldMin.z) < 0.01)
    #expect(g.mesh.count > box.mesh.count)
    let back = g.ungrouped()
    #expect(abs(back[0].worldMax.x - 10) < 0.01 && back[1].hole)

    // Two solids (and two holes) with progress, as the Group button does: this crashed on the phone.
    let side = try #require(DesignShape.make(kind: "cylinder", size: Vec3(10, 10, 10), x: 12, y: 0))
    var hole2 = try #require(DesignShape.make(kind: "box", size: Vec3(4, 4, 30), x: 12, y: 0))
    hole2.hole = true
    let two = try #require(DesignShape.group([box, side, hole, hole2]) { _, _, _ in })
    #expect(two.children?.count == 4 && abs(two.worldMax.x - 17) < 0.01)

    let bolt = try #require(DesignParts.part("bolt", DesignParts.stock("bolt"), x: 0, y: 0))
    #expect(bolt.title == "M3 bolt" && bolt.mesh.count > 100)
    let rounded = try #require(box.withOptions(["edge": 1, "radius": 2, "which": 0]))
    #expect(rounded.mesh.count > box.mesh.count && abs(rounded.worldMax.x - 10) < 0.01)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pd-test.stl")
    try g.writeSTL(to: url)
    let tris = try ModelFile.read(url)
    #expect(tris.count == g.mesh.tris.count)
    try? FileManager.default.removeItem(at: url)
}

@Test func slicesCalibrationCube() throws {
    let ud = UserDefaults(suiteName: "PrintDeckSliceTest")!
    ud.removePersistentDomain(forName: "PrintDeckSliceTest")
    SliceSettings.defaultsStore = ud
    SliceProfiles.stockURL = Bundle.module.url(forResource: "StockProfiles", withExtension: "plist", subdirectory: "Fixtures")
    SliceProfiles.resetToDefaults()
    #expect(SliceProfiles.summary == "0.24mm Optimal · Elegoo PLA")
    #expect(SliceSettings.number("layerHeight") == 0.24)
    SliceSettings.set(.text("PETG"), for: "material")
    #expect(SliceSettings.number("nozzleTemp") == 240 && SliceProfiles.isEdited("filament"))
    #expect(FilamentSlots.flushVolume(from: "#000000", to: "#F4EE2A") == 386)

    let model = try #require(SliceModel.builtin("Calibration cube"))
    #expect(model.fits && abs(model.size.z - 20) < 0.001)
    let r = try Slicer.slice(model, settings: SliceSettings.current, printer: SlicePrinter(cosmos: true), cancel: SliceCancel()) { _ in }
    #expect(r.layers > 70 && r.seconds > 60 && r.filamentMM > 100)
    #expect(r.name.hasPrefix("ECC_0.6_Calibration cube_PETG_0.24_"))
    let text = try String(contentsOf: r.file, encoding: .utf8)
    #expect(text.contains("; total layer number: \(r.layers)") && text.contains("SET_GCODE_VARIABLE"))
    let tp = Toolpath.parse(try Data(contentsOf: r.file))
    #expect(tp.layerZ.count >= r.layers - 1)
    #expect(Slicer.thumbnail(model, size: 32, hex: "#FF0000")?.count == 32 * 32 * 4)
    ud.removePersistentDomain(forName: "PrintDeckSliceTest")
}

/// Every edge is used once each way: closed and consistently wound.
private func isClosed(_ t: [Float]) -> Bool {
    struct K: Hashable { let a: [Float], b: [Float] }
    var count: [K: Int] = [:]
    var i = 0
    while i + 8 < t.count {
        let v = [Array(t[i..<i + 3]), Array(t[i + 3..<i + 6]), Array(t[i + 6..<i + 9])]
        for k in 0..<3 { count[K(a: v[k], b: v[(k + 1) % 3]), default: 0] += 1 }
        i += 9
    }
    return count.allSatisfy { count[K(a: $0.key.b, b: $0.key.a)] == $0.value }
}

@Test func polygonsWithHolesAndGenerators() throws {
    // a 10 mm square with a 4 mm square hole, given in the "wrong" directions
    let outer: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(0, 10), SIMD2(10, 10), SIMD2(10, 0)]
    let hole: [SIMD2<Float>] = [SIMD2(3, 3), SIMD2(7, 3), SIMD2(7, 7), SIMD2(3, 7)]
    let tri = Polygon2D.triangulate([outer, hole])
    var area: Float = 0
    var i = 0
    while i + 2 < tri.count { area += Polygon2D.area([tri[i], tri[i + 1], tri[i + 2]]); i += 3 }
    #expect(abs(area - 84) < 0.01)
    #expect(isClosed(Polygon2D.extrude([outer, hole], height: 2)))
    for t in Generators.types {
        let p = DesignParts.stock(t)
        let m = try #require(Generators.make(t, p), "\(t)")
        #expect(m.count >= 9 * 12 && isClosed(m), "\(t)")
        #expect(DesignParts.part(t, p, x: 50, y: 50) != nil)
    }
}
