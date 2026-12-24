import Render
import StrataCore
import SwiftUI

/// The space between everything that floats over the bed, and to its edges.
enum Floating {
    static let gap: CGFloat = 12, side: CGFloat = 244
    /// Past what's at the edges: the tools, the panels on the right, the view buttons.
    static let pastTools: CGFloat = gap + 42 + gap, pastSide: CGFloat = gap + side + gap, pastViews: CGFloat = gap + 178 + gap, aboveViews: CGFloat = gap + 34 + gap
}

struct MainView: View {
    let model: AppModel
    var body: some View {
        let watching = model.mode == .monitor, dock = model.preferences.showsSettings && !watching ? SettingsPanel.width : 0, side = model.showsChat ? ChatPanel.width : 0
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                SceneRepresentable(model: model).padding(.top, TopBar.height).padding(.leading, dock).padding(.trailing, side)
                if watching { MonitorView(model: model).padding(.top, TopBar.height).padding(.trailing, side).transition(.opacity) } else { overlays.padding(.top, TopBar.height).padding(.leading, dock).padding(.trailing, side) }
                if dock > 0 { HStack(spacing: 0) { SettingsPanel(model: model).tourSpot(.settings); Spacer(minLength: 0) }.padding(.top, TopBar.height).transition(.move(edge: .leading)) }
                if model.showsChat { HStack(spacing: 0) { Spacer(minLength: 0); ChatPanel(model: model) }.padding(.top, TopBar.height).transition(.move(edge: .trailing)) }
                TopBar(model: model)
            }
            .environment(\.isBehind, model.isCovered).accessibilityHidden(model.isCovered)
            // the welcome goes over the window, and points at parts of it
            .overlayPreferenceValue(TourSpots.self) { spots in GeometryReader { g in OnboardingView(model: model, spots: spots.mapValues { g[$0] }, size: g.size) }.environment(\.isBehind, model.dialog != nil || model.question != nil || model.showsConnect) }
            if let name = model.ai.worker { WorkingFrame().accessibilityLabel("\(name) is working") } else if model.showsFrameAnyway { WorkingFrame().accessibilityHidden(true) }
            Dialogs(model: model)
            if model.showsConnect { ConnectView(model: model).environment(\.isBehind, model.question != nil) }
            DropdownLayer()
        }
        .background(Color.surface).foregroundStyle(Color.fg).font(.system(size: 13)).ignoresSafeArea()
        .animation(.snappy, value: model.mode == .monitor).animation(.snappy, value: model.tool).animation(.snappy, value: model.showsConnect).animation(.snappy, value: model.showsChat).animation(.snappy, value: model.preferences.showsSettings).animation(.snappy, value: model.ai.worker).animation(.snappy, value: model.message?.id).animation(.snappy, value: model.dialog).animation(.snappy, value: model.setups.shown).animation(.snappy, value: model.isFullScreen).animation(.easeOut(duration: 0.25), value: model.onboarding == nil)
    }

    private var overlays: some View {
        let preview = model.mode == .preview && model.drawing != nil
        // Takes exactly the room it gets, so nothing in it can make the window's content wider than the window.
        return GeometryReader { g in
        // With both side panels open, the bar goes above the view buttons and gets shorter.
        let narrow = g.size.width < 880
        ZStack {
            if model.workspace.scene.models.isEmpty, model.onboarding == nil, !preview { EmptyHint(model: model) }
            if model.dropping { DropHint() }
            VStack(spacing: 0) { VStack(spacing: Floating.gap) { PlateStrip(model: model); StatusPills(model: model) }; Spacer() }.padding(.top, Floating.gap).padding(.leading, preview ? Floating.gap : Floating.pastTools).padding(.trailing, Floating.pastSide)
            if !preview { HStack { ToolRail(model: model).tourSpot(.tools); Spacer() }.padding(.leading, Floating.gap) }
            if preview {
                // the colors and the layer bar stay at the edge, out of the way of the print
                VStack(alignment: .trailing, spacing: Floating.gap) {
                    HStack(alignment: .top, spacing: Floating.gap) {
                        Spacer()
                        Legend(model: model)
                        LayerBar(model: model).frame(maxHeight: .infinity, alignment: .top)
                    }
                    SliceCard(model: model).frame(width: Floating.side)
                }
                .padding(Floating.gap)
            } else {
            HStack(alignment: .top, spacing: 0) {
                Spacer()
                VStack(spacing: Floating.gap) {
                    if model.setups.shown {
                        SetupPanel(model: model).transition(.opacity.combined(with: .offset(y: 6)))
                    } else {
                        ObjectsPanel(model: model)
                        if !model.workspace.selected.isEmpty || model.tool?.hasHandles == false, let tool = model.tool { TransformCard(model: model, tool: tool).transition(.opacity.combined(with: .offset(y: 6))) }
                    }
                    Spacer(minLength: 0)
                    SliceCard(model: model).tourSpot(.slice)
                }
                .frame(width: Floating.side)
            }
            .padding(Floating.gap)
            }
            VStack { Spacer(); HStack { ViewButtons(model: model); Spacer() } }.padding(Floating.gap)
            VStack(spacing: Floating.gap) { Spacer(minLength: 0); TipView(model: model); Toast(model: model); if preview { MoveBar(model: model, compact: narrow) } }
                .animation(.easeOut(duration: 0.3), value: model.tip)
                .padding(.bottom, narrow && preview ? Floating.aboveViews : Floating.gap).padding(.leading, narrow ? Floating.gap : Floating.pastViews).padding(.trailing, Floating.pastSide)
            if let l = model.dragLabel {
                Text(l.text).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.white).padding(.horizontal, 8).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.78))).fixedSize()
                    .position(x: l.at.x, y: max(16, l.at.y - 30)).allowsHitTesting(false)
            }
        }
        .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// Our own title bar. The traffic lights sit in its left corner.
struct TopBar: View {
    static let height: CGFloat = 40
    let model: AppModel
    @State private var narrow = false
    var body: some View {
        let w = model.workspace
        ZStack {
            Segments(all: [(AppModel.Mode.prepare, "Prepare"), (.preview, "Preview"), (.monitor, "Monitor")], picked: model.mode) { if $0 != .preview || model.drawing != nil { model.mode = $0 } else { model.slice() } }
                .help(model.drawing == nil ? "Preview slices it first" : "Switch with Tab").tourSpot(.modes)
            HStack(spacing: 4) {
                Button { model.dialog = .about } label: {
                    HStack(spacing: 6) {
                        Logo().frame(width: 22, height: 22)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("Strata").font(.system(size: 13, weight: .semibold))
                            Text(Updater.version).font(.system(size: 11)).foregroundStyle(Color.muted)
                        }
                    }
                }
                .buttonStyle(Reach()).buttonStyle(StrataButtonStyle(kind: .ghost)).padding(.leading, -8).help("About Strata Slicer").accessibilityLabel("About Strata Slicer \(Updater.version)")
                StrataButton(icon: .sidebar, kind: .ghost, on: model.preferences.showsSettings && model.mode != .monitor, help: "Print settings  ⌘\\") { model.preferences.showsSettings.toggle() }.disabled(model.mode == .monitor)
                StrataButton(narrow ? nil : "Open", icon: .open, kind: .ghost, help: "Open model files  ⌘O") { model.chooseFiles() }
                StrataButton(icon: .undo, kind: .ghost, help: w.undoTitle.map { "Undo \($0)  ⌘Z" } ?? "Nothing to undo") { model.undo() }.disabled(w.undoTitle == nil)
                StrataButton(icon: .redo, kind: .ghost, help: w.redoTitle.map { "Redo \($0)  ⇧⌘Z" } ?? "Nothing to redo") { model.redo() }.disabled(w.redoTitle == nil)
                StrataButton(narrow ? nil : "Suggest", icon: .special, kind: .ghost, on: model.setups.shown, help: "Suggest how to print it: orientation, supports and settings  ⌘K") { if model.setups.shown { model.setups.dismiss() } else { model.suggest() } }
                    .disabled(w.scene.models.isEmpty).tourSpot(.suggest)
                Spacer()
                if let r = model.updater.release, !model.updater.isBusy {
                    StrataButton("Update", icon: .export, kind: .ghost, help: "Strata Slicer \(r.version) is ready") { model.dialog = .update }
                        .overlay(alignment: .topTrailing) { Circle().fill(Color.accent).frame(width: 7, height: 7).offset(x: -3, y: 3).allowsHitTesting(false) }
                }
                PrinterMenu(model: model, narrow: narrow).padding(.trailing, 4)
                HStack(spacing: 4) {
                    StrataButton(narrow ? nil : "Chat", icon: .chat, kind: .ghost, on: model.showsChat, help: "Ask Claude to set up the print  ⌘J") { model.showsChat.toggle() }
                    Button { model.showsConnect.toggle() } label: {
                        HStack(spacing: 6) {
                            IconView(.ai, size: 14); Text("AI")
                            Circle().fill(dot).frame(width: 7, height: 7)
                        }
                    }
                    .buttonStyle(Reach()).buttonStyle(StrataButtonStyle(kind: .ghost, on: model.showsConnect)).help(aiHelp).accessibilityLabel(aiHelp)
                }
                .tourSpot(.ai)
                StrataButton(icon: .help, kind: .ghost, help: "Learn Strata  H") { model.dialog = .learn }
            }
            .padding(.leading, model.isFullScreen ? 12 : 78).padding(.trailing, 8)       // room for the traffic lights, which full screen hides
        }
        .frame(height: Self.height).onGeometryChange(for: Bool.self) { $0.size.width < 1180 } action: { narrow = $0 }
        .background(Color.surface.contentShape(Rectangle()).gesture(WindowDragGesture()).onTapGesture(count: 2) { NSApp.mainWindow?.performZoom(nil) })
        .overlay(alignment: .bottom) { Color.line.frame(height: 1) }
    }
    private var dot: Color { !model.ai.isOn ? .muted.opacity(0.5) : model.ai.stopped ? .danger : .good }
    private var aiHelp: String {
        if !model.ai.isOn { return "AI control is off. Click to set it up" }
        if model.ai.stopped { return "AI control is paused" }
        return model.ai.connected.isEmpty ? "AI control is on" : "Connected: \(model.ai.connected.joined(separator: ", "))"
    }
}

struct ToolRail: View {
    let model: AppModel
    var body: some View {
        Card {
            VStack(spacing: 2) {
                ForEach(Tool.allCases, id: \.self) { t in
                    StrataButton(icon: t.icon, kind: .ghost, height: 36, on: model.tool == t, help: "\(t.title)  \(t.key)") { model.toggle(t) }
                        .disabled(model.workspace.scene.models.isEmpty)
                }
            }
            .padding(4)
        }
    }
}

struct ObjectsPanel: View {
    let model: AppModel
    @State private var frame = CGRect.zero
    private var add: [DropdownList.Item] {
        [.init(id: 0, title: "Open files…", icon: .open) { model.chooseFiles() }] + BasicShape.allCases.enumerated().map { i, s in .init(id: i + 1, title: s.title, detail: i == 0 ? "20 mm, and Scale changes it" : nil, icon: nil, line: i == 0) { model.add(s) } }
    }
    var body: some View {
        let w = model.workspace, models = w.scene.models, bad = Set(model.problems.flatMap(\.models))
        Card {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    IconView(.models).foregroundStyle(Color.accent)
                    Text("Models").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if !models.isEmpty { Text("\(models.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted).padding(.horizontal, 6).frame(height: 18).background(Capsule().fill(Color.surface2)) }
                    Spacer()
                    StrataButton(icon: .add, kind: .ghost, height: 24, help: "Add models or shapes") { DropdownList.shared.show(add, under: frame) }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                }
                .padding(.leading, 12).padding(.trailing, 6).frame(height: 38)
                if !models.isEmpty {
                    Color.line.frame(height: 1)
                    ScrollView { LazyVStack(spacing: 1) { ForEach(models) { m in Row(model: model, item: m, bad: bad.contains(m.id)) } }.padding(4) }
                        .scrollIndicators(.automatic).frame(height: min(model.tool == .cut ? 101 : 268, CGFloat(models.count) * 31 + 8))
                    Color.line.frame(height: 1)
                    HStack(spacing: 2) {
                        StrataButton(icon: .arrange, kind: .ghost, help: "Arrange  A") { model.perform(.arrange) }
                        Group {
                            StrataButton(icon: .center, kind: .ghost, help: "Center on bed") { model.performOnSelection(.center) }
                            StrataButton(icon: .copy, kind: .ghost, help: "Duplicate  ⌘D") { model.performOnSelection(.duplicate(count: 1)) }
                            if w.plates.count > 1 { MoveToPlate(model: model) }
                            Spacer()
                            StrataButton(icon: .trash, kind: .ghost, help: "Delete  ⌫") { model.performOnSelection(.remove) }
                        }
                        .disabled(w.scene.selection.isEmpty)
                    }
                    .padding(4)
                }
            }
        }
    }

    private struct Row: View {
        let model: AppModel, item: Model, bad: Bool
        @State private var over = false
        @State private var clicked: Date?
        var body: some View {
            if model.renaming == item.id { NameField(model: model, item: item) } else { row }
        }
        private var row: some View {
            let on = model.workspace.scene.selection.contains(item.id)
            return Button {
                let now = model.workspace.scene.selection, keys = MainWindow.clickKeys, before = clicked
                clicked = Date()
                if let before, clicked!.timeIntervalSince(before) < NSEvent.doubleClickInterval, keys.isDisjoint(with: [.command, .shift]) { clicked = nil; model.renaming = item.id; return }
                model.workspace.select(keys.contains(.command) || keys.contains(.shift) ? now.symmetricDifference([item.id]) : [item.id])
            } label: {
                HStack(spacing: 8) {
                    IconView(bad ? .warning : .box, size: 14).foregroundStyle(bad ? Color.danger : on ? .accentText : .muted)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    let heads = model.workspace.heads
                    if heads.count > 1 {
                        // its head, and the others it's painted with
                        let painted = Set(item.paint ?? []).subtracting([0]).map { Int($0) - 1 }.filter { $0 != item.head && $0 < heads.count }.sorted()
                        HStack(spacing: -3) {
                            ForEach([item.head] + painted, id: \.self) { h in Circle().fill(Color(filament: heads[min(h, heads.count - 1)].color, head: h)).overlay(Circle().strokeBorder(Color.surface, lineWidth: 1)).frame(width: 11, height: 11) }
                        }
                        .help("Prints with head \(item.head + 1)\(painted.isEmpty ? "" : ", painted with \(painted.map { "\($0 + 1)" }.joined(separator: ", "))"). Keys 1 to \(min(9, heads.count)) change it.")
                    }
                }
                .font(.system(size: 12, weight: on ? .semibold : .regular)).padding(.horizontal, 8).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accent.opacity(0.14) : over ? .surface2 : .clear)).contentShape(Rectangle())
            }
            .buttonStyle(Reach()).buttonStyle(.plain)
            .onHover { over = $0 }.help("\(item.name)\n\(short(item.size.x)) × \(short(item.size.y)) × \(short(item.size.z)) mm\nDouble-click to rename").accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

/// A model's name while it's typed. Return or a click elsewhere keeps it, Escape takes it back.
private struct NameField: View {
    let model: AppModel, item: Model
    @State private var editing = false
    var body: some View {
        HStack(spacing: 8) {
            IconView(.box, size: 14).foregroundStyle(Color.accentText)
            LineInput(label: "Name", text: item.name, alignment: .left,
                      editing: Binding { editing } set: { editing = $0; if !$0, model.renaming == item.id { model.renaming = nil } },
                      commit: { name in model.attempt { try model.workspace.rename(model: item.id, to: name) } }, takesFocus: true)
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.surface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.accent))
    }
}

struct ViewButtons: View {
    let model: AppModel
    var body: some View {
        Card(radius: 13) {
            HStack(spacing: 1) {
                ForEach([Camera.Preset.home, .front, .left, .right, .back, .top], id: \.self) { p in
                    Button { model.show(p) } label: { CubeIcon(side: p).frame(width: 17, height: 17) }
                        .buttonStyle(Reach()).buttonStyle(StrataButtonStyle(kind: .ghost, height: 28, square: true)).help("\(p.rawValue.capitalized) view  \(Self.key(p))").accessibilityLabel("\(p.rawValue.capitalized) view")
                }
            }
            .padding(3)
        }
    }
    static func key(_ p: Camera.Preset) -> String { switch p { case .home: "⌘0"; case .front: "⌘1"; case .left: "⌘2"; case .right: "⌘3"; case .back: "⌘4"; case .top: "⌘5"; case .bottom: "⌘6" } }
}

/// A cube with the side that will be in front filled in.
struct CubeIcon: View {
    var side: Camera.Preset
    var body: some View {
        Canvas { c, size in
            let s = size.width / 24
            c.scaleBy(x: s, y: s)
            let mid = CGPoint(x: 12, y: 12), t = CGPoint(x: 12, y: 2.5), tr = CGPoint(x: 20.5, y: 7.2), br = CGPoint(x: 20.5, y: 16.8), b = CGPoint(x: 12, y: 21.5), bl = CGPoint(x: 3.5, y: 16.8), tl = CGPoint(x: 3.5, y: 7.2)
            func shape(_ p: [CGPoint]) -> Path { Path { q in q.addLines(p); q.closeSubpath() } }
            let faces: [CGPoint] = switch side { case .front: [tl, mid, b, bl]; case .right: [mid, tr, br, b]; case .top: [t, tr, mid, tl]; case .left: [tl, t, mid, bl]; case .back: [t, tr, br, mid]; default: [] }
            if side == .home { c.fill(shape([t, tr, br, b, bl, tl]), with: .color(.accent.opacity(0.18))) } else { c.fill(shape(faces), with: .color(.accent)) }
            let style = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            c.stroke(shape([t, tr, br, b, bl, tl]), with: .color(.fg), style: style)
            if side == .left || side == .back { c.stroke(Path { p in p.move(to: t); p.addLine(to: mid); p.move(to: mid); p.addLine(to: side == .left ? bl : br) }, with: .color(.fg.opacity(0.5)), style: style) }
            else { c.stroke(Path { p in p.addLines([tl, mid, tr]); p.move(to: mid); p.addLine(to: b) }, with: .color(.fg), style: style) }
        }
    }
}

struct EmptyHint: View {
    let model: AppModel
    var body: some View {
        Card(radius: 22) {
            VStack(spacing: 10) {
                Logo().frame(width: 44, height: 44)
                Text("Drop a model here").font(.system(size: 17, weight: .semibold))
                Text("STL, 3MF, OBJ or STEP. Or ask your AI to open one.").font(.system(size: 12)).foregroundStyle(Color.muted)
                HStack(spacing: 8) {
                    StrataButton("Choose files", icon: .open, kind: .primary, height: 32) { model.chooseFiles() }
                    if !model.ai.isOn { StrataButton("Connect an AI", icon: .ai, height: 32) { model.showsConnect = true } }
                }
                .padding(.top, 6)
                // read so the list is new after clearing, by hand or by an AI
                let _ = (model.recentsCleared, model.ai.worker), recents = model.tools.kept.recents.prefix(5)
                if !recents.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Recent").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted).padding(.leading, 8)
                            Spacer()
                            StrataButton("Clear all", kind: .ghost, height: 24, help: "Take every file off this list") { model.askToForgetRecents() }
                        }
                        ForEach(recents) { r in
                            HStack(spacing: 2) {
                                Button { model.open(r) } label: {
                                    HStack(spacing: 8) {
                                        IconView(.recent, size: 13).foregroundStyle(Color.muted)
                                        Text(r.name).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(r.opened.formatted(.relative(presentation: .named))).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1)
                                    }
                                    .font(.system(size: 12)).padding(.horizontal, 8).frame(width: 300, height: 26).contentShape(Rectangle())
                                }
                                .buttonStyle(StrataButtonStyle(kind: .ghost, height: 26)).help(r.path)
                                StrataButton(icon: .close, kind: .ghost, height: 26, help: "Take \(r.name) off this list") { model.forget(r) }
                            }
                        }
                    }
                    .padding(.top, 10)
                }
            }
            .padding(24)
        }
        .fixedSize()
    }
}

struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.accent, style: StrokeStyle(lineWidth: 2.5, dash: [9, 7]))
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.accent.opacity(0.08))).padding(10).allowsHitTesting(false)
    }
}

/// What needs attention, at the top in the middle.
struct StatusPills: View {
    let model: AppModel
    var body: some View {
        let ai = model.ai!
        if let name = ai.worker {
            Pill(icon: .ai, tint: .accent) {
                Text(name).fontWeight(.semibold).lineLimit(1); Text("\(ai.doing)…").foregroundStyle(Color.muted).lineLimit(1)
                StrataButton("Stop", icon: .stop, kind: .danger, height: 24, help: "Stop \(name)  ⌘.") { ai.stop() }
            }
        } else if ai.isOn && ai.stopped {
            Pill(icon: .stop, tint: .danger) {
                Text("You stopped the AI.").fontWeight(.semibold)
                StrataButton("Let it continue", kind: .secondary, height: 24) { ai.allowAgain() }
            }
        }
        if model.opening > 0 { Pill(icon: .open, tint: .accent) { Text("Opening…"); ProgressView().controlSize(.mini).padding(.trailing, 7) } }
        if let p = model.problems.first, !model.workspace.isDragging {
            let canFix = model.problems.contains { [.outside, .overlap].contains($0.kind) }, lift = model.problems.contains { [.belowBed, .floating].contains($0.kind) }
            Pill(icon: .warning, tint: .danger) {
                Text(p.text + (model.problems.count > 1 ? " +\(model.problems.count - 1) more" : "")).lineLimit(1).truncationMode(.middle).help(model.problems.map(\.text).joined(separator: "\n"))
                if lift { StrataButton("Drop to bed", height: 24) { model.perform(.dropToBed, on: model.problems.filter { [.belowBed, .floating].contains($0.kind) }.flatMap(\.models)) } }
                if canFix { StrataButton("Arrange", icon: .arrange, height: 24) { model.workspace.select([]); model.perform(.arrange) } }
                if !model.workspace.leftOver.isEmpty { StrataButton("Move to new plates", icon: .layers, height: 24, help: "What doesn't fit on this bed goes to as many new plates as it needs") { model.spread() } }
            }
        }
    }
    private struct Pill<C: View>: View {
        var icon: Icon, tint: Color
        @ViewBuilder var content: C
        var body: some View {
            Card(radius: 17) { HStack(spacing: 8) { IconView(icon, size: 14).foregroundStyle(tint); content }.font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 5).frame(height: 34).environment(\.buttonRadius, 12) }
        }
    }
}

/// Orange all around, so it's clear that it isn't you who's moving things.
struct WorkingFrame: View {
    var body: some View {
        ZStack {
            // The window's own corners, whatever macOS makes them, and square in full screen. The outer half of each line falls outside the window.
            ConcentricRectangle().stroke(Color.accent.opacity(0.35), lineWidth: 20).blur(radius: 7)
            ConcentricRectangle().stroke(Color.accent, lineWidth: 6)
        }
        .ignoresSafeArea().allowsHitTesting(false).transition(.opacity)
    }
}

struct Toast: View {
    let model: AppModel
    var body: some View {
        if let m = model.message {
            Card(radius: 20) {
                HStack(spacing: 10) {
                    IconView(m.isProblem ? .warning : .info).foregroundStyle(m.isProblem ? Color.danger : .accent)
                    Text(m.text).font(.system(size: 12)).lineLimit(6).textSelection(.enabled)
                    if let f = m.file { StrataButton("Show in Finder", height: 24) { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
                    if let c = m.card, model.cards.contains(where: { $0.id == c.id }) { StrataButton("Eject", kind: .primary, height: 24, help: "Makes \(c.name) safe to take out") { model.eject(c) } }
                    StrataButton(icon: .close, kind: .ghost, height: 24, help: "Close") { model.dismissMessage() }
                }
                .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 7)
            }
            .frame(maxWidth: 460).transition(.opacity.combined(with: .offset(y: 8)))
        }
    }
}
