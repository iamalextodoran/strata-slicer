@testable import EngineKit
import Foundation
import simd
import Testing

/// What every engine must do. Nothing here may depend on how one engine works.
@Suite("Engine contract", .serialized)
struct ContractTests {
    @Test("Says what it can do, in our names", arguments: TestEngine.all)
    func capabilities(_ which: TestEngine) async throws {
        let c = try await which.make().capabilities()
        #expect(!c.name.isEmpty && !c.version.isEmpty)
        #expect(c.settings.subtracting(Setting.all.map(\.id)) == [])
        #expect(c.settings.isSuperset(of: ["layerHeight", "firstLayerHeight", "walls", "topLayers", "bottomLayers", "infill", "infillPattern"]))
    }

    @Test("Slices a cube into complete layers", arguments: TestEngine.all)
    func cubeLayers(_ which: TestEngine) async throws {
        var progress: [SliceProgress] = []
        let r = try await which.make().result(of: job()) { progress.append($0) }
        #expect(r.layers.count == 50)
        #expect(abs(r.layers.last!.z - 10) < 0.001)
        #expect(zip(r.layers, r.layers.dropFirst()).allSatisfy { $0.z < $1.z && $1.firstPoint == $0.firstPoint + $0.pointCount })
        #expect(r.layers.first!.firstPoint == 0 && r.layers.last!.firstPoint + r.layers.last!.pointCount == r.path.count, "layers must cover the whole path")
        #expect(r.layers.allSatisfy { $0.time > 0 && abs($0.height - 0.2) < 0.001 })
        #expect(r.printTime > 10 && r.filamentLength > 50)
        #expect(!progress.isEmpty && zip(progress, progress.dropFirst()).allSatisfy { $0.fraction <= $1.fraction })
        #expect(progress.allSatisfy { (0...1).contains($0.fraction) })
    }

    @Test("Prints things where they were put", arguments: TestEngine.all)
    func placement(_ which: TestEngine) async throws {
        let engine = which.make()
        let a = try await engine.result(of: job([cube(x: 20, y: 150)])).printed
        expect(a.min, near: [20, 150, 0.2], by: 0.3, "front-left"); expect(a.max, near: [30, 160, 10], by: 0.3, "back-right")

        // turned 90° around z, then twice as tall
        let turned = PrintObject(name: "Bar", mesh: .box(40, 10, 5), placement: Placement(rows: [0, -1, 0, 60, 1, 0, 0, 70, 0, 0, 2, 0]))
        let b = try await engine.result(of: job([turned])).printed
        expect(b.min, near: [50, 70, 0.2], by: 0.3, "turned, front-left"); expect(b.max, near: [60, 110, 10], by: 0.3, "turned, back-right")

        let c = try await engine.result(of: job([cube(x: 20, y: 20), cube(x: 180, y: 180)])).printed
        expect(c.min, near: [20, 20, 0.2], by: 0.3, "two, front-left"); expect(c.max, near: [190, 190, 10], by: 0.3, "two, back-right")
    }

    @Test("Uses the printer's G-code and the material's temperatures", arguments: TestEngine.all)
    func printerCode(_ which: TestEngine) async throws {
        let r = try await which.make().result(of: job()), lines = try r.text.split(separator: "\n").map { $0.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }
        let start = try #require(lines.firstIndex(of: "M117 START")), end = try #require(lines.firstIndex(of: "M117 END"))
        let prints = lines.indices.filter { lines[$0].hasPrefix("G1") && lines[$0].contains("X") && lines[$0].contains(" E") }
        #expect(start < prints.first! && prints.last! < end)
        #expect(lines.contains("M109 S211") && lines.contains("M190 S65"))
        #expect(try r.text.contains(";LAYER:1 of 50 at 0.2"))
        #expect(try r.text.contains(";LAYER:50 of 50 at 10"))
        #expect(lines[..<prints.first!].filter { $0.hasPrefix("G28") }.count == 1)
    }

    @Test("At the end, the nozzle lifts 10 mm, but never past the top of the printer", arguments: TestEngine.all)
    func endLift(_ which: TestEngine) async throws {
        for height in [180.0, 14] {
            var j = job(); j.printer.height = height
            let lines = try await which.make().result(of: j).text.split(separator: "\n")
            let lift = try #require(lines.first { $0.hasSuffix("; LIFT") }), z = try #require(Double(lift.dropFirst(4).prefix { $0 != " " }))
            #expect(abs(z - min(height, 20)) < 0.01, "\(height): \(lift)")
        }
    }

    @Test("Nothing on the first layer goes faster than the first layer speeds", arguments: TestEngine.all)
    func firstLayerSpeed(_ which: TestEngine) async throws {
        let engine = which.make()
        for adhesion in ["none", "skirt", "brim"] {
            let r = try await engine.result(of: job(nil, ["adhesion": .choice(adhesion), "firstLayerSpeed": .number(15), "firstLayerInfillSpeed": .number(25)]))
            let speeds = r.path.withPoints { p in p[..<r.layers[0].pointCount].filter { $0.extrudes && $0.feature != Feature.other.rawValue }.map { Double($0.speed) / 10 } }
            #expect(speeds.max()! <= 25.1, "\(adhesion)")
        }
    }

    @Test("The fan runs at the material's speed from the right layer on", arguments: TestEngine.all)
    func fan(_ which: TestEngine) async throws {
        var slow = job()
        slow.material.fan = 80
        slow.material.fanOffLayers = 2
        // once with layers that are slow enough, and once where it has to slow down for cooling
        for minTime in [0.0, 15] {
            slow.material.minLayerTime = minTime
            let r = try await which.make().result(of: slow)
            for (n, layer) in r.layers.enumerated() where (3..<45).contains(n) || n < 2 {
                r.path.withPoints { p in
                    let fans = Set(p[layer.firstPoint..<layer.firstPoint + layer.pointCount].filter { $0.extrudes && [1, 2, 3].contains($0.feature) }.map(\.fan))
                    #expect(fans == [n < 2 ? 0 : 80], "layer \(n + 1), shortest time \(minTime)")
                }
            }
            if minTime > 0 { #expect(r.layers.dropFirst(3).prefix(40).allSatisfy { $0.time > 13 }) }
        }
    }

    @Test("The preview shows exactly what's in the G-code", arguments: TestEngine.all)
    func previewMatches(_ which: TestEngine) async throws {
        let r = try await which.make().result(of: job(nil, ["infill": .number(20)]))
        var x = 0.0, y = 0.0, sum = 0.0
        for line in try r.text.split(separator: "\n") where line.hasPrefix("G1 ") || line.hasPrefix("G0 ") {
            var nx = x, ny = y, e = 0.0
            for word in line.split(separator: ";")[0].split(separator: " ").dropFirst() {
                let v = Double(word.dropFirst()) ?? 0
                switch word.first { case "X": nx = v; case "Y": ny = v; case "E": e = v; default: break }
            }
            if e > 0 { sum += hypot(nx - x, ny - y) }
            x = nx; y = ny
        }
        #expect(abs(r.length() - sum) < sum * 0.001, "preview \(r.length()) mm, G-code \(sum) mm")
    }

    @Test("Same job, same G-code", arguments: TestEngine.all)
    func repeatable(_ which: TestEngine) async throws {
        let engine = which.make(), j = job()
        let a = try await engine.result(of: j), b = try await engine.result(of: j), c = try await which.make().result(of: j)
        #expect(try a.comparable == b.comparable)
        #expect(try a.comparable == c.comparable)
    }

}

/// The long ones. They don't measure time, so they can run side by side.
@Suite("Engine contract, changes")
struct ChangeTests {
    @Test("Changing a job and slicing again equals slicing from scratch", arguments: TestEngine.all)
    func quickReslice(_ which: TestEngine) async throws {
        let engine = which.make(), object = table()
        func compare(_ j: SliceJob, _ what: String) async throws {
            let quick = try await engine.result(of: j), fresh = try await which.make().result(of: j)
            #expect(try quick.comparable == fresh.comparable, "\(what)")
        }
        var moved = object
        moved.placement = Placement(x: 20, y: 30)
        var ranged = object
        if try await engine.capabilities().features.contains(.layerRanges) { ranged.layerRanges = [LayerRange(from: 2, to: 5, settings: .init(["infill": .number(80)]))] }
        _ = try await engine.result(of: job([object]))
        try await compare(job([object], ["infill": .number(40)]), "more infill")
        try await compare(job([object], ["layerHeight": .number(0.12)]), "thinner layers")
        try await compare(job([object], ["supports": .toggle(true)]), "supports")
        try await compare(job([object], ["adaptiveLayers": .toggle(true)]), "layers that follow the shape")
        try await compare(job([moved]), "moved")
        try await compare(job([moved, cube(x: 150, y: 150)]), "one more object")
        try await compare(job([cube(x: 150, y: 150)]), "first object removed")
        try await compare(job([ranged]), "a layer range")
        try await compare(job([object]), "the layer range removed")
        var own = object
        if try await engine.capabilities().features.contains(.modelSettings) { own.settings = PrintSettings(["walls": .number(5), "infill": .number(50)]) }
        try await compare(job([own]), "a model's own settings")
        try await compare(job([object]), "its own settings removed")
        var enforced = object
        if try await engine.capabilities().features.contains(.supportEnforcers) { enforced.supportEnforcers = [PlacedMesh(mesh: .box(10, 30, 12), placement: Placement(x: 110, y: 90))] }
        try await compare(job([enforced]), "an enforcer")
        try await compare(job([object]), "the enforcer removed")
        for (feature, marks) in [(EngineCapabilities.Feature.seamPainting, \PrintObject.seam), (.supportPainting, \.supportPaint)] where try await engine.capabilities().features.contains(feature) {
            var painted = object
            painted[keyPath: marks] = (0..<object.mesh.triangleCount).map { $0 % 3 == 0 ? 1 : 0 }
            try await compare(job([painted]), "\(feature)")
            try await compare(job([object]), "\(feature) removed")
        }
    }

    @Test("Every setting it supports changes the print", arguments: TestEngine.all)
    func everySetting(_ which: TestEngine) async throws {
        let supported = try await which.make().capabilities().settings
        let cases = Setting.all.filter { supported.contains($0.id) }.flatMap { s in
            Self.others(s, Self.needs[s.id]?[s.id] ?? Self.base[s.id] ?? s.standard).map { (s.id, $0) }
        }
        let lanes = 4
        try await withThrowingTaskGroup(of: Void.self) { group in
            for lane in 0..<lanes {
                group.addTask {
                    let engine = which.make(), object = workout()
                    for (id, other) in cases.enumerated().filter({ $0.offset % lanes == lane }).map(\.element) {
                        let before = Self.base.merging(Self.needs[id] ?? [:]) { $1 }
                        let a = try await engine.result(of: Self.heads(id, job([object], before))).moves
                        let b = try await engine.result(of: Self.heads(id, job([object], before.merging([id: other]) { $1 }))).moves
                        // the fake engine only lists most settings
                        #expect(which == .real ? a != b : true, "\(id) = \(other) changes nothing")
                    }
                }
            }
            try await group.waitForAll()
        }
    }
    static let base: [String: SettingValue] = ["supports": .toggle(true)]
    /// What has to be set for a setting to matter.
    static let needs: [String: [String: SettingValue]] = [
        "brimWidth": ["adhesion": .choice("brim")], "brimGap": ["adhesion": .choice("brim")], "brimEars": ["adhesion": .choice("brim")],
        "adaptiveLayers": ["supports": .toggle(false)], "adaptiveThinnest": ["supports": .toggle(false), "adaptiveLayers": .toggle(true)],
        "adaptiveThickest": ["supports": .toggle(false), "adaptiveLayers": .toggle(true)], "adaptiveDetail": ["supports": .toggle(false), "adaptiveLayers": .toggle(true)],
        "fuzzyThickness": ["fuzzySkin": .choice("outside")], "fuzzyDistance": ["fuzzySkin": .choice("outside")], "raftLayers": ["adhesion": .choice("raft")],
        "supportSpacing": ["supportType": .choice("normal")],
        "ironingFlow": ["ironing": .choice("topSurfaces")], "ironingSpacing": ["ironing": .choice("topSurfaces")], "ironingSpeed": ["ironing": .choice("topSurfaces")],
        // 0 is "the same as Printing", and a little above 0 rounds to nothing
        "innerWallAcceleration": ["innerWallAcceleration": .number(300)], "infillAcceleration": ["infillAcceleration": .number(300)],
        "topAcceleration": ["topAcceleration": .number(300)],
        // supports from the first head while the model prints with the second: two heads, so a prime tower
        "primeTower": ["supportHead": .number(1)], "primeVolume": ["supportHead": .number(1)],
    ]
    /// Settings that only matter with more than one head.
    static let twoHeads: Set<String> = ["primeTower", "primeVolume", "supportHead", "supportRoofHead"]
    /// The job on a printer with two heads, the model printing with the second, for settings that need it.
    static func heads(_ id: String, _ j: SliceJob) -> SliceJob {
        guard twoHeads.contains(id) else { return j }
        var j = j
        j.printer.heads = 2
        j.materials.append(.test)
        for i in j.objects.indices { j.objects[i].head = 1 }
        return j
    }
    /// For choices, every other one: that catches a choice the engine doesn't know.
    static func others(_ s: Setting, _ now: SettingValue) -> [SettingValue] {
        switch (s.kind, now) {
        case (.toggle, .toggle(let v)): return [.toggle(!v)]
        case (.choice(let all), .choice(let v)): return all.filter { $0 != v }.map { .choice($0) }
        case (.whole(let r), .number(let v)): return [.number(min(v + 1, r.upperBound))]
        case (.number(let r, _), .number(let v)): return [.number(v == 0 ? min(0.45, r.upperBound) : s.id.hasSuffix("Height") ? 0.16 : min(v * 1.5, r.upperBound))]
        default: return []
        }
    }

}

@Suite("Engine contract, cancel and more", .serialized)
struct ControlTests {
    @Test("Cancel stops the job, and the next one works", arguments: TestEngine.all)
    func cancel(_ which: TestEngine) async throws {
        let engine = which.make(slow: true), big = bigJob(), clock = ContinuousClock()
        var stopped: Duration?
        await #expect(throws: EngineError.canceled) {
            for try await event in engine.slice(big) {
                if case .progress(let p) = event, p.fraction > 0.05, stopped == nil {
                    let t = clock.now
                    await engine.cancel(big.id)
                    stopped = clock.now - t
                }
            }
        }
        #expect(try #require(stopped) < .milliseconds(600))
        #expect(try await engine.result(of: job()).layers.count == 50)
    }

    @Test("Cancel works at any moment, even right away", arguments: TestEngine.all)
    func cancelEarly(_ which: TestEngine) async throws {
        let engine = which.make(slow: true)
        for wait in [0, 1, 20] {
            let big = bigJob(), stream = engine.slice(big)
            try await Task.sleep(for: .milliseconds(wait))
            await engine.cancel(big.id)
            await #expect(throws: EngineError.canceled) { for try await _ in stream {} }
        }
        await engine.cancel(UUID())        // nothing to cancel
        #expect(try await engine.result(of: job()).layers.count == 50)
    }

    @Test("Canceling the task that waits for a slice stops the slice", arguments: TestEngine.all)
    func cancelTask(_ which: TestEngine) async throws {
        let engine = which.make(slow: true)
        let work = Task { try await engine.result(of: bigJob()) }
        try await Task.sleep(for: .milliseconds(300))
        work.cancel()
        await #expect(throws: EngineError.canceled) { try await work.value }
        #expect(try await engine.result(of: job()).layers.count == 50)
    }

    @Test("Refuses jobs that can't work, before starting", arguments: TestEngine.all)
    func refuses(_ which: TestEngine) async throws {
        let engine = which.make()
        var hot = job(); hot.material.temp = 290
        var typo = job(); typo.printer.startGcode.append("M104 S{tmp}")
        var floating = cube(); floating.placement = Placement(x: 10, y: 10, z: 5)
        for (j, words) in [(job([]), "nothing on the bed"), (job([cube(x: 215)]), "off the bed"), (job([cube(200, x: 10, y: 10)]), "mm high"), (job([floating]), "floats"),
                           (job(nil, ["layerHeight": .number(0.4)]), "at most 0.32"), (job(nil, ["wals": .number(3)]), "no setting called wals"),
                           (job(nil, ["walls": .number(2.5)]), "whole number"), (job(nil, ["infillPattern": .choice("stars")]), "one of"), (hot, "260"), (typo, "{tmp}")] {
            for check in [{ _ = try await engine.validate(j) }, { _ = try await engine.result(of: j) }] as [() async throws -> Void] {
                do { try await check(); Issue.record("accepted: \(words)") } catch let EngineError.invalidJob(problems) {
                    #expect(problems.joined().contains(words), "\(problems)")
                }
            }
        }
        #expect(try await engine.validate(job()) == [])
    }

    @Test("Jobs wait for each other", arguments: TestEngine.all)
    func queue(_ which: TestEngine) async throws {
        let engine = which.make()
        async let a = engine.result(of: job(nil, ["walls": .number(1)])), b = engine.result(of: job(nil, ["walls": .number(2)])), c = engine.result(of: job([cube(5)]))
        let (x, y, z) = try await (a, b, c)
        #expect(x.layers.count == 50 && y.layers.count == 50 && z.layers.count == 25)
    }

    @Test("Pauses where asked", arguments: TestEngine.all)
    func pauses(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.pauses) else { return }
        let text = try await engine.result(of: job(pauses: [Pause(z: 5.1, message: "Put the nut in"), Pause(z: 8.1, kind: .filament, message: "Now blue")])).text
        let lines = text.split(separator: "\n")
        #expect(lines.filter { $0 == "M25" }.count == 1)
        #expect(lines.filter { $0 == "M600" }.count == 1)
        // after layer 25 (up to 5.0) and before layer 27
        #expect(text.range(of: ";LAYER:25 ")!.lowerBound < text.range(of: "\nM25\n")!.lowerBound)
        #expect(text.range(of: "\nM25\n")!.lowerBound < text.range(of: ";LAYER:27 ")!.lowerBound)
        #expect(text.contains("M117 Now blue\nM600"))
        #expect(text.contains("M117 Put the nut in\nM25"))
        #expect(text.range(of: ";LAYER:40 ")!.lowerBound < text.range(of: "\nM600\n")!.lowerBound)
        #expect(text.range(of: "\nM600\n")!.lowerBound < text.range(of: ";LAYER:42 ")!.lowerBound)
    }

    @Test("Supports hold up overhangs, except where blocked", arguments: TestEngine.all)
    func supports(_ which: TestEngine) async throws {
        let engine = which.make(), features = try await engine.capabilities().features
        guard features.contains(.supports) else { return }
        for type in ["tree", "normal"] {
            let on: [String: SettingValue] = ["supports": .toggle(true), "supportType": .choice(type)]
            let without = try await engine.result(of: job([table()])), with = try await engine.result(of: job([table()], on))
            #expect(without.length(.support, .supportInterface) == 0)
            #expect(with.length(.support, .supportInterface) > 500)
            if features.contains(.supportBlockers) {
                var blocked = table()
                blocked.supportBlockers = [PlacedMesh(mesh: .box(40, 40, 14), placement: Placement(x: 85, y: 85))]
                #expect(try await engine.result(of: job([blocked], on)).length(.support, .supportInterface) == 0)
            }
            if features.contains(.supportEnforcers) {
                // supports off: only under the enforcer, which covers the far half of the overhang
                var enforced = table()
                enforced.supportEnforcers = [PlacedMesh(mesh: .box(10, 30, 12), placement: Placement(x: 110, y: 90))]
                let some = try await engine.result(of: job([enforced], ["supportType": .choice(type)])).length(.support, .supportInterface)
                #expect(some > 50 && some < with.length(.support, .supportInterface) * 0.8, "\(type): \(some) against \(with.length(.support, .supportInterface))")
            }
        }
    }

    @Test("A model's own settings change only that model", arguments: TestEngine.all)
    func modelSettings(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.modelSettings) else { return }
        var b = cube(20, x: 130)
        b.settings = PrintSettings(["infill": .number(60), "layerHeight": .number(0.1)])
        let r = try await engine.result(of: job([cube(20, x: 60), b], ["infill": .number(10)]))
        func infill(_ x: ClosedRange<Float>) -> Double {
            r.path.withPoints { p in p.indices.dropFirst().reduce(0) { x.contains(p[$1].x) && p[$1].extrudes && p[$1].feature == Feature.infill.rawValue ? $0 + Double(hypotf(p[$1].x - p[$1 - 1].x, p[$1].y - p[$1 - 1].y)) : $0 } }
        }
        #expect(infill(130...150) > infill(60...80) * 3, "\(infill(130...150)) against \(infill(60...80))")
        #expect((195...205).contains(r.layers.count), "\(r.layers.count) layers")
        // what the whole print does once can't be one model's
        b.settings = PrintSettings(["travelSpeed": .number(80)])
        #expect(job([b]).problems.contains("Travel is the same for every model."))
    }

    @Test("Layer ranges change only their layers", arguments: TestEngine.all)
    func layerRanges(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.layerRanges) else { return }
        var part = cube(20)
        part.layerRanges = [LayerRange(from: 6, to: 14, settings: .init(["infill": .number(60)]))]
        let r = try await engine.result(of: job([part], ["infill": .number(10)]))
        func infill(_ z: ClosedRange<Double>) -> Double {
            r.path.withPoints { p in p.indices.dropFirst().reduce(0) { z.contains(Double(p[$1].z)) && p[$1].extrudes && p[$1].feature == Feature.infill.rawValue ? $0 + Double(hypotf(p[$1].x - p[$1 - 1].x, p[$1].y - p[$1 - 1].y)) : $0 } }
        }
        #expect(infill(7...13) > infill(1...5) * 3)

        part.layerRanges = [LayerRange(from: 10, to: 20, settings: .init(["layerHeight": .number(0.1)]))]
        let thin = try await engine.result(of: job([part]))
        #expect((147...153).contains(thin.layers.count), "\(thin.layers.count) layers")
    }

    @Test("Prints each model with its own head", arguments: TestEngine.all)
    func heads(_ which: TestEngine) async throws {
        var j = job([cube(x: 40, y: 100), { var b = cube(x: 140, y: 100); b.head = 1; return b }()])
        j.printer.heads = 2
        j.printer.headGcode = ["M117 HEAD {previous_tool} TO {tool}"]
        j.materials.append(Material(name: "Test PETG", type: "PETG", temp: 240, firstLayerTemp: 240, bedTemp: 60, firstLayerBedTemp: 65, minLayerTime: 0, color: "#2563EB"))
        j.tower = SIMD2(90, 160)
        #expect(j.problems.isEmpty, "\(j.problems)")
        let r = try await which.make().result(of: j), text = try r.text
        #expect(text.contains("M117 HEAD 0 TO 1"), "the printer's head change G-code runs")
        #expect(text.split(separator: "\n").contains { $0.hasPrefix("T1") })
        #expect(text.split(separator: "\n").contains { $0.hasPrefix("M10") && $0.contains("S240") }, "the second head heats to its own filament's temperature")
        r.path.withPoints { p in
            let walls = p.filter { $0.extrudes && $0.feature == Feature.outerWall.rawValue }
            #expect(walls.filter { $0.x < 60 }.allSatisfy { $0.tool == 0 } && walls.filter { $0.x > 130 }.allSatisfy { $0.tool == 1 })
            #expect(walls.contains { $0.tool == 1 })
        }
        #expect(r.filamentLengths.count == 2 && r.filamentLengths.allSatisfy { $0 > 10 }, "\(r.filamentLengths)")
        #expect(abs(r.filamentLengths.reduce(0, +) - r.filamentLength) < r.filamentLength * 0.01)
    }

    @Test("Every head's own nozzle size decides its lines and the thickest layer", arguments: TestEngine.all)
    func nozzleSizes(_ which: TestEngine) async throws {
        var j = job([cube(x: 40, y: 100), { var b = cube(x: 140, y: 100); b.head = 1; return b }()])
        j.printer.nozzles = [0.4, 0.8]; j.materials.append(.test); j.tower = SIMD2(90, 160)
        #expect(j.printer.heads == 2 && j.problems.isEmpty, "\(j.problems)")
        let r = try await which.make().result(of: j)
        r.path.withPoints { p in
            func width(_ tool: Int) -> Float { let w = p.filter { $0.extrudes && $0.feature == Feature.outerWall.rawValue && Int($0.tool) == tool && $0.z > 1 }.map { Float($0.width) / 1000 }; return w.reduce(0, +) / Float(max(1, w.count)) }
            #expect((0.38...0.5).contains(width(0)) && (0.76...1).contains(width(1)), "\(width(0)) and \(width(1))")
        }
        j.printer.nozzles = [0.4, 0.2]
        #expect(j.problems.contains { $0.contains("0.16 mm with a 0.2 mm nozzle") }, "\(j.problems)")
        j.objects[1].head = 0; #expect(j.problems.isEmpty, "a nozzle that nothing prints with doesn't matter: \(j.problems)")
        let kept = try JSONDecoder().decode(Printer.self, from: JSONEncoder().encode(j.printer)); #expect(kept == j.printer && kept.nozzle(head: 1) == 0.2)
        j.printer.nozzles = [0.4, 0.4]; #expect(j.printer.moreNozzles.isEmpty)
        j.printer.moreNozzles = [9]; #expect(!j.problems.isEmpty)
    }

    @Test("Prints painted triangles with their head", arguments: TestEngine.all)
    func painting(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.painting) else { return }
        var painted = PrintObject(name: "Painted", mesh: .box(20, 20, 10), placement: Placement(x: 60, y: 60))
        painted.paint = Array(repeating: 0, count: 12)
        painted.paint![6] = 2; painted.paint![7] = 2          // the right side
        var j = job([painted])
        j.printer.heads = 2
        j.materials.append(.test)
        #expect(j.headsUsed == [0, 1])
        let r = try await engine.result(of: j)
        r.path.withPoints { p in
            let walls = p.filter { $0.extrudes && $0.feature == Feature.outerWall.rawValue && $0.z > 1 }
            #expect(walls.contains { $0.tool == 1 && $0.x > 79 }, "the painted side")
            #expect(walls.filter { $0.x < 61 }.allSatisfy { $0.tool == 0 }, "the left side isn't painted")
        }
        #expect(r.filamentLengths.count == 2 && r.filamentLengths[1] > 5, "\(r.filamentLengths)")
    }

    /// Triangles of a mesh that face this way, below this height.
    private func facing(_ m: Mesh, _ way: SIMD3<Float>, below: Float = .infinity, above: Float = -1) -> [Int] {
        (0..<m.triangleCount).filter { t in
            let p = (0..<3).map { k in let i = Int(m.indices[t * 3 + k]) * 3; return SIMD3(m.vertices[i], m.vertices[i + 1], m.vertices[i + 2]) }
            let n = simd_normalize(simd_cross(p[1] - p[0], p[2] - p[0])), z = (p[0].z + p[1].z + p[2].z) / 3
            return simd_dot(n, way) > 0.99 && z < below && z > above
        }
    }

    @Test("The seam goes where it's painted, and stays away from where it isn't wanted", arguments: TestEngine.all)
    func seam(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.seamPainting) else { return }
        /// Where the outer wall of each layer starts.
        func starts(_ r: SliceResult) -> [SIMD2<Float>] {
            r.path.withPoints { p in p.indices.dropFirst().filter { p[$0].extrudes && p[$0].feature == Feature.outerWall.rawValue && !p[$0 - 1].extrudes && p[$0].z > 1 }.map { SIMD2(p[$0 - 1].x, p[$0 - 1].y) } }
        }
        for way in [SIMD3<Float>(1, 0, 0), [-1, 0, 0], [0, 1, 0]] {
            var o = PrintObject(name: "Box", mesh: .box(20, 20, 10), placement: Placement(x: 60, y: 60))
            o.seam = Array(repeating: 0, count: 12)
            for t in facing(o.mesh, way) { o.seam![t] = 1 }
            let there = starts(try await engine.result(of: job([o])))
            #expect(there.count > 30 && there.allSatisfy { ($0.x - 70) * way.x + ($0.y - 70) * way.y > 9 }, "\(way): \(there.prefix(4))")
            o.seam = o.seam!.map { $0 == 1 ? 2 : 0 }
            let away = starts(try await engine.result(of: job([o])))
            #expect(away.count > 30 && away.allSatisfy { ($0.x - 70) * way.x + ($0.y - 70) * way.y < 9.9 }, "not \(way): \(away.prefix(4))")
        }
        var bad = PrintObject(name: "Box", mesh: .box(20, 20, 10), placement: Placement(x: 60, y: 60)); bad.seam = [1]
        #expect(job([bad]).problems.contains { $0.contains("doesn't match") })
    }

    @Test("Painted supports: only there with supports off, and never where they're blocked", arguments: TestEngine.all)
    func paintedSupports(_ which: TestEngine) async throws {
        let engine = which.make()
        guard try await engine.capabilities().features.contains(.supportPainting) else { return }
        for type in ["tree", "normal"] {
            let kind: [String: SettingValue] = ["supportType": .choice(type)], on = kind.merging(["supports": .toggle(true)]) { $1 }
            var t = table()
            let under = facing(t.mesh, [0, 0, -1], above: 5)
            #expect(!under.isEmpty)
            t.supportPaint = Array(repeating: 0, count: t.mesh.triangleCount)
            for i in under { t.supportPaint![i] = 1 }
            #expect(try await engine.result(of: job([t], kind)).length(.support, .supportInterface) > 100, "\(type), supports off")
            for i in under { t.supportPaint![i] = 2 }
            #expect(try await engine.result(of: job([t], on)).length(.support, .supportInterface) == 0, "\(type), blocked")
            #expect(try await engine.result(of: job([t], kind)).length(.support, .supportInterface) == 0, "\(type), blocked and off")
        }
    }

    @Test("A model can't print with a head that has no filament")
    func missingHead() {
        var j = job([{ var b = cube(); b.head = 2; return b }()])
        j.printer.heads = 4
        #expect(j.problems.contains { $0.contains("head 3") })
        j.printer.heads = 1
        j.materials += [.test, .test]
        #expect(j.problems.contains { $0.contains("one head") })
    }

    @Test("Warms the chamber for filaments that want it, only on printers with a heater, and never past it", arguments: TestEngine.all)
    func chamber(_ which: TestEngine) async throws {
        var j = job()
        j.printer.startGcode += ["M141 S{chamber_temp}", "M191 S{chamber_temp}"]
        j.material.chamberTemp = 60
        func lines(_ j: SliceJob) async throws -> [String] { try await which.make().result(of: j).text.split(separator: "\n").map { String($0.split(separator: ";").first ?? "").trimmingCharacters(in: .whitespaces) } }
        var l = try await lines(j)
        #expect(l.contains("M141 S0") && !l.contains { $0.hasPrefix("M19") && $0.contains("S60") }, "no heater: no warm chamber")
        j.printer.maxChamberTemp = 50
        #expect(j.problems.contains { $0.contains("Chamber temperature can't be 60") })
        j.printer.maxChamberTemp = 65
        #expect(j.problems.isEmpty, "\(j.problems)")
        l = try await lines(j)
        #expect(l.contains("M141 S60") && l.contains("M191 S60"), "the start G-code warms it")
        if which == .real { #expect(l.last { $0.hasPrefix("M141") } == "M141 S0", "and the engine turns it off at the end") }
    }
}
