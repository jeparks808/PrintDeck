#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Every job the printer remembers (Moonraker's history), with lifetime totals at the top.
struct HistoryView: View {
    @Environment(PrinterStore.self) private var store
    @State private var reprint: HistoryJob?

    var body: some View {
        List {
            Section {
                if let life = store.lifetimePrintTime {
                    LabeledContent("Lifetime print time", value: formatLifetime(life))
                }
                if let t = store.totals {
                    if store.earlierPrintTime > 0 {
                        LabeledContent("Since COSMOS", value: formatLifetime(t.printTime))
                    }
                    LabeledContent("Jobs", value: "\(t.jobs)")
                    LabeledContent("Filament", value: String(format: "%.1f m", t.filamentUsed / 1000))
                    LabeledContent("Longest print", value: formatDuration(t.longestPrint))
                }
            } footer: {
                if store.earlierPrintTime > 0 {
                    Text("Lifetime adds the time the printer's original firmware counted to the time printed since COSMOS, as the printer's own About page does.")
                }
            }

            Section("Jobs") {
                ForEach(store.jobs) { job in
                    Button { if job.exists { reprint = job } } label: { HistoryRow(job: job) }
                        .buttonStyle(.plain)
                }
            }
        }
        .overlay {
            if store.jobs.isEmpty, store.totals == nil {
                ProgressView()
            }
        }
        .navigationTitle("Print history")
        .refreshable { await store.loadHistory() }
        .task { await store.loadHistory() }
        .confirmationDialog(reprint.map { "Print \($0.displayName) again?" } ?? "",
                            isPresented: Binding(get: { reprint != nil }, set: { if !$0 { reprint = nil } }),
                            titleVisibility: .visible) {
            if let job = reprint {
                Button("Print") { store.startPrint(job.filename); reprint = nil }
                    .disabled(store.state.isActive)
                Button("Cancel", role: .cancel) { reprint = nil }
            }
        } message: {
            Text(store.state.isActive ? "Wait for the current print to finish." : "Make sure the bed is clear." + store.printOptionsNote)
        }
    }
}

private struct HistoryRow: View {
    @Environment(PrinterStore.self) private var store
    let job: HistoryJob

    private var look: (String, Color) {
        switch job.status {
        case "completed": ("Finished", .green)
        case "cancelled": ("Cancelled", .orange)
        case "in_progress": ("Printing", .blue)
        case "error", "klippy_shutdown", "klippy_disconnect", "server_exit": ("Failed", .red)
        default: (job.status.capitalized, .secondary)
        }
    }

    var body: some View {
        let (label, color) = look
        HStack(spacing: 12) {
            Thumbnail(url: job.thumbnail.flatMap { store.client?.imageURL($0) }, size: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayName).lineLimit(2)
                    .foregroundStyle(job.exists ? .primary : .secondary)
                Text("\(job.start.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(job.printDuration)) · \(String(format: "%.1f m", job.filamentUsed / 1000))")
                    .font(.caption).foregroundStyle(.secondary)
                if !job.exists {
                    Text("File no longer on the printer").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
        }
        .contentShape(Rectangle())
    }
}
#endif
