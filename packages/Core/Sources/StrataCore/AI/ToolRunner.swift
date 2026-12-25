import EngineKit
import Foundation
import simd

public struct LookRequest: Sendable, Equatable {
    /// nil when turn and tilt say it.
    public var view: String?
    public var turn: Double?, tilt: Double?
    /// Fill the picture with these. Empty means everything.
    public var models: [Int] = []
    public var zoom = 1.0
    /// The printed lines instead of the models, up to this layer (from 1, nil for all).
    public var sliced = false, layer: Int?, color = PathColor.type
    /// The lines of the G-code file that's open to look at, instead of the slice's.
    public var gcode = false
    /// Where this was painted, instead of the models' own look.
    public var painted: Painted?
    public enum Painted: String, Sendable, CaseIterable { case seam, supports }
}
public struct Snapshot: Sendable {
    public var png: Data, turn: Double, tilt: Double
    public init(png: Data, turn: Double, tilt: Double) { self.png = png; self.turn = turn; self.tilt = tilt }
}

public enum ToolContent: Sendable, Equatable { case text(String), png(Data) }

/// What only the app itself can do for an AI.
@MainActor public protocol AppSide: AnyObject {
    func snapshot(_ r: LookRequest) throws -> Snapshot
    /// For the printer's screen, as a JPEG from `ScreenPicture`.
    func screenPicture(_ s: Sliced) -> Data?
    /// Asks the user in Strata's own window. false when they say no, or nothing for a while.
    func ask(_ question: String, yes: String) async -> Bool
    var prices: Prices { get }
    /// Opens a G-code file to look at in the window, next to the bed, which stays as it is.
    func show(gcode: URL) async throws -> (file: ReadGCode, report: GCodeCheck.Report)
    /// The one that's open.
    var viewing: ReadGCode? { get }
    func closeGCode()
}

/// Does what the AI asks for, with the same actions the buttons use.
@MainActor
public final class ToolRunner {
    public let workspace: Workspace
    public let slicing: Slicing
    /// The suggested setups, shared with the cards in the window.
    public let setups: Setups
    /// Recent files and the bed from last time.
    public let kept: Kept
    /// Set right after the app has been put together, because each needs the other.
    public weak var app: (any AppSide)!
    /// How long `slice` waits. Some AI apps give up on a tool after 30 or 60 seconds.
    private let patience: Duration
    /// The plate the last answer was about. If the user opens another one, an AI that doesn't know must not change that.
    private var told: Int?

    public init(_ workspace: Workspace, _ slicing: Slicing, app: (any AppSide)? = nil, patience: Duration = .seconds(20), kept: Kept = Kept()) {
        self.workspace = workspace; self.slicing = slicing; self.app = app; self.patience = patience; self.kept = kept; setups = Setups(workspace, slicing)
    }

    public func run(_ name: String, _ values: [String: JSON]) async throws -> [ToolContent] {
        guard let tool = ToolSpec.all.first(where: { $0.name == name }) else { throw Refusal("There's no tool \(name). There is: \(ToolSpec.all.map(\.name).joined(separator: ", ")).") }
        let a = try open(plateFor: tool, values), everyPlate = try Self.isForAll(a)
        let plate = workspace.plate.id
        defer { told = workspace.plate.id }
        let answer = try await use(name, a)
        // these measure for a while, and then talk about the open plate
        if ["check_print", "suggest_setups", "compare_setups", "analyze_models"].contains(name), workspace.plate.id != plate {
            throw Refusal("The user opened \(quoted(workspace.plate.id)) meanwhile. Try again, with plate.")
        }
        return tool.takesPlate && workspace.plates.count > 1 && !everyPlate ? answer + [.text("This was about \(quoted(plate)) of \(workspace.plates.count).")] : answer
    }

    /// `all` means every plate here. Elsewhere it means something else.
    private static func isForAll(_ a: Arguments) throws -> Bool {
        if a.tool.name == "save_3mf" { return !a.has("plate") }            // without a plate it saves them all
        return ["slice", "cancel_slice", "save_gcode"].contains(a.tool.name) ? try a.yesNo("all") ?? false : false
    }

    /// Opens the plate a tool should work on: the one it names, or the one its models are on. The rest of the tool never has to think about plates.
    private func open(plateFor tool: ToolSpec, _ values: [String: JSON]) throws -> Arguments {
        let all = try Arguments(tool, values)
        guard tool.takesPlate else { return all }
        if try Self.isForAll(all) {
            if all.has("plate") { throw Refusal("Use plate or all, not both.") }
            return all
        }
        let w = workspace, wanted = try all.whole("plate").map { try plate($0) }
        let ids = tool.inputs.contains { $0.name == "models" } ? try all.wholes("models") ?? [] : []
        let homes = Set(ids.compactMap { w.plate(holding: $0)?.id })
        if homes.count > 1 { throw Refusal("Those models are on different plates: \(ids.compactMap { id in w.plate(holding: id).map { "\(id) on plate \(w.number(of: $0.id))" } }.joined(separator: ", ")). Take one plate at a time.") }
        if let wanted, let home = homes.first, home != wanted { throw Refusal("Model \(ids[0]) is on plate \(w.number(of: home)), not \(w.number(of: wanted)).") }
        if let p = wanted ?? homes.first { w.open(plate: p) }
        else if !tool.readOnly, w.plates.count > 1, let told, told != w.plate.id {
            self.told = w.plate.id
            throw Refusal("Nothing was done: \(quoted(w.plate.id)) is open now, not the one from before. Say which one you mean with plate.")
        }
        return tool.name == "save_3mf" ? all : all.without("plate")
    }
    /// The plate with this number.
    private func plate(_ n: Int) throws -> Int {
        guard 1...workspace.plates.count ~= n else { throw Refusal("There's no plate \(n). \(workspace.plates.count == 1 ? "There's only one." : "There are \(workspace.plates.count).")") }
        return workspace.plates[n - 1].id
    }
    private func quoted(_ plate: Int) -> String { let name = workspace.plate(plate)?.name ?? ""; return "plate \(workspace.number(of: plate))" + (name.isEmpty ? "" : " “\(name)”") }

    private func use(_ name: String, _ a: Arguments) async throws -> [ToolContent] {
        switch name {
        case "get_workspace": return [.text(describe())]
        case "look": return try look(a)
        case "add_models": return [.text(try await add(a))]
        case "edit_models": return [.text(try await edit(a))]
        case "layer_changes": return [.text(try layerChanges(a))]
        case "set_head_filament": return [.text(try setHeadFilament(a))]
        case "calibrate": return [.text(try await calibrate(a))]
        case "manage_plates": return [.text(try await plates(a))]
        case "recent_files": return [.text(try await recent(a))]
        case "open_gcode": return [.text(try await openGCode(a))]
        case "analyze_models": return [.text(try await analyze(a))]
        case "suggest_setups": return [.text(try await suggest(a))]
        case "compare_setups": return [.text(try await compare(a))]
        case "apply_setup": return [.text(try applySetup(a))]
        case "check_print": return [.text(await workspace.preFlight(sliced: slicing.last, current: slicing.isCurrent).text)]
        case "find_settings": return [.text(try find(a))]
        case "change_settings": return [.text(try change(a))]
        case "manage_profiles": return [.text(try await profiles(a))]
        case "manage_printers": return [.text(try await printers(a))]
        case "slice": return [.text(try await a.yesNo("all") == true ? sliceAll() : slice())]
        case "cancel_slice":
            if try a.yesNo("all") == true {
                guard slicing.isBusy else { throw Refusal("Nothing is being sliced.") }
                slicing.cancelAll()
                return [.text("Stopped.\n" + allState())]
            }
            guard slicing.isRunning else { throw Refusal("Nothing is being sliced.") }
            slicing.cancel()
            return [.text("Stopped.")]
        case "save_gcode": return [.text(try await a.yesNo("all") == true ? saveAll(a) : save(a))]
        case "save_3mf": return [.text(try await saveModels(a))]
        default: return [.text(try undo(a))]
        }
    }

    // MARK: the tools

    private func plates(_ a: Arguments) async throws -> String {
        let w = workspace, action = try a.choice("action")!
        let uses = ["list": [String](), "open": ["plate"], "add": ["name"], "duplicate": ["plate"], "delete": ["plate"], "rename": ["plate", "name"], "reorder": ["plate", "position"], "move_models": ["models", "to_plate"], "spread": ["plate"], "new_project": [], "open_project": ["file"]][action]!
        for i in a.tool.inputs where a.has(i.name) && !(uses + ["action"]).contains(i.name) {
            throw Refusal("\(action) doesn't use \(i.name).\(uses.isEmpty ? "" : " It uses: \(uses.joined(separator: ", ")).")")
        }
        func which() throws -> Int { guard let n = try a.whole("plate") else { throw Refusal("\(action) needs plate, a number from list.") }; return try plate(n) }
        switch action {
        case "open": w.open(plate: try which()); return describe()
        case "add":
            let id = try w.addPlate(name: try a.text("name") ?? "")
            return "Added \(quoted(id)) and opened it. It has the same profile and heads as the one before.\n" + plateList()
        case "duplicate": let id = try w.duplicatePlate(try which()); return "Made \(quoted(id)) and opened it.\n" + describe()
        case "delete":
            let id = try which(), name = quoted(id)
            try w.removePlate(id)
            return "Deleted \(name). undo brings it back.\n" + plateList()
        case "rename":
            guard let name = try a.text("name") else { throw Refusal("rename needs name.") }
            try w.renamePlate(try which(), to: name)
            return "Renamed.\n" + plateList()
        case "reorder":
            guard let n = try a.whole("position") else { throw Refusal("reorder needs position, counted from 1.") }
            try w.movePlate(try which(), to: n)
            return "Moved.\n" + plateList()
        case "move_models":
            guard let ids = try a.wholes("models"), !ids.isEmpty else { throw Refusal("move_models needs models.") }
            let to = try w.moveModels(ids, to: try a.whole("to_plate").map { try plate($0) })
            return "Moved to \(quoted(to)).\n" + lines(ids, on: to) + "\n" + plateList()
        case "spread":
            if let n = try a.whole("plate") { w.open(plate: try plate(n)) }
            let new = try w.spread()
            return (new.isEmpty ? "Everything fits on this plate after all." : "Moved what didn't fit to \(new.count == 1 ? "a new plate" : "\(new.count) new plates").") + "\n" + plateList() + "\n" + problems()
        case "new_project": w.startOver(); return "Everything is gone from the plates. undo brings it back.\n" + describe()
        case "open_project":
            guard let path = try a.text("file") else { throw Refusal("open_project needs file.") }
            let full = (path as NSString).expandingTildeInPath
            guard full.hasPrefix("/") else { throw Refusal("\"\(path)\" isn't a full path. Give one like /Users/me/Documents/boxes.3mf.") }
            let f = URL(filePath: full).standardizedFileURL, opened = try await Self.read(f)
            guard let p = opened.project else { throw Refusal((opened.notes + ["\(opened.file) isn't a project that Strata saved. Use add_models for its models."]).joined(separator: "\n")) }
            try Task.checkCancellation()
            let notes = w.open(p, name: opened.file)
            kept.remember(f, opened)
            return (["Opened \(opened.file). undo brings back what was there."] + notes + [plateList(), describe()]).joined(separator: "\n")
        default: return plateList()
        }
    }
    /// A line for each plate.
    private func plateList() -> String {
        let w = workspace
        return (["\(w.plates.count == 1 ? "1 plate" : "\(w.plates.count) plates"), each printed on its own:"] + w.plates.enumerated().map { i, p in
            let n = p.scene.models.count, state = slicing.isRunning(on: p.id) ? "slicing" : slicing.isCurrent(on: p.id) ? "sliced" : slicing.last(on: p.id) != nil ? "slice out of date" : "not sliced"
            let bad = Workspace.problems(p.scene, w.printer).count
            return "- plate \(i + 1)\(p.name.isEmpty ? "" : " “\(p.name)”")\(p.id == w.plate.id ? " (open)" : ""): \(n == 0 ? "empty" : n == 1 ? "1 model" : "\(n) models"), \(p.scene.profile.name) with \(p.scene.profile.material)\(n == 0 ? "" : ", " + state)\(bad == 0 ? "" : ", \(bad == 1 ? "1 problem" : "\(bad) problems")")"
        }).joined(separator: "\n")
    }

    private func look(_ a: Arguments) throws -> [ToolContent] {
        var r = LookRequest(view: try a.choice("view"), turn: try a.number("turn_degrees"), tilt: try a.number("tilt_degrees"), models: try a.wholes("models") ?? [])
        for id in r.models where workspace.scene[id] == nil { throw Refusal("There's no model \(id). Use get_workspace for the numbers.") }
        if let z = try a.number("zoom") {
            guard 0.1...50 ~= z else { throw Refusal("zoom has to be between 0.1 and 50.") }
            r.zoom = z
        }
        if r.turn != nil || r.tilt != nil {
            if let t = r.tilt, abs(t) > 90 { throw Refusal("tilt_degrees has to be between -90 and 90.") }
            r.view = nil; r.turn = r.turn ?? 0; r.tilt = r.tilt ?? 30
        } else if r.view == nil { r.view = "home" }
        r.painted = try a.choice("painted").flatMap(LookRequest.Painted.init(rawValue:)); r.gcode = try a.yesNo("gcode") ?? false
        r.sliced = try a.yesNo("sliced") ?? (!r.gcode && (a.has("layer") || a.has("color_by")))
        if r.painted != nil, r.sliced || r.gcode { throw Refusal("painted is about the models. Leave out sliced, gcode, layer and color_by.") }
        if r.gcode {
            if r.sliced { throw Refusal("Use sliced for the last slice or gcode for the open file, not both.") }
            if !r.models.isEmpty { throw Refusal("A G-code file has no models. Leave out models.") }
            guard let g = app.viewing else { throw Refusal("No G-code file is open. Use open_gcode first.") }
            r.layer = try a.whole("layer")
            if let l = r.layer, !(1...g.layers.count ~= l) { throw Refusal("layer has to be between 1 and \(g.layers.count).") }
            r.color = try a.choice("color_by").flatMap(PathColor.init(rawValue:)) ?? .type
            let shot = try app.snapshot(r)
            return [.png(shot.png), .text("The G-code file \(ModelFile.safe(g.name)), seen \(Self.direction(shot.turn, shot.tilt)). \(r.layer.map { "Up to layer \($0) of \(g.layers.count), z \(short(g.layers[$0 - 1].z)) mm. " } ?? "")\(Self.legend(r.color))")]
        }
        if r.sliced {
            guard let s = slicing.last else { throw Refusal("Nothing is sliced yet. Use slice first.") }
            r.layer = try a.whole("layer")
            if let l = r.layer, !(1...s.layers.count ~= l) { throw Refusal("layer has to be between 1 and \(s.layers.count).") }
            r.color = try a.choice("color_by").flatMap(PathColor.init(rawValue:)) ?? .type
            let shot = try app.snapshot(r)
            return [.png(shot.png), .text("The sliced print, seen \(Self.direction(shot.turn, shot.tilt)). \(r.layer.map { "Up to layer \($0) of \(s.layers.count), z \(short(s.layers[$0 - 1].z)) mm. " } ?? "")\(Self.legend(r.color))\n\(sliceState())")]
        }
        if let p = r.painted {
            let shown = r.models.isEmpty ? workspace.scene.models : r.models.compactMap { workspace.scene[$0] }
            guard shown.contains(where: { (p == .seam ? $0.seam : $0.supportPaint) != nil }) else { throw Refusal("No \(p == .seam ? "seam is" : "supports are") painted there. Use paint in edit_models with what=\(p.rawValue).") }
            let shot = try app.snapshot(r)
            return [.png(shot.png), .text("Seen \(Self.direction(shot.turn, shot.tilt)). \(p == .seam ? "Blue is where the seam goes" : "Green is where supports grow"), red where \(p == .seam ? "it doesn't" : "they never do"), and gray isn't painted.\n\(describe())")]
        }
        let shot = try app.snapshot(r)
        return [.png(shot.png), .text("Seen \(Self.direction(shot.turn, shot.tilt)). Selected models are orange, others gray, and anything the printer can't reach has red stripes.\n\(describe())")]
    }

    private func openGCode(_ a: Arguments) async throws -> String {
        if try a.yesNo("close") == true {
            guard !a.has("file") else { throw Refusal("Use file or close, not both.") }
            guard app.viewing != nil else { throw Refusal("No G-code file is open.") }
            app.closeGCode()
            return "Closed. The bed is as it was."
        }
        guard let path = try a.text("file") else { throw Refusal("open_gcode needs file, a full path, or close.") }
        let url = try file(path)
        guard ReadGCode.kinds.contains(url.pathExtension.lowercased()) else { throw Refusal("open_gcode opens .\(ReadGCode.kinds.joined(separator: ", .")) files. For models, use add_models.") }
        let (g, r) = try await app.show(gcode: url), s = g.bounds.size, p = workspace.printer.name
        let shares = await Task.detached { g.shares }.value
        var t = ["\(ModelFile.safe(g.name))\(g.maker.map { ", made with \(ModelFile.safe($0))" } ?? ""): \(g.timeIsCounted ? "about \(duration(g.time)) to print, counted from its moves, so the printer takes longer" : "\(duration(g.time)) to print"), \(short(g.filament / 1000)) m of filament, \(g.layers.count) layers, \(short(s.x)) × \(short(s.y)) mm and \(short(g.bounds.max.z)) mm high."]
        if !shares.isEmpty { t.append("Printing time by kind of line, without travel: \(TimeShare.text(shares)).") }
        if g.heads.count > 1 { t.append("Heads: \(g.heads.sorted().map { "\($0 + 1)" }.joined(separator: ", ")).") }
        t.append(r.dangers.isEmpty && r.warnings.isEmpty ? "Nothing in it goes past \(p)'s limits." : "On \(p):\n" + (r.dangers.map { "- DANGER: " + $0 } + r.warnings.map { "- " + $0 }).joined(separator: "\n"))
        return t.joined(separator: "\n") + "\nIt's only to look at, and the bed hasn't changed. Use look with gcode to see it, and open_gcode with close when you're done."
    }

    /// "from the front left, 32° from above", and which way the bed runs in the picture.
    static func direction(_ turn: Double, _ tilt: Double) -> String {
        let t = (turn.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let side = ["the front", "the front right", "the right", "the back right", "the back", "the back left", "the left", "the front left"][Int((t / 45).rounded()) % 8]
        let right = ["plus x", "plus x and plus y", "plus y", "plus y and minus x", "minus x", "minus x and minus y", "minus y", "plus x and minus y"][Int((t / 45).rounded()) % 8]
        if tilt > 85 { return "straight from above, with \(side) at the bottom. To the right in the picture is \(right)" }
        if tilt < -85 { return "straight from below. To the right in the picture is \(right)" }
        let height = abs(tilt) < 3 ? "level with the bed" : "\(short(abs(tilt), digits: 0))° from \(tilt > 0 ? "above" : "below")"
        return "from \(side), \(height). To the right in the picture is \(right), and up is plus z"
    }

    private func add(_ a: Arguments) async throws -> String {
        let paths = try a.texts("files") ?? []
        if let shape = try a.choice("shape").flatMap(BasicShape.init(rawValue:)) {
            guard paths.isEmpty else { throw Refusal("Give files or a shape, not both.") }
            let id = try workspace.add(shape, size: SIMD3(try a.number("x_mm") ?? 20, try a.number("y_mm") ?? 20, try a.number("z_mm") ?? 20))
            return "Added a \(shape.rawValue).\n" + lines([id])
        }
        if a.has("x_mm") || a.has("y_mm") || a.has("z_mm") { throw Refusal("x_mm, y_mm and z_mm are for a shape. Files keep their size; edit_models changes it.") }
        guard !paths.isEmpty, paths.count <= 50 else { throw Refusal("Give between 1 and 50 files.") }
        let files = try paths.map { p -> URL in
            let full = (p as NSString).expandingTildeInPath
            guard full.hasPrefix("/") else { throw Refusal("\"\(p)\" isn't a full path. Give one like /Users/me/Downloads/bracket.stl.") }
            return URL(filePath: full).standardizedFileURL
        }
        let plate = workspace.plate.id
        let each = try await Self.readEach(files)
        try Task.checkCancellation()
        let (ids, notes) = try await place(each.map(\.opened), on: plate)
        for (f, o) in each { kept.remember(f, o) }
        return "Added \(ids.count == 1 ? "1 model" : "\(ids.count) models").\n" + (notes + [lines(ids)] + (each.contains { !$0.opened.colors.isEmpty } && workspace.heads.count > 1 ? [headsText()] : [])).joined(separator: "\n")
    }

    /// Puts opened files on the bed with their heads and colors, as one step. Asks before it replaces colors the user picked. The notes
    /// say what couldn't stay as it was in the file. The window opens files with this too.
    public func place(_ files: [ModelFile.Opened], on plate: Int? = nil, ask: ((String, String) async -> Bool)? = nil) async throws -> (ids: [Int], notes: [String]) {
        let w = workspace, count = w.heads.count, plate = plate ?? w.plate.id
        var notes: [String] = [], colors: [Int: String] = [:]
        for f in files {
            notes += f.notes
            let missing = f.heads.filter { $0 >= count }.map { $0 + 1 }.sorted()
            if !missing.isEmpty {
                let list = missing.count == 1 ? "head \(missing[0])" : "heads " + missing.dropLast().map(String.init).joined(separator: ", ") + " and \(missing.last!)"
                notes.append("\(f.file) also uses \(list), but \(w.printer.name) has \(count == 1 ? "one head" : "\(count) heads"). What was for \(missing.count == 1 ? "it" : "them") prints with head 1 now. To keep every head, switch to a printer that has them, then open the file again.")
            }
            // only the heads it prints with, and the first file counts
            if count > 1 { for i in f.heads where i < count { if let c = f.colors[i], colors[i] == nil { colors[i] = c } } }
        }
        let now = Workspace.heads(w.plate(plate)?.scene ?? w.scene, w.printer), new = colors.filter { $0.value != now[$0.key].color }.sorted { $0.key < $1.key }
        if new.contains(where: { now[$0.key].color != Head.standard($0.key).color }) {
            let question = "Use the filament colors from \(files.filter { !$0.colors.isEmpty }.map(\.file).joined(separator: ", "))? " + new.map { "Head \($0.key + 1): \($0.value) instead of \(now[$0.key].color)." }.joined(separator: " ")
            let yes = if let ask { await ask(question, "Use them") } else { await app.ask(question, yes: "Use them") }
            try Task.checkCancellation()
            if !yes { colors = [:]; notes.append("The user kept the colors the heads had.") }
        }
        if files.contains(where: { $0.plates.count > 1 }) { notes.append("Each plate in the file is a plate here.") }
        return (try w.add(files, colors: colors, to: plate), notes)
    }

    /// Reads one file, away from the window.
    public nonisolated static func read(_ file: URL) async throws -> ModelFile.Opened { try await readEach([file])[0].opened }

    /// Reads files next to each other.
    public nonisolated static func readEach(_ files: [URL]) async throws -> [(file: URL, opened: ModelFile.Opened)] {
        try await withThrowingTaskGroup(of: (Int, ModelFile.Opened).self) { group in
            var next = 0, all = [ModelFile.Opened?](repeating: nil, count: files.count)
            func start() { if next < files.count { let i = next; next += 1; group.addTask { (i, try ModelFile.open(files[i])) } } }
            for _ in 0..<4 { start() }
            while let (i, opened) = try await group.next() { all[i] = opened; start() }
            return zip(files, all).map { ($0, $1!) }
        }
    }

    private func file(_ p: String) throws -> URL {
        let full = (p as NSString).expandingTildeInPath
        guard full.hasPrefix("/") else { throw Refusal("\"\(p)\" isn't a full path. Give one like /Users/me/Downloads/bracket.stl.") }
        return URL(filePath: full).standardizedFileURL
    }

    /// merge, split, replace, simplify and block_supports.
    private func reshape(_ name: String, _ a: Arguments, _ ids: [Int]?) async throws -> String {
        let uses = ["merge": [String](), "split": [], "cut": ["axis", "at_mm", "connectors", "count", "connector_mm", "gap_mm", "keep", "cut_side_down"], "replace": ["file"], "simplify": ["triangles"], "block_supports": ["boxes"], "enforce_supports": ["boxes"], "model_settings": ["changes"]][name]!
        for i in a.tool.inputs where a.has(i.name) && !(uses + ["action", "models"]).contains(i.name) {
            throw Refusal("\(name) doesn't use \(i.name). \(uses.isEmpty ? "It needs nothing else." : "It uses: \(uses.joined(separator: ", ")).")")
        }
        let list = ids ?? (workspace.scene.selection.isEmpty ? workspace.scene.models.map(\.id) : workspace.scene.selection.sorted())
        for id in list where workspace.scene[id] == nil { throw Refusal("There's no model \(id). Use get_workspace for the numbers.") }
        if name == "merge" {
            let id = try workspace.merge(list)
            return "Merged into one model. undo takes it apart again.\n" + lines([id])
        }
        if name == "model_settings" {
            let changes = try a.changes("changes")
            if changes.isEmpty {
                try workspace.clearModelSettings(on: list)
                return "Back to the print's settings.\n" + lines(list)
            }
            let clear = changes.filter { $0.value.trimmingCharacters(in: .whitespaces).isEmpty }, set = changes.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            var values: [String: SettingValue?] = try parse(set, Workspace.settings).mapValues { $0 }
            for c in clear { values[try named(c.name, Workspace.settings).id] = .some(nil) }
            if let no = values.keys.sorted().first(where: { id in !usable.contains { $0.id == id } }) { throw Refusal("This engine doesn't have \(no).") }
            try workspace.setModelSettings(values, on: list)
            return "Changed for \(list.count == 1 ? "this model" : "these models") only. Slice again to see it.\n" + lines(list)
        }
        guard list.count == 1 else { throw Refusal("\(name) works on one model at a time. Say which in models.") }
        let id = list[0]
        switch name {
        case "split":
            let new = try workspace.split(id)
            return "Split into \(new.count) models.\n" + lines(new)
        case "cut":
            guard let axis = try a.choice("axis").flatMap({ n in Axis.allCases.first { $0.name == n } }), let at = try a.number("at_mm") else { throw Refusal("cut needs axis and at_mm.") }
            let c = Cut(axis: axis, at: at, connector: try a.choice("connectors").flatMap(Cut.Connector.init(rawValue:)), size: try a.number("connector_mm"), count: try a.whole("count") ?? 2,
                        clearance: try a.number("gap_mm") ?? 0.15, keep: try a.choice("keep").flatMap(Cut.Keep.init(rawValue:)) ?? .both, flat: try a.yesNo("cut_side_down") ?? false)
            let r = try await workspace.cut(id, c), n = r.plan.spots.count
            let joined = n == 0 ? "" : " Joined by \(n) \(n == 1 ? String(c.connector.rawValue.dropLast()) : c.connector.rawValue), \(short(r.plan.size)) mm across\(n < c.count ? "; no more fit" : "")."
            return "Cut into \(r.ids.count - (c.connector == .dowels && c.keep == .both ? n : 0) == 1 ? "one piece" : "two pieces").\(joined) undo puts it back together.\n" + lines(r.ids)
        case "replace":
            guard let path = try a.text("file") else { throw Refusal("replace needs file.") }
            let f = try file(path), opened = try await Self.read(f), read = opened.models
            guard read.count == 1 else { throw Refusal("\(f.lastPathComponent) has \(read.count) models. replace needs a file with one.") }
            try workspace.replace(id, with: read[0].mesh, name: read[0].name)
            kept.remember(f, opened)
            return "Replaced. undo brings the old one back.\n" + lines([id])
        case "simplify":
            guard let n = try a.whole("triangles") else { throw Refusal("simplify needs triangles.") }
            let before = workspace.scene[id]!.mesh.triangleCount
            try await workspace.simplify(id, to: n)
            return "Simplified from \(before) to \(workspace.model(id)?.mesh.triangleCount ?? n) triangles.\n" + lines([id])
        default:
            let kind: SupportBox = name == "block_supports" ? .blocker : .enforcer
            guard let boxes = try a.boxes("boxes") else { throw Refusal("\(name) needs boxes. [] removes them all.") }
            try workspace.setBoxes(boxes, kind: kind, on: id)
            let on = workspace.scene[id].map { m in m.settings["supports"] ?? workspace.setup.settings["supports"] } == .toggle(true)
            let note = boxes.isEmpty ? "" : kind == .blocker ? (on ? "" : " Supports are off, so they do nothing until supports are on.")
                : (on ? " Supports grow there as well as where they're needed anyway." : " Supports are off, so they grow only there.")
            return (boxes.isEmpty ? "No \(kind.name)s on it now." : "\(boxes.count) \(kind.name)\(boxes.count == 1 ? "" : "s") on it now.") + note + "\n" + lines([id])
        }
    }

    private func layerChanges(_ a: Arguments) throws -> String {
        let action = try a.choice("action")!, w = workspace
        let uses = ["list": [String](), "add_pause": ["kind", "z_mm", "before_layer"], "remove_pause": ["z_mm", "before_layer"], "set_range": ["from_mm", "to_mm", "changes"], "remove_range": ["from_mm", "to_mm"]][action]!
        for i in a.tool.inputs where a.has(i.name) && !(uses + ["action"]).contains(i.name) {
            throw Refusal("\(action) doesn't use \(i.name).\(uses.isEmpty ? "" : " It uses: \(uses.joined(separator: ", ")).")")
        }
        func height() throws -> Double {
            if let z = try a.number("z_mm") { return z }
            guard let n = try a.whole("before_layer") else { throw Refusal("\(action) needs z_mm or before_layer.") }
            guard let s = slicing.last, slicing.isCurrent else { throw Refusal("before_layer needs a slice that's up to date. Slice first, or give z_mm.") }
            return try Workspace.z(beforeLayer: n, in: s.layers)
        }
        func range() throws -> (Double, Double) {
            guard let from = try a.number("from_mm"), let to = try a.number("to_mm") else { throw Refusal("\(action) needs from_mm and to_mm.") }
            return (from, to)
        }
        switch action {
        case "add_pause": try w.addPause(z: try height(), kind: try a.choice("kind") == "filament" ? .filament : .pause)
        case "remove_pause": try w.removePause(near: try height())
        case "set_range":
            let (from, to) = try range(), changes = try a.changes("changes")
            guard !changes.isEmpty else { throw Refusal("set_range needs changes, like [\"infill=40\"].") }
            let values = try parse(changes, Workspace.settings)
            if let no = values.keys.sorted().first(where: { id in !usable.contains { $0.id == id } }) { throw Refusal("This engine doesn't have \(no).") }
            try w.setRange(from: from, to: to, values: values)
        case "remove_range": let (from, to) = try range(); try w.setRange(from: from, to: to, values: [:])
        default: break
        }
        var t = w.layerText
        if let s = slicing.last, slicing.isCurrent, !w.scene.pauses.isEmpty {
            t += "\nIn the slice: " + w.scene.pauses.compactMap { p in Workspace.layer(of: p, in: s.layers).map { "\(p.kind == .pause ? "pause" : "filament change") before layer \($0)" } }.joined(separator: ", ") + "."
        }
        return (action == "list" ? "" : "Done. ") + t + (action == "list" ? "" : "\n" + sliceState())
    }

    private func recent(_ a: Arguments) async throws -> String {
        let action = try a.choice("action")!, list = kept.recents
        if action == "list" {
            guard !list.isEmpty else { return "No recent files." }
            return list.map { "\($0.name): \($0.parts.count == 1 ? "1 model" : "\($0.parts.count) models"), \($0.triangles) triangles, opened \($0.opened.formatted(date: .abbreviated, time: .shortened)), from \(tilde($0.path))" }.joined(separator: "\n")
        }
        guard let name = try a.text("name") else { throw Refusal("\(action) needs name, from list.") }
        guard let r = list.first(where: { $0.name == name }) ?? list.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            throw Refusal("There's no recent file \"\(name)\". There is: \(list.map(\.name).joined(separator: ", ")).")
        }
        switch action {
        case "open":
            let (ids, notes) = try await place([try kept.open(r)])
            return "Opened \(r.name).\n" + (notes + [lines(ids)]).joined(separator: "\n")
        case "rename":
            guard let new = try a.text("new_name") else { throw Refusal("rename needs new_name.") }
            try kept.rename(r.path, to: new)
            return "Renamed to \(new)."
        default:
            try await agreed("Forget the recent file “\(r.name)”? Strata's copy of it is deleted. The file itself stays.", yes: "Forget")
            kept.forget(r.path)
            return "Forgot \(r.name)."
        }
    }

    private func edit(_ a: Arguments) async throws -> String {
        let ids = try a.wholes("models"), name = try a.choice("action")!
        if ["merge", "split", "cut", "replace", "simplify", "block_supports", "enforce_supports", "model_settings"].contains(name) {
            if let ids, ids.isEmpty { throw Refusal("models is empty. Give model numbers, or leave it out.") }
            return try await reshape(name, a, ids)
        }
        if ["set_head", "paint", "clear_paint"].contains(name) {
            if let ids, ids.isEmpty { throw Refusal("models is empty. Give model numbers, or leave it out.") }
            return try color(name, a, ids)
        }
        if name == "rename" {
            for i in a.tool.inputs where a.has(i.name) && !["action", "models", "name"].contains(i.name) { throw Refusal("rename doesn't use \(i.name). It uses: name.") }
            guard let new = try a.text("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !new.isEmpty else { throw Refusal("rename needs name.") }
            let list = try workspace.targets(nil, ids)
            guard list.count == 1 else { throw Refusal("rename works on one model at a time. Say which in models.") }
            try workspace.rename(model: list[0], to: new)
            return "Done.\n" + lines(list)
        }
        if name == "select" {
            let ids = ids ?? []
            for id in ids where workspace.scene[id] == nil { throw Refusal("There's no model \(id). Use get_workspace for the numbers.") }
            workspace.select(Set(ids))
            return ids.isEmpty ? "Nothing is selected now." : "Selected.\n" + lines(ids)
        }
        if let ids, ids.isEmpty { throw Refusal("models is empty. Give model numbers, or leave it out.") }
        let action = try Self.action(Action.Kind(rawValue: name)!, a, workspace, ids)
        let before = Set(workspace.scene.models.map(\.id)), wasSelected = workspace.scene.selection
        try workspace.perform(action, on: ids)
        let all = workspace.scene.models.map(\.id), new = all.filter { !before.contains($0) }
        switch action {
        case .remove: return "Removed. undo brings it back.\n" + describe()
        case .duplicate: return "Added \(new.count == 1 ? "1 copy" : "\(new.count) copies").\n" + lines(new)
        case .arrange where ids == nil: return "Arranged.\n" + lines(all)
        default: return "Done.\n" + lines(ids ?? (wasSelected.isEmpty ? all : wasSelected.sorted()))
        }
    }

    /// Only the inputs an action uses may be there, so a mix-up never passes silently.
    static func action(_ kind: Action.Kind, _ a: Arguments, _ w: Workspace, _ ids: [Int]?) throws -> Action {
        func only(_ names: String...) throws {
            for i in a.tool.inputs where a.has(i.name) && !(names + ["action", "models"]).contains(i.name) {
                throw Refusal("\(kind.rawValue) doesn't use \(i.name). \(names.isEmpty ? "It needs nothing else." : "It uses: \(names.joined(separator: ", ")).")")
            }
        }
        func need<T>(_ v: T?, _ name: String) throws -> T { guard let v else { throw Refusal("\(kind.rawValue) needs \(name).") }; return v }
        func axis() throws -> Axis? { try a.choice("axis").flatMap { Axis($0) } }
        func xyz() throws -> (x: Double?, y: Double?, z: Double?) {
            let v = (x: try a.number("x_mm"), y: try a.number("y_mm"), z: try a.number("z_mm"))
            if v.x == nil && v.y == nil && v.z == nil { throw Refusal("\(kind.rawValue) needs x_mm, y_mm or z_mm.") }
            return v
        }
        switch kind {
        case .move: try only("x_mm", "y_mm", "z_mm"); let v = try xyz(); return .move(x: v.x, y: v.y, z: v.z)
        case .moveBy: try only("x_mm", "y_mm", "z_mm"); let v = try xyz(); return .moveBy(x: v.x ?? 0, y: v.y ?? 0, z: v.z ?? 0)
        case .turn: try only("axis", "degrees"); return .turn(try need(axis(), "axis: x, y or z"), degrees: try need(a.number("degrees"), "degrees"))
        case .layFlat:
            try only("side", "point")
            if a.has("side") && a.has("point") { throw Refusal("Use side or point, not both.") }
            let list = ids ?? (w.scene.selection.isEmpty ? w.scene.models.map(\.id) : w.scene.selection.sorted())
            guard list.count == 1 else { throw Refusal("lay_flat works on one model at a time. Say which in models.") }
            guard let m = w.scene[list[0]] else { throw Refusal("There's no model \(list[0]). Use get_workspace for the numbers.") }
            if let point = try a.point("point") {
                guard let c = m.closest(to: point), simd_distance(c, point) <= 0.5, let t = m.flatFace(at: point)?.triangles.first else { throw Refusal("\(m.name) has no surface there. analyze_models with faces lists its flat faces, each with a point.") }
                return .layFlat(facing: m.normal(ofTriangle: t))
            }
            let side = try need(a.choice("side"), "side (front, back, left, right, top or bottom) or point")
            let facing: SIMD3<Double> = switch side { case "front": [0, -1, 0]; case "back": [0, 1, 0]; case "left": [-1, 0, 0]; case "right": [1, 0, 0]; case "top": [0, 0, 1]; default: [0, 0, -1] }
            guard let flat = m.flatSide(facing: facing) else { throw Refusal("\(m.name) has no flat area on its \(side). Use turn instead, then look.") }
            return .layFlat(facing: flat)
        case .scale:
            try only("percent", "axis")
            let f = try need(a.number("percent"), "percent") / 100, i = try axis()
            return .scale(x: i == nil || i == .x ? f : nil, y: i == nil || i == .y ? f : nil, z: i == nil || i == .z ? f : nil)
        case .resize: try only("x_mm", "y_mm", "z_mm", "keep_proportions"); let v = try xyz(); return .resize(x: v.x, y: v.y, z: v.z, proportional: try a.yesNo("keep_proportions") ?? true)
        case .mirror: try only("axis"); return .mirror(try need(axis(), "axis: x, y or z"))
        case .duplicate: try only("count"); return .duplicate(count: try a.whole("count") ?? 1)
        case .resetRotation: try only(); return .resetRotation
        case .resetScale: try only(); return .resetScale
        case .center: try only(); return .center
        case .dropToBed: try only(); return .dropToBed
        case .arrange: try only(); return .arrange
        case .remove: try only(); return .remove
        }
    }

    // MARK: settings

    /// Says so when the printer gets less than a setting asks for.
    private func limited(_ id: String) -> String { workspace.value(id).flatMap { workspace.printer.limit(on: id, $0) }.map { " (limited to \(short($0)) by the printer)" } ?? "" }
    private func words(_ s: Setting) -> String {
        let v = workspace.value(s.id)!, saved = workspace.savedValue(s.id)
        let (allowed, unit): (String, String) = switch s.kind {
        case .number(let r, let u): ("\(SettingValue.number(r.lowerBound)) to \(SettingValue.number(r.upperBound))", u.isEmpty ? "" : " " + u)
        case .whole(let r): ("\(SettingValue.number(r.lowerBound)) to \(SettingValue.number(r.upperBound)), whole", "")
        case .toggle: ("true or false", "")
        case .choice(let all): (all.joined(separator: ", "), "")
        }
        return "\(s.id) = \(v)\(unit)\(saved != nil && saved != v ? " (the profile says \(saved!))" : "")\(limited(s.id)) · allowed: \(allowed) · \(s.label), \(s.group.rawValue): \(s.help)"
    }
    private var usable: [Setting] { Workspace.settings.filter { $0.group == .material || $0.group == .cooling || slicing.supported?.contains($0.id) ?? true } }

    /// Finds one whatever the capitals and with _ or spaces in it.
    private func named(_ name: String, _ all: [Setting]) throws -> Setting {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        if let s = all.first(where: { plain($0.id) == plain(name) }) ?? all.first(where: { plain($0.label) == plain(name) }) { return s }
        let close = all.filter { plain($0.id).contains(plain(name)) || plain($0.label).contains(plain(name)) }.prefix(8).map(\.id)
        throw Refusal("There's no setting called \(name).\(close.isEmpty ? " Use find_settings to look for it." : " Did you mean \(close.joined(separator: ", "))?")")
    }
    private func parse(_ changes: [(name: String, value: String)], _ all: [Setting]) throws -> [String: SettingValue] {
        var out: [String: SettingValue] = [:]
        for c in changes {
            let s = try named(c.name, all)
            // "20 %", "0.2 mm": the unit may be there
            var text = c.value
            if case .number(_, let unit) = s.kind, !unit.isEmpty, text.lowercased().hasSuffix(unit.lowercased()) { text = text.dropLast(unit.count).trimmingCharacters(in: .whitespaces) }
            guard let v = s.parse(text) else { throw Refusal(s.problem(with: .choice(c.value)) ?? "\(s.label) can't be \(c.value).") }
            out[s.id] = v
        }
        return out
    }

    private func find(_ a: Arguments) throws -> String {
        let every = try a.yesNo("all") ?? false, text = try a.text("words") ?? ""
        let material = "material = \(workspace.profile.material) · allowed: \(workspace.library.materials.map(\.name).joined(separator: ", ")) · What's printed with. Sets the temperatures and the fan."
        if every { return ([material] + usable.map(words)).joined(separator: "\n") }
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if parts.isEmpty { return ([material] + usable.filter { $0.simple || ["temp", "bedTemp"].contains($0.id) }.map(words)).joined(separator: "\n") + "\nThere are \(usable.count) settings. Say words to find others." }
        func points(_ s: Setting) -> Int {
            let name = "\(s.id) \(s.label) \(s.group.rawValue)".lowercased(), help = s.help.lowercased()
            return parts.reduce(0) { let w = $1.count > 3 && $1.hasSuffix("s") ? String($1.dropLast()) : $1; return $0 + (name.contains(w) ? 3 : help.contains(w) ? 1 : w.hasPrefix("temp") && s.id.lowercased().contains("temp") ? 3 : 0) }
        }
        let found = usable.map { ($0, points($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(20).map { words($0.0) }
        let all = (parts.contains { "material filament plastic".contains($0) } ? [material] : []) + found
        guard !all.isEmpty else { throw Refusal("No setting matches \"\(text)\". Try another word, or all: true.") }
        return all.joined(separator: "\n")
    }

    /// Nothing an AI does may ask for more heat than this, whatever the printer's own limit is.
    private func notTooHot(_ values: [String: SettingValue]) throws {
        for (ids, most) in [(["temp", "firstLayerTemp", "maxNozzleTemp"], GCodeCheck.hottestNozzle), (["bedTemp", "firstLayerBedTemp", "maxBedTemp"], GCodeCheck.hottestBed),
                                 (["chamberTemp", "maxChamberTemp"], GCodeCheck.hottestChamber)] {
            for id in ids { if case .number(let v)? = values[id], v > most { throw Refusal("\(id) can't be \(short(v)) °C. An AI can set at most \(short(most)) °C.") } }
        }
    }

    private func change(_ a: Arguments) throws -> String {
        var changes = try a.changes("changes"), resets = try a.texts("reset") ?? []
        guard !changes.isEmpty || !resets.isEmpty else { throw Refusal("Say what to change, like changes: [\"infill=20\"].") }
        let material = changes.last { $0.name.lowercased() == "material" }?.value
        changes.removeAll { $0.name.lowercased() == "material" }
        var values = try parse(changes, Workspace.settings)
        if resets.map({ $0.lowercased() }) == ["all"] { resets = workspace.changedSettings.map(\.id) }
        for r in resets { let s = try named(r, Workspace.settings); if values[s.id] == nil { values[s.id] = workspace.savedValue(s.id) } }
        if let no = values.keys.sorted().first(where: { id in !usable.contains { $0.id == id } }) { throw Refusal("This engine doesn't have \(no).") }
        try notTooHot(values)
        try workspace.change(values, material: material)
        return "Done. " + (workspace.changedSettings.isEmpty ? "All settings are as in the profile." : "Different from the profile now: \(changed()).") + "\n" + sliceState()
    }
    // MARK: setups

    /// The head that was asked for, from 0.
    private func head(_ a: Arguments, for what: String) throws -> Int {
        let w = workspace
        guard w.heads.count > 1 else { throw Refusal("\(w.printer.name) has one head. Every model prints with it; for colors partway up, use a filament change in layer_changes.") }
        guard let h = try a.whole("head") else { throw Refusal("\(what) needs head, from 1 to \(w.heads.count).") }
        guard 1...w.heads.count ~= h else { throw Refusal("\(w.printer.name) has heads 1 to \(w.heads.count), not \(h).") }
        return h - 1
    }

    private func setHeadFilament(_ a: Arguments) throws -> String {
        let w = workspace, h = try head(a, for: "set_head_filament"), material = try a.text("material"), color = try a.text("color")
        guard material != nil || color != nil else { throw Refusal("Say what to change: material, color, or both.") }
        if let color, !Head.isColor(color) { throw Refusal("color has to be # and six digits from 0 to F, like #DC0F0F, not \"\(color)\".") }
        if let material {
            let m = try w.library.material(material)
            try notTooHot(["temp": .number(m.temp), "firstLayerTemp": .number(m.firstLayerTemp), "bedTemp": .number(m.bedTemp), "firstLayerBedTemp": .number(m.firstLayerBedTemp), "chamberTemp": .number(m.chamberTemp ?? 0)])
        }
        try w.fill(head: h, material: material, color: color)
        return "Done. " + headsText() + "\n" + sliceState()
    }

    /// set_head, paint and clear_paint.
    private func color(_ name: String, _ a: Arguments, _ ids: [Int]?) throws -> String {
        let uses = ["set_head": ["head"], "paint": ["head", "what", "mark", "from_mm", "to_mm", "point", "line", "width_mm", "facing", "degrees", "all"], "clear_paint": ["what"]][name]!
        for i in a.tool.inputs where a.has(i.name) && !(uses + ["action", "models"]).contains(i.name) {
            throw Refusal("\(name) doesn't use \(i.name). \(uses.isEmpty ? "It needs nothing else." : "It uses: \(uses.joined(separator: ", ")).")")
        }
        let w = workspace, list = try w.targets(nil, ids)
        func done(_ t: String) -> String { t + "\n" + lines(list) + "\n" + headsText() + "\n" + sliceState() }
        switch name {
        case "clear_paint":
            let kind: Brush = switch try a.choice("what") { case "seam": .seam(.clear); case "supports": .supports(.clear); default: .head(0) }
            guard list.contains(where: { w.scene[$0]?[keyPath: kind.marks] != nil }) else { throw Refusal("There's no painting to clear.") }
            try w.clearPaint(list, of: kind)
            return done("Cleared the painting.")
        case "set_head":
            let h = try head(a, for: name)
            try w.print(with: h, list)
            return done("Prints with head \(h + 1)." + (list.contains { w.scene[$0]?.paint != nil } ? " What's painted keeps its own heads; clear_paint takes the painting away." : ""))
        default:
            let what = try a.choice("what") ?? "color", brush: Brush, h: Int
            if what == "color" {
                if a.has("mark") { throw Refusal("mark is for the seam and supports. A color needs head.") }
                h = try head(a, for: name); brush = .head(h)
            } else {
                if a.has("head") { throw Refusal("head is for the color. For \(what), use mark.") }
                guard let k = try a.choice("mark") else { throw Refusal("Painting \(what) needs mark: here, avoid or clear.") }
                let mark: Brush.Mark = k == "here" ? .here : k == "avoid" ? .avoid : .clear
                h = 0; brush = what == "seam" ? .seam(mark) : .supports(mark)
            }
            guard list.count == 1 else { throw Refusal("paint works on one model at a time. Say which in models.") }
            let id = list[0], from = try a.number("from_mm"), to = try a.number("to_mm"), point = try a.point("point"), facing = try a.choice("facing").flatMap(Facing.init(rawValue:)), all = try a.yesNo("all") ?? false
            let line = try a.points("line"), some = from != nil || to != nil || point != nil || facing != nil || line != nil
            guard some != all else { throw Refusal(all ? "all paints the whole model. Leave it out to paint only a part." : "paint needs a place: from_mm and to_mm, facing, point, line, several of those together, or all: true.") }
            if a.has("width_mm") && line == nil { throw Refusal("width_mm only goes with line.") }
            if a.has("degrees") && facing == nil { throw Refusal("degrees only goes with facing.") }
            let n = all ? try w.paintAll(id, with: brush)
                : try w.paint(id, with: brush, from: from, to: to, facing: facing, within: try a.number("degrees") ?? 30, faceAt: point, along: line, width: try a.number("width_mm") ?? 4)
            guard case .head = brush else {
                let off = what == "supports" && brush == .supports(.avoid) && w.scene[id]!.asksForSupports == false && !w.setup.settings.isOn("supports")
                return done(n == 0 ? "Nothing changed: it's painted like that already." : "Painted the \(what) on \(n) triangles." + (off ? " Supports are off, so there's nothing to avoid yet." : "") + (n == 0 ? "" : " look with painted=\(what) shows where."))
            }
            return done(n == 0 ? "Nothing changed: that prints with head \(h + 1) already." : w.scene[id]!.head == h && !all ? "That prints with the model's own head \(h + 1) again." : "Painted with head \(h + 1).")
        }
    }
    func headsText() -> String {
        let w = workspace, heads = w.heads
        guard heads.count > 1 else { return "\(w.printer.name) has one head, with \(w.setup.material.name)." }
        let used = w.headsUsed
        var t = ["\(w.printer.name) has \(heads.count) heads:"]
        for (i, h) in heads.enumerated() {
            let m = try? w.material(head: i)
            let models = w.scene.models.filter { $0.head == i }.map { "\($0.id)" }
            let painted = w.scene.models.filter { $0.head != i && ($0.paint?.contains(UInt8(i + 1)) ?? false) }.map { "\($0.id)" }
            var line = "- head \(i + 1): \(m.map { "\($0.name), \(short($0.temp)) °C" } ?? "?"), shown \(h.color)"
            if !models.isEmpty { line += ", prints models \(models.joined(separator: ", "))" }
            if !painted.isEmpty { line += ", painted on \(painted.joined(separator: ", "))" }
            if !used.contains(i) { line += ", not used" }
            t.append(line)
        }
        return t.joined(separator: "\n")
    }

    private func ids(_ a: Arguments) throws -> [Int]? {
        guard let ids = try a.wholes("models"), !ids.isEmpty else { return nil }
        for id in ids where workspace.scene[id] == nil { throw Refusal("There's no model \(id). On the bed: \(workspace.scene.models.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).") }
        return ids
    }
    private func analyze(_ a: Arguments) async throws -> String {
        guard !workspace.scene.models.isEmpty else { throw Refusal("The bed is empty. Add a model first.") }
        if try a.yesNo("faces") == true { return try await faces(try workspace.targets(nil, try ids(a) ?? workspace.scene.models.map(\.id))) }
        let analyses = await workspace.analyze(try ids(a))
        return analyses.sorted { $0.key < $1.key }.map { id, x in
            func way(_ o: Analysis.Option, _ name: String) -> String {
                var t = "\(name): \(short(o.size.x, digits: 0)) × \(short(o.size.y, digits: 0)) × \(short(o.size.z, digits: 0)) mm, "
                t += o.supportVolume < 30 ? "nothing hangs in the air" : "\(short(o.overhangArea, digits: 0)) mm² hangs in the air, about \(short(max(0.1, o.supportGrams), digits: 1)) g of supports"
                if o.supportOnModel > 20 { t += " (\(short(o.supportOnModel, digits: 0)) mm² of them stand on the model)" }
                t += ", \(short(o.contactArea, digits: 0)) mm² on the bed, " + (o.stable ? "steady" : "leans past what it stands on")
                if o.size.z / max(o.baseWidth, 1) > 4 { t += ", tall on a narrow base" }
                if !o.fits { t += ", DOESN'T FIT" } else if o.spin != 0 { t += ", fits when turned \(short(o.spin, digits: 0))° on the bed" }
                return t
            }
            let others = x.options.filter { $0.down != x.now.down }.sorted { Suggestion.cost($0, x, .balanced) < Suggestion.cost($1, x, .balanced) }.prefix(4)
            var lines = ["\(id) \"\(x.name)\": \(short(x.volume / 1000, digits: 1)) cm³, about \(short(x.volume / 1000 * 1.24, digits: 0)) g solid.",
                         "- " + way(x.now, "As it lies now")]
            lines += others.map { "- " + way($0, Suggestion.describe($0.down).title) }
            if x.thinArea > x.area * 0.02 { lines.append("- Has walls thinner than two lines (\(short(2 * workspace.lineWidth)) mm), \(short(x.thinArea / x.area * 100, digits: 0)) % of its surface.") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n") + "\nUse suggest_setups with the user's goal to get complete setups."
    }
    /// The flat faces of these models, with a point on each for `paint` and `lay_flat`.
    private func faces(_ ids: [Int]) async throws -> String {
        guard ids.count <= 5 else { throw Refusal("That's \(ids.count) models. Ask for the faces of up to 5 at a time.") }
        var t: [String] = []
        for m in ids.compactMap({ workspace.scene[$0] }) {
            let (faces, count) = await Task.detached { m.flatFaces() }.value
            t.append("\(m.id) \"\(m.name)\": " + (count == 0 ? "no flat face of 1 mm² or more." : "\(count == 1 ? "1 flat face" : "\(count) flat faces")\(count > faces.count ? ", the \(faces.count) biggest" : ""):"))
            t += faces.map { f in
                func span(_ k: Int) -> String { let (a, b) = (f.bounds.min[k], f.bounds.max[k]); return b - a < 0.005 ? short(a) : "\(short(a)) to \(short(b))" }
                return "- \(short(f.area, digits: 0)) mm², \(Self.way(f.normal)), x \(span(0)), y \(span(1)), z \(span(2)). A point on it: {\"x\": \(short(f.point.x)), \"y\": \(short(f.point.y)), \"z\": \(short(f.point.z))}"
            }
        }
        return t.joined(separator: "\n") + "\nRound sides show up as many narrow faces. Give a point to paint or lay_flat in edit_models. Moving or turning a model changes these."
    }
    /// "faces up", or "faces up and right (x 0.71 y 0 z 0.71)".
    static func way(_ n: SIMD3<Double>) -> String {
        if let f = Facing.allCases.first(where: { simd_dot($0.vector, n) > cos(.pi / 180) }) { return "faces \(f.rawValue)" }
        let near = Facing.allCases.filter { simd_dot($0.vector, n) > 0.2 }.sorted { simd_dot($0.vector, n) > simd_dot($1.vector, n) }.map(\.rawValue)
        return "faces \(near.joined(separator: " and ")) (x \(short(n.x)) y \(short(n.y)) z \(short(n.z)))"
    }
    private func suggest(_ a: Arguments) async throws -> String {
        let goal = Goal(rawValue: try a.choice("goal") ?? "balanced") ?? .balanced
        let list = try await setups.suggest(goal: goal, try ids(a))
        return "Setups for \(goal.rawValue), best first. The user sees them as cards in Strata's window.\n" + list.map(card).joined(separator: "\n")
            + "\nUse apply_setup with a letter, or compare_setups for real print times first."
    }
    private func card(_ s: Suggestion) -> String {
        var t = ["\(s.id). \(s.title)"]
        let support = s.options.values.reduce(0) { $0 + $1.supportVolume }, grams = s.options.values.reduce(0) { $0 + $1.supportGrams }
        t.append("   Settings: " + (s.settings.isEmpty ? "no changes" : s.settings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")) + (support > 30 ? ". Supports about \(short(max(0.1, grams), digits: 1)) g (a guess; compare_setups slices it for the real number)." : "."))
        t += s.reasons.map { "   Why: \($0)" }
        t += s.warnings.map { "   Watch out: \($0)" }
        if let x = setups.trials[s.id] { t.append("   Sliced: " + trial(x)) }
        return t.joined(separator: "\n")
    }
    private func trial(_ x: Trial) -> String {
        let p = app.prices, c = p.cost(grams: x.grams, seconds: x.printTime)
        return "\(duration(x.printTime)), \(short(x.grams, digits: 1)) g of filament\(x.supportGrams >= 0.1 ? " (\(short(x.supportGrams, digits: 1)) g of it supports)" : ""), \(p.text(c.total)), \(x.layers) layers"
            + (x.warnings.isEmpty ? "" : ". Warnings: " + x.warnings.joined(separator: " "))
    }
    private func compare(_ a: Arguments) async throws -> String {
        var ids = try a.texts("setups") ?? setups.list.map(\.id)
        ids = ids.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        guard !ids.isEmpty, ids.count <= 4 else { throw Refusal(ids.isEmpty ? "There are no setups yet. Use suggest_setups first." : "At most 4 setups at a time.") }
        let found = try await setups.compare(ids)
        return "Sliced on the side; the bed didn't change.\n" + found.map { "\($0.id). \(setups[$0.id]?.title ?? ""): " + trial($0) }.joined(separator: "\n") + "\nUse apply_setup with the letter you pick."
    }
    private func applySetup(_ a: Arguments) throws -> String {
        let id = (try a.text("setup") ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        let extra = try parse(try a.changes("changes"), Workspace.settings)
        if let no = extra.keys.sorted().first(where: { id in !usable.contains { $0.id == id } }) { throw Refusal("This engine doesn't have \(no).") }
        try notTooHot(extra)
        try setups.apply(id, extra: extra)
        return "Using setup \(id). One undo takes it all back.\n" + describe() + "\nUse check_print, then slice."
    }

    private func changed() -> String { workspace.changedSettings.map { "\($0.id) \(workspace.value($0.id)!) (was \(workspace.savedValue($0.id)!))\(limited($0.id))" }.joined(separator: ", ") }

    private func calibrate(_ a: Arguments) async throws -> String {
        let w = workspace, kind = try a.choice("kind").flatMap(Calibration.Kind.init(rawValue:))
        func need() throws -> Calibration.Kind { guard let kind else { throw Refusal("Say the kind: temperature, flow, pressure, retraction or speed.") }; return kind }
        func list(_ c: Calibration) -> String { c.values.map(Calibration.label).joined(separator: ", ") + (c.kind.unit.isEmpty ? "" : " " + c.kind.unit) }
        switch try a.choice("action")! {
        case "start":
            let k = try need(), usual = w.suggestedSpan(k)
            let c = try w.start(k, .init(from: try a.number("from") ?? usual.from, to: try a.number("to") ?? usual.to, step: try a.number("step") ?? usual.step))
            kept.remember(c)
            return "On the bed: a \(k.name) test for \(c.material), \(list(c))\(k == .flow ? ", a tile for each" : ", from the bottom up"). Slice it next. \(k == .pressure ? "\(Calibration.advanceNote(w.printer)) " : "")When it's printed: \(k.advice)\n" + describe()
        case "save":
            let k = try need()
            guard let c = kept.test(k) else { throw Refusal("No \(k.name) test was started yet.") }
            guard let v = try a.number("value") else { throw Refusal("Say the value of the best part: \(list(c)). Ask the user which one it is.") }
            let name = try a.text("name")
            if name == nil || name!.localizedCaseInsensitiveCompare(c.material) == .orderedSame { try await agreed("Change the filament “\(c.material)”? \(k.title): \(k.amount(v)), from the test you printed.", yes: "Change it") }
            return try w.save(v, from: c, as: name)
        default:
            let m = w.setup.material
            return (["\(m.name) now: " + Calibration.Kind.allCases.map { "\($0.name) \(w.currently($0))" }.joined(separator: ", ") + "."]
                + kept.tests.map { "Last \($0.kind.name) test, for \($0.material): \(list($0)). \($0.kind.advice)" }).joined(separator: "\n")
        }
    }

    private func profiles(_ a: Arguments) async throws -> String {
        let w = workspace, name = try a.text("name")
        func need() throws -> String { guard let name else { throw Refusal("Say the profile's name. There is: \(w.library.profiles.map(\.name).joined(separator: ", ")).") }; return name }
        let action = try a.choice("action")!
        if a.has("file"), !["export", "import"].contains(action) { throw Refusal("file is for export and import.") }
        switch action {
        case "export":
            let p = try w.library.profile(name ?? w.profile.name)
            let (file, there) = try await place(a, name: p.name + "." + ProfileFile.ending, kind: ProfileFile.ending)
            try Export.write(to: file, replace: there) { try $0.write(contentsOf: ProfileFile(p, w.library).data()) }
            return "Saved \(p.name) as \(file.path)." + (p.name == w.profile.name && w.profileIsChanged ? " The unsaved changes aren't in it." : "")
        case "import":
            guard let path = try a.text("file") else { throw Refusal("import needs file, a full path.") }
            let r = try w.add(ProfileFile.open(try self.file(path)))
            return "Added the profile \(r.profile)." + (r.printer.map { " Its printer \($0) is new here, so the user should check its G-code before printing." } ?? "") + (r.material.map { " Its filament \($0) is new here." } ?? "") + " Switch to it with use."
        case "use":
            try w.use(profile: try need())
            return "Now using \(w.profile.name)." + "\n" + sliceState()
        case "save_new":
            let n = try need()
            if let p = try? w.library.profile(n) { throw Refusal("There's already a profile called \(p.name). Pick another name.") }
            try w.saveProfile(as: n)
            return "Saved as \(w.profile.name)."
        case "save":
            if let name, name.localizedCaseInsensitiveCompare(w.profile.name) != .orderedSame { throw Refusal("save puts the settings in the current profile, \(w.profile.name). Use save_new for another one.") }
            guard w.profileIsChanged else { return "Nothing to save: \(w.profile.name) already has these settings." }
            try await agreed("Change the profile “\(w.profile.name)”? New values: \(changed()).", yes: "Change it")
            try w.saveProfile()
            return "Saved in \(w.profile.name)."
        case "delete":
            let p = try w.library.profile(try need())
            let restore = w.library.origin(profile: p.name) == .changed
            if w.library.origin(profile: p.name) == .builtIn { throw Refusal("\(p.name) comes with Strata, so it can't be deleted.") }
            try await agreed(restore ? "Put the profile “\(p.name)” back to how it came with Strata?" : "Delete the profile “\(p.name)”? This can't be undone.", yes: restore ? "Put it back" : "Delete")
            try w.deleteProfile(p.name)
            return restore ? "\(p.name) is as it came with Strata again." : "Deleted \(p.name)."
        case "delete_filament":
            guard let name else { throw Refusal("Say the filament's name. There is: \(w.library.materials.map(\.name).joined(separator: ", ")).") }
            let m = try w.library.material(name).name, origin = w.library.origin(material: m)
            if origin == .builtIn { throw Refusal("\(m) comes with Strata, so it can't be deleted.") }
            let restore = origin == .changed
            try await agreed(restore ? "Put the filament “\(m)” back to how it came with Strata?" : "Delete the filament “\(m)”? This can't be undone.", yes: restore ? "Put it back" : "Delete")
            try w.deleteMaterial(m)
            return (restore ? "\(m) is as it came with Strata again." : "Deleted \(m).") + " Now using \(w.profile.name) with \(w.setup.material.name).\n" + sliceState()
        default:
            return w.library.profiles.map { p in
                let s = p.settings
                return "\(p.name)\(p.name == w.profile.name ? " (in use\(w.profileIsChanged ? ", with changes" : ""))" : ""): \(p.material), \(s["layerHeight"]!) mm layers, \(s["walls"]!) walls, \(s["infill"]!) % \(s["infillPattern"]!)\(p.note.map { ". \($0)" } ?? "")"
            }.joined(separator: "\n")
        }
    }

    private func printers(_ a: Arguments) async throws -> String {
        let w = workspace, p = try w.library.printer(try a.text("name") ?? w.printer.name)
        func describe(_ p: Printer) -> String {
            var t = ["\(p.name)\(p.name == w.printer.name ? " (in use)" : "")"] + Printer.settings.map { s in
                var unit = ""; if case .number(_, let u) = s.kind { unit = " " + u }
                return "\(s.id) = \(SettingValue.number(p[s.id]!))\(unit) · \(s.label): \(s.help)"
            }
            t.append("heads = \(p.heads) · Nozzles that each have their own filament" + (p.heads > 1 ? ". Sizes: " + p.nozzles.enumerated().map { "nozzle\($0 + 1) = \(short($1)) mm" }.joined(separator: ", ") : ""))
            t += ["start_gcode:"] + p.startGcode + ["end_gcode:"] + p.endGcode
            return t.joined(separator: "\n")
        }
        switch try a.choice("action")! {
        case "show": return describe(p)
        case "use": try w.use(printer: p.name); return "Now using \(p.name).\n" + self.describe()
        case "copy":
            guard let n = try a.text("new_name") else { throw Refusal("copy needs new_name.") }
            if let q = try? w.library.printer(n) { throw Refusal("There's already a printer called \(q.name). Pick another name.") }
            var new = p; new.name = n
            try w.savePrinter(new)
            return "Made \(n), a copy of \(p.name). It's not in use yet."
        case "change":
            var new = p, all = try a.changes("changes"), nozzles: [String] = []
            // heads, and the nozzle size of each one after the first: heads=2, nozzle2=0.6
            func whole(_ name: String, _ value: String) throws -> Int { guard let n = Int(value), (1...16).contains(n) else { throw Refusal("\(name) must be 1 to 16, not \(value).") }; return n }
            for c in all where c.name.lowercased() == "heads" { let n = try whole("heads", c.value); new.nozzles = (0..<n).map(p.nozzle(head:)); nozzles.append("heads \(n) (was \(p.heads))") }
            for c in all where c.name.lowercased().wholeMatch(of: /nozzle\d+/) != nil {
                let i = Int(c.name.dropFirst(6)) ?? 0
                guard (1...new.heads).contains(i) else { throw Refusal("\(p.name) has no head \(i).") }
                guard let v = Double(c.value.replacingOccurrences(of: "mm", with: "").trimmingCharacters(in: .whitespaces)), (0.1...2).contains(v) else { throw Refusal("A nozzle is 0.1 to 2 mm, not \(c.value).") }
                var list = new.nozzles; nozzles.append("nozzle \(i) \(short(v)) mm (was \(short(list[i - 1])))"); list[i - 1] = v; new.nozzles = list
            }
            all.removeAll { $0.name.lowercased() == "heads" || $0.name.lowercased().wholeMatch(of: /nozzle\d+/) != nil }
            let values = try parse(all, Printer.settings)
            for (id, v) in values { if let s = Printer.settings.first(where: { $0.id == id }), let no = s.problem(with: v) { throw Refusal(no) }; if case .number(let n) = v { new[id] = n } }
            try notTooHot(values)
            if let g = try a.texts("start_gcode") { new.startGcode = g }
            if let g = try a.texts("end_gcode") { new.endGcode = g }
            guard new != p else { throw Refusal("That changes nothing.") }
            var what = nozzles + values.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value) (was \(SettingValue.number(p[$0.key]!)))" }
            if new.startGcode != p.startGcode { what.append("new start G-code: \(new.startGcode.joined(separator: " ↵ "))") }
            if new.endGcode != p.endGcode { what.append("new end G-code: \(new.endGcode.joined(separator: " ↵ "))") }
            try await agreed("Change the printer “\(p.name)”? \(what.joined(separator: ", ")).", yes: "Change it")
            try w.savePrinter(new)
            return "Changed.\n" + describe(new)
        case "delete":
            let restore = w.library.origin(printer: p.name) == .changed
            if w.library.origin(printer: p.name) == .builtIn { throw Refusal("\(p.name) comes with Strata, so it can't be deleted.") }
            try await agreed(restore ? "Put the printer “\(p.name)” back to how it came with Strata?" : "Delete the printer “\(p.name)”? This can't be undone.", yes: restore ? "Put it back" : "Delete")
            try w.deletePrinter(p.name)
            return restore ? "\(p.name) is as it came with Strata again." : "Deleted \(p.name)."
        default:
            return w.library.printers.map { "\($0.name)\($0.name == w.printer.name ? " (in use)" : ""): \(short($0.width)) × \(short($0.depth)) × \(short($0.height)) mm, \(short($0.nozzle)) mm nozzle" }.joined(separator: "\n")
        }
    }

    private func agreed(_ question: String, yes: String) async throws {
        let ok = await app.ask(question, yes: yes)
        try Task.checkCancellation()
        guard ok else { throw Refusal("The user didn't agree in Strata's window, so nothing was changed. Ask them what they'd like.") }
    }

    // MARK: slicing

    private func sliceAll() async throws -> String {
        guard slicing.all.count > 0 else { throw Refusal("All plates are empty. Add a model first.") }
        let started = slicing.startAll()
        do { try await slicing.waitForAll(patience) } catch { for p in started { slicing.cancel(on: p) }; throw error }
        return allState() + (slicing.isBusy ? "\nUse get_workspace in a moment to see if the rest is done." : slicing.all.ready.isEmpty ? "" : "\nUse look with sliced and plate to check them, then save_gcode with all.")
    }
    /// Each plate that has models, and the totals.
    private func allState() -> String {
        let a = slicing.all, p = app.prices
        var t = workspace.plates.filter { !$0.scene.models.isEmpty }.map { "\(quoted($0.id).prefix(1).uppercased())\(quoted($0.id).dropFirst()): \(sliceState(on: $0.id))" }
        if !a.ready.isEmpty { t.append("\(a.ready.count) of \(a.count) plates sliced: \(duration(a.printTime)) to print, \(short(a.meters)) m of filament (\(short(a.grams, digits: 1)) g), \(p.text(a.cost(p))) with electricity, all together.") }
        return t.joined(separator: "\n")
    }

    private func saveAll(_ a: Arguments) async throws -> String {
        guard !slicing.isBusy else { throw Refusal("It's still slicing. Use get_workspace to see when it's done.") }
        let all = slicing.all, slices = all.ready.map(\.slice)
        guard !slices.isEmpty else { throw Refusal("No plate has a slice that's up to date. Use slice with all first.") }
        var folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        if let path = try a.text("file") {
            folder = URL(filePath: (path as NSString).expandingTildeInPath).standardizedFileURL
            var isFolder: ObjCBool = false
            guard (path as NSString).expandingTildeInPath.hasPrefix("/"), FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal("There's no folder \"\(path)\". With all, file is the full path of a folder that exists.") }
        }
        let taken = Export.taken(slices, in: folder)
        if !taken.isEmpty { try await agreed("Replace \(taken.count == 1 ? "the file “\(taken[0])”" : "\(taken.count) files (\(taken.joined(separator: ", ")))") in \(folder.path)?", yes: "Replace") }
        let done = await Export.save(slices, pictures: slices.map { app.screenPicture($0) }, in: folder, replace: !taken.isEmpty)
        guard !done.saved.isEmpty else { throw Refusal(done.failed.joined(separator: "\n")) }
        let left = all.failed.map { "\(quoted($0.plate)): \($0.why)" } + all.missing.map { "\(quoted($0)): not sliced, or changed since" } + done.failed
        return "Saved \(done.saved.count == 1 ? "1 file" : "\(done.saved.count) files"):\n" + done.saved.map { "- \(tilde($0.path))" }.joined(separator: "\n") + (left.isEmpty ? "" : "\nNot saved:\n" + left.map { "- \($0)" }.joined(separator: "\n"))
    }

    private func slice() async throws -> String {
        let plate = workspace.plate.id
        if !slicing.isRunning && !slicing.isCurrent { _ = try workspace.job(); slicing.start() }
        do { try await slicing.wait(patience, on: plate) } catch { slicing.cancel(on: plate); throw error }
        if let p = slicing.progress(on: plate) { return "Still slicing, \(Int(p.fraction * 100)) % so far. Use get_workspace in a moment to see if it's done." }
        if let f = slicing.failure(on: plate) { throw Refusal("It couldn't be sliced: \(f)") }
        guard slicing.last(on: plate) != nil, slicing.isCurrent(on: plate) else { throw Refusal("Slicing was stopped in Strata's window, or the bed changed meanwhile.") }
        return sliceState(on: plate) + "\nUse look with sliced to check it, then save_gcode."
    }

    private func save(_ a: Arguments) async throws -> String {
        guard !slicing.isRunning else { throw Refusal("It's still slicing. Use get_workspace to see when it's done.") }
        guard let s = slicing.last else { throw Refusal("Nothing is sliced yet. Use slice first.") }
        guard slicing.isCurrent else { throw Refusal("Something changed since the last slice, so that G-code is out of date. Use slice first.") }
        let plate = workspace.plate.id, (file, there) = try await place(a, name: s.fileName, kind: "gcode")
        try await Export.save(s, picture: app.screenPicture(s), to: file, replace: there)
        return "Saved \(tilde(file.path))\n" + sliceState(on: plate)
    }

    private func saveModels(_ a: Arguments) async throws -> String {
        let full = workspace.plates.filter { !$0.scene.models.isEmpty }, isProject = try a.yesNo("project") ?? false
        guard !full.isEmpty else { throw Refusal("The bed is empty. Add a model first.") }
        if isProject || full.count > 1 && !a.has("plate") {
            if isProject && a.has("plate") { throw Refusal("A project always has every plate. Leave plate out.") }
            let now = workspace.snapshot, n = workspace.plates.count
            let (file, there) = try await place(a, name: Export.projectName(full.flatMap(\.scene.models)), kind: "3mf")
            if isProject { try await Export.save(project: now, to: file, replace: there) } else { try await Export.save(models: now, to: file, replace: there) }
            return "Saved \(tilde(file.path)) with \(isProject ? "\(n == 1 ? "the plate" : "all \(n) plates") and their settings. manage_plates opens it again with open_project." : "\(full.count) plates. The other slicer keeps its own printer, filaments, colors and settings.")"
        }
        guard !workspace.scene.models.isEmpty else { throw Refusal("This plate is empty. Add a model first.") }
        let models = workspace.scene.models
        let (file, there) = try await place(a, name: Export.projectName(models), kind: "3mf")
        try await Export.save(models, to: file, replace: there)
        return "Saved \(tilde(file.path))\n" + lines(models.map(\.id)) + (workspace.heads.count > 1 ? "\n" + headsText() : "")
            + "\nThe other slicer keeps its own printer, filaments, colors and settings: pick them there, with the filaments in the same order as the heads here, then slice there."
    }

    /// With ~ for the home folder, whose name is often the user's. The tools take paths like that too.
    private func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    /// Where to save a file, and whether it replaces one, which the user has agreed to then.
    private func place(_ a: Arguments, name: String, kind: String) async throws -> (file: URL, replaces: Bool) {
        var file = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads").appending(path: name)
        if let path = try a.text("file") {
            let full = (path as NSString).expandingTildeInPath
            guard full.hasPrefix("/") else { throw Refusal("\"\(path)\" isn't a full path. Give one like /Users/me/Downloads/part.\(kind), or leave it out.") }
            file = URL(filePath: full).standardizedFileURL
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), isFolder.boolValue { file.append(path: name) }
            else if file.pathExtension.lowercased() != kind { file.appendPathExtension(kind) }
        }
        let there = FileManager.default.fileExists(atPath: file.path)
        if there { try await agreed("Replace the file “\(file.lastPathComponent)” in \(file.deletingLastPathComponent().path)?", yes: "Replace") }
        return (file, there)
    }

    static func legend(_ c: PathColor) -> String {
        switch c {
        case .type: "Colors: " + Feature.allCases.filter { ![.travel, .other].contains($0) }.map { "\($0.title.lowercased()) \($0.color.name)" }.joined(separator: ", ") + "."
        case .speed: "Colors: blue is slow, red is fast."
        case .flow: "Colors: blue is little plastic per second, red is a lot."
        case .fan: "Colors: blue is no fan, red is full."
        case .layerTime: "Colors: blue layers are quick, red ones take long."
        case .filament: "Colors: each line in its filament's color, as the heads list them."
        }
    }

    /// Whether there's G-code for what's on the bed, and what it says.
    func sliceState(on plate: Int? = nil) -> String {
        let id = plate ?? workspace.plate.id
        if let p = slicing.progress(on: id) { return "Slicing: \(Int(p.fraction * 100)) % so far." }
        if let f = slicing.failure(on: id) { return "The last try to slice failed: \(f)" }
        guard let s = slicing.last(on: id) else { return "Not sliced yet." }
        guard slicing.isCurrent(on: id) else { return "The last slice is out of date, because something changed since. Use slice again." }
        let p = app.prices, c = p.cost(grams: s.grams, seconds: s.printTime)
        return "Sliced, up to date: \(duration(s.printTime)) to print, \(short(s.meters)) m of filament (\(short(s.grams, digits: 1)) g), \(p.text(c.total)) with electricity, \(s.layers.count) layers. "
            + (s.warnings.isEmpty ? "No warnings." : "Warnings:\n" + s.warnings.map { "- " + $0 }.joined(separator: "\n"))
            + (s.shares.isEmpty ? "" : "\nPrinting time by kind of line, without travel: \(TimeShare.text(s.shares)).")
    }

    private func undo(_ a: Arguments) throws -> String {
        let again = try a.yesNo("redo") ?? false, steps = try a.whole("steps") ?? 1
        guard 1...100 ~= steps else { throw Refusal("steps has to be between 1 and 100.") }
        var did: [String] = []
        for _ in 0..<steps { guard let t = again ? workspace.redo() : workspace.undo() else { break }; did.append(t) }
        guard !did.isEmpty else { throw Refusal("There's nothing to \(again ? "redo" : "undo").") }
        return "\(again ? "Did again" : "Took back"): \(did.joined(separator: ", ")).\n" + describe()
    }

    // MARK: words

    func line(_ m: Model) -> String {
        let s = m.size, p = m.position, r = m.rotation, k = m.scale
        var t = "\(m.id) \"\(m.name)\": \(short(s.x)) × \(short(s.y)) × \(short(s.z)) mm (x × y × z), middle at x \(short(p.x)) y \(short(p.y)), \(abs(p.z) < 0.005 ? "on the bed" : "lowest point at z \(short(p.z))")"
        if simd_reduce_max(abs(r)) > 0.01 { t += ", turned x \(short(r.x, digits: 1))° y \(short(r.y, digits: 1))° z \(short(r.z, digits: 1))°" }
        if simd_reduce_max(abs(k - 1)) > 0.0005 { t += k.max() - k.min() < 0.0005 ? ", scaled to \(short(k.x * 100, digits: 1)) %" : ", scaled to \(short(k.x * 100, digits: 1)) × \(short(k.y * 100, digits: 1)) × \(short(k.z * 100, digits: 1)) %" }
        if m.isMirrored { t += ", mirrored" }
        if workspace.heads.count > 1 {
            t += ", head \(m.head + 1)"
            let painted = m.paintedHeights
            if !painted.isEmpty { t += ", painted with head " + painted.map { "\($0.head) (\($0.to - $0.from < 0.005 ? "at z \(short($0.to))" : "z \(short($0.from)) to \(short($0.to))"))" }.joined(separator: ", ") }
        }
        if !m.blockers.isEmpty { t += ", support blockers: " + m.blockerBounds.map { b in "x \(short(b.center.x)) y \(short(b.center.y)) z \(short(b.min.z)), \(short(b.size.x)) × \(short(b.size.y)) × \(short(b.size.z)) mm" }.joined(separator: "; ") }
        for (p, name) in [(m.seam, "seam"), (m.supportPaint, "supports")] { if let p { t += ", \(name) painted: \([(UInt8(1), "here"), (2, "avoid")].filter { p.contains($0.0) }.map(\.1).joined(separator: " and "))" } }
        if !m.enforcers.isEmpty { t += ", support enforcers: " + m.bounds(.enforcer).map { b in "x \(short(b.center.x)) y \(short(b.center.y)) z \(short(b.min.z)), \(short(b.size.x)) × \(short(b.size.y)) × \(short(b.size.z)) mm" }.joined(separator: "; ") }
        if !m.settings.changed.isEmpty { t += ", its own settings: " + m.settings.changed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") }
        if workspace.scene.selection.contains(m.id) { t += ", selected" }
        return t
    }
    /// On whichever plate they are.
    private func lines(_ ids: [Int], on plate: Int? = nil) -> String {
        let home = (plate ?? ids.lazy.compactMap { self.workspace.plate(holding: $0)?.id }.first).flatMap { workspace.plate($0) } ?? workspace.plate
        return (ids.compactMap { home.scene[$0] }.map(line) + [problems(home.scene)]).joined(separator: "\n")
    }
    private func problems(_ scene: Scene? = nil) -> String {
        let p = Workspace.problems(scene ?? workspace.scene, workspace.printer)
        return p.isEmpty ? "No problems." : "Problems:\n" + p.map { "- " + $0.text }.joined(separator: "\n")
    }
    public func describe() -> String {
        let p = workspace.printer, models = workspace.scene.models
        var t = ["Printer: \(p.name). Print area \(short(p.width)) × \(short(p.depth)) mm, \(short(p.height)) mm high.",
                 "\(workspace.plates.count > 1 ? "Plate \(workspace.number(of: workspace.plate.id))'s profile" : "Profile"): \(workspace.profile.name) with \(workspace.setup.material.name), \(short(workspace.setup.material.temp)) °C nozzle, \(short(workspace.setup.material.bedTemp)) °C bed.\(workspace.changedSettings.isEmpty ? "" : " Changed: \(changed()).")"]
        if workspace.plates.count > 1 { t.insert(plateList() + "\nFrom here on, about \(quoted(workspace.plate.id)), the open one:", at: 1) }
        if workspace.heads.count > 1 { t.append(headsText()) }
        if models.isEmpty { t.append(workspace.plates.count > 1 ? "This plate is empty." : "The bed is empty.") } else {
            t.append(models.count == 1 ? "1 model:" : "\(models.count) models:")
            t += models.map(line)
            t.append(problems())
            if !workspace.scene.pauses.isEmpty || !workspace.scene.ranges.isEmpty { t.append(workspace.layerText) }
            t.append(sliceState())
        }
        if let u = workspace.undoTitle { t.append("undo takes back: \(u).") }
        return t.joined(separator: "\n")
    }
}
