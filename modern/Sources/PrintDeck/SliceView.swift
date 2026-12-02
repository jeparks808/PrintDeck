#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import PrintDeckCore

/// The Slice page: a model on the Centauri's plate, ElegooSlicer's presets and every CuraEngine setting, sliced on
/// the phone; then a toolpath preview and Print plate / Upload only.
struct SliceView: View {
    @Environment(PrinterStore.self) private var store
    @State private var tab = 0

    var body: some View {
        let s = store.slice
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Prepare").tag(0)
                Text("Preview").tag(1)
                Text("Check").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            switch tab {
            case 0: SlicePrepare()
            case 1: SlicePreview()
            default: SliceCheckView()
            }
            SliceBar(showPreview: { tab = 1 })
        }
        .navigationTitle("Slice")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't slice", isPresented: Binding(get: { s.error != nil }, set: { if !$0 { s.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(s.error ?? "") }
        .onAppear(perform: consumePending)
        .onChange(of: store.pendingSlice) { consumePending() }
    }

    private func consumePending() {
        if let u = store.pendingSlice { store.pendingSlice = nil; store.slice.load(u); tab = 0 }
    }
}

// MARK: - Bottom bar: Slice plate, progress, totals, Print / Upload

private struct SliceBar: View {
    @Environment(PrinterStore.self) private var store
    let showPreview: () -> Void
    @State private var confirmPrint = false

    var body: some View {
        let s = store.slice
        VStack(spacing: 8) {
            if let p = s.progress {
                HStack {
                    ProgressView(value: p.fraction)
                    Button("Stop", role: .destructive) { s.stop() }.buttonStyle(.bordered).controlSize(.small)
                }
                Text(p.phase).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if let r = s.result {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(formatDuration(r.seconds)) · \(String(format: "%.2f m", r.filamentMM / 1000)) · \(String(format: "%.0f g", r.grams))")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                        Text("\(r.layers) layers · sliced in \(String(format: "%.1f s", r.sliceTime))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if s.isStale {
                        Label("Out of date", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(.yellow)
                    }
                }
            }
            HStack {
                Button {
                    s.slice(printer: store.slicePrinter)
                } label: {
                    Label(s.result == nil || s.isStale ? "Slice plate" : "Slice again", systemImage: "square.3.layers.3d")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(s.slicing || !(s.model?.fits ?? false))
                if let r = s.result, !s.isStale {
                    Menu {
                        Button("Upload only", systemImage: "arrow.up.doc") { upload(r, start: false) }
                        ShareLink(item: r.file) { Label("Share G-code", systemImage: "square.and.arrow.up") }
                        Button("Preview", systemImage: "eye", action: showPreview)
                    } label: {
                        Label("Print plate", systemImage: "printer.fill").frame(maxWidth: .infinity)
                    } primaryAction: {
                        confirmPrint = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.uploading != nil || store.client == nil)
                }
            }
            .controlSize(.large)
            if let u = store.uploading {
                Text("Sending \(u)…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(white: 0.11))
        .confirmationDialog("Print this plate?", isPresented: $confirmPrint, titleVisibility: .visible) {
            Button("Print") { if let r = s.result { upload(r, start: true) } }
        } message: {
            Text(store.state.isActive ? "The printer is busy; the file will be uploaded but may not start."
                 : "Uploads \(s.result?.name ?? "the G-code") and starts printing.")
        }
    }

    private func upload(_ r: SliceResult, start: Bool) {
        // Upload under the ElegooSlicer-style name.
        let named = Slicer.workDirectory.appendingPathComponent(r.name)
        if named != r.file {
            try? FileManager.default.removeItem(at: named)
            try? FileManager.default.copyItem(at: r.file, to: named)
        }
        store.upload(FileManager.default.fileExists(atPath: named.path) ? named : r.file, startPrint: start)
    }
}

func formatDuration(_ s: Double) -> String {
    let m = Int((s / 60).rounded())
    return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(max(1, m)) min"
}

// MARK: - Prepare

private struct SlicePrepare: View {
    @Environment(PrinterStore.self) private var store
    @State private var picking = false
    @State private var editor: String?
    @State private var flushing = false
    @State private var presetName = ""

    var body: some View {
        let s = store.slice
        let _ = s.revision
        List {
            Section("Model") {
                if let m = s.model { ModelRow(model: m, image: s.preview) }
                Button("Choose model…", systemImage: "cube") { picking = true }
            }
            if let m = s.model {
                Section("Placement") { placement(m) }
            }
            Section {
                presetRow("printer", "Printer", "printer")
                presetRow("filament", "Filament", "drop.fill")
                presetRow("process", "Process", "slider.horizontal.3")
            } header: { Text("Presets") } footer: { Text(SliceProfiles.summary) }
            slotsSection
        }
        .sheet(isPresented: $picking) { ModelPicker() }
        .sheet(item: Binding(get: { editor.map(EditorID.init) }, set: { editor = $0?.id })) { e in
            NavigationStack { SettingsEditor(editor: e.id) }
        }
        .sheet(isPresented: $flushing) { NavigationStack { FlushEditor() } }
        .alert("Save \(store.slice.presetToSave ?? "") preset", isPresented: Binding(get: { store.slice.presetToSave != nil },
                                                                                  set: { if !$0 { store.slice.presetToSave = nil } })) {
            TextField("Name", text: $presetName)
            Button("Save") {
                if let e = store.slice.presetToSave { let n = presetName; store.slice.edit { SliceProfiles.saveUserPreset(n, editor: e) } }
                presetName = ""
            }
            Button("Cancel", role: .cancel) { presetName = "" }
        } message: { Text("Saves the current settings under a name of your own, on this iPhone.") }
    }

    @ViewBuilder private func placement(_ m: SliceModel) -> some View {
        let s = store.slice
        HStack {
            Button { s.place { $0.rotZ += 90 } } label: { Label("Turn", systemImage: "rotate.right") }
            Spacer()
            Button { s.place { $0.quarterX += 1 } } label: { Label("Tip forward", systemImage: "arrow.turn.right.down") }
            Spacer()
            Button { s.place { $0.quarterY += 1 } } label: { Label("Tip sideways", systemImage: "arrow.turn.down.right") }
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.subheadline)
        HStack {
            Text("Scale")
            Spacer()
            Text("\(Int((m.scale * 100).rounded())) %").monospacedDigit()
            Stepper("", value: Binding(get: { Double(m.scale * 100) },
                                       set: { v in s.place { $0.scale = Float(v / 100) } }),
                    in: 1...10000, step: 5)
                .labelsHidden()
        }
        HStack {
            Text("Rotation")
            Spacer()
            Text("\(Int(m.rotZ.rounded()))°").monospacedDigit()
            Stepper("", value: Binding(get: { Double(m.rotZ) }, set: { v in s.place { $0.rotZ = Float(v) } }), step: 15)
                .labelsHidden()
        }
        Button("Reset placement", systemImage: "arrow.counterclockwise") { s.resetPlacement() }
            .disabled(m.quarterX == 0 && m.quarterY == 0 && m.rotZ == 0 && m.scale == 1)
    }

    private func presetRow(_ e: String, _ title: String, _ icon: String) -> some View {
        let s = store.slice
        let edited = SliceProfiles.isEdited(e)
        return HStack {
            Menu {
                PresetMenu(editor: e)
            } label: {
                HStack {
                    Label(title, systemImage: icon).foregroundStyle(.primary)
                    Spacer()
                    Text((SliceProfiles.selectedTitle(e) ?? "Custom") + (edited ? " (modified)" : ""))
                        .foregroundStyle(edited ? .orange : .secondary).lineLimit(1)
                }
            }
            Button { editor = e } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit \(title) settings")
        }
        .id("\(e)-\(s.revision)")
    }

    @ViewBuilder private var slotsSection: some View {
        let s = store.slice
        let lanes = store.snapshot?.lanes ?? []
        Section {
            ForEach(0..<FilamentSlots.count, id: \.self) { i in SlotRow(index: i) }
            if !lanes.isEmpty {
                Button("From CANVAS", systemImage: "square.and.arrow.down.on.square") {
                    s.edit {
                        let before = FilamentSlots.activeSlot
                        _ = FilamentSlots.fill(from: lanes)
                        if let cur = store.snapshot?.currentLane, let lane = lanes.first(where: { $0.name == cur }),
                           lane.number - 1 != before {
                            FilamentSlots.setActiveSlot(lane.number - 1)
                        }
                    }
                }
            }
            Button("Flushing volumes…", systemImage: "drop.triangle") { flushing = true }
        } header: {
            Text("Filament slots")
        } footer: {
            Text("The model prints with the slot marked Print. Its filament is the Filament preset above.")
        }
    }
}

private struct EditorID: Identifiable { let id: String }

private struct ModelRow: View {
    let model: SliceModel
    let image: UIImage?
    var body: some View {
        let sz = model.size
        HStack(spacing: 12) {
            Group {
                if let image { Image(uiImage: image).resizable().interpolation(.medium) }
                else { Color(white: 0.15) }
            }
            .frame(width: 84, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(model.name).font(.headline).lineLimit(2)
                Text(String(format: "%.1f × %.1f × %.1f mm", sz.x, sz.y, sz.z))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(model.fits ? Color.secondary : Color.red)
                if !model.fits {
                    Text("Too big for the 256 mm bed").font(.caption.weight(.semibold)).foregroundStyle(.red)
                }
                Text("\(model.triangleCount.formatted()) triangles").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The presets for one editor: stock profiles, the user's own, Save as…, delete.
private struct PresetMenu: View {
    @Environment(PrinterStore.self) private var store
    let editor: String

    var body: some View {
        let s = store.slice
        let stock: [SliceProfiles.Profile] = switch editor {
        case "printer": SliceProfiles.printers
        case "filament": SliceProfiles.filaments(for: SliceProfiles.currentPrinter?["name"] as? String)
        default: SliceProfiles.processes(for: SliceProfiles.currentPrinter?["name"] as? String)
        }
        let mine = SliceProfiles.userPresets(editor)
        if !mine.isEmpty {
            Section("My presets") {
                ForEach(mine.indices, id: \.self) { i in
                    Button(mine[i]["name"] as? String ?? "") {
                        s.edit { SliceProfiles.applyUserPreset(mine[i]); if editor == "filament" { FilamentSlots.syncActiveFromSettings() } }
                    }
                }
            }
        }
        Section(editor == "filament" ? "ElegooSlicer filaments" : "ElegooSlicer") {
            ForEach(stock.indices, id: \.self) { i in
                Button(stock[i]["title"] as? String ?? stock[i]["name"] as? String ?? "") {
                    s.edit {
                        switch editor {
                        case "printer": SliceProfiles.applyPrinter(stock[i])
                        case "filament": SliceProfiles.applyFilament(stock[i]); FilamentSlots.syncActiveFromSettings()
                        default: SliceProfiles.applyProcess(stock[i])
                        }
                    }
                }
            }
        }
        Section {
            Button("Save as…", systemImage: "square.and.arrow.down") { store.slice.presetToSave = editor }
            if SliceProfiles.isUser(editor), let name = SliceProfiles.selectedTitle(editor),
               let p = mine.first(where: { $0["name"] as? String == name }) {
                Button("Delete “\(name)”", systemImage: "trash", role: .destructive) { s.edit { SliceProfiles.deleteUserPreset(p) } }
            }
        }
    }
}

private struct SlotRow: View {
    @Environment(PrinterStore.self) private var store
    let index: Int
    var body: some View {
        let s = store.slice
        let _ = s.revision
        let slot = FilamentSlots.slot(index)
        let active = FilamentSlots.activeSlot == index
        let hex = slot["color"] as? String ?? "#888888"
        HStack(spacing: 12) {
            Text("\(index + 1)").font(.caption.weight(.bold)).frame(width: 22, height: 22)
                .background(Circle().fill(Color(hex: hex) ?? .gray))
                .foregroundStyle(FilamentSlots.rgb(hex) & 0xFF00 > 0x8000 ? .black : .white)
            VStack(alignment: .leading, spacing: 1) {
                Text(slot["title"] as? String ?? "Filament").lineLimit(1)
                Text("\(slot["type"] as? String ?? "") · \(slot["nozzleTemp"] as? Int ?? 0) °C")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ColorPicker("", selection: Binding(get: { Color(hex: hex) ?? .gray }, set: { c in
                s.edit { FilamentSlots.setSlot(index, ["color": c.hexString]) }
            }), supportsOpacity: false).labelsHidden()
            if active {
                Text("Print").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(.orange)).foregroundStyle(.black)
            } else {
                Button("Use") { s.edit { FilamentSlots.setActiveSlot(index) } }.buttonStyle(.bordered).controlSize(.small)
            }
        }
        .contextMenu {
            let printer = SliceProfiles.currentPrinter?["name"] as? String
            ForEach(SliceProfiles.userPresets("filament").indices, id: \.self) { i in
                let p = SliceProfiles.userPresets("filament")[i]
                Button(p["name"] as? String ?? "") { s.edit { FilamentSlots.assign(p, user: true, to: index) } }
            }
            ForEach(SliceProfiles.filaments(for: printer).indices, id: \.self) { i in
                let p = SliceProfiles.filaments(for: printer)[i]
                Button(p["title"] as? String ?? p["name"] as? String ?? "") { s.edit { FilamentSlots.assign(p, user: false, to: index) } }
            }
        }
    }
}

extension Color {
    /// "#RRGGBB".
    var hexString: String {
        let c = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func h(_ x: CGFloat) -> Int { Int((max(0, min(1, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", h(r), h(g), h(b))
    }
}

// MARK: - Flushing volumes

private struct FlushEditor: View {
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = store.slice
        let _ = s.revision
        let n = FilamentSlots.count
        List {
            Section {
                Toggle("Calculate from colours", isOn: Binding(get: { FilamentSlots.autoFlush },
                                                              set: { v in s.edit { FilamentSlots.autoFlush = v } }))
                Button("Calculate now", systemImage: "wand.and.stars") { s.edit { FilamentSlots.recalculateFlush() } }
                Stepper("Multiplier \(String(format: "%.1f", FilamentSlots.flushMultiplier))",
                        value: Binding(get: { FilamentSlots.flushMultiplier }, set: { v in s.edit { FilamentSlots.flushMultiplier = v } }),
                        in: 0...3, step: 0.1)
            } footer: {
                Text("Purge in mm³ when changing from one slot (row) to another (column), as ElegooSlicer sets it.")
            }
            Section("From → to") {
                ForEach(0..<n, id: \.self) { a in
                    ForEach(0..<n, id: \.self) { b in
                        if a != b {
                            HStack {
                                dot(a); Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary); dot(b)
                                Spacer()
                                TextField("mm³", value: Binding(get: { FilamentSlots.flush(from: a, to: b) },
                                                                set: { v in s.edit { FilamentSlots.setFlush(v, from: a, to: b) } }),
                                          format: .number.precision(.fractionLength(0)))
                                    .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 70)
                                Text("mm³").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Flushing volumes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }

    private func dot(_ i: Int) -> some View {
        let hex = FilamentSlots.slot(i)["color"] as? String ?? "#888888"
        return Text("\(i + 1)").font(.caption2.weight(.bold)).frame(width: 20, height: 20)
            .background(Circle().fill(Color(hex: hex) ?? .gray))
            .foregroundStyle(FilamentSlots.rgb(hex) & 0xFF00 > 0x8000 ? .black : .white)
    }
}

// MARK: - Settings editors

private struct SettingsEditor: View {
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let editor: String
    @AppStorage("PDSliceAdvanced") private var advanced = false
    @State private var tab = ""

    var body: some View {
        let s = store.slice
        let _ = s.revision
        let tabs = SliceSettings.tabs(editor)
        let current = tabs.contains(tab) ? tab : (tabs.first ?? "")
        List {
            if tabs.count > 1 {
                Picker("", selection: Binding(get: { current }, set: { tab = $0 })) {
                    ForEach(tabs, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            ForEach(SliceSettings.sections(editor, tab: current, advanced: advanced)) { sec in
                Section(sec.title) {
                    ForEach(sec.rows.filter { SliceSettings.applies($0) }) { r in SettingRow(row: r) }
                }
            }
        }
        .navigationTitle(SliceProfiles.selectedTitle(editor) ?? editor.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Toggle("Advanced", isOn: $advanced).toggleStyle(.button)
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

private struct SettingRow: View {
    @Environment(PrinterStore.self) private var store
    let row: SliceRow

    var body: some View {
        let s = store.slice
        let v = SliceSettings.current[row.key]
        VStack(alignment: .leading, spacing: 4) {
            switch row.kind {
            case .toggle:
                Toggle(row.title, isOn: Binding(get: { (v?.double ?? 0) != 0 }, set: { s.set(.number($0 ? 1 : 0), for: row.key) }))
            case .choice(let options, let values):
                Picker(row.title, selection: Binding(
                    get: { values.firstIndex(where: { $0 == v || ($0.string == nil && v?.string == nil && abs($0.double - (v?.double ?? .nan)) < 1e-6) }) ?? -1 },
                    set: { i in if values.indices.contains(i) { s.set(values[i], for: row.key) } })) {
                    if !values.contains(where: { $0 == v }) && v?.string == nil && !values.contains(where: { abs($0.double - (v?.double ?? .nan)) < 1e-6 }) {
                        Text(SliceSettings.display(row)).tag(-1)
                    }
                    ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
                }
            case .slider(let lo, let hi, let step, _):
                HStack {
                    Text(row.title)
                    Spacer()
                    Text(SliceSettings.display(row)).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { v?.double ?? lo }, set: { s.set(.number($0), for: row.key) }), in: lo...hi, step: step)
            case .number(let lo, let hi, let step, let unit, let dec):
                HStack {
                    Text(row.title)
                    Spacer()
                    TextField("", value: Binding(get: { v?.double ?? 0 }, set: { s.set(.number(min(hi, max(lo, $0))), for: row.key) }),
                              format: .number.precision(.fractionLength(0...max(dec, 2))))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80).monospacedDigit()
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                    Stepper("", value: Binding(get: { v?.double ?? 0 }, set: { s.set(.number(min(hi, max(lo, $0))), for: row.key) }),
                            in: lo...hi, step: step)
                        .labelsHidden()
                }
            }
            if let h = row.hint { Text(h).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Model picker

private struct ModelPicker: View {
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var files: [URL] = []

    var body: some View {
        let s = store.slice
        NavigationStack {
            List {
                Section("Test shapes") {
                    ForEach(SliceModel.builtinNames, id: \.self) { n in
                        Button(n) { s.useBuiltin(n); dismiss() }
                    }
                }
                Section {
                    ForEach(files, id: \.self) { u in
                        Button { s.load(u); dismiss() } label: {
                            VStack(alignment: .leading) {
                                Text(u.deletingPathExtension().lastPathComponent)
                                Text(fileInfo(u)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in for i in idx { s.delete(files[i]) }; files = s.modelFiles }
                    Button("From Files…", systemImage: "folder") { importing = true }
                } header: { Text("On this iPhone") } footer: {
                    Text("Designs sent from Design, and STL or OBJ files opened in PrintDeck. Swipe to delete.")
                }
                Section("Handy models") {
                    ForEach(DesignModel.handyModels, id: \.url) { h in
                        Button { s.load(h.url); dismiss() } label: {
                            VStack(alignment: .leading) {
                                Text(h.url.deletingPathExtension().lastPathComponent)
                                Text(h.note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .onAppear { files = s.modelFiles }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [UTType(filenameExtension: "stl") ?? .data, UTType(filenameExtension: "obj") ?? .data]) { r in
                if case .success(let u) = r { s.load(u); dismiss() }
            }
        }
    }

    private func fileInfo(_ u: URL) -> String {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
        let date = v?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return "\(size) · \(date)"
    }
}

// MARK: - Preview

private struct SlicePreview: View {
    @Environment(PrinterStore.self) private var store
    @AppStorage("PDToolpathColoring") private var coloring: ToolpathColoring = .filament
    @State private var layer: Double = 0
    @State private var reset = 0

    var body: some View {
        let s = store.slice
        ZStack {
            Color(white: 0.08)
            if let tp = s.toolpath, tp.layerCount > 0 {
                VStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        ToolpathScene(toolpath: tp, coloring: coloring, ranges: ranges(tp), resetToken: reset)
                        Menu {
                            Picker("Colour by", selection: $coloring) {
                                ForEach(ToolpathColoring.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Button("Reset view", systemImage: "arrow.counterclockwise") { reset += 1 }
                        } label: {
                            Image(systemName: "paintpalette").padding(10).background(.ultraThinMaterial, in: Circle())
                        }
                        .padding(10)
                        if s.isStale {
                            Label("Settings changed since this slice", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold)).foregroundStyle(.yellow)
                                .padding(8).background(.ultraThinMaterial, in: Capsule())
                                .padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    let n = shown(tp)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Layer \(n) of \(tp.layerCount) · Z \(String(format: "%.2f", tp.layerZ[n - 1])) mm")
                            .font(.subheadline.monospacedDigit())
                        Slider(value: Binding(get: { Double(n) }, set: { layer = $0 }), in: 1...Double(max(2, tp.layerCount)), step: 1)
                    }
                    .padding(.horizontal).padding(.top, 8)
                }
                .onChange(of: tp.layerCount, initial: true) { _, c in layer = Double(c) }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "square.3.layers.3d").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text(s.slicing ? "Slicing…" : "Slice the plate to see its toolpath here.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func shown(_ tp: Toolpath) -> Int { max(1, min(tp.layerCount, Int(layer.rounded()))) }

    private func ranges(_ tp: Toolpath) -> ToolpathRanges {
        let n = shown(tp)
        return ToolpathRanges(printedEnd: tp.layerStart[n - 1], highlightEnd: tp.layerStart[n], nozzleAt: nil)
    }
}

// MARK: - Dashboard card

/// The dashboard's card: opens Slice, and shows a slice in progress.
struct SliceCard: View {
    @Environment(PrinterStore.self) private var store
    var body: some View {
        let s = store.slice
        Card {
            NavigationLink(value: Route.slice) {
                HStack(spacing: 14) {
                    Image(systemName: "square.3.layers.3d").font(.system(size: 34)).foregroundStyle(.tint).frame(width: 50)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Slice").font(.headline)
                        if let p = s.progress {
                            ProgressView(value: p.fraction)
                            Text("\(s.model?.name ?? "") · \(p.phase)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        } else if let r = s.result, !s.isStale {
                            Text("\(s.model?.name ?? "") ready: \(formatDuration(r.seconds)), \(String(format: "%.0f g", r.grams))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Slice a model on the phone with ElegooSlicer's Centauri profiles, then print it.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
#endif
