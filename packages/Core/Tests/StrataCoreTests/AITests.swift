import EngineKit
import FakeEngine
import Foundation
@testable import StrataCore
import simd
import Testing

extension [ToolContent] { var text: String { compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n") } }

/// Stands in for the app's window.
@MainActor final class Window: AppSide {
    var looks: [LookRequest] = [], questions: [String] = [], agrees = false
    func snapshot(_ r: LookRequest) -> Snapshot { looks.append(r); return Snapshot(png: Data([1, 2, 3]), turn: r.turn ?? -32, tilt: r.tilt ?? 32) }
    func screenPicture(_ s: Sliced) -> Data? { Data([0xFF, 0xD8, 1, 2, 3]) }
    func ask(_ question: String, yes: String) async -> Bool { questions.append(question); return agrees }
    let prices = Prices()
    var viewing: ReadGCode?
    func show(gcode: URL) async throws -> (file: ReadGCode, report: GCodeCheck.Report) { let g = try ReadGCode.open(gcode); viewing = g; return (g, try GCodeCheck.scan(gcode, try Library.builtIn().printers[0])) }
    func closeGCode() { viewing = nil }
    static let shared = Window()
}
@MainActor func runner(_ w: Workspace, engine: any SlicingEngine = FakeEngine(), window: Window = .shared, patience: Duration = .seconds(90)) -> ToolRunner {
    // never the real settings folder
    ToolRunner(w, Slicing(w, engine: engine), app: window, patience: patience, kept: Kept(folder: FileManager.default.temporaryDirectory.appending(path: "strata-kept-\(UUID().uuidString.prefix(8))")))
}
func temporary(_ name: String) throws -> URL {
    let f = FileManager.default.temporaryDirectory.appending(path: "strata-test-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    return f.appending(path: name)
}

@MainActor @Suite("AI tools")
struct ToolTests {
    /// What an AI sends for each action. A new action doesn't compile without one, so the AI can't fall behind the buttons.
    static func call(_ k: Action.Kind) -> [String: JSON] {
        switch k {
        case .move: ["x_mm": 30, "z_mm": 0]
        case .moveBy: ["x_mm": 1, "y_mm": 2, "z_mm": 3]
        case .turn: ["axis": "y", "degrees": 15]
        case .layFlat: ["side": "right"]
        case .scale: ["percent": 120, "axis": "y"]
        case .resize: ["x_mm": 33]
        case .mirror: ["axis": "x"]
        case .duplicate: ["count": 2]
        case .resetRotation, .resetScale, .center, .dropToBed, .arrange, .remove: [:]
        }
    }

    @Test("Does exactly the same as the buttons", arguments: Action.Kind.allCases)
    func same(_ k: Action.Kind) async throws {
        let a = try bed(brick, .box(8, 8, 8)), b = try bed(brick, .box(8, 8, 8))
        if k != .layFlat { for w in [a, b] { try w.perform(.turn(.x, degrees: 20), on: [1]); try w.perform(.scale(x: 2, y: 1, z: 1), on: [1]); try w.perform(.move(x: 50, y: 60, z: 3), on: [1]) } }
        try a.perform(example(k), on: [1])
        let text = try await runner(b).run("edit_models", Self.call(k).merging(["action": .string(k.rawValue), "models": [1]]) { $1 }).text
        #expect(a.scene.models.count == b.scene.models.count && text.count > 10)
        for (m, n) in zip(a.scene.models, b.scene.models) { #expect(close(m.bounds.min, n.bounds.min) && close(m.bounds.max, n.bounds.max) && simd_almost_equal_elements(m.shape, n.shape, 1e-6)) }
        #expect(b.undoTitle == k.title)
    }

    @Test("Every tool has a simple schema")
    func schemas() throws {
        #expect(ToolSpec.all.map(\.name) == ["get_workspace", "look", "add_models", "edit_models", "manage_plates", "analyze_models", "open_gcode", "suggest_setups", "compare_setups", "apply_setup", "check_print", "layer_changes", "set_head_filament", "calibrate", "recent_files", "find_settings", "change_settings", "manage_profiles", "manage_printers", "slice", "cancel_slice", "save_gcode", "save_3mf", "undo"])
        for t in ToolSpec.all {
            guard case .object(let s) = t.schema, case .object(let p)? = s["properties"] else { Issue.record("no object"); return }
            #expect(s["type"] == "object" && p.count == t.inputs.count)
            // some AI apps refuse anything fancier
            for case .object(let i) in p.values { #expect(Set(i.keys).isSubset(of: ["type", "description", "enum", "items"] + (i["type"] == "object" ? ["properties", "required", "additionalProperties"] : []))) }
            #expect(t.summary.count < 2000)              // some AI apps cut off what's longer
        }
    }

    @Test("Opens a file, says where it is, and undoes it")
    func story() async throws {
        let f = try temporary("bracket.stl"); try STLTests.binary(brick).write(to: f)
        let w = try bed(), r = runner(w)
        let t = try await r.run("add_models", ["files": [.string(f.path)]]).text
        #expect(t.contains("1 \"bracket\": 10 × 20 × 30 mm (x × y × z), middle at x 110 y 110, on the bed, selected") && t.contains("No problems."))
        let u = try await r.run("edit_models", ["action": "turn", "axis": "x", "degrees": "90", "models": 1]).text            // loosely typed, still clear
        #expect(u.contains("10 × 30 × 20 mm") && u.contains("turned x 90° y 0° z 0°"))
        let look = try await r.run("look", ["view": "top"])
        #expect(look.first == .png(Data([1, 2, 3])) && look.text.contains("To the right in the picture is plus x"))
        #expect(try await r.run("undo", [:]).text.contains("Took back: Rotate."))
        #expect(try await r.run("undo", ["steps": 9]).text.contains("The bed is empty."))
        #expect(try await r.run("undo", ["redo": true, "steps": 2]).text.contains("Did again: Add bracket, Rotate."))
        #expect(try await r.run("edit_models", ["action": "move", "x_mm": 218]).text.contains("- bracket is partly outside the bed."))
    }

    @Test("Wrong input gets an answer that helps, and changes nothing", arguments: [
        ("edit_models", ["action": "spin"], "one of: move"), ("edit_models", [:], "needs action"), ("edit_models", ["action": "turn", "degrees": 5], "needs axis"),
        ("edit_models", ["action": "turn", "axis": "x"], "needs degrees"), ("edit_models", ["action": "center", "percent": 5], "doesn't use percent"), ("edit_models", ["action": "move"], "needs x_mm"),
        ("edit_models", ["action": "scale", "percent": 0], "between"), ("edit_models", ["action": "scale", "percent": "big"], "has to be a number"), ("edit_models", ["action": "center", "models": [7]], "no model 7"),
        ("edit_models", ["action": "remove", "models": []], "models is empty"), ("edit_models", ["action": "center", "colour": "red"], "no input \"colour\""), ("edit_models", ["action": "duplicate", "count": 1.5], "whole number"),
        ("add_models", ["files": ["bracket.stl"]], "full path"), ("add_models", ["files": ["/etc/passwd"]], "isn't a model Strata can open"), ("add_models", ["files": ["/nowhere/a.stl"]], "no file"), ("add_models", ["files": []], "between 1 and 50"),
        ("undo", ["steps": 0], "between"), ("look", ["models": [9]], "no model 9"), ("look", ["tilt_degrees": 100], "between"), ("look", ["zoom": 0], "between"), ("fly", [:], "no tool fly"),
    ] as [(String, [String: JSON], String)])
    func wrong(_ tool: String, _ a: [String: JSON], _ says: String) async throws {
        let w = try bed(brick), before = w.scene
        do { _ = try await runner(w).run(tool, a); Issue.record("should have refused") } catch let e as Refusal { #expect(e.errorDescription!.contains(says), "\(e.errorDescription!)") }
        #expect(w.scene == before)
    }

    @Test("Says which side it looks from", arguments: [(0.0, 0.0, "from the front, level with the bed. To the right in the picture is plus x,"), (-32, 32, "from the front left, 32° from above"), (90, 10, "from the right, 10° from above. To the right in the picture is plus y,"),
                                                          (180, 0, "from the back, level with the bed. To the right in the picture is minus x,"), (0, 90, "straight from above, with the front at the bottom"), (270, -40, "from the left, 40° from below. To the right in the picture is minus y")])
    func directions(_ turn: Double, _ tilt: Double, _ says: String) { #expect(ToolRunner.direction(turn, tilt).hasPrefix(says), "\(ToolRunner.direction(turn, tilt))") }
}

@MainActor @Suite("AI control")
struct ControlTests {
    struct Setup { var workspace: Workspace, control: AIControl, path: String }
    func setup(on: Bool = true, rest: Duration = .seconds(30)) throws -> Setup {
        let w = try bed(brick), c = AIControl(runner(w), isOn: on, rest: rest), p = try temporary("ai.sock").path
        try c.start(p)
        return Setup(workspace: w, control: c, path: p)
    }
    func until(_ what: String, _ test: () -> Bool) async throws { for _ in 0..<300 { if test() { return }; try await Task.sleep(for: .milliseconds(10)) }; Issue.record("never happened: \(what)") }

    @Test("An AI can work through the connection, and its name shows while it does")
    func works() async throws {
        let s = try setup(), ai = try #require(try LinkClient(path: s.path, hello: "Claude Code"))
        #expect(try await ai.call("get_workspace", [:]).parts[0].text!.contains("Model 1"))
        #expect(s.control.worker == nil && s.control.connected == ["Claude Code"])              // looking isn't changing
        let r = try await ai.call("edit_models", ["action": "turn", "axis": "x", "degrees": 90])
        #expect(!r.failed && s.control.worker == "Claude Code" && s.control.doing == "Rotating" && s.workspace.undoTitle == "Rotate")
        #expect(try await ai.call("look", [:]).parts[0].png == Data([1, 2, 3]))
        #expect(try await ai.call("edit_models", ["action": "oops"]).failed)
        s.control.shutDown()
        #expect(!FileManager.default.fileExists(atPath: s.path))
    }

    @Test("Off means off, and the AI is told who can turn it on")
    func off() async throws {
        let s = try setup(on: false), ai = try #require(try LinkClient(path: s.path, hello: "x")), before = s.workspace.scene
        for t in ToolSpec.all { let r = try await ai.call(t.name, ["action": "remove"]); #expect(r.failed && r.parts[0].text!.contains("Only the user can turn it on")) }
        #expect(s.workspace.scene == before && s.control.connected == [])
    }

    @Test("After Stop nothing works until it's allowed again")
    func stop() async throws {
        let s = try setup(), ai = try #require(try LinkClient(path: s.path, hello: "x"))
        _ = try await ai.call("edit_models", ["action": "center"])
        s.control.stop()
        #expect(s.control.worker == nil)
        let r = try await ai.call("get_workspace", [:]); #expect(r.failed && r.parts[0].text!.contains("pressed Stop"))
        s.control.allowAgain()
        #expect(try await !ai.call("get_workspace", [:]).failed)
    }

    @Test("The frame goes away after a rest, or when the AI leaves")
    func frame() async throws {
        let s = try setup(rest: .milliseconds(50))
        var ai = try LinkClient(path: s.path, hello: "x")
        _ = try await ai!.call("edit_models", ["action": "mirror", "axis": "x"]); #expect(s.control.worker == "x")
        try await until("rested") { s.control.worker == nil }
        let t = try setup(); ai = try LinkClient(path: t.path, hello: "x")
        _ = try await ai!.call("edit_models", ["action": "mirror", "axis": "x"]); #expect(t.control.worker == "x")
        ai = nil
        try await until("left") { t.control.worker == nil && t.control.connected.isEmpty }
    }

    @Test("Two AIs at once take turns, and every answer goes to the right one")
    func two() async throws {
        let s = try setup(), a = try #require(try LinkClient(path: s.path, hello: "A")), b = try #require(try LinkClient(path: s.path, hello: "B"))
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 1...40 {
                g.addTask { let r = try await a.call("edit_models", ["action": "move_by", "x_mm": 1]); #expect(!r.failed) }
                g.addTask { let r = try await b.call("look", ["zoom": .number(Double(i) / 100)]); #expect(r.failed == (i < 10)) }
            }
            try await g.waitForAll()
        }
        #expect(close(s.workspace.scene.models[0].position, [150, 110, 0]))
    }

    @Test("Nonsense on the line, huge names and a crashed app do no harm")
    func rude() async throws {
        let s = try setup()
        for bad in ["hello\n", "{}\n{\"id\":1}\n", "[1,2]\n", "{\"id\":1,\"tool\":5}\n", "\n\n", String(repeating: "x", count: 300_000)] {
            let c = try #require(try LinkChannel.connect(s.path))
            _ = bad.withCString { p in Mirror(reflecting: c).children.first { $0.label == "file" }.map { write($0.value as! Int32, p, strlen(p)) } }
            c.close()
        }
        let ai = try #require(try LinkClient(path: s.path, hello: "a\nb" + String(repeating: "y", count: 99)))
        _ = try await ai.call("edit_models", ["action": "center"])
        #expect(s.control.worker!.count == 40 && s.control.worker!.hasPrefix("a b"))
        #expect(throws: Refusal.self) { try LinkServer(path: s.path) { _ in } }              // a second app doesn't take over
        s.control.shutDown()
        try await until("closed") { !ai.isOpen }
        await #expect(throws: LinkClient.Closed.self) { try await ai.call("get_workspace", [:]) }
        // a socket file that a crash left behind
        var a = try Link.address(s.path); let f = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(f, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; close(f)
        #expect(try LinkClient(path: s.path, hello: "x") == nil)
        let again = try LinkServer(path: s.path) { _ in }
        #expect((try FileManager.default.attributesOfItem(atPath: s.path)[.posixPermissions] as! Int) == 0o600)
        again.stop()
    }
}
