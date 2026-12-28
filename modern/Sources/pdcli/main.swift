import Foundation
import PrintDeckCore

// pdcli: a command-line check of PrintDeckCore against a printer (COSMOS / Moonraker or Elegoo SDCP), for Linux or macOS.
// Read-only, except `exercise`, which runs every command and only talks to the simulator on 127.0.0.1.
//   swift run pdcli 192.168.0.185          status once
//   swift run pdcli 192.168.0.185 watch    status every 2 s
//   swift run pdcli 192.168.0.185 files    newest files
//   swift run pdcli 192.168.0.185 follow [s]  match the live nozzle to the running job's toolpath, and how well it fits
//   swift run pdcli discover [udp-port]    printers on the network (SDCP discovery port, default 3000)
//   swift run pdcli toolpath <file.gcode>  parse a local G-code file and time it
//   swift run pdcli library <dir>          every Design library item as an STL (to check pictures and names)
//   swift run pdcli model <file>             what an STL, OBJ or 3MF file comes in as: triangles and size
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
if args.first == "model", let path = args.dropFirst().first {
    // What an STL, OBJ or 3MF file comes in as.
    let t0 = Date()
    do {
        let t = try ModelFile.read(URL(fileURLWithPath: path))
        let seconds = Date().timeIntervalSince(t0)
        let size = (0..<3).map { a in
            let v = stride(from: a, to: t.count, by: 3).lazy.map { t[$0] }
            return String(format: "%.2f", (v.max() ?? 0) - (v.min() ?? 0))
        }
        print("\(t.count / 9) triangles, \(size.joined(separator: " × ")) mm, in \(String(format: "%.2f", seconds)) s")
    } catch { print(error.localizedDescription); exit(1) }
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
    print("usage: pdcli <printer-address> [status|watch|follow|files|meta|history|camera|exercise]")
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
    case "follow":
        // As Follow in 3D does it. Each sample is also guessed from the ones 0.25 s before and after it, to see how
        // close the motion drawn between samples is to the real one.
        let job = try await client.snapshot(objects).filename
        guard !job.isEmpty, let feed = client.motion() else { print("no running job, or no live position"); exit(1) }
        let tp = Toolpath.parse(try Data(contentsOf: client.fileURL(job)))
        print("\(job): \(tp.segmentCount) segments, lines \(tp.lineSpacing()) mm apart")
        let seconds = args.dropFirst(2).first.flatMap { Double($0) } ?? 20
        var live = NozzleTracker(tp), all: [MotionSample] = [], offsets: [Float] = [], hops = 0, last: PathPoint?
        for try await s in feed {
            all.append(s)
            live.add(s)
            let st = live.state(at: s.time)
            if let o = live.lastOffset { offsets.append(o) }
            if let p = st?.progress, live.lastOffset != nil {
                if !p.isPrinting { hops += 1 }
                if let l = last, p < l { print("went back: \(l) -> \(p)") }
                last = p
            }
            print(String(format: "%.3f  X%7.2f Y%7.2f  %5.1f mm/s  ", s.time - all[0].time, s.x, s.y, s.velocity)
                  + (live.lastOffset.map { String(format: "off %.3f  segment %d%@", $0, st?.progress.segmentsDone ?? -1, st?.progress.isPrinting == true ? "" : " (hop)") } ?? "off the path"))
            if s.time - all[0].time > seconds { break }
        }
        var errors: [Float] = []
        for skip in 0..<2 {   // every other sample, checked against the ones left out
            var t = NozzleTracker(tp)
            for i in stride(from: skip, to: all.count, by: 2) {
                t.add(all[i])
                if i >= 2 + skip, all[i].time - all[i - 2].time < 0.7, let g = t.state(at: all[i - 1].time) {
                    errors.append(((g.x - all[i - 1].x) * (g.x - all[i - 1].x) + (g.y - all[i - 1].y) * (g.y - all[i - 1].y)).squareRoot())
                }
            }
        }
        func pct(_ a: [Float], _ p: Double) -> Float { a.isEmpty ? .nan : a.sorted()[min(a.count - 1, Int(Double(a.count) * p))] }
        let gaps = zip(all.dropFirst(), all).map { Float($0.time - $1.time) }
        // Predicting: from each sample to the ones after it, and the whole thing as the app runs it, 60 times a second
        // with only the messages that had arrived by then.
        func gap(_ g: NozzleTracker.State, _ s: MotionSample) -> Float { ((g.x - s.x) * (g.x - s.x) + (g.y - s.y) * (g.y - s.y)).squareRoot() }
        for ahead in [1, 2, 4] {
            var t = NozzleTracker(tp), off: [Float] = []
            for (i, s) in all.enumerated() {
                t.add(s)
                if i >= 2, i + ahead < all.count, all[i + ahead].time - s.time < 0.3 * Double(ahead), let g = t.state(at: all[i + ahead].time) { off.append(gap(g, all[i + ahead])) }
            }
            print(String(format: "predicted %.2f s ahead: off by median %.2f, 90%% %.2f, 95%% %.2f, worst %.2f mm", 0.25 * Double(ahead), pct(off, 0.5), pct(off, 0.9), pct(off, 0.95), pct(off, 1)))
        }
        var truth = NozzleTracker(tp), f = NozzleFollower(tp), next = 0, seen = 0, shownOff: [Float] = []
        let clock = all.map { $0.received - $0.time }.min() ?? 0
        var now = all[0].time
        while now < all[all.count - 1].time {
            while next < all.count, all[next].received - clock <= now { f.tracker.add(all[next]); next += 1 }
            while seen < all.count, all[seen].time < now + 0.3 { truth.add(all[seen]); seen += 1 }
            if let g = f.step(to: now), now > all[0].time + 2, let r = truth.state(at: now) { shownOff.append(((g.x - r.x) * (g.x - r.x) + (g.y - r.y) * (g.y - r.y)).squareRoot()) }
            now += 1.0 / 60
        }
        print(String(format: "drawn on time (messages up to %.2f s late): off by median %.2f, 90%% %.2f, 95%% %.2f, worst %.2f mm", (all.map { $0.received - $0.time }.max() ?? 0) - clock,
                     pct(shownOff, 0.5), pct(shownOff, 0.9), pct(shownOff, 0.95), pct(shownOff, 1)))
        print(String(format: "%d samples, %.0f%% on the path (%d in hops); off by median %.3f, 95%% %.3f mm", all.count,
                     100 * Double(offsets.count) / Double(max(1, all.count)), hops, pct(offsets, 0.5), pct(offsets, 0.95)))
        print(String(format: "sample gap median %.3f, longest %.3f s; motion between samples off by median %.2f, 95%% %.2f, worst %.2f mm",
                     pct(gaps, 0.5), pct(gaps, 1), pct(errors, 0.5), pct(errors, 0.95), pct(errors, 1)))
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
