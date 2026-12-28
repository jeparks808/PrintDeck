#if os(iOS)
import SwiftUI
import UIKit

/// Shows the printer's own touchscreen and passes your touches to it, through PrintDeck's screen mirror service on the
/// printer (tools/screen-mirror, port 8091) — the same service the iPad app uses.
@MainActor @Observable
final class ScreenMirror {
    static let port = 8091
    private(set) var image: UIImage?
    private(set) var problem: String?

    private var host: String?
    private var loop: Task<Void, Never>?
    private var touches: [(String, Int, Int)] = []
    private var sending = false
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func start(host: String?) {
        guard host != self.host || loop == nil else { return }
        stop()
        self.host = host
        guard let host, !host.isEmpty else { problem = "Not connected to a printer."; return }
        loop = Task { [weak self] in await self?.run(host) }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        touches = []
    }

    private func url(_ host: String, _ pathAndQuery: String) -> URL? {
        URL(string: "http://\(host):\(Self.port)\(pathAndQuery)")
    }

    /// One request at a time: with the last frame's tag, the service holds the request until the screen changes (up to 4 s).
    private func run(_ host: String) async {
        var etag: String?
        while !Task.isCancelled {
            let q = etag.map { "/screen.png?after=" + ($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0) } ?? "/screen.png"
            guard let u = url(host, q) else { return }
            var req = URLRequest(url: u)
            req.timeoutInterval = 8
            do {
                let (data, resp) = try await session.data(for: req)
                let http = resp as? HTTPURLResponse
                switch http?.statusCode ?? 0 {
                case 200:
                    if let img = UIImage(data: data) { image = img; problem = nil }
                    etag = http?.value(forHTTPHeaderField: "ETag")
                case 304:
                    continue
                case let code:
                    throw URLError(.badServerResponse, userInfo: ["code": code])
                }
            } catch {
                if Task.isCancelled { return }
                if (error as? URLError)?.code == .timedOut, image != nil { continue }
                etag = nil
                image = nil
                problem = "The printer's screen isn't answering. On COSMOS, install PrintDeck's screen mirror on the printer: tools/screen-mirror/install.sh \(host)"
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    // MARK: Touch

    func touch(_ action: String, at p: CGPoint) {
        guard image != nil else { return }
        // Only the latest position of a drag matters: replace a waiting move instead of piling them up.
        if action == "move", touches.last?.0 == "move" { touches.removeLast() }
        touches.append((action, Int(p.x.rounded()), Int(p.y.rounded())))
        sendTouches()
    }

    private func sendTouches() {
        guard !sending, !touches.isEmpty, let host else { return }
        let (a, x, y) = touches.removeFirst()
        guard let u = url(host, "/touch?a=\(a)&x=\(x)&y=\(y)") else { return }
        sending = true
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        Task {
            _ = try? await session.data(for: req)
            sending = false
            sendTouches()
        }
    }
}

/// How the Printer screen page shows the printer's touchscreen and the camera.
enum ScreenLayout: String, CaseIterable, Identifiable {
    case screenWithCamera, cameraWithScreen, sideBySide, screenOnly, cameraOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .screenWithCamera: "Screen large, camera small"
        case .cameraWithScreen: "Camera large, screen small"
        case .sideBySide: "Side by side"
        case .screenOnly: "Screen only"
        case .cameraOnly: "Camera only"
        }
    }
    var icon: String {
        switch self {
        case .screenWithCamera: "pip"
        case .cameraWithScreen: "pip.fill"
        case .sideBySide: "rectangle.split.2x1"
        case .screenOnly: "rectangle"
        case .cameraOnly: "camera"
        }
    }
}

/// The printer's touchscreen, live and pressable, with the camera beside it or as picture in picture (either way
/// round, like FaceTime). Tap the small window to swap; drag it to another corner. Both are remembered.
/// The Camera page is the same view, opening camera-large with the screen small, and remembering its own layout.
struct ScreenMirrorView: View {
    @Environment(PrinterStore.self) private var store
    @State private var mirror = ScreenMirror()
    @AppStorage private var layout: ScreenLayout
    @AppStorage("PDScreenPipCorner") private var corner = 3   // 0 top left, 1 top right, 2 bottom left, 3 bottom right
    private let title: String

    init(title: String = "Printer screen", layoutKey: String = "PDScreenLayout", defaultLayout: ScreenLayout = .screenWithCamera) {
        self.title = title
        _layout = AppStorage(wrappedValue: defaultLayout, layoutKey)
    }

    /// Elegoo's firmware has no touchscreen service: camera only there.
    private var shown: ScreenLayout { store.kind == .sdcp ? .cameraOnly : layout }
    private var needsScreen: Bool { shown != .cameraOnly }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                switch shown {
                case .screenOnly:
                    ScreenSurface(mirror: mirror, interactive: true)
                case .cameraOnly:
                    ZoomableCamera()
                case .sideBySide:
                    let stack = wide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
                    stack {
                        ScreenSurface(mirror: mirror, interactive: true)
                        CameraView(url: store.cameraStream, showsFPS: false)
                    }
                    .padding(8)
                case .screenWithCamera:
                    PictureInPicture(corner: $corner, size: geo.size, swap: { withAnimation(.snappy) { layout = .cameraWithScreen } }) {
                        ScreenSurface(mirror: mirror, interactive: true)
                    } small: {
                        CameraView(url: store.cameraStream, showsFPS: false)
                    }
                case .cameraWithScreen:
                    PictureInPicture(corner: $corner, size: geo.size, swap: { withAnimation(.snappy) { layout = .screenWithCamera } }) {
                        ZoomableCamera()
                    } small: {
                        ScreenSurface(mirror: mirror, interactive: false)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let on = store.snapshot?.lightOn {
                Button(on ? "Light off" : "Light on", systemImage: on ? "lightbulb.fill" : "lightbulb") { store.setLight(!on) }
            }
            if store.kind != .sdcp {
                Menu {
                    Picker("Layout", selection: $layout) {
                        ForEach(ScreenLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                } label: { Label("Layout", systemImage: layout.icon) }
            }
        }
        .onAppear { if needsScreen { mirror.start(host: store.client?.host) } }
        .onChange(of: needsScreen) { _, on in if on { mirror.start(host: store.client?.host) } else { mirror.stop() } }
        .onDisappear { mirror.stop() }
    }
}

/// A large view with a small one floating in a corner. Tap the small one to swap them; drag it to move it.
struct PictureInPicture<Main: View, Small: View>: View {
    @Binding var corner: Int
    let size: CGSize
    let swap: () -> Void
    @ViewBuilder var main: Main
    @ViewBuilder var small: Small
    @State private var drag: CGSize = .zero

    var body: some View {
        let w = max(120, min(size.width, size.height * 1.6) * 0.32)
        ZStack {
            main.frame(maxWidth: .infinity, maxHeight: .infinity)
            small
                .frame(width: w)
                .allowsHitTesting(false)   // the small window is one big swap button: nothing inside takes the touch
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.35), lineWidth: 1))
                .shadow(radius: 8)
                .overlay(alignment: .topLeading) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.footnote.weight(.bold)).padding(7)
                        .background(.black.opacity(0.6), in: Circle()).foregroundStyle(.white).padding(6)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Swap")
                .accessibilityAction { swap() }
                .offset(drag)
                // High priority, so the big view's own gestures underneath (zoom, look around, pause) never take it.
                .highPriorityGesture(TapGesture().onEnded(swap))
                .highPriorityGesture(DragGesture(minimumDistance: 8)
                    .onChanged { drag = $0.translation }
                    .onEnded { g in
                        // Land in the corner nearest to where it was let go.
                        let x = (corner % 2 == 1 ? size.width : 0) + g.predictedEndTranslation.width
                        let y = (corner >= 2 ? size.height : 0) + g.predictedEndTranslation.height
                        withAnimation(.snappy) {
                            corner = (y > size.height / 2 ? 2 : 0) + (x > size.width / 2 ? 1 : 0)
                            drag = .zero
                        }
                    })
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing][max(0, min(3, corner))])
        }
    }
}

/// The printer's screen image, scaled to fit; with `interactive`, touches are passed to the printer.
struct ScreenSurface: View {
    let mirror: ScreenMirror
    let interactive: Bool
    @State private var lastMove = Date.distantPast
    @State private var down = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let img = mirror.image {
                    let size = fit(img.size, in: geo.size)
                    Image(uiImage: img)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: size.width, height: size.height)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                            let p = screenPoint(g.location, view: size, screen: img.size)
                            if !down {
                                down = true
                                mirror.touch("down", at: p)
                            } else if Date().timeIntervalSince(lastMove) > 0.05 {   // ~20 a second is plenty to scroll
                                lastMove = Date()
                                mirror.touch("move", at: p)
                            }
                        }.onEnded { g in
                            down = false
                            mirror.touch("up", at: screenPoint(g.location, view: size, screen: img.size))
                        })
                        .allowsHitTesting(interactive)
                } else {
                    VStack(spacing: 10) {
                        if mirror.problem == nil { ProgressView() } else { Image(systemName: "display.trianglebadge.exclamationmark").font(.largeTitle) }
                        Text(mirror.problem ?? "Connecting to the printer's screen…")
                            .font(.footnote).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .padding()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(mirror.image.map { $0.size.width / max(1, $0.size.height) } ?? 480 / 272, contentMode: .fit)
    }

    private func fit(_ img: CGSize, in box: CGSize) -> CGSize {
        let scale = min(box.width / max(1, img.width), box.height / max(1, img.height))
        return CGSize(width: img.width * scale, height: img.height * scale)
    }

    private func screenPoint(_ p: CGPoint, view: CGSize, screen: CGSize) -> CGPoint {
        CGPoint(x: max(0, min(screen.width - 1, p.x / max(1, view.width) * screen.width)),
                y: max(0, min(screen.height - 1, p.y / max(1, view.height) * screen.height)))
    }
}
#endif
