import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Talks to an Elegoo Centauri Carbon on its own firmware (stock or OpenCentauri): SDCP V3 JSON over
/// ws://host:3030/websocket, the camera's MJPEG on port 3031 and the printer's files on port 80. The same commands
/// the printer's own web page and the iPad app (legacy/Sources/Printer/PDPrinter.m) use; see legacy/README.md,
/// "SDCP commands used". The printer doesn't push status while idle, so each `snapshot` asks for it (Cmd 0).
///
/// Ports: the real printer uses 3030 (websocket), 3031 (video) and 80 (files). Any other websocket port is taken to
/// be PrintDeck's simulator (sim/printdeck_sim.py), which serves video on port + 1 and files on port + 2.
public actor SDCPClient: PrinterClient {
    public nonisolated let host: String
    public nonisolated let port: Int
    public nonisolated var kind: PrinterKind { .sdcp }
    private var meshHelper: String?
    nonisolated let session: URLSession

    private var ws: WebSocketLink?
    private var mainboardID = ""
    private var status: [String: Any]?
    private var attributes: [String: Any]?
    private var canvas: [String: Any]?
    /// History entries by task id, and the newest one we know of (for a stopped job's reason).
    private var tasks: [String: [String: Any]] = [:]
    private var lastTask: [String: Any]?
    private var fileLayers: [String: Int] = [:]
    private var knownFiles: Set<String> = []
    private var polls = 0
    private var lastPrintStatus = -1

    /// A reply's JSON, handed from the receive loop to the waiting request (it isn't changed after that).
    struct Reply: @unchecked Sendable { let d: [String: Any] }

    private struct Waiter {
        let id: UUID
        let cmd: Int
        let rid: String
        let cont: CheckedContinuation<Reply, Error>
    }
    private var waiters: [Waiter] = []
    private var statusWaiters: [(id: UUID, cont: CheckedContinuation<Reply, Error>)] = []

    public init(host: String, port: Int = 3030, meshHelper: String? = nil, session: URLSession = .shared) {
        self.host = host
        self.port = port
        self.meshHelper = meshHelper?.isEmpty == true ? nil : meshHelper
        self.session = session
    }

    nonisolated var httpOrigin: String { port == 3030 ? "http://\(host)" : "http://\(host):\(port + 2)" }
    nonisolated var videoURL: URL { URL(string: "http://\(host):\(port == 3030 ? 3031 : port + 1)/video")! }

    // MARK: Connection

    /// Opens the websocket and checks a printer answers (it asks for the attributes).
    public func open() async throws {
        guard ws == nil else { return }
        let h = host, p = port, s = session
        let t = try await Task.detached { try makeWebSocket(host: h, port: p, path: "/websocket", session: s) }.value
        ws = t
        Task { await self.receiveLoop(t) }
        do {
            _ = try await request(1, timeout: 4)
            // The attributes (name, firmware) come in a message of their own just after the reply.
            for _ in 0..<10 where attributes == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        } catch {
            drop(PrinterError.nothingAnswered(host))
            throw PrinterError.nothingAnswered(host)
        }
    }

    /// Where the bed mesh comes from (the meshbridge helper's URL), or nil.
    public func setMeshHelper(_ url: String?) { meshHelper = url?.isEmpty == true ? nil : url }

    public func close() { drop(PrinterError.badReply("closed")) }

    private func receiveLoop(_ t: WebSocketLink) async {
        while true {
            do {
                let m = try await t.receive()
                guard ws === t else { return }
                handle(Data(m.utf8))
            } catch {
                if ws === t { drop(error) }
                return
            }
        }
    }

    private func drop(_ error: Error) {
        ws?.close()
        ws = nil
        let w = waiters, s = statusWaiters
        waiters = []
        statusWaiters = []
        for x in w { x.cont.resume(throwing: error) }
        for x in s { x.cont.resume(throwing: error) }
    }

    private func handle(_ data: Data) {
        guard let m = (try? J.parse(data)) as? [String: Any] else { return }
        if let mb = J.string(m, "MainboardID") ?? J.string(J.dict(m, "Data"), "MainboardID"), !mb.isEmpty { mainboardID = mb }
        if let st = J.dict(m, "Status") {
            status = st
            noteStatus(st)
            let w = statusWaiters
            statusWaiters = []
            for x in w { x.cont.resume(returning: Reply(d: st)) }
            return
        }
        if let a = J.dict(m, "Attributes") { attributes = a; return }
        guard let d = J.dict(m, "Data"), let cmd = J.int(d, "Cmd") else { return }
        let payload = J.dict(d, "Data") ?? [:]
        absorb(cmd, payload)
        let rid = J.string(d, "RequestID") ?? ""
        let i = (rid.isEmpty ? nil : waiters.firstIndex { $0.rid == rid }) ?? waiters.firstIndex { $0.cmd == cmd }
        if let i { waiters.remove(at: i).cont.resume(returning: Reply(d: payload)) }
    }

    /// Replies kept for the snapshot: the CANVAS slots and history entries.
    private func absorb(_ cmd: Int, _ d: [String: Any]) {
        switch cmd {
        case 324:
            if (J.int(d, "Ack") ?? 0) == 0, J.array(d, "canvas_list") != nil { canvas = d }
        case 321:
            for case let t as [String: Any] in J.array(d, "HistoryDetailList") ?? [] {
                guard let id = J.string(t, "TaskId") else { continue }
                tasks[id] = t
                if (J.double(t, "BeginTime") ?? 0) >= (J.double(lastTask, "BeginTime") ?? 0) { lastTask = t }
            }
        default: break
        }
    }

    /// A job started (on the printer's screen, say) or ended: fetch its history entry, which has the outcome.
    private func noteStatus(_ st: [String: Any]) {
        let info = J.dict(st, "PrintInfo")
        let ps = J.int(info, "Status") ?? 0
        defer { lastPrintStatus = ps }
        if let tid = J.string(info, "TaskId"), !tid.isEmpty, tasks[tid] == nil {
            tasks[tid] = [:]   // asked
            post(321, ["Id": [tid]])
        }
        if lastPrintStatus >= 0, ps != lastPrintStatus, [8, 9, 14].contains(ps) {
            // The printer writes the entry a moment after the status flips.
            Task {
                for _ in 0..<3 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    await self.refreshLastTask()
                }
            }
        }
    }

    private func refreshLastTask() async {
        guard let r = try? await request(320), let first = J.array(r, "HistoryData")?.first as? String else { return }
        _ = try? await request(321, ["Id": [first]])
    }

    // MARK: Requests

    private func message(_ cmd: Int, _ data: [String: Any], rid: String) -> String {
        var msg: [String: Any] = [
            "Id": "",
            "Data": ["Cmd": cmd, "Data": data, "RequestID": rid, "MainboardID": mainboardID,
                     "TimeStamp": Int(Date().timeIntervalSince1970 * 1000), "From": 1] as [String: Any],
        ]
        if !mainboardID.isEmpty { msg["Topic"] = "sdcp/request/\(mainboardID)" }
        return String(decoding: (try? JSONSerialization.data(withJSONObject: msg)) ?? Data(), as: UTF8.self)
    }

    /// Sends a command and waits for its reply (`Data.Data`).
    func request(_ cmd: Int, _ data: [String: Any] = [:], timeout: Double = 8) async throws -> [String: Any] {
        if ws == nil { try await open() }
        guard let ws else { throw PrinterError.nothingAnswered(host) }
        let rid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let text = message(cmd, data, rid: rid)
        let id = UUID()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Reply, Error>) in
            waiters.append(Waiter(id: id, cmd: cmd, rid: rid, cont: c))
            Task {
                do { try await ws.send(text) } catch { await self.fail(id, error) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                await self.fail(id, PrinterError.badReply("no answer to command \(cmd)"))
            }
        }.d
    }

    private func fail(_ id: UUID, _ error: Error) {
        if let i = waiters.firstIndex(where: { $0.id == id }) { waiters.remove(at: i).cont.resume(throwing: error) }
        if let i = statusWaiters.firstIndex(where: { $0.id == id }) { statusWaiters.remove(at: i).cont.resume(throwing: error) }
    }

    /// Sends a command without waiting for the reply (it is still absorbed when it comes).
    private func post(_ cmd: Int, _ data: [String: Any] = [:]) {
        guard let ws else { return }
        let text = message(cmd, data, rid: "")
        Task { try? await ws.send(text) }
    }

    /// Asks for the status and waits for it.
    private func freshStatus() async throws -> [String: Any] {
        if ws == nil { try await open() }
        let id = UUID()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Reply, Error>) in
            statusWaiters.append((id, c))
            post(0)
            Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                await self.fail(id, PrinterError.badReply("the printer stopped answering"))
            }
        }.d
    }

    /// A command whose reply carries `Ack` (0 = done).
    private func command(_ cmd: Int, _ data: [String: Any] = [:]) async throws {
        let r = try await request(cmd, data)
        let ack = J.int(r, "Ack") ?? 0
        guard ack == 0 else { throw PrinterError.refused(Self.ackText(cmd, ack)) }
    }

    static func ackText(_ cmd: Int, _ ack: Int) -> String {
        if cmd == 128 {
            switch ack {
            case 1: return "The printer is busy."
            case 2: return "The printer couldn't find that file."
            case 3: return "The printer's check of the file failed."
            case 4: return "The printer couldn't read the file."
            default: break
            }
        }
        if cmd == 401 || cmd == 402 { return "The printer refused the move: home the axes first, or it's out of range." }
        return "The printer refused command \(cmd) (code \(ack))."
    }

    // MARK: Reading

    public func objects() async throws -> PrinterObjects {
        if ws == nil { try await open() }
        var o = PrinterObjects()
        o.kind = .sdcp
        o.chamberSensor = "TempOfBox"
        o.auxFan = "AuxiliaryFan"
        o.caseFan = "BoxFan"
        o.caseLed = "SecondLight"
        o.hasPartFan = true
        o.hasBedMesh = true   // from the meshbridge helper, or pasted
        return o
    }

    public func snapshot(_ objects: PrinterObjects) async throws -> PrinterSnapshot {
        let st = try await freshStatus()
        polls += 1
        let code = J.int(J.dict(st, "PrintInfo"), "Status") ?? 0
        // CANVAS slots: when one is plugged in or out, else every 5th poll (every 2nd while a job runs).
        if canvas == nil || polls % (code == 0 ? 5 : 2) == 0 { post(324) }
        // The attributes (motor drivers) only come when asked: every 6th poll, as the iPad app does.
        if polls % 6 == 0 { post(1) }
        var p = Self.snapshot(status: st, canvas: canvas, lastTask: lastTask)
        p.motorFaults = attributes.flatMap(Self.motorFaults)
        return p
    }

    /// Axes whose motor driver isn't OK, from the attributes; nil when they don't say.
    public static func motorFaults(_ attributes: [String: Any]) -> [String]? {
        guard let d = J.dict(attributes, "DevicesStatus") else { return nil }
        let axes = ["X", "Y", "Z"].filter { d["\($0)MotorStatus"] != nil }
        guard !axes.isEmpty else { return nil }
        return axes.filter { J.int(d, "\($0)MotorStatus") != 1 }
    }

    /// The printer's name and firmware (from the attributes), once connected.
    public func info() -> (name: String, firmware: String)? {
        guard let a = attributes else { return nil }
        return (J.string(a, "Name") ?? J.string(a, "MachineName") ?? "Centauri Carbon", J.string(a, "FirmwareVersion") ?? "")
    }

    public static func jobState(_ code: Int, current: [Any]?) -> (JobState, String) {
        let cs = Set((current ?? []).compactMap { J.double($0).map(Int.init) })
        switch code {
        case 0:
            if cs.contains(5) { return (.standby, "Levelling the bed") }
            if cs.contains(3) { return (.standby, "Calibrating") }
            if cs.contains(2) { return (.standby, "Receiving a file") }
            return (.standby, "")
        case 1: return (.printing, "Homing")
        case 16: return (.printing, "Heating")
        case 20: return (.printing, "Levelling the bed")
        case 15, 18, 19, 21: return (.printing, "Preparing")
        case 13, 2, 3, 4: return (.printing, "")
        case 5: return (.printing, "Pausing…")
        case 6: return (.paused, "")
        case 7: return (.printing, "Stopping…")
        case 8, 14: return (.cancelled, "")
        case 9: return (.complete, "")
        case 10: return (.printing, "Checking the file")
        case 12: return (.printing, "Recovering after a power cut")
        default: return (.unknown, "Status \(code)")
        }
    }

    public static func reasonText(_ r: Int) -> String {
        switch r {
        case 1: return "temperature error"
        case 3: return "filament ran out"
        case 6: return "filament jam"
        case 13, 14, 23: return "homing failed"
        case 25: return "camera error"
        case 33, 34: return "temperature sensor offline"
        default: return "error \(r)"
        }
    }

    /// The dashboard's reading from an SDCP `Status` object (and the CANVAS reply, Cmd 324).
    public static func snapshot(status st: [String: Any], canvas: [String: Any]?, lastTask: [String: Any]?) -> PrinterSnapshot {
        var p = PrinterSnapshot()
        let info = J.dict(st, "PrintInfo")
        let code = J.int(info, "Status") ?? 0
        (p.state, p.message) = jobState(code, current: J.array(st, "CurrentStatus"))
        p.filename = J.string(info, "Filename") ?? ""
        if p.state == .cancelled, let t = lastTask, let reason = J.int(t, "ErrorStatusReason"), reason != 0,
           (J.string(t, "TaskId") ?? "") == (J.string(info, "TaskId") ?? "") || (J.string(t, "TaskName") ?? "") == p.filename {
            p.state = .error
            p.message = reasonText(reason)
        }
        p.printDuration = J.double(info, "CurrentTicks") ?? 0
        p.totalDuration = p.printDuration
        let cl = J.int(info, "CurrentLayer") ?? 0, tl = J.int(info, "TotalLayer") ?? 0
        if tl > 0 { p.currentLayer = cl; p.totalLayer = tl }
        var progress = (J.double(info, "Progress") ?? 0) / 100
        if progress <= 0, tl > 0, p.state.isActive { progress = Double(cl) / Double(tl) }
        p.progress = p.state == .complete ? 1 : min(1, max(0, progress))

        if let t = J.double(st, "TempOfNozzle") { p.nozzle = Heater(temperature: t, target: J.double(st, "TempTargetNozzle") ?? 0) }
        if let t = J.double(st, "TempOfHotbed") { p.bed = Heater(temperature: t, target: J.double(st, "TempTargetHotbed") ?? 0) }
        p.chamber = J.double(st, "TempOfBox")
        let fans = J.dict(st, "CurrentFanSpeed")
        p.partFan = J.double(fans, "ModelFan").map { $0 / 100 }
        p.auxFan = J.double(fans, "AuxiliaryFan").map { $0 / 100 }
        p.caseFan = J.double(fans, "BoxFan").map { $0 / 100 }
        p.speedFactor = (J.double(info, "PrintSpeedPct") ?? 100) / 100
        if let light = J.dict(st, "LightStatus"), let on = J.double(light, "SecondLight") { p.lightOn = on != 0 }
        if let c = J.string(st, "CurrenCoord") {
            let n = c.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if n.count >= 3 { p.position = Array(n.prefix(3)) }
        }
        p.zOffset = J.double(st, "ZOffset")

        if let canvas, (J.int(st, "AmsConnectStatus") ?? 1) != 0 {
            let active = J.int(canvas, "active_tray_id") ?? -1
            p.autoRefill = J.int(canvas, "auto_refill").map { $0 != 0 }
            var lanes: [Lane] = []
            for case let unit as [String: Any] in J.array(canvas, "canvas_list") ?? [] where (J.int(unit, "connected") ?? 1) != 0 {
                let cid = J.int(unit, "canvas_id") ?? 0
                for case let t as [String: Any] in J.array(unit, "tray_list") ?? [] {
                    let tray = J.int(t, "tray_id") ?? lanes.count
                    let loaded = (J.int(t, "status") ?? 0) == 1
                    let feeding = cid == (J.int(canvas, "active_canvas_id") ?? 0) && tray == active
                    var l = Lane(name: "CANVAS_\(lanes.count + 1)", number: lanes.count + 1, tool: "T\(lanes.count)",
                                 material: J.string(t, "filament_type") ?? "", color: J.string(t, "filament_color") ?? "",
                                 filamentName: J.string(t, "filament_name") ?? "", vendor: J.string(t, "brand") ?? "",
                                 hasFilament: loaded, inToolhead: feeding, status: feeding ? "Feeding" : loaded ? "Loaded" : "Empty")
                    l.minNozzle = J.int(t, "min_nozzle_temp")
                    l.maxNozzle = J.int(t, "max_nozzle_temp")
                    lanes.append(l)
                }
            }
            p.lanes = lanes
            p.currentLane = lanes.first { $0.inToolhead }?.name
        }
        return p
    }

    public func webcam() async throws -> (stream: URL?, snapshot: URL?) {
        // The camera port sends nothing until it's switched on (Cmd 386).
        _ = try? await request(386, ["Enable": 1], timeout: 3)
        return (videoURL, nil)
    }

    public func bedMesh() async throws -> BedMesh? {
        guard let meshHelper, let url = URL(string: meshHelper) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.fetch(req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PrinterError.http((response as? HTTPURLResponse)?.statusCode ?? 0, "The mesh helper didn't answer.")
        }
        guard let m = BedMeshText.parse(String(decoding: data, as: UTF8.self)) else { throw PrinterError.badReply("mesh") }
        return m
    }

    public func files() async throws -> [PrintFile] {
        let r = try await request(258, ["Url": "/local"])
        let (files, layers) = Self.files(from: r)
        for (k, v) in layers { fileLayers[k] = v }
        knownFiles = Set(files.map(\.path))
        return files
    }

    public static func files(from r: [String: Any]) -> ([PrintFile], [String: Int]) {
        var layers: [String: Int] = [:]
        let files = (J.array(r, "FileList") ?? []).compactMap { item -> PrintFile? in
            let d = J.dict(item)
            guard let name = J.string(d, "name"), (J.int(d, "type") ?? 1) == 1 else { return nil }
            if let l = J.int(d, "TotalLayers") { layers[name] = l }
            return PrintFile(path: name, modified: Date(timeIntervalSince1970: J.double(d, "CreateTime") ?? 0),
                             size: Int64(J.double(d, "FileSize") ?? 0))
        }.sorted { $0.modified > $1.modified }
        return (files, layers)
    }

    public func metadata(for path: String) async throws -> FileMetadata {
        let r = try await request(260, ["Url": path])
        var m = Self.metadata(from: J.dict(r, "FileInfo") ?? r)
        m.layerCount = m.layerCount ?? fileLayers[path]
        return m
    }

    public static func metadata(from i: [String: Any]) -> FileMetadata {
        var m = FileMetadata()
        m.estimatedTime = J.double(i, "EstTime")
        m.filamentWeight = J.double(i, "EstWeight")
        m.layerCount = J.int(i, "TotalLayers")
        if let t = J.string(i, "Thumbnail"), !t.isEmpty { m.thumbnails = [t] }
        m.filaments = (J.array(i, "ColorMapping") ?? []).compactMap { c -> Filament? in
            if let s = c as? String { return Filament(color: s, type: nil, name: nil) }
            guard let d = J.dict(c) else { return nil }
            return Filament(color: J.string(d, "Color") ?? J.string(d, "color"),
                            type: J.string(d, "Type") ?? J.string(d, "type"), name: J.string(d, "Name") ?? J.string(d, "name"))
        }
        return m
    }

    public func history(limit: Int) async throws -> [HistoryJob] {
        let r = try await request(320)
        let ids = (J.array(r, "HistoryData") ?? []).compactMap { $0 as? String }
        guard !ids.isEmpty else { return [] }
        let d = try await request(321, ["Id": Array(ids.prefix(limit))], timeout: 15)
        return Self.history(from: d, files: knownFiles)
    }

    public static func history(from d: [String: Any], files: Set<String>) -> [HistoryJob] {
        (J.array(d, "HistoryDetailList") ?? []).compactMap { item -> HistoryJob? in
            guard let t = J.dict(item), let name = J.string(t, "TaskName") else { return nil }
            let begin = J.double(t, "BeginTime") ?? 0, end = J.double(t, "EndTime") ?? 0
            let reason = J.int(t, "ErrorStatusReason") ?? 0
            let status: String = switch J.int(t, "TaskStatus") ?? 0 {
            case 1 where reason == 0: "completed"
            case 2: "error"
            case 3: "cancelled"
            default: end <= 0 ? "in_progress" : reason != 0 ? "error" : "cancelled"
            }
            let path = name.hasPrefix("/") ? name : "/local/" + name
            return HistoryJob(id: J.string(t, "TaskId") ?? name + String(begin), filename: path, status: status,
                              start: Date(timeIntervalSince1970: begin),
                              end: end > 0 ? Date(timeIntervalSince1970: end) : nil,
                              printDuration: end > begin ? end - begin : 0, filamentUsed: 0,
                              exists: files.isEmpty || files.contains(path),
                              thumbnail: J.string(t, "Thumbnail").flatMap { $0.isEmpty ? nil : $0 })
        }.sorted { $0.start > $1.start }
    }

    public func historyTotals() async throws -> HistoryTotals {
        let jobs = try await history(limit: 200)
        var t = HistoryTotals()
        t.jobs = jobs.count
        t.printTime = jobs.reduce(0) { $0 + $1.printDuration }
        t.longestPrint = jobs.map(\.printDuration).max() ?? 0
        return t
    }

    /// Elegoo's firmware counts print time itself, but its network APIs don't report it.
    public func earlierPrintTime() async throws -> Double? { nil }

    public nonisolated func fileURL(_ path: String) -> URL {
        let p = path.hasPrefix("/") ? path : "/local/" + path
        let enc = p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p
        return URL(string: httpOrigin + enc)!
    }

    public nonisolated func imageURL(_ ref: String) -> URL? {
        if ref.hasPrefix("http://") || ref.hasPrefix("https://") { return URL(string: ref) }
        return URL(string: httpOrigin + (ref.hasPrefix("/") ? "" : "/") + ref)
    }

    // MARK: Files

    public func deleteFile(_ path: String) async throws {
        try await command(259, ["FileList": [path], "FolderList": [String]()])
    }

    public func moveFile(_ from: String, to: String) async throws { throw PrinterError.unsupported("Renaming files") }

    /// Uploads in chunks of at most 1 MiB, as the printer's web page does, then starts it if asked.
    public func upload(_ data: Data, name: String, startPrint: Bool, options: PrintOptions,
                       progress: (@Sendable (Double) -> Void)?) async throws {
        let md5 = MD5.hex(data)
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let url = URL(string: "http://\(host):\(port)/uploadFile/upload")!
        let chunk = 1 << 20
        var offset = 0
        repeat {
            let end = min(data.count, offset + chunk)
            let boundary = "PrintDeck-" + UUID().uuidString
            var body = Data()
            func field(_ n: String, _ v: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".utf8))
            }
            field("Check", "1")
            field("S-File-MD5", md5)
            field("Uuid", uuid)
            field("Offset", String(offset))
            field("TotalSize", String(data.count))
            let safe = name.replacingOccurrences(of: "\"", with: "'")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"File\"; filename=\"\(safe)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data.subdata(in: offset..<end))
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            var req = URLRequest(url: url, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (reply, response) = try await session.fetch(req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let j = J.dict(try? J.parse(reply))
            guard code == 200, (J.string(j, "code") ?? "000000") == "000000" else {
                throw PrinterError.http(code, "The printer refused the upload" + ((J.string(j, "messages") ?? J.string(j, "code")).map { " (\($0))." } ?? "."))
            }
            offset = end
            progress?(Double(offset) / Double(max(1, data.count)))
        } while offset < data.count
        if startPrint { try await self.startPrint("/local/" + name, options: options) }
    }

    // MARK: Commands

    public func pause() async throws { try await command(129) }
    public func resume() async throws { try await command(131) }
    public func cancel() async throws { try await command(130) }

    /// The full start command, as OrcaSlicer's ElegooLink sends it: a partial one ({Filename, StartLayer} only)
    /// once crashed a printer with a CANVAS attached.
    public func startPrint(_ path: String, options: PrintOptions) async throws {
        let p = path.hasPrefix("/") ? path : "/local/" + path
        try await command(128, ["Filename": p, "StartLayer": 0, "Calibration_switch": options.level ? 1 : 0,
                                "PrintPlatformType": options.plate == 1 ? 1 : 0, "Tlp_Switch": options.timelapse ? 1 : 0])
    }

    public func jog(_ axis: String, _ mm: Double) async throws {
        try await command(401, ["Axis": axis.uppercased(), "Step": mm])
    }

    public func home(_ axes: String) async throws {
        try await command(402, ["Axis": axes.isEmpty ? "XYZ" : axes.uppercased()])
    }

    public func adjustZOffset(_ mm: Double, moveNow: Bool) async throws { throw PrinterError.unsupported("Changing the Z offset") }
    public func motorsOff() async throws { throw PrinterError.unsupported("Motors off") }
    public func firmwareRestart() async throws { throw PrinterError.unsupported("Restarting the firmware") }

    private func edit(_ d: [String: Any]) async throws { try await command(403, d) }

    public func setNozzleTarget(_ c: Int) async throws { try await edit(["TempTargetNozzle": c]) }
    public func setBedTarget(_ c: Int) async throws { try await edit(["TempTargetHotbed": c]) }
    public func setSpeedPercent(_ pct: Int) async throws { try await edit(["PrintSpeedPct": pct]) }

    /// The printer's web page sends all three fans together, so the others stay where they are.
    private func setFan(_ key: String, _ fraction: Double) async throws {
        let cur = J.dict(status, "CurrentFanSpeed")
        var fans: [String: Any] = [:]
        for k in ["ModelFan", "AuxiliaryFan", "BoxFan"] { fans[k] = J.int(cur, k) ?? 0 }
        fans[key] = Int((max(0, min(1, fraction)) * 100).rounded())
        try await edit(["TargetFanSpeed": fans])
    }
    public func setPartFan(_ fraction: Double) async throws { try await setFan("ModelFan", fraction) }
    public func setGenericFan(_ name: String, _ fraction: Double) async throws { try await setFan(name, fraction) }

    public func setLight(_ objects: PrinterObjects, on: Bool) async throws {
        var ls = J.dict(status, "LightStatus") ?? [:]
        ls["SecondLight"] = on ? 1 : 0
        if ls["RgbLight"] == nil { ls["RgbLight"] = [0, 0, 0] }
        try await edit(["LightStatus": ls])
    }
}

/// MD5, for the SDCP upload's `S-File-MD5` (CryptoKit isn't on Linux, where this is tested).
public enum MD5 {
    public static func hex(_ data: Data) -> String {
        let s: [UInt32] = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
                           5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                           4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
                           6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21]
        let k: [UInt32] = (0..<64).map { UInt32(truncatingIfNeeded: Int64(abs(sin(Double($0 + 1))) * 4294967296.0)) }
        var a0: UInt32 = 0x67452301, b0: UInt32 = 0xefcdab89, c0: UInt32 = 0x98badcfe, d0: UInt32 = 0x10325476
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) &* 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in 0..<8 { msg.append(UInt8(truncatingIfNeeded: bitLen >> (8 * UInt64(i)))) }
        var m = [UInt32](repeating: 0, count: 16)
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let b = chunk + i * 4
                m[i] = UInt32(msg[b]) | UInt32(msg[b + 1]) << 8 | UInt32(msg[b + 2]) << 16 | UInt32(msg[b + 3]) << 24
            }
            var a = a0, b = b0, c = c0, d = d0
            for i in 0..<64 {
                var f: UInt32, g: Int
                switch i {
                case 0..<16: f = (b & c) | (~b & d); g = i
                case 16..<32: f = (d & b) | (~d & c); g = (5 * i + 1) % 16
                case 32..<48: f = b ^ c ^ d; g = (3 * i + 5) % 16
                default: f = c ^ (b | ~d); g = (7 * i) % 16
                }
                f = f &+ a &+ k[i] &+ m[g]
                a = d; d = c; c = b
                b = b &+ (f << s[i] | f >> (32 - s[i]))
            }
            a0 = a0 &+ a; b0 = b0 &+ b; c0 = c0 &+ c; d0 = d0 &+ d
        }
        return [a0, b0, c0, d0].map { v in
            (0..<4).map { String(format: "%02x", (v >> (8 * UInt32($0))) & 0xff) }.joined()
        }.joined()
    }
}
