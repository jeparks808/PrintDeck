import Foundation
import Testing
@testable import PrintDeckCore

// Failure detection: Obico's network description, its weight file, darknet's reorg, box decoding and the alert rules.

@Test func obicoNetworkMatchesItsWeightFile() throws {
    let c = try DarknetConfig(text: ObicoModel.config)
    #expect(c.input == .init(3, 416, 416))
    #expect(c.layers.count == 32)
    let s = try c.shapes()
    #expect(s[16] == .init(512, 26, 26))     // where the route goes back to
    #expect(s[27] == .init(256, 13, 13))     // after reorg
    #expect(s[28] == .init(1280, 13, 13))    // reorg joined with layer 24
    #expect(s[30] == .init(30, 13, 13))      // 5 boxes × (x, y, w, h, objectness, failure)
    #expect(c.layers[28] == .route([27, 24]))
    // The published weight file: a 20-byte header, then exactly this many floats.
    #expect(try c.weightCount() == 50_578_686)
    #expect(Int64(20 + 50_578_686 * 4) == ObicoModel.weightsBytes)
}

@Test func darknetConfigReadsCommentsAndRefusesTheOldReorg() throws {
    let text = """
    [net]
    # Testing
    batch=64
    height=8
    width=8
    channels=3
    [convolutional]
    batch_normalize=1
    filters=4
    size=3
    stride=1
    pad=1
    activation=leaky   # leaky ReLU
    [maxpool]
    size=2
    stride=2
    """
    let c = try DarknetConfig(text: text)
    #expect(try c.shapes().last == .init(4, 4, 4))
    #expect(throws: DarknetConfig.ParseError.self) { try DarknetConfig(text: text + "\n[reorg]\nstride=2\n") }
}

@Test func weightFileFoldsBatchNormalisation() throws {
    let c = try DarknetConfig(text: """
    [net]
    height=2
    width=2
    channels=1
    [convolutional]
    batch_normalize=1
    filters=2
    size=1
    stride=1
    pad=1
    activation=leaky
    [convolutional]
    filters=1
    size=1
    stride=1
    activation=linear
    """)
    var file = Data()
    for v: Int32 in [0, 2, 0] { withUnsafeBytes(of: v.littleEndian) { file.append(contentsOf: $0) } }
    withUnsafeBytes(of: UInt64(1000).littleEndian) { file.append(contentsOf: $0) }
    // Layer 0: biases, scales (gamma), means, variances, weights [2 out][1 in].
    // Layer 1: bias, weights [1 out][2 in].
    let floats: [Float] = [0.5, -1, 2, 3, 1, 0, 4, 9, 10, 20, 0.25, 7, 8]
    for f in floats { withUnsafeBytes(of: f.bitPattern.littleEndian) { file.append(contentsOf: $0) } }
    var got: [(Int, DarknetWeights.Convolution)] = []
    try DarknetWeights.forEachConvolution(file, config: c) { got.append(($0, $1)) }
    #expect(got.map(\.0) == [0, 1])
    // scale = gamma / (sqrt(var) + 1e-6): 2/2 and 3/3; bias = bias - mean * scale.
    #expect(abs(got[0].1.weights[0] - 10) < 1e-4 && abs(got[0].1.weights[1] - 20) < 1e-4)
    #expect(abs(got[0].1.bias[0] - (0.5 - 1)) < 1e-4 && abs(got[0].1.bias[1] - (-1 - 0)) < 1e-4)
    #expect(got[1].1.bias == [0.25] && got[1].1.weights == [7, 8])
    // A file one float short is refused.
    #expect(throws: DarknetConfig.ParseError.self) {
        try DarknetWeights.forEachConvolution(file.dropLast(4), config: c) { _, _ in }
    }
}

@Test func gpuReorgMatchesDarknet() {
    let (c, h, w, s) = (3, 4, 6, 2)
    let x = (0..<(c * h * w)).map { Float($0) }
    let expected = darknetReorg(x, channels: c, height: h, width: w, stride: s)
    let viaTranspose = transposed(x, shape: [c, h / s, s, w / s, s], permutation: reorgPermutation)
    #expect(viaTranspose == expected)
}

@Test func regionOutputBecomesBoxes() throws {
    let region = DarknetConfig.Region(anchors: [1, 1, 2, 4], classes: 1, count: 2, coords: 4)
    let (h, w) = (3, 3)
    var out = [Float](repeating: -10, count: 2 * 6 * h * w)   // objectness logit -10: nothing
    func set(_ n: Int, _ e: Int, _ j: Int, _ i: Int, _ v: Float) { out[(n * 6 + e) * h * w + j * w + i] = v }
    for n in 0..<2 { for e in 0..<4 { for k in 0..<(h * w) { out[(n * 6 + e) * h * w + k] = 0 } } }
    // Anchor 1 at cell (row 1, column 2): sure, and centred in its cell.
    set(1, 4, 1, 2, 4)
    // Anchor 0 at the same cell, weaker and overlapping it a lot: dropped by NMS.
    set(0, 4, 1, 2, 1); set(0, 2, 1, 2, log(2)); set(0, 3, 1, 2, log(4))
    // Anchor 0 at the top-left cell: just above the threshold.
    set(0, 4, 0, 0, -2.3)
    let boxes = RegionDecoder.boxes(out, height: h, width: w, region: region)
    #expect(boxes.count == 2)
    let b = boxes[0]
    #expect(abs(b.confidence - 1 / (1 + exp(-4))) < 1e-5)
    #expect(abs(b.x - 2.5 / 3) < 1e-5 && abs(b.y - 1.5 / 3) < 1e-5)
    #expect(abs(b.width - 2.0 / 3) < 1e-5 && abs(b.height - 4.0 / 3) < 1e-5)
    #expect(boxes[1].confidence < 0.1 && abs(boxes[1].x - 0.5 / 3) < 1e-5)
}

@Test func failureScoreFollowsObicosRules() {
    var s = FailureScore()
    // Spaghetti from the first picture: nothing is said during the first 30 (about 5 minutes).
    for _ in 0..<29 { s.add(3) }
    #expect(s.level() == .fine)
    s.add(3)
    #expect(s.level() == .failing)

    // A clean print: nothing.
    var clean = FailureScore()
    for _ in 0..<200 { clean.add(0) }
    #expect(clean.level() == .fine)
    // It starts going wrong: a warning first, then bad enough to pause.
    var levels: [FailureScore.Level] = []
    for _ in 0..<30 { clean.add(1.2); levels.append(clean.level()) }
    #expect(levels.first == .fine)
    #expect(levels.contains(.warning))
    #expect(levels.last == .failing)
    #expect(levels == levels.sorted())

    // Lower sensitivity needs more.
    var mild = FailureScore()
    for _ in 0..<200 { mild.add(0) }
    for _ in 0..<40 { mild.add(0.45) }
    #expect(mild.level(sensitivity: 1.2) > mild.level(sensitivity: 0.8))
}

@Test func failureScoreLearnsTheCamerasNormalLevel() {
    // A camera that always sees a box or two (a busy background) reads ~0.9 on every picture.
    var s = FailureScore()
    for _ in 0..<60 { s.add(0.9) }
    #expect(s.level() > .fine)       // the first print warns…
    s.looksFine()                    // …the user looks: it's fine
    s.endPrint()
    #expect(abs(s.normal - 0.9) < 1e-9 && s.normalCount == 60)
    for _ in 0..<60 { s.add(0.9) }
    #expect(s.level() == .fine)      // from then on, that's normal
    s.endPrint()
    for _ in 0..<60 { s.add(3) }
    #expect(s.level() == .failing)   // and real spaghetti still shows

    // A print that failed (warned, not dismissed) doesn't become the normal level.
    let before = s.normal
    s.endPrint()
    #expect(s.normal == before && s.frames == 0 && s.smoothed == 0)

    // Kept between launches.
    let saved = try? JSONEncoder().encode(s)
    let back = saved.flatMap { try? JSONDecoder().decode(FailureScore.self, from: $0) }
    #expect(back == s)
}

@Test func failureScoreNormalLevelIsARollingWindow() {
    var s = FailureScore()
    for _ in 0..<30 {
        for _ in 0..<500 { s.add(0) }
        s.endPrint()
    }
    #expect(s.normalCount == Int(FailureScore.longWindow) && s.normal == 0)
    for _ in 0..<3600 { s.add(0.5) }
    s.looksFine()
    s.endPrint()
    // Half the window is now the new print's.
    #expect(abs(s.normal - 0.25) < 1e-6)
}

// The CPU version of the network (for the background): its im2col convolutions against a direct one.

private func weightFile(_ floats: [Float]) -> Data {
    var file = Data()
    for v: Int32 in [0, 2, 0] { withUnsafeBytes(of: v.littleEndian) { file.append(contentsOf: $0) } }
    withUnsafeBytes(of: UInt64(0)) { file.append(contentsOf: $0) }
    for f in floats { withUnsafeBytes(of: f.bitPattern.littleEndian) { file.append(contentsOf: $0) } }
    return file
}

@Test func cpuConvolutionMatchesADirectOne() throws {
    let c = try DarknetConfig(text: """
    [net]
    height=5
    width=6
    channels=2
    [convolutional]
    filters=3
    size=3
    stride=1
    pad=1
    activation=leaky
    """)
    var rng = SystemRandomNumberGenerator()
    let bias = (0..<3).map { _ in Float.random(in: -1...1, using: &rng) }
    let w = (0..<(3 * 2 * 9)).map { _ in Float.random(in: -1...1, using: &rng) }
    let x = (0..<(2 * 5 * 6)).map { _ in Float.random(in: -1...1, using: &rng) }
    let net = try DarknetCPU(config: c, weights: weightFile(bias + w))
    let y = net.forward(x)
    #expect(y.count == 3 * 5 * 6)
    for f in 0..<3 {
        for oy in 0..<5 {
            for ox in 0..<6 {
                var v = bias[f]
                for ch in 0..<2 {
                    for ky in 0..<3 {
                        for kx in 0..<3 {
                            let iy = oy + ky - 1, ix = ox + kx - 1
                            guard iy >= 0, iy < 5, ix >= 0, ix < 6 else { continue }
                            v += w[((f * 2 + ch) * 3 + ky) * 3 + kx] * x[(ch * 5 + iy) * 6 + ix]
                        }
                    }
                }
                if v < 0 { v *= 0.1 }
                #expect(abs(y[(f * 5 + oy) * 6 + ox] - v) < 1e-4)
            }
        }
    }
}

@Test func cpuNetworkRunsEveryLayerKind() throws {
    // A small network with Obico's layer kinds: conv, max pool, a route back, a 1×1 conv, reorg, a two-way route,
    // the last conv and the region layer.
    let c = try DarknetConfig(text: """
    [net]
    height=8
    width=8
    channels=3
    [convolutional]
    batch_normalize=1
    filters=4
    size=3
    stride=1
    pad=1
    activation=leaky
    [maxpool]
    size=2
    stride=2
    [convolutional]
    batch_normalize=1
    filters=4
    size=3
    stride=1
    pad=1
    activation=leaky
    [maxpool]
    size=2
    stride=2
    [route]
    layers=-3
    [convolutional]
    filters=2
    size=1
    stride=1
    pad=1
    activation=leaky
    [reorg3d]
    stride=2
    [route]
    layers=-1,-4
    [convolutional]
    filters=12
    size=1
    stride=1
    pad=1
    activation=linear
    [region]
    anchors = 1,1, 2,2
    classes=1
    coords=4
    num=2
    """)
    let need = try c.weightCount()
    let floats = (0..<need).map { i in Float(sin(Double(i)) * 0.5) }
    // abs() + 0.1 keeps every value positive, batch-norm variances included.
    let net = try DarknetCPU(config: c, weights: weightFile(floats.map { abs($0) + 0.1 }))
    let out = net.forward((0..<(3 * 64)).map { Float($0 % 7) / 7 })
    #expect(out.count == 12 * 2 * 2)
    #expect(out.allSatisfy { $0.isFinite })
    _ = net.detect((0..<(3 * 64)).map { Float($0 % 5) / 5 })
}
