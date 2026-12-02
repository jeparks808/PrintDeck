import Foundation

// Print failure detection with Obico's open model (https://github.com/TheSpaghettiDetective/obico-server/tree/release/ml_api,
// AGPL-3.0, like PrintDeck). The model is a darknet YOLOv2 network that finds "failure" boxes (spaghetti, blobs,
// detached parts) in a camera picture. This file is the part that doesn't need a GPU, so it builds and tests on Linux:
// reading the network description and weight file, turning the network's output into boxes, and deciding from a
// run of pictures when a print looks like it's failing (the rules in Obico's guide for outside projects).
// The app runs the network itself on the phone's GPU (FailureDetector.swift).

/// Where Obico publishes the model, and what the download must match.
public enum ObicoModel {
    /// The weights: ~200 MB, downloaded once on first use (never committed to the repository).
    public static let weightsURL = URL(string: "https://github.com/TheSpaghettiDetective/obico-server/releases/download/ml-models-2026-11-23/model-weights-ef79dacfd0051ab526f3002d5f5f9912.darknet")!
    public static let weightsSHA256 = "3e6f7e3f166aa3a0ac08620949df71df853ac4b63af537f116be604bba54b292"
    public static let weightsBytes: Int64 = 202_314_764
    /// Obico's guide for projects that build on the model.
    public static let guideURL = URL(string: "https://github.com/TheSpaghettiDetective/obico-server/tree/release/ml_api")!
    /// Boxes below this confidence are left out (Obico's server does the same).
    public static let boxThreshold: Float = 0.08

    /// The network, as `ml_api/model/model.cfg` describes it (only the lines that matter for running it).
    public static let config = """
    [net]
    height=416
    width=416
    channels=3
    [convolutional]
    batch_normalize=1
    filters=32
    size=3
    stride=1
    pad=1
    activation=leaky
    [maxpool]
    size=2
    stride=2
    [convolutional]
    batch_normalize=1
    filters=64
    size=3
    stride=1
    pad=1
    activation=leaky
    [maxpool]
    size=2
    stride=2
    \(block(128, 3))\(block(64, 1))\(block(128, 3))[maxpool]
    size=2
    stride=2
    \(block(256, 3))\(block(128, 1))\(block(256, 3))[maxpool]
    size=2
    stride=2
    \(block(512, 3))\(block(256, 1))\(block(512, 3))\(block(256, 1))\(block(512, 3))[maxpool]
    size=2
    stride=2
    \(block(1024, 3))\(block(512, 1))\(block(1024, 3))\(block(512, 1))\(block(1024, 3))\(block(1024, 3))\(block(1024, 3))[route]
    layers=-9
    \(block(64, 1))[reorg3d]
    stride=2
    [route]
    layers=-1,-4
    \(block(1024, 3))[convolutional]
    size=1
    stride=1
    pad=1
    filters=30
    activation=linear
    [region]
    anchors =  1.3221, 1.73145, 3.19275, 4.00944, 5.05587, 8.09892, 9.47112, 4.84053, 11.2364, 10.0071
    classes=1
    coords=4
    num=5
    softmax=1
    thresh = .6
    """

    private static func block(_ filters: Int, _ size: Int) -> String {
        "[convolutional]\nbatch_normalize=1\nfilters=\(filters)\nsize=\(size)\nstride=1\npad=1\nactivation=leaky\n"
    }
}

/// A darknet network description (a .cfg file): the layer kinds Obico's model uses.
public struct DarknetConfig: Sendable, Equatable {
    public struct Shape: Sendable, Equatable {
        public var channels: Int, height: Int, width: Int
        public init(_ c: Int, _ h: Int, _ w: Int) { channels = c; height = h; width = w }
    }

    public struct Region: Sendable, Equatable {
        /// Anchor box sizes, in grid cells: (width, height) for each of `count` boxes per cell.
        public var anchors: [Float]
        public var classes: Int
        public var count: Int
        public var coords: Int
    }

    public enum Layer: Sendable, Equatable {
        /// `pad` follows darknet: true means "size / 2 on each side".
        case convolutional(filters: Int, size: Int, stride: Int, pad: Bool, batchNormalize: Bool, leaky: Bool)
        case maxpool(size: Int, stride: Int)
        /// Absolute indices of the earlier layers whose outputs are joined, in order (along the channels).
        case route([Int])
        /// darknet's [reorg3d]: each stride×stride block of pixels becomes stride² channel groups.
        case reorg(stride: Int)
        case region(Region)
    }

    public var input: Shape
    public var layers: [Layer]

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public init(text: String) throws {
        var sections: [(String, [String: String])] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                sections.append((line, [:]))
            } else if let eq = line.firstIndex(of: "="), !sections.isEmpty {
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                sections[sections.count - 1].1[key] = value
            }
        }
        guard let net = sections.first, net.0 == "[net]" || net.0 == "[network]" else {
            throw ParseError(description: "The network description doesn't start with [net].")
        }
        func int(_ s: [String: String], _ k: String, _ d: Int) -> Int { s[k].flatMap { Int($0) } ?? d }
        input = Shape(int(net.1, "channels", 3), int(net.1, "height", 416), int(net.1, "width", 416))
        layers = []
        for (name, s) in sections.dropFirst() {
            let index = layers.count
            switch name {
            case "[convolutional]", "[conv]":
                layers.append(.convolutional(filters: int(s, "filters", 1), size: int(s, "size", 1), stride: int(s, "stride", 1),
                                             pad: int(s, "pad", 0) != 0, batchNormalize: int(s, "batch_normalize", 0) != 0,
                                             leaky: s["activation"] == "leaky"))
                if let a = s["activation"], a != "leaky", a != "linear" {
                    throw ParseError(description: "Activation \(a) isn't supported.")
                }
            case "[maxpool]", "[max]":
                layers.append(.maxpool(size: int(s, "size", 2), stride: int(s, "stride", 2)))
            case "[route]":
                let refs = (s["layers"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                let absolute = refs.map { $0 < 0 ? index + $0 : $0 }
                guard !absolute.isEmpty, absolute.allSatisfy({ $0 >= 0 && $0 < index }) else {
                    throw ParseError(description: "A route points outside the network.")
                }
                layers.append(.route(absolute))
            case "[reorg3d]":
                layers.append(.reorg(stride: int(s, "stride", 2)))
            case "[region]":
                let anchors = (s["anchors"] ?? "").split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                let r = Region(anchors: anchors, classes: int(s, "classes", 1), count: int(s, "num", 1), coords: int(s, "coords", 4))
                guard anchors.count == r.count * 2, r.coords == 4 else {
                    throw ParseError(description: "The region layer's anchors don't match its box count.")
                }
                layers.append(.region(r))
            default:
                // [reorg] (the old, differently ordered one) and anything else would give wrong answers: refuse.
                throw ParseError(description: "Layer \(name) isn't supported.")
            }
        }
        _ = try shapes()
    }

    /// What each layer outputs (channels, height, width).
    public func shapes() throws -> [Shape] {
        var out: [Shape] = []
        var cur = input
        for layer in layers {
            switch layer {
            case let .convolutional(filters, size, stride, pad, _, _):
                let p = pad ? size / 2 : 0
                cur = Shape(filters, (cur.height + 2 * p - size) / stride + 1, (cur.width + 2 * p - size) / stride + 1)
            case let .maxpool(size, stride):
                // darknet pads max pools by size-1 in total, so even sizes halve exactly.
                cur = Shape(cur.channels, (cur.height + size - 1 - size) / stride + 1, (cur.width + size - 1 - size) / stride + 1)
            case let .route(refs):
                let parts = refs.map { out[$0] }
                guard parts.allSatisfy({ $0.height == parts[0].height && $0.width == parts[0].width }) else {
                    throw ParseError(description: "A route joins layers of different sizes.")
                }
                cur = Shape(parts.reduce(0) { $0 + $1.channels }, parts[0].height, parts[0].width)
            case let .reorg(stride):
                guard cur.height % stride == 0, cur.width % stride == 0 else { throw ParseError(description: "Reorg doesn't divide evenly.") }
                cur = Shape(cur.channels * stride * stride, cur.height / stride, cur.width / stride)
            case let .region(r):
                guard cur.channels == r.count * (r.coords + 1 + r.classes) else {
                    throw ParseError(description: "The region layer doesn't match the layer before it.")
                }
            }
            out.append(cur)
        }
        return out
    }

    /// For each convolution: the channels it reads. (Index matches `layers`; nil for other layers.)
    public func convolutionInputs() throws -> [Int?] {
        let s = try shapes()
        return layers.indices.map { i in
            guard case .convolutional = layers[i] else { return nil }
            return i == 0 ? input.channels : s[i - 1].channels
        }
    }

    /// How many floats the weight file must hold after its header.
    public func weightCount() throws -> Int {
        let inputs = try convolutionInputs()
        var n = 0
        for (i, layer) in layers.enumerated() {
            guard case let .convolutional(filters, size, _, _, bn, _) = layer, let c = inputs[i] else { continue }
            n += filters * (bn ? 4 : 1) + filters * c * size * size
        }
        return n
    }
}

/// A darknet weight file: a small header, then for each convolution its biases, (batch normalisation: scales, means,
/// variances,) and weights, as little-endian floats.
public enum DarknetWeights {
    /// The header's length: 3 version numbers, then the training count (64-bit from version 0.2 on).
    public static func headerSize(_ data: Data) throws -> Int {
        guard data.count >= 16 else { throw DarknetConfig.ParseError(description: "The weight file is too short.") }
        func i32(_ at: Int) -> Int32 {
            data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: Int32.self)) }
        }
        let major = i32(0), minor = i32(4)
        guard major < 1000, minor < 1000 else { throw DarknetConfig.ParseError(description: "The weight file's header isn't darknet's.") }
        return major * 10 + minor >= 2 ? 20 : 16
    }

    /// One convolution, with batch normalisation folded in: weights in [out][in][y][x] order, and a bias per output.
    public struct Convolution: Sendable {
        public var weights: [Float]
        public var bias: [Float]
    }

    /// Reads every convolution in network order, one at a time (the file is 200 MB: callers build each layer and
    /// let the floats go before the next). Throws if the file doesn't hold exactly what the network needs.
    public static func forEachConvolution(_ data: Data, config: DarknetConfig, _ body: (Int, Convolution) throws -> Void) throws {
        let header = try headerSize(data)
        let need = try config.weightCount()
        guard (data.count - header) == need * 4 else {
            throw DarknetConfig.ParseError(description: "The weight file holds \((data.count - header) / 4) values; the network needs \(need).")
        }
        let inputs = try config.convolutionInputs()
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var at = header
            func floats(_ n: Int) -> [Float] {
                var out = [Float](repeating: 0, count: n)
                out.withUnsafeMutableBytes { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[at..<(at + n * 4)]))
                }
                at += n * 4
                #if _endian(big)
                for i in out.indices { out[i] = Float(bitPattern: UInt32(littleEndian: out[i].bitPattern)) }
                #endif
                return out
            }
            for (i, layer) in config.layers.enumerated() {
                guard case let .convolutional(filters, size, _, _, bn, _) = layer, let c = inputs[i] else { continue }
                var bias = floats(filters)
                var scale = [Float](repeating: 1, count: filters)
                if bn {
                    let gamma = floats(filters), mean = floats(filters), variance = floats(filters)
                    for o in 0..<filters {
                        // darknet normalises with (x - mean) / (sqrt(variance) + 0.000001), then gamma and bias.
                        scale[o] = gamma[o] / (variance[o].squareRoot() + 0.000001)
                        bias[o] -= mean[o] * scale[o]
                    }
                }
                let per = c * size * size
                var w = floats(filters * per)
                if bn {
                    for o in 0..<filters {
                        let s = scale[o]
                        for k in (o * per)..<((o + 1) * per) { w[k] *= s }
                    }
                }
                try body(i, Convolution(weights: w, bias: bias))
            }
        }
    }
}

/// darknet's [reorg3d] on a [channels][height][width] array, written the way darknet writes it (for checking the
/// GPU version, which does the same with a reshape and a transpose).
public func darknetReorg(_ x: [Float], channels: Int, height: Int, width: Int, stride: Int) -> [Float] {
    let outC = channels * stride * stride, outH = height / stride, outW = width / stride
    var out = [Float](repeating: 0, count: x.count)
    for k in 0..<outC {
        for j in 0..<outH {
            for i in 0..<outW {
                let c2 = k % channels, offset = k / channels
                let w2 = i * stride + offset % stride, h2 = j * stride + offset / stride
                out[i + outW * (j + outH * k)] = x[w2 + width * (h2 + height * c2)]
            }
        }
    }
    return out
}

/// The axis order the GPU uses for reorg: view [C][H][W] as [C][H/s][s][W/s][s] (axes 0…4), then read it as
/// [dy][dx][C][H/s][W/s].
public let reorgPermutation = [2, 4, 0, 1, 3]

/// Transposes an array viewed with `shape` so that output axis i is input axis `permutation[i]`.
public func transposed(_ x: [Float], shape: [Int], permutation: [Int]) -> [Float] {
    let n = shape.count
    var strides = [Int](repeating: 1, count: n)
    for i in stride(from: n - 2, through: 0, by: -1) { strides[i] = strides[i + 1] * shape[i + 1] }
    let outShape = permutation.map { shape[$0] }
    var out = [Float](repeating: 0, count: x.count)
    var idx = [Int](repeating: 0, count: n)
    for o in 0..<x.count {
        var src = 0
        for a in 0..<n { src += idx[a] * strides[permutation[a]] }
        out[o] = x[src]
        var a = n - 1
        while a >= 0 {
            idx[a] += 1
            if idx[a] < outShape[a] { break }
            idx[a] = 0
            a -= 1
        }
    }
    return out
}

/// One place in the picture that looks like a failure.
public struct FailureBox: Sendable, Equatable {
    public var confidence: Float
    /// Centre and size, as fractions of the picture's width and height.
    public var x: Float, y: Float, width: Float, height: Float

    public init(confidence: Float, x: Float, y: Float, width: Float, height: Float) {
        self.confidence = confidence; self.x = x; self.y = y; self.width = width; self.height = height
    }

    func overlap(_ o: FailureBox) -> Float {
        let w = min(x + width / 2, o.x + o.width / 2) - max(x - width / 2, o.x - o.width / 2)
        let h = min(y + height / 2, o.y + o.height / 2) - max(y - height / 2, o.y - o.height / 2)
        guard w > 0, h > 0 else { return 0 }
        let inter = w * h
        return inter / (width * height + o.width * o.height - inter)
    }
}

public enum RegionDecoder {
    /// Turns a YOLOv2 region layer's raw output ([channels][height][width]) into boxes, as darknet does: logistic
    /// x, y and objectness, exp width and height times the anchors, softmax over the classes; keep boxes whose
    /// objectness × class score beats `threshold`, then drop boxes that overlap a stronger one by more than `nms`.
    public static func boxes(_ out: [Float], height: Int, width: Int, region: DarknetConfig.Region,
                             threshold: Float = ObicoModel.boxThreshold, nms: Float = 0.45) -> [FailureBox] {
        let cells = height * width
        let entries = region.coords + 1 + region.classes
        func sigmoid(_ v: Float) -> Float { 1 / (1 + exp(-v)) }
        var found: [FailureBox] = []
        for n in 0..<region.count {
            for j in 0..<height {
                for i in 0..<width {
                    let at = { (e: Int) in out[(n * entries + e) * cells + j * width + i] }
                    let objectness = sigmoid(at(4))
                    // Softmax over the classes; the failure class is the first (and, for Obico's model, only) one.
                    var best: Float = 0
                    if region.classes > 1 {
                        let logits = (0..<region.classes).map { at(5 + $0) }
                        let m = logits.max() ?? 0
                        let e = logits.map { exp($0 - m) }
                        best = e[0] / e.reduce(0, +)
                    } else {
                        best = 1
                    }
                    let p = objectness * best
                    guard p > threshold else { continue }
                    found.append(FailureBox(confidence: p,
                                            x: (Float(i) + sigmoid(at(0))) / Float(width),
                                            y: (Float(j) + sigmoid(at(1))) / Float(height),
                                            width: exp(at(2)) * region.anchors[2 * n] / Float(width),
                                            height: exp(at(3)) * region.anchors[2 * n + 1] / Float(height)))
                }
            }
        }
        found.sort { $0.confidence > $1.confidence }
        var kept: [FailureBox] = []
        for b in found where !kept.contains(where: { $0.overlap(b) > nms }) { kept.append(b) }
        return kept
    }
}

/// How sure the app is that a print is failing, from a picture every ~10 s. These are the rules Obico's guide gives
/// for outside projects (the ones Obico tuned on years of real prints):
/// 1. ignore a print's first 30 pictures (purge lines and an empty bed are easy to misread);
/// 2. smooth each picture's score (its boxes' confidences added up) with an exponential average over 12 pictures;
/// 3. subtract the camera's normal level (its average score over the last ~7,200 pictures);
/// 4. below 0.38 it's fine, above 0.78 it's failing; in between, failing only if it's also 3.8× this print's own
///    recent level (its last ~310 pictures, less the normal level);
/// 5. pause only at 1.75× what it takes to warn.
/// Sensitivity scales the score (Obico offers about 0.8 to 1.2).
///
/// One change from Obico: a print's pictures join the camera's normal level only when the print ends, and only if
/// it never raised a warning or the user said it looked fine. Otherwise a new camera's first failed print would
/// teach it that spaghetti is normal, while a camera that always sees a box or two (a busy background) still learns
/// that after one "Looks fine".
public struct FailureScore: Codable, Sendable, Equatable {
    public static let safeFrames = 30
    public static let span = 12.0
    public static let shortWindow = 310.0
    public static let longWindow = 7200.0
    public static let low = 0.38
    public static let high = 0.78
    public static let shortMultiple = 3.8
    public static let pauseFactor = 1.75

    public enum Level: Int, Sendable, Codable, Comparable {
        case fine, warning, failing
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Pictures checked in this print.
    public private(set) var frames = 0
    /// The last picture's score.
    public private(set) var current = 0.0
    public private(set) var smoothed = 0.0
    public private(set) var recent = 0.0
    /// This print's scores added up, for the normal level when it ends.
    public private(set) var printTotal = 0.0
    /// This print raised a warning; the user said it looked fine.
    public private(set) var warned = false
    public private(set) var dismissed = false
    /// The camera's normal level, and how many pictures it covers (kept between prints).
    public private(set) var normal = 0.0
    public private(set) var normalCount = 0

    public init() {}

    /// The print ended (or a new one started): fold its pictures into the normal level if it went well, and start
    /// afresh.
    public mutating func endPrint() {
        if frames > 0, !warned || dismissed {
            let n = Double(frames)
            let old = min(Double(normalCount), Self.longWindow - min(n, Self.longWindow - 1))
            normal = (normal * old + printTotal) / (old + n)
            normalCount = Int(min(Self.longWindow, old + n))
        }
        frames = 0
        current = 0
        smoothed = 0
        recent = 0
        printTotal = 0
        warned = false
        dismissed = false
    }

    /// The user looked and the print is fine.
    public mutating func looksFine() { dismissed = true }

    /// Adds one picture's score (its boxes' confidences added up).
    public mutating func add(_ p: Double) {
        current = p
        frames += 1
        printTotal += p
        let alpha = 2 / (Self.span + 1)
        smoothed = p * alpha + smoothed * (1 - alpha)
        // A running mean that becomes a rolling one once the window is full.
        recent += (p - recent) / min(Self.shortWindow, Double(frames))
        if level() > .fine { warned = true }
    }

    public mutating func add(_ boxes: [FailureBox]) { add(Double(boxes.reduce(0) { $0 + $1.confidence })) }

    /// The smoothed score above the camera's normal level, times the sensitivity.
    public func adjusted(sensitivity: Double = 1) -> Double { (smoothed - normal) * sensitivity }

    private func failing(sensitivity: Double, escalate: Double) -> Bool {
        guard frames >= Self.safeFrames else { return false }
        let a = adjusted(sensitivity: sensitivity) / escalate
        if a < Self.low { return false }
        if a > Self.high { return true }
        return a > (recent - normal) * Self.shortMultiple
    }

    /// `.warning`: tell the user. `.failing`: bad enough to pause the printer (if they let the app do that).
    public func level(sensitivity: Double = 1) -> Level {
        if failing(sensitivity: sensitivity, escalate: Self.pauseFactor) { return .failing }
        if failing(sensitivity: sensitivity, escalate: 1) { return .warning }
        return .fine
    }
}
