import Foundation
import Testing
@testable import PrintDeckCore

/// A tetrahedron with corners at 0 and 10 mm: 166.7 mm³.
private let corner = """
<mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="1e1" y="0" z="0"/><vertex x='0' y='10' z='0'/><vertex x="0" y="0" z="10"/></vertices>\
<triangles><triangle v1="0" v2="2" v3="1"/><triangle v1="0" v2="1" v3="3" pid="1" p1="0"/><triangle v1="0" v2="3" v3="2"/><triangle v1="1" v2="2" v3="3"/></triangles></mesh>
"""
private let rels = """
<?xml version="1.0"?><Relationships><Relationship Target="/3D/3dmodel.model" Id="r" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
"""
private func model(_ objects: String, _ items: String, unit: String = "millimeter") -> String {
    "<?xml version=\"1.0\"?><model unit=\"\(unit)\" xmlns:p=\"x\"><resources>\(objects)</resources><build>\(items)</build></model>"
}

/// A stored zip; `big` writes its end as OrcaSlicer does (zip64).
private func zip(_ files: [(String, String)], big: Bool = false) -> Data {
    var out = Data(), list = Data()
    func put(_ d: inout Data, _ v: Int, _ n: Int) { for k in 0..<n { d.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
    for (name, text) in files {
        let b = [UInt8](text.utf8), at = out.count, crc = Int(ZipArchive.crc32(b))
        for (v, n) in [(0x0403_4B50, 4), (20, 2), (0, 2), (0, 2), (0, 4), (crc, 4), (b.count, 4), (b.count, 4), (name.utf8.count, 2), (0, 2)] { put(&out, v, n) }
        out.append(contentsOf: name.utf8)
        out.append(contentsOf: b)
        for (v, n) in [(0x0201_4B50, 4), (20, 2), (20, 2), (0, 2), (0, 2), (0, 4), (crc, 4), (b.count, 4), (big ? 0xFFFF_FFFF : b.count, 4), (name.utf8.count, 2),
                       (big ? 12 : 0, 2), (0, 2), (0, 2), (0, 2), (0, 4), (at, 4)] { put(&list, v, n) }
        list.append(contentsOf: name.utf8)
        if big { put(&list, 1, 2); put(&list, 8, 2); put(&list, b.count, 8) }
    }
    let at = out.count
    out.append(list)
    if big {
        let here = out.count
        for (v, n) in [(0x0606_4B50, 4), (44, 8), (45, 2), (45, 2), (0, 4), (0, 4), (files.count, 8), (files.count, 8), (list.count, 8), (at, 8)] { put(&out, v, n) }
        for (v, n) in [(0x0706_4B50, 4), (0, 4), (here, 8), (1, 4)] { put(&out, v, n) }
    }
    let n = big ? 0xFFFF : files.count
    for (v, k) in [(0x0605_4B50, 4), (0, 2), (0, 2), (n, 2), (n, 2), (list.count, 4), (big ? 0xFFFF_FFFF : at, 4), (0, 2)] { put(&out, v, k) }
    return out
}

private func volume(_ t: [Float]) -> Float {
    stride(from: 0, to: t.count, by: 9).reduce(0) { v, i in
        let a = SIMD3(t[i], t[i + 1], t[i + 2]), b = SIMD3(t[i + 3], t[i + 4], t[i + 5]), c = SIMD3(t[i + 6], t[i + 7], t[i + 8])
        return v + (a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)) / 6
    }
}
private func range(_ t: [Float], _ axis: Int) -> [Float] {
    let v = stride(from: axis, to: t.count, by: 3).map { t[$0] }
    return [v.min() ?? 0, v.max() ?? 0]
}

@Test func threeMFComesInAsItLiesOnItsPlate() throws {
    let m = model("<!-- <object id=\"1\"/> --><object id=\"1\" type=\"model\">\(corner)</object><object id=\"2\" type=\"support\">\(corner)</object><object id=\"9\">\(corner)</object>",
                  "<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 100 50 0\"/><item objectid=\"1\" transform=\"-1 0 0 0 1 0 0 0 2 0 0 5\"/><item objectid=\"2\"/><item objectid=\"9\" printable=\"0\"/>")
    for big in [false, true] {
        let t = try ThreeMF.read(zip([("_rels/.rels", rels), ("3D/3dmodel.model", m)], big: big))
        #expect(t.count == 72)
        // The mirrored one, twice as tall, still faces outwards.
        #expect(abs(volume(t) - 500) < 0.1)
        #expect(range(t, 0) == [-10, 110] && range(t, 1) == [0, 60] && range(t, 2) == [0, 25])
    }
    // Without the file that names the model, and in inches: the moves too.
    let inches = try ThreeMF.read(zip([("3D/3dmodel.model", model("<object id=\"1\">\(corner)</object>", "<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 1 0 0\"/>", unit: "inch"))]))
    #expect(abs(range(inches, 0)[0] - 25.4) < 0.001 && abs(range(inches, 0)[1] - 279.4) < 0.001)
}

@Test func threeMFFromASlicer() throws {
    // Shapes in files of their own, and a modifier that isn't printed.
    let main = model("<object id=\"8\"><components><component p:path=\"/3D/Objects/a.model\" objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 5 0 0\"/><component p:path=\"/3D/Objects/a.model\" objectid=\"2\"/></components></object>",
                     "<item objectid=\"8\" transform=\"2 0 0 0 2 0 0 0 2 0 0 0\" printable=\"1\"/>")
    let one = model("<object id=\"1\">\(corner)</object><object id=\"2\">\(corner)</object>", "")
    let marks = "<config><object id=\"8\"><part id=\"1\" subtype=\"normal_part\"></part><part id=\"2\" subtype=\"modifier_part\"></part></object></config>"
    let t = try ThreeMF.read(zip([("_rels/.rels", rels), ("3D/3dmodel.model", main), ("3D/Objects/a.model", one), ("Metadata/model_settings.config", marks)], big: true))
    #expect(t.count == 36 && abs(volume(t) - 8000.0 / 6) < 0.1 && range(t, 0)[0] == 10)
    #expect(try ThreeMF.read(zip([("3D/3dmodel.model", main), ("3D/Objects/a.model", one)])).count == 72)
}

@Test func damagedThreeMFSaysSo() throws {
    func message(_ d: Data) -> String { do { _ = try ThreeMF.read(d); return "" } catch { return error.localizedDescription } }
    let item = "<item objectid=\"1\"/>"
    #expect(message(zip([("3D/3dmodel.model", model("", ""))])).contains("no shapes"))
    for m in [model("<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"0\"/></vertices><triangles><triangle v1=\"0\" v2=\"1\" v3=\"2\"/></triangles></mesh></object>", item),
              model("<object id=\"1\"><components><component objectid=\"1\"/><component objectid=\"1\"/></components></object>", item),   // made of itself
              model("<object id=\"1\">\(corner)</object>", "<item objectid=\"1\" transform=\"1 2 3\"/>")] {
        #expect(message(zip([("3D/3dmodel.model", m)])).contains("damaged"))
    }
    #expect(message(Data()).contains("damaged") && message(Data("solid x".utf8)).contains("damaged"))
    let good = zip([("3D/3dmodel.model", model("<object id=\"1\">\(corner)</object>", item))])
    #expect(message(good) == "" && ModelFile.is3MF(good) && !ModelFile.is3MF(Data()))
    // Cut off anywhere, or with a byte changed, it must not crash.
    for n in 0..<good.count {
        #expect(message(good.prefix(n)) != "")
        var g = good
        g[n] ^= 0x55
        _ = message(g)
    }
}

/// `deflated.3mf` was packed by Python's zipfile (zlib): 120 spheres' worth of varied text, so it has all kinds of codes.
@Test func deflatedThreeMF() throws {
    let url = try #require(Bundle.module.url(forResource: "deflated", withExtension: "3mf", subdirectory: "Fixtures"))
    let t = try ModelFile.read(url)
    #expect(t.count / 9 == 7808 && abs(volume(t) - 33_300) < 200)
    #expect(abs(range(t, 2)[0] - 0) < 0.01 && abs(range(t, 2)[1] - 40) < 0.01)
    let d = try Data(contentsOf: url)
    // Named as something else, it is still a 3MF.
    let other = FileManager.default.temporaryDirectory.appendingPathComponent("pd-\(UUID().uuidString).stl")
    try d.write(to: other)
    defer { try? FileManager.default.removeItem(at: other) }
    #expect(try ModelFile.read(other).count == t.count)
    // A changed byte is noticed, wherever it is in the squeezed data.
    let from = 60, step = max(1, d.count / 150)
    for n in stride(from: from, to: d.count - 400, by: step) {
        var g = d
        g[n] ^= 0x10
        #expect(throws: (any Error).self) { try ThreeMF.read(g) }
    }
}

@Test func inflateKnowsEveryKindOfBlock() {
    func unpack(_ b: [UInt8], _ n: Int) -> [UInt8]? { b.withUnsafeBufferPointer { Inflate.unpack($0, size: n) } }
    // zlib's raw output for "hello hello hello hello\n": fixed codes with a repeat that overlaps itself; and "abc" stored.
    #expect(unpack([0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x27, 0xB9, 0x00], 24) == [UInt8]("hello hello hello hello\n".utf8))
    #expect(unpack([1, 3, 0, 0xFC, 0xFF, 97, 98, 99], 3) == [97, 98, 99])
    #expect(unpack([1, 3, 0, 0xFC, 0xFF, 97, 98], 3) == nil && unpack([1, 3, 0, 0xFC, 0xFE, 97, 98, 99], 3) == nil)
    #expect(unpack([7], 0) == nil && unpack([], 0) == nil && unpack([1, 3, 0, 0xFC, 0xFF, 97, 98, 99], 2_000_000_000) == nil)
}

@Test func importedModelsKeepBothOfOneName() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("pd-keep-\(UUID().uuidString)")
    let folder = base.appendingPathComponent("models"), inbox = base.appendingPathComponent("inbox")
    for d in [folder, inbox] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    defer { try? fm.removeItem(at: base) }
    let sent = inbox.appendingPathComponent("clip.3mf")
    try Data("one".utf8).write(to: sent)
    let first = try DesignFiles.keep(sent, in: folder)
    #expect(first.lastPathComponent == "clip.3mf")
    #expect(try DesignFiles.keep(sent, in: folder).lastPathComponent == "clip.3mf")
    try Data("two".utf8).write(to: sent)
    let second = try DesignFiles.keep(sent, in: folder)
    #expect(second.lastPathComponent == "clip 2.3mf")
    #expect(try Data(contentsOf: first) == Data("one".utf8) && Data(contentsOf: second) == Data("two".utf8))
    #expect(try DesignFiles.keep(second, in: folder) == second)
}

/// A 3MF goes through the slicer as an STL does. PD_3MF names another file to try (a real plate, say).
@Test func a3MFSlices() throws {
    let given = ProcessInfo.processInfo.environment["PD_3MF"].map(URL.init(fileURLWithPath:))
    let file = try #require(given ?? Bundle.module.url(forResource: "deflated", withExtension: "3mf", subdirectory: "Fixtures"))
    let model = try SliceModel.load(file)
    let r = try Slicer.slice(model, settings: SliceSettings.defaults, printer: SlicePrinter(cosmos: true), cancel: SliceCancel()) { _ in }
    let path = Toolpath.parse(try Data(contentsOf: r.file))
    #expect(r.layers > 1 && r.grams > 0)
    #expect(abs(path.maxZ - model.size.z) < 0.5)
    print("sliced \(model.name): \(r.layers) layers, \(r.grams) g, \(Int(r.seconds / 60)) min, top \(path.maxZ) mm")
}
