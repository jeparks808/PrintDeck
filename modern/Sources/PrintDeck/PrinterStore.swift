#if os(iOS)
import Foundation
import Observation
import SwiftUI
import UserNotifications
import AudioToolbox
import PrintDeckCore

/// One temperature reading for the graphs.
struct TempSample: Identifiable, Sendable {
    let time: Date
    let nozzle: Double?
    let bed: Double?
    let chamber: Double?
    var id: Date { time }
}

/// The app's connection to one printer: polls it, keeps a short temperature history, and runs commands.
@MainActor @Observable
final class PrinterStore {
    static let addressKey = "PDPrinterAddress"

    var address: String = UserDefaults.standard.string(forKey: PrinterStore.addressKey) ?? ""
    private(set) var client: (any PrinterClient)?
    /// Which firmware the printer runs (from the last connection); the pages offer only what it can do.
    var kind: PrinterKind { objects.kind }
    private(set) var objects = PrinterObjects()
    private(set) var snapshot: PrinterSnapshot?
    private(set) var connected = false
    private(set) var lastError: String?
    private(set) var lastUpdate: Date?
    private(set) var history: [TempSample] = []
    private(set) var files: [PrintFile] = []
    private(set) var filesLoading = false
    @ObservationIgnored private var filesFetching = false
    @ObservationIgnored private var lastFilesRefresh = Date.distantPast
    private(set) var cameraStream: URL?
    private(set) var cameraSnapshot: URL?
    /// Slicer details of files we've asked about (the running job's, and files opened in the list).
    private(set) var metadata: [String: FileMetadata] = [:]
    /// The printer's active bed mesh; read when the mesh card or page appears, not polled.
    private(set) var bedMesh: BedMesh?
    private(set) var meshLoading = false
    /// The last command's failure, shown as an alert.
    var actionError: String?
    private(set) var actionRunning = false
    /// Moonraker's print history, newest first, and its totals; read when the history page or the job card appears.
    private(set) var jobs: [HistoryJob] = []
    private(set) var totals: HistoryTotals?
    /// Print time the firmware counted before COSMOS (remembered, in case the printer stops serving it).
    private(set) var earlierPrintTime: Double = UserDefaults.standard.double(forKey: "PDEarlierPrintTime")
    /// Toolpaths for the 3D view: the running (or last) job's, and the last file opened from Files.
    let jobToolpath = ToolpathLoader(slot: "job")
    let fileToolpath = ToolpathLoader(slot: "file")
    /// An upload in progress: the file's name.
    private(set) var uploading: String?
    /// The dashboard's navigation stack, so links (`printdeck://…`) can open pages.
    var navPath = NavigationPath()

    /// The Design page's document and tools, made on first use and kept while the app runs (so a group or a
    /// Send to slicer carries on while you look at other pages).
    @ObservationIgnored private var designModel: DesignModel?
    var design: DesignModel {
        if let d = designModel { return d }
        let d = DesignModel()
        designModel = d
        return d
    }
    /// The Slice page's model, settings and slice, made on first use and kept while the app runs.
    @ObservationIgnored private var sliceStore: SliceStore?
    var slice: SliceStore {
        if let s = sliceStore { return s }
        let s = SliceStore()
        sliceStore = s
        return s
    }
    /// Watches the camera for failed prints (Obico's model, on this device).
    let failureWatch = FailureWatch()
    /// A model for the Slice page to load (Design's Send to slicer).
    var pendingSlice: URL?
    /// A model file opened in PrintDeck from another app, for the Design page to bring in.
    var pendingModel: URL?
    /// A design to open (printdeck://design?name=…).
    var pendingDesign: String?

    /// Opens a `printdeck://` link: connect?host=IP[&port=N], search, camera?on=0|1, page?name=camera|screen|move|files|history|mesh|temperatures|canvas|design|slice, slice,
    /// design[?name=<design>], failurewatch[?…], file?path=<file>, toolpath?path=<file>[&live=1]; or an STL / OBJ file (to Design).
    func open(_ url: URL) {
        if url.isFileURL {   // an STL or OBJ shared to PrintDeck ("Open in", the share sheet, Files)
            guard ["stl", "obj"].contains(url.pathExtension.lowercased()) else { return }
            // Keep a copy in Documents/PrintDeck: the one we were handed may be temporary.
            let access = url.startAccessingSecurityScopedResource()
            let dest = DesignFiles.root.appendingPathComponent(url.lastPathComponent)
            if dest.standardizedFileURL != url.standardizedFileURL {
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.copyItem(at: url, to: dest)
            }
            if access { url.stopAccessingSecurityScopedResource() }
            pendingModel = FileManager.default.fileExists(atPath: dest.path) ? dest : url
            navPath = NavigationPath()
            navPath.append(Route.design)
            return
        }
        guard url.scheme == "printdeck" else { return }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func arg(_ k: String) -> String? { q.first { $0.name == k }?.value }
        var route: Route?
        switch url.host {
        case "page":
            route = switch arg("name") {
            case "camera": .camera
            case "screen", "touchscreen": .screen
            case "move", "machine": .machine
            case "files": .files
            case "history": .history
            case "mesh": .bedMesh
            case "temperatures", "temps": .temperatures
            case "canvas": .canvas
            case "design": .design
            case "slice", "slicer": .slice
            default: nil
            }
        case "search":
            showConnect = true
            return
        case "connect":
            // printdeck://connect?host=IP[&port=N]: as typing the address in Change printer.
            guard let h = arg("host") else { return }
            let a = arg("port").map { "\(h):\($0)" } ?? h
            Task { do { try await connect(to: a) } catch { actionError = error.localizedDescription } }
            return
        case "camera":
            if let on = arg("on") { UserDefaults.standard.set(on != "0", forKey: "PDCameraOn") }
            return
        case "mesh":
            // printdeck://mesh?helper=<url>: where Elegoo firmware's mesh comes from (meshbridge on the printer).
            if let h = arg("helper") { meshHelper = h }
            route = .bedMesh
        case "slice":
            // printdeck://slice[?model=builtin:Sphere|<file in PrintDeck>][&copies=N][&gap=mm][&set=key:value,…][&go=1]
            route = .slice
            let sl = slice
            if let m = arg("model") {
                if m.hasPrefix("builtin:") { sl.useBuiltin(String(m.dropFirst(8))) }
                else { sl.load(DesignFiles.root.appendingPathComponent(m)) }
            }
            if let n = arg("copies").flatMap(Int.init) { sl.place { $0.copies = n; $0.keepOnPlate() } }
            if let g = arg("gap").flatMap(Float.init) { sl.place { $0.gap = g; $0.keepOnPlate() } }
            for kv in (arg("set") ?? "").split(separator: ",") {   // developer aid, as on the iPad
                let p = kv.split(separator: ":", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                sl.set(Double(p[1]).map(SliceValue.number) ?? .text(p[1]), for: p[0])
            }
            if arg("go") == "1" {
                Task { try? await Task.sleep(nanoseconds: 1_000_000_000); sl.slice(printer: slicePrinter) }
            }
        case "failurewatch":
            // printdeck://failurewatch[?on=0|1][&download=1][&fine=1][&background=0|1][&engine=gpu|cpu|both][&sensitivity=0.8|1|1.2][&pause=0|1][&check=1][&image=<url>]
            // (image: run the model on any picture, a test that doesn't count toward a print).
            let w = failureWatch
            if let on = arg("on") { w.enabled = on != "0" }
            if let v = arg("sensitivity").flatMap(Double.init) { w.sensitivity = v }
            if let v = arg("pause") { w.autoPause = v != "0" }
            if let v = arg("background") { w.background = v != "0" }
            if arg("download") == "1" { w.model.download() }
            if arg("fine") == "1" { w.looksFine() }
            // engine=gpu|cpu runs tests there; engine=both also compares the two.
            w.forcedEngine = arg("engine").flatMap { ["gpu": "GPU", "cpu": "CPU"][$0] }
            if let i = arg("image").flatMap(URL.init(string:)) {
                Task { await w.test(imageURL: i, stream: cameraStream, snapshot: cameraSnapshot, compare: arg("engine") == "both") }
            } else if arg("check") == "1" {
                Task { await w.test(stream: cameraStream, snapshot: cameraSnapshot) }
            }
            route = .failureWatch
        case "design":
            pendingDesign = arg("name")
            route = .design
        case "toolpath":
            // Also view=front… (FollowViewpoint), layout=sideBySide… (FollowLayout), colour=Height… (ToolpathColoring) and rest=0|1, for Follow in 3D.
            if let v = arg("view").flatMap(FollowViewpoint.init(rawValue:)) { UserDefaults.standard.set(v.rawValue, forKey: "PDFollowView") }
            if let l = arg("layout").flatMap(FollowLayout.init(rawValue:)) { UserDefaults.standard.set(l.rawValue, forKey: "PDFollowLayout") }
            if let c = arg("colour").flatMap(ToolpathColoring.init(rawValue:)) { UserDefaults.standard.set(c.rawValue, forKey: "PDToolpathColoring") }
            if let r = arg("rest") { UserDefaults.standard.set(r != "0", forKey: "PDFollowRest") }
            if let p = arg("path") { route = .toolpath(path: p, live: arg("live") == "1") }
        case "file":
            if let p = arg("path") {
                navPath = NavigationPath()
                navPath.append(files.first { $0.path == p } ?? PrintFile(path: p, modified: .now, size: 0))
                return
            }
        default: break
        }
        if let route {
            navPath = NavigationPath()
            navPath.append(route)
        }
    }

    @ObservationIgnored private var wasLeveling = false
    /// Change printer / find printers (printdeck://search).
    var showConnect = false

    /// A job that just finished, failed, was cancelled or paused; shown as a banner until dismissed.
    var jobEvent: JobEvent?
    /// The same event as a full-screen alert, until it's closed (the banner stays).
    var jobAlert: JobEvent?
    private var lastState: JobState?

    /// How long the graphs reach back.
    let historySpan: TimeInterval = 60
    private var pollTask: Task<Void, Never>?
    private var metadataRequested: Set<String> = []

    var hasPrinter: Bool { !address.isEmpty }
    var state: JobState { connected ? (snapshot?.state ?? .unknown) : .unknown }

    // MARK: Connection

    /// The bed-mesh helper (meshbridge) for printers on Elegoo's firmware, which have no network API for the mesh.
    var meshHelper: String = UserDefaults.standard.string(forKey: "PDMeshHelperURL") ?? "" {
        didSet {
            UserDefaults.standard.set(meshHelper, forKey: "PDMeshHelperURL")
            guard let s = client as? SDCPClient else { return }
            let h = meshHelper
            Task {
                await s.setMeshHelper(h)
                await loadBedMesh()
            }
        }
    }
    /// A bed mesh pasted by hand (Elegoo firmware), kept on the phone.
    private(set) var pastedMesh: BedMesh? = UserDefaults.standard.string(forKey: "PDPastedMesh").flatMap(BedMeshText.parse)
    /// Where the shown mesh came from and when.
    private(set) var meshOrigin: String?
    /// The print options for Elegoo firmware's start command, remembered.
    var printOptions: PrintOptions = (UserDefaults.standard.data(forKey: "PDPrintOptions")
        .flatMap { try? JSONDecoder().decode(PrintOptions.self, from: $0) }) ?? PrintOptions() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(printOptions), forKey: "PDPrintOptions") }
    }
    /// " Textured PEI, level first." on Elegoo firmware (the options a print starts with); empty on Klipper.
    var printOptionsNote: String {
        guard kind == .sdcp else { return "" }
        let o = printOptions
        return " " + ([o.plate == 1 ? "Smooth PEI" : "Textured PEI"] + (o.level ? ["level first"] : []) + (o.timelapse ? ["time-lapse"] : []))
            .joined(separator: ", ") + "."
    }
    /// The printer's name, when it says (Elegoo firmware).
    private(set) var printerName: String?

    /// Checks something answers at the address (Moonraker or Elegoo's SDCP), then remembers it and starts polling.
    func connect(to newAddress: String) async throws {
        let c = try await PrinterConnector.connect(newAddress, meshHelper: meshHelper)
        if let s = c as? SDCPClient { await s.close() }
        address = newAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(address, forKey: Self.addressKey)
        stop()
        client = nil
        snapshot = nil
        history = []
        files = []
        metadata = [:]
        metadataRequested = []
        bedMesh = nil
        jobs = []
        totals = nil
        start()
    }

    /// Drops the connection and connects again at once.
    func reconnect() {
        stop()
        client = nil
        connected = false
        start()
    }

    /// Removes cached thumbnails and downloaded data, and the saved toolpaths.
    func clearCache() {
        URLCache.shared.removeAllCachedResponses()
        ToolpathCache.clear()
        ThumbnailLoader.shared.clear()
    }

    func forget() {
        stop()
        address = ""
        UserDefaults.standard.removeObject(forKey: Self.addressKey)
        client = nil
        snapshot = nil
        connected = false
    }

    func start() {
        guard hasPrinter, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await Task.sleep(nanoseconds: self.connected ? 1_500_000_000 : 4_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func poll() async {
        do {
            if client == nil || !connected {
                if let old = client as? SDCPClient { await old.close() }
                let c = try await PrinterConnector.connect(address, meshHelper: meshHelper,
                                                           prefer: PrinterKind(rawValue: UserDefaults.standard.string(forKey: "PDPrinterKind") ?? ""))
                UserDefaults.standard.set(c.kind.rawValue, forKey: "PDPrinterKind")
                let o = try await c.objects()
                if let s = c as? SDCPClient { printerName = await s.info()?.name } else { printerName = nil }
                let cam = try? await c.webcam()
                client = c
                objects = o
                cameraStream = cam?.stream
                cameraSnapshot = cam?.snapshot
                failureWatch.use(printer: address)
                Task { await self.refreshFiles() }
            }
            guard let client else { return }
            let s = try await client.snapshot(objects)
            snapshot = s
            connected = true
            lastError = nil
            lastUpdate = Date()
            record(s)
            noticeJobChange(s)
            failureWatch.update(s, stream: cameraStream, snapshot: cameraSnapshot, pause: { [weak self] in self?.pause() },
                                refreshCamera: { [weak self] in await self?.refreshCamera() ?? (nil, nil) })
            // Elegoo firmware: a bed levelling just finished, so the printer may have saved a new mesh.
            if kind == .sdcp {
                let leveling = s.message.contains("Levelling")
                if wasLeveling && !leveling, bedMesh != nil || !meshHelper.isEmpty {
                    Task { try? await Task.sleep(nanoseconds: 8_000_000_000); await self.loadBedMesh() }
                }
                wasLeveling = leveling
            }
            if !s.filename.isEmpty { loadMetadata(s.filename) }
            // Follow the printer's file list (files added, deleted or renamed in Mainsail, on its screen, in another
            // app), as the iPad app does: a quiet look every 10 s.
            if !filesFetching, Date().timeIntervalSince(lastFilesRefresh) > 10 {
                Task { await self.refreshFiles(quietly: true) }
            }
        } catch {
            // Klippy restarting makes the object query fail while Moonraker still answers: keep trying quietly.
            if connected { connected = false }
            failureWatch.noAnswer()
            lastError = error.localizedDescription
        }
    }

    private func record(_ s: PrinterSnapshot) {
        let now = Date()
        if let last = history.last, now.timeIntervalSince(last.time) < 1 { return }
        history.append(TempSample(time: now, nozzle: s.nozzle?.temperature, bed: s.bed?.temperature, chamber: s.chamber))
        let cutoff = now.addingTimeInterval(-historySpan - 5)   // a little extra so the line reaches the left edge
        if let first = history.firstIndex(where: { $0.time >= cutoff }), first > 0 { history.removeFirst(first) }
    }

    @ObservationIgnored private var lastCameraRefresh = Date.distantPast

    /// Asks the printer for its camera again (on Elegoo's firmware this switches it back on, as after a printer
    /// restart). At most every 20 s.
    func refreshCamera() async -> (URL?, URL?) {
        if let client, Date().timeIntervalSince(lastCameraRefresh) > 20 {
            lastCameraRefresh = Date()
            if let cam = try? await client.webcam() {
                cameraStream = cam.stream
                cameraSnapshot = cam.snapshot
            }
        }
        return (cameraStream, cameraSnapshot)
    }

    // MARK: Job alerts

    struct JobEvent: Equatable {
        let title: String
        let detail: String
        let state: JobState
    }

    /// Says when a print ends or pauses: a banner in the app, and a notification (shown even with the app open).
    private func noticeJobChange(_ s: PrinterSnapshot) {
        defer { lastState = s.state }
        guard let was = lastState, was != s.state, was.isActive || s.state == .paused else { return }
        let name = s.filename.isEmpty ? "The print" : (s.filename as NSString).lastPathComponent
        let event: JobEvent? = switch s.state {
        case .complete: JobEvent(title: "Print finished", detail: name, state: s.state)
        case .error: JobEvent(title: "Print failed", detail: s.message.isEmpty ? name : "\(name): \(s.message)", state: s.state)
        case .cancelled: JobEvent(title: "Print cancelled", detail: name, state: s.state)
        case .paused where failureWatch.alert?.paused == true:
            JobEvent(title: "Paused by failure detection", detail: "\(name): it looks like the print failed. Check the camera.", state: s.state)
        case .paused: JobEvent(title: "Print paused", detail: s.message.isEmpty ? name : "\(name): \(s.message)", state: s.state)
        default: nil
        }
        guard let event else { return }
        // Failure detection's own banner (with the picture) and notification already say why it paused.
        let byWatch = s.state == .paused && failureWatch.alert?.paused == true
        if !byWatch { jobEvent = event }
        jobAlert = event
        if byWatch { return }   // it has sounded the alarm already
        // A chime when it finished, the alarm when it failed or stopped (system sounds; they follow the ring switch).
        AudioServicesPlaySystemSound(event.state == .complete ? 1025 : 1005)
        if event.state != .paused { Task { await loadHistory() } }
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.detail
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "job", content: content, trigger: nil))
    }

    // MARK: Files

    func refreshFiles(quietly: Bool = false) async {
        guard let client, !(quietly && filesLoading) else { return }
        filesLoading = !quietly || filesLoading
        filesFetching = true
        defer { filesLoading = false; filesFetching = false; lastFilesRefresh = Date() }
        if let f = try? await client.files(), f != files { files = f }
        if snapshot?.state.isActive != true { ThumbnailLoader.shared.retryMissing() }   // Elegoo's 500s while busy
    }

    /// Lifetime print time: the firmware's earlier count plus Klipper's total; `nil` until either is known. On Elegoo's
    /// firmware, which doesn't report its count over the network, the count last read through COSMOS.
    var lifetimePrintTime: Double? {
        if kind == .sdcp { return earlierPrintTime > 0 ? earlierPrintTime : nil }
        guard totals != nil || earlierPrintTime > 0 else { return nil }
        return earlierPrintTime + (totals?.printTime ?? 0)
    }

    func loadHistory() async {
        guard let client else { return }
        async let list = try? client.history(limit: 50)
        async let t = try? client.historyTotals()
        async let before = try? client.earlierPrintTime()
        if let l = await list { jobs = l }
        if let t = await t { totals = t }
        if let b = await before ?? nil, b > 0 {
            earlierPrintTime = b
            UserDefaults.standard.set(b, forKey: "PDEarlierPrintTime")
        }
    }

    func deleteFile(_ path: String) {
        run { try await $0.deleteFile(path) }
        files.removeAll { $0.path == path }
        Task { await refreshFiles() }
    }

    func renameFile(_ path: String, to newName: String) {
        var name = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return }
        if !name.lowercased().hasSuffix(".gcode") { name += ".gcode" }
        let folder = (path as NSString).deletingLastPathComponent
        let dest = folder.isEmpty ? name : folder + "/" + name
        guard dest != path else { return }
        run { try await $0.moveFile(path, to: dest) }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await refreshFiles()
        }
    }

    /// How far the upload has got, 0…1.
    private(set) var uploadProgress: Double = 0

    /// Sends a G-code file from the phone to the printer (and starts it, if asked, with the print options).
    func upload(_ url: URL, startPrint: Bool) {
        guard let client, uploading == nil else { return }
        let name = url.lastPathComponent
        uploading = name
        uploadProgress = 0
        let options = printOptions
        Task {
            do {
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                try await client.upload(data, name: name, startPrint: startPrint, options: options) { p in
                    Task { @MainActor in self.uploadProgress = p }
                }
            } catch {
                actionError = error.localizedDescription
            }
            uploading = nil
            await refreshFiles()
            await poll()
        }
    }

    func loadBedMesh() async {
        guard let client, objects.hasBedMesh, !meshLoading else { return }
        meshLoading = true
        defer { meshLoading = false }
        do {
            if let m = try await client.bedMesh() {
                bedMesh = m
                meshError = nil
                if kind == .sdcp {   // kept, for when the helper can't be reached
                    let when = Date().formatted(date: .abbreviated, time: .shortened)
                    meshOrigin = "From the mesh helper, " + when
                    UserDefaults.standard.set(BedMeshText.json(m), forKey: "PDLastMesh")
                    UserDefaults.standard.set(when, forKey: "PDLastMeshDate")
                } else { meshOrigin = nil }
                return
            }
            meshError = nil
        } catch { meshError = error.localizedDescription }
        guard kind == .sdcp else { return }
        // As the iPad app: the helper, else a pasted mesh, else the last one fetched.
        if let p = pastedMesh {
            bedMesh = p
            meshOrigin = "Pasted " + (UserDefaults.standard.string(forKey: "PDPastedMeshDate") ?? "")
        } else if let last = UserDefaults.standard.string(forKey: "PDLastMesh").flatMap(BedMeshText.parse) {
            bedMesh = last
            meshOrigin = "Last fetched " + (UserDefaults.standard.string(forKey: "PDLastMeshDate") ?? "")
        }
    }

    /// A made-up mesh, to see how the page works.
    func showDemoMesh() {
        bedMesh = BedMeshText.demo
        meshOrigin = "Demo mesh (not your printer's)"
    }
    /// Why the mesh helper couldn't be read (Elegoo firmware).
    private(set) var meshError: String?

    /// A mesh pasted by hand: a Klipper [bed_mesh] block, BED_MESH_OUTPUT, or JSON. Returns false if it isn't one.
    func pasteMesh(_ text: String) -> Bool {
        guard let m = BedMeshText.parse(text) else { return false }
        pastedMesh = m
        bedMesh = m
        let when = Date().formatted(date: .abbreviated, time: .shortened)
        meshOrigin = "Pasted " + when
        UserDefaults.standard.set(text, forKey: "PDPastedMesh")
        UserDefaults.standard.set(when, forKey: "PDPastedMeshDate")
        return true
    }

    func loadMetadata(_ path: String) {
        guard let client, !metadataRequested.contains(path) else { return }
        metadataRequested.insert(path)
        Task {
            if let m = try? await client.metadata(for: path) { metadata[path] = m }
            else { metadataRequested.remove(path) }   // not scanned yet: ask again later
        }
    }

    func thumbnailURL(for path: String) -> URL? {
        guard let client, let rel = metadata[path]?.thumbnails.last else { return nil }
        if rel.hasPrefix("http") { return client.imageURL(rel) }
        let folder = (path as NSString).deletingLastPathComponent
        return client.fileURL(folder.isEmpty ? rel : folder + "/" + rel)
    }

    /// The G-code file itself, once its details are in: its header has the slicer's picture, for when the printer
    /// has none (Elegoo's firmware only keeps pictures of files it has printed).
    func pictureFallback(for path: String) -> URL? {
        guard let client, metadata[path] != nil else { return nil }
        return client.fileURL(path)
    }

    /// Names a file's picture in the phone's cache: the printer, the file and its size (a re-upload replaces it).
    func pictureKey(_ path: String) -> String? {
        guard let host = client?.host else { return nil }
        let size = files.first { $0.path == path }?.size ?? 0
        return "\(host)|\(path)|\(size)|\(metadata[path]?.thumbnails.last ?? "-")"
    }

    /// Seconds left for the running job, or nil when there's nothing to estimate.
    var remaining: Double? {
        guard let s = snapshot, s.state.isActive else { return nil }
        return estimatedRemaining(elapsed: s.printDuration, progress: s.progress,
                                  slicerTotal: metadata[s.filename]?.estimatedTime)
    }

    // MARK: Commands

    /// Runs a printer command, showing its error (if any) as an alert, then polls at once so the screen catches up.
    func run(_ what: @escaping @Sendable (any PrinterClient) async throws -> Void) {
        guard let client else { return }
        actionRunning = true
        Task {
            do { try await what(client) } catch { actionError = error.localizedDescription }
            actionRunning = false
            await poll()
        }
    }

    func pause() { run { try await $0.pause() } }
    func resume() { run { try await $0.resume() } }
    func cancel() { run { try await $0.cancel() } }
    func startPrint(_ path: String) {
        let o = printOptions
        run { try await $0.startPrint(path, options: o) }
    }
    func setNozzle(_ c: Int) { run { try await $0.setNozzleTarget(c) } }
    func setBed(_ c: Int) { run { try await $0.setBedTarget(c) } }
    func setSpeed(_ pct: Int) { run { try await $0.setSpeedPercent(pct) } }
    func setPartFan(_ v: Double) { run { try await $0.setPartFan(v) } }
    func setFan(_ name: String, _ v: Double) { run { try await $0.setGenericFan(name, v) } }
    func jog(_ axis: String, _ mm: Double) { run { try await $0.jog(axis, mm) } }
    func home(_ axes: String = "") { run { try await $0.home(axes) } }
    func adjustZOffset(_ mm: Double) {
        let busy = state.isActive
        run { try await $0.adjustZOffset(mm, moveNow: busy) }
    }
    func motorsOff() { run { try await $0.motorsOff() } }
    func firmwareRestart() { run { try await $0.firmwareRestart() } }
    func preheat(nozzle: Int, bed: Int) {
        run {
            try await $0.setNozzleTarget(nozzle)
            try await $0.setBedTarget(bed)
        }
    }
    func coolDown() { preheat(nozzle: 0, bed: 0) }

    func setLight(_ on: Bool) {
        let o = objects
        run { try await $0.setLight(o, on: on) }
    }
}
#endif
