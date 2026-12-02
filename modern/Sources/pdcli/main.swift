import Foundation
import PrintDeckCore

// pdcli: a command-line check of PrintDeckCore against a printer (COSMOS / Moonraker or Elegoo SDCP), for Linux or macOS.
// Read-only, except `exercise`, which runs every command and only talks to the simulator on 127.0.0.1.
//   swift run pdcli 192.168.0.185          status once
//   swift run pdcli 192.168.0.185 watch    status every 2 s
//   swift run pdcli 192.168.0.185 files    newest files
//   swift run pdcli discover [udp-port]    printers on the network (SDCP discovery port, default 3000)
//   swift run pdcli toolpath <file.gcode>  parse a local G-code file and time it
//   swift run pdcli library <dir>          every Design library item as an STL (to check pictures and names)
//   swift run pdcli supports <model> <out.stl>  a model (file or built-in name) with smart supports

let args = CommandLine.arguments.dropFirst()
if args.first == "toolpath", let path = args.dropFirst().first {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
    let t0 = Date()
    let tp = Toolpath.parse(data)
    print(String(format: "%.1f MB -> %d layers, %d segments (min %.2f mm), top %.2f mm, %d colours, in %.2f s",
                 Double(data.count) / 1e6, tp.layerCount, tp.segmentCount, tp.minLength, tp.maxZ,
                 tp.filamentColors.count, Date().timeIntervalSince(t0)))
    exit(0)
}
if args.first == "supports", let src = args.dropFirst().first, let dst = args.dropFirst(2).first {
    // A model (file or built-in name) with smart supports, as one STL, to look at.
    let m = try SliceModel.builtin(src) ?? SliceModel.load(URL(fileURLWithPath: src))
    let t = m.placedTriangles()
    let s = SmartSupports.build(t, angle: 50, gap: 0.44)
    try ModelFile.writeSTL(t + s.tris, to: URL(fileURLWithPath: dst))
    print("\(s.tips) tips, \(s.trunks) trunks, \(s.tris.count / 9) support triangles")
    exit(0)
}
if args.first == "library", let dir = args.dropFirst().first {
    // Every Design library item at its default size, as STL files (to check the library's pictures and names).
    let out = URL(fileURLWithPath: dir)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var items: [(String, DesignShape?)] = DesignShape.kinds.map { k in
        var size = Vec3(20, 20, 20)
        if k == "dome" { size.z = 10 } else if k == "torus" { size = Vec3(30, 30, 8) }
        return ("shape." + k, DesignShape.make(kind: k, size: size, x: 0, y: 0))
    }
    for t in DesignParts.types + Generators.types { items.append(("part." + t, DesignParts.part(t, DesignParts.defaults(t), x: 0, y: 0))) }
    for (name, s) in items {
        guard let s else { print("\(name): failed"); continue }
        try ModelFile.writeSTL(s.worldTriangles(), to: out.appendingPathComponent(name + ".stl"))
        print("\(name): \(s.title) — \(s.worldTriangles().count / 9) triangles")
    }
    exit(0)
}
if args.first == "discover" {
    // Printers on this computer's network (SDCP discovery on the given UDP port, default 3000, and Moonraker).
    let port = args.dropFirst().first.flatMap { UInt16($0) } ?? 3000
    print("this computer: \(PrinterDiscovery.localIPv4() ?? "?")")
    let t0 = Date()
    for f in await PrinterDiscovery.scan(seconds: 3, sdcpPort: port) {
        print("\(f.address)  \(f.kind.label)  \(f.name)  \(f.detail)")
    }
    print(String(format: "(%.1f s)", Date().timeIntervalSince(t0)))
    exit(0)
}
guard let address = args.first else {
    print("usage: pdcli <printer-address> [status|watch|files|meta|history|camera|exercise]")
    exit(2)
}
let mode = args.dropFirst().first ?? "status"

func describe(_ s: PrinterSnapshot) -> String {
    var parts = [s.state.label]
    if !s.message.isEmpty { parts.append("(\(s.message))") }
    if let n = s.nozzle { parts.append(String(format: "nozzle %.1f/%.0f", n.temperature, n.target)) }
    if let b = s.bed { parts.append(String(format: "bed %.1f/%.0f", b.temperature, b.target)) }
    if let c = s.chamber { parts.append(String(format: "chamber %.1f", c)) }
    if s.state.isActive {
        parts.append("\(s.filename) \(Int(s.progress * 100))%")
        if let l = s.currentLayer, let t = s.totalLayer { parts.append("layer \(l)/\(t)") }
        parts.append("elapsed " + formatDuration(s.printDuration))
    }
    let fans = [("part", s.partFan), ("aux", s.auxFan), ("case", s.caseFan)].compactMap { name, v in
        v.map { "\(name) \(Int($0 * 100))%" }
    }
    if !fans.isEmpty { parts.append("fans " + fans.joined(separator: " ")) }
    if let l = s.lightOn { parts.append("light " + (l ? "on" : "off")) }
    parts.append("speed \(Int(s.speedFactor * 100))%")
    return parts.joined(separator: "  ")
}

do {
    let client = try await PrinterConnector.connect(address)
    print("\(client.kind.label) at \(client.host)")
    let objects = try await client.objects()
    print("objects: chamber=\(objects.chamberSensor ?? "-") aux=\(objects.auxFan ?? "-") case=\(objects.caseFan ?? "-") light=\(objects.caseLed ?? "-") mesh=\(objects.hasBedMesh)")
    switch mode {
    case "files":
        for f in try await client.files().prefix(10) {
            print(String(format: "%@  %7.1f KB  %@", f.modified.description, Double(f.size) / 1024, f.displayName))
        }
    case "meta":
        for f in try await client.files().prefix(3) {
            let m = try await client.metadata(for: f.path)
            print("\(f.displayName): time \(m.estimatedTime ?? -1) s, \(m.filamentWeight ?? -1) g, \(m.layerCount ?? -1) layers, thumbs \(m.thumbnails), \(m.filaments.count) colours")
            print("  file URL \(client.fileURL(f.path))")
        }
    case "history":
        for j in try await client.history(limit: 10) {
            print("\(j.start)  \(j.status)  \(formatDuration(j.printDuration))  \(j.displayName)  exists=\(j.exists) thumb=\(j.thumbnail ?? "-")")
        }
        let t = try await client.historyTotals()
        print("totals: \(t.jobs) jobs, \(formatDuration(t.printTime))")
    case "camera":
        let cam = try await client.webcam()
        print("stream \(cam.stream?.absoluteString ?? "-")  snapshot \(cam.snapshot?.absoluteString ?? "-")")
    case "exercise":
        // Every command, against the simulator only (it would move a real printer).
        guard client.host == "127.0.0.1" || client.host == "localhost" else { print("exercise is for the simulator only"); exit(2) }
        try await client.setNozzleTarget(200); try await client.setBedTarget(60)
        try await client.setPartFan(0.5); try await client.setGenericFan(objects.auxFan ?? "", 0.3)
        try await client.setLight(objects, on: false); try await client.setSpeedPercent(130)
        try await client.home(""); try await client.jog("X", 10); try await client.jog("Y", -1)
        print(describe(try await client.snapshot(objects)))
        let s1 = try await client.snapshot(objects)
        print("position \(s1.position)  lanes \(s1.lanes.map { "\($0.number):\($0.material) \($0.color) \($0.minNozzle ?? 0)-\($0.maxNozzle ?? 0)\($0.inToolhead ? " feeding" : "")" })")
        let gcode = Data(String(repeating: ";PrintDeck upload test\nG1 X10 Y10\n", count: 70000).utf8)
        try await client.upload(gcode, name: "pdcli-test.gcode", startPrint: false, options: PrintOptions(),
                                progress: { print(String(format: "upload %.0f%%", $0 * 100)) })
        let f = try await client.files()
        print("files now: \(f.map(\.displayName))")
        try await client.startPrint(f[0].path, options: PrintOptions(plate: 1, timelapse: true, level: true))
        print(describe(try await client.snapshot(objects)))
        try await client.pause(); print(describe(try await client.snapshot(objects)))
        try await client.resume(); print(describe(try await client.snapshot(objects)))
        try await client.cancel()
        for _ in 0..<3 { try await Task.sleep(nanoseconds: 2_500_000_000); print(describe(try await client.snapshot(objects))) }
        do { try await client.motorsOff() } catch { print("motors off: \(error.localizedDescription)") }
    case "watch":
        while true {
            print(describe(try await client.snapshot(objects)))
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
    default:
        print(describe(try await client.snapshot(objects)))
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
