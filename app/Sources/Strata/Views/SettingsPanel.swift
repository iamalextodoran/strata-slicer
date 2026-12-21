import EngineKit
import StrataCore
import SwiftUI

extension Setting.Group {
    var title: String {
        switch self {
        case .layers: "Layers"; case .walls: "Walls, top and bottom"; case .infill: "Infill"; case .supports: "Supports"; case .adhesion: "Adhesion"; case .material: "Material"; case .cooling: "Cooling"
        case .speed: "Speed"; case .acceleration: "Acceleration"; case .travel: "Travel"; case .fit: "Exact sizes"; case .special: "Special"; case .printer: "Printer"
        }
    }
    var icon: Icon {
        switch self {
        case .layers: .layers; case .walls: .walls; case .infill: .infill; case .supports: .supports; case .adhesion: .adhesion; case .material: .material; case .cooling: .fan
        case .speed: .speed; case .acceleration: .accel; case .travel: .travel; case .fit: .fit; case .special: .special; case .printer: .printer
        }
    }
}

/// `innerOuterInner` as words: Inner outer inner
func words(_ id: String) -> String {
    let t = ["triHexagon": "Tri-hexagon", "topSurfaces": "Top surfaces", "innerFirst": "Inner first", "outerFirst": "Outer first", "innerOuterInner": "Inner, outer, inner"][id]
    return t ?? id.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }.prefix(1).uppercased() + id.dropFirst().reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }
}

struct SettingsPanel: View {
    static let width: CGFloat = 288
    let model: AppModel
    @State private var search = ""
    var body: some View {
        let expert = model.preferences.expert
        VStack(spacing: 0) {
            ProfileBar(model: model).padding(10)
            HStack(spacing: 6) {
                Segments(all: [(false, "Simple"), (true, "Expert")], picked: expert, wide: true) { model.preferences.expert = $0 }
                ScopeMenu(model: model).frame(width: 112)
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
            if expert {
                TextBox(label: "Search settings", text: search, hint: "Search settings   /", icon: .search, live: { search = $0 }).padding(.horizontal, 10).padding(.bottom, 10).id("search\(model.searches)")
                    .background(SearchFocus(count: model.searches))
            }
            Color.line.frame(height: 1)
            ScrollView {
                if expert { ExpertSettings(model: model, search: search.trimmingCharacters(in: .whitespaces)) } else { SimpleSettings(model: model) }
                if !expert || search.isEmpty { Color.line.frame(height: 1); LayerChanges(model: model) }
            }
            .scrollIndicators(.automatic)
        }
        .frame(width: Self.width).frame(maxHeight: .infinity).background(Color.surface)
        .overlay(alignment: .trailing) { Color.line.frame(width: 1) }
        .onChange(of: expert) { search = "" }
        .task { await model.slicing.askEngine() }
    }
    /// Puts the keyboard in the search box after "/".
    private struct SearchFocus: NSViewRepresentable {
        var count: Int
        final class Memory { var last = 0 }
        func makeCoordinator() -> Memory { Memory() }
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ v: NSView, context: Context) {
            guard count > context.coordinator.last else { return }
            context.coordinator.last = count
            // The box is made again with every "/", so the first try can find the old one just before it goes. Try until
            // the one that stays has the keyboard, for at most 300 ms.
            @MainActor func find(_ v: NSView) -> LineInput.Field? {
                if let f = v as? LineInput.Field, f.placeholderString?.hasPrefix("Search settings") == true { return f }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            @MainActor func attempt(_ left: Int) {
                guard let w = v.window else { return }
                if let f = w.contentView.flatMap(find) {
                    if (w.firstResponder as? NSText)?.delegate === f { return }
                    w.makeFirstResponder(f)
                }
                if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(left - 1) } }
            }
            DispatchQueue.main.async { attempt(6) }
        }
    }
}

/// The print's settings, or the selected models' own.
struct ScopeMenu: View {
    let model: AppModel
    var body: some View {
        let scene = model.workspace.scene, scoped = !model.scopedModels.isEmpty, can = model.mode == .prepare && !scene.selection.isEmpty
        let name = scene.selection.count == 1 ? scene[scene.selection.first!]?.name ?? "Model" : "\(scene.selection.count) models"
        Dropdown(label: "Settings for", height: 28, items: {
            [.init(id: 0, title: "Whole print", icon: nil, picked: !scoped) { model.settingsForSelection = false },
             .init(id: 1, title: "Only \(name)", icon: nil, picked: scoped) { model.settingsForSelection = true }]
        }) {
            IconView(scoped ? .box : .models, size: 13).foregroundStyle(scoped ? Color.accent : .muted)
            Text(scoped ? name : "Whole print").lineLimit(1).foregroundStyle(scoped ? Color.accentText : .fg)
        }
        .disabled(!can).opacity(can ? 1 : 0.5)
        .help(scoped ? "Changes go to \(name) alone. A dot marks its own value; click the dot to follow the print again."
              : can ? "Settings for the whole print, or only the selected \(scene.selection.count == 1 ? "model" : "models")" : "Select a model to give it its own settings")
    }
}

struct ProfileBar: View {
    let model: AppModel
    var body: some View {
        let now = model.now
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Dropdown(label: "Profile", height: 30, items: profiles) {
                    Text(now.profile.name).fontWeight(.semibold).lineLimit(1)
                    if now.isChanged { Circle().fill(Color.accent).frame(width: 6, height: 6).help("Changed since it was picked") }
                }
                StrataButton(icon: .reset, kind: .ghost, height: 28, help: "Reset to the profile") { model.resetSettings() }.disabled(!now.isChanged)
                StrataButton(icon: .save, kind: .ghost, height: 28, help: "Save the profile  ⌘S") { model.saveProfile() }.disabled(!now.isChanged)
            }
            HStack(spacing: 6) {
                Dropdown(label: "Material", items: materials) { IconView(.material, size: 13).foregroundStyle(Color.muted); Text(now.setup.material.name).lineLimit(1) }.frame(width: 100)
                Dropdown(label: "Printer", items: printers) { IconView(.printer, size: 13).foregroundStyle(Color.muted); Text(now.setup.printer.name).lineLimit(1) }
            }
        }
    }
    private func profiles() -> [DropdownList.Item] {
        let now = model.now, l = model.workspace.library
        var items = now.profiles.enumerated().map { i, n in DropdownList.Item(id: i, title: n, detail: (try? l.profile(n))?.note ?? "Your own", icon: nil, picked: n == now.profile.name) { model.attempt { try model.workspace.use(profile: n) } } }
        items.append(.init(id: 1000, title: "Save as…", icon: .add, line: true) { model.dialog = .saveProfile })
        if now.origin != .builtIn { items.append(.init(id: 1001, title: now.origin == .own ? "Delete \(now.profile.name)" : "Restore the original", icon: now.origin == .own ? .trash : .reset, danger: now.origin == .own) { model.deleteProfile() }) }
        return items
    }
    private func materials() -> [DropdownList.Item] {
        model.workspace.library.materials.enumerated().map { i, m in .init(id: i, title: m.name, detail: "\(short(m.temp))° nozzle, \(short(m.bedTemp))° bed", icon: nil, picked: m.name == model.now.setup.material.name) { model.attempt { try model.workspace.use(material: m.name) } } }
    }
    private func printers() -> [DropdownList.Item] {
        model.workspace.library.printers.enumerated().map { i, p in .init(id: i, title: p.name, detail: "\(short(p.width)) × \(short(p.depth)) × \(short(p.height)) mm, \(short(p.nozzle)) nozzle", icon: nil, picked: p.name == model.now.setup.printer.name) { model.attempt { try model.workspace.use(printer: p.name) } } }
            + [.init(id: 1000, title: "Printer settings…", icon: .edit, line: true) { model.dialog = .printer }]
    }
}

extension AppModel {
    func saveProfile() {
        // one that came with Strata is better kept, so this asks for a new name
        if now.origin == .builtIn { dialog = .saveProfile } else { attempt { try workspace.saveProfile() } }
    }
    func resetSettings() { attempt { try workspace.use(profile: now.profile.name) } }
    func deleteProfile() {
        let name = now.profile.name
        let a = NSAlert()
        a.messageText = now.origin == .own ? "Delete “\(name)”?" : "Put “\(name)” back to how it came with Strata?"
        a.informativeText = "This can't be undone."
        a.addButton(withTitle: now.origin == .own ? "Delete" : "Restore"); a.addButton(withTitle: "Cancel")
        guard let w = NSApp.mainWindow else { return }
        a.beginSheetModal(for: w) { [weak self] r in if r == .alertFirstButtonReturn { self?.attempt { try self?.workspace.deleteProfile(name) } } }
    }
}

// MARK: - Simple

/// What changes from print to print.
struct SimpleSettings: View {
    let model: AppModel
    var body: some View {
        let now = model.shown, h = now.number("layerHeight"), walls = now.number("walls"), infill = now.number("infill"), pattern = now.choice("infillPattern")
        VStack(spacing: 0) {
            Block(.layers, "Layer height", aside: h <= 0.14 ? "Fine detail, slow" : h <= 0.18 ? "Detailed" : h <= 0.22 ? "Standard" : h <= 0.26 ? "Faster" : "Draft, fastest") {
                let all = [0.12, 0.16, 0.2, 0.24, 0.28, 0.32]
                Segments(all: (all.contains(h) ? all : ([h] + all).sorted()).map { ($0, short($0)) }, picked: h, wide: true) { model.set("layerHeight", .number($0)) }
            }
            Block(.walls, "Walls", aside: "The main thing for strength") {
                let all = [2.0, 3, 4, 5, 6]
                Segments(all: (all.contains(walls) ? all : ([walls] + all).sorted()).map { ($0, short($0)) }, picked: walls, wide: true) { model.set("walls", .number($0)) }
            }
            Block(.infill, "Infill", aside: patterns.contains { $0.id == pattern } ? nil : words(pattern)) {
                HStack(spacing: 10) {
                    LiveSlider(label: "Infill", value: infill, range: 0...100, step: 5) { model.set("infill", .number($0)) }
                    NumberField(label: "Infill", value: infill, unit: "%", digits: 1) { model.set("infill", .number($0)) }.frame(width: 62)
                }
                HStack(spacing: 3) {
                    ForEach(patterns, id: \.id) { p in PatternButton(id: p.id, title: p.title, help: p.help, on: p.id == pattern) { model.set("infillPattern", .choice(p.id)) } }
                }
            }
            Block(.supports, "Supports", toggle: now.isOn("supports"), set: { model.set("supports", .toggle($0)) }) {
                if now.isOn("supports") {
                    Segments(all: [("tree", "Tree"), ("normal", "Normal")], picked: now.choice("supportType"), wide: true) { model.set("supportType", .choice($0)) }
                    HStack {
                        Text("Only from the build plate").font(.system(size: 12)).foregroundStyle(Color.muted)
                        Spacer()
                        StrataSwitch(label: "Only from the build plate", isOn: now.isOn("supportsBuildPlateOnly")) { model.set("supportsBuildPlateOnly", .toggle($0)) }
                    }
                }
            }
            Block(.adhesion, "Adhesion") {
                Segments(all: [("none", "None"), ("skirt", "Skirt"), ("brim", "Brim"), ("raft", "Raft")], picked: now.choice("adhesion"), wide: true) { model.set("adhesion", .choice($0)) }
            }
            if model.scopedModels.isEmpty { Block(.material, "\(now.setup.material.name) temperatures") {
                HStack(spacing: 8) {
                    ForEach([("temp", "Nozzle"), ("bedTemp", "Bed")], id: \.0) { id, title in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.system(size: 11)).foregroundStyle(Color.muted)
                            NumberField(label: "\(title) temperature", value: now.number(id), unit: "°C", digits: 0) { model.set(id, .number($0)) }
                        }
                    }
                }
            } }
        }
        .padding(.bottom, 16)
    }
    private let patterns: [(id: String, title: String, help: String)] = [
        ("gyroid", "Gyroid", "Waves: strong in every direction"), ("grid", "Grid", "Crossing lines: quick, strong enough for most things"), ("triangles", "Triangle", "Three directions: stiff"),
        ("honeycomb", "Hex", "Honeycomb: strong and light, slower"), ("lightning", "Light", "Lightning: the least plastic, only holds up the top"),
    ]

    private struct Block<C: View>: View {
        var icon: Icon, title: String, aside: String?, toggle: Bool?, set: (Bool) -> Void, content: C
        init(_ icon: Icon, _ title: String, aside: String? = nil, toggle: Bool? = nil, set: @escaping (Bool) -> Void = { _ in }, @ViewBuilder content: () -> C) { self.icon = icon; self.title = title; self.aside = aside; self.toggle = toggle; self.set = set; self.content = content() }
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    IconView(icon, size: 15).foregroundStyle(Color.accent)
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let aside { Text(aside).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1) }
                    if let toggle { StrataSwitch(label: title, isOn: toggle, change: set) }
                }
                .frame(minHeight: 20)
                content
            }
            .padding(.horizontal, 12).padding(.vertical, 11).overlay(alignment: .bottom) { Color.line.opacity(0.7).frame(height: 1) }
        }
    }
}

/// Only counts when you let go, so one drag is one undo step.
struct LiveSlider: View {
    var label: String, value: Double, range: ClosedRange<Double>, step: Double, change: (Double) -> Void
    @State private var held: Double?
    var body: some View {
        StrataSlider(label: label, value: held ?? value, range: range, step: step) { v, done in if done { held = nil; change(v) } else { held = v } }
            .overlay(alignment: .top) { if let held { Text("\(short(held)) %").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.white).padding(.horizontal, 6).frame(height: 20).background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.78))).offset(y: -22).allowsHitTesting(false) } }
    }
}

private struct PatternButton: View {
    var id: String, title: String, help: String, on: Bool, pick: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: pick) {
            VStack(spacing: 3) { PatternIcon(id: id).frame(width: 30, height: 30); Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1) }
                .foregroundStyle(on ? Color.accentText : .muted).frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.accent.opacity(0.14) : over ? .surface2 : .clear))
                .overlay { if on { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accent.opacity(0.4)) } }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).onHover { over = $0 }.help(help).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A cut through the infill.
struct PatternIcon: View {
    var id: String
    var body: some View {
        Canvas { c, size in
            let s = size.width / 30
            c.scaleBy(x: s, y: s)
            c.clip(to: Path(roundedRect: CGRect(x: 1, y: 1, width: 28, height: 28), cornerRadius: 5))
            var p = Path()
            func line(_ a: Double, _ b: Double, _ x: Double, _ y: Double) { p.move(to: CGPoint(x: a, y: b)); p.addLine(to: CGPoint(x: x, y: y)) }
            switch id {
            case "grid": for i in stride(from: -30.0, to: 60, by: 9) { line(i, 0, i + 30, 30); line(i, 30, i + 30, 0) }
            case "triangles": for i in stride(from: -36.0, to: 66, by: 12) { line(i, 30, i + 17.3, 0); line(i, 0, i + 17.3, 30) }; for y in stride(from: 4.6, to: 30, by: 10.4) { line(0, y, 30, y) }
            case "honeycomb":
                for row in 0..<5 { for col in 0..<5 {
                    let x = Double(col) * 9 + (row % 2 == 0 ? 0 : 4.5) - 3, y = Double(row) * 7.8 - 1
                    p.addLines((0...6).map { k in let a = Double(k) * .pi / 3 + .pi / 6; return CGPoint(x: x + cos(a) * 5.2, y: y + sin(a) * 5.2) })
                } }
            case "lightning": for (x, d) in [(6.0, 1.0), (15, -1), (24, 1)] { p.move(to: CGPoint(x: x, y: 30)); p.addLine(to: CGPoint(x: x, y: 18)); p.addLine(to: CGPoint(x: x + 4 * d, y: 11)); p.addLine(to: CGPoint(x: x + 4 * d, y: 0)); line(x, 18, x - 3.5 * d, 12); line(x - 3.5 * d, 12, x - 3.5 * d, 5) }
            default:
                for k in -1..<5 { for i in 0...30 { let q = CGPoint(x: Double(i), y: Double(k) * 8 + sin(Double(i) / 30 * 4 * .pi) * 3.6 + 3); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }
            }
            c.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            c.stroke(Path(roundedRect: CGRect(x: 1, y: 1, width: 28, height: 28), cornerRadius: 5), with: .foreground, lineWidth: 1.8)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Expert

/// Every setting the engine has.
struct ExpertSettings: View {
    let model: AppModel, search: String
    @State private var closed: Set<Setting.Group> = [.acceleration, .travel, .fit, .special]
    var body: some View {
        let now = model.shown, supported = model.slicing.supported, parts = search.lowercased().split(separator: " "), scoped = !model.scopedModels.isEmpty
        let groups: [(Setting.Group, [Setting])] = Setting.Group.allCases.compactMap { g in
            let all = Workspace.settings.filter { s in
                guard s.group == g, g == .material || g == .cooling || supported?.contains(s.id) ?? true else { return false }
                if scoped && !(Setting.byID[s.id]?.perModel ?? false) { return false }
                if parts.isEmpty { return Self.matters(s.id, now) }
                let text = "\(s.label) \(s.id) \(g.title) \(s.help)".lowercased()
                return parts.allSatisfy { text.contains($0) }
            }
            return all.isEmpty ? nil : (g, all)
        }
        LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
            if groups.isEmpty { Text("No setting matches.").font(.system(size: 12)).foregroundStyle(Color.muted).padding(24) }
            ForEach(groups, id: \.0) { g, all in
                let open = !search.isEmpty || !closed.contains(g)
                Section {
                    if open { VStack(spacing: 0) { ForEach(all) { SettingRow(model: model, setting: $0, value: now[$0.id], changed: now.changed.contains($0.id)) } }.padding(.bottom, 8) }
                } header: {
                    Button { if closed.remove(g) == nil { closed.insert(g) } } label: {
                        HStack(spacing: 7) {
                            IconView(g.icon, size: 15).foregroundStyle(Color.accent)
                            Text(g.title).font(.system(size: 12, weight: .semibold))
                            if !open, all.contains(where: { now.changed.contains($0.id) }) { Circle().fill(Color.accent).frame(width: 6, height: 6) }
                            Spacer()
                            IconView(.right, size: 13).foregroundStyle(Color.muted).rotationEffect(.degrees(open ? 90 : 0))
                        }
                        .padding(.horizontal, 12).frame(height: 36).background(Color.surface).overlay(alignment: .top) { Color.line.opacity(0.7).frame(height: 1) }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false).allowsHitTesting(search.isEmpty)
                }
            }
        }
        .padding(.bottom, 16)
    }
    /// Settings for something that's switched off stay out of the way.
    static func matters(_ id: String, _ now: PrintNow) -> Bool {
        if id.hasPrefix("support"), id != "supports" { return now.isOn("supports") }
        if id.hasPrefix("skirt") { return now.choice("adhesion") == "skirt" }
        if id.hasPrefix("brim") { return now.choice("adhesion") == "brim" }
        if id.hasPrefix("raft") { return now.choice("adhesion") == "raft" }
        if id == "maxDetour" { return now.isOn("avoidCrossingWalls") }
        return true
    }
}

struct SettingRow: View {
    let model: AppModel, setting: Setting, value: SettingValue, changed: Bool
    var body: some View {
        HStack(spacing: 6) {
            Button { model.resetSetting(setting.id) } label: { Circle().fill(changed ? Color.accent : .clear).frame(width: 6, height: 6).frame(width: 14, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).focusable(false).disabled(!changed).help(changed ? model.scopedModels.isEmpty ? "Changed. Click to put it back" : "This model's own value. Click to follow the print again" : "").accessibilityLabel(changed ? "Reset \(setting.label)" : "").accessibilityHidden(!changed)
            Text(setting.label).font(.system(size: 12)).foregroundStyle(changed ? Color.fg : .muted).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            switch setting.kind {
            case .number(_, let unit): field(unit)
            case .whole: field("")
            case .toggle: StrataSwitch(label: setting.label, isOn: value == .toggle(true)) { model.set(setting.id, .toggle($0)) }
            case .choice(let all):
                Dropdown(label: setting.label, height: 26, items: { all.enumerated().map { i, c in .init(id: i, title: words(c), icon: nil, picked: value == .choice(c)) { model.set(setting.id, .choice(c)) } } }) {
                    if case .choice(let c) = value { Text(words(c)).lineLimit(1) }
                }
                .frame(width: 128)
            }
        }
        .padding(.leading, 4).padding(.trailing, 12).frame(height: 32).contentShape(Rectangle()).help(setting.help)
    }
    @ViewBuilder private func field(_ unit: String) -> some View {
        if case .number(let v) = value { NumberField(label: setting.label, value: v, unit: v == 0 && setting.id.hasSuffix("ineWidth") ? "auto" : unit, digits: 3) { model.set(setting.id, .number($0)) }.frame(width: unit.count > 3 ? 96 : 80) }
    }
}
