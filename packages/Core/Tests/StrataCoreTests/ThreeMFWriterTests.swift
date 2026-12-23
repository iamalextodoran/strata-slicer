import EngineKit
import Foundation
@testable import StrataCore
import simd
import Testing

@MainActor @Suite("Saving for another slicer")
struct ThreeMFWriterTests {
    /// Set STRATA_KEEP_3MF to a folder to keep the file, for opening it in another slicer.
    private func file(_ name: String) throws -> URL {
        if let f = ProcessInfo.processInfo.environment["STRATA_KEEP_3MF"] { return URL(filePath: f).appending(path: name) }
        return try temporary(name)
    }

    @Test("Models come back as they stood, with heads and painting", arguments: [false, true])
    func roundTrip(_ mirrored: Bool) async throws {
        let w = try bed(brick, ball(12))
        try w.use(printer: "Flashforge Creator 5 Pro")
        try w.rename(model: 1, to: "A <b> & \"c\"")
        try w.perform(.turn(.x, degrees: 25), on: [2]); try w.perform(.scale(x: 1.3, y: 0.8, z: 1.1), on: [2])
        if mirrored { try w.perform(.mirror(.x), on: [2]) }
        try w.print(with: 1, [2])
        try w.paint(2, head: 2, from: 5, to: 10); try w.paint(2, head: 0, from: 20, to: nil); try w.paint(1, head: 3, facing: .up)
        let r = runner(w), f = try file("round-\(mirrored).3mf")
        let t = try await r.run("save_3mf", ["file": .string(f.path)]).text
        #expect(t.contains("Saved \(f.path)") && t.contains("pick them there"), "\(t)")
        let o = try ModelFile.open(f)
        #expect(o.models.map(\.name) == w.scene.models.map(\.name) && o.models.map(\.head) == [0, 1] && o.colors.isEmpty && o.notes.isEmpty)
        for (a, b) in zip(o.models, w.scene.models) {
            // without the triangles that have no size, like those at the ends of the ball
            let (v, t) = b.placedTriangles(), real = (0..<t.count / 3).filter { i in Set((0..<3).map { k in let c = Int(t[i * 3 + k]) * 3; return SIMD3(v[c], v[c + 1], v[c + 2]) }).count == 3 }
            #expect(a.paint == real.map { b.paint![$0] } && Set(a.mesh.indices).count == a.mesh.vertices.count / 3)
            #expect(openByNumber(a.mesh) == 0, "no two corners in the same spot"); #expect(close(a.mesh.bounds.min, b.bounds.min, 1e-3) && close(a.mesh.bounds.max, b.bounds.max, 1e-3))
            #expect(closed(a.mesh).volume > 0, "facing out"); #expect(closed(a.mesh).open == 0, "no cracks")
        }
        // and into the app again
        _ = try await r.run("undo", ["steps": 1]); _ = try await r.run("add_models", ["files": [.string(f.path)]])
        #expect(w.scene.models.last!.paintedHeights.map(\.head) == [1, 3] && w.scene.models.last!.head == 1)
    }

    /// Edges without exactly one neighbor, going by the corners' numbers, as other slicers do.
    private func openByNumber(_ m: Mesh) -> Int {
        var edges: [SIMD2<UInt32>: Int] = [:]
        for i in stride(from: 0, to: m.indices.count, by: 3) { for k in 0..<3 { let a = m.indices[i + k], b = m.indices[i + (k + 1) % 3]; edges[[min(a, b), max(a, b)], default: 0] += a < b ? 1 : -1 } }
        return edges.values.count { $0 != 0 }
    }

    @Test("The emblem, painted by height")
    func emblemFile() async throws {
        let w = try bed(emblem), r = runner(w), f = try file("emblem.3mf")
        try w.use(printer: "Flashforge Creator 5 Pro")
        try w.paint(1, head: 1, from: 2, to: 2.6); try w.paint(1, head: 2, from: 2.6, to: nil)
        _ = try await r.run("save_3mf", ["file": .string(f.path)])
        #expect(try ModelFile.open(f).models[0].paint == w.scene.models[0].paint)
    }

    @Test("Every head's code can be read back, and codes in pieces can't")
    func codes() {
        #expect([1, 2, 3, 4, 16, 17, 18, 32].map(ThreeMF.paintCode) == ["4", "8", "0C", "1C", "DC", "EC", "0FC", "EFC"])
        for h in 1...33 { #expect(ThreeMF.head(paintCode: Int(ThreeMF.paintCode(h), radix: 16)!) == h) }
        for c in [0, 1, 3, 5, 0x81, 0x448] { #expect(ThreeMF.head(paintCode: c) == nil) }
    }

    @Test("Fine painting is left out, and it says so")
    func finer() async throws {
        let f = try temporary("fine.3mf"), mesh = FileTests.mesh(.box(10, 10, 10))
        var n = 0
        let painted = mesh.replacing(/<triangle\s/, with: { _ in n += 1; return n == 1 ? "<triangle paint_color=\"8\" " : n == 2 ? "<triangle paint_color=\"4480C0C3\" " : "<triangle " })
        try FileTests.threeMF(["3D/3dmodel.model": "<model unit=\"millimeter\"><resources><object id=\"1\" type=\"model\">\(painted)</object></resources><build><item objectid=\"1\"/></build></model>"]).write(to: f)
        let o = try ModelFile.open(f)
        #expect(o.models[0].paint?.prefix(3) == [2, 0, 0] && o.notes.count == 1)
        let w = try bed(); try w.use(printer: "Flashforge Creator 5 Pro")
        #expect(try await runner(w).run("add_models", ["files": [.string(f.path)]]).text.contains("fine brush"))
    }

    @Test("No printer, filament or settings in it, and no G-code")
    func onlyModels() throws {
        let w = try bed(brick), zip = try #require(Zip(ThreeMF.write(w.scene.models)))
        #expect(Set(zip.names) == ["[content_types].xml", "_rels/.rels", "3d/3dmodel.model", "metadata/model_settings.config"])
        #expect(Zip.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test("Asks before it replaces a file, and says what's wrong")
    func refusals() async throws {
        let w = try bed(), window = Window(), r = runner(w, window: window), f = try temporary("a.3mf")
        await #expect(throws: Refusal.self) { try await r.run("save_3mf", ["file": .string(f.path)]) }
        try w.add([("Part/one", brick)])
        #expect(Export.projectName(w.scene.models) == "Part-one.3mf")
        await #expect(throws: Refusal.self) { try await r.run("save_3mf", ["file": "a.3mf"]) }
        await #expect(throws: Refusal.self) { try await r.run("save_3mf", ["file": "/nowhere/a.3mf"]) }
        _ = try await r.run("save_3mf", ["file": .string(f.deletingPathExtension().path)])
        let before = try Data(contentsOf: f)
        window.agrees = false
        await #expect(throws: Refusal.self) { try await r.run("save_3mf", ["file": .string(f.path)]) }
        let after = try Data(contentsOf: f)
        #expect(window.questions.count == 1 && after == before)
    }
}
