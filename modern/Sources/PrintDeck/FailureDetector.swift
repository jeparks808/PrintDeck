#if os(iOS)
import Foundation
import CoreGraphics
import Metal
import Accelerate
import MetalPerformanceShadersGraph
import PrintDeckCore

/// Obico's failure-detection network (a darknet YOLOv2), run on the phone's GPU with Metal Performance Shaders Graph.
/// It is built straight from Obico's network description and weight file: each convolution with its batch
/// normalisation folded in, darknet's max pools, routes and reorg, ending at the region layer's raw output, which
/// PrintDeckCore turns into boxes. About 30 billion operations per picture; a few tens of milliseconds on an A16.
final class FailureDetector: FailureEngine, @unchecked Sendable {
    struct LoadError: LocalizedError {
        let errorDescription: String?
    }

    private let graph = MPSGraph()
    private let device: MPSGraphDevice
    private let input: MPSGraphTensor
    private let output: MPSGraphTensor
    private let inputShape: DarknetConfig.Shape
    private let outputShape: DarknetConfig.Shape
    private let region: DarknetConfig.Region
    private let lock = NSLock()

    /// Builds the network from the weight file (memory-mapped; the folded weights, ~200 MB, stay in the graph).
    init(weights url: URL) throws {
        guard let mtl = MTLCreateSystemDefaultDevice() else { throw LoadError(errorDescription: "This device has no Metal GPU.") }
        device = MPSGraphDevice(mtlDevice: mtl)
        let config = try DarknetConfig(text: ObicoModel.config)
        let shapes = try config.shapes()
        guard case let .region(r) = config.layers.last, shapes.count >= 2 else {
            throw LoadError(errorDescription: "The network doesn't end in a region layer.")
        }
        region = r
        inputShape = config.input
        outputShape = shapes[shapes.count - 2]
        let data = try Data(contentsOf: url, options: .alwaysMapped)

        let g = graph
        func dims(_ v: [Int]) -> [NSNumber] { v.map { NSNumber(value: $0) } }
        let image = g.placeholder(shape: dims([1, config.input.channels, config.input.height, config.input.width]),
                                  dataType: .float32, name: "image")
        var outs: [MPSGraphTensor] = []
        var next = 0

        // Builds the layers that aren't convolutions, from `next` up to (not including) `end`.
        func buildPlain(upTo end: Int) throws {
            while next < end {
                let prev = next == 0 ? image : outs[next - 1]
                let inShape = next == 0 ? config.input : shapes[next - 1]
                switch config.layers[next] {
                case let .maxpool(size, stride):
                    // darknet's padding (size - 1 in all) only matters for odd sizes, which this network never has.
                    guard inShape.height % stride == 0, inShape.width % stride == 0, size == stride else {
                        throw LoadError(errorDescription: "Max pool \(next) isn't a plain halving.")
                    }
                    guard let d = MPSGraphPooling2DOpDescriptor(kernelWidth: size, kernelHeight: size, strideInX: stride,
                                                                strideInY: stride, paddingStyle: .TF_VALID, dataLayout: .NCHW)
                    else { throw LoadError(errorDescription: "Max pool \(next) can't be built.") }
                    outs.append(g.maxPooling2D(withSourceTensor: prev, descriptor: d, name: nil))
                case let .route(refs):
                    outs.append(refs.count == 1 ? outs[refs[0]] : g.concatTensors(refs.map { outs[$0] }, dimension: 1, name: nil))
                case let .reorg(s):
                    // darknet's [reorg3d]: view [C][H][W] as [C][H/s][s][W/s][s] and read it as [s][s][C][H/s][W/s]
                    // (checked against darknet's own loop in PrintDeckCore's tests).
                    let c = inShape.channels, h = inShape.height, w = inShape.width
                    let split = g.reshape(prev, shape: dims([1, c, h / s, s, w / s, s]), name: nil)
                    let moved = g.transpose(split, permutation: dims([0] + reorgPermutation.map { $0 + 1 }), name: nil)
                    outs.append(g.reshape(moved, shape: dims([1, c * s * s, h / s, w / s]), name: nil))
                case .region:
                    outs.append(prev)   // the decoding happens on the CPU (RegionDecoder)
                case .convolutional:
                    throw LoadError(errorDescription: "Layer \(next) has no weights.")
                }
                next += 1
            }
        }

        try DarknetWeights.forEachConvolution(data, config: config) { index, conv in
            try buildPlain(upTo: index)
            guard case let .convolutional(filters, size, stride, pad, _, leaky) = config.layers[index] else { return }
            let prev = index == 0 ? image : outs[index - 1]
            let inChannels = index == 0 ? config.input.channels : shapes[index - 1].channels
            let p = pad ? size / 2 : 0
            let weights = conv.weights.withUnsafeBufferPointer { Data(buffer: $0) }
            let bias = conv.bias.withUnsafeBufferPointer { Data(buffer: $0) }
            let wT = g.constant(weights, shape: dims([filters, inChannels, size, size]), dataType: .float32)
            let bT = g.constant(bias, shape: dims([1, filters, 1, 1]), dataType: .float32)
            guard let d = MPSGraphConvolution2DOpDescriptor(
                strideInX: stride, strideInY: stride, dilationRateInX: 1, dilationRateInY: 1, groups: 1,
                paddingLeft: p, paddingRight: p, paddingTop: p, paddingBottom: p,
                paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW)
            else { throw LoadError(errorDescription: "Convolution \(index) can't be built.") }
            var y = g.addition(g.convolution2D(prev, weights: wT, descriptor: d, name: nil), bT, name: nil)
            if leaky { y = g.leakyReLU(with: y, alpha: 0.1, name: nil) }
            outs.append(y)
            next = index + 1
        }
        try buildPlain(upTo: config.layers.count)
        input = image
        output = outs[outs.count - 1]
    }

    let engine = "GPU"

    /// Looks for failures in one picture (stretched to the network's 416 × 416, as Obico does).
    func detect(_ picture: CGImage) throws -> [FailureBox] {
        let values = try raw(Self.pixels(picture))
        return RegionDecoder.boxes(values, height: outputShape.height, width: outputShape.width, region: region)
    }

    /// The picture as the network's input.
    static func pixels(_ picture: CGImage) throws -> [Float] {
        guard let p = planarRGB(picture, width: 416, height: 416) else {
            throw LoadError(errorDescription: "The picture couldn't be read.")
        }
        return p
    }

    /// The network's raw output for an input from `pixels`.
    func raw(_ pixels: [Float]) throws -> [Float] {
        let w = inputShape.width, h = inputShape.height
        lock.lock()
        defer { lock.unlock() }
        let feed = MPSGraphTensorData(device: device, data: pixels.withUnsafeBufferPointer { Data(buffer: $0) },
                                      shape: [1, 3, NSNumber(value: h), NSNumber(value: w)], dataType: .float32)
        let results = graph.run(feeds: [input: feed], targetTensors: [output], targetOperations: nil)
        guard let out = results[output] else { throw LoadError(errorDescription: "The GPU gave no answer.") }
        var values = [Float](repeating: 0, count: outputShape.channels * outputShape.height * outputShape.width)
        values.withUnsafeMutableBytes { out.mpsndarray().readBytes($0.baseAddress!, strideBytes: nil) }
        return values
    }

    /// The picture as three planes (red, green, blue) of 0…1 values, resized to width × height.
    static func planarRGB(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        let plane = width * height
        var out = [Float](repeating: 0, count: plane * 3)
        for i in 0..<plane {
            out[i] = Float(rgba[i * 4]) / 255
            out[plane + i] = Float(rgba[i * 4 + 1]) / 255
            out[2 * plane + i] = Float(rgba[i * 4 + 2]) / 255
        }
        return out
    }
}

/// Runs Obico's network on one picture: on the GPU (on screen) or the CPU (in the background, where iOS doesn't let
/// apps use the GPU).
protocol FailureEngine: AnyObject, Sendable {
    var engine: String { get }
    func detect(_ picture: CGImage) throws -> [FailureBox]
    func raw(_ pixels: [Float]) throws -> [Float]
}

/// The CPU version: PrintDeckCore's DarknetCPU with Accelerate's matrix multiply. A second or so a picture.
final class CPUFailureDetector: FailureEngine, @unchecked Sendable {
    private let net: DarknetCPU
    private let lock = NSLock()
    let engine = "CPU"

    init(weights url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        net = try DarknetCPU(config: DarknetConfig(text: ObicoModel.config), weights: data) { m, n, k, a, b, c in
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(m), Int32(n), Int32(k), 1, a, Int32(k), b, Int32(n), 0, c, Int32(n))
        }
    }

    func detect(_ picture: CGImage) throws -> [FailureBox] {
        let p = try FailureDetector.pixels(picture)
        lock.lock()
        defer { lock.unlock() }
        return net.detect(p)
    }

    func raw(_ pixels: [Float]) throws -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return net.forward(pixels)
    }
}
#endif
