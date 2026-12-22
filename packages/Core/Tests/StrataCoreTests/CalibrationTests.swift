import EngineKit
import Foundation
@testable import StrataCore
import Testing

private let program = ProcessInfo.processInfo.environment["STRATA_ENGINE"].map { URL(filePath: $0) }
    ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../engine/build/strata-engine").standardizedFileURL
private let hasEngine = ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil

@MainActor private func empty(_ folder: URL? = nil) throws -> Workspace { Workspace(library: try Library.load(own: folder ?? temporary("Library"))) }
@MainActor private func slice(_ w: Workspace) async throws -> (Sliced, [Substring]) {
    let s = try await Slicing(w, engine: ProcessEngine(executable: program)).start().value
    return (s, try String(contentsOf: s.result.gcode.url, encoding: .utf8).split(separator: "\n"))
}

@MainActor @Suite("Calibration", .serialized)
struct CalibrationTests {
    @Test("A test takes the bed's place in one step, and is gone with it")
    func start() throws {
        let w = try empty(); try w.add([("cube", .box(20, 20, 10))]); try w.addPause(z: 5, kind: .pause)
        let c = try w.start(.temperature)
        #expect(c.values == [220, 215, 210, 205, 200, 195, 190] && w.scene.models.count == 1 && w.scene.pauses.isEmpty && w.scene.test == c)
        #expect(w.undoTitle == "Start Temperature Test" && abs(w.scene.models[0].size.z - 71) < 0.01 && w.problems.isEmpty && !w.profileIsChanged)
        #expect(try w.job().temps.map(\.temp) == c.values && w.job().problems.isEmpty)
        try w.perform(.resize(x: nil, y: nil, z: 50, proportional: false), on: nil)
        #expect(throws: Refusal.self) { try w.job() }
        w.undo(); w.undo()
        #expect(w.scene.test == nil && w.scene.models[0].name == "cube" && w.scene.pauses.count == 1)
        #expect(try w.job().temps.isEmpty)
        try w.start(.retraction); try w.perform(.remove, on: w.scene.models.map(\.id)); #expect(w.scene.test == nil)
    }

    @Test("Says no to values that can't be printed, read or survived")
    func wrong() throws {
        let w = try empty()
        for (k, s) in [(Calibration.Kind.temperature, (300.0, 250.0, 5.0)), (.temperature, (160, 140, 5)), (.temperature, (220, 215, 5)), (.temperature, (260, 180, 2)), (.temperature, (220, 190, 0)),
                       (.flow, (40, 60, 5)), (.flow, (95, 105, 2.5)), (.retraction, (8, 1, 1)), (.retraction, (0, 2, 0.5)), (.retraction, (10, 20, 2)), (.retraction, (0.5, 2, 0.25)), (.pressure, (0, 1, 0.1)), (.pressure, (0.01, 0.02, 0.001)), (.pressure, (0.01, 0.06, 0.0125)), (.pressure, (0.5, 2.5, 0.5)), (.pressure, (1, 0.1, 0.1))] {
            #expect(throws: Refusal.self, "\(k) \(s)") { try w.start(k, .init(from: s.0, to: s.1, step: s.2)) }
        }
        #expect(w.scene.models.isEmpty && w.undoTitle == nil)
        try w.change(["vase": .toggle(true)]); #expect(throws: Refusal.self) { try w.start(.flow) }
    }

    @Test("Every built-in printer and filament gets a test that fits")
    func everyone() throws {
        let w = try empty()
        for p in w.library.printers { for m in w.library.materials {
            try w.use(printer: p.name); guard (try? w.use(material: m.name)) != nil else { continue }
            for k in Calibration.Kind.allCases { try w.start(k); #expect(try w.job().problems.isEmpty && w.problems.isEmpty, "\(p.name) \(m.name) \(k)") }
        } }
    }

    @Test("The temperature changes where the numbers do", .enabled(if: hasEngine))
    func temperature() async throws {
        let w = try empty(), c = try w.start(.temperature), (s, lines) = try await slice(w)
        var temp = 0.0, z = 0.0, seen: [Double: Set<Double>] = [:]
        for l in lines {
            if l.hasPrefix("M104 S") || l.hasPrefix("M109 S"), let v = Double(l.dropFirst(6).prefix { $0.isNumber || $0 == "." }) { temp = v }
            if l.hasPrefix(";Z:"), let v = Double(l.dropFirst(3)) { z = v }
            if l.hasPrefix("G1 X"), l.contains(" E"), z > 0 { seen[z, default: []].insert(temp) }
        }
        #expect(seen.count > 300)
        for (z, t) in seen { #expect(t == [c.values[min(6, max(0, Int(((z - 1) / 10 - 1e-6).rounded(.down))))]], "\(z): \(t)") }
        #expect(s.warnings.isEmpty, "\(s.warnings)"); #expect(lines.last { $0.hasPrefix("M104") }?.hasPrefix("M104 S0") == true)
        // a normal print afterwards has none of it
        w.undo(); try w.add([("cube", .box(20, 20, 10))]); let after = try await slice(w).1
        #expect(!after.contains { $0.hasPrefix("M104 S2") && !$0.hasPrefix("M104 S205") && !$0.hasPrefix("M104 S210") })
    }

    @Test("Retraction grows with the height, up to the number on each part", .enabled(if: hasEngine))
    func retraction() async throws {
        let w = try empty(), c = try w.start(.retraction), (s, lines) = try await slice(w)
        #expect(c.values == [1, 2, 3, 4, 5, 6, 7, 8])
        var z = 0.0, most: [Int: Double] = [:], pulls = 0
        for l in lines {
            if l.hasPrefix(";Z:"), let v = Double(l.dropFirst(3)) { z = v }
            if l.hasPrefix("G1 E-"), z > 1.5, let v = Double(l.dropFirst(5).prefix { $0.isNumber || $0 == "." }) { let n = min(7, Int(((z - 1.4) / 5 - 1e-6).rounded(.down))); most[n] = max(most[n] ?? 0, v); pulls += 1 }
        }
        #expect(pulls > 200 && most.count == 8, "\(pulls) \(most)")
        for (n, v) in most { #expect(v <= c.values[n] + 0.21 && v > c.values[n] - 0.21, "part \(n): \(v)") }
        #expect(s.warnings.isEmpty, "\(s.warnings)")
    }

    @Test("Pressure advance changes where the numbers do, in the printer's own words", .enabled(if: hasEngine), arguments: ["Ender-3 V2", "Creality K1", "Flashforge Creator 5 Pro", "MINI+"])
    func pressure(printer: String) async throws {
        let w = try empty(); try w.use(printer: try #require(w.library.printers.first { $0.name.hasSuffix(printer) }).name)
        let c = try w.start(.pressure), (s, lines) = try await slice(w), klipper = printer.contains("K1") || printer.contains("Creator"), command = klipper ? "SET_PRESSURE_ADVANCE ADVANCE=" : "M900 K"
        #expect(c.values.count == 10 && c.values[0] == (w.printer.retraction > 2.5 ? 0.1 : 0.01), "\(c.values)")
        var now = -1.0, z = 0.0, seen: [Double: Set<Double>] = [:], outer = false, fast = 0.0
        for l in lines {
            if l.hasPrefix(command) { now = try #require(Double(l.dropFirst(command.count))) }
            #expect(!l.hasPrefix(klipper ? "M900" : "SET_PRESSURE"))
            if l.hasPrefix(";Z:"), let v = Double(l.dropFirst(3)) { z = v }
            if l.hasPrefix(";TYPE:") { outer = l == ";TYPE:Outer wall" }
            if outer, z > 5, l.hasPrefix("G1 "), let f = l.split(separator: " ").first(where: { $0.first == "F" }).flatMap({ Double($0.dropFirst()) }) { fast = max(fast, f) }
            if l.hasPrefix("G1 X"), l.contains(" E"), z > 0 { seen[z, default: []].insert(now) }
        }
        #expect(seen.count > 200)
        for (z, a) in seen { #expect(a == [c.values[min(9, max(0, Int((z / 5 - 1e-6).rounded(.down))))]], "\(z): \(a)") }
        // too high a value would stay in the printer
        #expect(now == c.values[0]); #expect(fast >= 60 * 60, "\(fast)"); #expect(s.warnings.isEmpty, "\(s.warnings)")
        try w.save(c.values[3], from: c, as: "Fast PLA"); #expect(w.setup.material.pressureAdvance == c.values[3])
        w.scene.models.isEmpty ? () : try w.perform(.remove, on: w.scene.models.map(\.id)); try w.add([("cube", .box(20, 20, 5))])
        let sent = try await slice(w).1.filter { $0.hasPrefix(command) }
        #expect(!sent.isEmpty && sent.allSatisfy { Double($0.dropFirst(command.count)) == c.values[3] }, "\(sent)")
        // nothing when the filament has none
        try w.use(material: "PLA"); #expect(try await !slice(w).1.contains { $0.hasPrefix(command) })
    }

    @Test("Each head gets its own filament's pressure advance", .enabled(if: hasEngine))
    func pressureHeads() async throws {
        let w = try empty(); try w.use(printer: "Flashforge Creator 5 Pro")
        var m = try w.library.material("PLA"); m.name = "A"; m.pressureAdvance = 0.03; try w.library.save(m); m.name = "B"; m.pressureAdvance = 0.05; try w.library.save(m)
        try w.use(material: "A"); try w.add([("a", .box(15, 15, 2)), ("b", .box(15, 15, 2))])
        try w.load("B", head: 1); try w.print(with: 1, [w.scene.models[1].id])
        let lines = try await slice(w).1
        var tool = "T0", now: [String: String] = [:], used: [String: Set<String>] = [:], z = 0.0
        for l in lines {
            if l.wholeMatch(of: /T\d( .*)?/) != nil { tool = String(l.prefix(2)) }
            if l.hasPrefix("SET_PRESSURE_ADVANCE ADVANCE=") { now[tool] = String(l.dropFirst(29)) }
            if l.hasPrefix(";Z:") { z = Double(l.dropFirst(3)) ?? z }
            if z > 0, l.hasPrefix("G1 X"), l.contains(" E") { used[tool, default: []].insert(now[tool] ?? "none") }
        }
        #expect(used == ["T0": ["0.03"], "T1": ["0.05"]], "\(used)")
    }

    @Test("Printers saved before pressure advance get their command, and a printer without one says so")
    func pressureCommand() throws {
        let f = try temporary("Library"), w = try empty(f)
        var p = try w.library.printer("Creality K1"); p.advanceGcode = nil; p.maxBedTemp -= 1; try w.savePrinter(p); p.name = "My K1"; try w.savePrinter(p)
        p.startGcode = ["G28"]; p.name = "Mine"; try w.savePrinter(p)
        let l = try empty(f).library
        #expect(try ["Creality K1", "My K1"].allSatisfy { try l.printer($0).advanceGcode == "SET_PRESSURE_ADVANCE ADVANCE={advance}" } && l.printer("Mine").advanceGcode == "M900 K{advance}")
        for bad in ["M900", "M900 K{temp} {advance}", "M900 K{advance}\nM500", "M900 [x]{advance}", "M104 S900 K{advance}"] { p.advanceGcode = bad; #expect(throws: Refusal.self, "\(bad)") { try w.savePrinter(p) } }
        p.advanceGcode = ""; try w.savePrinter(p); try w.use(printer: "Mine")
        #expect(throws: Refusal.self) { try w.start(.pressure) }
        try w.change(["pressureAdvance": .number(0.05)]); try w.add([("a", .box(5, 5, 5))]); #expect(try w.job().problems.isEmpty)
    }

    @Test("A test stays readable when the print has fuzzy skin or brim ears, and ears on a round part are pointed out", .enabled(if: hasEngine))
    func finish() async throws {
        let w = try empty(); try w.change(["fuzzySkin": .choice("outside"), "adhesion": .choice("brim"), "brimEars": .toggle(true), "oneWallTop": .toggle(true)])
        try w.start(.temperature); let job = try w.job()
        #expect(job.objects[0].settings.choice("fuzzySkin") == "none" && !job.objects[0].settings.isOn("brimEars"))
        func said() async throws -> Bool { let s = try await slice(w).0; return await w.preFlight(sliced: s, current: true).items.contains { $0.text.contains("There's no brim") } }
        #expect(try await !said())
        try w.perform(.remove, on: w.scene.models.map(\.id)); try w.add([("cube", .box(20, 20, 5))]); #expect(try await !said())
        var v: [Float] = [15, 15, 0, 15, 15, 5], t: [UInt32] = []
        for i in 0..<96 { let a = Float(i) / 48 * .pi; for z in [0, 5] as [Float] { v += [15 + 15 * cos(a), 15 + 15 * sin(a), z] } }
        for i in 0..<96 { let a = UInt32(2 + 2 * i), b = UInt32(2 + 2 * ((i + 1) % 96)); t += [0, b, a, 1, a + 1, b + 1, a, b, b + 1, a, b + 1, a + 1] }
        try w.perform(.remove, on: w.scene.models.map(\.id)); try w.add([("round", Mesh(vertices: v, indices: t))]); #expect(try await said())
    }

    @Test("Each part of the top speed tower melts the number on it", .enabled(if: hasEngine))
    func topSpeed() async throws {
        let w = try empty(), c = try w.start(.speed), (s, lines) = try await slice(w)
        #expect(c.values == [6, 8, 10, 12, 14, 16, 18, 20, 22, 24], "\(c.values)")
        var x = 0.0, y = 0.0, z = 0.0, f = 0.0, kind = "", rates: [Int: [Double]] = [:]
        for l in lines {
            if l.hasPrefix(";TYPE:") { kind = String(l.dropFirst(6)) }
            if l.hasPrefix(";Z:"), let v = Double(l.dropFirst(3)) { z = v }
            guard l.hasPrefix("G1 ") else { continue }
            var nx = x, ny = y, e = 0.0
            for word in l.split(separator: ";")[0].split(separator: " ").dropFirst() { let v = Double(word.dropFirst()) ?? 0; switch word.first { case "X": nx = v; case "Y": ny = v; case "E": e = v; case "F": f = v / 60; default: break } }
            let d = hypot(nx - x, ny - y); x = nx; y = ny
            // the long sides
            if e > 0, d > 30, kind == "Outer wall", z > 0.5 { rates[Int(((z - 0.01) / 5).rounded(.down)), default: []].append(e * .pi * 1.75 * 1.75 / 4 / d * f) }
        }
        #expect(rates.count == 10)
        for (i, r) in rates { for v in r { #expect(abs(v - c.values[min(i, 9)]) < c.values[min(i, 9)] * 0.03, "part \(i): \(v)") } }
        #expect(s.warnings.isEmpty, "\(s.warnings)")
        #expect(throws: Refusal.self) { try w.start(.speed, .init(from: 10, to: 200, step: 10)) }
        #expect(try w.save(18, from: c, as: "Fast").contains("18 mm³/s")); #expect(try w.library.material("Fast").maxFlow == 18 && w.setup.material.name == "Fast")
    }

    @Test("Each tile gets its own flow", .enabled(if: hasEngine))
    func flow() async throws {
        let w = try empty(); try w.change(["flow": .number(0.98)])
        let c = try w.start(.flow, .init(from: 90, to: 110, step: 10)); #expect(c.values == [90, 100, 110])
        let job = try w.job()
        #expect(zip(job.objects, c.values).allSatisfy { abs($0.settings.number("printFlow") * 0.98 - $1 / 100) < 1e-9 })
        #expect(w.scene.models[0].bounds.max.x < w.scene.models[1].bounds.min.x && w.scene.models[2].bounds.max.y < w.scene.models[0].bounds.min.y)        // in reading order
        // the plastic along each millimeter of top line
        let (s, lines) = try await slice(w)
        var x = 0.0, y = 0.0, top = false, sums = Array(repeating: (e: 0.0, mm: 0.0), count: 3)
        func n(_ l: Substring, _ k: Character) -> Double? { l.split(separator: " ").first { $0.first == k }.flatMap { Double($0.dropFirst()) } }
        for l in lines {
            if l.hasPrefix(";TYPE:") { top = l == ";TYPE:Top surface" }
            guard l.hasPrefix("G1 ") else { continue }
            let nx = n(l, "X") ?? x, ny = n(l, "Y") ?? y, d = hypot(nx - x, ny - y)
            if top, d > 5, let e = n(l, "E"), e > 0, let i = w.scene.models.firstIndex(where: { $0.bounds.min.x <= nx && nx <= $0.bounds.max.x && $0.bounds.min.y <= ny && ny <= $0.bounds.max.y }) { sums[i].e += e; sums[i].mm += d }
            x = nx; y = ny
        }
        let r = sums.map { $0.e / $0.mm }
        #expect(abs(r[0] / r[1] - 0.9) < 0.01 && abs(r[2] / r[1] - 1.1) < 0.01, "\(r)")
        #expect(s.warnings.isEmpty, "\(s.warnings)")
    }

    @Test("Every stroke of the numbers is thick enough to print", .enabled(if: hasEngine), arguments: [0.25, 0.4, 0.6, 0.8])
    func numbers(nozzle: Double) async throws {
        let w = try empty(); var p = w.printer; p.name = "Nozzle"; p.nozzle = nozzle
        try w.change(["layerHeight": .number(0.1), "firstLayerHeight": .number(0.1)]); try w.savePrinter(p); try w.use(printer: "Nozzle")
        try w.change(["layerHeight": .number(nozzle / 2), "firstLayerHeight": .number(nozzle / 2)])
        try w.start(.temperature, .init(from: 211, to: 191, step: 10))
        let (s, _) = try await slice(w), m = w.scene.models[0], front = m.bounds.min.y + 1
        // 191, the top one, between its flat strokes: three digits with 1, 2 and 1 upright strokes there
        let layer = try #require(s.layers.first { $0.z > m.bounds.max.z - 10 + 4.6 + 1.4 })
        let xs = s.result.path.withPoints { p in p[layer.firstPoint..<layer.firstPoint + layer.pointCount].filter { $0.extrudes && Double($0.y) < front - 0.1 }.map { Double($0.x) } }.sorted()
        let gaps = zip(xs, xs.dropFirst()).count { $1 - $0 > 1 + nozzle / 2 }
        #expect(gaps + 1 == 4, "\(xs)")
    }

    @Test("On a printer with several heads, the test is for the first one", .enabled(if: hasEngine))
    func heads() async throws {
        let w = try empty(); try w.use(printer: "Flashforge Creator 5 Pro"); let c = try w.start(.temperature)
        let (_, lines) = try await slice(w), steps = lines.filter { $0.hasPrefix("M104 S") }
        for v in c.values { #expect(steps.contains { $0.hasPrefix("M104 S\(Int(v))") }, "\(v)") }
        for k in [Calibration.Kind.flow, .retraction] { try w.start(k); #expect(try await slice(w).0.warnings.isEmpty, "\(k)") }
    }

    @Test("Results go in the filament, or a new one, and stay there")
    func save() throws {
        let f = try temporary("Library"), w = try empty(f)
        try w.change(["temp": .number(207)])
        let t = try w.start(.temperature), said = try w.save(200, from: t)
        #expect(w.setup.material.temp == 200 && w.setup.material.firstLayerTemp == 205 && w.library.origin(material: "PLA") == .changed && said.contains("PLA 0.2 Strong has its own"), "\(said)")
        try w.save(97, from: try w.start(.flow), as: "My PLA")
        #expect(w.setup.material.name == "My PLA" && w.setup.material.flow == 0.97 && w.setup.material.temp == 200)
        let r = try w.start(.retraction); try w.save(4, from: r)
        #expect(r.material == "My PLA" && w.setup.material.retraction == 4 && w.current(.retraction) == 4)
        #expect(throws: Refusal.self) { try w.save(12, from: r) }
        #expect(throws: Refusal.self) { try w.save(4, from: r, as: "petg") }
        let again = try empty(f)
        #expect(try again.library.material("My PLA").retraction == 4 && again.library.material("PLA").temp == 200)
        try w.saveProfile(as: "Mine"); #expect(throws: Refusal.self) { try w.deleteMaterial("My PLA") }
        try w.deleteProfile("Mine"); try w.deleteMaterial("My PLA"); #expect(w.setup.material.type == "PLA")
        try w.deleteMaterial("PLA"); #expect(try w.library.material("PLA").temp == 205 && w.library.origin(material: "PLA") == .builtIn)
        #expect(throws: (any Error).self) { try w.deleteMaterial("PLA") }
    }

    @Test("The filament's own retraction is used", .enabled(if: hasEngine))
    func ownRetraction() async throws {
        let w = try empty(); try w.add([("a", .box(10, 10, 4)), ("b", .box(10, 10, 4))])
        try w.change(["retraction": .number(3.3)]); #expect(try await slice(w).1.contains { $0.hasPrefix("G1 E-3.3 ") })
        try w.change(["retraction": .number(0)]); #expect(try await slice(w).1.contains { $0.hasPrefix("G1 E-5 ") })
    }

    @Test("A model's own settings and forced supports make a slice out of date")
    func outOfDate() async throws {
        let w = try empty(); try w.add([("a", .box(10, 10, 4))])
        let s = Slicing(w, engine: ProcessEngine(executable: program)); guard hasEngine else { return }
        _ = try await s.start().value; #expect(s.isCurrent)
        try w.setModelSettings(["walls": .number(6)], on: [1]); #expect(!s.isCurrent)
    }

    @Test("The bed and the last tests are there after a restart")
    func kept() throws {
        let f = try temporary("home"), k = Kept(folder: f), w = try empty(), c = try w.start(.retraction)
        k.remember(c); k.keep(w.scene); k.flush()
        let k2 = Kept(folder: f), w2 = try empty(); w2.restore(k2)
        #expect(w2.scene.test == c && k2.test(.retraction) == c && k2.test(.flow) == nil)
        #expect(try w2.job().retractionRamp == w.job().retractionRamp)
    }

    @Test("An AI starts a test and saves what the user picked")
    func ai() async throws {
        let w = try empty(), window = Window(), r = runner(w, window: window)
        await #expect(throws: Refusal.self) { try await r.run("calibrate", ["action": "save", "kind": "flow", "value": 98]) }
        let t = try await r.run("calibrate", ["action": "start", "kind": "temperature", "from": 215, "to": 195]).text
        #expect(t.contains("215, 210, 205, 200, 195 °C") && t.contains("No problems"), "\(t)")
        await #expect(throws: Refusal.self) { try await r.run("calibrate", ["action": "save", "kind": "temperature", "value": 200]) }        // the user said no
        #expect(window.questions.count == 1 && w.setup.material.temp == 205)
        #expect(try await r.run("calibrate", ["action": "save", "kind": "temperature", "value": 200, "name": "Blue PLA"]).text.contains("Blue PLA now has 200 °C"))
        #expect(try await r.run("calibrate", ["action": "list"]).text.contains("Blue PLA now: temperature 200 °C, flow 100 %, pressure advance the printer's own, retraction 5 mm"))
    }
}
