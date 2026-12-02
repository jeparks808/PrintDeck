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

@Test func claudeAnswersBecomeShapesAndAdvice() throws {
    // The Messages API's reply: the JSON is the text block.
    let model = ##"{"name":"Mug","shapes":[{"kind":"cylinder","x":128,"y":128,"z":0,"width":60,"depth":60,"height":80,"rotation":0,"hole":false,"color":"#E0A030","group":1},{"kind":"cylinder","x":128,"y":128,"z":3,"width":54,"depth":54,"height":80,"rotation":0,"hole":true,"color":"#888888","group":1},{"kind":"torus","x":163,"y":128,"z":20,"width":30,"depth":10,"height":40,"rotation":90,"hole":false,"color":"bad","group":0},{"kind":"blob","x":0,"y":0,"z":0,"width":1,"depth":1,"height":1,"rotation":0,"hole":false,"color":"#000000","group":0}]}"##
    let reply: [String: Any] = ["stop_reason": "end_turn", "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": model]]]
    let text = try ClaudeAPI.answer(try JSONSerialization.data(withJSONObject: reply), status: 200)
    let d = try DesignAI.parse(text)
    #expect(d.name == "Mug" && d.shapes.count == 3 && d.shapes[2].color == 0x3B8FE0)
    let shapes = DesignAI.shapes(d, centre: (50, 60))
    #expect(shapes.count == 2)   // the mug (cut by its hole) and the handle
    let cup = try #require(shapes.first { $0.kind == "group" })
    #expect(abs((cup.worldMin.x + cup.worldMax.x) / 2 - 50) < 20 && abs(cup.worldMin.z) < 0.01 && abs(cup.worldMax.z - 80) < 0.01)
    #expect(throws: DesignError.self) { try ClaudeAPI.answer(Data(#"{"stop_reason":"refusal","content":[]}"#.utf8), status: 200) }
    #expect(throws: DesignError.self) { try ClaudeAPI.answer(Data(#"{"error":{"message":"bad key"}}"#.utf8), status: 401) }
    let body = try #require(JSONSerialization.jsonObject(with: DesignAI.requestBody(prompt: "a bigger handle", previous: d, previousPrompt: "a mug")) as? [String: Any])
    #expect((body["messages"] as? [[String: Any]])?.count == 3 && body["model"] as? String == "claude-opus-5-5" && body["temperature"] == nil)

    // Slice advice: unknown keys, no-op values and out-of-range values are dealt with.
    var s = SliceSettings.defaults
    s["support"] = .number(0)
    let advice = #"{"summary":"ok","risks":["stringing"],"suggestions":[{"key":"brimLines","value":99,"reason":"grip"},{"key":"walls","value":2,"reason":"same"},{"key":"nozzleSize","value":1,"reason":"x"},{"key":"adhesion","value":1.8,"reason":"brim"}]}"#
    let a = try SliceAdvisor.parse(advice, current: s)
    #expect(a.suggestions.map(\.key) == ["brimLines", "adhesion"])
    #expect(a.suggestions[0].value == 30 && a.suggestions[1].value == 2 && a.suggestions[1].title == "Type: Brim")
    #expect(SliceAdvisor.settingsText(s).contains("- adhesion (Type; 0 = None, 1 = Skirt, 2 = Brim, 3 = Raft): 1"))
}

@Test func speedsFollowLayerHeightAndChecksRun() throws {
    var s = SliceSettings.defaults
    s["layerHeight"] = .number(0.4); s["lineWidth"] = .number(0.62); s["maxFlow"] = .number(21)
    var e = SpeedPlan.effective(s)
    #expect(e["infillSpeed"] == 85 && e["outerWallSpeed"] == 80)   // 21 / (0.4 × 0.62) ≈ 85 mm/s
    s["layerHeight"] = .number(0.12); s["flowRaise"] = .number(1)
    e = SpeedPlan.effective(s)
    #expect(e["infillSpeed"] == 282 && e["outerWallSpeed"] == 80 && e["skinSpeed"] == 100)

    // An overhanging slab: the report sees it, the rules suggest support, smart supports hold it up.
    let m = try #require(SliceModel.builtin("Support test"))
    let r = SliceCheck.report(m, supportAngle: 50)
    #expect(abs(r.volume - (10 * 10 * 20 + 50 * 10 * 5)) < 1 && r.baseArea > 99 && r.overhangArea > 390)
    let rules = SliceAdvisor.rules(r, SliceSettings.defaults)
    #expect(rules.contains { $0.key == "smartSupports" })
    let sup = SmartSupports.build(m.placedTriangles(), angle: 50, gap: 0.4)
    #expect(sup.tips >= 15 && sup.tris.count > 9 * 100)
    var hi: Float = 0
    for i in stride(from: 2, to: sup.tris.count, by: 3) { hi = max(hi, sup.tris[i]) }
    #expect(hi <= 20 - 0.39)   // stops a gap below the slab

    // Slice it with smart supports, then the beta checks.
    var st = SliceSettings.defaults
    st["smartSupports"] = .number(1)
    let res = try Slicer.slice(m, settings: st, printer: SlicePrinter(cosmos: true), cancel: SliceCancel()) { _ in }
    let tp = Toolpath.parse(try Data(contentsOf: res.file))
    let pc = PrintCheck.run(tp, report: r, settings: st, grams: res.grams, seconds: res.seconds)
    #expect(pc.score > 50 && pc.floatingArea < 200)
    st["smartSupports"] = .number(0)
    let bare = try Slicer.slice(m, settings: st, printer: SlicePrinter(cosmos: true), cancel: SliceCancel()) { _ in }
    let tp2 = Toolpath.parse(try Data(contentsOf: bare.file))
    let pc2 = PrintCheck.run(tp2, report: r, settings: st, grams: bare.grams, seconds: bare.seconds)
    #expect(pc2.floatingArea > pc.floatingArea && pc2.findings.contains { $0.title == "Printing in the air" })

    let cube = try Slicer.slice(try #require(SliceModel.builtin("Calibration cube")), settings: SliceSettings.defaults,
                                printer: SlicePrinter(cosmos: true), cancel: SliceCancel()) { _ in }
    let ctp = Toolpath.parse(try Data(contentsOf: cube.file))
    let push = StrengthTest.run(ctp, lineWidth: 0.62, material: "PLA", load: .push, newtons: 50)
    let pull = StrengthTest.run(ctp, lineWidth: 0.62, material: "PLA", load: .pull, newtons: 50)
    #expect(push.safety > 1 && push.layers[push.weakest].z < 5)   // bending is worst at the bottom
    #expect(pull.safety > push.safety && pull.breakingForce > 500)
}

@Test func placementOnThePlate() throws {
    // The "T": auto-orient finds a side where nothing overhangs.
    let t = try #require(SliceModel.builtin("Support test"))
    #expect(SliceCheck.report(t, supportAngle: 50).overhangArea > 300)
    let o = t.autoOriented()
    let r = SliceCheck.report(o, supportAngle: 50)
    #expect(r.overhangArea < 1 && r.baseArea >= 449 && o.size.z <= 25.01)   // on its side: no overhang, low

    // Lay on face: the cube's +X face (normal in the file's frame) goes down; the turn about Z is kept.
    var c = try #require(SliceModel.builtin("Cylinder"))
    c.rotZ = 30
    c.layFlat(localNormal: SIMD3(1, 0, 0))
    #expect(abs(c.size.z - 20) < 0.2 && abs(c.rotZ - 30) < 0.001)   // the Ø20 side is now the height
    c.rotate(axis: 0, degrees: 90)
    c.rotate(axis: 0, degrees: -90)
    #expect(abs(c.size.z - 20) < 0.2)

    // Position, per-axis size, the edge of the plate, and what CuraEngine is told.
    var cube = try #require(SliceModel.builtin("Calibration cube"))
    cube.stretch = SIMD3(2, 1, 0.5)
    #expect(abs(cube.size.x - 40) < 0.01 && abs(cube.size.z - 10) < 0.01)
    cube.x = 10
    #expect(!cube.fits)
    cube.keepOnPlate()
    #expect(cube.fits && abs(cube.x - 20) < 0.01)
    let cfg = Slicer.configText(SliceSettings.defaults, model: cube, printer: SlicePrinter(cosmos: true), activeSlot: 0)
    #expect(cfg.contains("posx = 20000") && cfg.contains("posy = 128000"))
    var back = try #require(SliceModel.builtin("Calibration cube"))
    back.restore(cube.placement)
    #expect(back.signature == cube.signature)
    back.resetPlacement()
    #expect(back.isAsLoaded)
}
