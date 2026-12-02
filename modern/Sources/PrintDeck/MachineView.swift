#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Move and home the print head, nudge the Z offset, preheat or cool down, and turn the motors off.
/// The same commands the iPad app's Move/Home page sends.
struct MachineView: View {
    @Environment(PrinterStore.self) private var store
    @AppStorage("PDJogStepX") private var stepX = 10.0
    @AppStorage("PDJogStepY") private var stepY = 10.0
    @AppStorage("PDJogStepZ") private var stepZ = 1.0
    @State private var printing: PrintFile?

    private static let stepsXY: [Double] = [0.1, 1, 10, 50]
    private static let stepsZ: [Double] = [0.05, 0.1, 1, 10]

    var body: some View {
        let s = store.snapshot
        let ready = store.connected && s?.state != .notReady
        let busy = store.state.isActive
        ScrollView {
            VStack(spacing: 14) {
                Card {
                    CameraView(url: store.cameraStream, tapToPause: true)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Card(title: "Status") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                        StatusTile(name: "Nozzle", value: heater(s?.nozzle), hot: (s?.nozzle?.target ?? 0) > 0)
                        StatusTile(name: "Bed", value: heater(s?.bed), hot: (s?.bed?.target ?? 0) > 0)
                        StatusTile(name: "Chamber", value: s?.chamber.map { String(format: "%.0f°", $0) } ?? "–")
                        StatusTile(name: "Part fan", value: pct(s?.partFan), hot: (s?.partFan ?? 0) > 0)
                        StatusTile(name: "Aux fan", value: pct(s?.auxFan), hot: (s?.auxFan ?? 0) > 0)
                        StatusTile(name: "Case fan", value: pct(s?.caseFan), hot: (s?.caseFan ?? 0) > 0)
                        if let faults = s?.motorFaults {   // Elegoo's firmware: the drivers' own check
                            StatusTile(name: "Motors", value: faults.isEmpty ? "X Y Z OK" : faults.joined(separator: " ") + " fault",
                                       hot: !faults.isEmpty)
                        } else {
                            StatusTile(name: "Motors", value: s?.motorsOn == true ? "Powered" : s?.motorsOn == false ? "Off" : "–",
                                       hot: s?.motorsOn == true)
                        }
                        StatusTile(name: "Z offset", value: s?.zOffset.map { String(format: "%.3f", abs($0) < 0.0005 ? 0 : $0) } ?? "–")
                        StatusTile(name: "Speed", value: "\(Int(((s?.speedFactor ?? 1) * 100).rounded()))%")
                    }
                    if let on = s?.lightOn {
                        Toggle("Case light", isOn: Binding(get: { on }, set: { store.setLight($0) }))
                    }
                }

                Card(title: "Position") {
                    HStack {
                        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.0) { i, axis in
                            let homed = s?.homedAxes.lowercased().contains(axis.lowercased()) == true
                            VStack(spacing: 2) {
                                Text(axis).font(.caption.weight(.semibold)).foregroundStyle(homed ? .green : .secondary)
                                Text(position(s, i)).font(.title3.monospacedDigit())
                                if store.kind != .sdcp {   // Elegoo's firmware doesn't say
                                    Text(homed ? "Homed" : "Not homed").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    if busy {
                        Label("Moving is off while a print runs.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Card(title: "Move") {
                    JogRow(axis: "X", step: $stepX, steps: Self.stepsXY) { store.jog("X", $0) }
                    JogRow(axis: "Y", step: $stepY, steps: Self.stepsXY) { store.jog("Y", $0) }
                    JogRow(axis: "Z", step: $stepZ, steps: Self.stepsZ) { store.jog("Z", $0) }
                    Text("Moving an axis that isn't homed is refused by the printer: home it first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!ready || busy)

                Card(title: "Home") {
                    HStack(spacing: 8) {
                        Button("All") { store.home() }.buttonStyle(.borderedProminent)
                        Button("X") { store.home("X") }
                        Button("Y") { store.home("Y") }
                        Button("Z") { store.home("Z") }
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                }
                .disabled(!ready || busy)

                if store.kind == .sdcp {
                    Card(title: "Z offset") {
                        LabeledContent("Z offset", value: s?.zOffset.map { String(format: "%.3f mm", abs($0) < 0.0005 ? 0 : $0) } ?? "–")
                        Text("Elegoo's firmware has no network command for the Z offset: set it on the printer's screen.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                Card(title: "Z offset") {
                    HStack {
                        Button { store.adjustZOffset(-0.02) } label: { Label("Lower", systemImage: "arrow.down") }
                        Spacer()
                        Text(s?.zOffset.map { String(format: "%.3f mm", abs($0) < 0.0005 ? 0 : $0) } ?? "–")
                            .font(.title3.monospacedDigit())
                        Spacer()
                        Button { store.adjustZOffset(0.02) } label: { Label("Raise", systemImage: "arrow.up") }
                    }
                    .buttonStyle(.bordered)
                    Text("Steps of 0.02 mm. During a print the nozzle moves at once; lower brings it closer to the bed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!ready)
                }

                Card(title: "Heat") {
                    HStack(spacing: 8) {
                        Button("PLA 210° / 60°") { store.preheat(nozzle: 210, bed: 60) }
                        Button("PETG 240° / 70°") { store.preheat(nozzle: 240, bed: 70) }
                    }
                    .buttonStyle(.bordered)
                    Button("Cool down", systemImage: "snowflake") { store.coolDown() }
                        .buttonStyle(.bordered).tint(.cyan)
                }
                .disabled(!ready)

                if store.kind != .sdcp {   // no motors-off or restart command on Elegoo's firmware
                Card(title: "Motors") {
                    if store.connected, s?.state == .notReady {
                        Button("Restart firmware", systemImage: "arrow.clockwise") { store.firmwareRestart() }
                            .buttonStyle(.bordered).tint(.red)
                        Text(s?.message ?? "").font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Text(s?.motorsOn == true ? "Powered" : s?.motorsOn == false ? "Off" : "–")
                                .foregroundStyle(s?.motorsOn == true ? .orange : .secondary)
                            Spacer()
                            Button("Motors off", systemImage: "power") { store.motorsOff() }
                                .buttonStyle(.bordered)
                                .disabled(!ready || busy)
                        }
                        Text("Turning the motors off lets you move the head by hand; it has to be homed again afterwards.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                }

                Card(title: "Print a file") {
                    ForEach(store.files.prefix(8)) { f in
                        Button { printing = f } label: {
                            HStack {
                                Text(f.displayName).lineLimit(1)
                                Spacer()
                                Image(systemName: "printer").foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || !ready)
                        Divider()
                    }
                    NavigationLink("All files", value: Route.files).font(.subheadline)
                }
            }
            .padding()
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Color(white: 0.06))
        .confirmationDialog(printing.map { "Print \($0.displayName)?" } ?? "",
                            isPresented: Binding(get: { printing != nil }, set: { if !$0 { printing = nil } }),
                            titleVisibility: .visible) {
            if let f = printing {
                Button("Print") { store.startPrint(f.path); printing = nil }
                Button("Cancel", role: .cancel) { printing = nil }
            }
        } message: { Text("Make sure the bed is clear." + store.printOptionsNote) }
        .navigationTitle("Move / Home")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func heater(_ h: Heater?) -> String {
        guard let h else { return "–" }
        return h.target > 0 ? String(format: "%.0f° → %.0f°", h.temperature, h.target) : String(format: "%.0f°", h.temperature)
    }

    private func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }

    private func position(_ s: PrinterSnapshot?, _ i: Int) -> String {
        guard let p = s?.position, p.count > i else { return "–" }
        return String(format: "%.2f", p[i])
    }
}

/// A small labelled reading; orange while something is on.
private struct StatusTile: View {
    let name: String
    let value: String
    var hot = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(hot ? .orange : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// − and + buttons for one axis, with that axis' step sizes.
private struct JogRow: View {
    let axis: String
    @Binding var step: Double
    let steps: [Double]
    let move: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button { move(-step) } label: { Image(systemName: "minus").frame(width: 28, height: 22) }
            Text(axis).font(.headline).frame(width: 18)
            Button { move(step) } label: { Image(systemName: "plus").frame(width: 28, height: 22) }
            Picker("\(axis) step", selection: $step) {
                ForEach(steps, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .buttonStyle(.bordered)
    }

    static func label(_ mm: Double) -> String {
        mm < 1 ? String(format: "%g", mm) : String(format: "%.0f", mm)
    }
}
#endif
