#if os(iOS)
import SwiftUI

/// One line on a sparkline: its colour and its readings (oldest first). `nil` readings leave a gap.
struct SparkSeries {
    var color: Color
    var points: [(time: Date, value: Double?)]
}

/// PrintDeck's smooth graph, as on the iPad app (ported there from DeskDash): curves through the readings, a faint
/// fill under each line, faint vertical time lines, and a compressed time axis whose four equal quarters hold, right
/// to left, 1, 2, 4 and 8 parts of the window: the latest stretch is wide, older readings are squeezed to the left.
/// It scrolls smoothly between readings (drawn a moment behind the newest one), and the value scale eases to new
/// heights instead of jumping.
struct Sparkline: View {
    var series: [SparkSeries]
    /// How far back the graph reaches.
    var window: TimeInterval = 600
    /// Smallest top-minus-bottom of the scale, so a steady temperature stays a calm line instead of magnified noise.
    var minSpan: Double = 10
    /// Values the scale must also include (a heater's target).
    var include: [Double] = []
    /// Dashed horizontal lines (a heater's target), in the first series' colour.
    var markers: [Double] = []
    /// Value labels at the top and bottom of the scale, and time labels under the graph.
    var showsAxes = false
    var lineWidth: CGFloat = 2

    /// How far behind the newest reading the graph is drawn, so the next reading arrives before the line gets there.
    static let lag: TimeInterval = 1.6
    private static let quarters: [Double] = [1, 2, 4, 8]

    @State private var scale = EasedScale()

    var body: some View {
        VStack(spacing: 2) {
            TimelineView(.animation(minimumInterval: 1 / 20)) { tl in
                let now = tl.date.addingTimeInterval(-Self.lag)
                Canvas { ctx, size in draw(&ctx, size: size, now: now) }
            }
            if showsAxes {
                HStack {
                    Text(spanText(window) + " ago")
                    Spacer()
                    Text("now")
                }
                .font(.caption2).foregroundStyle(.tertiary)
                .padding(.leading, axisWidth)
            }
        }
    }

    private var axisWidth: CGFloat { showsAxes ? 34 : 0 }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, now: Date) {
        let plot = CGRect(x: axisWidth + 1, y: 2, width: size.width - axisWidth - 2, height: size.height - 4)
        guard plot.width > 0, plot.height > 0 else { return }

        // Readings still on screen, per series, with the line's end interpolated at `now`.
        let visible = series.map { visiblePoints($0.points, now: now) }

        // Scale: from what's on screen (and `include`), padded, at least minSpan, eased toward.
        var lo = Double.infinity, hi = -Double.infinity
        for pts in visible { for p in pts { if let v = p.value { lo = min(lo, v); hi = max(hi, v) } } }
        for v in include { lo = min(lo, v); hi = max(hi, v) }
        if lo.isFinite {
            let pad = max((hi - lo) * 0.15, 0.5)
            lo -= pad; hi += pad
            if hi - lo < minSpan { let mid = (hi + lo) / 2; lo = mid - minSpan / 2; hi = mid + minSpan / 2 }
        }
        let (bottom, top) = scale.ease(toward: lo.isFinite ? (lo, hi) : nil, at: now)
        guard top > bottom else { return }
        func y(_ v: Double) -> CGFloat { plot.maxY - CGFloat((v - bottom) / (top - bottom)) * plot.height }

        // Time grid: a faint line every 1/30 of the window, bunching up to the left like the iPad app's.
        let step = window / 30
        var grid = Path()
        var age = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: step)
        while age <= window {
            let gx = (plot.minX + plot.width * Self.x(age: age, window: window)).rounded(.down) + 0.5
            grid.move(to: CGPoint(x: gx, y: plot.minY))
            grid.addLine(to: CGPoint(x: gx, y: plot.maxY))
            age += step
        }
        ctx.stroke(grid, with: .color(.white.opacity(0.06)), lineWidth: 1)

        if showsAxes {
            for (v, a) in [(top, UnitPoint.top), (bottom, UnitPoint.bottom)] {
                ctx.draw(Text(String(format: "%.0f°", v)).font(.caption2.monospacedDigit()).foregroundColor(.secondary),
                         at: CGPoint(x: axisWidth - 4, y: a == .top ? plot.minY + 6 : plot.maxY - 6), anchor: .trailing)
            }
        }

        // Markers (targets), dashed.
        for m in markers where m > bottom && m < top {
            var p = Path()
            p.move(to: CGPoint(x: plot.minX, y: y(m)))
            p.addLine(to: CGPoint(x: plot.maxX, y: y(m)))
            ctx.stroke(p, with: .color((series.first?.color ?? .white).opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }

        // Lines, the first series on top.
        for (i, pts) in visible.enumerated().reversed() {
            let color = series[i].color
            for run in smoothRuns(pts, now: now, plot: plot, y: y) where run.count > 1 {
                var line = Path()
                line.addLines(run)
                var fill = line
                fill.addLine(to: CGPoint(x: run.last!.x, y: plot.maxY))
                fill.addLine(to: CGPoint(x: run.first!.x, y: plot.maxY))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(color.opacity(0.07)))
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// Readings within the window (one older reading kept so the line reaches the left edge), cut at `now` with the
    /// value there interpolated.
    private func visiblePoints(_ all: [(time: Date, value: Double?)], now: Date) -> [(time: Date, value: Double?)] {
        guard !all.isEmpty else { return [] }
        let start = now.addingTimeInterval(-window)
        var out: [(time: Date, value: Double?)] = []
        for (i, p) in all.enumerated() {
            if p.time > now {
                if let last = out.last, let a = last.value, let b = p.value {
                    let f = now.timeIntervalSince(last.time) / max(0.001, p.time.timeIntervalSince(last.time))
                    out.append((now, a + (b - a) * f))
                }
                break
            }
            if p.time < start, i + 1 < all.count, all[i + 1].time < start { continue }
            out.append(p)
        }
        return out
    }

    /// Screen points for each unbroken run of readings: Hermite curves between readings (tangents as on the iPad
    /// app: flat at peaks and troughs, so the curve never overshoots), sampled about every 3 points across.
    private func smoothRuns(_ pts: [(time: Date, value: Double?)], now: Date, plot: CGRect,
                            y: (Double) -> CGFloat) -> [[CGPoint]] {
        func x(_ t: Date) -> CGFloat {
            plot.minX + plot.width * Self.x(age: max(0, now.timeIntervalSince(t)), window: window)
        }
        // Split at missing readings and at long silences (the printer was unreachable).
        var runs: [[(Date, Double)]] = [[]]
        for (i, p) in pts.enumerated() {
            let gap = i > 0 && p.time.timeIntervalSince(pts[i - 1].time) > 8
            if p.value == nil || gap { if !runs[runs.count - 1].isEmpty { runs.append([]) } }
            if let v = p.value { runs[runs.count - 1].append((p.time, v)) }
        }
        return runs.map { run in
            guard run.count > 1 else { return run.map { CGPoint(x: x($0.0), y: y($0.1)) } }
            let v = run.map { $0.1 }
            func tangent(_ k: Int) -> Double {
                let d0 = k > 0 ? v[k] - v[k - 1] : nil, d1 = k + 1 < v.count ? v[k + 1] - v[k] : nil
                guard let d0 else { return d1 ?? 0 }
                guard let d1 else { return d0 }
                return d0 * d1 <= 0 ? 0 : (d0 + d1) / 2
            }
            var out: [CGPoint] = [CGPoint(x: x(run[0].0), y: y(v[0]))]
            for k in 0..<(run.count - 1) {
                let x0 = x(run[k].0), x1 = x(run[k + 1].0)
                let a = v[k], b = v[k + 1], d = b - a
                var m0 = tangent(k), m1 = tangent(k + 1)
                if d != 0 {
                    let r = (m0 / d) * (m0 / d) + (m1 / d) * (m1 / d)
                    if r > 9 { m0 *= 3 / r.squareRoot(); m1 *= 3 / r.squareRoot() }
                }
                let steps = max(1, Int((x1 - x0) / 3))
                for s in 1...steps {
                    let f = Double(s) / Double(steps)
                    let f2 = f * f, f3 = f2 * f
                    let val = d == 0 ? a : (2 * f3 - 3 * f2 + 1) * a + (f3 - 2 * f2 + f) * m0 + (3 * f2 - 2 * f3) * b + (f3 - f2) * m1
                    let t = run[k].0.addingTimeInterval(run[k + 1].0.timeIntervalSince(run[k].0) * f)
                    out.append(CGPoint(x: x(t), y: y(val)))
                }
            }
            return out
        }
    }

    /// Where a reading `age` seconds old sits across the graph (0 left … 1 right) on the compressed time axis.
    static func x(age: Double, window: Double) -> Double {
        let total = quarters.reduce(0, +), unit = window / total
        var done = 0.0
        for (i, q) in quarters.enumerated() {
            if age <= (done + q) * unit || i == quarters.count - 1 {
                return 1 - (Double(i) + min((age / unit - done) / q, 1)) / Double(quarters.count)
            }
            done += q
        }
        return 0
    }
}

/// "60 s", "2 min": how far back a graph reaches.
func spanText(_ t: TimeInterval) -> String { t < 120 ? "\(Int(t)) s" : "\(Int(t / 60)) min" }

/// The scale as drawn: it eases toward new bounds instead of jumping.
final class EasedScale {
    private var shown: (Double, Double)?
    private var at = Date.distantPast

    func ease(toward target: (Double, Double)?, at now: Date) -> (Double, Double) {
        defer { at = now }
        guard let target else { return shown ?? (0, 1) }
        let dt = now.timeIntervalSince(at)
        guard let s = shown, dt < 2, dt >= 0 else { shown = target; return target }
        let e = 1 - exp(-min(dt, 0.06) / 0.22)
        let next = (s.0 + (target.0 - s.0) * e, s.1 + (target.1 - s.1) * e)
        shown = next
        return next
    }
}
#endif
