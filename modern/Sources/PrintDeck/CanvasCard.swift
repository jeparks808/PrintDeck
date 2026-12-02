#if os(iOS)
import SwiftUI
import PrintDeckCore

/// The CANVAS's four slots: spool colour, material and name, which tool each is mapped to, and which one is feeding.
struct CanvasCard: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        let s = store.snapshot
        Card(title: "CANVAS") {
          NavigationLink(value: Route.canvas) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(s?.lanes ?? []) { lane in LaneTile(lane: lane) }
            }
          }
          .buttonStyle(.plain)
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
/// The CANVAS page: a big tile per slot, and what the filament changer is doing.
struct CanvasView: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        let s = store.snapshot
        let lanes = s?.lanes ?? []
        ScrollView {
            VStack(spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                    ForEach(lanes) { BigLaneTile(lane: $0) }
                }
                Card(title: "Status") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                        tile("Connected", lanes.isEmpty ? "No" : "Yes", lanes.isEmpty ? .red : .green)
                        tile("Feeding", lanes.first { $0.inToolhead }.map { "Slot \($0.number)" } ?? "None",
                             lanes.contains { $0.inToolhead } ? .orange : .secondary)
                        tile("Loaded", "\(lanes.filter(\.hasFilament).count) of \(lanes.count)", .primary)
                        if let st = s?.afcState { tile("State", st, .primary) }
                        if let r = s?.autoRefill { tile("Auto-refill", r ? "On" : "Off", r ? .green : .secondary) }
                    }
                    if let m = s?.afcMessage, !m.isEmpty {
                        Label(m, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                    Text(store.kind == .sdcp ? "Slots are set on the printer's own screen: Elegoo's firmware has no network command for them."
                         : "Slots are set on the printer's own screen (or the Printer screen page): load, eject, colour and material.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Color(white: 0.06))
        .navigationTitle("CANVAS")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tile(_ name: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// One slot, large: the spool in its colour, material, brand and name, the hex colour, the tool and status.
struct BigLaneTile: View {
    let lane: Lane

    var body: some View {
        let color = Color(hex: lane.color) ?? .gray
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(lane.hasFilament ? color : .clear)
                Circle().stroke(lane.hasFilament ? .white.opacity(0.35) : .secondary,
                                style: StrokeStyle(lineWidth: 2, dash: lane.hasFilament ? [] : [6, 4]))
                Circle().fill(Color(white: 0.12)).frame(width: 26, height: 26)
            }
            .frame(width: 96, height: 96)
            Text("Slot \(lane.number)\(lane.tool.map { " · \($0)" } ?? "")").font(.headline)
            Text(lane.hasFilament ? (lane.material.isEmpty ? "Unknown material" : lane.material) : "Empty")
                .font(.title3.weight(.semibold))
            if !lane.vendor.isEmpty || !lane.filamentName.isEmpty {
                Text([lane.vendor, lane.filamentName].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if lane.hasFilament, !lane.color.isEmpty {
                Text(lane.color.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if lane.hasFilament, let lo = lane.minNozzle, let hi = lane.maxNozzle, hi > 0 {
                Text("Nozzle \(lo)–\(hi)°").font(.caption).foregroundStyle(.secondary)
            }
            if !lane.status.isEmpty { Text(lane.status).font(.caption).foregroundStyle(.secondary) }
            if lane.inToolhead {
                Text("FEEDING THE NOZZLE").font(.caption.weight(.bold)).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(lane.inToolhead ? Color.orange.opacity(0.15) : Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(lane.inToolhead ? .orange : .clear, lineWidth: 1.5))
    }
}
#endif
