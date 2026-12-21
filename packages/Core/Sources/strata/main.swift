import Dispatch
import EngineKit
import Foundation
import StrataCore
import simd

let help = """
    Strata Slicer

      strata slice model.stl [options]    Turn a model into G-code
      strata profiles                     List the profiles
      strata settings [words]             List the print settings, or only those that match
      strata setup model.stl [goal]       Suggest how to print it: balanced, strong, looks or fast. --json for numbers,
                                          --compare to slice each one for real time and filament

    Options for slice:
      --profile NAME       A profile's name or a JSON file. Standard: PLA 0.2
      --set NAME=VALUE     Change a setting, like --set infill=20. Can be repeated
      --pause MM           Pause at this height. Can be repeated
      -o, --output FILE    Where to save. Standard: next to you, named after the model and its settings
      --json               Print the result as JSON
      --quiet              Don't show progress
    """

struct Usage: Error { var message: String; init(_ message: String) { self.message = message } }

func say(_ text: String, end: String = "\n") { FileHandle.standardError.write(Data((text + end).utf8)) }

struct Options {
    var model: String?, profile = "PLA 0.2", changes: [String: SettingValue] = [:], pauses: [Pause] = [], output: String?, json = false, quiet = false

    init(_ arguments: ArraySlice<String>) throws {
        var rest = arguments
        func next(_ option: String) throws -> String {
            guard let v = rest.popFirst() else { throw Usage("\(option) needs a value.") }
            return v
        }
        while let a = rest.popFirst() {
            switch a {
            case "--profile": profile = try next(a)
            case "-o", "--output": output = try next(a)
            case "--json": json = true
            case "--quiet": quiet = true
            case "--pause":
                let v = try next(a)
                guard let z = Double(v), z.isFinite else { throw Usage("--pause needs a height in mm, not \(v).") }
                pauses.append(Pause(z: z))
            case "--set":
                let v = try next(a), parts = v.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { throw Usage("--set needs NAME=VALUE, like --set infill=20.") }
                guard let setting = Setting.all.first(where: { $0.id.lowercased() == parts[0].lowercased() }) else {
                    let close = Setting.all.filter { $0.id.localizedCaseInsensitiveContains(parts[0]) || $0.label.localizedCaseInsensitiveContains(parts[0]) }.map(\.id)
                    throw Usage("There's no setting called \(parts[0])." + (close.isEmpty ? " See: strata settings" : " Did you mean \(close.joined(separator: ", "))?"))
                }
                guard let value = setting.parse(parts[1]) else { throw Usage(setting.problem(with: .choice(parts[1])) ?? "\(setting.label) can't be \(parts[1]).") }
                changes[setting.id] = value
            default:
                if a.hasPrefix("-") { throw Usage("There's no option \(a).") }
                if model != nil { throw Usage("One model at a time, please.") }
                model = a
            }
        }
    }
}

struct Report: Encodable {
    var file: String, layers: Int, printTimeSeconds: Int, filamentMeters: Double, filamentGrams: Double, warnings: [String], sliceSeconds: Double
}

func slice(_ arguments: ArraySlice<String>) async throws {
    let options = try Options(arguments), library = try Library.load()
    guard let model = options.model else { throw Usage("Which model? Like: strata slice model.stl") }
    let setup = try library.setup(for: library.profile(options.profile))
    let file = URL(filePath: model)
    guard file.pathExtension.lowercased() == "stl" else { throw Usage("\(file.lastPathComponent) isn't an STL file. Other kinds come later.") }

    let begin = ContinuousClock.now
    let mesh = try STL.read(file)
    let job = SliceJob(objects: [.centered(mesh, name: file.lastPathComponent, on: setup.printer)], printer: setup.printer, material: setup.material,
                       settings: setup.settings.merging(PrintSettings(options.changes)), pauses: options.pauses)
    let engine = ProcessEngine(executable: EngineLocation.find())

    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler { Task { await engine.cancel(job.id) } }
    interrupt.resume()

    let live = !options.quiet && isatty(STDERR_FILENO) == 1
    var shown = -1
    defer { if live && shown >= 0 { say("\r\u{1B}[K", end: "") } }
    let result: SliceResult
    do { result = try await engine.result(of: job) { p in
        let percent = Int(p.fraction * 100)
        if live && percent != shown { shown = percent; say("\r\u{1B}[K\(p.stage == .writing ? "Writing G-code" : "Slicing") \(percent) %", end: "") }
    } } catch { await engine.stop(); throw error }
    await engine.stop()
    let check = try GCodeCheck.scan(result.gcode.url, setup.printer)
    if !check.dangers.isEmpty { throw Usage(check.dangers.joined(separator: "\n")) }
    let warnings = result.warnings.map(\.message) + check.warnings
    let output = options.output.map { URL(filePath: $0) } ?? URL(filePath: FileManager.default.currentDirectoryPath).appending(path: job.suggestedFileName)
    try result.gcode.save(to: output)
    if live { say("\r\u{1B}[K", end: ""); shown = -1 }

    let took = ContinuousClock.now - begin, seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
    let grams = setup.material.weight(ofLength: result.filamentLength, diameter: setup.printer.filamentDiameter)
    if options.json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let report = Report(file: output.path, layers: result.layers.count, printTimeSeconds: Int(result.printTime.rounded()), filamentMeters: (result.filamentLength / 10).rounded() / 100,
                            filamentGrams: (grams * 10).rounded() / 10, warnings: warnings, sliceSeconds: (seconds * 100).rounded() / 100)
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    } else {
        print(output.path)
        print(String(format: "%@ to print, %.2f m of filament (%.1f g), %d layers. Sliced in %.1f s.", duration(result.printTime), result.filamentLength / 1000, grams, result.layers.count, seconds))
        for w in warnings { print("Warning: \(w)") }
    }
}

/// What Prepare would suggest, without the app.
@MainActor func setup(_ arguments: ArraySlice<String>) async throws {
    var goal = Goal.balanced, json = false, compare = false, files: [String] = []
    for a in arguments {
        if a == "--json" { json = true } else if a == "--compare" { compare = true } else if let g = Goal(rawValue: a) { goal = g } else if a.hasPrefix("-") { throw Usage("There's no option \(a).") } else { files.append(a) }
    }
    guard !files.isEmpty else { throw Usage("Which model? Like: strata setup model.stl strong") }
    let w = Workspace(library: try Library.load())
    let begin = ContinuousClock.now
    try w.add(try files.map { (URL(filePath: $0).deletingPathExtension().lastPathComponent, try STL.read(URL(filePath: $0))) })
    let analyses = await w.analyze()
    let suggestions = w.suggest(goal: goal, from: analyses)
    let took = ContinuousClock.now - begin
    var trials: [String: Trial] = [:]
    if compare {
        let engine = ProcessEngine(executable: EngineLocation.find()), slicing = Slicing(w, engine: engine)
        for s in suggestions where s.fits { trials[s.id] = try await slicing.trial(s.id, try w.job(for: s)) }
        await engine.stop()
    }
    if json {
        func side(_ d: SIMD3<Double>) -> String {
            for (v, n) in [(SIMD3<Double>(0, 0, -1), "-z"), ([0, 0, 1], "+z"), ([1, 0, 0], "+x"), ([-1, 0, 0], "-x"), ([0, 1, 0], "+y"), ([0, -1, 0], "-y")] where dot(v, d) > 0.999 { return n }
            return String(format: "%.2f,%.2f,%.2f", d.x, d.y, d.z)
        }
        let out: [[String: Any]] = suggestions.map { s in
            let o = s.options.values.first!
            return ["id": s.id, "title": s.title, "down": side(o.down), "spin": o.spin, "fits": s.fits, "height": o.size.z, "supportVolume": o.supportVolume, "contact": o.contactArea,
                    "stable": o.stable, "supportGrams": o.supportGrams, "settings": s.settings.mapValues { "\($0)" }, "reasons": s.reasons, "warnings": s.warnings,
                    "trial": trials[s.id].map { ["seconds": $0.printTime, "grams": $0.grams, "supportGrams": $0.supportGrams] as [String: Any] } ?? NSNull()]
        }
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["ms": ms, "suggestions": out], options: [.sortedKeys]), as: UTF8.self))
        return
    }
    for s in suggestions {
        let o = s.options.values.first!
        print("\(s.id). \(s.title): \(short(o.size.x, digits: 0)) × \(short(o.size.y, digits: 0)) × \(short(o.size.z, digits: 0)) mm, supports about \(short(o.supportGrams, digits: 1)) g")
        if let t = trials[s.id] { print("   sliced: \(duration(t.printTime)), \(short(t.grams, digits: 1)) g, of it \(short(t.supportGrams, digits: 1)) g supports") }
        for (k, v) in s.settings.sorted(by: { $0.key < $1.key }) { print("   \(k) = \(v)") }
        for r in s.reasons { print("   · \(r)") }
        for r in s.warnings { print("   ! \(r)") }
    }
}

do {
    let arguments = CommandLine.arguments.dropFirst()
    switch arguments.first {
    case "slice": try await slice(arguments.dropFirst())
    case "setup": try await setup(arguments.dropFirst())
    case "profiles":
        for p in try Library.load().profiles { print("\(p.name.padding(toLength: 18, withPad: " ", startingAt: 0))\(p.note ?? "")") }
    case "settings":
        let words = arguments.dropFirst().map { $0.lowercased() }
        for s in Setting.all where words.allSatisfy({ "\(s.id) \(s.label) \(s.group.rawValue) \(s.help)".lowercased().contains($0) }) {
            let kind = switch s.kind {
            case .number(let r, let unit): "\(SettingValue.number(r.lowerBound))–\(SettingValue.number(r.upperBound)) \(unit)"
            case .whole(let r): "\(SettingValue.number(r.lowerBound))–\(SettingValue.number(r.upperBound))"
            case .toggle: "on/off"
            case .choice(let all): all.joined(separator: ", ")
            }
            print("\(s.id) = \(s.standard)   (\(kind))\n    \(s.help)")
        }
    case nil, "help", "--help", "-h": print(help)
    default: throw Usage("There's no command \(arguments.first!). See: strata help")
    }
} catch let error as Usage { say(error.message); exit(2)
} catch EngineError.canceled { say("Canceled."); exit(130)
} catch { say(error.localizedDescription); exit(1) }
