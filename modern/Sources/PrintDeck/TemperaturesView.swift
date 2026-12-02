#if os(iOS)
import SwiftUI
import PrintDeckCore

/// The three temperature lines PrintDeck graphs, with their colours.
enum TempLine: CaseIterable, Identifiable {
    case nozzle, bed, chamber
    var id: Self { self }
    var title: String {
        switch self { case .nozzle: "Nozzle"; case .bed: "Bed"; case .chamber: "Chamber" }
    }
    var color: Color {
        switch self { case .nozzle: .orange; case .bed: .red; case .chamber: .cyan }
    }
    var heater: HeaterKind? {
        switch self { case .nozzle: .nozzle; case .bed: .bed; case .chamber: nil }
    }
    func value(_ s: TempSample) -> Double? {
        switch self { case .nozzle: s.nozzle; case .bed: s.bed; case .chamber: s.chamber }
    }
    func current(_ p: PrinterSnapshot?) -> (value: Double?, target: Double?) {
        switch self {
        case .nozzle: (p?.nozzle?.temperature, p?.nozzle?.target)
        case .bed: (p?.bed?.temperature, p?.bed?.target)
        case .chamber: (p?.chamber, nil)
        }
    }
}

extension PrinterStore {
    /// The lines this printer has (the chamber only when it has a chamber sensor).
    var tempLines: [TempLine] {
        TempLine.allCases.filter { $0 != .chamber || objects.chamberSensor != nil || snapshot?.chamber != nil }
    }

    func series(_ line: TempLine) -> SparkSeries {
        SparkSeries(color: line.color, points: history.map { ($0.time, line.value($0)) })
    }
}

/// Colour key for the overview graph.
struct TempKey: View {
    let lines: [TempLine]
    var body: some View {
        HStack(spacing: 14) {
            ForEach(lines) { l in
                HStack(spacing: 5) {
                    Capsule().fill(l.color).frame(width: 14, height: 3)
                    Text(l.title)
                }
            }
        }
        .font(.caption2).foregroundStyle(.secondary)
    }
}

/// One full graph per temperature, each on its own scale: the nozzle at 220° and the bed at 60° don't squash each other.
struct TemperaturesView: View {
    @Environment(PrinterStore.self) private var store
    @State private var editing: HeaterKind?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(store.tempLines) { line in TempGraphCard(line: line) { editing = line.heater } }
            }
            .padding()
        }
        .background(Color(white: 0.06))
        .navigationTitle("Temperatures")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { kind in TargetSheet(kind: kind).presentationDetents([.medium]) }
    }
}

struct TempGraphCard: View {
    @Environment(PrinterStore.self) private var store
    let line: TempLine
    let setTarget: () -> Void

    var body: some View {
        let (value, target) = line.current(store.snapshot)
        let heating = (target ?? 0) > 0
        let near = heating && value.map { abs($0 - target!) < 3 } == true
        let readings = store.history.compactMap { line.value($0) }
        Card {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(line.color).frame(width: 10, height: 10)
                Text(line.title).font(.headline)
                Spacer()
                if line.heater != nil {
                    Button("Set", systemImage: "thermometer.medium", action: setTarget)
                        .font(.subheadline).buttonStyle(.bordered).disabled(!store.connected)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(value.map { String(format: "%.0f°", $0) } ?? "–")
                    .font(.system(size: 52, weight: .light).monospacedDigit())
                    .foregroundStyle(!heating ? .primary : near ? Color.green : line.color)
                Text(line.heater == nil ? "no heater" : heating ? String(format: "heating to %.0f°", target!) : "heater off")
                    .foregroundStyle(.secondary)
            }
            Sparkline(series: [store.series(line)], window: store.historySpan, minSpan: 10,
                      include: heating ? [target!] : [], markers: heating ? [target!] : [], showsAxes: true)
                .frame(height: 170)
                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                stat("Now", value)
                stat("Target", heating ? target : nil, empty: line.heater == nil ? "–" : "off")
                stat("Min", readings.min())
                stat("Max", readings.max())
                stat("Avg", readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count))
            }
        }
    }

    private func stat(_ name: String, _ v: Double?, empty: String = "–") -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(v.map { String(format: "%.0f°", $0) } ?? empty).font(.subheadline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
