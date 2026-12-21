import AppKit
import EngineKit
import Observation
import Render
import StrataCore

/// What the window shows and does. Everything that changes models goes through the workspace, the same way an AI does it.
@MainActor @Observable
final class AppModel: AppSide {
    let workspace: Workspace
    let slicing: Slicing
    let tools: ToolRunner
    let updater = Updater()
    private(set) var ai: AIControl!
    let renderer: Renderer
    var preferences: Preferences { didSet { if preferences != oldValue { try? preferences.save(); applyTheme() } } }

    var camera = Camera()
    /// The handles and panel that are open.
    var tool: Tool? { didSet { if tool != oldValue { hoverPart = nil; hoverSide = nil } } }
    var hoverPart: Handles.Part?
    /// The side of a model that would go down, while Lay Flat is on.
    var hoverSide: (model: Int, normal: SIMD3<Double>)?
    /// "+12 mm" next to the pointer while dragging.
    var dragLabel: (text: String, at: CGPoint)?
    var keepProportions = true
    /// How big a new support blocker is, in mm.
    var blockerSize = 10.0
    var showsConnect = false
    var dropping = false
    private(set) var opening = 0
    private(set) var message: (text: String, id: UUID, file: URL?)?
    private(set) var problems: [Problem] = []
    // MARK: the print

    enum Mode { case prepare, preview }
    var mode = Mode.prepare { didSet { if mode != oldValue { tool = nil; hoverPart = nil; hoverSide = nil } } }
    /// The settings as they are now. A copy, so that dragging a model doesn't make the settings panel work.
    private(set) var now: PrintNow
    private(set) var sliceIsCurrent = false
    /// The lines of the last slice.
    private(set) var drawing: PathDrawing?
    /// Which layers are shown, from 0.
    var layers = 0...0 { didSet { if layers.upperBound != oldValue.upperBound { points = nil } } }
    /// Only this many stops of the top layer.
    var points: Int?
    var pathColor = PathColor.type
    var hiddenKinds: Set<Feature> = []
    var showsTravel = false
    /// Goes up when the search box should get the keyboard.
    var searches = 0
    enum Dialog { case export, printer, saveProfile, update, licenses, bug }
    var dialog: Dialog?
    struct Question { var text: String, yes: String, who: String, answer: (Bool) -> Void }
    private(set) var question: Question?

    /// The size of the 3D view, in points.
    var viewSize = CGSize(width: 1200, height: 800)
    /// The 3D view moves there smoothly.
    @ObservationIgnored var fly: ((Camera) -> Void)?

    init() throws {
        let saved = Preferences.load()
        preferences = saved
        let library = try Library.load()
        workspace = Workspace(library: library, setup: saved.setup)
        slicing = Slicing(workspace, engine: ProcessEngine(executable: EngineLocation.find()))
        now = PrintNow(workspace)
        renderer = try Renderer()
        tools = ToolRunner(workspace, slicing)
        ai = AIControl(tools, isOn: saved.aiControl)
        tools.app = self
        updater.model = self
        workspace.restore(tools.kept)
        camera = framed(Camera(), workspace.scene.models.isEmpty ? nil : workspace.scene.models.map(\.id))
        applyTheme()
        watchProblems(); watchPrint(); watchSlice(); watchKeep()
        if !library.broken.isEmpty { tell(library.broken.joined(separator: "\n")) }
    }

    // MARK: looks

    func applyTheme() { NSApp?.appearance = switch preferences.theme { case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua); case .auto: nil } }
    var isDark: Bool { (NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    func setAI(_ on: Bool) { preferences.aiControl = on; ai.isOn = on }

    var bedBox: Box { Box(min: .zero, max: SIMD3(workspace.printer.width, workspace.printer.depth, 40)) }

    func picture(forAI: Bool = false) -> Render.Picture {
        let scene = workspace.scene, p = workspace.printer
        if !forAI, mode == .preview, let v = pathView { return picture(of: v) }
        var h: Handles?
        if !forAI, let tool, tool.hasHandles, !scene.selection.isEmpty { h = Handles(tool: tool, center: scene.bounds(of: scene.selection).center, active: hoverPart) }
        let r = Render.Picture(bed: SIMD3(p.width, p.depth, p.height), items: scene.models.map { m in
            Render.Picture.Item(id: m.id, mesh: m.mesh, placement: m.placement, selected: scene.selection.contains(m.id), side: !forAI && hoverSide?.model == m.id ? hoverSide?.normal : nil)
        }, look: isDark ? .dark : .light, handles: h, showsSpace: scene.models.contains { let b = $0.bounds; return b.min.min() < -0.01 || b.max.x > p.width + 0.01 || b.max.y > p.depth + 0.01 || b.max.z > p.height + 0.01 })
        var picture = r
        picture.boxes = scene.models.flatMap { m in m.placedBlockers.map { Render.Picture.Box3(placement: $0.placement, lit: tool == .block) } }
        return picture
    }

    private var pathView: PathView? {
        drawing.map { PathView(drawing: $0, layers: layers.lowerBound..<layers.upperBound + 1, points: points, color: pathColor, hidden: hiddenKinds, travels: showsTravel) }
    }
    private func picture(of v: PathView) -> Render.Picture {
        let p = slicing.last?.setup.printer ?? workspace.printer
        var r = Render.Picture(bed: SIMD3(p.width, p.depth, p.height), items: (slicing.last?.models ?? []).map { .init(id: $0.id, mesh: $0.mesh, placement: $0.placement) }, look: isDark ? .dark : .light)
        r.path = v
        return r
    }

    /// Changes that happen together, like while dragging, are looked at once.
    private func watchPrint() {
        withObservationTracking { _ = workspace.scene; _ = workspace.library; _ = slicing.last?.id } onChange: { [weak self] in Task { @MainActor in self?.watchPrint() } }
        let new = PrintNow(workspace)
        if new != now { now = new; if preferences.setup != new.profile { preferences.setup = new.profile } }
        guard !workspace.isDragging else { if sliceIsCurrent { sliceIsCurrent = false }; return }
        let current = slicing.isCurrent
        if current != sliceIsCurrent { sliceIsCurrent = current }
    }

    /// A finished slice opens in the preview, no matter who started it.
    private func watchSlice() {
        withObservationTracking { _ = slicing.last?.id } onChange: { [weak self] in Task { @MainActor in self?.watchSlice() } }
        guard let s = slicing.last, s.id != drawn else { return }
        drawn = s.id; slicedAt = Date()
        Task {
            let device = renderer.device
            let d = await Task.detached(priority: .userInitiated) { PathDrawing(s.result.path, layers: s.layers, device: device) }.value
            guard slicing.last?.id == s.id, let d else { return }
            let keep = keepLayers
            keepLayers = nil
            drawing = d; points = nil
            if let k = keep, d.layers.count > 0 { layers = min(k.lowerBound, d.layers.count - 1)...min(k.upperBound, d.layers.count - 1) } else { layers = 0...d.layers.count - 1; hiddenKinds = [] }
            if slicing.isCurrent { mode = .preview }
        }
    }
    @ObservationIgnored private var drawn: UUID?
    /// After adding a pause in the preview, the next slice shows the same layers.
    @ObservationIgnored private var keepLayers: ClosedRange<Int>?
    /// When the slicer was done, to see how long the preview takes.
    @ObservationIgnored private(set) var slicedAt: Date?

    /// Footprints take a moment for big models, so this waits for the end of a drag.
    /// Keeps a copy of the bed, so it's there again next time.
    private func watchKeep() {
        withObservationTracking { _ = workspace.scene; _ = workspace.isDragging } onChange: { [weak self] in Task { @MainActor in self?.watchKeep() } }
        if !workspace.isDragging { tools.kept.keep(workspace.scene) }
    }

    private func watchProblems() {
        withObservationTracking { _ = workspace.scene; _ = workspace.isDragging } onChange: { [weak self] in
            Task { @MainActor in self?.watchProblems() }
        }
        guard !workspace.isDragging else { return }
        let now = workspace.problems
        if now != problems { problems = now }
    }

    // MARK: the camera

    /// The same direction, with everything (or these models) in the picture.
    private func framed(_ c: Camera, _ ids: [Int]?, aspect: Double? = nil) -> Camera {
        var c = c, box = ids.map { workspace.scene.bounds(of: $0) } ?? bedBox
        if ids == nil { let all = workspace.scene.bounds(of: workspace.scene.models.map(\.id)); if !all.isEmpty { box.add(all.min); box.add(all.max) } }
        c.fit(box, aspect: aspect ?? viewSize.width / max(1, viewSize.height), margin: ids == nil ? 1.1 : 1.5)
        return c
    }
    func show(_ p: Camera.Preset) { var c = camera; (c.turn, c.tilt) = p.angles; fly?(framed(c, nil)) }
    func fit(_ ids: [Int]? = nil) { fly?(framed(camera, ids)) }

    func snapshot(_ r: LookRequest) throws -> Snapshot {
        let width = 1024, height = 768
        var c = camera
        if r.view == "current" && r.models.isEmpty && r.zoom == 1 {
            // exactly the user's view
        } else {
            if let v = r.view.flatMap(Camera.Preset.init(rawValue:)) { (c.turn, c.tilt) = v.angles }
            if let t = r.turn { c.turn = t }
            if let t = r.tilt { c.tilt = t }
            c = framed(c, r.models.isEmpty ? nil : r.models, aspect: Double(width) / Double(height))
            c.distance = max(5, c.distance / r.zoom)
        }
        var what = picture(forAI: true)
        if r.sliced {
            guard let s = slicing.last, let d = drawing?.path === s.result.path ? drawing : PathDrawing(s.result.path, layers: s.layers, device: renderer.device) else { throw Refusal("The preview isn't ready yet.") }
            what = picture(of: PathView(drawing: d, layers: 0..<(r.layer ?? s.layers.count), color: r.color))
        }
        guard let pixels = renderer.image(what, c, width: width, height: height), let png = PNG.encode(pixels, width, height) else { throw Refusal("The picture couldn't be drawn.") }
        return Snapshot(png: png, turn: c.turn, tilt: c.tilt)
    }

    /// What the printer shows next to the file name: the models alone, on the color of its screen.
    func screenPixels(_ s: Sliced, size: Int = ScreenPicture.size) -> CGImage? {
        var p = Render.Picture(bed: SIMD3(s.setup.printer.width, s.setup.printer.depth, s.setup.printer.height), items: s.models.map { .init(id: $0.id, mesh: $0.mesh, placement: $0.placement, selected: true) }, look: .dark), c = Camera()
        p.plain = RGBA(0x1C1C1E)
        c.fit(s.bounds, aspect: 1, margin: 1.15)
        return renderer.image(p, c, width: size, height: size).flatMap { PNG.image($0, size, size) }
    }
    func screenPicture(_ s: Sliced) -> Data? { screenPixels(s).flatMap(ScreenPicture.jpeg) }
    var prices: Prices { preferences.prices }

    // MARK: slicing and saving

    func slice() {
        guard !workspace.scene.models.isEmpty else { return }
        slicing.start()
    }
    func showExport() { if sliceIsCurrent, !slicing.isRunning { dialog = .export } }
    func chooseExport() {
        guard let s = slicing.last, slicing.isCurrent else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = s.fileName
        p.allowedContentTypes = [.init(filenameExtension: "gcode") ?? .data]
        p.canCreateDirectories = true
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.export(s, to: u) } }          // the panel has asked about replacing
    }
    func export(_ s: Sliced, to file: URL) {
        let picture = screenPicture(s)
        Task {
            do { try await Export.save(s, picture: picture, to: file, replace: true); dialog = nil; tell("Saved \(file.lastPathComponent)", show: file) }
            catch { tell(error.localizedDescription) }
        }
    }

    /// Runs something that can be refused, and says why.
    @discardableResult func attempt(_ what: () throws -> Void) -> Bool { do { try what(); return true } catch { tell(error.localizedDescription); return false } }
    func set(_ id: String, _ v: SettingValue) { attempt { try workspace.change([id: v]) } }

    /// An AI wants to do something that can't be taken back. No answer in a minute means no.
    func ask(_ text: String, yes: String) async -> Bool { await ask(text, yes: yes, who: nil) }
    func ask(_ text: String, yes: String, who: String?) async -> Bool {
        question?.answer(false)
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                var open = true
                @MainActor func end(_ v: Bool) { guard open else { return }; open = false; if asking == id { question = nil; asking = nil }; c.resume(returning: v) }
                asking = id
                question = Question(text: text, yes: yes, who: who ?? ai.worker ?? "The AI", answer: end)
                if Task.isCancelled { end(false) }
                Task { try? await Task.sleep(for: .seconds(60)); end(false) }
            }
        } onCancel: { Task { @MainActor in if self.asking == id { self.question?.answer(false) } } }
    }
    @ObservationIgnored private var asking: UUID?

    /// One layer up or down, or ten.
    func step(layers n: Int) {
        guard let last = drawing.map({ $0.layers.count - 1 }) else { return }
        let single = layers.count == 1 && last > 0, hi = max(0, min(last, layers.upperBound + n))
        layers = (single ? hi : min(layers.lowerBound, hi))...hi
    }
    func step(points n: Int) {
        guard let d = drawing else { return }
        let count = d.layers[layers.upperBound].pointCount, p = max(1, min(count, (points ?? count) + n))
        points = p == count ? nil : p
    }

    // MARK: doing things

    // MARK: setups

    var setups: Setups { tools.setups }
    /// Measures what's on the bed and shows ranked setups, then slices each on the side for the numbers. No AI needed.
    func suggest(_ goal: Goal? = nil) {
        guard !workspace.scene.models.isEmpty else { return }
        mode = .prepare; tool = nil
        Task { do { try await setups.suggest(goal: goal ?? setups.goal) } catch { tell(error.localizedDescription) } }
    }
    func use(_ id: String) { if attempt({ try setups.apply(id) }) { tell("Using setup \(id). ⌘Z takes it back.") } }

    func perform(_ a: Action, on ids: [Int]? = nil) { do { try workspace.perform(a, on: ids) } catch { tell(error.localizedDescription) } }
    /// Menus and shortcuts only work on what's picked, so a slip of the finger can't change something else.
    func performOnSelection(_ a: Action) { if mode == .prepare, a.kind == .arrange || !workspace.scene.selection.isEmpty { perform(a) } }
    func undo() { workspace.undo() }
    func redo() { workspace.redo() }
    func toggle(_ t: Tool) { mode = .prepare; tool = tool == t ? nil : t }

    func open(_ files: [URL]) {
        guard !files.isEmpty else { return }
        opening += 1
        Task {
            defer { opening -= 1 }
            // One broken file doesn't keep the others from opening.
            var models: [(name: String, mesh: Mesh)] = [], wrong: [String] = []
            for f in files {
                do { let read = try await ToolRunner.read([f]); models += read; tools.kept.remember(f, read) } catch { wrong.append(error.localizedDescription) }
            }
            place(models, wrong)
        }
    }
    func open(_ r: Kept.Recent) {
        do { place(try tools.kept.open(r), []) } catch { tell(error.localizedDescription) }
    }
    private func place(_ models: [(name: String, mesh: Mesh)], _ wrong: [String]) {
        var wrong = wrong
        let wasEmpty = workspace.scene.models.isEmpty
        var ids: [Int] = []
        do { ids = try workspace.add(models) } catch { wrong.append(error.localizedDescription) }
        if !models.isEmpty { mode = .prepare }
        if wasEmpty && !models.isEmpty { fit() }
        if !wrong.isEmpty { tell(wrong.joined(separator: "\n")) }
        offerSimpler(ids)
    }

    /// Files with millions of triangles slice and draw slowly, and printers can't show that much detail anyway.
    static let manyTriangles = 1_000_000, simplerTriangles = 400_000
    private func offerSimpler(_ ids: [Int]) {
        let big = ids.compactMap { workspace.scene[$0] }.filter { $0.mesh.triangleCount > Self.manyTriangles }
        guard !big.isEmpty else { return }
        Task {
            let names = big.count == 1 ? big[0].name : "\(big.count) models"
            let n = big.reduce(0) { $0 + $1.mesh.triangleCount }
            guard await ask("\(names) \(big.count == 1 ? "has" : "have") \(n.formatted()) triangles. Simplify to \(Self.simplerTriangles.formatted()) each? They slice and draw faster, and the shape stays within a few hundredths of a millimeter.", yes: "Simplify", who: "Strata") else { return }
            for m in big { await simplify(m.id, to: Self.simplerTriangles) }
        }
    }
    func simplify(_ id: Int, to n: Int) async {
        simplifying += 1
        defer { simplifying -= 1 }
        do { try await workspace.simplify(id, to: n) } catch { tell(error.localizedDescription) }
    }
    private(set) var simplifying = 0
    /// Halves the triangles of the selected models.
    func simplifySelection() {
        for m in workspace.selected where m.mesh.triangleCount > 200 { Task { await simplify(m.id, to: m.mesh.triangleCount / 2) } }
    }
    func mergeSelection() { attempt { try workspace.merge(workspace.scene.selection.sorted()) } }
    func splitSelection() { attempt { for m in workspace.selected { try workspace.split(m.id) } } }
    func chooseReplacement() {
        guard workspace.selected.count == 1, let m = workspace.selected.first else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = FileKinds.types
        p.message = "Pick the new version of \(m.name)"
        p.begin { [weak self] r in
            guard r == .OK, let f = p.url, let self else { return }
            Task {
                do {
                    let read = try await ToolRunner.read([f])
                    guard read.count == 1 else { throw Refusal("\(f.lastPathComponent) has \(read.count) models. Pick a file with one.") }
                    try self.workspace.replace(m.id, with: read[0].mesh, name: read[0].name)
                    self.tools.kept.remember(f, read)
                } catch { self.tell(error.localizedDescription) }
            }
        }
    }

    /// A pause or filament change before the top layer shown, sliced again right away.
    func pause(_ kind: Pause.Kind) {
        guard let s = slicing.last, sliceIsCurrent, let d = drawing else { return }
        let top = min(layers.upperBound, d.layers.count - 1) + 1
        if let p = pause(before: top) {
            attempt { try workspace.removePause(near: p.z) }
        } else {
            guard attempt({ try workspace.addPause(z: try Workspace.z(beforeLayer: top, in: s.layers), kind: kind) }) else { return }
        }
        keepLayers = layers
        slice()
    }
    /// The pause that happens before this layer of the last slice (from 1).
    func pause(before layer: Int) -> Pause? {
        guard let s = slicing.last else { return nil }
        return workspace.scene.pauses.first { Workspace.layer(of: $0, in: s.layers) == layer }
    }
    func chooseFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = FileKinds.types
        p.message = "Pick STL, 3MF or OBJ files"
        p.begin { [weak self] r in if r == .OK { self?.open(p.urls) } }
    }

    func tell(_ text: String, show file: URL? = nil) {
        let id = UUID()
        message = (text, id, file)
        Task { try? await Task.sleep(for: .seconds(max(4, Double(text.count) / 14))); if message?.id == id { message = nil } }
    }
    func dismissMessage() { message = nil }
}

/// How the print is set up, for the settings panel.
struct PrintNow: Equatable {
    var profile: Profile, setup: Library.Setup
    /// The ones that aren't as the profile has them.
    var changed: Set<String>, isChanged: Bool
    var profiles: [String], materials: [String], printers: [String], origin: Library.Origin

    @MainActor init(_ w: Workspace) {
        profile = w.profile; setup = w.setup; changed = Set(w.changedSettings.map(\.id)); isChanged = w.profileIsChanged
        profiles = w.library.profiles.map(\.name); materials = w.library.materials.map(\.name); printers = w.library.printers.map(\.name); origin = w.library.origin(profile: w.profile.name)
    }
    subscript(_ id: String) -> SettingValue { setup.settings[id] ?? setup.material[id].map { .number($0) } ?? .number(0) }
    func number(_ id: String) -> Double { if case .number(let v) = self[id] { v } else { 0 } }
    func isOn(_ id: String) -> Bool { self[id] == .toggle(true) }
    func choice(_ id: String) -> String { if case .choice(let v) = self[id] { v } else { "" } }
}
