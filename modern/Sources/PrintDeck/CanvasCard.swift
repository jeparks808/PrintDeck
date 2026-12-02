#if os(iOS)
import SwiftUI
import PrintDeckCore

/// The CANVAS's four slots: spool colour, material and name, which tool each is mapped to, and which one is feeding.
struct CanvasCard: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        let s = store.snapshot
        Card(title: "CANVAS") {
            HStack(alignment: .top, spacing: 8) {
                ForEach(s?.lanes ?? []) { lane in LaneTile(lane: lane) }
            }
            if let s {
                Group {
                    if let cur = s.lanes.first(where: { $0.inToolhead }) {
                        Text("Slot \(cur.number) is feeding the nozzle.")
                    } else if s.lanes.contains(where: { $0.hasFilament }) {
                        Text("No slot is feeding the nozzle.")
                    } else {
                        Text("No filament in the CANVAS.")
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
                if !s.afcMessage.isEmpty {
                    Label(s.afcMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
        }
    }
}

struct LaneTile: View {
    let lane: Lane

    var body: some View {
        let color = Color(hex: lane.color) ?? .gray
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(lane.hasFilament ? color : .clear)
                Circle().stroke(lane.hasFilament ? .white.opacity(0.35) : .secondary, style:
                                    StrokeStyle(lineWidth: 1.5, dash: lane.hasFilament ? [] : [4, 3]))
                Circle().fill(Color(white: 0.12)).frame(width: 12, height: 12)   // the spool's hub
            }
            .frame(width: 44, height: 44)
            .overlay(alignment: .topTrailing) {
                if lane.inToolhead {
                    Image(systemName: "arrowtriangle.down.fill").font(.caption2).foregroundStyle(.orange)
                        .offset(x: 4, y: -4)
                }
            }
            Text("\(lane.number)\(lane.tool.map { " · \($0)" } ?? "")")
                .font(.caption.weight(.semibold).monospacedDigit())
            Text(lane.hasFilament ? (lane.material.isEmpty ? "?" : lane.material) : "Empty")
                .font(.caption).foregroundStyle(lane.hasFilament ? .primary : .secondary)
            if !lane.filamentName.isEmpty || !lane.vendor.isEmpty {
                Text([lane.vendor, lane.filamentName].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(lane.inToolhead ? Color.orange.opacity(0.15) : Color(white: 0.17),
                    in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
#endif
