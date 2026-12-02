#if os(iOS)
import SwiftUI
import PrintDeckCore

/// The Slice page's Check tab: what the model looks like to the printer with advice (rules, then Claude), and two
/// beta simulations of the slice: will it print, and how strong it is.
struct SliceCheckView: View {
    @Environment(PrinterStore.self) private var store
    @State private var settings = false
    @State private var load: StrengthTest.Load = .push
    @AppStorage("PDStrengthNewtons") private var newtons = 20.0
    @AppStorage("PDStrengthAngle") private var angle = 0.0

    var body: some View {
        let s = store.slice
        let _ = s.revision
        List {
            modelSection(s)
            claudeSection(s)
            printSection(s)
            strengthSection(s)
        }
        .onAppear { s.refreshCheck() }
        .onChange(of: s.revision) { s.refreshCheck() }
        .sheet(isPresented: $settings) { NavigationStack { AISettingsView() } }
    }

    // MARK: Model and rules

    @ViewBuilder private func modelSection(_ s: SliceStore) -> some View {
        Section {
            if let r = s.report {
                LabeledContent("Size", value: String(format: "%.0f × %.0f × %.0f mm", r.size.x, r.size.y, r.size.z))
                LabeledContent("On the plate", value: String(format: "%.0f mm²", r.baseArea))
                LabeledContent("Overhangs past \(Int(r.supportAngle))°", value: String(format: "%.0f mm²", r.overhangArea))
                if s.advice.isEmpty {
                    Label("Nothing to change for this model", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
                ForEach(s.advice) { a in AdviceRow(advice: a) { s.apply(a) } }
            } else {
                ProgressView()
            }
        } header: { Text("Model check") } footer: {
            Text("From the model's shape and these settings, on this phone. Speeds follow the layer height: \(speedText()).")
        }
    }

    private func speedText() -> String {
        let cur = SliceSettings.current
        guard (cur["flowLimit"]?.double ?? 0) > 0 else { return "off" }
        return String(format: "up to %.0f mm/s at %.2f mm layers", SpeedPlan.cap(cur), cur["layerHeight"]?.double ?? 0)
    }

    // MARK: Claude

    @ViewBuilder private func claudeSection(_ s: SliceStore) -> some View {
        let ai = AIService.shared
        Section {
            if s.claudeBusy {
                HStack { ProgressView(); Text("Claude is looking at it…").foregroundStyle(.secondary) }
            } else if ai.hasKey {
                Button(s.claude == nil ? "Ask Claude for better settings" : "Ask again", systemImage: "sparkles") { s.askClaude() }
                    .disabled(s.report == nil)
            } else {
                Button("Add a Claude API key to ask", systemImage: "key") { settings = true }
            }
            if let e = s.claudeError { Text(e).font(.callout).foregroundStyle(.red) }
            if let a = s.claude {
                if !a.summary.isEmpty { Text(a.summary).font(.callout) }
                ForEach(a.suggestions) { g in AdviceRow(advice: g) { s.apply(g) } }
                if a.suggestions.count > 1 {
                    Button("Apply all \(a.suggestions.count)") { for g in a.suggestions { s.apply(g) } }
                }
                ForEach(a.risks, id: \.self) { r in Label(r, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            }
        } header: {
            HStack { Text("Claude's advice"); Spacer(); Button("AI settings") { settings = true }.font(.caption) }
        } footer: {
            Text("Sends the model's measurements and your settings (not the model itself). Suggestions stay within each setting's range; check them before printing.")
        }
    }

    // MARK: Beta simulations

    @ViewBuilder private func printSection(_ s: SliceStore) -> some View {
        Section {
            if s.result == nil || s.isStale {
                Text(s.result == nil ? "Slice the plate to check it." : "Slice again to check the new settings.").foregroundStyle(.secondary)
            } else if let p = s.printCheck {
                HStack {
                    Text("\(p.score)").font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(scoreColor(p.score))
                    VStack(alignment: .leading) {
                        Text(p.score >= 80 ? "Should print well" : p.score >= 55 ? "Might have trouble" : "Likely to fail").font(.headline)
                        Text("out of 100 (an estimate)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if p.findings.isEmpty { Label("No problems found", systemImage: "checkmark.circle").foregroundStyle(.green) }
                ForEach(p.findings) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(f.title, systemImage: f.level == .risk ? "xmark.octagon.fill" : f.level == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(f.level == .risk ? .red : f.level == .warning ? .orange : .secondary)
                            .font(.subheadline.weight(.semibold))
                        Text(f.detail).font(.caption).foregroundStyle(.secondary)
                        if let fix = f.fix, let k = fix.key, let v = fix.value {
                            Button(SliceAdvice.describe(k, v)) { s.apply(fix) }.font(.caption).buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            } else {
                ProgressView()
            }
        } header: { BetaHeader(title: "Will it print?") } footer: {
            Text("Looks at every layer of the slice for plastic laid down over nothing, tipping, thin towers, warping and the first layer. Beta: not to be fully trusted.")
        }
    }

    @ViewBuilder private func strengthSection(_ s: SliceStore) -> some View {
        Section {
            if s.toolpath == nil || s.isStale {
                Text(s.toolpath == nil ? "Slice the plate to test it." : "Slice again to test the new settings.").foregroundStyle(.secondary)
            } else {
                Picker("Load", selection: $load) { ForEach(StrengthTest.Load.allCases) { Text($0.rawValue).tag($0) } }
                Stepper(String(format: "Force  %.0f N (≈ %.1f kg)", newtons, newtons / 9.81), value: $newtons, in: 1...2000, step: newtons < 50 ? 5 : 25)
                if load == .push {
                    Picker("Direction", selection: $angle) {
                        Text("→ X").tag(0.0); Text("↑ Y").tag(90.0); Text("← −X").tag(180.0); Text("↓ −Y").tag(270.0)
                    }
                    .pickerStyle(.segmented)
                }
                Button("Run the test", systemImage: "hammer") { s.runStrength(load, newtons: newtons, angle: angle) }
                if let r = s.strength, !r.layers.isEmpty {
                    let w = r.layers[r.weakest]
                    HStack {
                        Text(String(format: "%.1f×", min(r.safety, 99))).font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(r.safety >= 3 ? .green : r.safety >= 1.5 ? .orange : .red)
                        VStack(alignment: .leading) {
                            Text(r.safety >= 3 ? "Should hold" : r.safety >= 1 ? "Close to its limit" : "Would break").font(.headline)
                            Text(String(format: "Weakest at %.1f mm up (layer %d); breaks near %.0f N", w.z, r.weakest + 1, min(r.breakingForce, 99999)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    StrengthChart(report: r).frame(height: 90)
                    if let b = r.bucklingForce { Text(String(format: "Buckling near %.0f N", b)).font(.caption).foregroundStyle(.secondary) }
                    ForEach(r.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    if SliceSettings.number("smartSupports") > 0 {
                        Text("Smart supports are counted as part of the model here, so the lower layers look a little stronger than they are.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { BetaHeader(title: "Strength test") } footer: {
            Text("Uses each layer's real walls and infill, and treats the bond between layers as the weak point. Beta: an estimate, not to be fully trusted.")
        }
    }

    private func scoreColor(_ s: Int) -> Color { s >= 80 ? .green : s >= 55 ? .orange : .red }
}

private struct BetaHeader: View {
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Text("BETA").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.orange.opacity(0.25), in: Capsule()).foregroundStyle(.orange)
        }
    }
}

private struct AdviceRow: View {
    let advice: SliceAdvice
    let apply: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(advice.title).font(.subheadline.weight(.semibold))
                if !advice.why.isEmpty { Text(advice.why).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if advice.key != nil { Button("Apply", action: apply).buttonStyle(.bordered).controlSize(.small) }
        }
    }
}

/// Safety factor by height (bottom left to top right): the lower the bar, the weaker that layer.
private struct StrengthChart: View {
    let report: StrengthTest.Report
    var body: some View {
        Canvas { ctx, size in
            let L = report.layers
            guard L.count > 1 else { return }
            let cap: Float = 6
            let w = size.width / CGFloat(L.count)
            for (i, l) in L.enumerated() {
                let f = CGFloat(min(cap, l.safety) / cap)
                let h = max(1, f * size.height)
                let c: Color = l.safety >= 3 ? .green : l.safety >= 1.5 ? .orange : .red
                ctx.fill(Path(CGRect(x: CGFloat(i) * w, y: size.height - h, width: max(1, w), height: h)), with: .color(c.opacity(i == report.weakest ? 1 : 0.55)))
            }
            let y = size.height * (1 - 1 / CGFloat(cap))
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.red.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        .overlay(alignment: .bottomLeading) { Text("bottom").font(.system(size: 9)).foregroundStyle(.secondary) }
        .overlay(alignment: .bottomTrailing) { Text("top").font(.system(size: 9)).foregroundStyle(.secondary) }
        .overlay(alignment: .topLeading) { Text("safety by layer (dashed: breaks)").font(.system(size: 9)).foregroundStyle(.secondary) }
    }
}
#endif
