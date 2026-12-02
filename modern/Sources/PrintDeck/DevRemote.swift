#if DEBUG && canImport(UIKit)
import Foundation
import Network
import SwiftUI
import UIKit

/// Debug builds only: a small HTTP control on the phone's loopback port 17990, so a computer on USB can drive the
/// app while you're developing it (`tools/phone/phone.sh`, which forwards the port through usbmuxd). It only listens on
/// 127.0.0.1, so nothing on Wi-Fi can reach it, and release builds don't contain it.
///
///   GET /ping                          "ok"
///   GET /open?url=printdeck://…        open a link, as `PrinterStore.open` does
///   GET /back                          go back one page in the dashboard's navigation stack
///   GET /home                          back to the dashboard
///   GET /elements[?json=1]             the screen's accessibility elements (label, traits, value, frame), one a line
///   GET /adjust?label=Scale&dir=up     step a stepper or slider up / down (count=n for several steps)
///   GET /tap?label=Slice%20plate[&n=1] activate the n-th element whose label is (else contains) this, top-most first
///   GET /tap?x=200&y=400               activate the smallest element at this point (points, not pixels)
///   GET /type?text=…                   type into the focused text field (tap the field first)
///   GET /clear | /enter | /done        empty the focused field / press Return / close the keyboard
///   GET /scroll?x=200&y=400&dy=300     scroll the scroll view at this point by dy points (dx also works)
///   GET /views                         the raw UIView tree, for debugging the above
///   GET /screenshot                    a PNG of the app's window
@MainActor
final class DevRemote {
    static let shared = DevRemote()
    static let port: UInt16 = 17990
    private weak var store: PrinterStore?
    private var listener: NWListener?

    func start(store: PrinterStore) {
        self.store = store
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { conn in
            MainActor.assumeIsolated { DevRemote.shared.serve(conn) }
        }
        l.stateUpdateHandler = { state in
            if case .failed = state {
                MainActor.assumeIsolated {
                    DevRemote.shared.listener?.cancel()
                    DevRemote.shared.listener = nil
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    // MARK: HTTP

    private func serve(_ conn: NWConnection) {
        conn.start(queue: .main)
        read(conn, Data())
    }

    private func read(_ conn: NWConnection, _ buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            MainActor.assumeIsolated {
                var buf = buffer
                if let data { buf.append(data) }
                if buf.range(of: Data("\r\n\r\n".utf8)) != nil || done || error != nil || buf.count > 65536 {
                    DevRemote.shared.respond(conn, request: buf)
                } else {
                    DevRemote.shared.read(conn, buf)
                }
            }
        }
    }

    private func respond(_ conn: NWConnection, request: Data) {
        let line = String(decoding: request.prefix(while: { $0 != 13 && $0 != 10 }), as: UTF8.self)
        let parts = line.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let comps = URLComponents(string: target.replacingOccurrences(of: "+", with: "%20"))
        var q: [String: String] = [:]
        for item in comps?.queryItems ?? [] { q[item.name] = item.value ?? "" }
        let (status, type, body) = handle(comps?.path ?? "/", q)
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        if status.hasPrefix("200") == false { head = head.replacingOccurrences(of: "\r\n\r\n", with: "\r\nX-Error: 1\r\n\r\n") }
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func text(_ s: String, _ status: String = "200 OK") -> (String, String, Data) {
        (status, "text/plain; charset=utf-8", Data((s + "\n").utf8))
    }

    private func handle(_ path: String, _ q: [String: String]) -> (String, String, Data) {
        switch path {
        case "/ping":
            return text("ok")
        case "/open":
            guard let s = q["url"], let url = URL(string: s) else { return text("need url=", "400 Bad Request") }
            store?.open(url)
            return text("opened \(s)")
        case "/back":
            guard let store, !store.navPath.isEmpty else { return text("already at the dashboard") }
            store.navPath.removeLast()
            return text("back")
        case "/home":
            store?.navPath = NavigationPath()
            return text("home")
        case "/elements":
            let items = elements().enumerated().map { i, e in describe(e, index: i) }
            if q["json"] != nil {
                let data = (try? JSONSerialization.data(withJSONObject: items, options: [.prettyPrinted, .sortedKeys])) ?? Data()
                return ("200 OK", "application/json", data)
            }
            // One line each: index, "label", [traits], = value, @x,y wxh (points).
            let lines = items.map { d -> String in
                var s = "\(d["i"]!)\t\"\(d["label"]!)\""
                if let t = d["traits"] as? [String] { s += " [\(t.joined(separator: ","))]" }
                if let v = d["value"] as? String { s += " = \(v)" }
                if let id = d["id"] as? String { s += " #\(id)" }
                if let f = d["frame"] as? [Int] { s += "  @\(f[0]),\(f[1]) \(f[2])x\(f[3])" }
                return s
            }
            return text(lines.joined(separator: "\n"))
        case "/adjust":
            // Steppers, sliders and other adjustable elements: one step up or down per call (count=n for more).
            guard let label = q["label"] else { return text("need label=&dir=up|down", "400 Bad Request") }
            let all = elements()
            guard let e = find(label, in: all) else { return text("no element like that", "404 Not Found") }
            let down = q["dir"] == "down", count = max(1, Int(q["count"] ?? "") ?? 1)
            // The element itself, else the stepper or slider on the same row (SwiftUI's Stepper puts its label beside
            // a UIKit UIStepper, which only answers accessibility while VoiceOver is on).
            let row = DevRemote.frame(of: e).midY
            let control = (e as? UIStepper) ?? (e as? UISlider) ?? all.first {
                ($0 is UIStepper || $0 is UISlider) && abs(DevRemote.frame(of: $0).midY - row) < 22
            }
            if let st = control as? UIStepper {
                for _ in 0..<count { st.value = min(max(st.value + (down ? -st.stepValue : st.stepValue), st.minimumValue), st.maximumValue) }
                st.sendActions(for: .valueChanged)
                return text("\(label) stepper = \(st.value)")
            }
            if let sl = control as? UISlider {
                let step = (sl.maximumValue - sl.minimumValue) / 20
                sl.value = min(max(sl.value + Float(count) * (down ? -step : step), sl.minimumValue), sl.maximumValue)
                sl.sendActions(for: .valueChanged)
                return text("\(label) slider = \(sl.value)")
            }
            guard e.accessibilityTraits.contains(.adjustable) else { return text("\(label) isn't adjustable", "409 Conflict") }
            for _ in 0..<count { if down { e.accessibilityDecrement() } else { e.accessibilityIncrement() } }
            return text("\(DevRemote.label(of: e)) = \(e.accessibilityValue ?? "?")")
        case "/tap":
            return tap(q)
        case "/type":
            guard let s = q["text"] else { return text("need text=", "400 Bad Request") }
            guard let input = firstResponder() as? UIKeyInput else { return text("no text field has focus", "409 Conflict") }
            input.insertText(s)
            return text("typed")
        case "/clear":
            guard let f = firstResponder() as? (UIResponder & UITextInput) else { return text("no text field has focus", "409 Conflict") }
            f.selectedTextRange = f.textRange(from: f.beginningOfDocument, to: f.endOfDocument)
            f.deleteBackward()
            return text("cleared")
        case "/enter":
            guard let input = firstResponder() as? UIKeyInput else { return text("no text field has focus", "409 Conflict") }
            input.insertText("\n")   // a single-line field takes this as Return (its onSubmit)
            return text("return")
        case "/done":
            firstResponder()?.resignFirstResponder()
            return text("keyboard closed")
        case "/scroll":
            return scroll(q)
        case "/views":
            // The raw UIView tree (class, frame in the window, accessibility label), for when /elements misses something.
            guard let window else { return text("no window", "500 Internal Server Error") }
            var lines: [String] = []
            func dump(_ v: UIView, _ depth: Int) {
                let f = v.convert(v.bounds, to: window)
                var s = String(repeating: "  ", count: depth) + String(describing: type(of: v))
                let n = [f.minX, f.minY, f.width, f.height].map { $0.isFinite ? Int($0) : -1 }
                s += " @\(n[0]),\(n[1]) \(n[2])x\(n[3])"
                if v.isHidden || v.alpha < 0.01 { s += " hidden" }
                if v.isAccessibilityElement { s += " AX" }
                if let l = v.accessibilityLabel, !l.isEmpty { s += " \"\(l)\"" }
                if let n = v.accessibilityElements?.count { s += " els=\(n)" }
                lines.append(s)
                for c in v.subviews { dump(c, depth + 1) }
            }
            dump(window, 0)
            return text(lines.joined(separator: "\n"))
        case "/screenshot":
            guard let png = screenshot() else { return text("no window", "500 Internal Server Error") }
            return ("200 OK", "image/png", png)
        default:
            return text("unknown: \(path)", "404 Not Found")
        }
    }

    // MARK: Screen

    private var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    private func screenshot() -> Data? {
        guard let window else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }

    /// The window's accessibility elements, in reading order. When a sheet or alert is up, only its elements.
    private func elements() -> [NSObject] {
        guard let window else { return [] }
        var walk = Walk()
        walk.collect(window, depth: 0)
        return walk.modal ?? walk.out
    }

    /// Walks the accessibility tree: each container's own element list (how SwiftUI exposes its content) and also its
    /// subviews (UIKit parts such as the navigation bar, segmented pickers and steppers), each element once.
    @MainActor private struct Walk {
        var out: [NSObject] = []
        var modal: [NSObject]?
        var seen = Set<ObjectIdentifier>()

        mutating func collect(_ obj: NSObject, depth: Int) {
            guard depth < 80, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            if let v = obj as? UIView, v.isHidden || v.alpha < 0.01 { return }
            // UIKit controls only answer accessibility while VoiceOver (or a test runner) is on, so take them as they are:
            // a segmented control's segments, and steppers, sliders, switches, buttons and text fields whole.
            if let seg = obj as? UISegmentedControl {
                out += seg.subviews.filter { !DevRemote.label(of: $0).isEmpty }.sorted { $0.frame.minX < $1.frame.minX }
                return
            }
            if obj is UIControl, !obj.isAccessibilityElement {
                out.append(obj)
                return
            }
            if obj.isAccessibilityElement {
                out.append(obj)
                return
            }
            // A view marked modal (a sheet, an alert) hides everything else.
            if let v = obj as? UIView, v.accessibilityViewIsModal {
                let outer = out
                out = []
                children(obj, depth: depth)
                if modal == nil { modal = out }
                out = outer
                return
            }
            children(obj, depth: depth)
        }

        mutating func children(_ obj: NSObject, depth: Int) {
            if let els = obj.accessibilityElements {
                for case let e as NSObject in els { collect(e, depth: depth + 1) }
            } else {
                let n = obj.accessibilityElementCount()
                if n != NSNotFound, n > 0 {
                    for i in 0..<n {
                        if let e = obj.accessibilityElement(at: i) as? NSObject { collect(e, depth: depth + 1) }
                    }
                }
            }
            if let v = obj as? UIView {
                for s in v.subviews { collect(s, depth: depth + 1) }
            }
        }
    }

    private func describe(_ e: NSObject, index: Int) -> [String: Any] {
        let f = DevRemote.frame(of: e)
        var d: [String: Any] = [
            "i": index,
            "label": DevRemote.label(of: e),
            // A view with no place on screen has an infinite or NaN frame (Int() of that would crash).
            "frame": [f.minX, f.minY, f.width, f.height].map { $0.isFinite ? Int($0) : -1 },
        ]
        if let v = e.accessibilityValue, !v.isEmpty { d["value"] = v }
        if let st = e as? UIStepper { d["value"] = "\(st.value)" }
        if let sl = e as? UISlider { d["value"] = "\(sl.value)" }
        if let sw = e as? UISwitch { d["value"] = sw.isOn ? "on" : "off" }
        if let id = (e as? UIAccessibilityIdentification)?.accessibilityIdentifier, !id.isEmpty { d["id"] = id }
        var traits: [String] = []
        let t = e.accessibilityTraits
        if t.contains(.button) { traits.append("button") }
        if t.contains(.header) { traits.append("header") }
        if t.contains(.selected) { traits.append("selected") }
        if t.contains(.notEnabled) { traits.append("disabled") }
        if t.contains(.adjustable) { traits.append("adjustable") }
        if t.contains(.image) { traits.append("image") }
        if t.contains(.link) { traits.append("link") }
        if t.contains(.searchField) { traits.append("search") }
        if e is UITextField || e is UITextView { traits.append("text-field") }
        if e is UIStepper || e is UISlider { traits.append(e is UIStepper ? "stepper" : "slider") }
        if e is UISwitch { traits.append("switch") }
        if let v = e as? UIView, let seg = v.superview as? UISegmentedControl {
            traits.append("segment")
            if seg.selectedSegmentIndex >= 0, seg.titleForSegment(at: seg.selectedSegmentIndex) == DevRemote.label(of: e) {
                traits.append("selected")
            }
        }
        if let c = e as? UIControl, !(e is UITextField), !(e is UIStepper), !(e is UISlider), !(e is UISwitch),
           !t.contains(.button) { traits.append("button") }
        if let c = e as? UIControl, !c.isEnabled, !t.contains(.notEnabled) { traits.append("disabled") }
        if !traits.isEmpty { d["traits"] = traits }
        return d
    }

    private func tap(_ q: [String: String]) -> (String, String, Data) {
        let all = elements()
        let target: NSObject?
        if let label = q["label"] {
            target = find(label, in: all, n: Int(q["n"] ?? "") ?? 1)
        } else if let x = Double(q["x"] ?? ""), let y = Double(q["y"] ?? "") {
            let p = CGPoint(x: x, y: y)
            target = all.filter { DevRemote.frame(of: $0).contains(p) }
                .min { DevRemote.frame(of: $0).width * DevRemote.frame(of: $0).height < DevRemote.frame(of: $1).width * DevRemote.frame(of: $1).height }
        } else {
            return text("need label= or x=&y=", "400 Bad Request")
        }
        guard let target else { return text("no such element", "404 Not Found") }
        let name = DevRemote.label(of: target)
        // Text fields don't activate; focus them instead, so /type works next.
        if let field = target as? UIResponder, field is UIKeyInput {
            field.becomeFirstResponder()
            return text("focused \(name)")
        }
        if let v = target as? UIView, let seg = v.superview as? UISegmentedControl {
            guard let i = (0..<seg.numberOfSegments).first(where: { seg.titleForSegment(at: $0) == name }) else {
                return text("no segment \(name)", "404 Not Found")
            }
            seg.selectedSegmentIndex = i
            seg.sendActions(for: .valueChanged)
            return text("selected \(name)")
        }
        if let sw = target as? UISwitch {
            sw.setOn(!sw.isOn, animated: true)
            sw.sendActions(for: .valueChanged)
            return text("\(name) switched \(sw.isOn ? "on" : "off")")
        }
        if let control = target as? UIControl, !control.isAccessibilityElement {
            control.sendActions(for: .touchUpInside)
            control.sendActions(for: .primaryActionTriggered)
            return text("tapped \(name) (control)")
        }
        if target.accessibilityActivate() { return text("tapped \(name)") }
        return text("\(name) did not respond to a tap", "409 Conflict")
    }

    /// The n-th element whose label is exactly this, else the n-th whose label contains it.
    private func find(_ label: String, in all: [NSObject], n: Int = 1) -> NSObject? {
        let exact = all.filter { DevRemote.label(of: $0) == label }
        let loose = all.filter { DevRemote.label(of: $0).localizedCaseInsensitiveContains(label) }
        let matches = exact.isEmpty ? loose : exact
        return n >= 1 && n <= matches.count ? matches[n - 1] : nil
    }

    /// An element's frame on screen, in points. UIKit views without accessibility report none, so measure the view.
    static func frame(of e: NSObject) -> CGRect {
        let f = e.accessibilityFrame
        if f.isEmpty, let v = e as? UIView, let w = v.window { return v.convert(v.bounds, to: w) }
        return f
    }

    /// An element's name: its accessibility label, else (for UIKit controls without accessibility) its title or the text
    /// of the labels inside it.
    static func label(of e: NSObject) -> String {
        if let l = e.accessibilityLabel, !l.isEmpty { return l }
        if let b = e as? UIButton, let t = b.currentTitle, !t.isEmpty { return t }
        if let f = e as? UITextField { return f.placeholder ?? f.text ?? "" }
        guard let v = e as? UIView else { return "" }
        var texts: [String] = []
        func gather(_ v: UIView) {
            if let l = v as? UILabel, let t = l.text, !t.isEmpty, !l.isHidden { texts.append(t) }
            for s in v.subviews { gather(s) }
        }
        gather(v)
        return texts.joined(separator: " ")
    }

    private func scroll(_ q: [String: String]) -> (String, String, Data) {
        guard let window, let x = Double(q["x"] ?? ""), let y = Double(q["y"] ?? "") else {
            return text("need x=&y=&dy=", "400 Bad Request")
        }
        let dx = Double(q["dx"] ?? "") ?? 0, dy = Double(q["dy"] ?? "") ?? 0
        // The innermost visible scroll view under the point (hit-testing misses SwiftUI lists).
        let p = CGPoint(x: x, y: y)
        var found: UIScrollView?
        func search(_ v: UIView) {
            guard !v.isHidden, v.alpha >= 0.01 else { return }
            if let sv = v as? UIScrollView, sv.isScrollEnabled, sv.convert(sv.bounds, to: window).contains(p) { found = sv }
            for c in v.subviews { search(c) }
        }
        search(window)
        guard let sv = found else { return text("no scroll view there", "404 Not Found") }
        let maxX = max(-sv.adjustedContentInset.left, sv.contentSize.width - sv.bounds.width + sv.adjustedContentInset.right)
        let maxY = max(-sv.adjustedContentInset.top, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        let o = CGPoint(x: min(max(sv.contentOffset.x + dx, -sv.adjustedContentInset.left), maxX),
                        y: min(max(sv.contentOffset.y + dy, -sv.adjustedContentInset.top), maxY))
        sv.setContentOffset(o, animated: false)
        return text("scrolled to \(Int(o.x)),\(Int(o.y))")
    }

    private func firstResponder() -> UIResponder? {
        guard let window else { return nil }
        func find(_ v: UIView) -> UIResponder? {
            if v.isFirstResponder { return v }
            for s in v.subviews { if let r = find(s) { return r } }
            return nil
        }
        return find(window)
    }
}
#endif
