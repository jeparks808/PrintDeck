#if os(iOS)
import SwiftUI
import PrintDeckCore

/// Failure detection: turn it on, get the model, choose how eager it is, and see what it saw last.
struct FailureWatchView: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        let watch = store.failureWatch
        @Bindable var w = watch
        List {
            Section {
                Toggle("Watch prints for failures", isOn: $w.enabled)
                Toggle("Keep watching in the background", isOn: $w.background)
                    .disabled(!w.enabled)
            } footer: {
                Text("While a print runs, PrintDeck looks at a camera picture every 10 seconds for spaghetti, blobs and parts that came loose, and tells you if the print looks like it's failing. It runs on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") with nothing sent anywhere.\n\nIn the background it keeps going until the print ends: PrintDeck stays running by playing silence (it doesn't stop your music), and the model runs on the processor instead of the graphics chip, which iOS keeps for apps on screen. That uses more battery, so keep the phone charging for long prints. Open PrintDeck once a print has started; swiping it away stops the watch.")
            }

            Section {
                ModelRow(model: watch.model)
            } header: {
                Text("Model")
            } footer: {
                Text("Failure detection by [Obico](\(ObicoModel.guideURL.absoluteString)) (AGPL-3.0): the model Obico uses for every printer it watches, downloaded once from Obico's GitHub release and checked against its published checksum.")
            }

            Section {
                Picker("Sensitivity", selection: $w.sensitivity) {
                    Text("Fewer alerts").tag(0.8)
                    Text("Normal").tag(1.0)
                    Text("More alerts").tag(1.2)
                }
                Toggle("Pause the print when it's sure", isOn: $w.autoPause)
            } header: {
                Text("When it sees a failure")
            } footer: {
                Text("It always warns you first (a banner, a sound and a notification). Pausing needs a score 1.75 times higher, as Obico does. The first 5 minutes of a print are never judged: purge lines and an empty bed are easy to misread.")
            }

            Section("Last look") {
                if let c = watch.lastCheck {
                    CheckPicture(check: c)
                        .listRowInsets(EdgeInsets())
                    LabeledContent(c.test ? "Test picture" : "Picture score", value: String(format: "%.2f", c.score))
                    LabeledContent("Boxes", value: c.boxes.isEmpty ? "None" : c.boxes.map { String(format: "%.0f%%", $0.confidence * 100) }.joined(separator: ", "))
                    LabeledContent("Taken", value: c.time.formatted(date: .omitted, time: .standard))
                    if c.test, let s = watch.lastTestSeconds {
                        LabeledContent("Took", value: String(format: "%.1f s", s) + (watch.lastEngine.map { " (\($0))" } ?? ""))
                    }
                    if let cmp = watch.comparison {
                        Text(cmp).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text(watch.model.isReady ? "Nothing checked yet." : "Download the model to try it.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { await watch.test(stream: store.cameraStream, snapshot: store.cameraSnapshot) }
                } label: {
                    HStack {
                        Text("Check the camera now")
                        Spacer()
                        if watch.checking || watch.loadingModel { ProgressView() }
                    }
                }
                .disabled(!watch.model.isReady || watch.checking)
                if let p = watch.problem {
                    Text(p).font(.footnote).foregroundStyle(.red)
                }
            }

            Section {
                if watch.watching || watch.score.frames > 0 {
                    LabeledContent("This print", value: watch.score.frames < FailureScore.safeFrames
                        ? "Settling in (\(watch.score.frames) of \(FailureScore.safeFrames) pictures)"
                        : "\(watch.score.frames) pictures")
                    LabeledContent("Smoothed score", value: String(format: "%.2f", watch.score.smoothed))
                    LabeledContent("Verdict", value: watch.level.label)
                }
                if watch.history.count > 1 {
                    Sparkline(series: [SparkSeries(color: .orange, points: watch.history.map { ($0.time, $0.score) }),
                                       SparkSeries(color: .red, points: watch.history.map { ($0.time, $0.smoothed) })],
                              window: 3600, minSpan: 1, markers: [FailureScore.low, FailureScore.high])
                        .frame(height: 90)
                }
                LabeledContent("Camera's normal level", value: String(format: "%.2f over %d pictures", watch.score.normal, watch.score.normalCount))
                Button("Forget the normal level", role: .destructive) { watch.resetNormal() }
                    .disabled(watch.score.normalCount == 0)
            } header: {
                Text("This camera")
            } footer: {
                Text("Some cameras always see a box or two (a busy background). Prints that went well, or that you said looked fine, teach PrintDeck this camera's normal level, which it ignores.")
            }
        }
        .navigationTitle("Failure detection")
    }
}

private struct ModelRow: View {
    let model: FailureModelFile

    var body: some View {
        switch model.state {
        case .missing:
            Button("Download the model (202 MB)", systemImage: "arrow.down.circle") { model.download() }
        case .downloading(let f):
            VStack(alignment: .leading) {
                ProgressView(value: f) { Text("Downloading… \(Int(f * 100))%") }
                Button("Cancel", role: .cancel) { model.cancel() }.font(.footnote)
            }
        case .checking:
            HStack { Text("Checking the download…"); Spacer(); ProgressView() }
        case .ready:
            LabeledContent("Obico failure model", value: "Ready")
            Button("Delete the model", role: .destructive) { model.delete() }
        case .failed(let m):
            VStack(alignment: .leading, spacing: 6) {
                Text(m).foregroundStyle(.red).font(.footnote)
                Button("Try again", systemImage: "arrow.clockwise") { model.download() }
            }
        }
    }
}

/// The picture with what the model saw drawn on it.
struct CheckPicture: View {
    let check: FailureWatch.Check

    var body: some View {
        Image(uiImage: check.image)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    // Boxes come strongest first; only the top three get a label (they often overlap).
                    ForEach(Array(check.boxes.enumerated()), id: \.offset) { i, b in
                        let w = CGFloat(b.width) * geo.size.width, h = CGFloat(b.height) * geo.size.height
                        Rectangle()
                            .stroke(b.confidence > 0.3 ? .red : .orange, lineWidth: 2)
                            .frame(width: w, height: h)
                            .overlay(alignment: .topLeading) {
                                if i < 3 {
                                    Text(String(format: "%.0f%%", b.confidence * 100))
                                        .font(.caption2.bold()).foregroundStyle(.white)
                                        .padding(.horizontal, 3)
                                        .background(b.confidence > 0.3 ? .red : .orange)
                                }
                            }
                            .position(x: CGFloat(b.x) * geo.size.width, y: CGFloat(b.y) * geo.size.height)
                    }
                }
            }
    }
}

/// On the dashboard when a print looks like it's failing.
struct FailureBanner: View {
    @Environment(PrinterStore.self) private var store
    let alert: FailureWatch.Alert
    @State private var confirmPause = false

    var body: some View {
        let watch = store.failureWatch
        let color: Color = alert.level == .failing ? .red : .orange
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: alert.paused ? "pause.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.paused ? "Paused: the print looks like it failed"
                         : alert.level == .failing ? "The print looks like it's failing" : "Possible print failure")
                        .font(.headline)
                    Text(alert.paused ? "PrintDeck paused it. Check the camera, then resume or cancel."
                         : String(format: "Failure detection scores it %.2f. Check the camera.", watch.score.smoothed))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if let c = watch.lastCheck, !c.test {
                NavigationLink(value: Route.failureWatch) {
                    CheckPicture(check: c).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            HStack {
                if !alert.paused, store.state == .printing {
                    Button("Pause", systemImage: "pause.fill") { confirmPause = true }
                        .buttonStyle(.borderedProminent).tint(color)
                }
                Button("Looks fine", systemImage: "hand.thumbsup") { watch.looksFine() }
                    .buttonStyle(.bordered)
                Spacer()
            }
        }
        .padding()
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .padding(.top)
        .confirmationDialog("Pause the print?", isPresented: $confirmPause, titleVisibility: .visible) {
            Button("Pause") { store.pause() }
            Button("Keep printing", role: .cancel) {}
        }
    }
}

/// A small label on the dashboard's camera while it's watching.
struct FailureWatchBadge: View {
    @Environment(PrinterStore.self) private var store

    var body: some View {
        let w = store.failureWatch
        if w.watching {
            Label(w.score.frames < FailureScore.safeFrames ? "Watching" : w.level.label, systemImage: "eye")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .foregroundStyle(w.level == .fine ? .white : w.level == .warning ? .orange : .red)
                .padding(8)
        }
    }
}

extension FailureScore.Level {
    var label: String {
        switch self {
        case .fine: "Looks fine"
        case .warning: "Possible failure"
        case .failing: "Failing"
        }
    }
}
#endif
