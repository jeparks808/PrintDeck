#if os(iOS)
import Foundation
import Observation
import UIKit
import CryptoKit
import AVFoundation
import AudioToolbox
import UserNotifications
import PrintDeckCore

/// The newest picture each camera stream showed in the app, so failure detection can look at the picture already on
/// screen instead of opening a second connection (the Centauri Carbon's camera serves few viewers at once).
@MainActor
enum CameraFrames {
    private static var latest: [URL: (data: Data, time: Date)] = [:]

    static func record(_ data: Data, from url: URL) { latest[url] = (data, Date()) }

    static func recent(from url: URL, within seconds: TimeInterval) -> Data? {
        guard let f = latest[url], Date().timeIntervalSince(f.time) <= seconds else { return nil }
        return f.data
    }

    /// One picture from the camera: the one on screen if it's fresh, else the snapshot address, else the first
    /// whole frame of the stream.
    static func grab(stream: URL?, snapshot: URL?) async throws -> Data {
        if let stream, let d = recent(from: stream, within: 3) { return d }
        if let snapshot {
            var req = URLRequest(url: snapshot, timeoutInterval: 8)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (d, r) = try await URLSession.shared.data(for: req)
            if (r as? HTTPURLResponse)?.statusCode == 200, !d.isEmpty { return d }
        }
        guard let stream else { throw FailureWatch.Problem("This printer has no camera.") }
        return try await OneFrame.grab(stream)
    }
}

/// Reads an MJPEG stream just long enough for one whole picture, then hangs up (10 s at most). A delegate data task,
/// as the camera view uses: URLSession treats multipart/x-mixed-replace specially, and its async byte reader can sit
/// on such a stream without handing anything over.
private final class OneFrame: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var splitter = MJPEGSplitter()
    private var continuation: CheckedContinuation<Data, Error>?
    private let lock = NSLock()

    static func grab(_ url: URL) async throws -> Data {
        let me = OneFrame()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: me, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withCheckedThrowingContinuation { c in
            me.continuation = c
            session.dataTask(with: url).resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                me.finish(.failure(FailureWatch.Problem("The camera didn't send a picture.")))
            }
        }
    }

    private func finish(_ r: Result<Data, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let frame = splitter.append(data).last
        lock.unlock()
        if let frame { finish(.success(frame)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.failure(error ?? FailureWatch.Problem("The camera hung up before sending a picture.")))
    }
}

/// Obico's model on this device: downloaded once (202 MB) from Obico's GitHub release and checked against its
/// published SHA-256, kept in Application Support (not backed up).
@MainActor @Observable
final class FailureModelFile {
    enum State: Equatable {
        case missing
        case downloading(Double)
        case checking
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    @ObservationIgnored private var task: URLSessionDownloadTask?

    nonisolated static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FailureModel", isDirectory: true)
        return dir.appendingPathComponent("obico-\(ObicoModel.weightsSHA256.prefix(12)).darknet")
    }

    init() {
        let size = (try? FileManager.default.attributesOfItem(atPath: Self.url.path)[.size] as? NSNumber)?.int64Value
        state = size == ObicoModel.weightsBytes ? .ready : .missing
    }

    var isReady: Bool { state == .ready }

    func download() {
        switch state {
        case .downloading, .checking, .ready: return
        default: break
        }
        state = .downloading(0)
        let t = URLSession.shared.downloadTask(with: ObicoModel.weightsURL) { [weak self] tmp, response, error in
            // The temporary file goes away when this returns: move it somewhere of ours first.
            var kept: URL?
            if let tmp, (response as? HTTPURLResponse)?.statusCode == 200 {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { kept = dest }
            }
            let message = error?.localizedDescription
                ?? (kept == nil ? "The download failed (\((response as? HTTPURLResponse)?.statusCode ?? 0))." : nil)
            Task { @MainActor in self?.downloaded(kept, message) }
        }
        task = t
        t.resume()
        Task { [weak self] in
            while let self, case .downloading = self.state, let t = self.task {
                self.state = .downloading(t.progress.fractionCompleted)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = .missing
    }

    func delete() {
        try? FileManager.default.removeItem(at: Self.url)
        state = .missing
    }

    private func downloaded(_ file: URL?, _ message: String?) {
        task = nil
        guard let file else {
            if state != .missing { state = .failed(message ?? "The download failed.") }   // not after Cancel
            return
        }
        state = .checking
        Task.detached(priority: .utility) {
            let ok = Self.sha256(of: file) == ObicoModel.weightsSHA256
            var problem: String? = ok ? nil : "The download didn't match Obico's published checksum."
            if ok {
                do {
                    var dest = Self.url
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: file, to: dest)
                    var v = URLResourceValues()
                    v.isExcludedFromBackup = true
                    try? dest.setResourceValues(v)
                } catch {
                    problem = error.localizedDescription
                }
            }
            try? FileManager.default.removeItem(at: file)
            await MainActor.run { self.state = problem.map(State.failed) ?? .ready }
        }
    }

    nonisolated static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let d = try? h.read(upToCount: 4 << 20), !d.isEmpty { hasher.update(data: d) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Watches the camera while a print runs and says when it looks like it's failing: a picture every 10 seconds,
/// through Obico's model on this device, scored by Obico's rules (FailureScore). It only runs while PrintDeck is
/// open on screen (iOS stops apps in the background), so keep the screen awake on a stand to use it.
@MainActor @Observable
final class FailureWatch {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    /// A check: the picture, what the model saw in it, and the print's score after it.
    struct Check {
        let time: Date
        let image: UIImage
        let boxes: [FailureBox]
        var score: Double { Double(boxes.reduce(0) { $0 + $1.confidence }) }
        /// A test of one picture (Check now, or a picture from a link): not part of any print's score.
        let test: Bool
    }

    /// The banner on the dashboard.
    struct Alert: Equatable {
        let level: FailureScore.Level
        let paused: Bool
    }

    static let interval: TimeInterval = 10
    let model = FailureModelFile()

    var enabled = UserDefaults.standard.bool(forKey: "PDFailureWatch") {
        didSet { UserDefaults.standard.set(enabled, forKey: "PDFailureWatch"); keepRunning() }
    }
    /// Obico's sensitivity: 0.8 (fewer alerts) to 1.2 (more).
    var sensitivity = UserDefaults.standard.object(forKey: "PDFailureSensitivity") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(sensitivity, forKey: "PDFailureSensitivity") }
    }
    /// Pause the print when the model is sure (1.75 × what it takes to warn).
    var autoPause = UserDefaults.standard.bool(forKey: "PDFailureAutoPause") {
        didSet { UserDefaults.standard.set(autoPause, forKey: "PDFailureAutoPause") }
    }
    /// Keep PrintDeck running in the background while it watches a print.
    var background = UserDefaults.standard.object(forKey: "PDFailureBackground") as? Bool ?? true {
        didSet { UserDefaults.standard.set(background, forKey: "PDFailureBackground"); keepRunning() }
    }

    private(set) var score = FailureScore()
    private(set) var level: FailureScore.Level = .fine
    private(set) var lastCheck: Check?
    /// Recent scores for the graph: (time, picture's score, smoothed score).
    private(set) var history: [(time: Date, score: Double, smoothed: Double)] = []
    private(set) var checking = false
    private(set) var loadingModel = false
    private(set) var problem: String?
    var alert: Alert?

    @ObservationIgnored private var detector: (any FailureEngine)?
    /// Tests only: "GPU" or "CPU" instead of choosing by whether the app is on screen.
    @ObservationIgnored var forcedEngine: String?
    @ObservationIgnored private var scoreKey = ""
    private var printing = false
    @ObservationIgnored private var printName = ""
    /// Just connected: the saved score may belong to the print still running.
    @ObservationIgnored private var resuming = false
    @ObservationIgnored private var alerted: FailureScore.Level = .fine
    @ObservationIgnored private var pausedThisPrint = false
    @ObservationIgnored private var nextCheck = Date.distantPast

    /// Watching now: on, model ready, and a print running.
    var watching: Bool { enabled && model.isReady && printing }
    /// PrintDeck stays running in the background (and keeps asking the printer) while this is true.
    /// It gives up after 10 minutes without an answer from the printer (switched off, or out of Wi-Fi range).
    var keepsRunning: Bool { watching && background && Date().timeIntervalSince(lastAnswer) < 600 }
    @ObservationIgnored private var lastAnswer = Date()

    /// The printer didn't answer a status poll.
    func noAnswer() { keepRunning() }

    private func keepRunning() { BackgroundKeeper.shared.set(keepsRunning) }

    /// The printer changed: each printer (camera) keeps its own normal level.
    func use(printer address: String) {
        let key = "PDFailureScore." + address
        guard key != scoreKey else { return }
        scoreKey = key
        score = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(FailureScore.self, from: $0) }
            ?? FailureScore()
        printName = UserDefaults.standard.string(forKey: key + ".print") ?? ""
        alerted = FailureScore.Level(rawValue: UserDefaults.standard.integer(forKey: key + ".alerted")) ?? .fine
        pausedThisPrint = UserDefaults.standard.bool(forKey: key + ".paused")
        resuming = true
        history = []
        level = .fine
        alert = nil
    }

    private func save() {
        guard !scoreKey.isEmpty, let d = try? JSONEncoder().encode(score) else { return }
        UserDefaults.standard.set(d, forKey: scoreKey)
        UserDefaults.standard.set(printing ? printName : "", forKey: scoreKey + ".print")
        // What it has already said and done about this print, so a restart doesn't pause it again.
        UserDefaults.standard.set(printing ? alerted.rawValue : 0, forKey: scoreKey + ".alerted")
        UserDefaults.standard.set(printing && pausedThisPrint, forKey: scoreKey + ".paused")
    }

    /// Called with every status poll.
    func update(_ s: PrinterSnapshot, stream: URL?, snapshot: URL?, pause: @escaping () -> Void,
                refreshCamera: @escaping () async -> (URL?, URL?)) {
        lastAnswer = Date()
        let name = s.filename
        let active = s.state.isActive   // printing or paused: the same print
        if resuming {
            // The app (re)started: if the printer is still on the print it was watching, carry on with it.
            resuming = false
            if score.frames > 0 {
                if active, name == printName { printing = true } else { endPrint() }
            }
        }
        if active, !printing || name != printName { printing = true; startPrint(name) }
        if !active, printing { endPrint() }
        printing = active
        keepRunning()
        // Resumed after failure detection paused it: the user has looked, so the "paused" banner goes.
        if s.state == .printing, alert?.paused == true { alert = nil }
        guard s.state == .printing, enabled, model.isReady, !checking, Date() >= nextCheck else { return }
        nextCheck = Date().addingTimeInterval(Self.interval)
        Task { await check(stream: stream, snapshot: snapshot, pause: pause, refreshCamera: refreshCamera) }
    }

    private func startPrint(_ name: String) {
        score.endPrint()
        printName = name
        alerted = .fine
        pausedThisPrint = false
        level = .fine
        alert = nil
        history = []
        save()
    }

    private func endPrint() {
        printing = false
        score.endPrint()
        level = .fine
        alerted = .fine
        save()
        detector = nil   // ~200 MB: let it go between prints
    }

    /// The user looked: the print is fine. Its pictures will count as this camera's normal level.
    func looksFine() {
        score.looksFine()
        alert = nil
        save()
    }

    /// Forget this camera's normal level.
    func resetNormal() {
        score = FailureScore()
        level = .fine
        history = []
        save()
    }

    /// The GPU version while PrintDeck is on screen, the CPU version in the background (iOS refuses GPU work from
    /// background apps). Only one is kept: each holds the ~200 MB of weights.
    private func loadDetector(_ want: String? = nil) async throws -> any FailureEngine {
        let wanted = want ?? forcedEngine ?? (UIApplication.shared.applicationState == .background ? "CPU" : "GPU")
        if let detector, detector.engine == wanted { return detector }
        detector = nil
        loadingModel = true
        defer { loadingModel = false }
        let url = FailureModelFile.url
        let d: any FailureEngine = try await Task.detached(priority: .userInitiated) {
            if wanted == "CPU" { return try CPUFailureDetector(weights: url) as any FailureEngine }
            return try FailureDetector(weights: url) as any FailureEngine
        }.value
        detector = d
        return d
    }

    private func run(_ data: Data) async throws -> (UIImage, [FailureBox]) {
        guard let image = UIImage(data: data), let cg = image.cgImage else { throw Problem("The camera's picture couldn't be read.") }
        let d = try await loadDetector()
        let boxes = try await Task.detached(priority: .userInitiated) { try d.detect(cg) }.value
        lastEngine = d.engine
        return (image, boxes)
    }

    /// One scheduled check during a print.
    private func check(stream: URL?, snapshot: URL?, pause: @escaping () -> Void,
                       refreshCamera: () async -> (URL?, URL?)) async {
        checking = true
        defer { checking = false }
        do {
            let data: Data
            do {
                data = try await CameraFrames.grab(stream: stream, snapshot: snapshot)
            } catch {
                // Elegoo's camera goes off when the printer restarts and needs switching on again.
                let (st, sn) = await refreshCamera()
                data = try await CameraFrames.grab(stream: st, snapshot: sn)
            }
            let (image, boxes) = try await run(data)
            guard printing else { return }   // the print ended while we looked
            problem = nil
            score.add(boxes)
            level = score.level(sensitivity: sensitivity)
            lastCheck = Check(time: Date(), image: image, boxes: boxes, test: false)
            history.append((Date(), Double(boxes.reduce(0) { $0 + $1.confidence }), score.smoothed))
            if history.count > 360 { history.removeFirst(history.count - 360) }
            save()
            if level > alerted {
                alerted = level
                var paused = false
                if level == .failing, autoPause, !pausedThisPrint {
                    pausedThisPrint = true
                    paused = true
                    pause()
                }
                raise(level, paused: paused)
                save()
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Check now (or a picture from a link): shows what the model sees, without counting toward the print.
    /// `compare`: run the picture through both the GPU and the CPU versions and say how far apart their outputs are.
    func test(imageURL: URL? = nil, stream: URL?, snapshot: URL?, compare: Bool = false) async {
        guard model.isReady else { problem = "Download the model first."; return }
        checking = true
        defer { checking = false }
        do {
            let data: Data
            if let imageURL {
                let (d, r) = try await URLSession.shared.data(from: imageURL)
                guard (r as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw Problem("That picture couldn't be fetched.") }
                data = d
            } else {
                data = try await CameraFrames.grab(stream: stream, snapshot: snapshot)
            }
            let started = Date()
            let (image, boxes) = try await run(data)
            lastCheck = Check(time: Date(), image: image, boxes: boxes, test: true)
            problem = nil
            lastTestSeconds = Date().timeIntervalSince(started)
            if compare, let cg = image.cgImage {
                let pixels = try FailureDetector.pixels(cg)
                var outputs: [String: ([Float], Double)] = [:]
                for e in ["GPU", "CPU"] {
                    let d = try await loadDetector(e)
                    _ = try await Task.detached { try d.raw(pixels) }.value   // warm up
                    let t = Date()
                    let r = try await Task.detached { try d.raw(pixels) }.value
                    outputs[e] = (r, Date().timeIntervalSince(t))
                }
                if let g = outputs["GPU"], let c = outputs["CPU"], g.0.count == c.0.count {
                    let diff = zip(g.0, c.0).map { abs($0 - $1) }.max() ?? 0
                    let range = g.0.map(abs).max() ?? 0
                    comparison = String(format: "GPU %.2f s, CPU %.2f s; outputs differ by at most %.5f (values up to %.1f)",
                                        g.1, c.1, diff, range)
                }
            }
            if !printing { detector = nil }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// How long the last test took (loading the model the first time included), and where it ran.
    private(set) var lastTestSeconds: Double?
    private(set) var lastEngine: String?
    /// The last GPU / CPU comparison (`printdeck://failurewatch?…&engine=both`).
    private(set) var comparison: String?

    private func raise(_ level: FailureScore.Level, paused: Bool) {
        alert = Alert(level: level, paused: paused)
        AudioServicesPlaySystemSound(1005)
        let content = UNMutableNotificationContent()
        content.title = paused ? "Print paused: it looks like it failed" : level == .failing ? "Print looks like it's failing" : "Possible print failure"
        content.body = (printName.isEmpty ? "The print" : (printName as NSString).lastPathComponent)
            + (paused ? ". PrintDeck paused it; check the camera." : ". Check the camera.")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "failure", content: content, trigger: nil))
    }
}
/// Keeps PrintDeck running in the background while it watches a print. iOS suspends apps soon after they leave the
/// screen; one playing audio may keep running, so this plays silence, mixed with whatever else is playing (it doesn't
/// interrupt music or take over the Now Playing controls). It runs only while a watched print is on.
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()
    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?
    private(set) var running = false

    func set(_ on: Bool) { on ? start() : stop() }

    private func start() {
        guard !running else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(data: Self.silence)
            p.numberOfLoops = -1
            p.volume = 0
            p.play()
            player = p
            running = true
        } catch {
            return
        }
        // A phone call or another app's audio session stops ours: start again when it's over.
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                                          queue: .main) { n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init) == .ended else { return }
            MainActor.assumeIsolated {
                guard let p = BackgroundKeeper.shared.player else { return }
                try? AVAudioSession.sharedInstance().setActive(true)
                p.play()
            }
        }
    }

    private func stop() {
        guard running else { return }
        player?.stop()
        player = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        running = false
    }

    /// One second of silence: a 16-bit mono WAV at 8 kHz.
    private static let silence: Data = {
        let rate: UInt32 = 8000, samples = 8000
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples * 2))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples * 2))
        d.append(Data(count: samples * 2))
        return d
    }()
}
#endif
