import Foundation

/// Obico's network on the CPU, for when PrintDeck is in the background (iOS doesn't let apps use the GPU there).
/// Convolutions become one matrix multiply each (im2col), which the app hands to Accelerate; everything else is
/// plain loops. It gives the same raw output as the GPU version (checked on the phone with `engine=both`).
public final class DarknetCPU: @unchecked Sendable {
    /// C[m×n] = A[m×k] · B[k×n], all row-major.
    public typealias Gemm = @Sendable (_ m: Int, _ n: Int, _ k: Int,
                                       _ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ c: UnsafeMutablePointer<Float>) -> Void

    public let config: DarknetConfig
    public let shapes: [DarknetConfig.Shape]
    private var convolutions: [Int: DarknetWeights.Convolution] = [:]
    private let gemm: Gemm
    /// For each layer, the last layer that reads its output (so outputs can go as soon as they're used up).
    private let lastUse: [Int]

    public init(config: DarknetConfig, weights: Data, gemm: @escaping Gemm = DarknetCPU.plainGemm) throws {
        self.config = config
        shapes = try config.shapes()
        self.gemm = gemm
        var last = Array(0..<config.layers.count).map { $0 + 1 }
        for (i, layer) in config.layers.enumerated() {
            if case let .route(refs) = layer { for r in refs { last[r] = max(last[r], i) } }
        }
        lastUse = last
        var convs: [Int: DarknetWeights.Convolution] = [:]
        try DarknetWeights.forEachConvolution(weights, config: config) { convs[$0] = $1 }
        convolutions = convs
    }

    /// The network's raw output (the region layer's input), from three planes of 0…1 values at the input size.
    public func forward(_ input: [Float]) -> [Float] {
        precondition(input.count == config.input.channels * config.input.height * config.input.width)
        var outs = [[Float]](repeating: [], count: config.layers.count)
        for (i, layer) in config.layers.enumerated() {
            let inShape = i == 0 ? config.input : shapes[i - 1]
            let x = i == 0 ? input : outs[i - 1]
            switch layer {
            case let .convolutional(filters, size, stride, pad, _, leaky):
                outs[i] = convolve(x, inShape, convolutions[i]!, filters: filters, size: size, stride: stride,
                                   pad: pad ? size / 2 : 0, leaky: leaky, out: shapes[i])
            case let .maxpool(size, stride):
                outs[i] = maxPool(x, inShape, size: size, stride: stride, out: shapes[i])
            case let .route(refs):
                outs[i] = refs.count == 1 ? outs[refs[0]] : refs.flatMap { outs[$0] }
            case let .reorg(s):
                outs[i] = darknetReorg(x, channels: inShape.channels, height: inShape.height, width: inShape.width, stride: s)
            case .region:
                outs[i] = x
            }
            // Let go of outputs nothing reads any more.
            for j in 0..<i where !outs[j].isEmpty && lastUse[j] <= i { outs[j] = [] }
        }
        return outs[outs.count - 1]
    }

    /// The boxes the network finds in a picture (three planes of 0…1 values at the input size).
    public func detect(_ input: [Float]) -> [FailureBox] {
        guard case let .region(r) = config.layers.last else { return [] }
        let s = shapes[shapes.count - 1]
        return RegionDecoder.boxes(forward(input), height: s.height, width: s.width, region: r)
    }

    private func convolve(_ x: [Float], _ s: DarknetConfig.Shape, _ conv: DarknetWeights.Convolution, filters: Int,
                          size k: Int, stride: Int, pad: Int, leaky: Bool, out o: DarknetConfig.Shape) -> [Float] {
        let n = o.height * o.width, kk = s.channels * k * k
        var y = [Float](repeating: 0, count: filters * n)
        let direct = k == 1 && stride == 1 && pad == 0
        var cols = direct ? [] : [Float](repeating: 0, count: kk * n)
        if !direct {
            // im2col: one row per (channel, ky, kx), one column per output pixel.
            x.withUnsafeBufferPointer { xp in
                cols.withUnsafeMutableBufferPointer { cp in
                    for c in 0..<s.channels {
                        for ky in 0..<k {
                            for kx in 0..<k {
                                let row = ((c * k + ky) * k + kx) * n
                                for oy in 0..<o.height {
                                    let iy = oy * stride - pad + ky
                                    guard iy >= 0, iy < s.height else { continue }
                                    let src = (c * s.height + iy) * s.width
                                    let dst = row + oy * o.width
                                    for ox in 0..<o.width {
                                        let ix = ox * stride - pad + kx
                                        if ix >= 0, ix < s.width { cp[dst + ox] = xp[src + ix] }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        conv.weights.withUnsafeBufferPointer { w in
            (direct ? x : cols).withUnsafeBufferPointer { b in
                y.withUnsafeMutableBufferPointer { c in gemm(filters, n, kk, w.baseAddress!, b.baseAddress!, c.baseAddress!) }
            }
        }
        y.withUnsafeMutableBufferPointer { yp in
            for f in 0..<filters {
                let b = conv.bias[f]
                for i in (f * n)..<((f + 1) * n) {
                    let v = yp[i] + b
                    yp[i] = leaky && v < 0 ? v * 0.1 : v
                }
            }
        }
        return y
    }

    private func maxPool(_ x: [Float], _ s: DarknetConfig.Shape, size: Int, stride: Int, out o: DarknetConfig.Shape) -> [Float] {
        var y = [Float](repeating: -.greatestFiniteMagnitude, count: o.channels * o.height * o.width)
        for c in 0..<s.channels {
            for oy in 0..<o.height {
                for ox in 0..<o.width {
                    var m = -Float.greatestFiniteMagnitude
                    for dy in 0..<size {
                        for dx in 0..<size {
                            let iy = oy * stride + dy, ix = ox * stride + dx
                            if iy < s.height, ix < s.width { m = max(m, x[(c * s.height + iy) * s.width + ix]) }
                        }
                    }
                    y[(c * o.height + oy) * o.width + ox] = m
                }
            }
        }
        return y
    }

    /// A plain matrix multiply (for tests and Linux; the app uses Accelerate's).
    public static let plainGemm: Gemm = { m, n, k, a, b, c in
        for i in 0..<m {
            for j in 0..<n { c[i * n + j] = 0 }
            for p in 0..<k {
                let av = a[i * k + p]
                if av == 0 { continue }
                for j in 0..<n { c[i * n + j] += av * b[p * n + j] }
            }
        }
    }
}
