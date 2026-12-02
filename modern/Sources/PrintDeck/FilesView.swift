#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import PrintDeckCore

struct FilesView: View {
    @Environment(PrinterStore.self) private var store
    @State private var search = ""
    @State private var deleting: PrintFile?
    @State private var renaming: PrintFile?
    @State private var newName = ""
    @State private var picking = false
    @State private var picked: URL?

    private static let gcodeTypes: [UTType] = [UTType(filenameExtension: "gcode") ?? .data, .plainText, .data]

    var body: some View {
        let files = search.isEmpty ? store.files
            : store.files.filter { $0.displayName.localizedCaseInsensitiveContains(search) }
        List {
            if let name = store.uploading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Sending \(name) to the printer…").font(.callout)
                }
            }
            ForEach(files) { f in
                NavigationLink(value: f) {
                  HStack(spacing: 12) {
                    Thumbnail(url: store.thumbnailURL(for: f.path), fallback: store.pictureFallback(for: f.path), key: store.pictureKey(f.path), size: 48)
                        .task { store.loadMetadata(f.path) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.displayName).lineLimit(2)
                        Text("\(f.modified.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                  }
                }
                .swipeActions(edge: .trailing) {
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = f }
                    if store.kind != .sdcp {   // Elegoo's firmware can't rename
                        Button("Rename", systemImage: "pencil") { newName = f.displayName; renaming = f }
                            .tint(.orange)
                    }
                }
                .contextMenu {
                    if store.kind != .sdcp {
                        Button("Rename…", systemImage: "pencil") { newName = f.displayName; renaming = f }
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) { deleting = f }
                }
            }
        }
        .overlay {
            if store.files.isEmpty, store.uploading == nil {
                if store.filesLoading { ProgressView() }
                else { ContentUnavailableView("No files", systemImage: "folder", description: Text("G-code files on the printer appear here.")) }
            }
        }
        .navigationTitle("Files (\(store.files.count))")
        .searchable(text: $search)
        .refreshable { await store.refreshFiles() }
        .task { if store.files.isEmpty { await store.refreshFiles() } }
        .toolbar {
            Button("Upload", systemImage: "square.and.arrow.up") { picking = true }
                .disabled(store.uploading != nil || !store.connected)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.gcodeTypes) { result in
            if case .success(let url) = result { picked = url }
        }
        .confirmationDialog(picked.map { "Send \($0.lastPathComponent) to the printer?" } ?? "",
                            isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                            titleVisibility: .visible) {
            if let url = picked {
                Button("Upload") { store.upload(url, startPrint: false); picked = nil }
                if store.snapshot?.state.isActive != true {
                    Button("Upload and print") { store.upload(url, startPrint: true); picked = nil }
                }
                Button("Cancel", role: .cancel) { picked = nil }
            }
        } message: {
            Text("Only G-code sliced for this printer will print correctly.")
        }
        .confirmationDialog(deleting.map { "Delete \($0.displayName)?" } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            if let f = deleting {
                Button("Delete", role: .destructive) { store.deleteFile(f.path); deleting = nil }
                Button("Keep it", role: .cancel) { deleting = nil }
            }
        } message: { Text("The file is removed from the printer. This can't be undone.") }
        .alert("Rename file", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let f = renaming { store.renameFile(f.path, to: newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}

extension Color {
    /// "#RRGGBB" → Color.
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

struct FileDetailView: View {
    let file: PrintFile
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmPrint = false

    var body: some View {
        let m = store.metadata[file.path]
        let busy = store.snapshot?.state.isActive == true
        Form {
            Section {
                HStack {
                    Spacer()
                    Thumbnail(url: store.thumbnailURL(for: file.path), fallback: store.pictureFallback(for: file.path), key: store.pictureKey(file.path), size: 200)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            Section("Details") {
                if let t = m?.estimatedTime { LabeledContent("Estimated time", value: formatDuration(t)) }
                if let w = m?.filamentWeight { LabeledContent("Filament", value: String(format: "%.1f g", w)) }
                if let l = m?.layerCount { LabeledContent("Layers", value: "\(l)") }
                if let h = m?.objectHeight { LabeledContent("Height", value: String(format: "%.1f mm", h)) }
                if let n = m?.nozzleDiameter { LabeledContent("Nozzle", value: String(format: "%.1f mm", n)) }
                if let h = m?.layerHeight { LabeledContent("Layer height", value: String(format: "%.2f mm", h)) }
                if let t = m?.firstLayerNozzle, let b = m?.firstLayerBed {
                    LabeledContent("First layer", value: String(format: "%.0f° nozzle · %.0f° bed", t, b))
                }
                if let s = m?.slicer { LabeledContent("Slicer", value: s) }
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                LabeledContent("Uploaded", value: file.modified.formatted(date: .abbreviated, time: .shortened))
                let runs = store.jobs.filter { $0.filename == file.path }
                if let last = runs.first {
                    LabeledContent("Last printed", value: "\(last.start.formatted(date: .abbreviated, time: .shortened)) · \(last.status == "completed" ? "finished" : last.status)")
                    LabeledContent("Printed", value: runs.count == 1 ? "once" : "\(runs.count) times")
                } else if !store.jobs.isEmpty {
                    LabeledContent("Last printed", value: "never")
                }
                if let tp = store.fileToolpath.toolpath, store.fileToolpath.path == file.path, tp.segmentCount > 0 {
                    LabeledContent("Footprint", value: String(format: "%.1f × %.1f mm", tp.maxX - tp.minX, tp.maxY - tp.minY))
                    LabeledContent("On the bed", value: String(format: "X %.0f–%.0f · Y %.0f–%.0f mm", tp.minX, tp.maxX, tp.minY, tp.maxY))
                }
                if m == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Asking the printer to read this file…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let filaments = m?.filaments, !filaments.isEmpty {
                Section("Filament") {
                    ForEach(Array(filaments.enumerated()), id: \.offset) { i, f in
                        HStack(spacing: 10) {
                            Circle().fill(Color(hex: f.color) ?? .gray).frame(width: 18, height: 18)
                                .overlay(Circle().stroke(.white.opacity(0.3)))
                            Text(filaments.count > 1 ? "\(i + 1)" : "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(f.name ?? f.type ?? "Filament").lineLimit(1)
                            Spacer()
                            if let t = f.type { Text(t).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            Section {
                NavigationLink(value: Route.toolpath(path: file.path, live: false)) {
                    Label("View the toolpath in 3D", systemImage: "cube.transparent")
                }
            } footer: {
                Text(file.size > 30_000_000 ? "A big file: downloading it to the phone takes about \(max(1, Int(Double(file.size) / 3_200_000 / 60))) min." : "")
            }
            Section {
                Button("Print this file", systemImage: "printer.fill") { confirmPrint = true }
                    .disabled(busy || !store.connected)
            } footer: {
                if busy { Text("The printer is busy with another job.") }
            }
        }
        .navigationTitle(file.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.loadMetadata(file.path) }
        .task { if store.jobs.isEmpty { await store.loadHistory() } }
        .sheet(isPresented: $confirmPrint) {
            PrintOptionsSheet(name: file.displayName, onPrint: {
                confirmPrint = false
                store.startPrint(file.path)
                dismiss()
            }, onCancel: { confirmPrint = false })
        }
    }
}
#endif
