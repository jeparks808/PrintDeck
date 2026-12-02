#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Where Claude requests go, and the API key (typed here by the user; kept in the Keychain, never shown again).
struct AISettingsView: View {
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""

    var body: some View {
        @Bindable var ai = AIService.shared
        Form {
            Section {
                Picker("Ask", selection: $ai.backend) {
                    ForEach(AIBackend.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: { Text("Ask Claude") } footer: {
                Text(ai.backend == .phone
                     ? "Requests go from this phone to Anthropic with your API key. Each model or check costs a few cents on your Anthropic account."
                     : "Requests go to PrintDeck's AI relay on the printer (port 8092), which keeps its own key (tools/ai-relay/install.sh). It makes models only; slice advice needs a key on this phone.")
            }
            Section {
                if ai.hasKey {
                    Label("A key is saved on this phone", systemImage: "key.fill").foregroundStyle(.green)
                    Button("Forget the key", role: .destructive) { ai.forgetKey() }
                } else {
                    SecureField("sk-ant-…", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save key") { ai.saveKey(key); key = "" }.disabled(key.trimmingCharacters(in: .whitespaces).count < 20)
                }
            } header: { Text("Claude API key") } footer: {
                Text("Make one at console.anthropic.com → API keys. It stays in this phone's Keychain and is only sent to api.anthropic.com.")
            }
            if ai.backend == .printer {
                Section("Printer relay") {
                    Button("Check the relay") { Task { await ai.checkRelay(printer: store.address) } }
                    if let s = ai.relayStatus { Text(s).font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("AI settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }
}

/// Describe it, get it: Claude builds a model from the Design page's own shapes, added as editable shapes.
struct DesignAISheet: View {
    @Environment(PrinterStore.self) private var store
    let done: () -> Void
    @AppStorage("PDDesignAIPrompt") private var prompt = ""
    @State private var change = false
    @State private var settings = false

    static let examples = ["A phone stand at 60°", "A pencil cup with a hexagon base", "A small house with a pitched roof",
                           "A cable clip for a 6 mm cable", "A snowman", "A ring-shaped coaster with a rim"]

    var body: some View {
        let ai = AIService.shared, m = store.design
        Form {
            Section {
                TextField(change ? "What to change, e.g. make it taller" : "What should it be?", text: $prompt, axis: .vertical)
                    .lineLimit(2...6)
                if m.aiLast != nil {
                    Toggle("Change “\(m.aiLast!.design.name)”", isOn: $change)
                }
            } footer: {
                Text(change ? "Sends the last model back with your change; it replaces that model if you haven't moved it."
                     : "Claude builds it from boxes, cylinders, cones, holes and the other basic shapes, so you can edit every part.")
            }
            if !change {
                Section("Ideas") {
                    ForEach(Self.examples, id: \.self) { e in
                        Button(e) { prompt = e }.foregroundStyle(.primary)
                    }
                }
            }
            Section {
                Button { settings = true } label: {
                    LabeledContent("Using", value: ai.ready ? (ai.backend == .phone ? "Claude (your key)" : "Printer relay") : "Not set up")
                }
            } footer: { Text("Results are a starting point: check the sizes before printing.") }
        }
        .navigationTitle("Describe it")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
            ToolbarItem(placement: .confirmationAction) {
                Button(change ? "Change it" : "Make it") {
                    m.askAI(prompt, change: change, printer: store.address)
                    done()
                }
                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !ai.ready)
            }
        }
        .sheet(isPresented: $settings) { NavigationStack { AISettingsView() } }
        .onAppear { if !ai.ready { settings = true } }
    }
}

/// Pictures of the Design library's items, drawn from the meshes they add (so the picture is always the shape),
/// made once in the background and kept in Caches.
@Observable @MainActor
final class LibraryPictures {
    static let shared = LibraryPictures()
    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var queued = Set<String>()
    private static let version = 1

    private init() { SliceStore.setUp() }   // the PNG encoder
    private static var folder: URL {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LibraryPictures")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func image(_ id: String) -> UIImage? {
        if let i = images[id] { return i }
        guard !queued.contains(id) else { return nil }
        queued.insert(id)
        let file = Self.folder.appendingPathComponent("\(id)-v\(Self.version).png")
        if let i = UIImage(contentsOfFile: file.path) { images[id] = i; return i }
        Task {
            let png = await Task.detached(priority: .utility) { () -> Data? in
                guard let (tris, hex) = Self.mesh(id), let px = Slicer.thumbnail(SliceModel(name: id, source: id, tris: tris), size: 96, hex: hex)
                else { return nil }
                return Slicer.pngEncoder?(px, 96)
            }.value
            guard let png, let img = UIImage(data: png) else { return }
            try? png.write(to: file)
            images[id] = img
        }
        return nil
    }

    /// The item's triangles and colour.
    nonisolated private static func mesh(_ id: String) -> ([Float], String)? {
        if id.hasPrefix("shape.") || id.hasPrefix("hole.") {
            let k = String(id.split(separator: ".")[1])
            var size = Vec3(20, 20, 20)
            if k == "dome" { size.z = 10 } else if k == "torus" { size = Vec3(30, 30, 8) }
            return DesignShape.make(kind: k, size: size, x: 0, y: 0).map { ($0.worldTriangles(), id.hasPrefix("hole.") ? "#9A9A9A" : "#3B8FE0") }
        }
        if id.hasPrefix("part.") {
            let t = String(id.dropFirst(5))
            let hex = DesignParts.isHole(t) ? "#9A9A9A" : Generators.types.contains(t) ? "#A070E0" : "#F0A030"
            return DesignParts.part(t, DesignParts.defaults(t), x: 0, y: 0).map { ($0.worldTriangles(), hex) }
        }
        if id == "text" { return DesignParts.text("Ab", font: "HelveticaNeue-Bold", size: 10, depth: 3).map { ($0, "#E0508A") } }
        return nil
    }
}
#endif
