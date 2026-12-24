import EngineKit
import FakeEngine
import Foundation
import simd
@testable import StrataCore
import Testing

@MainActor @Suite("Projects")
struct ProjectTests {
    /// Two plates that differ in everything a project keeps.
    func full() throws -> Workspace {
        let w = try bed(mushroom, brick)
        try w.use(printer: "Flashforge Creator 5 Pro")
        try w.perform(.turn(.y, degrees: 30), on: [2]); try w.perform(.moveBy(x: 31, y: -7, z: 0), on: [2])
        try w.addBox(.blocker, at: try #require(w.scene[1]).bounds.center, on: 1)
        try w.setModelSettings(["walls": .number(6)], on: [2])
        try w.setRange(from: 0, to: 5, values: ["infill": .number(50)])
        try w.addPause(z: 10, kind: .filament)
        try w.paint(2, head: 2, from: 5, to: 10)
        try w.renamePlate(1, to: "Base <1>")
        try w.addPlate(name: "Lids"); try w.add([("Lid", Mesh.box(40, 30, 3))])
        try w.change(["infill": .number(77)]); try w.color("#123456", head: 1)
        return w
    }
    func same(_ a: Workspace, _ b: Workspace) {
        #expect(a.plates.map(\.name) == b.plates.map(\.name) && a.printer.name == b.printer.name && a.plate.name == b.plate.name)
        for (p, q) in zip(a.plates, b.plates) {
            #expect(p.scene.profile == q.scene.profile && p.scene.pauses == q.scene.pauses && p.scene.ranges == q.scene.ranges && p.scene.heads == q.scene.heads)
            #expect(p.scene.models.count == q.scene.models.count)
            for (x, y) in zip(p.scene.models, q.scene.models) {
                #expect(x.name == y.name && x.mesh.vertices == y.mesh.vertices && x.mesh.indices == y.mesh.indices && x.placement == y.placement && x.blockers == y.blockers && x.settings == y.settings && x.head == y.head && x.paint == y.paint)
            }
        }
    }

    @Test("A project looks the same after saving and opening, in one step")
    func roundTrip() async throws {
        let w = try full(), f = try temporary("boxes.3mf")
        try await Export.save(project: w.snapshot, to: f, replace: false)
        let o = try ModelFile.open(f), p = try #require(o.project)
        let other = try bed(brick)
        try other.use(printer: "Flashforge Creator 5 Pro")
        #expect(other.open(p, name: "boxes.3mf") == [])
        same(w, other)
        #expect(Set(other.plates.flatMap(\.scene.models).map(\.id)).count == 3 && !other.plates.flatMap(\.scene.models).contains { $0.id == 1 }, "numbers of their own")
        other.undo()
        #expect(other.plates.count == 1 && other.scene.models.count == 1)
        other.redo(); same(w, other)
        await #expect(throws: Refusal.self) { try await Export.save(project: w.snapshot, to: f, replace: false) }
    }

    @Test("The same printer, whatever was chosen before, and a note for what isn't here")
    func missing() async throws {
        let w = try full(), f = try temporary("a.3mf")
        try await Export.save(project: w.snapshot, to: f, replace: false)
        let p = try #require(try ModelFile.open(f).project), other = try bed()
        #expect(other.open(p, name: "a") == [] && other.printer.name == "Flashforge Creator 5 Pro")
        var odd = p
        odd.printer = "Nobody's"; odd.plates[0].profile?.name = "Mine"; odd.plates[1].profile?.material = "Cheese"
        let third = try bed(), notes = third.open(odd, name: "a").joined(separator: "\n")
        #expect(notes.contains("Nobody's") && notes.contains("Mine") && notes.contains("Cheese"), "\(notes)")
        #expect(third.plates.count == 2 && (try? third.job()) != nil)
    }

    @Test("Damaged and newer projects open as models, and say so")
    func damaged() async throws {
        let w = try full(), f = try temporary("a.3mf")
        try await Export.save(project: w.snapshot, to: f, replace: false)
        let zip = try #require(Zip(try Data(contentsOf: f))), json = try #require(zip.file("Strata/project.json"))
        let core = ["3D/3dmodel.model", "Metadata/model_settings.config", "_rels/.rels"].map { ($0, zip.file($0)!) }
        func open(_ json: Data) throws -> ModelFile.Opened { try ThreeMF.open(Zip.pack(core.map { (name: $0.0, data: $0.1) } + [(name: "Strata/project.json", data: json)]), name: "a.3mf") }
        for (bad, word) in [(Data("{".utf8), "damaged"), (Data("{\"version\":2}".utf8), "newer Strata"), (Data("{\"version\":1}".utf8), "damaged"), (json, "a model is missing")] {
            let o = try open(bad)
            #expect(o.project == nil && o.models.count == 3 && o.notes.contains { $0.contains(word) }, "\(word): \(o.notes)")
        }
    }

    @Test("Several plates for another slicer: rows of beds, and back on plates of their own")
    func plates() async throws {
        let w = try full(), f = try temporary("a.3mf")
        try w.addPlate(name: "Empty")
        try await Export.save(models: w.snapshot, to: f, replace: false)
        let o = try ModelFile.open(f)
        #expect(o.project == nil && o.plates == ["Base <1>", "Lids"] && o.models.map(\.plate) == [0, 0, 1])
        let gap = o.models[2].mesh.bounds.center.x - w.plates[1].scene.models[0].bounds.center.x
        #expect(abs(gap - w.printer.width * 1.2) < 1e-3)
        #expect(ThreeMF.origin(plate: 3, of: 5, bed: [100, 200]) == [0, -240] && ThreeMF.origin(plate: 2, of: 5, bed: [100, 200]) == [240, 0])
        // onto an empty plate and a new one, in one step
        let to = try bed(), ids = try to.add([o], colors: [:], to: 1)
        #expect(ids.count == 3 && to.plates.map(\.name) == ["Base <1>", "Lids"] && to.plates.map(\.scene.models.count) == [2, 1])
        #expect(to.plates.allSatisfy { p in p.scene.models.allSatisfy { $0.bounds.min.x >= 0 && $0.bounds.max.x <= to.printer.width && $0.bounds.min.y >= 0 && $0.bounds.max.y <= to.printer.depth } })
        to.undo(); #expect(to.plates.count == 1 && to.isEmpty)
        // next to a model, everything gets new plates
        let busy = try bed(brick); try busy.add([o], colors: [:], to: 1)
        #expect(busy.plates.map(\.scene.models.count) == [1, 2, 1])
    }

    /// As the other slicer saves it: 256 mm beds, a second copy of an object on plate 2, and one thing outside all plates.
    func foreign() throws -> URL {
        let f = try temporary("foreign.3mf"), box = FileTests.mesh(.box(20, 20, 20))
        try FileTests.threeMF([
            "3D/3dmodel.model": """
                <model unit="millimeter"><resources><object id="2" name="A" type="model">\(box)</object><object id="4" type="model">\(box)</object></resources><build>
                <item objectid="2" transform="1 0 0 0 1 0 0 0 1 100 50 0"/><item objectid="2" transform="1 0 0 0 1 0 0 0 1 347.2 40 0"/><item objectid="4" transform="1 0 0 0 1 0 0 0 1 20 -207.2 0"/></build></model>
                """,
            "Metadata/project_settings.config": "{\"printable_area\": [\"0x0\", \"256x0\", \"256x256\", \"0x256\"]}",
            "Metadata/model_settings.config": """
                <config><object id="2"><metadata key="name" value="A"/></object><object id="4"><metadata key="name" value="B"/></object>
                <plate><metadata key="plater_id" value="1"/><metadata key="plater_name" value="First"/><model_instance><metadata key="object_id" value="2"/><metadata key="instance_id" value="0"/></model_instance></plate>
                <plate><metadata key="plater_id" value="2"/><metadata key="plater_name" value=""/><model_instance><metadata key="object_id" value="2"/><metadata key="instance_id" value="1"/></model_instance></plate>
                <plate><metadata key="plater_id" value="3"/><metadata key="plater_name" value="Third"/><model_instance><metadata key="object_id" value="4"/><metadata key="instance_id" value="0"/></model_instance></plate>
                <assemble><assemble_item object_id="2" instance_id="0"/></assemble></config>
                """]).write(to: f)
        return f
    }

    @Test("Another slicer's plates open as plates, where things stood")
    func opensForeign() async throws {
        let w = try bed(), r = runner(w), f = try foreign()
        try w.use(printer: "Flashforge Creator 5 Pro")                  // 256 mm too
        let t = try await r.run("add_models", ["files": [.string(f.path)]]).text
        #expect(w.plates[2].scene.models[0].name == "B", "only its settings say what it's called")
        #expect(t.contains("Each plate in the file is a plate here") && w.plates.map(\.name) == ["First", "", "Third"] && w.plates.map(\.scene.models.count) == [1, 1, 1], "\(t)")
        let shift = (SIMD2(w.printer.width, w.printer.depth) - 256) / 2, spots = w.plates.map { let c = $0.scene.models[0].bounds.center; return SIMD2(c.x, c.y) - shift }
        for (a, b) in zip(spots, [SIMD2<Double>(110, 60), [50, 50], [30, 110]]) { #expect(simd_distance(a, b) < 0.01, "\(spots)") }
        // the same from the recent files
        r.kept.flush(); try FileManager.default.removeItem(at: f)
        w.startOver(); #expect(w.isEmpty && w.plates.count == 1)
        _ = try await r.run("recent_files", ["action": "open", "name": "foreign.3mf"])
        #expect(w.plates.map(\.name) == ["First", "", "Third"])
    }

    @Test("An AI saves a project, starts over and opens it")
    func ai() async throws {
        let w = try full(), r = runner(w), f = try temporary("p.3mf")
        let t = try await r.run("save_3mf", ["file": .string(f.path), "project": true]).text
        #expect(t.contains("all 2 plates"), "\(t)")
        await #expect(throws: Refusal.self) { try await r.run("save_3mf", ["project": true, "plate": 1, "file": .string(try temporary("x.3mf").path)]) }
        _ = try await r.run("manage_plates", ["action": "new_project"])
        #expect(w.isEmpty && w.plates.count == 1)
        let o = try await r.run("manage_plates", ["action": "open_project", "file": .string(f.path)]).text
        #expect(o.contains("Opened p.3mf") && w.plates.count == 2, "\(o)"); same(try full(), w)
        let g = try temporary("m.3mf")
        #expect(try await r.run("save_3mf", ["file": .string(g.path)]).text.contains("2 plates"))
        await #expect(throws: Refusal.self) { try await r.run("manage_plates", ["action": "open_project", "file": .string(g.path)]) }
        let one = try temporary("one.3mf")
        _ = try await r.run("save_3mf", ["file": .string(one.path), "plate": 2])
        #expect(try ModelFile.open(one).models.map(\.name) == ["Lid"])
    }
}
