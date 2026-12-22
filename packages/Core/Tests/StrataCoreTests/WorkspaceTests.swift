import EngineKit
import Foundation
@testable import StrataCore
import simd
import Testing

func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ e: Double = 1e-4) -> Bool { simd_reduce_max(abs(a - b)) < e }
/// Different in every direction, so a mix-up shows.
let brick = Mesh.box(10, 20, 30)

@MainActor func bed(_ meshes: Mesh...) throws -> Workspace {
    let w = Workspace(library: try Library.builtIn())
    if !meshes.isEmpty { try w.add(meshes.enumerated().map { ("Model \($0.offset + 1)", $0.element) }) }
    return w
}

@MainActor @Suite("Workspace")
struct WorkspaceTests {
    @Test("A new model stands in the middle of the bed")
    func add() throws {
        let w = try bed(brick), m = w.scene.models[0]
        #expect(close(m.position, [110, 110, 0]) && close(m.size, [10, 20, 30]))
        #expect(w.scene.selection == [1] && w.undoTitle == "Add Model 1")
        w.undo()
        #expect(w.scene.models.isEmpty && w.redoTitle == "Add Model 1")
    }

    @Test("A model can be renamed, as one step")
    func rename() throws {
        let w = try bed(brick)
        try w.rename(model: 1, to: "  Lily  ")
        #expect(w.scene.models[0].name == "Lily" && w.undoTitle == "Rename Model 1")
        try w.rename(model: 1, to: " "); try w.rename(model: 1, to: "Lily")
        #expect(w.scene.models[0].name == "Lily" && w.undoTitle == "Rename Model 1")
        w.undo()
        #expect(w.scene.models[0].name == "Model 1")
        #expect(throws: Refusal.self) { try w.rename(model: 9, to: "x") }
    }

    @Test("The placement puts every corner where the box says")
    func placement() throws {
        let w = try bed(brick)
        try w.perform(.turn(.x, degrees: 33)); try w.perform(.turn(.z, degrees: 71)); try w.perform(.scale(x: 1.5, y: nil, z: 0.7))
        try w.perform(.mirror(.y)); try w.perform(.move(x: 40, y: 50, z: 2))
        let m = w.scene.models[0], b = m.placement.bounds(of: m.mesh)
        #expect(close(b.min, m.bounds.min) && close(b.max, m.bounds.max) && close(m.position, [40, 50, 2]))
    }

    @Test("Turning keeps its place and its height above the bed")
    func turn() throws {
        let w = try bed(brick)
        try w.perform(.turn(.x, degrees: 90))
        #expect(close(w.scene.models[0].size, [10, 30, 20]) && close(w.scene.models[0].position, [110, 110, 0]) && close(w.scene.models[0].rotation, [90, 0, 0]))
        try w.perform(.move(x: nil, y: nil, z: 5)); try w.perform(.turn(.y, degrees: 45))
        #expect(abs(w.scene.models[0].position.z - 5) < 1e-9)
    }

    @Test("Four quarter turns end up exactly where they began", arguments: Axis.allCases)
    func fullTurn(_ a: Axis) throws {
        let w = try bed(brick), before = w.scene.models[0]
        for _ in 0..<4 { try w.perform(.turn(a, degrees: 90)) }
        #expect(close(w.scene.models[0].size, before.size, 1e-9) && close(w.scene.models[0].middle, before.middle, 1e-9))
    }

    @Test("Scale is compared with the file, so doing it twice changes nothing")
    func scale() throws {
        let w = try bed(brick)
        for _ in 0..<2 { try w.perform(.scale(x: 2, y: 2, z: 2)) }
        #expect(close(w.scene.models[0].size, [20, 40, 60]) && close(w.scene.models[0].scale, [2, 2, 2]))
        try w.perform(.turn(.z, degrees: 90)); try w.perform(.resetScale)
        #expect(close(w.scene.models[0].size, [20, 10, 30]))
    }

    @Test("Resize, with and without keeping proportions")
    func resize() throws {
        let w = try bed(brick)
        try w.perform(.resize(x: nil, y: nil, z: 60, proportional: true))
        #expect(close(w.scene.models[0].size, [20, 40, 60]))
        try w.perform(.turn(.z, degrees: 30)); try w.perform(.resize(x: 50, y: nil, z: nil, proportional: false))
        #expect(abs(w.scene.models[0].size.x - 50) < 1e-6 && abs(w.scene.models[0].size.z - 60) < 1e-6)
        #expect(throws: Refusal.self) { try w.perform(.resize(x: 10, y: 10, z: 10, proportional: true)) }
        #expect(throws: Refusal.self) { try w.perform(.resize(x: nil, y: nil, z: nil, proportional: true)) }
    }

    @Test("Reset rotation keeps the size and the mirroring")
    func resetRotation() throws {
        let w = try bed(brick)
        try w.perform(.scale(x: 2, y: 1, z: 1)); try w.perform(.mirror(.x))
        let before = w.scene.models[0]
        try w.perform(.turn(.y, degrees: 40)); try w.perform(.turn(.x, degrees: 100)); try w.perform(.resetRotation)
        #expect(close(w.scene.models[0].size, before.size) && close(w.scene.models[0].rotation, .zero) && w.scene.models[0].isMirrored)
        #expect(simd_almost_equal_elements(w.scene.models[0].shape, before.shape, 1e-9))
    }

    @Test("Lay flat puts the chosen side on the bed", arguments: [SIMD3<Double>(1, 0, 0), [0, -1, 0], [0, 0, 1], [0, 0, -1], [1, 1, 1]], [false, true])
    func layFlat(_ side: SIMD3<Double>, _ mirrored: Bool) throws {
        let w = try bed(brick)
        try w.perform(.turn(.z, degrees: 12)); try w.perform(.turn(.x, degrees: 25))
        if mirrored { try w.perform(.mirror(.x)) }
        let flat = try #require(w.scene.models[0].flatSide(facing: side))
        try w.perform(.move(x: nil, y: nil, z: 7)); try w.perform(.layFlat(facing: flat))
        let m = w.scene.models[0]
        // a brick on one of its sides is straight up and down again
        #expect([10, 20, 30].contains { abs(m.size.z - $0) < 1e-3 } && abs(m.bounds.min.z) < 1e-9, "\(m.size)")
        #expect((0..<12).contains { m.normal(ofTriangle: $0).z < -0.99999 })
    }

    @Test("Everything that can fit, fits", arguments: [(2, 100, 100), (4, 100, 100), (9, 70, 70), (2, 210, 100), (3, 60, 215), (16, 50, 50)])
    func full(_ count: Int, _ w: Float, _ d: Float) throws {
        let b = try bed()
        try b.add(Array(repeating: ("box", Mesh.box(w, d, 5)), count: count))
        try b.perform(.arrange)
        #expect(b.problems.isEmpty)
        let all = b.scene.bounds(of: b.scene.models.map(\.id)); #expect(abs(all.center.x - 110) < 1 && abs(all.center.y - 110) < 1)
    }

    @Test("New models and copies get their own spot")
    func arrange() throws {
        let w = try bed(brick, .box(50, 40, 5), .box(30, 30, 30))
        try w.perform(.duplicate(count: 5), on: [1])
        #expect(w.scene.models.count == 8 && w.problems == [] && w.scene.selection.count == 5)
        try w.perform(.move(x: 110, y: 110, z: 0), on: w.scene.models.map(\.id))
        for m in w.scene.models { try w.perform(.move(x: 100, y: 100, z: 0), on: [m.id]) }
        #expect(w.problems.contains { $0.kind == .overlap })
        try w.perform(.arrange)
        #expect(w.problems == [])
        for a in w.scene.models { for b in w.scene.models where a.id < b.id {
            let away = max(max(a.bounds.min.x - b.bounds.max.x, b.bounds.min.x - a.bounds.max.x), max(a.bounds.min.y - b.bounds.max.y, b.bounds.min.y - a.bounds.max.y))
            #expect(away >= w.gap - 1e-6)
        } }
    }

    @Test("What doesn't fit goes next to the bed and says so")
    func tooMany() throws {
        let w = try bed(.box(150, 150, 5), .box(150, 150, 5), .box(300, 10, 200))
        #expect(w.problems.filter { $0.kind == .outside }.count == 2 && w.problems.filter { $0.kind == .tooTall }.count == 1)
        #expect(w.problems.contains { $0.text.contains("bigger than the bed") })
        #expect(!w.problems.contains { $0.kind == .overlap })
    }

    @Test("Floating, sunk and tiny models are noticed; a close diagonal isn't an overlap")
    func problems() throws {
        let w = try bed(brick)
        try w.perform(.move(x: nil, y: nil, z: 1)); #expect(w.problems.map(\.kind) == [.floating])
        try w.perform(.move(x: nil, y: nil, z: -1)); #expect(w.problems.map(\.kind) == [.belowBed])
        #expect(try bed(.box(0.03, 0.03, 0.03)).problems.map(\.kind) == [.tiny])
        let d = try bed(.box(10, 60, 5), .box(10, 60, 5))
        try d.perform(.turn(.z, degrees: 45), on: [1, 2])
        try d.perform(.move(x: 100, y: 100, z: 0), on: [1]); try d.perform(.move(x: 112, y: 112, z: 0), on: [2])
        #expect(d.problems.isEmpty)                   // their boxes overlap, they don't
        try d.perform(.move(x: 106, y: 106, z: 0), on: [2])
        #expect(d.problems.map(\.kind) == [.overlap])
    }

    @Test("Every kind of change can be undone and redone", arguments: Action.Kind.allCases)
    func undo(_ kind: Action.Kind) throws {
        let w = try bed(brick, .box(8, 8, 8))
        try w.perform(.turn(.x, degrees: 20), on: [1]); try w.perform(.scale(x: 2, y: 1, z: 1), on: [1]); try w.perform(.move(x: 50, y: 60, z: 3), on: [1])
        let before = w.scene
        let a = example(kind)
        #expect(a.kind == kind)
        try w.perform(a, on: [1])
        let after = w.scene
        #expect(after.models != before.models && w.undoTitle == kind.title)
        #expect(w.undo() == kind.title && w.scene == before)
        #expect(w.redo() == kind.title && w.scene == after)
    }

    @Test("Dragging is one step, however many moves it takes")
    func drag() throws {
        let w = try bed(brick), before = w.scene
        w.beginDrag("Rotate")
        for d in 1...300 { w.drag(.turn(.z, degrees: Double(d) / 10), on: [1]) }
        w.endDrag()
        #expect(abs(w.scene.models[0].rotation.z - 30) < 1e-9)
        w.undo(); #expect(w.scene == before)
        w.beginDrag("Move"); w.drag(.moveBy(x: 5, y: 0, z: 0), on: [1]); w.cancelDrag()
        #expect(w.scene == before && w.redoTitle == "Rotate")
        w.beginDrag("Move"); w.endDrag(); #expect(w.redoTitle == "Rotate")          // a click that didn't move anything
    }

    @Test("⌥-dragging copies the model and moves the copy, as one step")
    func copyDrag() throws {
        let w = try bed(brick), before = w.scene
        let new = w.beginCopyDrag([1])
        for d in 1...40 { w.drag(.moveBy(x: Double(d), y: 0, z: 0), on: new) }
        w.endDrag()
        #expect(new.count == 1 && w.scene.models.count == 2 && w.scene.selection == Set(new))
        let original = w.scene[1]!, copy = w.scene[new[0]]!
        #expect(original == before[1]! && abs(copy.position.x - original.position.x - 40) < 1e-9)
        #expect(w.undoTitle == "Copy" && w.undo() == "Copy" && w.scene.models == before.models)
        _ = w.beginCopyDrag([1]); w.cancelDrag(); #expect(w.scene.models == before.models)
    }

    @Test("Says what's wrong, and changes nothing")
    func refuses() throws {
        #expect(throws: Refusal("The bed is empty. Add a model first.")) { try bed().perform(.center) }
        let w = try bed(brick, brick), before = w.scene
        w.select([])
        #expect(throws: Refusal.self) { try w.perform(.center) }                     // which one?
        for (a, ids) in [(.center, [9]), (.scale(x: 0, y: 1, z: 1), [1]), (.scale(x: .nan, y: 1, z: 1), [1]), (.scale(x: 1000, y: nil, z: nil), [1]), (.move(x: .infinity, y: 0, z: 0), [1]),
                         (.duplicate(count: 0), [1]), (.duplicate(count: 9999), [1]), (.layFlat(facing: .zero), [1]), (.turn(.x, degrees: .nan), [1])] as [(Action, [Int])] {
            #expect(throws: Refusal.self, "\(a)") { try w.perform(a, on: ids) }
        }
        #expect(w.scene.models == before.models && w.undoTitle == "Add 2 Models")
    }
}

func example(_ kind: Action.Kind) -> Action {
    switch kind {
    case .move: .move(x: 30, y: nil, z: 0)
    case .moveBy: .moveBy(x: 1, y: 2, z: 3)
    case .turn: .turn(.y, degrees: 15)
    case .layFlat: .layFlat(facing: [1, 0, 0])
    case .scale: .scale(x: nil, y: 1.2, z: nil)
    case .resize: .resize(x: 33, y: nil, z: nil, proportional: true)
    case .mirror: .mirror(.x)
    case .resetRotation: .resetRotation
    case .resetScale: .resetScale
    case .center: .center
    case .dropToBed: .dropToBed
    case .arrange: .arrange
    case .duplicate: .duplicate(count: 2)
    case .remove: .remove
    }
}
