import CoreGraphics
import EngineKit
import FakeEngine
import Foundation
import ImageIO
@testable import StrataCore
import Testing

@MainActor private func table(_ folder: URL? = nil) throws -> Workspace {
    let w = Workspace(library: try Library.load(own: folder ?? temporary("Library")))
    try w.add([("cube.stl", .box(20, 20, 10))])
    return w
}

@MainActor @Suite("Settings")
struct SettingsTests {
    @Test("Names don't clash, and every number a material or printer has can be read and changed")
    func names() throws {
        let ids = Workspace.settings.map(\.id)
        #expect(Set(ids).count == ids.count)
        var l = try Library.builtIn()
        for s in Material.settings { #expect(l.materials[0][s.id] != nil, "\(s.id)"); for m in l.materials { #expect(s.problem(with: .number(m[s.id]!)) == nil, "\(m.name) \(s.id)") } }
        for s in Printer.settings { #expect(s.problem(with: .number(l.printers[0][s.id]!)) == nil, "\(s.id)") }
        var m = l.materials[0]; m["fanOffLayers"] = 3; m["temp"] = 222
        #expect(m.fanOffLayers == 3 && m.temp == 222 && m["nope"] == nil)
        #expect(throws: Library.Problem.self) { try l.save(l.profiles[0]) }            // the built-in library can't be changed
    }

    @Test("Changes are one undo step, or nothing")
    func change() throws {
        let w = try table()
        #expect(!w.profileIsChanged && w.value("infill") == .number(15) && w.value("temp") == .number(205))
        try w.change(["infill": .number(40), "temp": .number(215)])
        #expect(w.value("infill") == .number(40) && w.setup.material.temp == 215 && w.changedSettings.map(\.id) == ["infill", "temp"] && w.undoTitle == "Change 2 Settings")
        #expect(throws: Refusal.self) { try w.change(["walls": .number(5), "infill": .number(400)]) }
        #expect(throws: Refusal.self) { try w.change(["temp": .number(280)]) }                  // more than the printer allows
        #expect(throws: Refusal.self) { try w.change(["layerHeight": .number(0.36)]) }          // too thick for the nozzle
        #expect(throws: Refusal.self) { try w.change(["nope": .number(1)]) }
        #expect(w.value("walls") == .number(3))
        w.undo(); #expect(!w.profileIsChanged && w.scene.models.count == 1)
        w.redo(); #expect(w.value("infill") == .number(40))
        try w.reset(["infill"]); #expect(w.changedSettings.map(\.id) == ["temp"])
        let steps = w.undoTitle
        try w.change(["infill": .number(15)]); #expect(w.undoTitle == steps)                    // the same as before isn't a step
    }

    @Test("Another material brings its own temperatures")
    func material() throws {
        let w = try table()
        try w.use(profile: "pla 0.2 strong"); #expect(w.setup.material.temp == 210)
        try w.use(material: "petg"); #expect(w.setup.material.temp == 235 && w.profileIsChanged && w.value("infill") == .number(40))
        try w.change(["temp": .number(230)], material: "TPU"); #expect(w.setup.material.temp == 230 && w.setup.material.bedTemp == 50)
        w.undo(); #expect(w.setup.material.name == "PETG")
        try w.use(material: "PLA"); #expect(w.setup.material.temp == 210 && !w.profileIsChanged)
    }

    @Test("Every printer that comes with Strata passes the checks a saved printer gets, with every material")
    func builtInPrinters() throws {
        let l = try Library.builtIn()
        #expect(l.printers.contains { $0.name == "Flashforge Creator 5 Pro" && $0.width == 256 && $0.height == 256 })
        let w = try table()
        for p in l.printers {
            for m in l.materials where max(m.temp, m.firstLayerTemp) <= p.maxNozzleTemp && max(m.bedTemp, m.firstLayerBedTemp) <= p.maxBedTemp {
                let job = SliceJob(objects: [PrintObject(name: "Test", mesh: .box(1, 1, 1), placement: Placement(x: p.width / 2, y: p.depth / 2, z: 0))], printer: p, material: m, settings: w.setup.settings)
                #expect(job.problems.isEmpty, "\(p.name) with \(m.name): \(job.problems)")
            }
            for code in [p.startGcode, p.endGcode, p.pauseGcode, p.layerGcode, p.filamentGcode] { #expect(GCodeCheck.tooHot(code, p) == nil, "\(p.name)") }
        }
    }

    @Test("Saves profiles and printers, and finds them again")
    func save() throws {
        let folder = try temporary("Library"), w = try table(folder)
        try w.change(["infill": .number(33)])
        try w.saveProfile(as: " Mine "); #expect(w.profile.name == "Mine" && !w.profileIsChanged && w.library.origin(profile: "mine") == .own)
        try w.change(["infill": .number(44)]); try w.saveProfile(); #expect(!w.profileIsChanged)
        for bad in ["", "a/b", "..", "x:y", "a\nb", String(repeating: "x", count: 61)] { #expect(throws: Library.Problem.self) { try w.saveProfile(as: bad) } }
        // a built-in one can be changed and put back
        try w.use(profile: "PLA 0.2"); try w.change(["walls": .number(4)]); try w.saveProfile(); #expect(w.library.origin(profile: "PLA 0.2") == .changed)
        var p = w.printer; p.height = 250; try w.savePrinter(p); #expect(w.printer.height == 250)
        p.name = "Big one"; p.width = 300; try w.savePrinter(p); try w.use(printer: "big one"); #expect(w.printer.width == 300)
        p.startGcode = ["M104 S290"]; #expect(throws: Refusal.self) { try w.savePrinter(p) }     // hotter than its own limit
        p.startGcode = ["M104 S{nope}"]; #expect(throws: Refusal.self) { try w.savePrinter(p) }

        // a smaller nozzle brings the layers along, a bigger one leaves them, and losing a head moves its models to the first
        let n = try table(); var small = n.printer; small.nozzle = 0.2; try n.savePrinter(small)
        #expect(n.printer.nozzle == 0.2 && n.value("layerHeight") == .number(0.1)); #expect(try n.job().problems.isEmpty)
        small.nozzles = [0.6, 0.4]; try n.savePrinter(small); #expect(n.heads.count == 2 && n.value("layerHeight") == .number(0.1))
        try n.print(with: 1, [1]); small.nozzles = [0.6]; try n.savePrinter(small); #expect(n.scene.models[0].head == 0 && n.printer.heads == 1)

        try Data("{".utf8).write(to: folder.appending(path: "profiles/broken.json"))
        let again = try Library.load(own: folder)
        #expect(again.broken.count == 1 && again.profiles.count == 6 && again.printers.count == 8 && again.printers.first?.name == "Big one" && again.printers.contains { $0.name == "Ender-3 V2" })
        #expect(try again.profile("Mine").settings["infill"] == .number(44) && again.profile("PLA 0.2").settings["walls"] == .number(4))

        try w.deletePrinter("Big one"); #expect(w.printer.name == "Ender-3 V2" && w.printer.height == 250)
        try w.deletePrinter("Ender-3 V2"); #expect(w.printer.height == 180)
        #expect(throws: Library.Problem.self) { try w.deletePrinter("Ender-3 V2") }
        try w.deleteProfile("PLA 0.2"); #expect(w.library.origin(profile: "PLA 0.2") == .builtIn)
        try w.use(profile: "Mine"); try w.deleteProfile("Mine"); #expect(w.library.profiles.count == 5 && w.profile.name == w.library.profiles[0].name)
    }

    @Test("Starts with last time's settings, if they still make sense")
    func session() throws {
        let l = try Library.builtIn()
        var p = try l.profile("PLA 0.28 Draft"); p.settings["infill"] = .number(5)
        #expect(Workspace(library: l, setup: p).value("infill") == .number(5))
        p.settings["infill"] = .number(500); #expect(Workspace(library: l, setup: p).profile.name == "PLA 0.2")
        p.settings["infill"] = .number(5); p.printer = "Gone"; #expect(Workspace(library: l, setup: p).printer.name == "Ender-3 V2")
    }
}

@MainActor @Suite("Slicing")
struct SlicingTests {
    @Test("Knows when the slice no longer fits")
    func current() async throws {
        let w = try table(), s = Slicing(w, engine: FakeEngine())
        #expect(!s.isCurrent)
        let done = try await s.start().value
        #expect(s.isCurrent && !s.isRunning && s.progress == nil && done.layers.count == 50 && done.warnings == [] && done.fileName == "0.2mm_15pct_gyroid_cube.gcode")
        w.select([]); #expect(s.isCurrent)
        try w.rename(model: 1, to: "Lily"); s.followNames()                               // prints the same, under the new name
        #expect(s.isCurrent && s.last?.id == done.id && s.last?.fileName == "0.2mm_15pct_gyroid_Lily.gcode")
        w.undo(); s.followNames(); #expect(s.last?.fileName == done.fileName)
        try w.change(["infill": .number(20)]); #expect(!s.isCurrent)
        w.undo(); #expect(s.isCurrent)                                                    // back to what was sliced
        try w.perform(.moveBy(x: 5, y: 0, z: 0), on: [1]); #expect(!s.isCurrent)
        #expect(s.supported?.count == Setting.all.count)
    }

    @Test("Cancel stops it, and starting again takes over")
    func cancel() async throws {
        let w = try table(), s = Slicing(w, engine: FakeEngine(layerTime: .milliseconds(5)))
        let first = s.start()
        try await Task.sleep(for: .milliseconds(40)); #expect(s.isRunning && s.progress != nil)
        s.cancel()
        await #expect(throws: EngineError.canceled) { try await first.value }
        #expect(!s.isRunning && s.failure == nil && s.last == nil)
        let second = s.start(); try w.change(["layerHeight": .number(0.28)]); let third = s.start()
        await #expect(throws: EngineError.canceled) { try await second.value }
        #expect(try await third.value.layers.count < 50)
        #expect(s.isCurrent && s.failure == nil)
    }

    @Test("Says why it can't")
    func refuses() async throws {
        let w = try table(), s = Slicing(w, engine: FakeEngine())
        try w.perform(.move(x: 300, y: nil, z: nil), on: [1])
        await #expect(throws: EngineError.self) { try await s.start().value }
        #expect(s.failure?.contains("off the bed") == true)
        try w.perform(.center, on: [1]); _ = try await s.start().value; #expect(s.failure == nil)
        try w.perform(.remove, on: [1]); await #expect(throws: Refusal.self) { try await s.start().value }
    }

    @Test("Finds heat and moves the printer can't take")
    func check() throws {
        var p = try Library.builtIn().printer("Ender-3 V2")
        func report(_ code: String) throws -> GCodeCheck.Report { let f = try temporary("x.gcode"); try Data(code.utf8).write(to: f); return try GCodeCheck.scan(f, p) }
        #expect(try report("G28\nG1 X10 Y10 Z0.2 F3000 ; X900\nM104 S210\nM140 S60\nG91\nG1 Z10\nG90\nG1 X0 Y220\nM104 S0\nM140 S0") == .init())
        let off = "\nM104 S0\nM140 S0"
        for hot in ["m109 s261\r\n", "M104 T0 S300.5", "M190 R101", "M109 S 400", "N10 M109 S400", "M303 E0 S400", "START_PRINT EXTRUDER_TEMP=400 BED_TEMP=60", "START_PRINT EXTRUDER_TEMP=200 BED_TEMP=150",
                    "SET_HEATER_TEMPERATURE HEATER=extruder TARGET=400", "SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=130"] {
            #expect(try report(hot + off + "\nTURN_OFF_HEATERS").dangers.count == 1, "\(hot)")
        }
        #expect(try report("G28\nG1 X-5").warnings == ["The nozzle would go left of the bed, to x -5 mm."] && report("G28\nG0X221").warnings.count == 1)
        #expect(try report("G28\nG1 Y240").dangers == ["The nozzle would go behind the bed, to y 240 mm."])          // far enough to hit something
        #expect(try report("G28\nG1 Z175\nG91\nG1 Z10").dangers == ["The nozzle would go up to 185 mm. The printer stops at 180 mm."])
        #expect(try report("G28\nG1 Z-3").dangers.count == 1 && report("G28\nG20").dangers.count == 1)
        p.beyondBed = 3; #expect(try report("G28\nG1 X-2.4 Z0.2") == .init() && report("G28\nG1 Z-3").dangers.count == 1); p.beyondBed = 0      // room for a purge line isn't room below the bed

        // moves before homing, and heaters left on
        #expect(try report("G1 X10 Y10").dangers.count == 1 && report("G91\nG1 Z5\nG90\nG28\nG1 X10") == .init() && report("G1 E-1") == .init())
        #expect(try report("START_PRINT EXTRUDER_TEMP=200 BED_TEMP=60\nG1 X10\nEND_PRINT") == .init())
        #expect(try report("M104 S200\nM140 S60").dangers.count == 2 && report("M104 S200\nSET_GCODE_OFFSET Z=0\nEXCLUDE_OBJECT_END NAME=a").dangers.count == 1)
        #expect(try report("M104 S200 T0\nM104 S200 T3\nT3\nM104 S0").dangers == ["The nozzle would stay hot after the print. Add M104 S0 to the end G-code."])
        #expect(try report("M104 S200\nT3\nM104 S200\nM104 S0 T0\nM104 S0") == .init())
        p.homesItself = true; #expect(try report("G1 X10 Y10") == .init()); p.homesItself = false
        #expect(try report(";M104 S900\nM117 M104 S900\nM1040 S900\n") == .init())
        p.maxNozzleTemp = 400
        #expect(try report("M104 S320\nM104 S0").dangers == ["The G-code would heat the nozzle to 320 °C. The most is 300 °C."])
    }

    @Test("A printer that isn't in the list gets moves that fit its bed, and slices", arguments: [(120.0, 120.0, 120.0), (60, 60, 60), (30, 30, 30), (400, 400, 400)])
    func custom(_ w: Double, _ d: Double, _ h: Double) async throws {
        let t = try table(), base = try Library.builtIn().printer("Ender-3 V2")
        try t.savePrinter(.custom("Mine", width: w, depth: d, height: h, maxNozzleTemp: 240, maxBedTemp: 80, from: base))
        try t.use(printer: "Mine"); try t.perform(.center, on: [1])
        #expect(t.printer.untested && t.printer.maxBedTemp == 80)
        let done = try await Slicing(t, engine: FakeEngine()).start().value
        #expect(done.warnings == [])
        #expect(throws: Refusal.self) { try t.change([:], material: "ABS"); _ = try t.job() }
    }

    @Test("Every printer that comes with Strata homes, turns everything off, and stays in its room")
    func builtInGcode() async throws {
        for p in try Library.builtIn().printers {
            let t = try table(); try t.use(printer: p.name); try t.perform(.center, on: [1])
            let done = try await Slicing(t, engine: FakeEngine()).start().value
            #expect(done.warnings == [], "\(p.name)")
        }
    }

    @Test("A Creator saved by an older Strata turns every head off too")
    func oldCreator() throws {
        let folder = try temporary("Library"), new = try Library.builtIn().printer("Flashforge Creator 5 Pro")
        var old = new
        old.homesItself = false; old.maxNozzleTemp = 280
        old.startGcode = old.startGcode.map { $0.hasPrefix("M104") ? "M104 S{first_layer_temp} ; start heating the nozzle" : $0 }
        old.endGcode = old.endGcode.filter { !$0.hasPrefix("M104 S0 T") } + ["M104 S0 ; nozzle off"]
        var l = try Library.load(own: folder); try l.save(old)
        let again = try Library.load(own: folder).printer(old.name)
        #expect(again.homesItself && again.untested && again.maxNozzleTemp == 280 && again.startGcode == new.startGcode && again.endGcode.filter { $0.hasPrefix("M104 S0 T") }.count == 4)
    }

    @Test("The file has the printer's picture and numbers first")
    func export() async throws {
        let w = try table(), s = Slicing(w, engine: FakeEngine()), done = try await s.start().value
        // a real picture, through the same code as in the app
        let c = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<400 where i % 3 == 0 { c.setFillColor(CGColor(srgbRed: Double(i * 37 % 255) / 255, green: Double(i * 91 % 255) / 255, blue: 0.4, alpha: 1)); c.fill(CGRect(x: i % 20 * 10, y: i / 20 * 10, width: 10, height: 10)) }
        let jpeg = try #require(ScreenPicture.jpeg(c.makeImage()!))
        let b = [UInt8](jpeg), frame = try #require((0..<b.count - 1).first { b[$0] == 0xFF && (0xC0...0xC2).contains(b[$0 + 1]) })
        #expect(b[frame + 1] == 0xC0, "not a baseline JPEG")                           // the screen's decoder knows nothing else
        #expect(b[frame + 11] == 0x22, "not 4:2:0")
        #expect(!(0..<b.count - 1).contains { b[$0] == 0xFF && (0xE1...0xEF).contains(b[$0 + 1]) })

        let file = try temporary("out.gcode")
        try await Export.save(done, picture: jpeg, to: file, replace: false)
        let text = try String(contentsOf: file, encoding: .utf8), lines = text.components(separatedBy: "\r\n")
        #expect(lines[0] == ";FLAVOR:Marlin" && lines[1].hasPrefix(";TIME:") && lines.contains(";MAXZ:10") && lines.contains(";MINX:100"))
        let begin = try #require(lines.firstIndex { $0.hasPrefix("; thumbnail begin 200x200 ") }), end = try #require(lines.firstIndex(of: "; thumbnail end"))
        let code = lines[begin + 1..<end].map { $0.dropFirst(2) }.joined()
        #expect(Data(base64Encoded: code) == jpeg && lines[begin].hasSuffix(" \(code.count)") && code.count <= 9000)
        #expect(lines[0..<begin].joined(separator: "\r\n").utf8.count < 800)
        #expect(text.hasSuffix(try String(contentsOf: done.result.gcode.url, encoding: .utf8)))

        await #expect(throws: Refusal("out.gcode already exists.")) { try await Export.save(done, picture: nil, to: file, replace: false) }
        try await Export.save(done, picture: nil, to: file, replace: true); #expect(try !String(contentsOf: file, encoding: .utf8).contains("thumbnail"))
        await #expect(throws: Refusal.self) { try await Export.save(done, picture: nil, to: file.deletingLastPathComponent().appending(path: "no/out.gcode"), replace: false) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["out.gcode"])
    }

    @Test("Adds up the cost")
    func cost() {
        let p = Prices(), c = p.cost(grams: 25, seconds: 2 * 3600)
        #expect(c.filament == 2.5 && c.electricity == 0.35 && p.text(c.total) == "2.85 RON")
    }

    @Test("File names say what's inside")
    func names() throws {
        let w = try table()
        func name() throws -> String { try w.job().suggestedFileName }
        try w.change(["infill": .number(0)]); #expect(try name() == "0.2mm_0pct_cube.gcode")
        try w.change(["vase": .toggle(true)]); #expect(try name() == "0.2mm_vase_cube.gcode")
        try w.add([("../.. Weird: name?.3mf", .box(5, 5, 5)), ("cube.stl", .box(5, 5, 5))]); #expect(try name() == "0.2mm_vase_cube+1.gcode")
        try w.perform(.remove, on: [1, 3]); #expect(try name() == "0.2mm_vase_Weird-name.gcode")
    }
}

@MainActor @Suite("Slicing by an AI")
struct AIPrintTests {
    @Test("From a model to a file")
    func story() async throws {
        let w = try table(), r = runner(w), out = try temporary("part.gcode")
        #expect(try await r.run("find_settings", ["words": "infill"]).text.contains("infill = 15 %"))
        #expect(try await r.run("find_settings", [:]).text.contains("material = PLA"))
        #expect(try await !r.run("find_settings", ["words": "acceleration"]).text.contains("limited"))
        _ = try await r.run("change_settings", ["changes": ["acceleration=3000"]])
        #expect(try await r.run("find_settings", ["words": "acceleration"]).text.contains("acceleration = 3000 mm/s² (the profile says 800) (limited to 800 by the printer)"))
        #expect(try await r.run("get_workspace", [:]).text.contains("acceleration 3000 (was 800) (limited to 800 by the printer)"))
        _ = try await r.run("change_settings", ["reset": ["acceleration"]])
        #expect(try await r.run("find_settings", ["words": "nozzle temperature"]).text.contains("temp = 205"))
        let t = try await r.run("change_settings", ["changes": ["infill=20 %", "Layer height = 0.16", "supports=on", "material=petg"]]).text
        #expect(t.contains("infill 20 (was 15)") && w.value("layerHeight") == .number(0.16) && w.setup.material.name == "PETG" && w.undoTitle == "Change 3 Settings", "\(t)")
        _ = try await r.run("change_settings", ["changes": ["walls": 4, "supports": false], "reset": ["layerHeight"]])
        #expect(w.value("walls") == .number(4) && w.value("layerHeight") == .number(0.2) && w.value("supports") == .toggle(false))
        #expect(try await r.run("slice", [:]).text.contains("Sliced, up to date"))
        #expect(try await r.run("look", ["layer": 3, "color_by": "speed"]).text.contains("Up to layer 3 of 50"))
        #expect(try await r.run("save_gcode", ["file": .string(out.path)]).text.contains("Saved") && FileManager.default.fileExists(atPath: out.path))
        _ = try await r.run("change_settings", ["changes": ["infill=25"]])
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", ["file": .string(out.path + "2")]) }        // out of date
        #expect(try await r.run("get_workspace", [:]).text.contains("out of date"))
    }

    @Test("Can't go around the rules")
    func limits() async throws {
        let w = try table(), window = Window(), r = runner(w, window: window)
        var hot = w.printer; hot.name = "Hot"; hot.maxNozzleTemp = 450; hot.maxBedTemp = 150; try w.savePrinter(hot); try w.use(printer: "Hot")
        for c in ["temp=310", "bedTemp=125", "nope=1", "infill=abc", "infill"] { await #expect(throws: Refusal.self, "\(c)") { try await r.run("change_settings", ["changes": [.string(c)]]) } }
        for c in ["maxNozzleTemp=350", "width=-5"] { await #expect(throws: Refusal.self, "\(c)") { try await r.run("manage_printers", ["action": "change", "changes": [.string(c)]]) } }
        await #expect(throws: Refusal.self) { try await r.run("manage_printers", ["action": "change", "start_gcode": ["M104 S500"]]) }
        #expect(w.printer == hot)
        try w.change(["infill": .number(50)])
        window.questions = []
        // what can't be taken back needs the user's yes, in Strata's window
        try w.saveProfile(as: "Mine"); try w.change(["infill": .number(60)])
        for (tool, a) in [("manage_profiles", ["action": "save"]), ("manage_profiles", ["action": "delete", "name": "Mine"]), ("manage_printers", ["action": "change", "changes": ["height=100"]]), ("manage_printers", ["action": "delete"])] as [(String, [String: JSON])] {
            await #expect(throws: Refusal.self) { try await r.run(tool, a) }
        }
        #expect(window.questions.count == 4 && w.library.origin(profile: "Mine") == .own && w.printer == hot)
        await #expect(throws: Refusal.self) { try await r.run("manage_profiles", ["action": "save_new", "name": "mine"]) }
        let out = try temporary("there.gcode"); try Data("mine".utf8).write(to: out)
        _ = try await r.run("slice", [:])
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", ["file": .string(out.path)]) }
        #expect(try String(contentsOf: out, encoding: .utf8) == "mine")
        window.agrees = true
        _ = try await r.run("save_gcode", ["file": .string(out.path)]); #expect(try String(contentsOf: out, encoding: .utf8) != "mine")
        _ = try await r.run("manage_profiles", ["action": "save"]); #expect(!w.profileIsChanged)
        _ = try await r.run("manage_profiles", ["action": "delete", "name": "Mine"]); #expect((try? w.library.profile("Mine")) == nil)
    }

    @Test("Answers before it's done, and can stop it")
    func slow() async throws {
        let w = try table(), r = runner(w, engine: FakeEngine(layerTime: .milliseconds(20)), patience: .milliseconds(80))
        #expect(try await r.run("slice", [:]).text.contains("Still slicing"))
        #expect(try await r.run("get_workspace", [:]).text.contains("Slicing:"))
        await #expect(throws: Refusal.self) { try await r.run("save_gcode", [:]) }
        _ = try await r.run("cancel_slice", [:]); try await r.slicing.wait(.seconds(60))         // it takes a moment, but every test shares the main thread
        #expect(!r.slicing.isRunning && r.slicing.last == nil)
        // Stop in the app cancels the tool, and that stops the engine too
        let t = Task { try await runner(w, engine: FakeEngine(layerTime: .milliseconds(20))).run("slice", [:]) }
        try await Task.sleep(for: .milliseconds(50)); t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
    }

    @Test("The chamber is warmed only where there's a heater, and never past it")
    func chamber() throws {
        let l = try Library.builtIn(), ender = try l.printer("Ender-3 V2"), flashforge = try l.printer("Flashforge Creator 5 Pro")
        #expect(GCodeCheck.tooHot(["M191 S60"], ender) != nil && GCodeCheck.tooHot(["M141 S0"], ender) == nil)
        #expect(GCodeCheck.tooHot(["M141 S60", "M191 S60"], flashforge) == nil && GCodeCheck.tooHot(["M191 S66"], flashforge) != nil)
        #expect(try l.material("ABS").chamberTemp == 60 && l.material("PLA").chamberTemp == nil)
        var m = try l.material("PLA"); m["chamberTemp"] = 45
        #expect(m.chamberTemp == 45); m["chamberTemp"] = 0; #expect(m.chamberTemp == nil)
    }
}
