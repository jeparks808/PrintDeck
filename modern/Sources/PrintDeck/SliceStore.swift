#if os(iOS)
import SwiftUI
import UIKit
import PrintDeckCore

/// The Slice page's state: the model on the plate, the slice in progress and its result. Kept by PrinterStore so
/// slicing carries on (with progress on the dashboard) while you look at other pages. Settings, presets and slots
/// live in UserDefaults (PrintDeckCore); `revision` changes whenever one of them does, so views redraw.
@Observable @MainActor
final class SliceStore {
    private(set) var model: SliceModel?
    private(set) var preview: UIImage?
    private(set) var revision = 0
    private(set) var progress: SliceProgress?
    private(set) var result: SliceResult?
    private(set) var toolpath: Toolpath?
    var error: String?
    /// The editor whose Save as… is asking for a name.
    var presetToSave: String?
    @ObservationIgnored private var cancel: SliceCancel?
    @ObservationIgnored private var signatureCache: (Int, String)?

    var slicing: Bool { progress != nil }

    init() {
        Self.setUp()
        if let name = UserDefaults.standard.string(forKey: "PDSliceModel") { restore(name) }
        if model == nil { model = SliceModel.builtin("Calibration cube") }
        renderPreview()
    }

    /// Points the core at the bundled stock profiles and gives it a PNG encoder (once).
    static func setUp() {
        guard SliceProfiles.stockURL == nil else { return }
        SliceProfiles.stockURL = Self.resource("StockProfiles", "plist")
        if SliceProfiles.state["process"] == nil { SliceProfiles.resetToDefaults() }
        Slicer.pngEncoder = { rgba, size in
            let data = Data(rgba)
            guard let provider = CGDataProvider(data: data as CFData),
                  let cg = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { return nil }
            return UIImage(cgImage: cg).pngData()
        }
    }

    /// A file from the package's resources, wherever xtool put the bundle.
    static func resource(_ name: String, _ ext: String) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: ext) { return u }
        let fm = FileManager.default
        for p in [Bundle.main.bundleURL, Bundle.main.resourceURL].compactMap({ $0 }) {
            for b in (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil)) ?? [] where b.pathExtension == "bundle" {
                for c in [b, b.appendingPathComponent("Contents/Resources")] {
                    let u = c.appendingPathComponent("\(name).\(ext)")
                    if fm.fileExists(atPath: u.path) { return u }
                }
            }
        }
        return nil
    }

    // MARK: Model

    /// STL / OBJ files in Documents/PrintDeck (Design's exports, files shared to PrintDeck), newest first.
    var modelFiles: [URL] { DesignModel.modelFiles(in: DesignFiles.root) }

    func useBuiltin(_ name: String) {
        guard let m = SliceModel.builtin(name) else { return }
        set(m, remember: "builtin:" + name)
    }

    func load(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            // Keep a copy beside the others, so it's still there next time.
            var file = url
            let dest = DesignFiles.root.appendingPathComponent(url.lastPathComponent)
            if dest.standardizedFileURL != url.standardizedFileURL {
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { file = dest }
            }
            set(try SliceModel.load(file), remember: "file:" + file.lastPathComponent)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        if model?.source == url.path { useBuiltin("Calibration cube") }
        changed()
    }

    private func restore(_ key: String) {
        if key.hasPrefix("builtin:") { model = SliceModel.builtin(String(key.dropFirst(8))) }
        else if key.hasPrefix("file:") {
            model = try? SliceModel.load(DesignFiles.root.appendingPathComponent(String(key.dropFirst(5))))
        }
    }

    private func set(_ m: SliceModel, remember: String) {
        model = m
        UserDefaults.standard.set(remember, forKey: "PDSliceModel")
        placementChanged()
    }

    // MARK: Placement

    func place(_ f: (inout SliceModel) -> Void) {
        guard var m = model else { return }
        f(&m)
        model = m
        placementChanged()
    }

    func resetPlacement() { place { $0.quarterX = 0; $0.quarterY = 0; $0.rotZ = 0; $0.scale = 1 } }

    private func placementChanged() {
        renderPreview()
        changed()
    }

    private func renderPreview() {
        guard let m = model else { preview = nil; return }
        let hex = SliceSettings.string("filamentColor")
        Task {
            let img = await Task.detached { () -> UIImage? in
                guard let px = Slicer.thumbnail(m, size: 240, hex: hex.isEmpty ? "#3C8CE6" : hex),
                      let png = Slicer.pngEncoder?(px, 240) else { return nil }
                return UIImage(data: png)
            }.value
            if model?.signature == m.signature { preview = img }
        }
    }

    // MARK: Settings

    /// Call after changing a setting, preset or slot.
    func changed() {
        revision += 1
        signatureCache = nil
    }

    func set(_ v: SliceValue, for key: String) {
        let colorBefore = SliceSettings.string("filamentColor")
        SliceSettings.set(v, for: key)
        if SliceSettings.editor(for: key) == "filament" || key == "filamentColor" { FilamentSlots.syncActiveFromSettings() }
        if SliceSettings.string("filamentColor") != colorBefore { renderPreview() }
        changed()
    }

    func edit(_ f: () -> Void) {
        let colorBefore = SliceSettings.string("filamentColor")
        f()
        if SliceSettings.string("filamentColor") != colorBefore { renderPreview() }
        changed()
    }

    /// The model, placement, settings and slots that a slice was made from; when it differs, the result is stale.
    var signature: String {
        if let (r, s) = signatureCache, r == revision { return s }
        let s = Slicer.signature(model)
        signatureCache = (revision, s)
        return s
    }
    var isStale: Bool { result.map { $0.signature != signature } ?? false }

    // MARK: Slicing

    func slice(printer: SlicePrinter) {
        guard let m = model, !slicing else { return }
        FilamentSlots.syncActiveFromSettings()
        let settings = SliceSettings.current
        let c = SliceCancel()
        cancel = c
        error = nil
        progress = SliceProgress(fraction: 0, phase: "Preparing")
        Task {
            let r = await Task.detached {
                Result {
                    try Slicer.slice(m, settings: settings, printer: printer, cancel: c) { p in
                        Task { @MainActor in if self.cancel === c { self.progress = p } }
                    }
                }
            }.value
            guard cancel === c else { return }
            switch r {
            case .success(let res):
                progress = SliceProgress(fraction: 1, phase: "Reading the toolpath")
                let tp = await Task.detached { (try? Data(contentsOf: res.file, options: .alwaysMapped)).map { Toolpath.parse($0) } }.value
                guard cancel === c else { return }
                result = res
                toolpath = tp
            case .failure(let e):
                if !(e is CancellationError) { error = e.localizedDescription }
            }
            progress = nil
            cancel = nil
        }
    }

    func stop() {
        cancel?.cancel()
        cancel = nil
        progress = nil
    }
}

extension PrinterStore {
    /// What the slicer needs to know about this printer: COSMOS's macros and its optional fans and light.
    var slicePrinter: SlicePrinter {
        SlicePrinter(cosmos: true, auxFan: objects.auxFan, chamberFan: objects.caseFan, caseLed: objects.caseLed)
    }
}
#endif
