import EngineKit
import FakeEngine
import Foundation
import simd
@testable import StrataCore
import Testing

@MainActor @Suite("Painting the seam and supports")
struct BrushTests {
    @Test("Works with one head, next to colors, and each clears by itself")
    func kinds() throws {
        let w = try bed(brick)
        #expect(try w.paint(1, with: .seam(.here), facing: .back) == 2 && w.undoTitle == "Paint the Seam")
        try w.paint(1, with: .seam(.avoid), facing: .front)
        try w.paint(1, with: .supports(.here), from: 0, to: 10)                 // cuts the mesh, and the seam stays on it
        let m = try #require(w.scene[1])
        #expect(m.mesh.triangleCount > 12 && m.seam?.count == m.mesh.triangleCount && m.supportPaint?.count == m.mesh.triangleCount && m.paint == nil && m.asksForSupports)
        for (t, k) in m.seam!.enumerated() where k != 0 { #expect(m.normal(ofTriangle: t).y * (k == 1 ? 1 : -1) > 0.99) }
        let job = try w.job()
        #expect(job.problems.isEmpty && job.objects[0].seam == m.seam && job.objects[0].supportPaint == m.supportPaint)
        try w.clearPaint([1], of: .seam(.clear))
        #expect(w.scene[1]!.seam == nil && w.scene[1]!.supportPaint != nil)
        try w.paintAll(1, with: .supports(.clear))
        #expect(w.scene[1]!.supportPaint == nil && !w.scene[1]!.asksForSupports)
        w.undo(); w.undo(); #expect(w.scene[1]!.seam == m.seam)
        #expect(throws: Refusal.self) { try w.beginStroke(on: 1, with: .head(0), radius: 3) }
        try w.beginStroke(on: 1, with: .seam(.here), radius: 3)
        w.stroke(on: 1, at: w.scene[1]!.bounds.max, with: .seam(.here), radius: 3); w.endDrag()
        #expect(w.scene[1]!.seam!.count { $0 == 1 } > m.seam!.count { $0 == 1 })
    }

    @Test("Stays through cutting, merging, copying, the kept bed, projects and other slicers' files")
    func stays() async throws {
        let w = try bed(brick, Mesh.box(20, 20, 20))
        try w.paint(1, with: .seam(.here), facing: .back); try w.paint(1, with: .supports(.avoid), facing: .down)
        func marks(_ m: Model, _ k: KeyPath<Model, [UInt8]?>) -> Int { m[keyPath: k]?.count { $0 != 0 } ?? 0 }
        try w.perform(.duplicate(count: 1), on: [1])
        #expect(w.scene.models.allSatisfy { $0.name == "Model 2" || marks($0, \.seam) == 2 && marks($0, \.supportPaint) == 2 })
        // back again as a project, from the bed, and as a plain 3MF
        let f = try temporary("p.3mf"); try await Export.save(project: w.snapshot, to: f, replace: false)
        let other = try bed(); _ = other.open(try #require(try ModelFile.open(f).project), name: "p")
        #expect(zip(other.scene.models, w.scene.models).allSatisfy { $0.seam == $1.seam && $0.supportPaint == $1.supportPaint })
        let folder = FileManager.default.temporaryDirectory.appending(path: "strata-kept-\(UUID().uuidString)"), kept = Kept(folder: folder)
        kept.keep(w); kept.flush()
        let third = try bed(); third.restore(Kept(folder: folder))
        #expect(third.scene.models.map(\.seam) == w.scene.models.map(\.seam) && third.scene.models.map(\.supportPaint) == w.scene.models.map(\.supportPaint))
        let g = try temporary("m.3mf"); try await Export.save(models: w.snapshot, to: g, replace: false)
        let xml = String(decoding: try #require(Zip(try Data(contentsOf: g))?.file("3D/3dmodel.model")), as: UTF8.self)
        #expect(xml.contains("paint_seam=\"4\"") && xml.contains("paint_supports=\"8\"") && !xml.contains("paint_color"))
        let o = try ModelFile.open(g); #expect(o.models[0].seam?.count { $0 == 1 } == 2 && o.models[0].supportPaint?.count { $0 == 2 } == 2 && o.notes.isEmpty)
        let fourth = try bed(), r = runner(fourth)
        _ = try await r.run("add_models", ["files": [.string(g.path)]]); r.kept.flush(); try FileManager.default.removeItem(at: g)
        #expect(marks(fourth.scene.models[0], \.seam) == 2)
        fourth.startOver(); _ = try await r.run("recent_files", ["action": "open", "name": "m.3mf"])
        #expect(marks(fourth.scene.models[0], \.seam) == 2 && marks(fourth.scene.models[0], \.supportPaint) == 2)
        // merged and cut
        let id = try w.merge([1, 2]), merged = try #require(w.scene[id])
        #expect(marks(merged, \.seam) == 2 && merged.seam?.count == merged.mesh.triangleCount)
    }

    @Test("An AI puts the seam at the back and says so")
    func ai() async throws {
        let w = try bed(brick), r = runner(w)
        let t = try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "facing": "back"]).text
        #expect(t.contains("Painted the seam") && t.contains("seam painted: here"), "\(t)")
        let u = try await r.run("edit_models", ["action": "paint", "what": "supports", "mark": "avoid", "facing": "down"]).text
        #expect(u.contains("Supports are off"), "\(u)")
        for bad: [String: JSON] in [["what": "seam", "facing": "back"], ["what": "seam", "mark": "here", "head": 1, "facing": "back"], ["mark": "here", "head": 1, "facing": "back"]] {
            await #expect(throws: Refusal.self) { try await r.run("edit_models", bad.merging(["action": "paint"]) { $1 }) }
        }
        _ = try await r.run("edit_models", ["action": "clear_paint", "what": "seam"])
        #expect(w.scene[1]!.seam == nil && w.scene[1]!.supportPaint != nil)
    }
}
