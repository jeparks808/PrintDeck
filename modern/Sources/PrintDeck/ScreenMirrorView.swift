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

struct ScreenMirrorView: View {
    @Environment(PrinterStore.self) private var store
    @State private var mirror = ScreenMirror()
    @State private var lastMove = Date.distantPast
    @State private var down = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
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
        .navigationTitle("Printer screen")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { mirror.start(host: store.client?.host) }
        .onDisappear { mirror.stop() }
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
