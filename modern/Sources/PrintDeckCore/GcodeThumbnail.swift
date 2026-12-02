import Foundation

/// The picture a slicer embeds at the top of a G-code file, between "; thumbnail begin WxH len" and
/// "; thumbnail end" (base64 PNG; "thumbnail_JPG" / "thumbnail_QOI" variants too). Printers only serve a picture for
/// files they have printed, so the file list reads the first ~96 KB of the others and takes it from there.
public enum GcodeThumbnail {
    /// How much of the file to fetch: enough for ElegooSlicer's and Orca's pictures.
    public static let headBytes = 98_304

    /// The largest complete PNG or JPEG picture in `head`, or nil.
    public static func extract(_ head: Data) -> Data? {
        let text = String(decoding: head, as: UTF8.self)
        var best: Data?
        var bestSize = 0
        var search = text.startIndex
        while let begin = text.range(of: "; thumbnail", range: search..<text.endIndex) {
            guard let lineEnd = text[begin.upperBound...].firstIndex(of: "\n") else { break }
            let tag = text[begin.upperBound..<lineEnd]   // " begin 300x300 1234" or "_JPG begin …"
            search = lineEnd
            guard tag.contains(" begin "), !tag.hasPrefix("_QOI") else { continue }
            let dims = tag.split(separator: " ").dropFirst().first { $0.contains("x") } ?? ""
            let wh = dims.split(separator: "x").compactMap { Int($0) }
            guard let stop = text.range(of: "; thumbnail", range: lineEnd..<text.endIndex) else { break }
            let body = text[lineEnd..<stop.lowerBound]
                .split(separator: "\n")
                .map { $0.drop { $0 == ";" || $0 == " " } }
                .joined()
            search = stop.upperBound
            guard let data = Data(base64Encoded: String(body), options: .ignoreUnknownCharacters), isImage(data) else { continue }
            let size = wh.count == 2 ? wh[0] * wh[1] : data.count
            if size > bestSize { best = data; bestSize = size }
        }
        return best
    }

    static func isImage(_ d: Data) -> Bool {
        d.starts(with: [0x89, 0x50, 0x4E, 0x47]) || d.starts(with: [0xFF, 0xD8])
    }
}
