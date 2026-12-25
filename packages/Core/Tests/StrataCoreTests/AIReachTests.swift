import EngineKit
import FakeEngine
import Foundation
import simd
@testable import StrataCore
import Testing

/// What an AI couldn't do before 0.17.
@MainActor @Suite("AI tools reach what the buttons do")
struct AIReachTests {
    func marked(_ m: Model) -> [Int] { (m.seam ?? []).enumerated().filter { $0.1 != 0 }.map(\.0) }

    @Test("Lists flat faces, and their points work for painting and laying flat")
    func faces() async throws {
        let w = try bed(Mesh.box(30, 20, 10)), r = runner(w), m = w.scene[1]!
        let (all, count) = m.flatFaces()
        #expect(count == 6 && all.map { Int($0.area.rounded()) } == [600, 600, 300, 300, 200, 200])
        for f in all {
            let same = try #require(m.flatFace(at: f.point))
            #expect(same.triangles.count == 2 && simd_dot(m.normal(ofTriangle: same.triangles[0]), f.normal) > 0.999)
        }
        let t = try await r.run("analyze_models", ["faces": true]).text
        #expect(t.contains("6 flat faces:") && t.contains("600 mm², faces up,") && t.contains("200 mm², faces right,") && t.contains("A point on it: {"))
        let right = try #require(all.first { $0.normal.x > 0.9 })
        let p: JSON = ["x": .number(right.point.x), "y": .number(right.point.y), "z": .number(right.point.z)]
        _ = try await r.run("edit_models", ["action": "lay_flat", "point": p])
        #expect(abs(w.scene[1]!.size.z - 30) < 0.01 && abs(w.scene[1]!.position.z) < 0.01)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "lay_flat", "point": ["x": 0, "y": 0, "z": 90]]) }
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "lay_flat", "side": "top", "point": p]) }
        // turned halfway, a face says which way it leans
        try w.perform(.turn(.x, degrees: 45)); #expect(try await r.run("analyze_models", ["faces": true]).text.contains("(x 0 y"))
    }

    @Test("A mirrored or stretched model's faces still face out")
    func mirrored() throws {
        let w = try bed(Mesh.box(30, 20, 10)); try w.perform(.mirror(.x)); try w.perform(.scale(x: 2, y: nil, z: nil))
        let m = w.scene[1]!, c = m.bounds.center
        let (all, count) = m.flatFaces()
        #expect(count == 6 && Int(all[0].area.rounded()) == 1200 && all.allSatisfy { simd_dot($0.point - c, $0.normal) > 0 })
    }

    @Test("Paints only where several places agree")
    func together() async throws {
        let w = try bed(Mesh.box(30, 20, 50)), r = runner(w)
        _ = try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "facing": "back", "from_mm": 10, "to_mm": 40])
        let m = w.scene[1]!
        #expect(!marked(m).isEmpty && w.undoTitle == "Paint the Seam")
        for t in marked(m) { let z = m.middleOf(t).z; #expect(m.normal(ofTriangle: t).y > 0.99 && z > 10 && z < 40) }
        #expect(abs(marked(m).reduce(0) { $0 + m.areaOf($1) } - 30 * 30) < 1)
        w.undo()
        let top = m.bounds.max, right = SIMD3(top.x, m.bounds.center.y, 25)
        try w.paint(1, with: .seam(.here), from: 20, faceAt: right)
        #expect(abs(marked(w.scene[1]!).reduce(0) { $0 + w.scene[1]!.areaOf($1) } - 20 * 30) < 1)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "all": true, "facing": "back"]) }
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here"]) }
        #expect(throws: Refusal.self) { try w.paint(1, with: .seam(.here), facing: .left, faceAt: right) }        // that face looks right
    }

    @Test("Paints a line up an edge, as wide as asked, as one step")
    func line() async throws {
        let w = try bed(Mesh.box(30, 20, 50)), r = runner(w), b = w.scene[1]!.bounds
        func p(_ z: Double) -> JSON { ["x": .number(b.max.x), "y": .number(b.max.y), "z": .number(z)] }
        let t = try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "line": [p(5), p(45)], "width_mm": 3]).text
        let m = w.scene[1]!, on = marked(m)
        #expect(t.contains("painted=seam") && on.count > 50)
        for k in on { let c = m.middleOf(k); #expect(hypot(c.x - b.max.x, c.y - b.max.y) <= 1.5 && c.z > 3 && c.z < 47) }
        #expect(on.map { m.middleOf($0).z }.min()! < 6 && on.map { m.middleOf($0).z }.max()! > 44)
        w.undo(); #expect(w.scene[1]!.seam == nil && w.scene[1]!.mesh.triangleCount == 12)
        // one side only, and a point off the model says where the surface is
        try w.paint(1, with: .supports(.avoid), facing: .back, along: [SIMD3(b.max.x, b.max.y, 5), SIMD3(b.max.x, b.max.y, 45)])
        let n = w.scene[1]!; for (k, v) in n.supportPaint!.enumerated() where v != 0 { #expect(n.normal(ofTriangle: k).y > 0.99) }
        let e = await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "line": [["x": 0, "y": 0, "z": 5]]]) }
        #expect(e?.localizedDescription.contains("The closest is at") == true)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "paint", "what": "seam", "mark": "here", "facing": "back", "width_mm": 3]) }
    }

    @Test("Shows what's painted, and says so when nothing is")
    func painted() async throws {
        let w = try bed(brick), win = Window(), r = runner(w, window: win)
        await #expect(throws: Refusal.self) { try await r.run("look", ["painted": "seam"]) }
        try w.paint(1, with: .seam(.here), facing: .back)
        #expect(try await r.run("look", ["painted": "seam"]).text.contains("Blue is where the seam goes") && win.looks.last?.painted == .seam)
        await #expect(throws: Refusal.self) { try await r.run("look", ["painted": "supports"]) }
        await #expect(throws: Refusal.self) { try await r.run("look", ["painted": "seam", "layer": 3]) }
    }

    @Test("Opens G-code to look at, and says where the time goes")
    func gcode() async throws {
        let w = try bed(brick), win = Window(), r = runner(w, window: win)
        let sliced = try await r.run("slice", [:]).text
        #expect(sliced.contains("Printing time by kind of line, without travel: "))
        let s = try #require(r.slicing.last), total = s.shares.reduce(0) { $0 + $1.seconds }
        #expect(!s.shares.isEmpty && total > 0 && s.shares.map(\.seconds) == s.shares.map(\.seconds).sorted(by: >))
        let f = try temporary("Look.gcode")
        try ";LAYER_CHANGE\n;TYPE:Outer wall\nG28\nM83\nG1 X100 Y100 Z0.2 F3000\nG1 X120 Y100 E1 F1200\nG1 X120 Y120 E1\n;TYPE:Sparse infill\nG1 X100 Y100 E1\n".write(to: f, atomically: true, encoding: .utf8)
        await #expect(throws: Refusal.self) { try await r.run("look", ["gcode": true]) }
        let t = try await r.run("open_gcode", ["file": .string(f.path)]).text
        #expect(t.contains("Look.gcode") && t.contains("1 layers") || t.contains("1 layer"), "\(t)")
        #expect(t.contains("without travel: ") && t.contains("infill") && w.scene.models.count == 1)
        #expect(try await r.run("look", ["gcode": true, "layer": 1]).text.contains("The G-code file Look.gcode") && win.looks.last?.gcode == true && win.looks.last?.sliced == false)
        #expect(try await r.run("open_gcode", ["close": true]).text.contains("Closed") && win.viewing == nil)
        await #expect(throws: Refusal.self) { try await r.run("open_gcode", ["close": true]) }
        await #expect(throws: Refusal.self) { try await r.run("open_gcode", ["file": "/etc/hosts"]) }
    }

    @Test("Renames a model, and deletes a filament only when the user agrees")
    func housekeeping() async throws {
        let w = Workspace(library: try Library.load(own: temporary("Library"))), win = Window(), r = runner(w, window: win)
        try w.add([("a", brick), ("b", brick)])
        #expect(try await r.run("edit_models", ["action": "rename", "models": [2], "name": "Lid"]).text.contains("2 \"Lid\"") && w.undoTitle?.hasPrefix("Rename") == true)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "rename", "models": [1, 2], "name": "Lid"]) }
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "rename", "models": [1]]) }
        await #expect(throws: Refusal.self) { try await r.run("manage_profiles", ["action": "delete_filament", "name": "PLA"]) }
        #expect(win.questions.isEmpty)
        let c = try w.start(.temperature); _ = try w.save(210, from: c, as: "Mine")
        #expect(w.library.origin(material: "Mine") == .own)
        await #expect(throws: (any Error).self) { try await r.run("manage_profiles", ["action": "delete_filament", "name": "Mine"]) }
        #expect(win.questions.count == 1 && w.library.origin(material: "Mine") == .own)
        win.agrees = true
        #expect(try await r.run("manage_profiles", ["action": "delete_filament", "name": "mine"]).text.contains("Deleted Mine"))
        #expect((try? w.library.material("Mine")) == nil)
    }
}
private extension Model {
    func corners(_ t: Int) -> [SIMD3<Double>] { (0..<3).map { k in let i = Int(mesh.indices[t * 3 + k]) * 3; return placement.apply(SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))) } }
    func middleOf(_ t: Int) -> SIMD3<Double> { corners(t).reduce(.zero, +) / 3 }
    func areaOf(_ t: Int) -> Double { let c = corners(t); return simd_length(simd_cross(c[1] - c[0], c[2] - c[0])) / 2 }
}
