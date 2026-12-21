import EngineKit
import Foundation
@testable import StrataCore
import Testing

@Suite("Model files")
struct FileTests {
    /// Makes a ZIP without packing, or uses the system's own zip for a packed one.
    static func threeMF(_ files: [String: String], packed: Bool = true) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appending(path: "3mf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in files {
            let f = folder.appending(path: name)
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: f)
        }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/zip"); p.currentDirectoryURL = folder; p.arguments = ["-qr", packed ? "-9" : "-0", "out.zip", "."]
        try p.run(); p.waitUntilExit()
        return try Data(contentsOf: folder.appending(path: "out.zip"))
    }
    static func mesh(_ m: Mesh) -> String {
        "<mesh><vertices>" + (0..<m.vertexCount).map { "<vertex x=\"\(m.vertices[$0 * 3])\" y=\"\(m.vertices[$0 * 3 + 1])\" z=\"\(m.vertices[$0 * 3 + 2])\"/>" }.joined(separator: "\n")
            + "</vertices><triangles>" + (0..<m.triangleCount).map { "<triangle v1=\"\(m.indices[$0 * 3])\" v2=\"\(m.indices[$0 * 3 + 1])\" v3=\"\(m.indices[$0 * 3 + 2])\" pid=\"1\"/>" }.joined() + "</triangles></mesh>"
    }

    @Test("3MF: several models, parts, units, positions and names", arguments: [true, false])
    func threeMF(_ packed: Bool) throws {
        let data = try Self.threeMF(["3D/3dmodel.model": """
            <?xml version="1.0"?><!-- <object id="1"> not this one -->
            <model unit="centimeter" xmlns="x"><resources>
            <object id="1" name="A &amp; B" type="model">\(Self.mesh(.box(1, 2, 3)))</object>
            <object id="2" type="model"><components><component objectid="1"/><component objectid="1" transform="1 0 0 0 1 0 0 0 1 4 0 0"/></components></object>
            <object id="3" type="other">\(Self.mesh(.box(9, 9, 9)))</object></resources>
            <build><item objectid="1" transform="0 1 0 -1 0 0 0 0 1 7 7 7"/><item objectid="2"/><item objectid="3"/><item objectid="1" printable="0"/></build></model>
            """], packed: packed)
        let r = try ThreeMF.read(data, name: "t.3mf")
        #expect(r.map(\.name) == ["A & B", ""])
        #expect(r[0].mesh.bounds.size == [20, 10, 30])            // a quarter turn
        #expect(r[1].mesh.bounds.size == [50, 20, 30] && r[1].mesh.triangleCount == 24)
    }

    @Test("3MF: parts in their own files, as several slicers save them")
    func split() throws {
        let data = try Self.threeMF([
            "_rels/.rels": "<Relationships><Relationship Target=\"/3D/main.model\" Id=\"r\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>",
            "3D/main.model": "<model xmlns:p=\"p\"><resources><object id=\"8\" p:UUID=\"1\" name=\"Lid\"><components><component p:path=\"/3D/Objects/a.model\" objectid=\"1\" transform=\"-1 0 0 0 1 0 0 0 1 0 0 0\"/></components></object></resources><build><item objectid=\"8\"/></build></model>",
            "3D/Objects/a.model": "<model unit=\"millimeter\"><resources><object id=\"1\" type=\"model\">\(Self.mesh(.box(4, 5, 6)))</object></resources></model>",
        ])
        let r = try ThreeMF.read(data, name: "t.3mf")
        #expect(r.count == 1 && r[0].name == "Lid" && r[0].mesh.bounds.min.x == -4)
        // mirrored parts still face outwards
        #expect(volume(r[0].mesh) > 119.9)
    }

    @Test("OBJ: polygons, counting from the end, textures and comments")
    func obj() throws {
        let text = "# box\r\nv 0 0 0\nv 10 0 0\nv 10 20 0\nv 0 2e1 0\nv 0 0 3\nv 10 0 3\nv 10 20 3 1 1 1\nv 0 20 3\nvn 0 0 1\nvt 0 0\nf 4/1/1 3/1/1 2/1/1 1/1/1\nf -4 -3 -2 -1\nf 1 2 6 5\nf 2//1 3//1 7//1 6//1\nf 3 4 \\\n 8 7\nf 4 1 5 8\n"
        let m = try OBJ.read(Data(text.utf8), name: "b.obj")
        #expect(m.vertexCount == 8 && m.triangleCount == 12 && m.bounds.size == [10, 20, 3] && abs(volume(m) - 600) < 1e-3)
    }

    @Test("Numbers are read exactly", arguments: ["0", "-0.5", "1e3", "-1.25E-3", "123456789.125", ".5", "5.", "+7", "0.1234567890123456789", "1.17549e-38", "3.4028e38", "000012"])
    func numbers(_ s: String) {
        let r = Data((s + " ").utf8).withUnsafeBytes { raw -> Double? in var b = ByteScanner(raw.bindMemory(to: UInt8.self)); return b.number() }
        #expect(r.map { Float($0) } == Float(Double(s)!))
    }

    @Test("Broken files give a reason, never a crash")
    func broken() throws {
        let good = try Self.threeMF(["3D/3dmodel.model": "<model><resources><object id=\"1\">\(Self.mesh(brick))</object></resources><build><item objectid=\"1\"/></build></model>"])
        #expect(try ThreeMF.read(good, name: "g").count == 1)
        for n in stride(from: 0, to: good.count, by: 7) {
            _ = try? ThreeMF.read(good.prefix(n), name: "cut")
            var d = good; d[n] = d[n] &+ 91; _ = try? ThreeMF.read(d, name: "changed")
        }
        for (why, xml) in ["loop": "<model><resources><object id=\"1\"><components><component objectid=\"1\"/></components></object></resources><build><item objectid=\"1\"/></build></model>",
                           "missing": "<model><build><item objectid=\"4\"/></build></model>", "empty": "<model/>",
                           "corner": "<model><resources><object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"0\"/></vertices><triangles><triangle v1=\"0\" v2=\"1\" v3=\"2\"/></triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>",
                           "unfinished": "<model><resources><object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0"] {
            let d = try Self.threeMF(["3D/3dmodel.model": xml])
            #expect(throws: Refusal.self, "\(why)") { try ThreeMF.read(d, name: "bad") }
        }
        for t in ["", "f 1 2 3", "v 1 2\nf 1 1 1", "v 0 0 0\nf 1 2 3", "v 0 0 0\nv 1 1 1\nv 2 0 0\nf 1 2 99999999999999999999", "hello"] { #expect(throws: Refusal.self) { try OBJ.read(Data(t.utf8), name: "bad") } }
        #expect(throws: Refusal.self) { try ModelFile.read(URL(filePath: "/etc/hosts")) }
        #expect(throws: Refusal.self) { try ModelFile.read(URL(filePath: "/nowhere/x.stl")) }
        #expect(ModelFile.safe("a\nb\u{0}c") == "a b c" && ModelFile.safe("  ") == "Model" && ModelFile.safe(String(repeating: "x", count: 500)).count == 80)
    }

    /// STRATA_MODELS=folder swift test --filter realFiles
    @Test("Opens every real file in a folder", .enabled(if: ProcessInfo.processInfo.environment["STRATA_MODELS"] != nil))
    func realFiles() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["STRATA_MODELS"]!)
        for case let f as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! where ModelFile.kinds.contains(f.pathExtension.lowercased()) {
            let t = ContinuousClock.now
            do {
                let r = try ModelFile.read(f)
                print("FILE", f.lastPathComponent, r.map { "\($0.name) \($0.mesh.triangleCount) \($0.mesh.bounds.size)" }.joined(separator: " | "), ContinuousClock.now - t)
            } catch { print("FILE ✗", f.path, error.localizedDescription) }
        }
    }
}

/// Positive when the triangles face outwards.
func volume(_ m: Mesh) -> Double {
    (0..<m.triangleCount).reduce(0) { sum, t in
        let p = (0..<3).map { k in let i = Int(m.indices[t * 3 + k]) * 3; return SIMD3(Double(m.vertices[i]), Double(m.vertices[i + 1]), Double(m.vertices[i + 2])) }
        return sum + (p[0].x * (p[1].y * p[2].z - p[1].z * p[2].y) - p[0].y * (p[1].x * p[2].z - p[1].z * p[2].x) + p[0].z * (p[1].x * p[2].y - p[1].y * p[2].x)) / 6
    }
}
