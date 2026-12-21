import EngineKit
import Foundation
@testable import StrataCore
import Testing
import simd

@MainActor @Suite("Heads")
struct HeadTests {
    /// Two bricks on the four-head Flashforge.
    func toolChanger() throws -> Workspace {
        let w = try bed(brick, brick)
        try w.use(printer: "Flashforge Creator 5 Pro")
        return w
    }

    @Test("A head per model, with its own filament and color, undone one step at a time")
    func headPerModel() throws {
        let w = try toolChanger()
        #expect(w.heads.count == 4 && w.heads[0].material == nil && Set(w.heads.map(\.color)).count == 4)
        try w.load("PETG", head: 1)
        #expect(w.undoTitle == "Load PETG in Head 2" && w.heads[1].material == "PETG")
        try w.color("#e11d48", head: 1)
        #expect(w.undoTitle == "Color Head 2" && w.heads[1].color == "#E11D48")
        try w.print(with: 1, [2])
        #expect(w.undoTitle == "Print with Head 2" && w.scene[2]!.head == 1 && w.scene[1]!.head == 0 && w.headsUsed == [0, 1])

        let job = try w.job()
        #expect(job.materials.map(\.type) == ["PLA", "PETG"] && job.materials.map(\.color) == [w.heads[0].color, "#E11D48"])
        #expect(job.objects.map(\.head) == [0, 1] && job.problems.isEmpty, "\(job.problems)")
        let tower = try #require(job.tower)
        #expect(!w.scene.models.contains { $0.bounds.min.x < tower.x + 35 && $0.bounds.max.x > tower.x && $0.bounds.min.y < tower.y + 65 && $0.bounds.max.y > tower.y },
                "the tower stands away from the models")

        #expect(w.undo() == "Print with Head 2" && w.scene[2]!.head == 0)
        #expect(try w.job().materials.count == 1 && w.job().tower == nil, "one head used: no second filament, no tower")
        let undone = [w.undo(), w.undo()]
        #expect(undone == ["Color Head 2", "Load PETG in Head 2"] && w.heads.count == 4, "\(undone)")
        #expect(w.heads[1].material == nil && w.heads[1].color == Head.standard(1).color)
    }

    @Test("The first head's filament is the profile's")
    func firstHead() throws {
        let w = try toolChanger()
        try w.load("PETG", head: 0)
        #expect(w.profile.material == "PETG" && w.heads[0].material == nil)
        #expect(try w.material(head: 0).type == "PETG")
    }

    @Test("Says what's wrong, and changes nothing")
    func refuses() throws {
        let w = try bed(brick), before = w.scene
        #expect(throws: Refusal.self) { try w.print(with: 1, [1]) }         // one head
        #expect(throws: Refusal.self) { try w.load("PETG", head: 1) }
        try w.use(printer: "Flashforge Creator 5 Pro")
        let after = w.scene
        #expect(throws: Refusal.self) { try w.print(with: 4, [1]) }
        #expect(throws: Refusal.self) { try w.print(with: 1, [9]) }
        #expect(throws: Refusal.self) { try w.color("orange", head: 1) }
        #expect(throws: (any Error).self) { try w.load("Unobtainium", head: 1) }
        #expect(w.scene == after && before.models == after.models)
    }

    @Test("A printer with fewer heads moves models to the ones it has")
    func fewerHeads() throws {
        let w = try toolChanger()
        try w.print(with: 3, [1])
        let one = try #require(w.library.printers.first { $0.heads == 1 })
        try w.use(printer: one.name)
        #expect(try w.scene[1]!.head == 0 && w.heads.count == 1 && w.job().materials.count == 1)
        w.undo()
        #expect(w.scene[1]!.head == 3)
    }

    @Test("Merging models with different heads keeps their colors as painting")
    func mergePaints() throws {
        let w = try toolChanger()
        try w.print(with: 2, [2])
        let id = try w.merge([1, 2])
        let m = try #require(w.scene[id])
        #expect(m.head == 0 && m.paint == Array(repeating: 0, count: 12) + Array(repeating: 3, count: 12))
        #expect(try w.headsUsed == [0, 2] && w.job().materials.count == 3)
    }

    @Test("Heads and painting are kept with the bed")
    func kept() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "strata-heads-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: f) }
        let w = try toolChanger()
        try w.load("PETG", head: 1); try w.color("#16A34A", head: 1)
        try w.print(with: 1, [2])
        _ = try w.merge([1, 2])
        let kept = Kept(folder: f)
        kept.keep(w.scene); kept.flush()

        let again = try bed()
        try again.use(printer: "Flashforge Creator 5 Pro")
        again.restore(Kept(folder: f))
        #expect(again.heads[1] == Head(material: "PETG", color: "#16A34A"))
        #expect(again.scene.models.map(\.paint) == w.scene.models.map(\.paint) && again.scene.models.map(\.head) == w.scene.models.map(\.head))
    }

    @Test("Refining splits shared edges the same way, so the shape stays closed and keeps its size")
    func refining() {
        let (m, parents) = brick.refined(edge: 3, most: 100_000)
        #expect(m.triangleCount > 500 && parents.count == m.triangleCount && Set(parents) == Set(0..<12))
        #expect(m.bounds == brick.bounds)
        // closed: every edge is shared by exactly two triangles
        var edges: [UInt64: Int] = [:]
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            for (a, b) in [(m.indices[t], m.indices[t + 1]), (m.indices[t + 1], m.indices[t + 2]), (m.indices[t + 2], m.indices[t])] { edges[UInt64(min(a, b)) << 32 | UInt64(max(a, b)), default: 0] += 1 }
        }
        #expect(edges.values.allSatisfy { $0 == 2 })
        #expect(brick.refined(edge: 3, most: 20).mesh === brick, "too many triangles: left as it is")
    }

    @Test("Paints a band and a top, undone in one step each, and the slice sends it")
    func painting() throws {
        let w = try toolChanger()
        try w.paint(1, head: 2, from: 10, to: 20)
        let m = try #require(w.scene[1]), paint = try #require(m.paint)
        #expect(w.undoTitle == "Paint Model 1" && paint.count == m.mesh.triangleCount && m.mesh.triangleCount > 12)
        // each painted triangle sits in the band
        let (v, ix) = m.placedTriangles()
        for t in 0..<ix.count / 3 where paint[t] != 0 {
            let z = (0..<3).map { Double(v[Int(ix[t * 3 + $0]) * 3 + 2]) }.reduce(0, +) / 3
            #expect(z >= 10 && z <= 20 && paint[t] == 3)
        }
        #expect(paint.contains(0) && paint.contains(3) && w.headsUsed == [0, 2])
        let top = try w.paint(1, head: 1, facing: .up)
        #expect(top > 0 && w.headsUsed == [0, 1, 2])
        let job = try w.job()
        #expect(job.materials.count == 3 && job.objects[0].paint?.count == m.mesh.triangleCount && job.problems.isEmpty, "\(job.problems)")
        #expect(w.undo() == "Paint Model 1" && w.headsUsed == [0, 2])
        try w.paint(1, head: 0, from: 0, to: 30)
        #expect(w.scene[1]!.paint == nil, "painting with its own head everywhere takes it all away")
        #expect(throws: Refusal.self) { try w.paint(1, head: 1) }                 // where?
        #expect(throws: Refusal.self) { try w.paint(1, head: 1, from: 50, to: 60) } // nothing there
        try w.paint(2, head: 3, facing: .left)
        try w.clearPaint([2])
        #expect(w.scene[2]!.paint == nil && w.undoTitle == "Clear Painting")
    }

    @Test("An AI loads, colors, assigns and paints, never too hot")
    func aiTool() async throws {
        let w = try toolChanger(), r = runner(w)
        var t = try await r.run("filaments", ["action": "list"]).text
        #expect(t.contains("4 heads") && t.contains("head 2: PLA"), "\(t)")
        t = try await r.run("filaments", ["action": "load", "head": 2, "material": "PETG"]).text
        #expect(t.contains("head 2: PETG") && w.heads[1].material == "PETG")
        _ = try await r.run("filaments", ["action": "color", "head": 2, "color": "#22C55E"])
        _ = try await r.run("filaments", ["action": "assign", "head": 2, "models": [2]])
        t = try await r.run("filaments", ["action": "paint", "head": 3, "models": [1], "facing": "up"]).text
        #expect(t.hasPrefix("Painted ") && w.scene[2]!.head == 1 && w.heads[1].color == "#22C55E" && w.headsUsed == [0, 1, 2])
        #expect(try await r.run("get_workspace", [:]).text.contains("head 2, "))
        await #expect(throws: Refusal.self) { try await r.run("filaments", ["action": "assign", "head": 7, "models": [1]]) }
        await #expect(throws: Refusal.self) { try await r.run("filaments", ["action": "load", "head": 2, "color": "#000000"]) }
        let one = try bed(brick)
        await #expect(throws: Refusal.self) { try await runner(one).run("filaments", ["action": "assign", "head": 1]) }
    }

    @Test("The brush paints round spots where it goes, and a stroke is one undo step")
    func brush() throws {
        let w = try toolChanger(), m = try #require(w.scene[1]), top = SIMD3(m.bounds.center.x, m.bounds.center.y, m.bounds.max.z)
        try w.beginStroke(on: 1, head: 1, radius: 3)
        w.stroke(on: 1, at: top, head: 1, radius: 3)
        w.stroke(on: 1, at: top + SIMD3(0, 4, 0), head: 1, radius: 3)
        w.endDrag()
        let after = try #require(w.scene[1]), paint = try #require(after.paint)
        #expect(w.undoTitle == "Paint Model 1" && after.mesh.triangleCount > 12)
        let (v, ix) = after.placedTriangles()
        var near = 0
        for t in 0..<ix.count / 3 where paint[t] == 2 {
            let p = (0..<3).map { k in let i = Int(ix[t * 3 + k]) * 3; return SIMD3<Double>(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) }
            let mid = (p[0] + p[1] + p[2]) / 3
            #expect(abs(mid.z - top.z) < 0.01 && min(simd_distance(mid, top), simd_distance(mid, top + SIMD3(0, 4, 0))) <= 3.001)
            near += 1
        }
        #expect(near > 10 && paint.contains(0))
        #expect(w.undo() == "Paint Model 1" && w.scene[1]!.paint == nil && w.scene[1]!.mesh === m.mesh, "one step takes the stroke and the finer triangles back")
    }
}
