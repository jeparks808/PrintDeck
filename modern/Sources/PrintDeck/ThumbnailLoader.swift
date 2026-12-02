#if os(iOS)
import SwiftUI
import UIKit
import PrintDeckCore

/// File pictures, as the iPad app gets them: the printer's (or Moonraker's) picture, else the one the slicer put in
/// the G-code header (a Range request for the first ~96 KB), with pictures of dark filament brightened so the shape
/// shows on the dark cards. Kept in Caches/PrintDeckThumbs, so each file is fetched once.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private var memory: [String: UIImage] = [:]
    private var missing: Set<String> = []
    private var running: [String: Task<UIImage?, Never>] = [:]

    static var folder: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PrintDeckThumbs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// `key` names the picture (the file and its size, say); without one, the URLs do.
    func cached(url: URL?, fallback: URL?, key: String?) -> UIImage? {
        memory[cacheKey(url, fallback, key)]
    }

    func image(url: URL?, fallback: URL?, key: String?) async -> UIImage? {
        guard url != nil || fallback != nil else { return nil }
        let k = cacheKey(url, fallback, key)
        if let m = memory[k] { return m }
        if missing.contains(k) { return nil }
        if let t = running[k] { return await t.value }
        let file = Self.folder.appendingPathComponent(MD5.hex(Data(k.utf8)) + ".png")
        let t = Task<UIImage?, Never> {
            if let d = try? Data(contentsOf: file), let img = UIImage(data: d) { return img }
            var data: Data?
            if let url { data = await Self.fetch(url, range: nil) }
            if data.flatMap(UIImage.init(data:)) == nil, let fallback,
               let head = await Self.fetch(fallback, range: GcodeThumbnail.headBytes) {
                data = await Task.detached { GcodeThumbnail.extract(head.prefix(GcodeThumbnail.headBytes)) }.value
            }
            guard let data, let img = UIImage(data: data) else { return nil }
            let out = Self.brightenDark(img)
            if let png = out.pngData() { try? png.write(to: file) }
            return out
        }
        running[k] = t
        let img = await t.value
        running[k] = nil
        if let img { memory[k] = img } else { missing.insert(k) }
        return img
    }

    /// Forgets the pictures that weren't there, so they are asked for again (after an upload, a reconnect…).
    func retryMissing() { missing.removeAll() }

    func clear() {
        memory.removeAll()
        missing.removeAll()
        try? FileManager.default.removeItem(at: Self.folder)
    }

    private func cacheKey(_ url: URL?, _ fallback: URL?, _ key: String?) -> String {
        key ?? "\(url?.absoluteString ?? "")|\(fallback?.absoluteString ?? "")"
    }

    private static func fetch(_ url: URL, range: Int?) async -> Data? {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let range { r.setValue("bytes=0-\(range - 1)", forHTTPHeaderField: "Range") }
        guard let (d, resp) = try? await URLSession.shared.data(for: r),
              let code = (resp as? HTTPURLResponse)?.statusCode, code == 200 || code == 206, !d.isEmpty else { return nil }
        return d
    }

    /// Black PETG renders near-black: stretch a picture whose brightest pixel is dim so the shape shows.
    nonisolated static func brightenDark(_ img: UIImage) -> UIImage {
        guard let cg = img.cgImage else { return img }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 512, h <= 512,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = ctx.data else { return img }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var hi: UInt8 = 0
        for i in 0..<(w * h) where px[i * 4 + 3] >= 200 { hi = max(hi, px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) }
        guard hi > 0, hi < 120 else { return img }
        let k = 190 / Float(hi)
        for i in 0..<(w * h) {
            let a = Float(px[i * 4 + 3])
            for c in 0..<3 { px[i * 4 + c] = UInt8(min(a, Float(px[i * 4 + c]) * k)) }
        }
        guard let out = ctx.makeImage() else { return img }
        return UIImage(cgImage: out, scale: img.scale, orientation: img.imageOrientation)
    }
}

struct Thumbnail: View {
    let url: URL?
    /// The G-code file itself, whose header holds the slicer's picture when `url` has none.
    var fallback: URL? = nil
    var key: String? = nil
    var size: CGFloat = 64
    @State private var image: UIImage?

    var body: some View {
        let id = "\(key ?? "")|\(url?.absoluteString ?? "")|\(fallback?.absoluteString ?? "")"
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "cube").font(.title2).foregroundStyle(.tertiary) }
        }
        .frame(width: size, height: size)
        .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: id) {
            image = ThumbnailLoader.shared.cached(url: url, fallback: fallback, key: key)
            if image == nil { image = await ThumbnailLoader.shared.image(url: url, fallback: fallback, key: key) }
        }
    }
}
#endif
