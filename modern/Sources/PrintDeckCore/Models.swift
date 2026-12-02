import Foundation

/// What the printer is doing, from Klipper's `print_stats.state` (and Moonraker's view of Klippy).
public enum JobState: String, Sendable, Equatable {
    case standby, printing, paused, complete, cancelled, error
    /// Klippy itself isn't ready (starting, shut down or in an error state).
    case notReady
    case unknown

    public var isActive: Bool { self == .printing || self == .paused }

    public var label: String {
        switch self {
        case .standby: "Ready"
        case .printing: "Printing"
        case .paused: "Paused"
        case .complete: "Finished"
        case .cancelled: "Cancelled"
        case .error: "Error"
        case .notReady: "Not ready"
        case .unknown: "Unknown"
        }
    }
}

public struct Heater: Sendable, Equatable {
    public var temperature: Double
    public var target: Double
    public init(temperature: Double, target: Double) {
        self.temperature = temperature
        self.target = target
    }
}

/// One reading of everything the dashboard shows. Built from a Moonraker `printer.objects.query` result.
public struct PrinterSnapshot: Sendable, Equatable {
    public var state: JobState = .unknown
    /// Klipper's own message: why it's not ready, or the print_stats message.
    public var message: String = ""
    public var filename: String = ""
    /// 0...1
    public var progress: Double = 0
    /// Seconds spent printing (excludes pauses).
    public var printDuration: Double = 0
    /// Seconds since the job started, pauses included.
    public var totalDuration: Double = 0
    public var currentLayer: Int?
    public var totalLayer: Int?
    /// Millimetres of filament used so far.
    public var filamentUsed: Double = 0

    public var nozzle: Heater?
    public var bed: Heater?
    public var chamber: Double?

    /// Fan speeds, 0...1. `nil` when the printer has no such fan.
    public var partFan: Double?
    public var auxFan: Double?
    public var caseFan: Double?

    /// 1.0 = 100 %.
    public var speedFactor: Double = 1
    /// `nil` when the printer has no case light.
    public var lightOn: Bool?

    /// CANVAS (or any AFC unit) lanes in lane order; empty when the printer has none.
    public var lanes: [Lane] = []
    /// The lane feeding the toolhead, e.g. "CANVAS_2"; `nil` when none is loaded.
    public var currentLane: String?
    /// AFC's own state ("Idle", "Loading", …) and its latest message, if any.
    public var afcState: String?
    public var afcMessage: String = ""
    /// CANVAS auto-refill (SDCP printers say; `nil` when unknown).
    public var autoRefill: Bool?

    public var homedAxes: String = ""
    public var position: [Double] = []
    /// The Z offset applied on top of the G-code (Klipper's `gcode_move.homing_origin` Z), in mm.
    public var zOffset: Double?
    /// Whether any stepper motor is powered; `nil` when the printer doesn't say.
    public var motorsOn: Bool?
    /// Motor drivers reporting a fault ("X", "Y", "Z"); empty when all are fine, `nil` when the printer doesn't say
    /// (Elegoo's firmware reports them in its attributes, `DevicesStatus.{X,Y,Z}MotorStatus`, 1 = OK).
    public var motorFaults: [String]?
    /// How far the printer has read the job's file, in bytes (Klipper's `virtual_sdcard.file_position`).
    public var filePosition: Int = 0

    public init() {}
}

/// A G-code file stored on the printer.
public struct PrintFile: Sendable, Equatable, Identifiable, Hashable {
    public var path: String
    public var modified: Date
    public var size: Int64
    public var id: String { path }

    /// The file name without folders or the `.gcode` extension.
    public var displayName: String {
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".gcode") ? String(name.dropLast(6)) : name
    }

    public init(path: String, modified: Date, size: Int64) {
        self.path = path
        self.modified = modified
        self.size = size
    }
}

/// What the slicer wrote into a file's header, as Moonraker reports it. Every field is optional:
/// Moonraker only knows it once it has scanned the file.
public struct FileMetadata: Sendable, Equatable {
    public var estimatedTime: Double?
    public var filamentWeight: Double?
    public var layerCount: Int?
    public var objectHeight: Double?
    public var slicer: String?
    public var nozzleDiameter: Double?
    public var layerHeight: Double?
    public var firstLayerNozzle: Double?
    public var firstLayerBed: Double?
    /// One entry per filament the file uses (CANVAS slot / tool): colour as "#RRGGBB", type, name.
    public var filaments: [Filament] = []
    /// Thumbnail paths relative to the gcodes root, largest last.
    public var thumbnails: [String] = []
    public init() {}
}

public struct Filament: Sendable, Equatable, Hashable {
    public var color: String?
    public var type: String?
    public var name: String?
    public init(color: String?, type: String?, name: String?) {
        self.color = color
        self.type = type
        self.name = name
    }
}

/// Time left, blending the slicer's estimate with an extrapolation from progress. Slicer estimates can be far off
/// (a 2 h 18 min slice once took 3 h 41 min), so the extrapolation takes over as the print goes on.
public func estimatedRemaining(elapsed: Double, progress: Double, slicerTotal: Double?) -> Double? {
    let slicer = slicerTotal.map { max(0, $0 - elapsed) }
    guard progress >= 0.02, elapsed >= 60 else { return slicer }
    let extrapolated = elapsed * (1 - progress) / progress
    guard let slicer else { return extrapolated }
    let w = min(1, progress / 0.25)
    return (1 - w) * slicer + w * extrapolated
}

/// "2h 05m", "12m 30s", "45s".
public func formatDuration(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    if h > 0 { return String(format: "%dh %02dm", h, m) }
    if m > 0 { return String(format: "%dm %02ds", m, sec) }
    return "\(sec)s"
}

/// One filament lane of a CANVAS (Armored Turtle's AFC on COSMOS).
public struct Lane: Sendable, Equatable, Identifiable {
    public var id: String { name }
    /// AFC's lane name, e.g. "CANVAS_1".
    public var name: String
    /// 1-based slot number.
    public var number: Int
    /// The tool it's mapped to, e.g. "T0".
    public var tool: String?
    public var material: String
    /// "#RRGGBB"
    public var color: String
    public var filamentName: String
    public var vendor: String
    /// Filament is at the lane's sensors (a spool is in this slot).
    public var hasFilament: Bool
    /// Filament from this lane is in the toolhead.
    public var inToolhead: Bool
    /// AFC's words for it, e.g. "Ready", "Loaded", "Empty".
    public var status: String
    /// The spool's nozzle range in °C, when the printer says (SDCP's CANVAS does).
    public var minNozzle: Int?
    public var maxNozzle: Int?

    public init(name: String, number: Int, tool: String?, material: String, color: String, filamentName: String,
                vendor: String, hasFilament: Bool, inToolhead: Bool, status: String) {
        self.name = name; self.number = number; self.tool = tool; self.material = material; self.color = color
        self.filamentName = filamentName; self.vendor = vendor; self.hasFilament = hasFilament
        self.inToolhead = inToolhead; self.status = status
    }
}

/// A Klipper bed mesh: heights (mm) on a grid over the bed. Row 0 is the front (min Y), column 0 the left (min X).
public struct BedMesh: Sendable, Equatable {
    public var profile: String
    /// The probed points.
    public var probed: [[Double]]
    /// Klipper's interpolated mesh (what it actually applies); the probed grid when there is none.
    public var mesh: [[Double]]
    public var minX: Double, minY: Double, maxX: Double, maxY: Double

    public init(profile: String, probed: [[Double]], mesh: [[Double]], minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.profile = profile; self.probed = probed; self.mesh = mesh.isEmpty ? probed : mesh
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }

    public var lowest: Double { probed.joined().min() ?? 0 }
    public var highest: Double { probed.joined().max() ?? 0 }
    /// Highest minus lowest probed point.
    public var range: Double { highest - lowest }
    public var mean: Double {
        let all = Array(probed.joined())
        return all.isEmpty ? 0 : all.reduce(0, +) / Double(all.count)
    }

    /// Where a grid cell sits on the bed, in printer mm.
    public func position(row: Int, column: Int, in grid: [[Double]]) -> (x: Double, y: Double) {
        let rows = max(1, grid.count - 1), cols = max(1, (grid.first?.count ?? 1) - 1)
        return (minX + (maxX - minX) * Double(column) / Double(cols), minY + (maxY - minY) * Double(row) / Double(rows))
    }

    public enum Corner: String, CaseIterable, Sendable { case frontLeft = "Front left", frontRight = "Front right",
                                                           backLeft = "Back left", backRight = "Back right" }

    /// Each corner's probed height relative to the mean: positive is high (the bed is closer to the nozzle there).
    public func cornerOffsets() -> [(corner: Corner, offset: Double)] {
        guard let front = probed.first, let back = probed.last, let fl = front.first, let fr = front.last,
              let bl = back.first, let br = back.last else { return [] }
        let m = mean
        return [(.backLeft, bl - m), (.backRight, br - m), (.frontLeft, fl - m), (.frontRight, fr - m)]
    }
}

/// One finished (or stopped) job from Moonraker's print history.
public struct HistoryJob: Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var filename: String
    /// "completed", "cancelled", "error", "klippy_shutdown", "in_progress", …
    public var status: String
    public var start: Date
    public var end: Date?
    public var printDuration: Double
    public var filamentUsed: Double
    /// Whether the file is still on the printer, so it can be printed again.
    public var exists: Bool
    /// Largest thumbnail, relative to the gcodes root (the file's folder already added).
    public var thumbnail: String?

    public var displayName: String {
        let name = (filename as NSString).lastPathComponent
        return name.hasSuffix(".gcode") ? String(name.dropLast(6)) : name
    }

    public init(id: String, filename: String, status: String, start: Date, end: Date?, printDuration: Double,
                filamentUsed: Double, exists: Bool, thumbnail: String?) {
        self.id = id
        self.filename = filename
        self.status = status
        self.start = start
        self.end = end
        self.printDuration = printDuration
        self.filamentUsed = filamentUsed
        self.exists = exists
        self.thumbnail = thumbnail
    }
}

/// Moonraker's job totals.
public struct HistoryTotals: Sendable, Equatable {
    public var jobs: Int = 0
    /// Seconds spent printing (not counting heating or pauses).
    public var printTime: Double = 0
    /// mm of filament.
    public var filamentUsed: Double = 0
    public var longestPrint: Double = 0
    public init() {}
}

/// "1008h 19m", the way the printer's own screen writes it.
public func formatLifetime(_ seconds: Double) -> String {
    let m = Int(max(0, seconds) / 60)
    return "\(m / 60)h \(m % 60)m"
}
