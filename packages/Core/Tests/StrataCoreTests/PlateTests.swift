import EngineKit
import FakeEngine
import Foundation
@testable import StrataCore
import Testing

private let program = ProcessInfo.processInfo.environment["STRATA_ENGINE"].map { URL(filePath: $0) }
    ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../engine/build/strata-engine").standardizedFileURL
private let hasEngine = ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil
/// Takes nearly half of a 220 mm bed each way, so four fit.
private let tile = Mesh.box(100, 100, 5)
@MainActor private func counts(_ w: Workspace) -> [Int] { w.plates.map(\.scene.models.count) }

@MainActor @Suite("Plates")
struct PlateTests {
    @Test("A new plate is empty, open, and prints the same way")
    func add() throws {
        let w = try bed(brick)
        try w.change(["infill": .number(33)])
        let id = try w.addPlate(name: " Lids ")
        #expect(w.plate.id == id && w.scene.models.isEmpty && w.value("infill") == .number(33) && w.title(of: id) == "Lids")
        try w.change(["infill": .number(44)])
        w.open(plate: 1)
        #expect(w.value("infill") == .number(33) && w.scene.models.count == 1)
        #expect(throws: Refusal.self) { try w.addPlate(name: String(repeating: "x", count: 61)) }
    }

    @Test("Undo and redo show the plate that changed, and opening one isn't a step")
    func undo() throws {
        let w = try bed(brick), two = try w.addPlate()
        try w.add([("B", brick)])
        w.open(plate: 1)
        #expect(w.undoTitle == "Add B")
        w.undo()
        #expect(w.plate.id == two && w.scene.models.isEmpty)
        w.open(plate: 1); w.redo()
        #expect(w.plate.id == two && w.scene.models.map(\.name) == ["B"])
        w.undo(); w.undo()
        #expect(w.plates.count == 1 && w.scene.models.map(\.name) == ["Model 1"])
        w.redo()
        #expect(w.plates.count == 2 && w.plate.id == two)
    }

    @Test("Deleting a plate can be undone, and the last one stays")
    func delete() throws {
        let w = try bed(brick), two = try w.addPlate()
        try w.add([("B", brick)])
        try w.removePlate(two)
        #expect(w.plates.map(\.id) == [1] && w.plate.id == 1)
        #expect(throws: Refusal.self) { try w.removePlate(1) }
        w.undo()
        #expect(w.plate.id == two && w.scene.models.map(\.name) == ["B"])
        // the one before the open one: the open one stays open
        try w.removePlate(1)
        #expect(w.plate.id == two && w.plates.count == 1)
    }

    @Test("A copy has models of its own")
    func duplicate() throws {
        let w = try bed(brick), copy = try w.duplicatePlate(1)
        #expect(w.plate.id == copy && w.scene.models.map(\.id) == [2] && w.model(1) != nil)
        try w.perform(.remove, on: [2])
        #expect(counts(w) == [1, 0])
    }

    @Test("Plates change places, and the open one stays open")
    func reorder() throws {
        let w = try bed(), two = try w.addPlate(), three = try w.addPlate()
        w.open(plate: two)
        try w.movePlate(three, to: 1)
        #expect(w.plates.map(\.id) == [three, 1, two] && w.plate.id == two && w.number(of: two) == 3)
        #expect(throws: Refusal.self) { try w.movePlate(1, to: 4) }
    }

    @Test("Models move to another plate as one step, and this one stays open")
    func move() throws {
        let w = try bed(brick, brick), new = try w.moveModels([2])
        #expect(counts(w) == [1, 1] && w.plate.id == 1 && w.plate(holding: 2)?.id == new && !w.scene.selection.contains(2))
        #expect(close(w.model(2)!.position, [110, 110, 0]))
        try w.moveModels([1], to: new)
        #expect(counts(w) == [0, 2] && Workspace.problems(w.plate(new)!.scene, w.printer).isEmpty)
        #expect(throws: Refusal.self) { try w.moveModels([1], to: new) }
        w.undo(); w.undo()
        #expect(counts(w) == [2])
    }

    @Test("What doesn't fit goes to as many plates as it takes")
    func spread() throws {
        let w = try bed(tile)
        try w.perform(.duplicate(count: 9))
        w.select([]); try w.perform(.arrange)
        #expect(!w.leftOver.isEmpty)
        let new = try w.spread()
        #expect(counts(w).reduce(0, +) == 10 && new.count == w.plates.count - 1 && counts(w) == [4, 4, 2], "\(counts(w))")
        #expect(w.plates.allSatisfy { Workspace.problems($0.scene, w.printer).isEmpty })
        #expect(Set(w.plates.flatMap { $0.scene.models.map(\.id) }).count == 10)
        #expect(throws: Refusal.self) { try w.spread() }
        w.undo()
        #expect(counts(w) == [10])
    }

    @Test("A model bigger than the bed stays and is still a problem")
    func tooBig() throws {
        let w = try bed(.box(400, 20, 20), tile)
        #expect(throws: Refusal.self) { try w.spread() }
        #expect(w.plates.count == 1 && w.problems.contains { $0.kind == .outside })
    }

    @Test("One printer for all plates")
    func printer() throws {
        let w = try bed(brick), other = try #require(w.library.printers.first { $0.name != w.printer.name }).name
        try w.addPlate()
        try w.use(printer: other)
        #expect(w.plates.allSatisfy { $0.scene.profile.printer == other })
        w.undo()
        #expect(w.plates.allSatisfy { $0.scene.profile.printer != other })
    }

    @Test("Slow work lands on its own plate when another one is opened meanwhile")
    func slow() async throws {
        let w = try bed(tile)
        // it runs up to its first wait before this goes on
        let cut = Task { try await w.cut(1, Cut(axis: .x, at: 110, connector: Cut.Connector.none)) }
        await Task.yield()
        let two = try w.addPlate()
        let ids = try await cut.value.ids
        #expect(w.plate.id == two && w.scene.models.isEmpty && ids.allSatisfy { w.plate(holding: $0)?.id == 1 } && counts(w) == [2, 0])
        w.undo()
        #expect(w.plate.id == 1 && counts(w) == [1, 0])
    }

    @Test("Each plate keeps its own slice")
    func slices() async throws {
        let w = try bed(brick), s = Slicing(w, engine: FakeEngine())
        _ = try await s.start().value
        let one = try #require(s.last)
        #expect(!one.fileName.contains("plate"))
        let two = try w.addPlate()
        #expect(s.last == nil && !s.isCurrent)
        try w.add([("Lid", tile)])
        _ = try await s.start().value
        #expect(s.last?.models.map(\.name) == ["Lid"] && s.last!.fileName.hasSuffix("_plate2.gcode") && s.isCurrent(on: 1) && s.last(on: 1)?.id == one.id)
        try w.change(["infill": .number(50)])
        #expect(!s.isCurrent && s.isCurrent(on: 1))
        w.open(plate: 1)
        #expect(s.isCurrent && s.last?.id == one.id)
        try w.removePlate(two); s.followPlates()
        #expect(s.last(on: two) == nil && s.last?.id == one.id)
    }

    @Test("Slicing another plate waits its turn, and stopping one leaves the other")
    func turns() async throws {
        let w = try bed(brick), s = Slicing(w, engine: FakeEngine(layerTime: .milliseconds(5)))
        let first = s.start()
        let two = try w.addPlate()
        try w.add([("B", brick)])
        let second = s.start()
        #expect(s.isRunning(on: 1) && s.isRunning(on: two))
        s.cancel()
        #expect(!s.isRunning(on: two) && s.isRunning(on: 1))        // at once, not when its turn comes
        _ = try await first.value
        await #expect(throws: EngineError.canceled) { _ = try await second.value }
        #expect(s.isCurrent(on: 1) && s.last(on: two) == nil && !s.isBusy)
    }

    @Test("All plates are there after a restart")
    func restart() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "strata-plates-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        let w = try bed(brick), kept = Kept(folder: f)
        try w.addPlate(name: "Lids")
        try w.add([("Lid", tile)]); try w.change(["infill": .number(44)])
        try w.addPlate(); try w.add([("Third", .box(5, 6, 7))])
        w.open(plate: 1)
        kept.keep(w); kept.flush()
        // forgetting recents sweeps the copies, but not those of the plates that aren't open
        kept.forgetAll()
        let again = Workspace(library: try Library.builtIn(), setup: w.profile)
        again.restore(Kept(folder: f))
        #expect(again.plates.map { $0.scene.models.map(\.name) } == [["Model 1"], ["Lid"], ["Third"]] && again.number(of: again.plate.id) == 1 && again.undoTitle == nil)
        again.open(plate: again.plates[1].id)
        #expect(again.value("infill") == .number(44) && again.title(of: again.plate.id) == "Lids")
        #expect(Set(again.plates.flatMap { $0.scene.models.map(\.id) }).count == 3)
        #expect(try again.addPlate() == 4)
    }

    @Test("One plate is saved the way it always was")
    func oldFile() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "strata-plates-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        let kept = Kept(folder: f)
        kept.keep(try bed(brick)); kept.flush()
        let keys = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.appending(path: "bed.json"))) as? [String: Any]).keys
        #expect(Set(keys) == ["models", "pauses", "ranges"])
    }
}

@MainActor @Suite("Plates and AI")
struct PlateToolTests {
    @Test("Lists, adds, moves and spreads")
    func story() async throws {
        let w = try bed(tile, brick), r = runner(w)
        #expect(!(try await r.run("get_workspace", [:]).text).contains("plate 1"))        // nothing about plates while there's one
        let t = try await r.run("manage_plates", ["action": "move_models", "models": [2]]).text
        #expect(t.contains("Moved to plate 2.") && t.contains("- plate 1 (open): 1 model") && t.contains("- plate 2: 1 model"), "\(t)")
        #expect(try await r.run("manage_plates", ["action": "add", "name": "Lids"]).text.contains("plate 3 “Lids”"))
        #expect(try await r.run("get_workspace", [:]).text.contains("about plate 3 “Lids”, the open one"))
        await #expect(throws: Refusal.self) { try await r.run("manage_plates", ["action": "open", "plate": 9]) }
        await #expect(throws: Refusal.self) { try await r.run("manage_plates", ["action": "list", "name": "x"]) }
        try await _ = r.run("manage_plates", ["action": "delete", "plate": 3])
        #expect(w.plates.count == 2 && w.undoTitle == "Delete Lids")
    }

    @Test("A model's number finds its plate, and plate picks one")
    func finds() async throws {
        let w = try bed(brick), r = runner(w), two = try w.addPlate()
        try w.add([("B", brick)])
        _ = try await r.run("edit_models", ["action": "move", "models": [1], "x_mm": 50])
        #expect(w.plate.id == 1 && close(w.model(1)!.position, [50, 110, 0]))
        let t = try await r.run("change_settings", ["changes": ["infill=44"], "plate": 2]).text
        #expect(w.plate.id == two && w.value("infill") == .number(44) && w.plate(1)!.scene.profile.settings["infill"] != .number(44) && t.contains("This was about plate 2 of 2."))
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "remove", "models": [1, 2]]) }
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "remove", "models": [1], "plate": 2]) }
        #expect(counts(w) == [1, 1])
    }

    @Test("An AI that names no plate doesn't change one the user just opened")
    func switched() async throws {
        let w = try bed(brick), r = runner(w)
        try w.addPlate(); try w.add([("B", brick)]); w.open(plate: 1)
        _ = try await r.run("get_workspace", [:])
        w.open(plate: w.plates[1].id)
        await #expect(throws: Refusal.self) { try await r.run("edit_models", ["action": "remove"]) }
        #expect(counts(w) == [1, 1])
        _ = try await r.run("edit_models", ["action": "remove", "plate": 2, "models": [2]])
        #expect(counts(w) == [1, 0])
    }

    @Test("Slices and saves the plate it was asked for, and leaves the other's slice")
    func save() async throws {
        let w = try bed(brick), r = runner(w)
        _ = try await r.run("slice", [:])
        try w.addPlate(); try w.add([("Lid", tile)])
        let t = try await r.run("slice", ["plate": 2]).text
        #expect(t.contains("Sliced") && r.slicing.isCurrent(on: 1))
        let f = try temporary("x.gcode").deletingLastPathComponent()
        for n in 1...2 { _ = try await r.run("save_gcode", ["file": .string(f.appending(path: "p\(n).gcode").path), "plate": .number(Double(n))]) }
        let one = try String(contentsOf: f.appending(path: "p1.gcode"), encoding: .utf8), two = try String(contentsOf: f.appending(path: "p2.gcode"), encoding: .utf8)
        #expect(one != two)
    }

    @Test("Each plate gives the same G-code as it would alone", .enabled(if: hasEngine))
    func sameGcode() async throws {
        func lines(_ s: Sliced) throws -> [Substring] { try String(contentsOf: s.result.gcode.url, encoding: .utf8).split(separator: "\n").filter { $0.hasPrefix("G") || $0.hasPrefix("M") } }
        let w = try bed(tile, brick); try w.moveModels([2])
        let s = Slicing(w, engine: ProcessEngine(executable: program))
        let one = s.start(); w.open(plate: w.plates[1].id); let two = s.start()
        for (task, mesh) in [(one, tile), (two, brick)] {
            let alone = try bed(mesh), t = try await Slicing(alone, engine: ProcessEngine(executable: program)).start().value
            #expect(try lines(await task.value) == lines(t))
        }
    }
}

@MainActor @Suite("All plates at once")
struct AllPlatesTests {
    /// Five plates with a model each, and the third has one outside the bed as well.
    private func five() throws -> Workspace {
        let w = try bed(brick)
        for _ in 2...5 { try w.addPlate(); try w.add([("Part", brick)]) }
        let bad = w.plates[2]
        w.open(plate: bad.id); try w.perform(.move(x: 500, y: 110, z: 0), on: [bad.scene.models[0].id])
        w.open(plate: 1)
        return w
    }
    private func folder() throws -> URL { try temporary("x").deletingLastPathComponent() }

    @Test("One bad plate out of five leaves four good files and a reason", .enabled(if: hasEngine))
    func fourOfFive() async throws {
        let w = try five(), s = Slicing(w, engine: ProcessEngine(executable: program)), f = try folder()
        #expect(s.startAll().count == 5 && s.all.running.count == 5)
        try await s.waitForAll(.seconds(120))
        let a = s.all
        try #require(a.ready.count == 4)
        #expect(a.ready.map(\.plate) == [w.plates[0], w.plates[1], w.plates[3], w.plates[4]].map(\.id) && a.failed.map(\.plate) == [w.plates[2].id] && !a.isDone)
        #expect(try #require(a.failed.first).why.count > 15, "\(a.failed)")
        #expect(abs(a.printTime - a.ready.map(\.slice.printTime).reduce(0, +)) < 0.001 && a.grams > 0)
        let done = await Export.save(a.ready.map(\.slice), pictures: a.ready.map { _ in nil }, in: f, replace: false)
        #expect(done.failed.isEmpty && Set(done.saved.map(\.lastPathComponent)).count == 4 && done.saved.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(done.saved.map { $0.lastPathComponent.contains("_plate3") } == [false, false, false, false] && done.saved[2].lastPathComponent.contains("_plate4"))
        // only what's missing is done again
        #expect(s.startAll() == [w.plates[2].id])
        s.cancelAll()
    }

    @Test("Skips empty plates and the ones that are done, and Stop stops them all")
    func skips() async throws {
        let w = try bed(brick), s = Slicing(w, engine: FakeEngine(layerTime: .milliseconds(3)))
        try w.addPlate(); try w.add([("B", brick)]); try w.addPlate()
        _ = try await s.start(on: 1).value
        #expect(s.startAll() == [w.plates[1].id] && s.all.count == 2)
        s.cancelAll()
        try await s.waitForAll(.seconds(5))
        #expect(!s.isBusy && s.all.ready.count == 1 && s.all.missing == [w.plates[1].id] && s.all.failed.isEmpty)
    }

    @Test("Never writes over files unless told to, and one that can't be saved doesn't stop the rest")
    func taken() async throws {
        let w = try bed(brick), s = Slicing(w, engine: FakeEngine()), f = try folder()
        try w.addPlate(); try w.add([("B", brick)])
        s.startAll(); try await s.waitForAll(.seconds(120))
        let slices = s.all.ready.map(\.slice)
        try #require(slices.count == 2)
        let first = f.appending(path: slices[0].fileName)
        try Data("mine".utf8).write(to: first)
        #expect(Export.taken(slices, in: f) == [slices[0].fileName])
        let done = await Export.save(slices, pictures: [nil, nil], in: f, replace: false)
        #expect(try done.saved.count == 1 && done.failed.count == 1 && String(contentsOf: first, encoding: .utf8) == "mine")
    }

    @Test("An AI slices and saves all of them")
    func ai() async throws {
        let w = try bed(brick), window = Window(), r = runner(w, window: window), f = try folder()
        try w.addPlate(); try w.add([("B", brick)]); try w.addPlate()
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", ["all": true, "file": .string(f.path)]) }
        await #expect(throws: Refusal.self) { try await r.run("slice", ["all": true, "plate": 2]) }
        let t = try await r.run("slice", ["all": true]).text
        #expect(t.contains("Plate 1: Sliced") && t.contains("Plate 2: Sliced") && t.contains("2 of 2 plates sliced") && !t.contains("This was about"), "\(t)")
        #expect(w.number(of: w.plate.id) == 3)                // the user keeps looking at the same plate
        let saved = try await r.run("save_gcode", ["all": true, "file": .string(f.path)]).text
        #expect(try saved.contains("Saved 2 files") && FileManager.default.contentsOfDirectory(atPath: f.path).count == 2)
        // asks once for all of them
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", ["all": true, "file": .string(f.path)]) }
        #expect(window.questions.count == 1 && window.questions[0].contains("Replace 2 files"))
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", ["all": true, "file": "/nowhere/at/all"]) }
    }
}
