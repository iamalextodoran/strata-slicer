import EngineKit
import Foundation
@testable import StrataCore
import simd
import Testing

/// A ball made of a subdivided cube, `n` × `n` squares on each side.
func ball(radius: Float = 20, _ n: Int = 40) -> Mesh {
    var v: [Float] = [], ix: [UInt32] = []
    for a in 0..<3 { for s: Float in [-1, 1] {
        let base = UInt32(v.count / 3)
        for i in 0...n { for j in 0...n {
            var p = SIMD3<Float>(repeating: 0)
            p[a] = s; p[(a + 1) % 3] = Float(i) / Float(n) * 2 - 1; p[(a + 2) % 3] = Float(j) / Float(n) * 2 - 1
            p = simd_normalize(p) * radius
            v += [p.x, p.y, p.z]
        } }
        for i in 0..<n { for j in 0..<n {
            let k = base + UInt32(i * (n + 1) + j), q = [k, k + UInt32(n + 1), k + UInt32(n + 2), k + 1]
            ix += s > 0 ? [q[0], q[1], q[2], q[0], q[2], q[3]] : [q[0], q[2], q[1], q[0], q[3], q[2]]
        } }
    } }
    return Mesh(vertices: v, indices: ix)
}

@MainActor @Suite("Bed tools")
struct BedToolTests {
    @Test("A support blocker sticks to its model and goes to the engine")
    func blockers() throws {
        let w = try bed(mushroom)
        let m = try #require(w.scene[1])
        let spot = SIMD3(m.bounds.min.x + 5, m.bounds.min.y + 5, 30.0)
        try w.addBlocker(at: spot, size: 10, on: 1)
        #expect(w.undoTitle == "Block Supports")
        let before = try #require(w.scene[1]?.blockerBounds.first)
        #expect(simd_distance(before.center, spot) < 1e-6 && abs(before.size.x - 10) < 1e-6)

        try w.perform(.moveBy(x: 20, y: 0, z: 0), on: [1])
        let after = try #require(w.scene[1]?.blockerBounds.first)
        #expect(simd_distance(after.center, before.center + [20, 0, 0]) < 1e-6)
        try w.perform(.turn(.z, degrees: 90), on: [1])
        #expect(abs(try #require(w.scene[1]?.blockerBounds.first).size.x - 10) < 1e-6)

        let job = try w.job()
        #expect(job.objects[0].supportBlockers.count == 1 && job.objects[0].supportBlockers[0].mesh === Blocker.cube)
        #expect(throws: Refusal.self) { try w.setBlockers([Box(min: [300, 300, 0], max: [310, 310, 10])], on: 1) }
        try w.removeBlocker(0, on: 1)
        #expect(w.scene[1]?.blockers.isEmpty == true)
        w.undo()
        #expect(w.scene[1]?.blockers.count == 1)
    }

    @Test("Settings for one model: checked, undone, kept through merge, and sent with it")
    func modelSettings() throws {
        let w = try bed(.box(20, 20, 20), .box(10, 10, 10))
        try w.setModelSettings(["walls": .number(6), "infill": .number(40)], on: [1])
        #expect(w.undoTitle == "Change 2 Settings for Model 1")
        #expect(w.scene[1]?.settings.changed == ["walls": .number(6), "infill": .number(40)] && w.scene[2]?.settings.changed.isEmpty == true)
        #expect(try w.job().objects[0].settings.changed["walls"] == .number(6) && w.job().objects[1].settings.changed.isEmpty)

        #expect(throws: Refusal("Travel is the same for every model, so change it for the whole print.")) { try w.setModelSettings(["travelSpeed": .number(80)], on: [1]) }
        #expect(throws: Refusal.self) { try w.setModelSettings(["walls": .number(-1)], on: [1]) }
        #expect(throws: Refusal.self) { try w.setModelSettings(["layerHeight": .number(0.6)], on: [1]) }       // too thick for a 0.4 mm nozzle
        #expect(throws: Refusal.self) { try w.setModelSettings(["walls": .number(4)], on: [9]) }

        try w.setModelSettings(["walls": nil], on: [1])
        #expect(w.scene[1]?.settings.changed == ["infill": .number(40)] && w.undoTitle == "Reset Walls for Model 1")
        w.undo()
        #expect(w.scene[1]?.settings.changed["walls"] == .number(6))

        try w.addBox(.enforcer, at: try #require(w.scene[2]).bounds.center, on: 2)
        #expect(w.undoTitle == "Add Supports Here" && w.scene[2]?.enforcers.count == 1)
        let merged = try w.merge([1, 2])
        #expect(w.scene[merged]?.settings.changed["walls"] == .number(6) && w.scene[merged]?.enforcers.count == 1)
        #expect(try w.job().objects[0].supportEnforcers.count == 1)
        try w.clearModelSettings(on: [merged])
        #expect(w.scene[merged]?.settings.changed.isEmpty == true)
        #expect(throws: Refusal.self) { try w.clearModelSettings(on: [merged]) }
        try w.removeAllBoxes(.enforcer)
        #expect(w.scene[merged]?.enforcers.isEmpty == true)
    }

    @Test("Pauses and filament changes go in by height, and only below the top")
    func pauses() throws {
        let w = try bed(.box(20, 20, 20))
        try w.addPause(z: 5.1, kind: .pause)
        try w.addPause(z: 12.3, kind: .filament)
        try w.addPause(z: 5.1, kind: .filament)          // the same height: replaced
        #expect(w.scene.pauses.map(\.kind) == [.filament, .filament] && w.scene.pauses.map(\.z) == [5.1, 12.3])
        #expect(w.scene.pauses[0].message == "Change filament at 5.1 mm")
        #expect(throws: Refusal.self) { try w.addPause(z: 25, kind: .pause) }
        #expect(try w.job().pauses.count == 2)
        try w.removePause(near: 12.2)
        #expect(w.scene.pauses.count == 1 && w.undoTitle == "Remove Filament Change")

        let layers = (1...100).map { Layer(z: 0.2 * Double($0), height: 0.2, firstPoint: 0, pointCount: 0, time: 0) }
        let z = try Workspace.z(beforeLayer: 26, in: layers)
        #expect(abs(z - 5.1) < 1e-9 && Workspace.layer(of: Pause(z: z), in: layers) == 26)
        #expect(throws: Refusal.self) { try Workspace.z(beforeLayer: 1, in: layers) }
    }

    @Test("Layer ranges take settings that can change partway up, without overlapping")
    func ranges() throws {
        let w = try bed(.box(20, 20, 20))
        try w.setRange(from: 0, to: 5, values: ["infill": .number(60), "walls": .number(4)])
        #expect(w.undoTitle == "Add Layer Range")
        #expect(throws: Refusal.self) { try w.setRange(from: 4, to: 8, values: ["infill": .number(10)]) }
        #expect(throws: Refusal.self) { try w.setRange(from: 6, to: 8, values: ["supports": .toggle(true)]) }
        #expect(throws: Refusal.self) { try w.setRange(from: 6, to: 8, values: ["infill": .number(500)]) }
        try w.setRange(from: 0, to: 5, values: ["infill": .number(80)])
        #expect(w.scene.ranges.count == 1 && w.scene.ranges[0].settings.changed == ["infill": .number(80)])
        let job = try w.job()
        #expect(job.objects[0].layerRanges == w.scene.ranges && job.problems.isEmpty)
        try w.setRange(from: 0, to: 5, values: [:])
        #expect(w.scene.ranges.isEmpty)
    }

    @Test("Merge makes one model where they were, split takes it apart again, both undo")
    func mergeAndSplit() throws {
        let w = try bed(.box(10, 10, 10), .box(20, 10, 5))
        let a = try #require(w.scene[1]?.bounds), b = try #require(w.scene[2]?.bounds)
        try w.perform(.turn(.z, degrees: 30), on: [2])
        let turned = try #require(w.scene[2]?.bounds)
        let id = try w.merge([1, 2])
        #expect(w.scene.models.count == 1 && w.scene.selection == [id])
        let merged = try #require(w.scene[id]?.bounds)
        #expect(simd_distance(merged.min, simd_min(a.min, turned.min)) < 1e-3 && simd_distance(merged.max, simd_max(a.max, turned.max)) < 1e-3)

        let parts = try w.split(id)
        #expect(parts.count == 2)
        let boxes = parts.compactMap { w.scene[$0]?.bounds }.sorted { $0.size.z > $1.size.z }
        #expect(simd_distance(boxes[0].min, a.min) < 1e-3 && simd_distance(boxes[1].max, turned.max) < 1e-3)
        #expect(throws: Refusal.self) { try w.split(parts[0]) }
        w.undo(); w.undo()
        #expect(w.scene.models.count == 2 && w.scene[2]?.bounds == turned)
        _ = b
    }

    @Test("Replace keeps the place and the turn")
    func replace() throws {
        let w = try bed(.box(10, 10, 10))
        try w.perform(.move(x: 50, y: 60, z: nil), on: [1])
        try w.perform(.turn(.z, degrees: 45), on: [1])
        try w.replace(1, with: .box(10, 10, 30), name: "taller")
        let m = try #require(w.scene[1])
        #expect(m.name == "taller" && abs(m.bounds.center.x - 50) < 1e-6 && abs(m.bounds.center.y - 60) < 1e-6 && abs(m.bounds.min.z) < 1e-9)
        #expect(abs(m.rotation.z - 45) < 1e-6 && abs(m.size.z - 30) < 1e-6)
        #expect(w.undoTitle == "Replace Model 1")
    }

    @Test("Simplify keeps the shape with a tenth of the triangles")
    func simplify() async throws {
        let mesh = ball(radius: 20, 40)
        #expect(mesh.triangleCount == 19200)
        let w = try bed(mesh)
        let before = try #require(w.scene[1]?.bounds)
        try await w.simplify(1, to: 1920)
        let m = try #require(w.scene[1])
        #expect(m.mesh.triangleCount <= 1920 && m.mesh.triangleCount > 1500)
        #expect(simd_distance(m.bounds.center, before.center) < 0.3 && abs(m.size.x - before.size.x) < 0.6)
        // still a ball: every corner close to 20 mm from the middle, and still closed
        let c = m.mesh.bounds.center
        for i in stride(from: 0, to: m.mesh.vertices.count, by: 3) {
            let d = simd_distance(SIMD3<Double>(Double(m.mesh.vertices[i]), Double(m.mesh.vertices[i + 1]), Double(m.mesh.vertices[i + 2])), c)
            #expect(abs(d - 20) < 0.5)
        }
        var edges: [UInt64: Int] = [:]
        let ix = m.mesh.indices
        for t in stride(from: 0, to: ix.count, by: 3) { for k in 0..<3 {
            let a = UInt64(ix[t + k]), b = UInt64(ix[t + (k + 1) % 3])
            edges[min(a, b) << 32 | max(a, b), default: 0] += 1
        } }
        #expect(edges.values.allSatisfy { $0 == 2 })
        #expect(w.undoTitle == "Simplify Model 1")
    }

    @Test("The pre-flight check speaks up about build plate only, idle blockers and pauses above the print")
    func preFlight() async throws {
        // a slab, a post and a cap over the slab: the cap's supports would stand on the slab
        let w = try bed(boxes([[0, 0, 0, 50, 50, 5], [20, 20, 5, 30, 30, 30], [0, 0, 30, 50, 50, 35]]))
        try w.change(["supports": .toggle(true), "supportsBuildPlateOnly": .toggle(true)])
        var text = await w.preFlight(sliced: nil, current: false).text
        #expect(text.contains("hanging over itself"))
        try w.change(["supports": .toggle(false), "supportsBuildPlateOnly": .toggle(false)])
        try w.addBlocker(at: try #require(w.scene[1]).bounds.center, on: 1)
        try w.addPause(z: 34, kind: .pause)
        try w.perform(.scale(x: nil, y: nil, z: 0.5), on: [1])
        text = await w.preFlight(sliced: nil, current: false).text
        #expect(text.contains("support blockers, but supports are off"))
        #expect(text.contains("pause at 34 mm won't happen"))
    }
}

@MainActor @Suite("Kept files")
struct KeptTests {
    func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "strata-kept-\(UUID().uuidString)") }

    @Test("Recent files open from Strata's own copy, newest first")
    func recents() throws {
        let f = folder(); defer { try? FileManager.default.removeItem(at: f) }
        let kept = Kept(folder: f), a = Mesh.box(10, 10, 10), b = ball()
        kept.remember(URL(filePath: "/nowhere/a.stl"), .init(file: "a.stl", models: [.init(name: "a", mesh: a)]))
        kept.remember(URL(filePath: "/nowhere/b.3mf"), .init(file: "b.3mf", models: [.init(name: "b", mesh: b)]))
        kept.remember(URL(filePath: "/nowhere/a.stl"), .init(file: "a.stl", models: [.init(name: "a", mesh: a)]))
        kept.flush()
        #expect(kept.recents.map(\.name) == ["a.stl", "b.3mf"])
        let again = Kept(folder: f)
        #expect(again.recents.map(\.name) == ["a.stl", "b.3mf"])
        let opened = try again.open(again.recents[1]).models
        #expect(opened[0].mesh.id == b.id && opened[0].mesh.vertices == b.vertices && opened[0].mesh.indices == b.indices)
        try again.rename("/nowhere/b.3mf", to: "ball")
        again.forget("/nowhere/a.stl")
        again.flush()
        #expect(Kept(folder: f).recents.map(\.name) == ["ball"])
        // a's copy isn't needed any more
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.appending(path: "models").path).count == 1)
    }

    @Test("Clearing the recent files keeps the copies the bed needs")
    func clear() throws {
        let f = folder(); defer { try? FileManager.default.removeItem(at: f) }
        let w = try StrataCoreTests.bed(.box(10, 10, 10)), kept = Kept(folder: f)
        kept.remember(URL(filePath: "/nowhere/a.stl"), .init(file: "a.stl", models: [.init(name: "a", mesh: ball())]))
        kept.remember(URL(filePath: "/nowhere/b.stl"), .init(file: "b.stl", models: [.init(name: "b", mesh: try #require(w.scene[1]).mesh)]))
        kept.keep(w.scene); kept.flush()
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.appending(path: "models").path).count == 2)
        kept.forgetAll()
        #expect(kept.recents.isEmpty && Kept(folder: f).recents.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.appending(path: "models").path).count == 1)
        #expect(Kept(folder: f).bed()?.models.count == 1)
    }

    @Test("The bed comes back as it was, blockers, pauses and ranges too")
    func bed() throws {
        let f = folder(); defer { try? FileManager.default.removeItem(at: f) }
        let w = try StrataCoreTests.bed(mushroom, .box(10, 10, 10))
        try w.perform(.turn(.y, degrees: 30), on: [2])
        try w.addBlocker(at: try #require(w.scene[1]).bounds.center, on: 1)
        try w.addPause(z: 10, kind: .filament)
        try w.setRange(from: 0, to: 5, values: ["infill": .number(50)])
        try w.addBox(.enforcer, at: try #require(w.scene[2]).bounds.center, on: 2)
        try w.setModelSettings(["walls": .number(6)], on: [2])
        let kept = Kept(folder: f)
        kept.keep(w.scene); kept.flush()

        let back = try StrataCoreTests.bed()
        back.restore(Kept(folder: f))
        #expect(back.scene.models.count == 2 && back.undoTitle == nil)
        for (x, y) in zip(w.scene.models, back.scene.models) {
            #expect(x.name == y.name && x.mesh.id == y.mesh.id && x.placement == y.placement && x.blockers == y.blockers && x.enforcers == y.enforcers && x.settings == y.settings)
        }
        #expect(back.scene.pauses == w.scene.pauses && back.scene.ranges == w.scene.ranges)
        try back.perform(.duplicate(count: 1), on: [1])
        #expect(Set(back.scene.models.map(\.id)).count == 3)
    }
}

@MainActor @Suite("Bed tools for an AI")
struct BedToolAITests {
    @Test("An AI merges, splits, blocks supports, pauses, sets ranges and reopens a recent file")
    func tools() async throws {
        let w = try bed(.box(20, 20, 20), .box(10, 10, 30))
        let r = runner(w)
        #expect(try await r.run("edit_models", ["action": "merge", "models": [1, 2]]).text.contains("Merged into one model"))
        #expect(w.scene.models.count == 1)
        let split = try await r.run("edit_models", ["action": "split"]).text
        #expect(split.contains("Split into 2 models") && w.scene.models.count == 2)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "split", "count": 2]) }

        let id = w.scene.models[0].id, b = w.scene.models[0].bounds
        let box: JSON = ["x": .number(b.center.x), "y": .number(b.center.y), "z": 10, "width": 5, "depth": 5, "height": 5]
        let blocked = try await r.run("edit_models", ["action": "block_supports", "models": .array([.number(Double(id))]), "boxes": [box]]).text
        #expect(blocked.contains("1 support blocker") && blocked.contains("Supports are off"))
        #expect(try await r.run("get_workspace", [:]).text.contains("support blockers: x"))
        let enforced = try await r.run("edit_models", ["action": "enforce_supports", "models": .array([.number(Double(id))]), "boxes": [box]]).text
        #expect(enforced.contains("1 support enforcer") && enforced.contains("they grow only there"))

        let own = try await r.run("edit_models", ["action": "model_settings", "models": .array([.number(Double(id))]), "changes": ["walls=5", "infill=30 %"]]).text
        #expect(own.contains("its own settings: infill=30, walls=5"), "\(own)")
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "model_settings", "changes": ["travelSpeed=90"]]) }
        _ = try await r.run("edit_models", ["action": "model_settings", "models": .array([.number(Double(id))]), "changes": ["walls="]])
        #expect(w.scene[id]?.settings.changed == ["infill": .number(30)])
        _ = try await r.run("edit_models", ["action": "model_settings", "models": .array([.number(Double(id))]), "changes": []])
        #expect(w.scene[id]?.settings.changed.isEmpty == true)

        let paused = try await r.run("layer_changes", ["action": "add_pause", "kind": "filament", "z_mm": 12]).text
        #expect(paused.contains("Filament change at 12 mm"))
        await #expect(throws: Refusal.self) { try await r.run("layer_changes", ["action": "add_pause", "before_layer": 10]) }
        let ranged = try await r.run("layer_changes", ["action": "set_range", "from_mm": 0, "to_mm": 4, "changes": ["infill=50"]]).text
        #expect(ranged.contains("From 0 to 4 mm: infill=50"))
        await #expect(throws: Refusal.self) { try await r.run("layer_changes", ["action": "set_range", "from_mm": 5, "to_mm": 8, "changes": ["temp=200"]]) }
        #expect(try await r.run("layer_changes", ["action": "list"]).text.contains("Filament change at 12 mm"))

        let f = try temporary("part.stl")
        try STLTests.binary(.box(15, 15, 15)).write(to: f)
        _ = try await r.run("add_models", ["files": [.string(f.path)]])
        r.kept.flush()
        #expect(try await r.run("recent_files", ["action": "list"]).text.contains("part.stl"))
        try FileManager.default.removeItem(at: f)
        let opened = try await r.run("recent_files", ["action": "open", "name": "part.stl"]).text
        #expect(opened.contains("Opened part.stl") && w.scene.models.count == 4)
        Window.shared.agrees = false
        await #expect(throws: Refusal.self) { try await r.run("recent_files", ["action": "forget", "name": "part.stl"]) }
    }
}
