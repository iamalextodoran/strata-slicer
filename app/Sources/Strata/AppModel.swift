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
    /// Strata's own chat with Claude, on the user's own key.
    private(set) var chat: Chat!
    var showsChat = false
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
    /// The cut being set up: which way, how far along the model from 0 to 1, and what joins the pieces. nil picks what suits the direction or the size.
    var cutAxis = Axis.z
    var cutPart = 0.5
    var cutConnector: Cut.Connector?
    var cutSize: Double?
    var cutCount = 2
    var cutClearance = 0.15
    var cutKeep = Cut.Keep.both
    var cutFlat = false
    /// Where the connectors would go, or why it can't be cut like that.
    var cutPlan: Result<Cut.Plan, Refusal>?
    private(set) var isCutting = false
    var cut: Cut? {
        guard workspace.selected.count == 1, let b = workspace.selected.first?.bounds else { return nil }
        let a = cutAxis.rawValue
        return Cut(axis: cutAxis, at: ((b.min[a] + b.size[a] * cutPart) * 100).rounded() / 100, connector: cutConnector, size: cutSize, count: cutCount, clearance: cutClearance, keep: cutKeep, flat: cutFlat)
    }
    func cutSelection() {
        guard let cut, let m = workspace.selected.first, !isCutting else { return }
        isCutting = true
        Task {
            defer { isCutting = false }
            do { try await workspace.cut(m.id, cut); tool = nil } catch { fail(error.localizedDescription) }
        }
    }
    /// How big a new support blocker or enforcer is, in mm.
    var blockerSize = 10.0
    /// The brush: which head it paints with, from 0, and how far it reaches, in mm.
    var paintHead = 1
    /// What the brush paints, and with which mark. Colors need several heads.
    enum BrushKind: String, CaseIterable { case color, seam, supports }
    var brushKind = BrushKind.color
    var brushMark = Brush.Mark.here
    var brush: Brush { switch brushKind { case .color: .head(paintHead); case .seam: .seam(brushMark); case .supports: .supports(brushMark) } }
    var brushSize = 3.0
    /// What the support tool puts down.
    var boxKind: SupportBox = .blocker
    /// The settings panel shows the selected models' own settings instead of the print's. Off again when the selection changes.
    var settingsForSelection = false
    /// The model whose name is being typed in the list.
    var renaming: Int?
    /// The plate whose name is being typed.
    var renamingPlate: Int?
    /// Small pictures of the plates, from above. Only made when there are several.
    var plateImages: [Int: CGImage] = [:]
    @ObservationIgnored var plateImagesFor: [Int: PlateImage] = [:]
    @ObservationIgnored var plateRenderer: Renderer?
    @ObservationIgnored var plateDrawing: Task<Void, Never>?
    @ObservationIgnored private var lastSelection: Set<Int> = []
    var showsConnect = false { didSet { if showsConnect, !oldValue { MainWindow.stopTyping() } } }
    /// The welcome, while it shows. See Onboarding.swift.
    var onboarding: Onboarding?
    var tourStop = 0
    /// A printer was clicked in this welcome.
    var choseOnboardingPrinter = false
    /// What opens when the welcome closes.
    var afterOnboarding: AfterOnboarding?
    /// Skip all: once the printer is picked, the welcome closes.
    var skippingOnboarding = false
    var dropping = false
    var isFullScreen = false
    /// Developer menu: the orange frame, with no AI working.
    var showsFrameAnyway = false
    /// What to take away once everything has stopped, on the way out. See Developer.swift.
    @ObservationIgnored var resetting: Reset?
    private(set) var opening = 0
    private(set) var message: (text: String, id: UUID, file: URL?, card: MemoryCard?, isProblem: Bool)?
    private(set) var problems: [Problem] = []
    // MARK: the print

    enum Mode { case prepare, preview, monitor }
    var mode = Mode.prepare { didSet { if mode != oldValue { tool = nil; hoverPart = nil; hoverSide = nil; stopPlaying(); if mode != .preview, viewing != nil { closeGCode() } } } }
    /// The settings as they are now. A copy, so that dragging a model doesn't make the settings panel work.
    private(set) var now: PrintNow
    private(set) var sliceIsCurrent = false
    /// A G-code file that's open to look at, in place of the slice.
    private(set) var viewing: ReadGCode?
    /// What could hurt this printer in it.
    private(set) var viewingReport: GCodeCheck.Report?
    /// The slice in the preview. nil while it shows a file.
    var shownSlice: Sliced? { viewing == nil ? slicing.last : nil }
    /// The lines of the last slice.
    private(set) var drawing: PathDrawing?
    /// Which layers are shown, from 0.
    var layers = 0...0 { didSet { if layers.upperBound != oldValue.upperBound { points = nil }; if !moving { stopPlaying() } } }
    /// Only this many stops of the top layer.
    var points: Int? { didSet { if !moving { stopPlaying() } } }
    /// When the nozzle reaches each point of the last slice, for playing it back. nil until it's worked out.
    private(set) var timeline: Timeline?
    /// Play was pressed before the timeline was worked out.
    @ObservationIgnored private var waitingToPlay = false
    /// Playing the print back in the preview, `playSpeed` times faster than the printer. Any other move through it stops.
    private(set) var playing = false
    var playSpeed = 20.0
    @ObservationIgnored private var moving = false
    @ObservationIgnored private var playTask: Task<Void, Never>?
    var pathColor = PathColor.type
    var hiddenKinds: Set<Feature> = []
    var showsTravel = false
    /// Goes up when the search box should get the keyboard.
    var searches = 0
    enum Dialog { case export, printer, saveProfile, update, licenses, bug, server, calibrate, shortcuts, learn, about, settings }
    var dialog: Dialog? { didSet { if dialog != oldValue { DialogKeys.shared.clear(); if dialog != nil { MainWindow.stopTyping() } }; if dialog != .printer { printerPage = 0 }; if dialog != .about { updater.forgetAnswer() } } }
    /// What the printer window opens on: 1 is the nozzles.
    var printerPage = 0
    let learn = LearnState(), monitor = Monitor()
    /// SD cards and USB sticks that are in the Mac. See Sending.swift.
    var cards: [MemoryCard] = []
    var savingToCard = false
    /// The print on its way to a printer.
    var sending: Sending?
    @ObservationIgnored var sendTask: Task<Void, Never>?
    var editedServer = PrintServer()
    /// The test build never touches the Keychain.
    @ObservationIgnored var testSecrets: [UUID: String] = [:]
    struct Question {
        var text: String, yes: String, who: String, weight: Weight, fromAI: Bool, answer: (Bool) -> Void
        /// The question itself, and the rest of the words.
        var parts: (title: String, rest: String) {
            guard let end = text.range(of: #"\?(?=\s|$)"#, options: .regularExpression) else { return (text, "") }
            return (String(text[..<end.upperBound]), text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
    /// How a yes looks. `careful` doesn't take Return for one, and `destructive` doesn't stand out either.
    enum Weight { case plain, careful, destructive }
    /// Something is over the window, so nothing behind it may change.
    var isCovered: Bool { dialog != nil || question != nil || showsConnect || onboarding != nil }
    var hasEdits: Bool { dialog != nil && DialogKeys.shared.isChanged() }
    /// Asks first when something typed would be lost.
    func closeDialog() {
        MainWindow.stopTyping()                               // a number that's still being typed counts
        DispatchQueue.main.async { [self] in
            guard hasEdits else { dialog = nil; return }
            let open = dialog
            Task { if await ask("Discard your changes?\n\nWhat you changed here isn't saved yet.", yes: "Discard", who: "Strata", .destructive), dialog == open { dialog = nil } }
        }
    }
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
        // The test build never touches the Keychain; window checks give it a pretend Anthropic.
        chat = Chat(keys: Home.isTest ? MemoryKeys() : KeychainKeys()) { [ai] tool, input in await ai!.use(tool, input, as: Chat.name) }
        tools.app = self
        updater.model = self
        workspace.restore(tools.kept)
        camera = framed(Camera(), workspace.scene.models.isEmpty ? nil : workspace.scene.models.map(\.id))
        applyTheme()
        watchProblems(); watchPrint(); watchSlice(); watchKeep(); watchCards(); watchPlates()
        if !library.broken.isEmpty { fail(library.broken.joined(separator: "\n")) }
        // until a printer is picked, the welcome shows; after the first part, from the printer on
        if !saved.pickedPrinter { onboarding = saved.seenTips.contains("welcome") ? .printer : .welcome }
    }

    // MARK: looks

    func applyTheme() { NSApp?.appearance = switch preferences.theme { case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua); case .auto: nil } }
    var isDark: Bool { (NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    func setAI(_ on: Bool) { preferences.aiControl = on; ai.isOn = on }

    var bedBox: Box { Box(min: .zero, max: SIMD3(workspace.printer.width, workspace.printer.depth, 40)) }

    func picture(forAI: Bool = false, painted: LookRequest.Painted? = nil) -> Render.Picture {
        let scene = workspace.scene, p = workspace.printer
        if !forAI, mode == .preview, let v = pathView { return picture(of: v) }
        var h: Handles?
        if !forAI, let tool, tool.hasHandles, !scene.selection.isEmpty { h = Handles(tool: tool, center: scene.bounds(of: scene.selection).center, active: hoverPart) }
        // with several heads, every model shows its filament's color
        let colors = headColors, colored = colors.count > 1
        // while the seam or supports are painted, that's what shows
        let marks: KeyPath<Model, [UInt8]?>? = forAI ? painted.map { $0 == .seam ? \.seam : \.supportPaint } : tool != .paint ? nil : brushKind == .seam ? \.seam : brushKind == .supports ? \.supportPaint : nil
        let r = Render.Picture(bed: SIMD3(p.width, p.depth, p.height), items: scene.models.map { m in
            Render.Picture.Item(id: m.id, mesh: m.mesh, placement: m.placement, selected: painted == nil && scene.selection.contains(m.id), side: !forAI && hoverSide?.model == m.id ? hoverSide?.normal : nil,
                                color: colored && marks == nil ? colors[min(m.head, colors.count - 1)] : nil, paint: marks.map { m[keyPath: $0] } ?? (colored ? m.paint : nil))
        }, look: isDark ? .dark : .light, handles: h, showsSpace: scene.models.contains { let b = $0.bounds; return b.min.min() < -0.01 || b.max.x > p.width + 0.01 || b.max.y > p.depth + 0.01 || b.max.z > p.height + 0.01 })
        var picture = r
        picture.palette = marks == nil ? colors : [RGBA(marks == \.seam ? 0x3B82F6 : 0x30A46C), RGBA(0xE5484D)]
        picture.boxes = scene.models.flatMap { m in
            SupportBox.allCases.flatMap { kind in
                m.placed(kind).map { Render.Picture.Box3(placement: $0.placement, lit: tool == .block && boxKind == kind, color: kind == .blocker ? 0xE5484D : 0x30A46C) }
            }
        }
        if !forAI, tool == .cut, let cut, let b = workspace.selected.first?.bounds {
            func box(_ at: SIMD3<Double>, _ size: SIMD3<Double>, lit: Bool) -> Render.Picture.Box3 { .init(placement: Placement(rows: [size.x, 0, 0, at.x, 0, size.y, 0, at.y, 0, 0, size.z, at.z]), lit: lit, color: 0x3B82F6) }
            var at = b.center, size = b.size + 8
            at[cut.axis.rawValue] = cut.at; size[cut.axis.rawValue] = 0.1
            picture.boxes.append(box(at, size, lit: false))
            if case .success(let p)? = cutPlan {
                for s in p.spots {
                    var c = s, d = SIMD3(repeating: p.size)
                    // pegs reach into the upper piece only
                    d[cut.axis.rawValue] = p.depth * (cut.connector == .pegs ? 1 : 2); c[cut.axis.rawValue] = cut.at + (cut.connector == .pegs ? p.depth / 2 : 0)
                    picture.boxes.append(box(c, d, lit: true))
                }
            }
        }
        return picture
    }

    private var pathView: PathView? {
        drawing.map { PathView(drawing: $0, layers: layers.lowerBound..<layers.upperBound + 1, points: points, color: pathColor, hidden: hiddenKinds, travels: showsTravel, palette: slicedColors) }
    }
    /// The heads' filament colors, as the bed shows them.
    var headColors: [RGBA] { workspace.heads.enumerated().map { i, h in RGBA(hex: h.color) ?? RGBA(hex: Head.standard(i).color)! } }
    /// The same, as they were for the last slice.
    var slicedColors: [RGBA] { (shownSlice?.materials ?? []).enumerated().map { i, m in m.color.flatMap { RGBA(hex: $0) } ?? RGBA(hex: Head.standard(i).color)! } }
    private func picture(of v: PathView) -> Render.Picture {
        let p = shownSlice?.setup.printer ?? workspace.printer
        var r = Render.Picture(bed: SIMD3(p.width, p.depth, p.height), items: (shownSlice?.models ?? []).map { .init(id: $0.id, mesh: $0.mesh, placement: $0.placement) }, look: isDark ? .dark : .light)
        var v = v
        if v.palette.isEmpty { v.palette = slicedColors }
        r.path = v
        return r
    }

    /// Changes that happen together, like while dragging, are looked at once.
    private func watchPrint() {
        withObservationTracking { _ = workspace.scene; _ = workspace.library; _ = slicing.last?.id } onChange: { [weak self] in Task { @MainActor in self?.watchPrint() } }
        let new = PrintNow(workspace)
        if new != now { now = new; if preferences.setup != new.profile { preferences.setup = new.profile } }
        if workspace.scene.selection != lastSelection { lastSelection = workspace.scene.selection; if lastSelection.isEmpty { settingsForSelection = false } }
        guard !workspace.isDragging else { if sliceIsCurrent { sliceIsCurrent = false }; return }
        let current = slicing.isCurrent
        if current != sliceIsCurrent { sliceIsCurrent = current }
        slicing.followNames()
    }

    /// A finished slice opens in the preview, no matter who started it.
    private func watchSlice() {
        withObservationTracking { _ = slicing.last?.id; _ = workspace.plate.id } onChange: { [weak self] in Task { @MainActor in self?.watchSlice() } }
        let moved = drawnPlate != nil && drawnPlate != workspace.plate.id
        drawnPlate = workspace.plate.id
        if moved { leftPlate() }
        if viewing != nil { viewing = nil; viewingReport = nil; clearDrawing() }
        showSlice(moved: moved)
    }
    private func showSlice(moved: Bool) {
        guard let s = slicing.last else { if drawn != nil { clearDrawing(); if mode == .preview { mode = .prepare } }; return }
        guard s.id != drawn else { return }
        if moved { clearDrawing() }                           // never one plate's lines on another
        drawn = s.id; slicedAt = Date()
        Task {
            let device = renderer.device
            let d = await Task.detached(priority: .userInitiated) { PathDrawing(s.result.path, layers: s.layers, device: device) }.value
            guard viewing == nil, slicing.last?.id == s.id, let d else { return }
            let keep = keepLayers
            keepLayers = nil
            stopPlaying()
            stopPlaying(); drawing = d; points = nil; timeline = nil
            Task { let t = await Task.detached(priority: .utility) { Timeline(path: s.result.path, layers: s.layers) }.value; if drawn == s.id { timeline = t; if waitingToPlay { waitingToPlay = false; playing = false; play() } } }
            if let k = keep, d.layers.count > 0 { layers = min(k.lowerBound, d.layers.count - 1)...min(k.upperBound, d.layers.count - 1) } else { layers = 0...d.layers.count - 1; hiddenKinds = [] }
            // several filaments: show which is which, until someone picks other colors; back to kinds of line when there's one again
            let several = s.filaments.count > 1
            if several && !(sawSeveral ?? false) && pathColor == .type { pathColor = .filament }
            if !several && pathColor == .filament { pathColor = .type }
            sawSeveral = several
            // a finished slice opens the preview, another plate doesn't
            if slicing.isCurrent, !moved { mode = .preview }
        }
    }
    /// Shows a G-code file as it would print. Nothing on the bed changes.
    func look(at file: URL) { Task { do { _ = try await show(gcode: file) } catch { fail(error.localizedDescription) } } }
    func show(gcode file: URL) async throws -> (file: ReadGCode, report: GCodeCheck.Report) {
        opening += 1
        defer { opening -= 1 }
        let device = renderer.device, printer = workspace.printer
        let (g, d, t, r) = try await Task.detached(priority: .userInitiated) {
            let g = try ReadGCode.open(file)
            guard let d = PathDrawing(g.path, layers: g.layers, device: device) else { throw Refusal("\(g.name) has no printing in it.") }
            return (g, d, Timeline(path: g.path, layers: g.layers), try GCodeCheck.scan(file, printer))
        }.value
        try Task.checkCancellation()
        stopPlaying()
        viewing = g; viewingReport = r; drawn = nil; drawing = d; points = nil; timeline = t; layers = 0...d.layers.count - 1; hiddenKinds = []
        if pathColor == .filament { pathColor = .type }
        sawSeveral = nil
        mode = .preview
        return (g, r)
    }
    /// Back to what's on the bed.
    func closeGCode() {
        guard viewing != nil else { return }
        viewing = nil; viewingReport = nil
        clearDrawing()
        if mode == .preview { mode = .prepare }
        showSlice(moved: true)
    }
    private func clearDrawing() { stopPlaying(); drawn = nil; drawing = nil; timeline = nil; points = nil }
    /// Another plate is open now, so whatever was about the last one ends.
    private func leftPlate() {
        tool = nil; renaming = nil; renamingPlate = nil; hoverSide = nil; keepLayers = nil
        if setups.shown, !setups.isCurrent { setups.dismiss() }
        if dialog == .export { dialog = nil }
    }
    @ObservationIgnored private var drawnPlate: Int?
    @ObservationIgnored private var drawn: UUID?
    @ObservationIgnored private var sawSeveral: Bool?
    /// After adding a pause in the preview, the next slice shows the same layers.
    @ObservationIgnored private var keepLayers: ClosedRange<Int>?
    /// When the slicer was done, to see how long the preview takes.
    @ObservationIgnored private(set) var slicedAt: Date?

    /// Footprints take a moment for big models, so this waits for the end of a drag.
    /// Keeps a copy of the bed, so it's there again next time.
    private func watchKeep() {
        withObservationTracking { _ = workspace.scene; _ = workspace.isDragging } onChange: { [weak self] in Task { @MainActor in self?.watchKeep() } }
        if !workspace.isDragging { tools.kept.keep(workspace) }
        if project != nil, workspace.isEmpty { project = nil }                 // what comes next is something new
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
        var what = picture(forAI: true, painted: r.painted)
        if r.gcode {
            guard let g = viewing, let d = drawing else { throw Refusal("The preview isn't ready yet.") }
            what = picture(of: PathView(drawing: d, layers: 0..<(r.layer ?? g.layers.count), color: r.color))
        } else if r.sliced {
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
    /// The models with their heads and painting, for another slicer.
    func chooseProjectExport() {
        let models = workspace.plates.flatMap(\.scene.models)
        guard !models.isEmpty else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = Export.projectName(models)
        p.allowedContentTypes = [.init(filenameExtension: "3mf") ?? .data]
        p.canCreateDirectories = true
        p.message = "The models of every plate, with their heads and painting. The other slicer keeps its own printer and settings."
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.exportProject(to: u) } }
    }
    func exportProject(to file: URL) {
        let now = workspace.snapshot
        Task {
            do { try await Export.save(models: now, to: file, replace: true); tell("Saved \(file.lastPathComponent)", show: file) }
            catch { fail(error.localizedDescription) }
        }
    }
    func export(_ s: Sliced, to file: URL) {
        let picture = screenPicture(s)
        Task {
            do { try await Export.save(s, picture: picture, to: file, replace: true); dialog = nil; tell("Saved \(file.lastPathComponent)", show: file) }
            catch { fail(error.localizedDescription) }
        }
    }

    /// Runs something that can be refused, and says why.
    @discardableResult func attempt(_ what: () throws -> Void) -> Bool { do { try what(); return true } catch { fail(error.localizedDescription); return false } }
    func set(_ id: String, _ v: SettingValue) { set([id: v]) }
    /// Several settings as one step.
    func set(_ values: [String: SettingValue]) {
        let ms = scopedModels
        if !ms.isEmpty, values.keys.allSatisfy({ Setting.byID[$0]?.perModel == true }) { attempt { try workspace.setModelSettings(values.mapValues { Optional($0) }, on: ms.map(\.id)) } }
        else { attempt { try workspace.change(values) } }
    }
    /// Back to the profile's value, or for a model, to the print's.
    func resetSetting(_ id: String) {
        let ms = scopedModels
        if !ms.isEmpty { attempt { try workspace.setModelSettings([id: nil], on: ms.map(\.id)) } } else { attempt { try workspace.reset([id]) } }
    }
    /// Everything the selected models have of their own, back to the print's.
    func resetModelSettings() {
        let ms = scopedModels, own = Set(ms.flatMap { $0.settings.changed.keys })
        if !own.isEmpty { attempt { try workspace.setModelSettings(Dictionary(uniqueKeysWithValues: own.map { ($0, SettingValue?.none) }), on: ms.map(\.id)) } }
    }
    /// The selected models, while the settings panel shows their own settings.
    var scopedModels: [Model] { settingsForSelection && mode == .prepare ? workspace.scene.selection.sorted().compactMap { workspace.scene[$0] } : [] }
    /// What the settings panel shows: the print's settings, or the first selected model's, with its own values as the changed ones.
    var shown: PrintNow {
        guard let m = scopedModels.first else { return now }
        var n = now
        n.setup.settings = now.setup.settings.merging(m.settings)
        n.changed = Set(m.settings.changed.keys)
        return n
    }

    /// An AI wants to do something that can't be taken back. No answer in a minute means no.
    func ask(_ text: String, yes: String) async -> Bool { await ask(text, yes: yes, who: nil, ["Delete", "Replace", "Forget"].contains(yes) ? .destructive : .careful) }
    func ask(_ text: String, yes: String, who: String?, _ weight: Weight = .plain) async -> Bool {
        question?.answer(false)
        MainWindow.stopTyping()                               // so nothing typed for something else answers it
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                var open = true
                @MainActor func end(_ v: Bool) { guard open else { return }; open = false; if asking == id { question = nil; asking = nil }; c.resume(returning: v) }
                asking = id
                question = Question(text: text, yes: yes, who: who ?? ai.worker ?? "The AI", weight: weight, fromAI: who == nil, answer: end)
                if Task.isCancelled { end(false) }
                if who == nil { Task { try? await Task.sleep(for: .seconds(60)); end(false) } }
            }
        } onCancel: { Task { @MainActor in if self.asking == id { self.question?.answer(false) } } }
    }
    @ObservationIgnored private var asking: UUID?

    // MARK: playing back

    func togglePlay() { playing ? stopPlaying() : play() }
    func play() {
        guard let d = drawing, mode == .preview, !d.layers.isEmpty else { return }
        guard let t = timeline else { waitingToPlay = true; playing = true; return }
        let top = min(layers.upperBound, d.layers.count - 1)
        var at = t.time(layer: top, points: points ?? d.layers[top].pointCount)
        if at >= t.total - 0.01 { at = 0 }          // from the start again
        playing = true
        playTask?.cancel()
        playTask = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, self.playing, self.mode == .preview else { break }
                let now = ContinuousClock.now, step = now - last
                last = now
                at = min(t.total, at + (Double(step.components.seconds) + Double(step.components.attoseconds) / 1e18) * self.playSpeed)
                let (l, n) = t.position(at: at)
                self.moving = true
                self.layers = (self.layers.count == 1 ? l : min(self.layers.lowerBound, l))...l
                self.points = n >= d.layers[l].pointCount ? nil : n
                self.moving = false
                if at >= t.total { self.playing = false }
            }
        }
    }
    func stopPlaying() { waitingToPlay = false; if playing { playing = false; playTask?.cancel(); playTask = nil } }
    /// Seconds into the print where the preview shows the nozzle, and the whole print.
    var shownTime: (now: Double, total: Double)? {
        guard let t = timeline, let d = drawing, d.layers.indices.contains(layers.upperBound) else { return nil }
        return (t.time(layer: layers.upperBound, points: points ?? d.layers[layers.upperBound].pointCount), t.total)
    }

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
        Task { do { try await setups.suggest(goal: goal ?? setups.goal) } catch { fail(error.localizedDescription) } }
    }
    func use(_ id: String) { if attempt({ try setups.apply(id) }) { tell("Using setup \(id). ⌘Z takes it back.") } }

    func perform(_ a: Action, on ids: [Int]? = nil) { do { try workspace.perform(a, on: ids) } catch { fail(error.localizedDescription) } }
    /// Menus and shortcuts only work on what's picked, so a slip of the finger can't change something else.
    func performOnSelection(_ a: Action) { if mode == .prepare, a.kind == .arrange || !workspace.scene.selection.isEmpty { perform(a) } }
    func undo() { workspace.undo() }
    func redo() { workspace.redo() }
    func toggle(_ t: Tool) {
        mode = .prepare; tool = tool == t ? nil : t
        if tool == .paint {
            if workspace.heads.count < 2, brushKind == .color { brushKind = .seam }
            paintHead = min(max(paintHead, 0), workspace.heads.count - 1)
        }
    }

    func open(_ files: [URL]) {
        for f in files where f.pathExtension.lowercased() == ProfileFile.ending { addProfile(from: f) }
        if let g = files.first(where: { ReadGCode.kinds.contains($0.pathExtension.lowercased()) }) { look(at: g) }
        let files = files.filter { ModelFile.kinds.contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else { return }
        opening += 1
        let plate = workspace.plate.id
        Task {
            // One broken file doesn't keep the others from opening.
            var opened: [ModelFile.Opened] = [], wrong: [String] = []
            for f in files {
                do { let read = try await ToolRunner.read(f); opened.append(read); tools.kept.remember(f, read) } catch { wrong.append(error.localizedDescription) }
            }
            opening -= 1
            // one project takes the place of what's here. Together with other files, its models are added like theirs.
            if files.count == 1, let p = opened.first?.project { return open(p, from: files[0]) }
            await place(opened, wrong, on: plate)
        }
    }
    /// Counts up when recent files are taken off the list, so the start card shows it.
    private(set) var recentsCleared = 0
    func forget(_ r: Kept.Recent) { tools.kept.forget(r.path); recentsCleared += 1 }
    func forgetRecents() { tools.kept.forgetAll(); recentsCleared += 1 }
    func askToForgetRecents() {
        let n = tools.kept.recents.count
        Task {
            guard await ask("Clear \(n == 1 ? "the recent file" : "all \(n) recent files")?\n\nStrata's own copies are deleted. Your files stay where they are.", yes: "Clear all", who: "Strata", .destructive) else { return }
            forgetRecents()
        }
    }
    func open(_ r: Kept.Recent) {
        if r.isProject == true {
            if FileManager.default.fileExists(atPath: r.path) { return open([URL(filePath: r.path)]) }
            tell("\(r.name) isn't there anymore. These are its models, without the settings.")
        }
        do { let opened = try tools.kept.open(r), plate = workspace.plate.id; Task { await place([opened], [], on: plate) } } catch { fail(error.localizedDescription) }
    }
    private func place(_ files: [ModelFile.Opened], _ wrong: [String], on plate: Int) async {
        var wrong = wrong
        let wasEmpty = workspace.plate(plate)?.scene.models.isEmpty ?? true
        var ids: [Int] = []
        do {
            let placed = try await tools.place(files, on: plate) { q, yes in await self.ask(q, yes: yes, who: "Strata") }
            ids = placed.ids; wrong += placed.notes
        } catch { wrong.append(error.localizedDescription) }
        if !files.isEmpty { mode = .prepare }
        if wasEmpty && !files.isEmpty && workspace.plate.id == plate { fit() }
        if !wrong.isEmpty { fail(wrong.joined(separator: "\n")) }
        offerSimpler(ids)
        if !ids.isEmpty { hint(.tools) }
    }

    /// Files with millions of triangles slice and draw slowly, and printers can't show that much detail anyway.
    static let manyTriangles = 1_000_000, simplerTriangles = 400_000
    private func offerSimpler(_ ids: [Int]) {
        let big = ids.compactMap { workspace.model($0) }.filter { $0.mesh.triangleCount > Self.manyTriangles }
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
        do { try await workspace.simplify(id, to: n) } catch { fail(error.localizedDescription) }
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
                    let opened = try await ToolRunner.read(f), read = opened.models
                    guard read.count == 1 else { throw Refusal("\(f.lastPathComponent) has \(read.count) models. Pick a file with one.") }
                    try self.workspace.replace(m.id, with: read[0].mesh, name: read[0].name)
                    self.tools.kept.remember(f, opened)
                } catch { self.fail(error.localizedDescription) }
            }
        }
    }

    /// A pause or filament change before the top layer shown, sliced again right away.
    func pause(_ kind: Pause.Kind) {
        guard let s = shownSlice, sliceIsCurrent, let d = drawing else { return }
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
        guard let s = shownSlice else { return nil }
        return workspace.scene.pauses.first { Workspace.layer(of: $0, in: s.layers) == layer }
    }
    func chooseFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = FileKinds.openable
        p.message = "Pick STL, 3MF, OBJ or STEP files, a project, G-code to look at, or a profile"
        p.begin { [weak self] r in if r == .OK { self?.open(p.urls) } }
    }

    /// Something went wrong: it stays until it's closed, or something newer comes.
    func fail(_ text: String) { tell(text, isProblem: true) }
    func tell(_ text: String, show file: URL? = nil, card: MemoryCard? = nil, isProblem: Bool = false, stays: Bool = false) {
        let id = UUID()
        message = (text, id, file, card, isProblem)
        AccessibilityNotification.Announcement(text).post()
        if isProblem || stays { return }
        Task { try? await Task.sleep(for: .seconds(card != nil ? 12 : max(4, Double(text.count) / 14))); if message?.id == id { message = nil } }
    }
    func dismissMessage() { message = nil }

    // MARK: tips

    private(set) var tip: Tip?
    /// The pointer is over the tip, so it stays.
    var tipHeld = false
    /// Off in the test build unless a check turns them on, so they don't get in the way of its clicks.
    var tipsOn = !Home.isTest
    /// Shows a tip the first time it's useful, unless another one is showing.
    func hint(_ t: Tip) {
        guard tipsOn, onboarding == nil, tip == nil, !preferences.seenTips.contains(t.rawValue) else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            guard tip == nil, !preferences.seenTips.contains(t.rawValue) else { return }
            tip = t
            preferences.seenTips.append(t.rawValue)
            var left = t.seconds
            while left > 0 { try? await Task.sleep(for: .seconds(0.5)); if !tipHeld { left -= 0.5 } }
            if tip == t { tip = nil }
        }
    }
    func dismissTip() { tip = nil; tipHeld = false }
    func showTipsAgain() { preferences.seenTips = []; tell("Tips will show again as you go.") }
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
