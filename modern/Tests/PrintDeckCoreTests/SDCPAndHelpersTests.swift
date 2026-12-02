import Foundation
import Testing
@testable import PrintDeckCore

// Elegoo firmware (SDCP), discovery, pasted meshes, G-code pictures and slice-plate copies.

@Test func sdcpStatusWhilePrinting() throws {
    let st: [String: Any] = [
        "PrintInfo": ["Status": 13, "Filename": "/local/cube.gcode", "CurrentLayer": 30, "TotalLayer": 120,
                      "Progress": 25, "CurrentTicks": 600, "PrintSpeedPct": 130],
        "CurrentStatus": [1], "TempOfNozzle": 219.6, "TempTargetNozzle": 220, "TempOfHotbed": 59.8, "TempTargetHotbed": 60,
        "TempOfBox": 28, "CurrentFanSpeed": ["ModelFan": 100, "AuxiliaryFan": 60, "BoxFan": 0],
        "LightStatus": ["SecondLight": 1], "CurrenCoord": "110.00,64.00,21.12", "ZOffset": 0.05, "AmsConnectStatus": 1]
    let canvas: [String: Any] = [
        "active_canvas_id": 0, "active_tray_id": 1, "auto_refill": 1,
        "canvas_list": [["canvas_id": 0, "connected": 1, "tray_list": [
            ["tray_id": 0, "status": 1, "filament_type": "PLA", "filament_color": "#FF0000", "brand": "ELEGOO",
             "min_nozzle_temp": 190, "max_nozzle_temp": 230],
            ["tray_id": 1, "status": 1, "filament_type": "PETG", "filament_color": "#000000", "brand": "SUNLU"],
            ["tray_id": 2, "status": 0], ["tray_id": 3, "status": 0]]]]]
    let p = SDCPClient.snapshot(status: st, canvas: canvas, lastTask: nil)
    #expect(p.state == .printing)
    #expect(p.filename == "/local/cube.gcode")
    #expect(p.currentLayer == 30 && p.totalLayer == 120)
    #expect(abs(p.progress - 0.25) < 1e-9)
    #expect(p.nozzle?.target == 220 && p.bed?.target == 60)
    #expect(p.partFan == 1 && p.auxFan == 0.6)
    #expect(abs(p.speedFactor - 1.3) < 1e-9)
    #expect(p.lightOn == true)
    #expect(p.position == [110, 64, 21.12])
    #expect(p.lanes.count == 4)
    #expect(p.lanes[0].minNozzle == 190 && p.lanes[0].maxNozzle == 230)
    #expect(p.currentLane == "CANVAS_2")
    #expect(p.autoRefill == true)
}

@Test func sdcpStoppedByAnErrorIsAFailure() {
    let st: [String: Any] = ["PrintInfo": ["Status": 8, "Filename": "/local/a.gcode", "TaskId": "t1"]]
    let p = SDCPClient.snapshot(status: st, canvas: nil, lastTask: ["TaskId": "t1", "ErrorStatusReason": 2])
    #expect(p.state == .error)
    #expect(!p.message.isEmpty)
    let q = SDCPClient.snapshot(status: st, canvas: nil, lastTask: ["TaskId": "t1", "ErrorStatusReason": 0])
    #expect(q.state == .cancelled)
}

@Test func sdcpFilesHistoryAndDetails() {
    let (files, layers) = SDCPClient.files(from: ["FileList": [
        ["name": "/local/old.gcode", "type": 1, "CreateTime": 100, "FileSize": 10, "TotalLayers": 5],
        ["name": "/local/new.gcode", "type": 1, "CreateTime": 200, "FileSize": 20],
        ["name": "/local/folder", "type": 0]]])
    #expect(files.map(\.path) == ["/local/new.gcode", "/local/old.gcode"])
    #expect(layers["/local/old.gcode"] == 5)

    let jobs = SDCPClient.history(from: ["HistoryDetailList": [
        ["TaskId": "a", "TaskName": "new.gcode", "BeginTime": 1000, "EndTime": 1600, "TaskStatus": 1, "ErrorStatusReason": 0],
        ["TaskId": "b", "TaskName": "gone.gcode", "BeginTime": 500, "EndTime": 600, "TaskStatus": 3]]],
                                  files: Set(files.map(\.path)))
    #expect(jobs.map(\.status) == ["completed", "cancelled"])
    #expect(jobs[0].printDuration == 600)
    #expect(jobs[0].exists && !jobs[1].exists)

    let m = SDCPClient.metadata(from: ["EstTime": 3311, "EstWeight": 12.5, "Thumbnail": "http://p/t.png",
                                       "ColorMapping": [["Color": "#00FF00", "Type": "PLA"]]])
    #expect(m.estimatedTime == 3311 && m.filamentWeight == 12.5)
    #expect(m.thumbnails == ["http://p/t.png"])
    #expect(m.filaments.first?.color == "#00FF00")
}

@Test func sdcpMotorDrivers() {
    #expect(SDCPClient.motorFaults(["DevicesStatus": ["XMotorStatus": 1, "YMotorStatus": 1, "ZMotorStatus": 1]]) == [])
    #expect(SDCPClient.motorFaults(["DevicesStatus": ["XMotorStatus": 1, "YMotorStatus": 0, "ZMotorStatus": 1]]) == ["Y"])
    #expect(SDCPClient.motorFaults(["Name": "x"]) == nil)
}

@Test func md5MatchesKnownDigests() {
    #expect(MD5.hex(Data()) == "d41d8cd98f00b204e9800998ecf8427e")
    #expect(MD5.hex(Data("The quick brown fox jumps over the lazy dog".utf8)) == "9e107d9d372bb6826bd81d3542a419d6")
    #expect(MD5.hex(Data(repeating: 0x61, count: 1000)) == "cabe45dcc9ae5b66ba86600cca6b8ba8")
}

@Test func discoveryReply() throws {
    let reply = #"{"Id":"x","Data":{"Name":"Centauri Carbon","MachineName":"Centauri Carbon","MainboardIP":"192.168.0.185","MainboardID":"abc","FirmwareVersion":"V1.1.29"}}"#
    let p = try #require(PrinterDiscovery.parseDiscovery(Data(reply.utf8), from: "192.168.0.185"))
    #expect(p.address == "192.168.0.185" && p.kind == .sdcp && p.detail == "V1.1.29")
    let sim = #"{"Data":{"Name":"Sim","MainboardID":"s","Port":13030}}"#
    #expect(PrinterDiscovery.parseDiscovery(Data(sim.utf8), from: "10.0.0.2")?.address == "10.0.0.2:13030")
    #expect(PrinterDiscovery.parseDiscovery(Data("M99999".utf8), from: "10.0.0.2") == nil)
    #expect(PrinterDiscovery.neighbours(of: "192.168.0.23").count == 253)
}

@Test func pastedMeshes() throws {
    let cfg = """
    #*# [bed_mesh default]
    #*# version = 1
    #*# points =
    #*# \t0.1, 0.2, 0.3
    #*# \t0.0, 0.1, 0.2
    #*# x_count = 3
    #*# y_count = 2
    #*# min_x = 20.0
    #*# max_x = 236.0
    #*# min_y = 20.0
    #*# max_y = 236.0
    """
    let m = try #require(BedMeshText.parse(cfg))
    #expect(m.probed.count == 2 && m.probed[0].count == 3)
    #expect(abs(m.highest - 0.3) < 1e-9 && abs(m.lowest) < 1e-9)
    // Kept as meshbridge JSON and read back unchanged.
    let back = try #require(BedMeshText.parse(BedMeshText.json(m)))
    #expect(back.probed == m.probed && back.maxX == m.maxX)
    #expect(BedMeshText.parse("hello") == nil)
    #expect(BedMeshText.demo.probed.count == 9)
}

@Test func gcodeHeaderPicture() throws {
    // A 1×1 PNG, base64, split over comment lines as slicers write it.
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    let lines = stride(from: 0, to: png.count, by: 40).map { i -> String in
        let a = png.index(png.startIndex, offsetBy: i), b = png.index(a, offsetBy: min(40, png.count - i))
        return "; " + png[a..<b]
    }
    let head = "; generated by ElegooSlicer\n; thumbnail begin 1x1 \(png.count)\n" + lines.joined(separator: "\n")
        + "\n; thumbnail end\nG28\n"
    let d = try #require(GcodeThumbnail.extract(Data(head.utf8)))
    #expect(d == Data(base64Encoded: png))
    // Cut off before the end marker: nothing.
    #expect(GcodeThumbnail.extract(Data(head.prefix(80).utf8)) == nil)
}

@Test func copiesOnThePlate() throws {
    var m = try #require(SliceModel.builtin("Calibration cube"))
    m.copies = 5
    m.gap = 6
    let offs = m.copyOffsets(m.size)
    #expect(offs.count == 5)
    let g = m.groupSize(m.size)
    #expect(abs(g.x - (3 * 20 + 2 * 6)) < 0.01 && abs(g.y - (2 * 20 + 6)) < 0.01)
    #expect(m.plateTriangles().count == 5 * m.placedTriangles().count)
    #expect(m.fits)
    m.copies = 200
    #expect(m.copies == SliceModel.maxCopies)
    #expect(m.fits)                     // 8 × 8 cubes, 6 mm apart: 202 mm
    #expect(m.maxCopiesThatFit == 64)
    m.gap = 30
    #expect(!m.fits)                    // 370 mm
    #expect(m.maxCopiesThatFit == 25)   // 5 × 5: 220 mm
    var r = m
    r.restore(m.placement)
    #expect(r.copies == m.copies && r.gap == m.gap)
}

@Test func importsSlicerPresetsOnce() throws {
    let ud = try #require(UserDefaults(suiteName: "PrintDeckImportTest"))
    ud.removePersistentDomain(forName: "PrintDeckImportTest")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pd-imported-\(UUID().uuidString).plist")
    let presets: [[String: Any]] = [
        ["name": "Fast PLA", "editor": "filament", "from": "ElegooSlicer", "printers": ["Elegoo Centauri Carbon 0.4 nozzle"],
         "printer": "Elegoo Centauri Carbon 0.4 nozzle", "settings": ["nozzleTemp": 225.0]],
        ["name": "Ironing", "editor": "process", "from": "OrcaSlicer", "printers": ["Elegoo Centauri Carbon 0.4 nozzle"],
         "printer": "Elegoo Centauri Carbon 0.4 nozzle", "settings": ["ironing": 1.0]]]
    try PropertyListSerialization.data(fromPropertyList: ["presets": presets], format: .xml, options: 0).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(SliceProfiles.importPresets(from: url, into: ud) == 2)
    #expect((ud.array(forKey: "PDSlicePresets") ?? []).count == 2)
    // Not again, and one the user deleted stays deleted.
    #expect(SliceProfiles.importPresets(from: url, into: ud) == 0)
    ud.set([], forKey: "PDSlicePresets")
    #expect(SliceProfiles.importPresets(from: url, into: ud) == 0)
}
