#if os(iOS)
import SwiftUI
import PrintDeckCore

struct DashboardView: View {
    @Environment(PrinterStore.self) private var store
    @State private var confirmClear = false
    @AppStorage("PDCameraOn") private var cameraOn = true
    @AppStorage("PDKeepAwake") private var keepAwake = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    private let columns = [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)]

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $store.navPath) {
            ScrollView {
                if !store.connected, store.snapshot == nil {
                    ConnectingBanner()
                        .padding(.horizontal)
                }
                if let e = store.jobEvent {
                    JobEventBanner(event: e) { store.jobEvent = nil }
                        .padding(.horizontal)
                }
                if let a = store.failureWatch.alert {
                    FailureBanner(alert: a)
                        .padding(.horizontal)
                }
                LazyVGrid(columns: columns, spacing: 14) {
                    Card {
                        NavigationLink(value: Route.camera) {
                            // The whole picture is the button: tap anywhere on it to open the Camera page.
                            CameraView(url: store.cameraStream).clipShape(RoundedRectangle(cornerRadius: 10))
                                .allowsHitTesting(false)
                                .overlay(alignment: .bottomLeading) { FailureWatchBadge() }
                                .overlay(alignment: .topTrailing) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.body.weight(.semibold))
                                        .frame(width: 40, height: 40)
                                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                                        .foregroundStyle(.white)
                                        .padding(8)
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                    JobCard()
                    TemperatureCard()
                    if store.snapshot?.lanes.isEmpty == false { CanvasCard() }
                    ControlsCard()
                    if store.objects.hasBedMesh { MeshCard() }
                    DesignCard()
                    SliceCard()
                }
                .padding()
            }
            .background(Color(white: 0.06))
            .navigationTitle(store.printerName ?? store.client?.host ?? "PrintDeck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { StatePill(state: store.state, connected: store.connected) }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // A portrait iPhone has room for three buttons: Printer screen moves into the menu there.
                    NavigationLink(value: Route.machine) { Label("Move / Home", systemImage: "move.3d") }
                    if sizeClass == .regular, store.kind != .sdcp {
                        NavigationLink(value: Route.screen) { Label("Printer screen", systemImage: "hand.tap") }
                    }
                    NavigationLink(value: Route.files) { Label("Files", systemImage: "folder") }
                    Menu {
                        if sizeClass != .regular, store.kind != .sdcp {
                            NavigationLink(value: Route.screen) { Label("Printer screen", systemImage: "hand.tap") }
                        }
                        NavigationLink(value: Route.design) { Label("Design", systemImage: "cube.transparent") }
                        NavigationLink(value: Route.slice) { Label("Slice", systemImage: "square.3.layers.3d") }
                        NavigationLink(value: Route.failureWatch) { Label("Failure detection", systemImage: "eye") }
                        Toggle(isOn: $cameraOn) { Label("Camera", systemImage: "video") }
                        Toggle(isOn: $keepAwake) { Label("Keep screen awake", systemImage: "sun.max") }
                        Button("Reconnect", systemImage: "arrow.clockwise") { store.reconnect() }
                        Button("Clear local cache…", systemImage: "trash") { confirmClear = true }
                        Divider()
                        Button("Change printer…", systemImage: "printer") { store.showConnect = true }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                }
            }
            .refreshable { await store.refreshFiles() }
            // Every screen is pushed from here, by value: one tap pushes exactly one screen.
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .files: FilesView()
                case .bedMesh: MeshView()
                case .temperatures: TemperaturesView()
                case .machine: MachineView()
                case .screen: ScreenMirrorView()
                case .camera: FullCameraView()
                case .history: HistoryView()
                case .toolpath(let path, let live): ToolpathView(path: path, live: live)
                case .canvas: CanvasView()
                case .design: DesignView()
                case .slice: SliceView()
                case .failureWatch: FailureWatchView()
                }
            }
            .navigationDestination(for: PrintFile.self) { FileDetailView(file: $0) }
            .sheet(isPresented: $store.showConnect) { ConnectView(onDone: { store.showConnect = false }) }
            .fullScreenCover(isPresented: Binding(get: { store.jobAlert != nil }, set: { if !$0 { store.jobAlert = nil } })) {
                if let e = store.jobAlert { JobAlertView(event: e) { store.jobAlert = nil } }
            }
            .confirmationDialog("Clear local cache?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear", role: .destructive) { store.clearCache() }
            } message: {
                Text("Removes saved thumbnails and 3D toolpaths from this device. Nothing on the printer changes.")
            }
            .onChange(of: keepAwake, initial: true) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .alert("The printer refused that", isPresented: Binding(get: { store.actionError != nil },
                                                               set: { if !$0 { store.actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(store.actionError ?? "") }
        }
    }
}

enum Route: Hashable {
    case files
    case bedMesh
    case temperatures
    case machine
    case screen
    case camera
    case history
    case toolpath(path: String, live: Bool)
    case canvas
    case design
    case slice
    case failureWatch
}

/// The full-screen version of a job event, as the iPad app shows it.
struct JobAlertView: View {
    @Environment(PrinterStore.self) private var store
    let event: PrinterStore.JobEvent
    let close: () -> Void

    var body: some View {
        let (icon, color): (String, Color) = switch event.state {
        case .complete: ("checkmark.circle.fill", .green)
        case .error: ("exclamationmark.octagon.fill", .red)
        case .paused: ("pause.circle.fill", .yellow)
        default: ("xmark.circle.fill", .orange)
        }
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: icon).font(.system(size: 90)).foregroundStyle(color)
            Text(event.title).font(.largeTitle.weight(.bold))
            Text(event.detail).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            CameraView(url: store.cameraStream, showsFPS: false)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 520)
            Spacer()
            if event.state == .paused {
                Button("Resume", systemImage: "play.fill") { store.resume(); close() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Button("OK", action: close).buttonStyle(.bordered).controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color.opacity(0.12).ignoresSafeArea())
        .background(Color.black.ignoresSafeArea())
    }
}

/// "Print finished" and friends, until you dismiss it.
struct JobEventBanner: View {
    let event: PrinterStore.JobEvent
    let dismiss: () -> Void
    private var look: (String, Color) {
        switch event.state {
        case .complete: ("checkmark.circle.fill", .green)
        case .error: ("exclamationmark.octagon.fill", .red)
        case .paused: ("pause.circle.fill", .yellow)
        default: ("xmark.circle.fill", .orange)
        }
    }

    var body: some View {
        let (icon, color) = look
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading) {
                Text(event.title).font(.headline)
                Text(event.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly)
        }
        .padding()
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .padding(.top)
    }
}

/// The Camera page: the camera large with the printer's touchscreen as picture in picture (tap it to swap, drag it
/// to a corner; the ••• layout menu also has side by side and camera only).
struct FullCameraView: View {
    var body: some View {
        ScreenMirrorView(title: "Camera", layoutKey: "PDCameraLayout", defaultLayout: .cameraWithScreen)
    }
}

/// The camera as big as its space allows. Pinch to zoom, drag to look around while zoomed, double-tap to go back to
/// the whole picture, tap to pause.
struct ZoomableCamera: View {
    @Environment(PrinterStore.self) private var store
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraView(url: store.cameraStream, tapToPause: true)
                .scaleEffect(zoom)
                .offset(offset)
                .gesture(MagnifyGesture()
                    .onChanged { zoom = min(5, max(1, baseZoom * $0.magnification)) }
                    .onEnded { _ in
                        baseZoom = zoom
                        if zoom == 1 { offset = .zero; baseOffset = .zero }
                    })
                .simultaneousGesture(DragGesture()
                    .onChanged { g in
                        guard zoom > 1 else { return }
                        offset = CGSize(width: baseOffset.width + g.translation.width,
                                        height: baseOffset.height + g.translation.height)
                    }
                    .onEnded { _ in baseOffset = offset })
                .onTapGesture(count: 2) {
                    withAnimation(.snappy) { zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero }
                }
        }
        .clipped()
    }
}

struct ConnectingBanner: View {
    @Environment(PrinterStore.self) private var store
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            VStack(alignment: .leading) {
                Text("Connecting to \(store.address)…")
                if let e = store.lastError { Text(e).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
        }
        .padding()
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .padding(.top)
    }
}

struct StatePill: View {
    let state: JobState
    let connected: Bool
    private var look: (String, Color) {
        guard connected else { return ("Offline", .gray) }
        return switch state {
        case .printing: ("Printing", .blue)
        case .paused: ("Paused", .yellow)
        // Klipper keeps saying "cancelled" / "complete" until the next print; the printer is free, so say so
        // (the job card still tells how the last print ended).
        case .complete, .cancelled: ("Ready", .green)
        case .error, .notReady: (state.label, .red)
        default: (state.label, .green)
        }
    }

    var body: some View {
        let (text, color) = look
        Text(text)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(color)
            .overlay(Capsule().stroke(color, lineWidth: 1.5))
    }
}

/// A rounded dark panel, like the iPad app's cards.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: Job

struct JobCard: View {
    @Environment(PrinterStore.self) private var store
    @State private var confirmCancel = false

    var body: some View {
        let s = store.snapshot
        Card(title: s?.state.isActive == true ? "Current job" : "Job") {
            if let s, !s.filename.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Thumbnail(url: store.thumbnailURL(for: s.filename), fallback: store.pictureFallback(for: s.filename), key: store.pictureKey(s.filename))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PrintFile(path: s.filename, modified: .now, size: 0).displayName)
                            .font(.headline).lineLimit(2)
                        Text(statusLine(s)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if s.state.isActive || s.state == .complete {
                        Text("\(Int((s.progress * 100).rounded(.down)))%")
                            .font(.system(size: 34, weight: .light).monospacedDigit())
                    }
                }
                if s.state.isActive {
                    ProgressView(value: s.progress).tint(.blue)
                    HStack {
                        if let l = s.currentLayer, let t = s.totalLayer, t > 0 { Text("Layer \(l) of \(t)") }
                        Spacer()
                        Text("Elapsed \(formatDuration(s.printDuration))")
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    HStack {
                        if s.state == .paused {
                            Button("Resume", systemImage: "play.fill") { store.resume() }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Pause", systemImage: "pause.fill") { store.pause() }
                                .buttonStyle(.bordered)
                        }
                        Button("Cancel", systemImage: "xmark", role: .destructive) { confirmCancel = true }
                            .buttonStyle(.bordered)
                        Spacer()
                    }
                    .disabled(store.actionRunning)
                }
                if !s.message.isEmpty, s.state != .printing {
                    Text(s.message).font(.caption).foregroundStyle(.orange)
                }
                NavigationLink(value: Route.toolpath(path: s.filename, live: true)) {
                    Label(s.state.isActive ? "Follow in 3D" : "View in 3D", systemImage: "cube.transparent")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
            } else {
                Text(store.connected ? "Nothing printing. Start a print from Files." : "—")
                    .foregroundStyle(.secondary)
            }
            if store.connected {
                Divider()
                NavigationLink(value: Route.history) {
                    HStack {
                        Label("Print history", systemImage: "clock.arrow.circlepath")
                        Spacer()
                        if let life = store.lifetimePrintTime {
                            Text("Lifetime \(formatLifetime(life))").foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .font(.subheadline)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: store.connected) { if store.connected, store.totals == nil { await store.loadHistory() } }
        .confirmationDialog("Cancel this print?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel print", role: .destructive) { store.cancel() }
            Button("Keep printing", role: .cancel) {}
        } message: { Text("The printer stops and the job can't be resumed.") }
    }

    private func statusLine(_ s: PrinterSnapshot) -> String {
        switch s.state {
        case .printing, .paused:
            guard let left = store.remaining else { return s.state.label }
            let finish = Date().addingTimeInterval(left).formatted(date: .omitted, time: .shortened)
            return "\(formatDuration(left)) left · done ≈ \(finish)"
        case .complete: return "Finished in \(formatDuration(s.printDuration))"
        case .cancelled: return "Cancelled after \(formatDuration(s.printDuration))"
        default: return s.state.label
        }
    }
}

// MARK: Temperatures

enum HeaterKind: String, Identifiable {
    case nozzle, bed
    var id: String { rawValue }
    var title: String { self == .nozzle ? "Nozzle" : "Bed" }
    var presets: [Int] { self == .nozzle ? [0, 190, 210, 220, 240, 260] : [0, 55, 60, 70, 80, 100] }
    var maximum: Int { self == .nozzle ? 300 : 120 }
}

struct TemperatureCard: View {
    @Environment(PrinterStore.self) private var store
    @State private var editing: HeaterKind?

    var body: some View {
        let s = store.snapshot
        Card(title: "Temperatures") {
            HStack(spacing: 10) {
                TempTile(name: "Nozzle", value: s?.nozzle?.temperature, target: s?.nozzle?.target, color: .orange) { editing = .nozzle }
                TempTile(name: "Bed", value: s?.bed?.temperature, target: s?.bed?.target, color: .red) { editing = .bed }
                if s?.chamber != nil || store.objects.chamberSensor != nil {
                    TempTile(name: "Chamber", value: s?.chamber, target: nil, color: .cyan, action: nil)
                }
            }
            NavigationLink(value: Route.temperatures) {
                VStack(alignment: .leading, spacing: 6) {
                    Sparkline(series: store.tempLines.map { store.series($0) }, window: store.historySpan, minSpan: 10)
                        .frame(height: 110)
                    HStack {
                        TempKey(lines: store.tempLines)
                        Spacer()
                        Text("Separate graphs").font(.caption2).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("Last \(spanText(store.historySpan)), newest on the right. Tap the nozzle or bed to set a temperature.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .sheet(item: $editing) { kind in TargetSheet(kind: kind).presentationDetents([.medium]) }
    }
}

struct TempTile: View {
    let name: String
    let value: Double?
    let target: Double?
    let color: Color
    let action: (() -> Void)?

    var body: some View {
        Button { action?() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(value.map { String(format: "%.0f°", $0) } ?? "–")
                    .font(.system(size: 30, weight: .light).monospacedDigit())
                    .foregroundStyle(heating ? color : .primary)
                Text(target.map { $0 > 0 ? String(format: "→ %.0f°", $0) : "off" } ?? "no heater")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }

    private var heating: Bool { (target ?? 0) > 0 }
}

struct TargetSheet: View {
    let kind: HeaterKind
    @Environment(PrinterStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var custom = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Presets") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))]) {
                        ForEach(kind.presets, id: \.self) { t in
                            Button(t == 0 ? "Off" : "\(t)°") { set(t) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                Section("Custom") {
                    Stepper("\(custom)°", value: $custom, in: 0...kind.maximum, step: 5)
                    Button("Set \(custom)°") { set(custom) }
                }
            }
            .navigationTitle("\(kind.title) temperature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onAppear {
                let cur = kind == .nozzle ? store.snapshot?.nozzle?.target : store.snapshot?.bed?.target
                custom = Int(cur ?? 0)
            }
        }
    }

    private func set(_ t: Int) {
        if kind == .nozzle { store.setNozzle(t) } else { store.setBed(t) }
        dismiss()
    }
}

// MARK: Fans, light, speed

struct ControlsCard: View {
    @Environment(PrinterStore.self) private var store

    private let speeds: [(String, Int)] = [("Silent", 50), ("Balanced", 100), ("Sport", 130), ("Ludicrous", 160)]

    var body: some View {
        let s = store.snapshot
        Card(title: "Fans, light and speed") {
            if let v = s?.partFan {
                FanRow(name: "Part", value: v) { store.setPartFan($0) }
            }
            if let name = store.objects.auxFan, let v = s?.auxFan {
                FanRow(name: "Aux", value: v) { store.setFan(name, $0) }
            }
            if let name = store.objects.caseFan, let v = s?.caseFan {
                FanRow(name: "Case", value: v) { store.setFan(name, $0) }
            }
            if let on = s?.lightOn {
                Toggle("Case light", isOn: Binding(get: { on }, set: { store.setLight($0) }))
            }
            VStack(alignment: .leading, spacing: 6) {
                SpeedRow(value: s?.speedFactor ?? 1) { store.setSpeed($0) }
                HStack(spacing: 6) {
                    ForEach(speeds, id: \.1) { name, pct in
                        let current = Int(((s?.speedFactor ?? 1) * 100).rounded()) == pct
                        Button { store.setSpeed(pct) } label: {
                            VStack(spacing: 0) {
                                Text(name)
                                // As the iPad's speed page: the percentage and what it's for.
                                Text("\(pct)% · \(["quiet", "normal", "fast", "max"][speeds.firstIndex { $0.1 == pct } ?? 0])")
                                    .font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .tint(current ? .orange : .gray)
                    }
                }
            }
        }
        .disabled(!store.connected)
    }
}

/// Print speed from 20 % to 200 %, sent when you let go; holds your value until the printer reports it, like FanRow.
struct SpeedRow: View {
    let value: Double
    let set: (Int) -> Void
    @State private var dragging: Double?
    @State private var sent: Double?
    @State private var sentAt = Date.distantPast

    private var shown: Double { dragging ?? sent ?? value }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Print speed \(Int((shown * 100).rounded()))%").font(.subheadline.monospacedDigit())
            Slider(value: Binding(get: { min(2, max(0.2, shown)) }, set: { dragging = $0 }), in: 0.2...2, step: 0.05,
                   label: { Text("Print speed") },
                   minimumValueLabel: { Text("20%").font(.caption2) },
                   maximumValueLabel: { Text("200%").font(.caption2) }) { editing in
                if !editing, let d = dragging {
                    set(Int((d * 100).rounded()))
                    sent = d
                    sentAt = Date()
                    dragging = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if Date().timeIntervalSince(sentAt) >= 4.9 { sent = nil }
                    }
                }
            }
        }
        .onChange(of: value) { _, new in
            if let s = sent, abs(new - s) < 0.01 { sent = nil }
        }
    }
}

/// A fan with a slider. The printer is only told when you let go.
///
/// After you let go, the slider keeps your value until the printer reports it (or for a few seconds, if it never does):
/// the printer's last reported speed is up to a poll behind, and showing it made the slider jump back to where it
/// started, as if the drag hadn't worked.
struct FanRow: View {
    let name: String
    let value: Double
    let set: (Double) -> Void
    @State private var dragging: Double?
    @State private var sent: Double?
    @State private var sentAt = Date.distantPast

    private var shown: Double { dragging ?? sent ?? value }

    var body: some View {
        HStack {
            Text(name).frame(width: 50, alignment: .leading)
            Slider(value: Binding(get: { shown }, set: { dragging = $0 }), in: 0...1, step: 0.05) { editing in
                if !editing, let d = dragging {
                    set(d)
                    sent = d
                    sentAt = Date()
                    dragging = nil
                    // Give up waiting after 5 s and show what the printer reports (a print's own M106 can override it).
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if Date().timeIntervalSince(sentAt) >= 4.9 { sent = nil }
                    }
                }
            }
            Text("\(Int((shown * 100).rounded()))%")
                .font(.callout.monospacedDigit()).frame(width: 48, alignment: .trailing)
        }
        .onChange(of: value) { _, new in
            // M106 rounds to 1/255, so "close" counts as confirmed.
            if let s = sent, abs(new - s) < 0.03 { sent = nil }
        }
    }
}
#endif
