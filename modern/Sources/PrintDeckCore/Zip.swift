import Foundation

/// Reads a zip archive's files, as 3MF models are. Written here because Apple's Compression isn't on Linux, where the
/// core is tested.
struct ZipArchive {
    struct Entry: Sendable { var name: String, deflated: Bool, at: Int, size: Int, fullSize: Int, crc: UInt32 }

    private let data: [UInt8]
    let entries: [Entry]

    /// "PK\u{3}\u{4}", which every zip with something in it starts with.
    static func isZip(_ d: Data) -> Bool { d.prefix(4).elementsEqual([0x50, 0x4B, 3, 4]) }

    /// nil if `d` isn't a zip, or its list of files is damaged.
    init?(_ d: Data) {
        let b = [UInt8](d)
        func num(_ i: Int, _ n: Int) -> Int? {   // little-endian
            guard i >= 0, i <= b.count - n else { return nil }
            var v: UInt64 = 0
            for k in 0..<n { v |= UInt64(b[i + k]) << (8 * UInt64(k)) }
            return Int(exactly: v)
        }
        guard b.count >= 22 else { return nil }
        // The end record; a comment may follow it.
        var end = b.count - 22
        let stop = max(0, end - 65_535)
        while num(end, 4) != 0x0605_4B50 { if end <= stop { return nil }; end -= 1 }
        guard var count = num(end + 10, 2), var at = num(end + 16, 4) else { return nil }
        // OrcaSlicer writes the kind made for files over 4 GB (zip64), whatever their size.
        if count == 0xFFFF || at == 0xFFFF_FFFF, num(end - 20, 4) == 0x0706_4B50 {
            guard let big = num(end - 12, 8), num(big, 4) == 0x0606_4B50, let c = num(big + 32, 8), let a = num(big + 48, 8) else { return nil }
            count = c
            at = a
        }
        var out: [Entry] = []
        for _ in 0..<min(count, 20_000) {
            guard num(at, 4) == 0x0201_4B50, let flags = num(at + 8, 2), let method = num(at + 10, 2), let crc = num(at + 16, 4),
                  var size = num(at + 20, 4), var full = num(at + 24, 4), let nameLen = num(at + 28, 2),
                  let extraLen = num(at + 30, 2), let noteLen = num(at + 32, 2), var head = num(at + 42, 4) else { return nil }
            let names = at + 46, extra = names + nameLen, next = extra + extraLen + noteLen
            guard next <= b.count else { return nil }
            // Sizes over 4 GB follow, in this order, and only the ones that didn't fit.
            var x = extra
            while x + 4 <= extra + extraLen, let id = num(x, 2), let len = num(x + 2, 2) {
                if id == 1 {
                    var q = x + 4
                    if full == 0xFFFF_FFFF { guard let v = num(q, 8) else { return nil }; full = v; q += 8 }
                    if size == 0xFFFF_FFFF { guard let v = num(q, 8) else { return nil }; size = v; q += 8 }
                    if head == 0xFFFF_FFFF { guard let v = num(q, 8) else { return nil }; head = v }
                }
                x += 4 + len
            }
            // Not locked with a password, and stored or deflated.
            if flags & 1 == 0, method == 0 || method == 8, head < b.count, let n = num(head + 26, 2), let e = num(head + 28, 2) {
                let from = head + 30 + n + e
                if from <= b.count, size <= b.count - from {
                    out.append(Entry(name: String(decoding: b[names..<extra], as: UTF8.self), deflated: method == 8, at: from, size: size,
                                     fullSize: full, crc: UInt32(crc)))
                }
            }
            at = next
        }
        data = b
        entries = out
    }

    /// The file `name` ("/" in front or not, any case). nil if it isn't there.
    func entry(_ name: String) -> Entry? {
        let want = (name.hasPrefix("/") ? String(name.dropFirst()) : name).lowercased()
        return entries.first { $0.name.lowercased() == want }
    }

    /// Unpacks a file. nil if it is damaged.
    func contents(_ e: Entry) -> [UInt8]? {
        let out: [UInt8]
        if e.deflated {
            guard let o = data.withUnsafeBufferPointer({ Inflate.unpack(UnsafeBufferPointer(rebasing: $0[e.at..<(e.at + e.size)]), size: e.fullSize) }) else { return nil }
            out = o
        } else {
            guard e.size == e.fullSize else { return nil }
            out = Array(data[e.at..<(e.at + e.size)])
        }
        return Self.crc32(out) == e.crc ? out : nil
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ b: [UInt8]) -> UInt32 {
        crcTable.withUnsafeBufferPointer { t in
            var c: UInt32 = 0xFFFF_FFFF
            for v in b { c = t[Int((c ^ UInt32(v)) & 255)] ^ (c >> 8) }
            return ~c
        }
    }
}

/// Deflate's other half (RFC 1951).
enum Inflate {
    /// Unpacks to exactly `size` bytes, or nil.
    static func unpack(_ src: UnsafeBufferPointer<UInt8>, size: Int) -> [UInt8]? {
        // Deflate can't squeeze more than 1032 to 1, so a size beyond that is a lie: don't make room for it.
        guard size >= 0, size / 1040 <= src.count else { return nil }
        var ok = false
        let out = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            ok = run(src, UnsafeMutableBufferPointer(rebasing: buffer[0..<size]))
            count = ok ? size : 0
        }
        return ok ? out : nil
    }

    /// Codes looked up by the next `bits` bits: symbol << 4 | length, or 0 for none.
    private struct Codes {
        var bits = 0
        var table: [UInt16] = []

        init?(_ lengths: ArraySlice<UInt8>) {
            bits = Int(lengths.max() ?? 0)
            guard bits > 0 else { bits = 1; table = [0, 0]; return }   // no codes: fine unless one is used
            var counts = [Int](repeating: 0, count: 17), next = counts
            for l in lengths where l > 0 { counts[Int(l)] += 1 }
            var code = 0
            for l in 1...15 {
                code = (code + counts[l - 1]) << 1
                next[l] = code
                if code + counts[l] > 1 << l { return nil }
            }
            table = [UInt16](repeating: 0, count: 1 << bits)
            for (s, l) in lengths.enumerated() where l > 0 {
                let n = Int(l), c = next[n]
                next[n] += 1
                var i = 0
                for k in 0..<n where c >> k & 1 == 1 { i |= 1 << (n - 1 - k) }   // codes come first bit first
                while i < table.count { table[i] = UInt16(s << 4 | n); i += 1 << n }
            }
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthBits = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let farBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let farBits = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static func run(_ src: UnsafeBufferPointer<UInt8>, _ out: UnsafeMutableBufferPointer<UInt8>) -> Bool {
        var held: UInt64 = 0, have = 0, at = 0, n = 0
        func fill() {
            while have <= 56, at < src.count { held |= UInt64(src[at]) << UInt64(have); at += 1; have += 8 }
        }
        func take(_ k: Int) -> Int? {
            if have < k { fill(); if have < k { return nil } }
            let v = Int(held & (1 << UInt64(k) - 1))
            held >>= UInt64(k)
            have -= k
            return v
        }
        func symbol(_ c: UnsafeBufferPointer<UInt16>, _ bits: Int) -> Int? {
            if have < 15 { fill() }
            let e = c[Int(held & (1 << UInt64(bits) - 1))], l = Int(e & 15)
            guard l > 0, l <= have else { return nil }
            held >>= UInt64(l)
            have -= l
            return Int(e >> 4)
        }
        var last = false
        while !last {
            guard let f = take(1), let kind = take(2) else { return false }
            last = f == 1
            if kind == 0 {   // stored
                at -= have / 8   // whole bytes that were read ahead go back
                held = 0
                have = 0
                guard at + 4 <= src.count else { return false }
                let len = Int(src[at]) | Int(src[at + 1]) << 8
                guard len == ~(Int(src[at + 2]) | Int(src[at + 3]) << 8) & 0xFFFF else { return false }
                at += 4
                guard at + len <= src.count, n + len <= out.count else { return false }
                for i in 0..<len { out[n + i] = src[at + i] }
                at += len
                n += len
                continue
            }
            var lengths: [UInt8], literals = 288
            if kind == 1 {
                lengths = [UInt8](repeating: 8, count: 144) + [UInt8](repeating: 9, count: 112) + [UInt8](repeating: 7, count: 24)
                    + [UInt8](repeating: 8, count: 8) + [UInt8](repeating: 5, count: 30)
            } else if kind == 2 {
                guard let a = take(5), let b = take(5), let c = take(4) else { return false }
                literals = a + 257
                let total = literals + b + 1
                guard literals <= 286, b + 1 <= 30 else { return false }
                var small = [UInt8](repeating: 0, count: 19)
                for i in 0..<(c + 4) { guard let l = take(3) else { return false }; small[order[i]] = UInt8(l) }
                guard let codes = Codes(small[...]) else { return false }
                lengths = []
                while lengths.count < total {
                    guard let s = codes.table.withUnsafeBufferPointer({ symbol($0, codes.bits) }) else { return false }
                    if s < 16 { lengths.append(UInt8(s)); continue }
                    var again: UInt8 = 0
                    if s == 16 { guard let l = lengths.last else { return false }; again = l }
                    guard let more = s == 16 ? take(2) : s == 17 ? take(3) : take(7) else { return false }
                    lengths += [UInt8](repeating: again, count: more + (s == 18 ? 11 : 3))
                }
                guard lengths.count == total else { return false }
            } else { return false }
            guard let lit = Codes(lengths[..<literals]), let far = Codes(lengths[literals...]) else { return false }
            let fine = lit.table.withUnsafeBufferPointer { lt in
                far.table.withUnsafeBufferPointer { ft in
                    while true {
                        guard let s = symbol(lt, lit.bits) else { return false }
                        if s < 256 {
                            guard n < out.count else { return false }
                            out[n] = UInt8(s)
                            n += 1
                        } else if s == 256 {
                            return true
                        } else {
                            guard s < 286, let x = take(lengthBits[s - 257]), let d = symbol(ft, far.bits), d < 30, let y = take(farBits[d]) else { return false }
                            let len = lengthBase[s - 257] + x, back = farBase[d] + y
                            guard back <= n, n + len <= out.count else { return false }
                            for i in n..<(n + len) { out[i] = out[i - back] }
                            n += len
                        }
                    }
                }
            }
            guard fine else { return false }
        }
        return n == out.count
    }
}
