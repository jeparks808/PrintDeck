#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Move and home the print head, nudge the Z offset, preheat or cool down, and turn the motors off.
/// The same commands the iPad app's Move/Home page sends.
struct MachineView: View {
    @Environment(PrinterStore.self) private var store
    @State private var stepXY = 10.0
    @State private var stepZ = 1.0

    private static let stepsXY: [Double] = [0.1, 1, 10, 50]
    private static let stepsZ: [Double] = [0.05, 0.1, 1, 10]

    var body: some View {
        let s = store.snapshot
        let ready = store.connected && s?.state != .notReady
        let busy = store.state.isActive
        ScrollView {
            VStack(spacing: 14) {
                Card(title: "Position") {
                    HStack {
                        ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.0) { i, axis in
                            let homed = s?.homedAxes.lowercased().contains(axis.lowercased()) == true
                            VStack(spacing: 2) {
                                Text(axis).font(.caption.weight(.semibold)).foregroundStyle(homed ? .green : .secondary)
                                Text(position(s, i)).font(.title3.monospacedDigit())
                                Text(homed ? "Homed" : "Not homed").font(.caption2).foregroundStyle(.secondary)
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
                    JogRow(axis: "X", step: $stepXY, steps: Self.stepsXY) { store.jog("X", $0) }
                    JogRow(axis: "Y", step: $stepXY, steps: Self.stepsXY) { store.jog("Y", $0) }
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
            .padding()
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Color(white: 0.06))
        .navigationTitle("Move / Home")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func position(_ s: PrinterSnapshot?, _ i: Int) -> String {
        guard let p = s?.position, p.count > i else { return "–" }
        return String(format: "%.2f", p[i])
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
