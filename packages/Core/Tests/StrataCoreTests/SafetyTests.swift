import EngineKit
import Foundation
@testable import StrataCore
import Testing

/// The real engine's G-code, read again here without `GCodeCheck`, so a mistake there can't hide one.
@MainActor @Suite("Printer safety", .enabled(if: ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil))
struct SafetyTests {
    private static let engine = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../engine/build/strata-engine").standardizedFileURL

    private struct Heat { var highest: [Int: Double] = [:], last: [Int: Double] = [:], bed = 0.0, chamber = 0.0, lowest = 0.0, top = 0.0, longestPull = 0.0 }
    private func heat(_ s: Sliced) throws -> Heat {
        var h = Heat(), head = 0
        for line in try String(contentsOf: s.result.gcode.url, encoding: .utf8).split(separator: "\n") {
            let words = line.prefix { $0 != ";" }.split(separator: " ")
            guard let c = words.first else { continue }
            func value(_ l: Character) -> Double? { words.dropFirst().first { $0.first == l }.flatMap { Double($0.dropFirst()) } }
            if c.first == "T", let t = Int(c.dropFirst()) { head = t }
            if c == "M104" || c == "M109", let v = value("S") { let t = value("T").map { Int($0) } ?? head; h.highest[t] = max(h.highest[t] ?? 0, v); h.last[t] = v }
            if c == "M140" || c == "M190", let v = value("S") { h.bed = v }
            if c == "M141" || c == "M191", let v = value("S") { h.chamber = v }
            if c == "G1" || c == "G0", let z = value("Z") { h.lowest = min(h.lowest, z); h.top = max(h.top, z) }
            if c == "G1", let e = value("E") { h.longestPull = min(h.longestPull, e) }
        }
        return h
    }
    private func bed(_ printer: String, _ size: Double, _ height: Double) throws -> Workspace {
        let w = Workspace(library: try Library.load(own: temporary("Library")))
        try w.use(printer: printer)
        try w.add([("a", .box(Float(size), Float(size), Float(height)))])
        return w
    }

    @Test("Only the heads that print get hot, and all of them are off at the end", arguments: [[3], [1], [0, 2], [0, 1, 2, 3]])
    func heads(_ used: [Int]) async throws {
        let w = try bed("Flashforge Creator 5 Pro", 20, 4)
        let filaments = ["PLA", "PETG", "PLA", "PA-CF"]
        for i in 1..<4 { try w.load(filaments[i], head: i) }
        var ids = [w.scene.models[0].id]
        for _ in used.dropFirst() { ids += try w.add([("b", .box(20, 20, 4))]) }
        for (id, head) in zip(ids, used) { try w.print(with: head, [id]) }
        try w.perform(.arrange, on: ids)
        let h = try heat(try await Slicing(w, engine: ProcessEngine(executable: Self.engine)).start().value)
        #expect(Set(h.highest.filter { $0.value > 0 }.keys) == Set(used), "\(h.highest)")
        #expect((0..<4).allSatisfy { h.last[$0] == 0 } && h.bed == 0 && h.chamber == 0, "\(h.last)")
        #expect(h.longestPull >= -3.01, "pulls back \(h.longestPull) mm")
    }

    @Test("As high as the printer goes, and no hotter than it allows", arguments: try! Library.builtIn().printers.map(\.name))
    func tallest(_ name: String) async throws {
        let height = try Library.builtIn().printer(name).height, w = try bed(name, 30, height)
        try w.change(["layerHeight": .number(0.28)])
        let s = try await Slicing(w, engine: ProcessEngine(executable: Self.engine)).start().value, h = try heat(s), p = s.setup.printer
        #expect(h.highest.values.allSatisfy { $0 <= p.maxNozzleTemp } && h.lowest >= 0 && h.top <= p.height + 0.001 && h.bed == 0 || p.name == "Creality K1", "\(h)")
        #expect(s.warnings == [], "\(s.warnings)")
    }

    @Test("The limit Strata shows is the one the engine keeps to", arguments: ["Ender-3 V2", "Ender-3 V3 SE"])
    func limited(_ name: String) async throws {
        let w = try bed(name, 30, 5), all = Setting.all.filter { $0.group == .acceleration }.map(\.id), p = w.printer
        try w.change(Dictionary(uniqueKeysWithValues: all.map { ($0, .number(30000)) }))
        let most = try #require(p.limit(on: "acceleration", .number(30000)))
        #expect(all.allSatisfy { p.limit(on: $0, .number(30000)) == most && p.limit(on: $0, .number(most)) == nil } && p.limit(on: "travelSpeed", .number(1000)) == nil)
        let s = try await Slicing(w, engine: ProcessEngine(executable: Self.engine)).start().value
        let own = Set(p.startGcode + p.endGcode), asked = try String(contentsOf: s.result.gcode.url, encoding: .utf8).split(separator: "\n").filter { $0.hasPrefix("M204") && !own.contains(String($0)) }
            .flatMap { $0.split(separator: ";")[0].split(separator: " ").dropFirst().compactMap { Double($0.dropFirst()) } }
        #expect(asked.max() == most, "\(Set(asked))")
    }

    @Test("A small printer of your own")
    func small() async throws {
        let w = try bed("Ender-3 V2", 20, 10)
        try w.savePrinter(.custom("Tiny", width: 120, depth: 120, height: 120, maxNozzleTemp: 240, maxBedTemp: 80, from: w.printer))
        try w.use(printer: "Tiny"); try w.perform(.center, on: [1])
        #expect(try await Slicing(w, engine: ProcessEngine(executable: Self.engine)).start().value.warnings == [])
    }

    @Test("A model on its tip says which one it is and what to do, and that works")
    func onItsTip() async throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../tests/setups/cone.stl").standardizedFileURL
        func slice(_ w: Workspace) async throws -> Sliced { try await Slicing(w, engine: ProcessEngine(executable: Self.engine)).start().value }
        let w = try bed("Ender-3 V2", 20, 10), id = try w.add([("cone", try STL.read(file))])[0]
        do { _ = try await slice(w); Issue.record("it sliced") }
        catch EngineError.refused(let why) { #expect(why.hasPrefix("cone touches the bed") && why.contains("Suggest") && !why.contains("Errors") && !why.contains("\n"), "\(why)") }
        let cut = try await w.cut(id, Cut(axis: .z, at: 2, connector: Cut.Connector.none, keep: .above)).ids
        try w.perform(.dropToBed, on: cut); _ = try await slice(w)
        w.undo(); while w.scene[id]?.name != "cone" || w.scene.bounds(of: [id]).size.z < 49.9 { w.undo() }
        try w.apply(try #require(await w.suggest(goal: .balanced).first)); _ = try await slice(w)
    }
}
