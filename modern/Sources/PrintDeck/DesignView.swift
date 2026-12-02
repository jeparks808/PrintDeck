#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import PrintDeckCore

/// The Design page (Tinkercad-style, as on the iPad): drop shapes and library parts on the plate, size, move and
/// turn them, make some holes, and group shapes to merge the solids and cut the holes out. Designs save themselves.
/// Send to slicer writes the solids as one STL in Documents/PrintDeck.
struct DesignView: View {
    @Environment(PrinterStore.self) private var store
    @State private var tab = 0   // 0 add, 1 edit, 2 arrange
    @State private var sheet: DesignSheet?
    @State private var prompt: DesignPrompt?
    @State private var promptText = ""
    @State private var confirmDelete = false
    @State private var confirmLoose = false
    @State private var importing = false

    var body: some View {
        let m = store.design
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                CanvasHost(canvas: m.canvas).ignoresSafeArea(edges: .horizontal)
                    .overlay { DimensionLabels(labels: m.labels) { m.labelTapped($0) } }
                    .overlay(alignment: .bottomLeading) { ViewControls(canvas: m.canvas, hasSelection: !m.selection.isEmpty).padding(8) }
                    .overlay(alignment: .bottomTrailing) { ToolControls().padding(8) }
                topBar(m)
                if let r = m.readout { Text(r).font(.callout.bold()).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.7), in: Capsule()).foregroundStyle(.white).padding(.top, 92) }
                if let b = m.busy { BusyBox(text: b, progress: m.progress).padding(.top, 130) }
            }
            .disabled(m.busy != nil && m.progress == nil)
            DesignPanel(tab: $tab, sheet: $sheet, prompt: $prompt, promptText: $promptText)
                .frame(height: 250)
                .disabled(m.busy != nil)
        }
        .navigationTitle(m.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { m.undo() }.disabled(!m.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { m.redo() }.disabled(!m.canRedo)
                Menu {
                    Button("Send to slicer", systemImage: "square.and.arrow.up") {
                        if m.looseHoles > 0 { confirmLoose = true } else { m.sendToSlicer() }
                    }
                    Divider()
                    Button("New design", systemImage: "plus") { m.newDesign() }
                    Button("Open…", systemImage: "folder") { sheet = .designs }
                    Button("Duplicate this design", systemImage: "plus.square.on.square") { m.duplicateDesign() }
                    Button("Rename…", systemImage: "pencil") { promptText = m.name; prompt = .rename }
                    Button("Delete this design", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Label("Design", systemImage: "ellipsis.circle") }
            }
        }
        .onChange(of: m.selection) { _, sel in if !sel.isEmpty, tab == 0 { tab = 1 } else if sel.isEmpty, tab != 0 { tab = 0 } }
        .onAppear { consumePending() }
        .onChange(of: store.pendingModel) { consumePending() }
        .onChange(of: m.valueRequest) { _, r in
            guard let r else { return }
            m.valueRequest = nil
            switch r {
            case .size(let a): promptText = m.single.map { DesignCanvas.g($0.axisLengths[a]) } ?? ""
            case .position(let a): promptText = DesignCanvas.g(m.position(a))
            case .ruler(let a): promptText = DesignCanvas.g(m.rulerOffset(a))
            default: promptText = ""
            }
            prompt = r
        }
        .sheet(item: $sheet) { s in
            NavigationStack {
                switch s {
                case .designs: DesignList { sheet = nil }
                case .part(let type, let k): PartEditor(type: type, index: k) { sheet = nil }
                case .models: ModelPicker(importFromFiles: { sheet = nil; importing = true },
                                          download: { sheet = nil; promptText = ""; prompt = .download }) { sheet = nil }
                case .pick: PickShapes { sheet = nil }
                case .text: TextSheet { sheet = nil }
                case .ai: DesignAISheet { sheet = nil }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.modelTypes) { r in
            if case .success(let url) = r { m.importModel(url) }
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField(prompt?.placeholder ?? "", text: $promptText)
                .keyboardType(prompt?.numeric == true ? .numbersAndPunctuation : .default)
            Button(prompt?.action ?? "OK") { if let p = prompt { apply(p, m) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(prompt?.message ?? "") }
        .alert(m.alert?.title ?? "", isPresented: Binding(get: { m.alert != nil }, set: { if !$0 { m.alert = nil } })) {
            Button("OK") {}
        } message: { Text(m.alert?.message ?? "") }
        .confirmationDialog("Delete \(m.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { m.deleteDesign() }
        }
        .confirmationDialog("Loose holes", isPresented: $confirmLoose, titleVisibility: .visible) {
            Button("Send anyway") { m.sendToSlicer() }
        } message: {
            let n = m.looseHoles
            Text("\(n) hole\(n == 1 ? " isn't" : "s aren't") grouped with anything, so \(n == 1 ? "it won't" : "they won't") cut. Select a hole and the shapes it should cut, then Group.")
        }
        .sheet(item: Binding(get: { m.exported.map(ExportedFile.init) }, set: { if $0 == nil { m.exported = nil } })) { f in
            ExportDone(url: f.url, done: { m.exported = nil }, slice: {
                m.exported = nil
                store.pendingSlice = f.url
                store.navPath.append(Route.slice)
            })
                .presentationDetents([.medium])
        }
    }

    static let modelTypes: [UTType] = [UTType(filenameExtension: "stl"), UTType(filenameExtension: "obj")].compactMap { $0 } + [.data]

    private func consumePending() {
        if let u = store.pendingModel { store.pendingModel = nil; store.design.importModel(u) }
        if let n = store.pendingDesign { store.pendingDesign = nil; store.design.open(n) }
    }

    private func apply(_ p: DesignPrompt, _ m: DesignModel) {
        let t = promptText.trimmingCharacters(in: .whitespaces)
        let v = Float(t.replacingOccurrences(of: ",", with: "."))
        switch p {
        case .rename: m.rename(t)
        case .download: m.download(t)
        case .savePart: m.saveToLibrary(name: t)
        case .size(let a): if let v { m.setSize(v, axis: a) }
        case .position(let a): if let v { m.setPosition(v, axis: a) }
        case .scale(let a): if let v { m.setScale(v, axis: a) }
        case .ruler(let a): if let v { m.setRulerOffset(v, axis: a) }
        }
    }

    @ViewBuilder private func topBar(_ m: DesignModel) -> some View {
        @Bindable var m = m
        VStack(spacing: 6) {
            Picker("Tool", selection: $m.gizmo) {
                Text("Select").tag(0)
                Text("Move").tag(1)
                Text("Rotate").tag(2)
                Text("Scale").tag(3)
            }
            .pickerStyle(.segmented)
            HStack {
                Toggle(isOn: $m.multiSelect) { Label("Select more", systemImage: "checklist") }
                    .toggleStyle(.button).buttonStyle(.bordered).controlSize(.small)
                Spacer()
                if m.gizmo == 0 {   // Tinkercad's Shift and Alt, as toggles
                    Toggle(isOn: $m.uniformScale) { Text("Uniform") }
                        .toggleStyle(.button).buttonStyle(.bordered).controlSize(.small)
                    Toggle(isOn: $m.fromCentre) { Text("From centre") }
                        .toggleStyle(.button).buttonStyle(.bordered).controlSize(.small)
                }
                if m.gizmo == 2, !m.selection.isEmpty { InfoChip(text: "Rotation  " + DesignShape.rotationText(m.selected)) }
                if m.gizmo == 3 { InfoChip(text: scaleText(m)) }
                Spacer()
                Menu {
                    Picker("Snap", selection: $m.snap) {
                        ForEach([Float(0.1), 0.5, 1, 5], id: \.self) { Text("\(DesignCanvas.g($0)) mm").tag($0) }
                    }
                } label: { Label("Snap \(DesignCanvas.g(m.snap))", systemImage: "ruler").font(.caption) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(8)
    }

    private func scaleText(_ m: DesignModel) -> String {
        _ = m.revision
        guard let p = m.canvas.scalePercent() else { return "Select one shape to scale it" }
        return "X \(DesignCanvas.g(p.x)) %  Y \(DesignCanvas.g(p.y)) %  Z \(DesignCanvas.g(p.z)) %" + (m.uniformScale ? "  ·  uniform" : "")
    }
}

/// The sizes beside the selection while dragging a Select handle.
private struct DimensionLabels: View {
    let labels: [CanvasLabel]
    var tapped: (Int) -> Void = { _ in }
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(labels) { l in
                Text(l.text)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(l.hot ? Color.white : Color.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.black)
                    .overlay { if l.hot { RoundedRectangle(cornerRadius: 4).stroke(Color.orange, lineWidth: 1.5) } }
                    .padding(6)
                    .contentShape(Rectangle())
                    .onTapGesture { tapped(l.id) }
                    .allowsHitTesting(l.tappable)
                    .position(l.point)
            }
        }
    }
}

/// Tinkercad's tools down the canvas's right edge: workplane, ruler, align, mirror, show all.
private struct ToolControls: View {
    @Environment(PrinterStore.self) private var store
    var body: some View {
        let m = store.design
        VStack(spacing: 8) {
            Menu {
                Button("Put it on a face…", systemImage: "square.on.square") { m.tool = .workplane }
                if m.hasWorkplane { Button("Back to the plate", systemImage: "arrow.uturn.backward") { m.clearWorkplane() } }
            } label: { round("square.grid.3x3.topleft.filled", on: m.tool == .workplane || m.hasWorkplane) }
                .accessibilityLabel("Workplane")
            Menu {
                Button("Place the ruler…", systemImage: "ruler") { m.tool = .ruler }
                if m.hasRuler { Button("Put the ruler away", systemImage: "xmark") { m.putRulerAway() } }
            } label: { round("ruler", on: m.tool == .ruler || m.hasRuler) }
                .accessibilityLabel("Ruler")
            Button { m.tool = m.tool == .align ? .none : .align } label: { round("align.horizontal.left", on: m.tool == .align) }
                .disabled(m.selection.count < 2)
                .accessibilityLabel("Align")
            Button { m.tool = m.tool == .mirror ? .none : .mirror } label: {
                round("arrow.left.and.right.righttriangle.left.righttriangle.right", on: m.tool == .mirror)
            }
                .disabled(m.selection.isEmpty)
                .accessibilityLabel("Mirror")
            if m.hiddenCount > 0 {
                Button { m.showAll() } label: { round("lightbulb", on: true) }
                    .accessibilityLabel("Show all \(m.hiddenCount) hidden")
            }
        }
    }

    private func round(_ icon: String, on: Bool) -> some View {
        Image(systemName: icon).font(.system(size: 15, weight: .semibold))
            .frame(width: 40, height: 40)
            .background(on ? AnyShapeStyle(Color.orange.opacity(0.85)) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
            .foregroundStyle(.white)
    }
}

/// Home, fit, the view from each side and zoom, down the canvas's left edge (Tinkercad's view controls).
private struct ViewControls: View {
    let canvas: DesignCanvas
    let hasSelection: Bool
    var body: some View {
        VStack(spacing: 8) {
            Menu {
                Button("Top") { canvas.look(azimuth: 0, elevation: 1.55) }
                Button("Front") { canvas.look(azimuth: 0, elevation: 0.05) }
                Button("Back") { canvas.look(azimuth: .pi, elevation: 0.05) }
                Button("Left") { canvas.look(azimuth: -.pi / 2, elevation: 0.05) }
                Button("Right") { canvas.look(azimuth: .pi / 2, elevation: 0.05) }
                Button("Angled") { canvas.look(azimuth: -0.55, elevation: 0.62) }
            } label: { round("cube") }
                .accessibilityLabel("View from")
            Button { canvas.fitView() } label: { round("house") }.accessibilityLabel("Home view")
            Button { canvas.fitSelection() } label: { round("viewfinder") }
                .accessibilityLabel(hasSelection ? "Fit the selection" : "Fit everything")
            Button { canvas.zoom(0.8) } label: { round("plus") }.accessibilityLabel("Zoom in")
            Button { canvas.zoom(1.25) } label: { round("minus") }.accessibilityLabel("Zoom out")
        }
    }

    private func round(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 16, weight: .semibold))
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
            .foregroundStyle(.white)
    }
}

struct ExportedFile: Identifiable { let url: URL; var id: URL { url } }

enum DesignSheet: Identifiable, Hashable {
    case designs, models, pick, text, ai
    case part(String, Int?)
    var id: String {
        switch self {
        case .text: "text"
        case .ai: "ai"
        case .designs: "designs"
        case .models: "models"
        case .pick: "pick"
        case .part(let t, let k): "part.\(t).\(k ?? -1)"
        }
    }
}

enum DesignPrompt: Hashable {
    case rename, download, savePart, size(Int), position(Int), scale(Int), ruler(Int)
    var title: String {
        switch self {
        case .rename: "Rename design"
        case .download: "Download a model"
        case .savePart: "Save part"
        case .size(let a): ["Width", "Depth", "Height"][a]
        case .position(let a): ["X (centre)", "Y (centre)", "Lift (bottom)"][a]
        case .scale(let a): "Scale \(["X", "Y", "Z"][a])"
        case .ruler(let a): "Distance from the ruler (\(["X", "Y"][a]))"
        }
    }
    var message: String {
        switch self {
        case .rename: ""
        case .download: "A link to an STL or OBJ file."
        case .savePart: "It will be in Models… for any design."
        case .scale: "%"
        default: "mm"
        }
    }
    var placeholder: String { self == .download ? "https://…" : "" }
    var action: String { self == .download ? "Download" : self == .savePart ? "Save" : "Set" }
    var numeric: Bool { switch self { case .size, .position, .scale, .ruler: true; default: false } }
}

private struct InfoChip: View {
    let text: String
    var body: some View {
        Text(text).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
    }
}

private struct BusyBox: View {
    let text: String
    let progress: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(progress.map { "\(text)  ·  \(Int($0 * 100)) %" } ?? text).font(.callout.bold())
            }
            if let progress { ProgressView(value: progress).tint(.white) }
        }
        .padding(14)
        .frame(maxWidth: 360)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(.white)
    }
}

private struct CanvasHost: UIViewRepresentable {
    let canvas: DesignCanvas
    func makeUIView(context: Context) -> DesignCanvas { canvas }
    func updateUIView(_ v: DesignCanvas, context: Context) {}
}

// MARK: - Bottom panel

private struct DesignPanel: View {
    @Environment(PrinterStore.self) private var store
    @Binding var tab: Int
    @Binding var sheet: DesignSheet?
    @Binding var prompt: DesignPrompt?
    @Binding var promptText: String

    var body: some View {
        let m = store.design
        VStack(spacing: 0) {
            Picker("Panel", selection: $tab) {
                Text("Add").tag(0)
                Text(m.selection.isEmpty ? "Edit" : "Edit (\(m.selection.count))").tag(1)
                Text("Arrange").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(8)
            ScrollView {
                switch tab {
                case 0: AddPanel(sheet: $sheet)
                case 1: EditPanel(sheet: $sheet, prompt: $prompt, promptText: $promptText)
                default: ArrangePanel(sheet: $sheet)
                }
            }
        }
        .background(Color(white: 0.09))
    }
}

private struct Tile: View {
    let title: String
    let icon: String
    var tint: Color = .accentColor
    var dashed = false
    /// A picture of the real shape (LibraryPictures); the symbol shows until it's ready.
    var picture: UIImage? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let picture { Image(uiImage: picture).resizable().interpolation(.high).scaledToFit().frame(height: 36) }
                else { Image(systemName: icon).font(.title2).frame(height: 36) }
                Text(title).font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .frame(width: 74, height: 76)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                if dashed { RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).foregroundStyle(tint) }
            }
            .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }
}

// Symbols shown only until a tile's picture (drawn from the real mesh) is ready, and for items without a mesh.
private func shapeIcon(_ k: String) -> String {
    ["box": "cube.fill", "cylinder": "cylinder.fill", "sphere": "circle.fill", "dome": "circle.tophalf.filled",
     "cone": "cone.fill", "pyramid": "pyramid.fill", "roof": "triangle.fill", "wedge": "righttriangle.fill", "tube": "circle.circle",
     "torus": "circle.circle.fill"][k] ?? "cube"
}

private func partIcon(_ t: String) -> String {
    ["bolt": "wrench.adjustable", "nut": "hexagon", "threadedHole": "circle.dotted", "screwHole": "circle.dashed",
     "edgeHole": "circle.dashed", "roundedBox": "app.fill", "roundedCylinder": "cylinder.fill", "gear": "gearshape.fill"][t] ?? "puzzlepiece"
}

/// One thing in the shape library.
private struct LibraryItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var tint: Color = .accentColor
    var dashed = false
    let category: String
}

/// The shape library, as Tinkercad sorts it: categories, search, and favourites (touch and hold a tile).
private struct AddPanel: View {
    @Environment(PrinterStore.self) private var store
    @Binding var sheet: DesignSheet?
    @AppStorage("PDDesignLibraryCategory") private var category = "Basic shapes"
    @AppStorage("PDDesignFavourites") private var favouritesText = ""
    @State private var search = ""
    private let pictures = LibraryPictures.shared
    private let rows = [GridItem(.adaptive(minimum: 74), spacing: 8)]

    static let categories = ["Favourites", "Basic shapes", "Hardware", "Generators", "Text & models"]

    private var favourites: [String] { favouritesText.split(separator: ",").map(String.init) }

    private var items: [LibraryItem] {
        var r: [LibraryItem] = DesignShape.kinds.map {
            LibraryItem(id: "shape." + $0, title: DesignShape.title(forKind: $0), icon: shapeIcon($0), category: "Basic shapes")
        }
        r.append(LibraryItem(id: "hole.box", title: "Box hole", icon: "cube", tint: .gray, dashed: true, category: "Basic shapes"))
        r.append(LibraryItem(id: "hole.cylinder", title: "Cylinder hole", icon: "cylinder", tint: .gray, dashed: true, category: "Basic shapes"))
        for t in DesignParts.types {
            let hw = ["bolt", "nut", "threadedHole", "screwHole", "edgeHole", "gear"].contains(t)
            r.append(LibraryItem(id: "part." + t, title: DesignParts.title(t), icon: partIcon(t),
                                 tint: DesignParts.isHole(t) ? .gray : .orange, dashed: DesignParts.isHole(t),
                                 category: hw ? "Hardware" : "Basic shapes"))
        }
        for t in Generators.types {
            r.append(LibraryItem(id: "part." + t, title: DesignParts.title(t), icon: generatorIcon(t), tint: .purple, category: "Generators"))
        }
        r.append(LibraryItem(id: "text", title: "Text", icon: "textformat", tint: .pink, category: "Text & models"))
        r.append(LibraryItem(id: "models", title: "Models & your parts…", icon: "shippingbox", tint: .green, category: "Text & models"))
        return r
    }

    var body: some View {
        let all = items
        let q = search.trimmingCharacters(in: .whitespaces)
        let shown = !q.isEmpty ? all.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.category.localizedCaseInsensitiveContains(q) }
            : category == "Favourites" ? favourites.compactMap { f in all.first { $0.id == f } }
            : all.filter { $0.category == category }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search shapes", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
            Button { sheet = .ai } label: {
                Label("Describe it — Claude makes it from these shapes", systemImage: "sparkles")
                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).tint(.purple).controlSize(.small)
            if q.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.categories, id: \.self) { c in
                            Button { category = c } label: {
                                Label(c, systemImage: c == "Favourites" ? "star.fill" : "")
                                    .labelStyle(c == "Favourites" ? AnyLabelStyle(.titleAndIcon) : AnyLabelStyle(.titleOnly))
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(category == c ? Color.accentColor.opacity(0.35) : Color(white: 0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if shown.isEmpty {
                Text(category == "Favourites" && q.isEmpty ? "Touch and hold any shape to add it to your favourites." : "Nothing matches.")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            LazyVGrid(columns: rows, spacing: 8) {
                ForEach(shown) { it in
                    Tile(title: it.title, icon: it.icon, tint: it.tint, dashed: it.dashed, picture: pictures.image(it.id)) { use(it) }
                        .overlay(alignment: .topTrailing) {
                            if favourites.contains(it.id) { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow).padding(4) }
                        }
                        .contextMenu {
                            Button(favourites.contains(it.id) ? "Remove from favourites" : "Add to favourites",
                                   systemImage: favourites.contains(it.id) ? "star.slash" : "star") { toggleFavourite(it.id) }
                        }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func toggleFavourite(_ id: String) {
        var f = favourites
        if let i = f.firstIndex(of: id) { f.remove(at: i) } else { f.append(id) }
        favouritesText = f.joined(separator: ",")
    }

    private func use(_ it: LibraryItem) {
        let m = store.design
        switch it.id {
        case "text": sheet = .text
        case "models": sheet = .models
        case "hole.box": m.addShape("box", hole: true)
        case "hole.cylinder": m.addShape("cylinder", hole: true)
        default:
            if it.id.hasPrefix("shape.") { m.addShape(String(it.id.dropFirst(6)), hole: false) }
            else if it.id.hasPrefix("part.") { sheet = .part(String(it.id.dropFirst(5)), nil) }
        }
    }
}

private func generatorIcon(_ t: String) -> String {
    ["star": "star.fill", "heart": "heart.fill", "twist": "hurricane", "spring": "lines.measurement.vertical", "pipe": "arrow.turn.down.right"][t] ?? "wand.and.stars"
}

/// Letters & numbers: type it, pick a font, height and thickness.
private struct TextSheet: View {
    @Environment(PrinterStore.self) private var store
    let done: () -> Void
    @AppStorage("PDDesignTextFont") private var font = "HelveticaNeue-Bold"
    @AppStorage("PDDesignTextHeight") private var height = 10.0
    @AppStorage("PDDesignTextDepth") private var depth = 3.0
    @State private var text = "PrintDeck"

    var body: some View {
        Form {
            Section("Text") {
                TextField("Text", text: $text, axis: .vertical).lineLimit(1...4)
            }
            Section {
                Picker("Font", selection: $font) {
                    ForEach(DesignModel.fonts, id: \.name) { f in Text(f.title).font(.custom(f.name, size: 17)).tag(f.name) }
                }
                Stepper("Letter height  \(DesignCanvas.g(Float(height))) mm", value: $height, in: 2...200, step: 1)
                Stepper("Thickness  \(DesignCanvas.g(Float(depth))) mm", value: $depth, in: 0.4...50, step: 0.4)
            } footer: { Text("Letter height is the height of the capitals. New lines make more rows.") }
        }
        .navigationTitle("Letters & numbers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    store.design.addText(text, font: font, height: Float(height), depth: Float(depth))
                    done()
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

/// A type-erased label style, so one Label can switch between icon-and-title and title only.
private struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

private struct Stepper3: View {
    let name: String
    let value: String
    let minus: () -> Void
    let plus: () -> Void
    let edit: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 38, alignment: .leading)
            Button(action: minus) { Image(systemName: "minus") }.buttonStyle(.bordered).controlSize(.small)
            Button(action: edit) { Text(value).font(.callout.monospacedDigit()).frame(minWidth: 58) }.buttonStyle(.bordered).controlSize(.small)
            Button(action: plus) { Image(systemName: "plus") }.buttonStyle(.bordered).controlSize(.small)
        }
    }
}

private struct EditPanel: View {
    @Environment(PrinterStore.self) private var store
    @Binding var sheet: DesignSheet?
    @Binding var prompt: DesignPrompt?
    @Binding var promptText: String

    var body: some View {
        let m = store.design
        let _ = m.revision
        let sel = m.selected
        if sel.isEmpty {
            VStack(spacing: 8) {
                Text("Tap a shape to select it, or add one.").foregroundStyle(.secondary)
                HStack {
                    Button("Select all") { m.selectAll() }.disabled(m.shapes.isEmpty)
                    Button("Pick shapes…") { sheet = .pick }.disabled(m.shapes.isEmpty)
                }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity).padding()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(sel.count == 1 ? sel[0].title : "\(sel.count) shapes").font(.headline).lineLimit(1)
                    if let s = m.single, s.kind == "part", let t = s.partType {
                        Text(DesignParts.describe(t, s.parameters ?? [:])).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Picker("", selection: Binding(get: { sel.allSatisfy(\.hole) ? 1 : 0 }, set: { m.setHole($0 == 1) })) {
                        Text("Solid").tag(0)
                        Text("Hole").tag(1)
                    }
                    .pickerStyle(.segmented).frame(width: 130)
                    Button { m.setLocked(!m.selectionLocked) } label: {
                        Image(systemName: m.selectionLocked ? "lock.fill" : "lock.open")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .tint(m.selectionLocked ? .orange : .gray)
                    .accessibilityLabel(m.selectionLocked ? "Unlock" : "Lock")
                    Button { m.hideSelection() } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(.bordered).controlSize(.small).tint(.gray)
                        .accessibilityLabel("Hide")
                }
                HStack(spacing: 8) {
                    ForEach(DesignModel.colors.indices, id: \.self) { i in
                        let c = DesignModel.colors[i]
                        Button { m.setColor(c) } label: {
                            Circle().fill(Color(uiColor: DesignCanvas.uiColor(c))).frame(width: 28, height: 28)
                                .overlay { if sel.allSatisfy({ !$0.hole && $0.color == c }) { Circle().stroke(.white, lineWidth: 2.5) } }
                        }
                        .accessibilityLabel(DesignModel.colorNames[i])
                    }
                }
                if m.gizmo == 3, let p = m.canvas.scalePercent() {
                    @Bindable var mb = m
                    ForEach(0..<3, id: \.self) { a in
                        Stepper3(name: ["X %", "Y %", "Z %"][a], value: DesignCanvas.g(p[a]),
                                 minus: { m.stepScale(a, -1) }, plus: { m.stepScale(a, 1) },
                                 edit: { promptText = DesignCanvas.g(p[a]); prompt = .scale(a) })
                    }
                    HStack {
                        Toggle("Uniform", isOn: $mb.uniformScale).toggleStyle(.button).buttonStyle(.bordered)
                        Button("Reset to 100 %") { m.canvas.resetScaleBase(); m.revision += 1 }.buttonStyle(.bordered)
                    }.controlSize(.small)
                } else if let s = m.single {
                    let L = s.axisLengths
                    ForEach(0..<3, id: \.self) { a in
                        Stepper3(name: ["W", "D", "H"][a], value: "\(DesignCanvas.g(L[a])) mm",
                                 minus: { m.stepSize(a, -1) }, plus: { m.stepSize(a, 1) },
                                 edit: { promptText = DesignCanvas.g(L[a]); prompt = .size(a) })
                    }
                }
                ForEach(0..<3, id: \.self) { a in
                    Stepper3(name: ["X", "Y", "Lift"][a], value: "\(DesignCanvas.g(m.position(a))) mm",
                             minus: { m.stepPosition(a, -1) }, plus: { m.stepPosition(a, 1) },
                             edit: { promptText = DesignCanvas.g(m.position(a)); prompt = .position(a) })
                }
                HStack(spacing: 6) {
                    Text("Turn").font(.caption).foregroundStyle(.secondary).frame(width: 38, alignment: .leading)
                    ForEach(0..<3, id: \.self) { a in
                        Button("\(["X", "Y", "Z"][a])+") { m.turn(a, 1) }
                        Button("\(["X", "Y", "Z"][a])−") { m.turn(a, -1) }
                    }
                    Button("\(Int(m.turnStep))°") { m.cycleTurnStep() }
                }
                .buttonStyle(.bordered).controlSize(.small)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                    Button("Duplicate", systemImage: "plus.square.on.square") { m.duplicate() }
                    Button("Delete", systemImage: "trash", role: .destructive) { m.deleteSelection() }
                    Button("Group", systemImage: "square.on.square.intersection.dashed") { m.group() }.disabled(sel.count < 2)
                    Button("Ungroup", systemImage: "square.on.square.dashed") { m.ungroup() }.disabled(!sel.contains { $0.kind == "group" })
                    Menu {
                        Button("Left ↔ right (X)") { m.mirror(0) }
                        Button("Front ↔ back (Y)") { m.mirror(1) }
                        Button("Upside down (Z)") { m.mirror(2) }
                    } label: { Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    Button("Drop to plate", systemImage: "arrow.down.to.line") { m.dropToPlate() }
                    Button("Reset rotation", systemImage: "arrow.counterclockwise") { m.resetRotation() }
                    if let s = m.single, let k = m.selection.first {
                        if s.kind == "part", let t = s.partType {
                            Button("Edit part…", systemImage: "slider.horizontal.3") { sheet = .part(t, k) }
                        } else if DesignParts.kindHasOptions(s.kind) {
                            Button("Options…", systemImage: "slider.horizontal.3") { sheet = .part("shape." + s.kind, k) }
                        }
                        Button("Save part…", systemImage: "tray.and.arrow.down") {
                            promptText = s.kind == "part" ? DesignParts.describe(s.partType ?? "", s.parameters ?? [:]) : s.title
                            prompt = .savePart
                        }
                    }
                }
                .buttonStyle(.bordered).controlSize(.small).labelStyle(.titleAndIcon)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
    }
}

private struct ArrangePanel: View {
    @Environment(PrinterStore.self) private var store
    @Binding var sheet: DesignSheet?

    var body: some View {
        let m = store.design
        let n = m.selection.count
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Pick shapes…", systemImage: "checklist") { sheet = .pick }
                Button("Select all") { m.selectAll() }
                Spacer()
                Text(n == 0 ? "Nothing selected" : "\(n) selected").font(.caption).foregroundStyle(.secondary)
            }
            Text("Align (two or more)").font(.caption).foregroundStyle(.secondary)
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<3, id: \.self) { axis in
                    GridRow {
                        Text(["X", "Y", "Z"][axis]).font(.caption.bold())
                        ForEach(0..<3, id: \.self) { mode in
                            Button(axis == 2 ? ["Bottoms", "Middles", "Tops"][mode] : axis == 0 ? ["Lefts", "Centres", "Rights"][mode] : ["Fronts", "Centres", "Backs"][mode]) {
                                m.align(axis: axis, mode: mode)
                            }
                        }
                    }
                }
            }
            .disabled(n < 2)
            HStack {
                Text("Space evenly").font(.caption).foregroundStyle(.secondary)
                Button("Along X") { m.spaceEvenly(axis: 0) }
                Button("Along Y") { m.spaceEvenly(axis: 1) }
            }
            .disabled(n < 2)
            Menu {
                Button("Touching (no gap)") { m.arrangeGrid(gap: 0) }
                Button("2 mm gaps") { m.arrangeGrid(gap: 2) }
                Button("5 mm gaps") { m.arrangeGrid(gap: 5) }
                Button("10 mm gaps") { m.arrangeGrid(gap: 10) }
            } label: { Label("Arrange in a grid…", systemImage: "square.grid.3x3") }
                .disabled(n < 2)
        }
        .buttonStyle(.bordered).controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

// MARK: - Sheets

private struct DesignList: View {
    @Environment(PrinterStore.self) private var store
    @State private var names = Design.savedNames()
    let done: () -> Void
    var body: some View {
        List {
            ForEach(names, id: \.self) { n in
                Button { store.design.open(n); done() } label: {
                    HStack { Text(n); Spacer(); if n == store.design.name { Image(systemName: "checkmark") } }
                }
            }
            .onDelete { idx in
                for i in idx { store.design.delete(named: names[i]) }
                names = Design.savedNames()
            }
        }
        .overlay { if names.isEmpty { Text("No designs yet").foregroundStyle(.secondary) } }
        .navigationTitle("Designs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done", action: done) }
    }
}

/// A library part's parameters (or a shape's options, type "shape.<kind>"): made in the background on Done.
private struct PartEditor: View {
    @Environment(PrinterStore.self) private var store
    let type: String
    let index: Int?
    let done: () -> Void
    @State private var p: [String: Double] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(DesignParts.spec(type)) { row in
                    switch row.kind {
                    case .number(let lo, let hi, let step, let unit):
                        let b = Binding(get: { p[row.key] ?? lo }, set: { p[row.key] = min(hi, max(lo, $0)) })
                        Stepper(value: b, in: lo...hi, step: step) {
                            HStack {
                                Text(row.title)
                                Spacer()
                                TextField("", value: b, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 70)
                                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                            }
                        }
                    case .choice(let c):
                        Picker(row.title, selection: Binding(get: { Int((p[row.key] ?? 0).rounded()) }, set: { p[row.key] = Double($0) })) {
                            ForEach(c.indices, id: \.self) { Text(c[$0]).tag($0) }
                        }
                    case .toggle:
                        Toggle(row.title, isOn: Binding(get: { (p[row.key] ?? 0) != 0 }, set: { p[row.key] = $0 ? 1 : 0 }))
                    }
                }
            } footer: { Text(DesignParts.describe(type, p)) }
            if type.hasPrefix("shape.") {
                Section { Button("Plain shape (no options)") { p = DesignParts.stock(type) } }
            }
        }
        .navigationTitle(DesignParts.title(type))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
            ToolbarItem(placement: .confirmationAction) {
                Button(index == nil ? "Add" : "Update") {
                    let m = store.design
                    if type.hasPrefix("shape."), let k = index { m.setOptions(p, for: k) } else { m.makePart(type, p, replacing: index) }
                    done()
                }
            }
        }
        .onAppear {
            let m = store.design
            if let k = index, k < m.shapes.count {
                let s = m.shapes[k]
                p = type.hasPrefix("shape.") ? s.editableOptions : (s.parameters ?? DesignParts.defaults(type))
            } else { p = DesignParts.defaults(type) }
        }
    }
}

private struct ModelPicker: View {
    @Environment(PrinterStore.self) private var store
    let importFromFiles: () -> Void
    let download: () -> Void
    let done: () -> Void
    @State private var parts = DesignModel.modelFiles(in: DesignFiles.library)
    @State private var models = DesignModel.modelFiles(in: DesignFiles.root)

    var body: some View {
        List {
            Section {
                Button("Import from Files…", systemImage: "folder", action: importFromFiles)
                Button("Download from a link…", systemImage: "link", action: download)
            }
            Section("Saved parts") {
                if parts.isEmpty { Text("Select a shape, then Save part….").foregroundStyle(.secondary) }
                ForEach(parts, id: \.self) { u in row(u, nil) }
                    .onDelete { idx in for i in idx { try? FileManager.default.removeItem(at: parts[i]) }; parts = DesignModel.modelFiles(in: DesignFiles.library) }
            }
            Section("Handy models") {
                ForEach(DesignModel.handyModels, id: \.url) { h in row(h.url, h.note) }
            }
            Section("Models on this device") {
                if models.isEmpty { Text("STL and OBJ files in Files › PrintDeck show here.").foregroundStyle(.secondary) }
                ForEach(models, id: \.self) { u in row(u, nil) }
                    .onDelete { idx in for i in idx { try? FileManager.default.removeItem(at: models[i]) }; models = DesignModel.modelFiles(in: DesignFiles.root) }
            }
        }
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done", action: done) }
    }

    private func row(_ u: URL, _ note: String?) -> some View {
        Button { store.design.importModel(u); done() } label: {
            VStack(alignment: .leading) {
                Text(u.deletingPathExtension().lastPathComponent)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct PickShapes: View {
    @Environment(PrinterStore.self) private var store
    let done: () -> Void
    var body: some View {
        let m = store.design
        List {
            Section {
                Button("Select all") { m.selectAll() }
                Button("Select none") { m.select([]) }
            }
            Section {
                ForEach(m.shapes.indices, id: \.self) { i in
                    let s = m.shapes[i]
                    Button {
                        var sel = m.selection
                        if sel.contains(i) { sel.remove(i) } else { sel.insert(i) }
                        m.select(sel)
                    } label: {
                        HStack {
                            if s.hole { Circle().strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [3, 2])).foregroundStyle(.gray).frame(width: 22, height: 22) }
                            else { Circle().fill(Color(uiColor: DesignCanvas.uiColor(s.color))).frame(width: 22, height: 22) }
                            Text(s.title)
                            Spacer()
                            if m.selection.contains(i) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle("Pick shapes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done", action: done) }
    }
}

private struct ExportDone: View {
    let url: URL
    let done: () -> Void
    let slice: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text("Ready to slice").font(.title3.bold())
            Text("\(url.lastPathComponent) is in Files › On My iPhone › PrintDeck › PrintDeck.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Slice it", systemImage: "square.3.layers.3d", action: slice)
                .buttonStyle(.borderedProminent)
            ShareLink(item: url) { Label("Share or open in another slicer", systemImage: "square.and.arrow.up") }
                .buttonStyle(.bordered)
            Button("Done", action: done)
        }
        .padding()
    }
}

/// The dashboard's card: Design and the saved designs.
struct DesignCard: View {
    var body: some View {
        Card {
            NavigationLink(value: Route.design) {
                HStack(spacing: 14) {
                    Image(systemName: "cube.transparent").font(.system(size: 34)).foregroundStyle(.tint).frame(width: 50)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Design").font(.headline)
                        Text("Make a part from shapes, holes, bolts and gears, then send it to the slicer.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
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
