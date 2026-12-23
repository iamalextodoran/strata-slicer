import EngineKit
import Foundation
@testable import StrataCore
import simd
import Testing

private let creator = "Flashforge Creator 5 Pro"
private let engine = ProcessInfo.processInfo.environment["STRATA_ENGINE"].map { URL(filePath: $0) }
    ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../engine/build/strata-engine").standardizedFileURL

/// A closed block with steps: `tops` says how high it is in each square of a 10 mm grid. Walls go up in one piece from the bed, so
/// a height range has to cut through them.
private func steps(_ tops: [[Float]]) -> Mesh {
    var v: [Float] = [], ix: [UInt32] = [], known: [SIMD3<Float>: UInt32] = [:]
    func corner(_ p: SIMD3<Float>) -> UInt32 {
        if let i = known[p] { return i }
        let i = UInt32(v.count / 3); known[p] = i; v += [p.x, p.y, p.z]
        return i
    }
    func quad(_ p: SIMD3<Float>...) { let c = p.map(corner); ix += [c[0], c[1], c[2], c[0], c[2], c[3]] }
    let n = tops.count
    func top(_ x: Int, _ y: Int) -> Float { (0..<n).contains(x) && (0..<n).contains(y) ? tops[y][x] : 0 }
    for y in 0..<n { for x in 0..<n {
        let h = top(x, y), a = Float(x) * 10, b = Float(y) * 10
        quad([a, b, h], [a + 10, b, h], [a + 10, b + 10, h], [a, b + 10, h])
        quad([a, b, 0], [a, b + 10, 0], [a + 10, b + 10, 0], [a + 10, b, 0])
        for (dx, dy, p, q) in [(-1, 0, SIMD2<Float>(a, b + 10), SIMD2<Float>(a, b)), (1, 0, [a + 10, b], [a + 10, b + 10]), (0, -1, [a, b], [a + 10, b]), (0, 1, [a + 10, b + 10], [a, b + 10])] {
            let l = top(x + dx, y + dy)
            if l < h { quad([p.x, p.y, l], [q.x, q.y, l], [q.x, q.y, h], [p.x, p.y, h]) }
        }
    } }
    return Mesh(vertices: v, indices: ix)
}
/// 100 × 100 × 3.4 mm, with flat tops at 2.0, 2.6 and 3.4 mm.
private let emblem = steps((0..<10).map { y in (0..<10).map { x in
    let d = max(abs(Float(x) - 4.5), abs(Float(y) - 4.5))
    return d < 2 ? 3.4 : d < 4 ? 2.6 : 2
} })

/// The area each head has on the outside, and that every triangle's corners stay on one side of the heights.
@MainActor private func corners(_ m: Model) -> [(head: UInt8, z: [Double], up: Double, area: Double)] {
    let (v, ix) = m.placedTriangles()
    return (0..<ix.count / 3).map { t in
        let p = (0..<3).map { k in let i = Int(ix[t * 3 + k]) * 3; return SIMD3<Double>(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])) }
        let n = simd_cross(p[1] - p[0], p[2] - p[0])
        return (m.paint?[t] ?? 0, p.map(\.z), n.z, simd_length(n) / 2)
    }
}
@MainActor private func refusal(_ r: ToolRunner, _ tool: String, _ a: [String: JSON], _ says: String, at: SourceLocation = #_sourceLocation) async {
    let before = r.workspace.scene, title = r.workspace.undoTitle
    do { _ = try await r.run(tool, a); Issue.record("should have refused", sourceLocation: at) } catch { #expect(error.localizedDescription.contains(says), "\(error.localizedDescription)", sourceLocation: at) }
    #expect(r.workspace.scene == before && r.workspace.undoTitle == title, sourceLocation: at)
}

@MainActor @Suite("Heads and painting for AIs")
struct HeadToolTests {
    func setup(_ meshes: Mesh...) throws -> (Workspace, ToolRunner) {
        let w = try bed()
        try w.add(meshes.enumerated().map { ("Model \($0.offset + 1)", $0.element) })
        try w.use(printer: creator)
        return (w, runner(w))
    }

    @Test("set_head does what the button does, painting stays, and one undo takes it back")
    func setHead() async throws {
        let (w, r) = try setup(brick, brick), (other, _) = try setup(brick, brick)
        for x in [w, other] { try x.paint(2, head: 2, facing: .up); x.select([2]) }
        try other.print(with: 1)                                                                  // the button
        let t = try await r.run("edit_models", ["action": "set_head", "head": 2]).text            // the selected one, like the other actions
        #expect(w.scene[2]!.head == 1 && w.scene[1]!.head == 0 && w.scene[2]!.paint == other.scene[2]!.paint && w.undoTitle == other.undoTitle && w.undoTitle == "Print with Head 2")
        #expect(t.contains("Prints with head 2. What's painted keeps its own heads") && t.contains("head 2, painted with head 3 (at z 30)") && t.contains("- head 2: PLA") && t.contains("Not sliced yet"), "\(t)")
        #expect(try await r.run("get_workspace", [:]).text.contains("head 2, painted with head 3 (at z 30)"))
        #expect(try await r.run("undo", [:]).text.contains("Took back: Print with Head 2.") && w.scene[2]!.head == 0 && w.scene[2]!.paint != nil)
        _ = try await r.run("edit_models", ["action": "set_head", "head": 4, "models": [1, 2]])
        #expect(w.scene.models.map(\.head) == [3, 3])
        w.select([])
        await refusal(r, "edit_models", ["action": "set_head", "head": 1], "Which model?")
        await refusal(r, "edit_models", ["action": "set_head", "models": [1]], "needs head, from 1 to 4")
        for h in [0, 5, -1] { await refusal(r, "edit_models", ["action": "set_head", "head": .number(Double(h)), "models": [1]], "has heads 1 to 4, not \(h)") }
        await refusal(r, "edit_models", ["action": "set_head", "head": 1, "models": [9]], "no model 9")
        await refusal(r, "edit_models", ["action": "set_head", "head": 1, "all": true], "doesn't use all")
        await refusal(r, "edit_models", ["action": "center", "head": 1, "models": [1]], "doesn't use head")
    }

    @Test("set_head_filament loads and colors in one step, with any color")
    func filament() async throws {
        let (w, r) = try setup(brick)
        let t = try await r.run("set_head_filament", ["head": 2, "material": "petg", "color": "#0044ab"]).text
        #expect(w.heads[1] == Head(material: "PETG", color: "#0044AB") && t.contains("head 2: PETG") && t.contains("shown #0044AB"), "\(t)")
        #expect(w.undoTitle == "Load PETG in Head 2 and Color It" && w.undo() != nil && w.heads[1] == Head.standard(1))
        _ = try await r.run("set_head_filament", ["head": 1, "material": "PETG", "color": "#DC0F0F"])
        #expect(w.profile.material == "PETG" && w.heads[0] == Head(color: "#DC0F0F")); w.undo()
        #expect(w.profile.material == "PLA" && w.heads[0] == Head.standard(0), "both come back in one step")
        _ = try await r.run("set_head_filament", ["head": 3, "color": "#FFFFFF"]); #expect(w.undoTitle == "Color Head 3")
        for bad in ["red", "#FFF", "#GG0000", "DC0F0F", "#DC0F0F00"] { await refusal(r, "set_head_filament", ["head": 2, "color": .string(bad)], "# and six digits") }
        await refusal(r, "set_head_filament", ["head": 2, "material": "Unobtainium", "color": "#000000"], "There is: \(w.library.materials.map(\.name).joined(separator: ", "))")
        await refusal(r, "set_head_filament", ["head": 2], "material, color, or both")
        await refusal(r, "set_head_filament", ["head": 5, "color": "#000000"], "has heads 1 to 4")
        await refusal(r, "set_head_filament", ["color": "#000000"], "needs head")
    }

    @Test("A printer with one head says so")
    func oneHead() async throws {
        let r = runner(try bed(brick))
        for (tool, a) in [("edit_models", ["action": "set_head", "head": 1]), ("edit_models", ["action": "paint", "head": 1, "all": true]), ("set_head_filament", ["head": 1, "color": "#000000"])] as [(String, [String: JSON])] {
            await refusal(r, tool, a, "has one head")
        }
    }

    @Test("A height range is exact on slanted, stretched, mirrored and doubled triangles, and keeps the shape")
    func exact() async throws {
        // a ball, and one where every triangle has its own corners, like in an STL that wasn't welded
        let round = ball(), loose = Mesh(vertices: round.indices.flatMap { i in round.vertices[Int(i) * 3..<Int(i) * 3 + 3] }, indices: (0..<UInt32(round.indices.count)).map { $0 })
        for mesh in [round, loose] {
            let (w, r) = try setup(mesh)
            try w.perform(.turn(.x, degrees: 25), on: [1]); try w.perform(.scale(x: 1.3, y: 0.8, z: 1.1), on: [1]); try w.perform(.mirror(.x), on: [1])
            let before = w.scene[1]!, area = corners(before).reduce(0) { $0 + $1.area }
            _ = try await r.run("edit_models", ["action": "paint", "head": 2, "from_mm": 3.33, "to_mm": 9.17])
            let m = w.scene[1]!, all = corners(m)
            for t in all {
                let inside = t.z.allSatisfy { $0 > 3.33 - 1e-3 && $0 < 9.17 + 1e-3 }, outside = t.z.allSatisfy { $0 < 3.33 + 1e-3 } || t.z.allSatisfy { $0 > 9.17 - 1e-3 }
                #expect(t.head == 2 ? inside : outside)
            }
            #expect(m.paintedHeights.count == 1 && abs(m.paintedHeights[0].from - 3.33) < 1e-3 && abs(m.paintedHeights[0].to - 9.17) < 1e-3)
            #expect(close(m.bounds.min, before.bounds.min) && close(m.bounds.max, before.bounds.max) && abs(volume(m.mesh) - volume(before.mesh)) < abs(volume(before.mesh)) * 1e-5)
            #expect(abs(all.reduce(0) { $0 + $1.area } - area) < area * 1e-5)
            if mesh === round { #expect(closed(m.mesh).open == 0, "no cracks") }
            w.undo(); #expect(w.scene[1]! == before)
        }
    }

    @Test("Flat tops at the end of a range belong to the part below")
    func ends() async throws {
        let (w, r) = try setup(emblem)
        let t = try await r.run("edit_models", ["action": "paint", "head": 2, "from_mm": 2, "to_mm": 2.6]).text
        #expect(t.contains("painted with head 2 (z 2 to 2.6)") && w.undoTitle == "Paint Model 1", "\(t)")
        for t in corners(w.scene[1]!) where t.up > 1e-6 { #expect((t.head == 2) == (abs(t.z[0] - 2.6) < 1e-3), "only the 2.6 top") }
        _ = try await r.run("edit_models", ["action": "paint", "head": 3, "from_mm": 2.6])           // open end: up to the top
        #expect(w.scene[1]!.paintedHeights.map(\.head) == [2, 3] && w.headsUsed == [0, 1, 2])
        _ = try await r.run("edit_models", ["action": "paint", "head": 1, "from_mm": 2])             // its own head takes it away
        #expect(w.scene[1]!.paint == nil)
    }

    @Test("A point fills the flat face there and nothing else")
    func point() async throws {
        let (w, r) = try setup(emblem), c = w.scene[1]!.bounds.center
        _ = try await r.run("edit_models", ["action": "paint", "head": 3, "point": ["x": .number(c.x), "y": .number(c.y), "z": 3.4]])
        var painted = corners(w.scene[1]!).filter { $0.head == 3 }
        #expect(painted.allSatisfy { $0.up > 0 && $0.z.allSatisfy { abs($0 - 3.4) < 1e-3 } } && abs(painted.reduce(0) { $0 + $1.area } - 1600) < 0.01, "the whole 40 × 40 mm top")
        // the ring at 2.6 around it, and a face that a height range has cut
        _ = try await r.run("edit_models", ["action": "paint", "head": 2, "point": ["x": .number(c.x + 25), "y": .number(c.y), "z": 2.6]])
        #expect(abs(corners(w.scene[1]!).filter { $0.head == 2 }.reduce(0) { $0 + $1.area } - (6400 - 1600)) < 0.01)
        _ = try await r.run("edit_models", ["action": "clear_paint"])
        _ = try await r.run("edit_models", ["action": "paint", "head": 2, "to_mm": 1])
        _ = try await r.run("edit_models", ["action": "paint", "head": 4, "point": ["x": .number(w.scene[1]!.bounds.min.x), "y": .number(c.y), "z": 1.5]])
        painted = corners(w.scene[1]!).filter { $0.head == 4 }
        #expect(abs(painted.reduce(0) { $0 + $1.area } - 200) < 0.01, "a whole side, also where it was painted before")
        // two tops at the same height that don't touch
        var two = [[Float]](repeating: Array(repeating: 2, count: 5), count: 5); two[1][1] = 4; two[3][3] = 4
        let (x, q) = try setup(steps(two)), b = x.scene[1]!.bounds
        _ = try await q.run("edit_models", ["action": "paint", "head": 2, "point": ["x": .number(b.min.x + 15), "y": .number(b.min.y + 15), "z": 4]])
        #expect(abs(corners(x.scene[1]!).filter { $0.head == 2 }.reduce(0) { $0 + $1.area } - 100) < 0.01)
        #expect(x.undo() == "Paint Model 1" && x.scene[1]!.paint == nil)
        await refusal(q, "edit_models", ["action": "paint", "head": 2, "point": ["x": 0, "y": 0, "z": 50]], "The closest is at")
        await refusal(q, "edit_models", ["action": "paint", "head": 2, "point": ["x": 0, "y": 0]], "needs x, y and z")
        await refusal(q, "edit_models", ["action": "paint", "head": 2, "point": ["x": 0, "y": 0, "z": "up"]], "has to be a number")
    }

    @Test("All of it, one direction, and clearing")
    func rest() async throws {
        let (w, r) = try setup(brick, brick)
        _ = try await r.run("edit_models", ["action": "paint", "head": 3, "facing": "up", "models": [1]])
        #expect(w.scene[1]!.paint!.filter { $0 == 3 }.count == 2)
        let t = try await r.run("edit_models", ["action": "paint", "head": 2, "all": true, "models": [1]]).text
        #expect(t.contains("Painted with head 2.") && w.scene[1]!.head == 1 && w.scene[1]!.paint == nil && w.headsUsed == [0, 1], "no head waits for nothing")
        #expect(w.undo() == "Paint Model 1" && w.scene[1]!.head == 0 && w.scene[1]!.paint != nil)
        _ = try await r.run("edit_models", ["action": "clear_paint", "models": [1, 2]])
        #expect(w.undoTitle == "Clear Painting" && w.scene[1]!.paint == nil && w.undo() != nil && w.scene[1]!.paint != nil)
        await refusal(r, "edit_models", ["action": "clear_paint", "models": [2]], "no painting to clear")
        await refusal(r, "edit_models", ["action": "clear_paint", "head": 2, "models": [1]], "doesn't use head")
        let one: [String: JSON] = ["action": "paint", "head": 2, "models": [1]]
        await refusal(r, "edit_models", one, "exactly one of these")
        await refusal(r, "edit_models", one.merging(["all": true, "from_mm": 1]) { $1 }, "exactly one of these")
        await refusal(r, "edit_models", one.merging(["all": false]) { $1 }, "exactly one of these")
        await refusal(r, "edit_models", one.merging(["from_mm": 40, "to_mm": 50]) { $1 }, "It goes from 0 to 30 mm")
        await refusal(r, "edit_models", one.merging(["from_mm": 5, "to_mm": 5]) { $1 }, "top must be above the bottom")
        await refusal(r, "edit_models", one.merging(["to_mm": 5, "degrees": 5]) { $1 }, "only goes with facing")
        await refusal(r, "edit_models", ["action": "paint", "head": 9, "all": true, "models": [1]], "has heads 1 to 4")
        await refusal(r, "edit_models", ["action": "paint", "head": 2, "all": true, "models": [1, 2]], "one model at a time")
    }

    @Test("Each change makes the slice out of date, and undo makes it fit again")
    func outdated() async throws {
        let (w, r) = try setup(brick)
        for (tool, a) in [("edit_models", ["action": "set_head", "head": 2]), ("edit_models", ["action": "paint", "head": 2, "to_mm": 5]), ("edit_models", ["action": "paint", "head": 2, "all": true]),
                          ("set_head_filament", ["head": 1, "color": "#DC0F0F"]), ("set_head_filament", ["head": 1, "material": "PETG"])] as [(String, [String: JSON])] {
            #expect(try await r.run("slice", [:]).text.contains("up to date"))
            #expect(try await r.run(tool, a).text.contains("out of date") && !r.slicing.isCurrent, "\(a)")
            w.undo(); #expect(r.slicing.isCurrent)
        }
    }
}

@MainActor @Suite("Heads in 3MF files")
struct HeadFileTests {
    /// Two objects as other slicers save them: one with three parts, and one of its own.
    func file(_ name: String = "badge.3mf", heads: (object: Int, parts: [Int?], other: Int) = (1, [nil, 2, 3], 2), colors: String? = "[\"#dc0f0f\", \"#0044ABFF\", \"#FFFFFF\", \"nope\"]") throws -> URL {
        func meta(_ h: Int?) -> String { h.map { "<metadata key=\"extruder\" value=\"\($0)\"/>" } ?? "" }
        var files = [
            "3D/3dmodel.model": """
                <model unit="millimeter" xmlns:p="p"><resources>
                <object id="4" name="Badge" type="model"><components><component p:path="/3D/Objects/a.model" objectid="1"/><component p:path="/3D/Objects/a.model" objectid="2" transform="1 0 0 0 1 0 0 0 1 0 0 2"/><component p:path="/3D/Objects/a.model" objectid="2" transform="1 0 0 0 1 0 0 0 1 20 0 2"/></components></object>
                <object id="5" name="Pin" type="model">\(FileTests.mesh(.box(5, 5, 5)))</object></resources><build><item objectid="4"/><item objectid="5"/></build></model>
                """,
            "3D/Objects/a.model": "<model unit=\"millimeter\"><resources><object id=\"1\" type=\"model\">\(FileTests.mesh(.box(40, 10, 2)))</object><object id=\"2\" type=\"model\">\(FileTests.mesh(.box(10, 10, 1)))</object></resources></model>",
            "Metadata/model_settings.config": """
                <?xml version="1.0"?><config><object id="4"><metadata key="name" value="Badge"/>\(meta(heads.object))
                \(zip([1, 2, 2], heads.parts).map { "<part id=\"\($0)\" subtype=\"normal_part\"><metadata key=\"name\" value=\"p\"/>\(meta($1))</part>" }.joined())</object>
                <object id="5">\(meta(heads.other))<part id="5" subtype="normal_part"><metadata key="extruder" value="0"/></part></object>
                <plate><metadata key="plater_id" value="1"/><metadata key="extruder" value="9"/></plate></config>
                """,
        ]
        if let colors { files["Metadata/project_settings.config"] = "{\"filament_colour\": \(colors)}" }
        let f = try temporary(name)
        try FileTests.threeMF(files).write(to: f)
        return f
    }
    func setup(_ printer: String = creator, agrees: Bool = false) throws -> (Workspace, ToolRunner, Window) {
        let w = try bed(), window = Window(); window.agrees = agrees
        try w.use(printer: printer)
        return (w, runner(w, window: window), window)
    }

    @Test("Parts keep their heads in one model, with the file's colors, in one step")
    func opens() async throws {
        let (w, r, window) = try setup(), f = try file()
        let t = try await r.run("add_models", ["files": [.string(f.path)]]).text
        #expect(w.scene.models.map(\.name) == ["Badge", "Pin"] && w.scene.models.map(\.head) == [0, 1])
        #expect(w.scene.models[0].paint == [UInt8](repeating: 0, count: 12) + [UInt8](repeating: 2, count: 12) + [UInt8](repeating: 3, count: 12), "also two parts with the same number")
        #expect(w.scene.models[1].paint == nil && w.heads.map(\.color) == ["#DC0F0F", "#0044AB", "#FFFFFF", Head.standard(3).color] && window.questions.isEmpty)
        #expect(t.contains("painted with head 2 (z 2 to 3), 3 (z 2 to 3)") && t.contains("shown #0044AB") && !t.contains("also uses"), "\(t)")
        #expect(try w.job().problems.isEmpty && w.undo() == "Add 2 Models" && w.scene.models.isEmpty && w.heads[0] == Head.standard(0))
        // from the recent files, without the file
        r.kept.flush(); try FileManager.default.removeItem(at: f)
        _ = try await r.run("recent_files", ["action": "open", "name": "badge.3mf"])
        #expect(w.scene.models[0].paint?.last == 3 && w.scene.models[1].head == 1 && w.heads[2].color == "#FFFFFF")
    }

    @Test("Asks before it replaces colors the user picked", arguments: [true, false])
    func asks(_ yes: Bool) async throws {
        let (w, r, window) = try setup(agrees: yes)
        try w.color("#123456", head: 1)
        let t = try await r.run("add_models", ["files": [.string(try file().path)]]).text
        #expect(window.questions.count == 1 && window.questions[0].contains("Head 2: #0044AB instead of #123456"), "\(window.questions)")
        #expect(w.heads.map(\.color).prefix(2) == (yes ? ["#DC0F0F", "#0044AB"] : [Head.standard(0).color, "#123456"]) && w.scene.models.count == 2 && w.scene.models[1].head == 1)
        #expect(t.contains("kept the colors") == !yes)
        _ = try await r.run("undo", [:])
        if yes { try w.fill(head: 0, color: "#DC0F0F"); try w.fill(head: 1, color: "#0044AB"); try w.fill(head: 2, color: "#FFFFFF"); _ = try await r.run("add_models", ["files": [.string(try file().path)]]); #expect(window.questions.count == 1, "the same colors: nothing to ask") }
    }

    @Test("More heads than the printer has: opens anyway and says what changed")
    func tooMany() async throws {
        var (w, r, window) = try setup()
        var t = try await r.run("add_models", ["files": [.string(try file(heads: (2, [6, nil, 3], 7)).path)]]).text
        #expect(t.contains("badge.3mf also uses heads 6 and 7, but \(creator) has 4 heads. What was for them prints with head 1 now."), "\(t)")
        #expect(w.scene.models.map(\.head) == [0, 0] && w.scene.models[0].paint?.last == 3 && w.scene.models[0].paint?[12] == 2)
        t = try await { (w, r, window) = try setup("Ender-3 V2"); return try await r.run("add_models", ["files": [.string(try file().path)]]).text }()
        #expect(t.contains("also uses heads 2 and 3, but Ender-3 V2 has one head") && w.scene.models.allSatisfy { $0.head == 0 && $0.paint == nil } && window.questions.isEmpty, "\(t)")
        #expect(try w.job().problems.isEmpty)
    }

    @Test("Files without heads or with broken settings open as before")
    func plain() async throws {
        #expect(try ModelFile.open(try file(heads: (1, [nil, nil, nil], 1), colors: nil)).models.allSatisfy { $0.head == 0 && $0.paint == nil })
        for bad in ["{", "7", "[1, 2]"] { let o = try ModelFile.open(try file(colors: bad)); #expect(o.models.count == 2 && o.colors.isEmpty) }
        let m = try ModelFile.open(try file(heads: (0, [-1, 999, 2], 1))).models[0]
        #expect(m.head == 0 && m.paint?[12] == 0 && m.paint?.last == 2)
    }
}

@MainActor @Suite("A three-color emblem", .enabled(if: ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil))
struct EmblemTests {
    /// What each head printed on the model, by layer, and how far the walls reach.
    struct Print { var layers: [Int: [Int: Double]] = [:], walls: [Int: Set<Int>] = [:], low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity), tops: [Int: Set<Int>] = [:], top = 0.0 }
    func read(_ s: Sliced) -> Print {
        var p = Print(); let b = s.bounds; p.top = s.layers.last!.z
        let model = Set([Feature.outerWall, .innerWall, .infill, .solidInfill, .topSurface, .bottomSurface, .bridge, .gapFill].map(\.rawValue))
        s.result.path.withPoints { all in
            for (n, l) in s.layers.enumerated() {
                for i in max(1, l.firstPoint)..<l.firstPoint + l.pointCount {
                    let a = all[i - 1], q = all[i]
                    guard q.extrudes, model.contains(q.feature), Double(q.x) > b.min.x - 1, Double(q.x) < b.max.x + 1, Double(q.y) > b.min.y - 1, Double(q.y) < b.max.y + 1 else { continue }     // not the tower
                    p.layers[n, default: [:]][Int(q.tool), default: 0] += Double(simd_distance(SIMD2(a.x, a.y), SIMD2(q.x, q.y)))
                    if q.feature == Feature.topSurface.rawValue { p.tops[n, default: []].insert(Int(q.tool)) }
                    if q.feature == Feature.outerWall.rawValue {
                        // the steps are 100, 80 and 40 mm wide: only the walls that show, not those between two colors inside
                        let out = max(abs(Double(q.x) - b.center.x), abs(Double(q.y) - b.center.y)), half = l.z < 2.01 ? 50.0 : l.z < 2.61 ? 40 : 20
                        if out > half - 0.5 { p.walls[n, default: []].insert(Int(q.tool)) }
                        p.low = simd_min(p.low, SIMD2(q.x, q.y)); p.high = simd_max(p.high, SIMD2(q.x, q.y))
                    }
                }
            }
        }
        return p
    }

    @Test("Red, blue and white with MCP tools alone, sliced by the real engine")
    func emblemEndToEnd() async throws {
        let w = try bed(), r = runner(w, engine: ProcessEngine(executable: engine), patience: .seconds(120)), f = try temporary("emblem.stl")
        try STLTests.binary(emblem).write(to: f)
        _ = try await r.run("manage_printers", ["action": "use", "name": .string(creator)])
        _ = try await r.run("add_models", ["files": [.string(f.path)]])
        _ = try await r.run("change_settings", ["changes": ["firstLayerHeight=0.2"]])                // so layers end at 2.0, 2.6 and 3.4
        #expect(try await r.run("slice", [:]).text.contains("up to date"))
        let plain = read(try #require(r.slicing.last))
        for (i, c) in ["#DC0F0F", "#0044AB", "#FFFFFF"].enumerated() { _ = try await r.run("set_head_filament", ["head": .number(Double(i + 1)), "color": .string(c)]) }
        _ = try await r.run("edit_models", ["action": "set_head", "head": 1])
        _ = try await r.run("edit_models", ["action": "paint", "head": 2, "from_mm": 2, "to_mm": 2.6])
        let t = try await r.run("edit_models", ["action": "paint", "head": 3, "from_mm": 2.6, "to_mm": 3.4]).text
        #expect(t.contains("100 × 100 × 3.4 mm") && t.contains("painted with head 2 (z 2 to 2.6), 3 (z 2.6 to 3.4)") && t.contains("out of date"), "\(t)")
        let sliced = try await r.run("slice", [:]).text, s = try #require(r.slicing.last), p = read(s)
        #expect(s.materials.map(\.color) == ["#DC0F0F", "#0044AB", "#FFFFFF"] && s.filaments.map(\.head) == [0, 1, 2], "\(sliced)")
        #expect(s.layers.count == 17)
        for (n, l) in s.layers.enumerated() {
            let head = l.z < 2.01 ? 0 : l.z < 2.61 ? 1 : 2
            #expect(p.walls[n] == [head], "walls at z \(l.z): \(p.walls[n] ?? [])")
            if let tops = p.tops[n] { #expect(tops == [head], "tops at z \(l.z): \(tops)") }
            // a height range goes right through; only a painted top reaches further down, here one layer into the red
            if abs(l.z - 2) > 0.01 { #expect(p.layers[n]!.keys.sorted() == [head], "inside at z \(l.z)") } else { #expect(p.layers[n]!.keys.sorted() == [0, 1]) }
        }
        #expect(simd_reduce_max(abs(p.low - plain.low)) < 0.02 && simd_reduce_max(abs(p.high - plain.high)) < 0.02 && p.top == plain.top && abs(p.top - 3.4) < 0.001, "\(p.low) \(p.high) \(p.top)")
        #expect(close(w.scene.models[0].size, [100, 100, 3.4]))
    }

    @Test("A painted top goes as deep as the top layers")
    func depth() async throws {
        let w = try bed(.box(40, 40, 5)); try w.use(printer: creator)
        let r = runner(w, engine: ProcessEngine(executable: engine), patience: .seconds(120)), c = w.scene[1]!.bounds.center
        _ = try await r.run("edit_models", ["action": "paint", "head": 2, "point": ["x": .number(c.x), "y": .number(c.y), "z": 5]])
        _ = try await r.run("slice", [:])
        let s = try #require(r.slicing.last), p = read(s), used = p.layers.filter { ($0.value[1] ?? 0) > 1 }.keys.sorted()
        #expect(used == Array(s.layers.count - Int(w.setup.settings.number("topLayers"))..<s.layers.count), "\(used) of \(s.layers.count)")
        #expect(used.map { p.layers[$0]![1]! } == used.map { p.layers[$0]![1]! }.sorted(), "narrower the deeper it is")
    }
}
