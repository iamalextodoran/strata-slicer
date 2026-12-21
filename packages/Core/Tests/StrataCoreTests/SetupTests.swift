import EngineKit
import FakeEngine
import Foundation
@testable import StrataCore
import simd
import Testing

/// Closed boxes put together, each from (x0, y0, z0) to (x1, y1, z1).
func boxes(_ list: [[Float]]) -> Mesh {
    var v: [Float] = [], ix: [UInt32] = []
    for b in list {
        let box = Mesh.box(b[3] - b[0], b[4] - b[1], b[5] - b[2]), base = UInt32(v.count / 3)
        for i in stride(from: 0, to: box.vertices.count, by: 3) { v += [box.vertices[i] + b[0], box.vertices[i + 1] + b[1], box.vertices[i + 2] + b[2]] }
        ix += box.indices.map { $0 + base }
    }
    return Mesh(vertices: v, indices: ix)
}
/// A stem with a wide cap on top: needs supports as it is, none upside down.
let mushroom = boxes([[20, 20, 0, 30, 30, 30], [0, 0, 30, 50, 50, 40]])

@MainActor @Suite("Setups")
struct SetupTests {
    @Test("A cube stands steady, with nothing in the air")
    func cube() async throws {
        let w = try bed(.box(20, 20, 20))
        let a = try #require(await w.analyze()[1])
        #expect(abs(a.volume - 8000) < 1 && abs(a.area - 2400) < 1)
        #expect(a.now.supportVolume < 1 && a.now.overhangArea < 1 && a.now.stable && abs(a.now.contactArea - 400) < 1 && a.now.fits)
        #expect(a.options.count >= 6)
    }

    @Test("The cap of a mushroom needs supports, unless it's upside down")
    func overhang() async throws {
        let w = try bed(mushroom)
        let a = try #require(await w.analyze()[1])
        // the cap's underside, 30 mm above the bed; over the stem it stands on the stem
        #expect(abs(a.now.overhangArea - 2500) < 1)
        #expect(a.now.supportVolume > 2400 * 30 * 0.9 && a.now.supportVolume < 2400 * 30 * 1.1)
        let flipped = try #require(a.options.first { $0.down == [0, 0, 1] })
        #expect(flipped.supportVolume < 1 && abs(flipped.contactArea - 2500) < 1 && flipped.stable)
    }

    @Test("Suggests turning it over, and one undo takes it all back")
    func suggestAndApply() async throws {
        let w = try bed(mushroom)
        try w.change(["supports": .toggle(true)])
        let before = w.scene
        let list = await w.suggest(goal: .balanced)
        let best = try #require(list.first)
        #expect(best.options[1]?.down == [0, 0, 1] && best.title == "Upside down")
        #expect(best.settings["supports"] == .toggle(false))
        #expect(best.reasons.contains { $0.contains("no supports") })
        #expect(Set(list.map(\.id)).count == list.count && list.count >= 2)

        // slicing it on the side leaves the bed alone
        let job = try w.job(for: best)
        #expect(w.scene == before && job.settings.isOn("supports") == false)

        try w.apply(best)
        let m = w.scene.models[0]
        #expect(abs(m.size.z - 40) < 1e-6 && abs(m.bounds.min.z) < 1e-9 && close(m.position, SIMD3(before.models[0].position.x, before.models[0].position.y, 0)))
        #expect(w.value("supports") == .toggle(false) && w.undoTitle == "Use Setup A")
        w.undo()
        #expect(w.scene.models == before.models && w.scene.profile == before.profile)
    }

    @Test("Goals change the settings")
    func goals() async throws {
        let w = try bed(.box(20, 20, 20))
        let strong = try #require(await w.suggest(goal: .strong).first), looks = try #require(await w.suggest(goal: .looks).first), fast = try #require(await w.suggest(goal: .fast).first)
        #expect(strong.settings["walls"] == .number(5) && strong.settings["infill"] == .number(40))
        #expect(looks.settings["layerHeight"] == .number(0.12))
        #expect(fast.settings["layerHeight"] == .number(0.28) && fast.settings["infill"] == .number(10))
        // nothing that's already so
        #expect(strong.settings["supports"] == nil)
    }

    @Test("A bar lies down to be strong, and turns on the bed to fit")
    func lieDown() async throws {
        let w = try bed(.box(10, 10, 60))
        #expect(try #require(await w.suggest(goal: .strong).first).options[1]!.size.z == 10)
        let long = try bed(.box(250, 12, 12))
        let s = try #require(await long.suggest(goal: .balanced).first)
        #expect(s.fits && s.options[1]!.spin > 0)
        try long.apply(s)
        #expect(long.problems.isEmpty)
    }

    @Test("Says when it can't fit at all, and refuses to use that")
    func tooBig() async throws {
        let w = try bed(.box(260, 240, 200))
        let s = try #require(await w.suggest(goal: .balanced).first)
        #expect(!s.fits && s.warnings.contains { $0.contains("doesn't fit") })
        #expect(throws: Refusal.self) { try w.apply(s) }
    }

    @Test("The check before printing finds what would spoil the print")
    func preFlight() async throws {
        let empty = try bed()
        #expect(await empty.preFlight(sliced: nil, current: false).verdict == .blocked)

        let w = try bed(mushroom)
        var check = await w.preFlight(sliced: nil, current: false)
        #expect(check.verdict == .warnings && check.items.contains { $0.text.contains("hang in the air") && $0.fix?.contains("upside down") == true })
        try w.perform(.move(x: 300, y: nil, z: nil), on: [1])
        check = await w.preFlight(sliced: nil, current: false)
        #expect(check.verdict == .blocked && check.text.contains("outside the bed"))

        let tower = try bed(.box(8, 8, 120))
        check = await tower.preFlight(sliced: nil, current: false)
        #expect(check.items.contains { $0.text.contains("barely touches the bed") })
    }

    @Test("An AI gets setups, compares them on the side and uses one")
    func tools() async throws {
        let w = try bed(mushroom), r = runner(w)
        let analysis = try await r.run("analyze_models", [:]).text
        #expect(analysis.contains("As it lies now") && analysis.contains("g of supports") && analysis.contains("Upside down"))
        let text = try await r.run("suggest_setups", ["goal": "strong"]).text
        #expect(text.contains("A. Upside down") && text.contains("walls=5") && r.setups.shown)
        let before = w.scene
        let compared = try await r.run("compare_setups", ["setups": ["a", "B"]]).text
        #expect(compared.contains("A. Upside down") && compared.contains("B. ") && compared.contains("g of filament") && w.scene == before && r.slicing.last == nil)
        #expect(r.setups.trials.count == 2)
        await #expect(throws: Refusal.self) { try await r.run("apply_setup", ["setup": "A", "changes": ["temp=320"]]) }
        let used = try await r.run("apply_setup", ["setup": "A", "changes": ["infill=30"]]).text
        #expect(used.contains("Using setup A") && w.value("infill") == .number(30) && w.value("walls") == .number(5) && w.undoTitle == "Use Setup A")
        // the bed changed, so the old setups don't fit any more
        await #expect(throws: Refusal.self) { try await r.run("apply_setup", ["setup": "B"]) }
        let check = try await r.run("check_print", [:]).text
        #expect(check.contains("isn't sliced yet") && !check.contains("hang in the air"))
        w.undo()
        #expect(w.scene.models == before.models)
    }
}
