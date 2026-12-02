import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The app talks to two kinds of printer through one interface:
// - COSMOS (Klipper + Moonraker) and any other Moonraker printer: `MoonrakerClient`.
// - Elegoo's own firmware, stock or OpenCentauri (SDCP over a websocket on port 3030): `SDCPClient`.
// `PrinterConnector.connect` finds out which one answers at an address.

public enum PrinterKind: String, Sendable, Equatable, Codable {
    case moonraker, sdcp

    public var label: String { self == .moonraker ? "Klipper (Moonraker)" : "Elegoo firmware (SDCP)" }
}

/// The choices the Centauri Carbon's own start screen offers (SDCP Cmd 128). COSMOS ignores them.
public struct PrintOptions: Sendable, Equatable, Codable {
    /// 0 = textured PEI (side A), 1 = smooth PEI (side B).
    public var plate: Int = 0
    public var timelapse = false
    /// Level the bed before printing.
    public var level = false
    public init(plate: Int = 0, timelapse: Bool = false, level: Bool = false) {
        self.plate = plate; self.timelapse = timelapse; self.level = level
    }
}

/// Everything the app asks of a printer. Commands a firmware doesn't have throw `PrinterError.unsupported`, and
/// `PrinterObjects.kind` tells the pages which ones to offer.
public protocol PrinterClient: Sendable {
    var host: String { get }
    var kind: PrinterKind { get }

    /// What this printer has (fans, light, chamber sensor, CANVAS, bed mesh…).
    func objects() async throws -> PrinterObjects
    func snapshot(_ objects: PrinterObjects) async throws -> PrinterSnapshot
    func webcam() async throws -> (stream: URL?, snapshot: URL?)
    func bedMesh() async throws -> BedMesh?

    func files() async throws -> [PrintFile]
    func metadata(for path: String) async throws -> FileMetadata
    func history(limit: Int) async throws -> [HistoryJob]
    func historyTotals() async throws -> HistoryTotals
    func earlierPrintTime() async throws -> Double?
    func deleteFile(_ path: String) async throws
    func moveFile(_ from: String, to: String) async throws
    func upload(_ data: Data, name: String, startPrint: Bool, options: PrintOptions,
                progress: (@Sendable (Double) -> Void)?) async throws
    /// A stored G-code file, for downloading it.
    func fileURL(_ path: String) -> URL
    /// A picture the printer named: a thumbnail path from file details or history (relative or a full URL).
    func imageURL(_ ref: String) -> URL?

    func pause() async throws
    func resume() async throws
    func cancel() async throws
    func startPrint(_ path: String, options: PrintOptions) async throws
    func jog(_ axis: String, _ mm: Double) async throws
    func home(_ axes: String) async throws
    func adjustZOffset(_ mm: Double, moveNow: Bool) async throws
    func motorsOff() async throws
    func firmwareRestart() async throws
    func setNozzleTarget(_ c: Int) async throws
    func setBedTarget(_ c: Int) async throws
    func setSpeedPercent(_ pct: Int) async throws
    func setPartFan(_ fraction: Double) async throws
    func setGenericFan(_ name: String, _ fraction: Double) async throws
    func setLight(_ objects: PrinterObjects, on: Bool) async throws
}

extension MoonrakerClient: PrinterClient {
    public var kind: PrinterKind { .moonraker }

    public func imageURL(_ ref: String) -> URL? {
        if ref.hasPrefix("http://") || ref.hasPrefix("https://") { return URL(string: ref) }
        return fileURL(ref)
    }

    public func upload(_ data: Data, name: String, startPrint: Bool, options: PrintOptions,
                       progress: (@Sendable (Double) -> Void)?) async throws {
        try await upload(data, name: name, startPrint: startPrint)
        progress?(1)
    }

    public func startPrint(_ path: String, options: PrintOptions) async throws { try await startPrint(path) }
}

/// "host", "host:port" or "http://host:port" → (host, port or nil).
public func splitAddress(_ address: String) -> (host: String, port: Int?)? {
    var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
    if a.isEmpty { return nil }
    if !a.contains("://") { a = "http://" + a }
    guard let u = URLComponents(string: a), let h = u.host, !h.isEmpty else { return nil }
    return (h, u.port)
}

public enum PrinterConnector {
    /// Finds out what answers at `address` and returns a client for it: Moonraker (on the given port, or 80 then
    /// 7125), else SDCP (on the given port, or 3030). Throws the first kind's error when nothing answers.
    public static func connect(_ address: String, meshHelper: String? = nil, prefer: PrinterKind? = nil) async throws -> any PrinterClient {
        guard let (host, port) = splitAddress(address) else { throw PrinterError.badAddress(address) }
        if prefer == .sdcp {   // what answered last time first: no wait for a Moonraker that isn't there
            let s = SDCPClient(host: host, port: port ?? 3030, meshHelper: meshHelper)
            if (try? await s.open()) != nil { return s }
        }
        var firstError: Error?
        let moonPorts = port.map { [$0] } ?? [80, 7125]
        for p in moonPorts {
            do {
                let c = try MoonrakerClient(address: p == 80 ? host : "\(host):\(p)", session: quickSession)
                _ = try await c.serverInfo()
                return try MoonrakerClient(address: p == 80 && port == nil ? host : "\(host):\(p)")
            } catch { if firstError == nil { firstError = error } }
        }
        do {
            let s = SDCPClient(host: host, port: port ?? 3030, meshHelper: meshHelper)
            try await s.open()
            return s
        } catch {
            throw firstError.map { _ in PrinterError.nothingAnswered(host) } ?? error
        }
    }

    /// Short timeouts for finding out what answers.
    static let quickSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 3
        c.timeoutIntervalForResource = 4
        return URLSession(configuration: c)
    }()
}
