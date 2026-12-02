#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Before a print starts: on Elegoo's firmware, the choices its own start screen offers (plate, time-lapse, levelling;
/// remembered); on Klipper, just a confirmation.
struct PrintOptionsSheet: View {
    @Environment(PrinterStore.self) private var store
    let name: String
    /// Also offer Upload only (a file that isn't on the printer yet).
    var canUploadOnly = false
    let onPrint: () -> Void
    var onUploadOnly: (() -> Void)?
    let onCancel: () -> Void

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    LabeledContent("File", value: name)
                    if store.state.isActive {
                        Label("The printer is busy: it won't start until the current job is done.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.yellow)
                    }
                }
                if store.kind == .sdcp {
                    Section {
                        Picker("Build plate", selection: $store.printOptions.plate) {
                            Text("Textured PEI").tag(0)
                            Text("Smooth PEI").tag(1)
                        }
                        Toggle("Level the bed first", isOn: $store.printOptions.level)
                        Toggle("Time-lapse", isOn: $store.printOptions.timelapse)
                    } header: { Text("Print options") } footer: {
                        Text("The same choices as the printer's own start screen. Remembered for next time.")
                    }
                } else {
                    Section {
                        Text("Klipper starts the file with its own start macro; plate and levelling come from the G-code.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Print")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Print", action: onPrint).bold() }
                if canUploadOnly, let onUploadOnly {
                    ToolbarItem(placement: .bottomBar) { Button("Upload only", systemImage: "arrow.up.doc", action: onUploadOnly) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
