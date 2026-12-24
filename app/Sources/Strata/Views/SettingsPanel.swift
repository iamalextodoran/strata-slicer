import EngineKit
import StrataCore
import SwiftUI

extension Setting.Group {
    var title: String {
        switch self {
        case .layers: "Layers"; case .walls: "Walls, top and bottom"; case .infill: "Infill"; case .supports: "Supports"; case .adhesion: "Adhesion"; case .material: "Material"; case .cooling: "Cooling"
        case .speed: "Speed"; case .acceleration: "Acceleration"; case .travel: "Travel"; case .fit: "Exact sizes"; case .special: "Special"; case .heads: "Heads"; case .printer: "Printer"
        }
    }
    var icon: Icon {
        switch self {
        case .layers: .layers; case .walls: .walls; case .infill: .infill; case .supports: .supports; case .adhesion: .adhesion; case .material: .material; case .cooling: .fan
        case .speed: .speed; case .acceleration: .accel; case .travel: .travel; case .fit: .fit; case .special: .special; case .heads: .filament; case .printer: .printer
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
        let expert = model.preferences.expert, scoped = !model.scopedModels.isEmpty
        VStack(spacing: 0) {
            // hidden, not gone, so the buttons below stay where they are
            ProfileBar(model: model).opacity(scoped ? 0 : 1).allowsHitTesting(!scoped).accessibilityHidden(scoped)
                .overlay { if scoped { ModelBar(model: model) } }
                .padding(10)
            Color.line.frame(height: 1)
            VStack(spacing: 6) {
                ScopeRow(model: model)
                Segments(all: [(false, "Simple"), (true, "Expert")], picked: expert, wide: true) { model.preferences.expert = $0 }
            }
            .padding(10)
            if expert {
                TextBox(label: "Search settings", text: search, hint: "Search settings   /", icon: .search, live: { search = $0 }).padding(.horizontal, 10).padding(.bottom, 10).id("search\(model.searches)")
                    .background(SearchFocus(count: model.searches))
            }
            Color.line.frame(height: 1)
            ScrollView {
                if expert { ExpertSettings(model: model, search: search.trimmingCharacters(in: .whitespaces)) } else { SimpleSettings(model: model) }
                // for the whole print only. The simple list ends with a line of its own.
                if !scoped, !expert || search.isEmpty { if expert { Color.line.opacity(0.7).frame(height: 1) }; LayerChanges(model: model) }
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
                // not in the window yet, when "/" is also what opens the panel
                guard let w = v.window else { if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(left - 1) } }; return }
                if let f = w.contentView.flatMap(find) {
                    // Having it isn't the end: this can still be the old box.
                    if (w.firstResponder as? NSText)?.delegate !== f { w.makeFirstResponder(f) }
                }
                if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(left - 1) } }
            }
            DispatchQueue.main.async { attempt(6) }
        }
    }
}

/// The print's settings, or the selected models' own.
struct ScopeRow: View {
    let model: AppModel
    var body: some View {
        let scene = model.workspace.scene, scoped = !model.scopedModels.isEmpty, can = model.mode == .prepare && !scene.selection.isEmpty
        HStack(spacing: 2) {
            half("Whole print", .models, on: !scoped) { model.settingsForSelection = false }
                .help("Changes go to everything on the bed")
            half(can ? model.selectionName : model.mode == .preview ? "One model" : "Select a model", .box, on: scoped) { model.settingsForSelection = true }
                .disabled(!can).opacity(can ? 1 : 0.5)
                .help(can ? "Changes go to \(model.selectionName) alone" : model.mode == .preview ? "In Prepare, a model can have its own settings" : "Select a model to give it its own settings")
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.surface2))
        .accessibilityElement(children: .contain).accessibilityLabel("Settings for")
    }
    private func half(_ title: String, _ icon: Icon, on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack(spacing: 6) { IconView(icon, size: 13); Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle) }
                .foregroundStyle(on ? Color.accentText : .fg).padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 26)
                .background { if on { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.surface).shadow(color: .black.opacity(0.12), radius: 1.5, y: 1) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension AppModel {
    var selectionName: String {
        let s = workspace.scene
        return s.selection.count == 1 ? s[s.selection.first!]?.name ?? "Model" : "\(s.selection.count) models"
    }
}

/// In the profile's place while the panel is about one model: the profile and the filament belong to the whole print.
private struct ModelBar: View {
    let model: AppModel
    var body: some View {
        let own = Set(model.scopedModels.flatMap { $0.settings.changed.keys }).count
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.selectionName).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(own == 0 ? "Same settings as the whole print" : "\(own) \(own == 1 ? "setting" : "settings") of its own").font(.system(size: 11)).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 4)
            StrataButton(icon: .reset, kind: .ghost, height: 28, help: "Follow the whole print again") { model.resetModelSettings() }.disabled(own == 0)
        }
        .padding(.leading, 10).padding(.trailing, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accent.opacity(0.1)))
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
                StrataButton(icon: .save, kind: .ghost, height: 28, help: "Save the profile  ⌥⌘S") { model.saveProfile() }.disabled(!now.isChanged)
            }
            Dropdown(label: "Material", items: materials) { IconView(.material, size: 13).foregroundStyle(Color.muted); Text(now.setup.material.name).lineLimit(1) }
            if model.workspace.heads.count > 1 { HeadsRow(model: model).tourSpot(.heads) }
        }
    }
    private func profiles() -> [DropdownList.Item] {
        let now = model.now, l = model.workspace.library
        var items = now.profiles.enumerated().map { i, n in DropdownList.Item(id: i, title: n, detail: (try? l.profile(n))?.note ?? "Your own", icon: nil, picked: n == now.profile.name) { model.attempt { try model.workspace.use(profile: n) } } }
        items.append(.init(id: 1000, title: "Save as…", icon: .add, line: true) { model.dialog = .saveProfile })
        items.append(.init(id: 1002, title: "Import…", icon: .open) { model.chooseProfileImport() })
        items.append(.init(id: 1003, title: "Export…", icon: .export) { model.chooseProfileExport() })
        if now.origin != .builtIn { items.append(.init(id: 1001, title: now.origin == .own ? "Delete \(now.profile.name)" : "Restore the original", icon: now.origin == .own ? .trash : .reset, danger: now.origin == .own) { model.deleteProfile() }) }
        return items
    }
    private func materials() -> [DropdownList.Item] {
        model.workspace.library.materials.enumerated().map { i, m in .init(id: i, title: m.name, detail: "\(short(m.temp))° nozzle, \(short(m.bedTemp))° bed", icon: nil, picked: m.name == model.now.setup.material.name) { model.attempt { try model.workspace.use(material: m.name) } } }
            + [.init(id: 1000, title: "Calibrate…", icon: .checks, line: true) { model.dialog = .calibrate }] + forget()
    }
    /// Takes back what calibrating changed.
    private func forget() -> [DropdownList.Item] {
        let name = model.now.setup.material.name, origin = model.workspace.library.origin(material: name)
        if origin == .builtIn { return [] }
        return [.init(id: 1001, title: origin == .own ? "Delete \(name)" : "Restore the original", icon: origin == .own ? .trash : .reset, danger: origin == .own) {
            Task { if origin == .changed { model.attempt { try model.workspace.deleteMaterial(name) } }
                else if await model.ask("Delete the filament “\(name)”? This can't be undone.", yes: "Delete", who: "Strata", .destructive) { model.attempt { try model.workspace.deleteMaterial(name) } } }
        }]
    }
}

/// In the top bar: it decides the bed, the heads and the G-code for everything.
struct PrinterMenu: View {
    let model: AppModel, narrow: Bool
    var body: some View {
        let p = model.now.setup.printer, name = p.name, least = p.nozzles.min()!, most = p.nozzles.max()!, sizes = least == most ? short(least) : "\(short(least))–\(short(most))"
        let text = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        Dropdown(label: "Printer", items: printers) { IconView(.printer, size: 13).foregroundStyle(Color.muted); Text(name).lineLimit(1); if !narrow { Text(sizes).foregroundStyle(Color.muted).fixedSize() } }
            .frame(width: narrow ? min(170, ceil(text) + 70) : min(240, ceil(text) + 82 + CGFloat(sizes.count) * 7.5)).help("The printer: \(name), \(sizes) mm nozzle")
    }
    private func printers() -> [DropdownList.Item] {
        model.workspace.library.printers.enumerated().map { i, p in .init(id: i, title: p.name, detail: "\(short(p.width)) × \(short(p.depth)) × \(short(p.height)) mm, \(short(p.nozzle)) nozzle", icon: nil, picked: p.name == model.now.setup.printer.name) { model.attempt { try model.workspace.use(printer: p.name) } } }
            + [.init(id: 1001, title: "Nozzles…", icon: .layer, line: true) { model.printerPage = 1; model.dialog = .printer }, .init(id: 1000, title: "Printer settings…", icon: .edit) { model.dialog = .printer }]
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
        let nozzle = model.now.setup.printer.nozzles.min()!          // the choices suit the smallest one
        let now = model.shown, h = now.number("layerHeight"), follows = now.isOn("adaptiveLayers"), walls = now.number("walls"), infill = now.number("infill"), pattern = now.choice("infillPattern")
        VStack(spacing: 0) {
            Block(.layers, "Layer height", aside: follows ? "Varies" : h <= nozzle * 0.35 ? "Fine detail, slow" : h <= nozzle * 0.45 ? "Detailed" : h <= nozzle * 0.55 ? "Standard" : h <= nozzle * 0.65 ? "Faster" : "Draft, fastest") {
                let all = [30.0, 40, 50, 60, 70, 80].map { ($0 * nozzle).rounded() / 100 }
                if !follows { Segments(all: (all.contains(h) ? all : ([h] + all).sorted()).map { ($0, short($0)) }, picked: h, wide: true) { model.set("layerHeight", .number($0)) } }
                HStack(spacing: 8) {
                    Text("Follow the shape").font(.system(size: 12))
                    Spacer()
                    StrataSwitch(label: "Follow the shape", isOn: follows) { follow($0, now) }
                }
                if follows {
                    About(text: "Thin layers where the model curves or slopes, thick ones where it's straight. Smoother domes without slowing down the whole print.", key: "follow")
                    HStack(spacing: 8) {
                        ForEach([("adaptiveThinnest", "Thinnest"), ("adaptiveThickest", "Thickest")], id: \.0) { id, title in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).font(.system(size: 11)).foregroundStyle(Color.muted)
                                NumberField(label: "\(title) layer", value: now.number(id), unit: "mm") { model.set(id, .number($0)) }
                            }
                        }
                    }
                }
            }
            Block(.walls, "Walls", aside: "The main thing for strength") {
                let all = [2.0, 3, 4, 5, 6]
                Segments(all: (all.contains(walls) ? all : ([walls] + all).sorted()).map { ($0, short($0)) }, picked: walls, wide: true) { model.set("walls", .number($0)) }
            }
            Block(.infill, "Infill", aside: patterns.contains { $0.id == pattern } ? nil : words(pattern), guide: .infill) {
                HStack(spacing: 10) {
                    LiveSlider(label: "Infill", value: infill, range: 0...100, step: 5) { model.set("infill", .number($0)) }
                    NumberField(label: "Infill", value: infill, unit: "%", digits: 1) { model.set("infill", .number($0)) }.frame(width: 62)
                }
                HStack(spacing: 3) {
                    ForEach(patterns, id: \.id) { p in
                        Tile(title: p.title, help: p.help, on: p.id == pattern, height: 30) { PatternIcon(id: p.id, density: infill / 100) } pick: { model.set("infillPattern", .choice(p.id)) }
                    }
                }
                if let p = patterns.first(where: { $0.id == pattern }) { About(text: p.about, key: p.id) }
            }
            Block(.supports, "Supports", guide: .supports) { SupportsPicker(model: model) }
            Block(.adhesion, "Adhesion", guide: .adhesion) { AdhesionPicker(model: model) }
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
    }
    /// Organic trees need even layers, so they become the kind that doesn't.
    private func follow(_ on: Bool, _ now: PrintNow) {
        var v: [String: SettingValue] = ["adaptiveLayers": .toggle(on)]
        if on, now.choice("supportTreeStyle") == "organic", now.choice("supportType") == "tree" {
            v["supportTreeStyle"] = .choice("hybrid")
            if now.isOn("supports") { model.tell("Tree supports are the hybrid kind now: organic ones need layers of one height.") }
        }
        model.set(v)
    }
    private let patterns: [(id: String, title: String, help: String, about: String)] = [
        ("gyroid", "Gyroid", "Waves: strong in every direction", "Waves that turn a little every layer. Strong in every direction, a good default for parts that take loads."),
        ("grid", "Grid", "Crossing lines: quick, strong enough for most things", "Lines crossing at right angles. Quick to print and strong enough for most things."),
        ("triangles", "Triangle", "Three directions: stiff", "Lines in three directions, making triangles. Stiff, and holds its shape under side loads."),
        ("honeycomb", "Hex", "Honeycomb: strong and light, slower", "A honeycomb. Strong for its weight, but the zig-zag lines print slower."),
        ("lightning", "Light", "Lightning: the least plastic, only holds up the top", "Branches that only hold up the top surfaces. The least plastic and time, but adds no strength."),
    ]

    private struct Block<C: View>: View {
        var icon: Icon, title: String, aside: String?, guide: Guide?, toggle: Bool?, set: (Bool) -> Void, content: C
        init(_ icon: Icon, _ title: String, aside: String? = nil, guide: Guide? = nil, toggle: Bool? = nil, set: @escaping (Bool) -> Void = { _ in }, @ViewBuilder content: () -> C) { self.icon = icon; self.title = title; self.aside = aside; self.guide = guide; self.toggle = toggle; self.set = set; self.content = content() }
        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    IconView(icon, size: 15).foregroundStyle(Color.accent)
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let aside { Text(aside).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1) }
                    if let guide { WhichOne(guide: guide) }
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

/// A cut through the infill.
struct PatternIcon: View {
    var id: String, density = 0.15
    var body: some View {
        Canvas { c, size in
            // lines get closer as the infill goes up: as drawn at 15 %, about half the space at 100 %
            let f = 0.47 + (1 - min(max(density, 0.05), 1)) * 0.62
            let s = size.width / 30
            c.scaleBy(x: s, y: s)
            c.clip(to: Path(roundedRect: CGRect(x: 1, y: 1, width: 28, height: 28), cornerRadius: 5))
            var p = Path()
            func line(_ a: Double, _ b: Double, _ x: Double, _ y: Double) { p.move(to: CGPoint(x: a, y: b)); p.addLine(to: CGPoint(x: x, y: y)) }
            switch id {
            case "grid": for i in stride(from: -30.0, to: 60, by: 9 * f) { line(i, 0, i + 30, 30); line(i, 30, i + 30, 0) }
            case "triangles": for i in stride(from: -36.0, to: 66, by: 12 * f) { line(i, 30, i + 17.3, 0); line(i, 0, i + 17.3, 30) }; for y in stride(from: 4.6 * f, to: 30, by: 10.4 * f) { line(0, y, 30, y) }
            case "honeycomb":
                for row in 0..<Int(5 / f) + 1 { for col in 0..<Int(5 / f) + 1 {
                    let x = (Double(col) * 9 + (row % 2 == 0 ? 0 : 4.5)) * f - 3, y = Double(row) * 7.8 * f - 1
                    p.addLines((0...6).map { k in let a = Double(k) * .pi / 3 + .pi / 6; return CGPoint(x: x + cos(a) * 5.2 * f, y: y + sin(a) * 5.2 * f) })
                } }
            case "lightning": for (x, d) in [(6.0, 1.0), (15, -1), (24, 1)] { p.move(to: CGPoint(x: x, y: 30)); p.addLine(to: CGPoint(x: x, y: 18)); p.addLine(to: CGPoint(x: x + 4 * d, y: 11)); p.addLine(to: CGPoint(x: x + 4 * d, y: 0)); line(x, 18, x - 3.5 * d, 12); line(x - 3.5 * d, 12, x - 3.5 * d, 5) }
            default:
                for k in -1..<Int(5 / f) + 1 { for i in 0...30 { let q = CGPoint(x: Double(i), y: Double(k) * 8 * f + sin(Double(i) / 30 * 4 * .pi) * 3.6 * f + 3); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }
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
                if g == .heads && model.workspace.heads.count < 2 { return false }       // only for tool changers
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
                    .buttonStyle(Reach()).buttonStyle(.plain).allowsHitTesting(search.isEmpty)
                }
            }
        }
    }
    /// Settings for something that's switched off stay out of the way.
    static func matters(_ id: String, _ now: PrintNow) -> Bool {
        if id == "supportTreeStyle" { return now.isOn("supports") && now.choice("supportType") == "tree" }
        if id.hasPrefix("support"), id != "supports" { return now.isOn("supports") }
        if id.hasPrefix("skirt") { return now.choice("adhesion") == "skirt" }
        if id.hasPrefix("brim") { return now.choice("adhesion") == "brim" }
        if id.hasPrefix("raft") { return now.choice("adhesion") == "raft" }
        if id == "layerHeight" { return !now.isOn("adaptiveLayers") }
        if id.hasPrefix("adaptive"), id != "adaptiveLayers" { return now.isOn("adaptiveLayers") }
        if id == "preciseWall" { return now.choice("wallOrder") == "innerFirst" }
        if id == "fuzzyThickness" || id == "fuzzyDistance" { return now.choice("fuzzySkin") != "none" }
        if id == "maxDetour" { return now.isOn("avoidCrossingWalls") }
        return true
    }
}

struct SettingRow: View {
    let model: AppModel, setting: Setting, value: SettingValue, changed: Bool
    var body: some View {
        let printer = model.workspace.printer, limit = printer.limit(on: setting.id, value)
        HStack(spacing: 6) {
            Button { model.resetSetting(setting.id) } label: { Circle().fill(changed ? Color.accent : .clear).frame(width: 6, height: 6).frame(width: 14, height: 24).contentShape(Rectangle()) }
                .buttonStyle(Reach()).buttonStyle(.plain).disabled(!changed).help(changed ? model.scopedModels.isEmpty ? "Changed. Click to put it back" : "This model's own value. Click to follow the print again" : "").accessibilityLabel(changed ? "Reset \(setting.label)" : "").accessibilityHidden(!changed)
            VStack(alignment: .leading, spacing: 1) {
                Text(setting.label).font(.system(size: 12)).foregroundStyle(changed ? Color.fg : .muted).lineLimit(1).truncationMode(.tail)
                if let limit { Text("Printer limit: \(short(limit))").font(.system(size: 11)).foregroundStyle(Color.accentText).lineLimit(1) }
            }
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
        .padding(.leading, 4).padding(.trailing, 12).frame(height: limit == nil ? 32 : 40).contentShape(Rectangle())
        .help(limit.map { "\(setting.help) Strata never asks the \(printer.name) for more than \(short($0)) mm/s²." } ?? setting.help)
    }
    @ViewBuilder private func field(_ unit: String) -> some View {
        if case .number(let v) = value { NumberField(label: setting.label, value: v, unit: v == 0 && setting.id.hasSuffix("ineWidth") ? "auto" : unit, digits: 3) { model.set(setting.id, .number($0)) }.frame(width: unit.count > 3 ? 96 : 80) }
    }
}

/// What's loaded in each head of a tool changer: click one to change its filament or color, or to print the picked models with it.
struct HeadsRow: View {
    let model: AppModel
    var body: some View {
        let heads = model.workspace.heads, used = model.workspace.headsUsed
        HStack(spacing: 4) {
            ForEach(Array(heads.enumerated()), id: \.offset) { i, h in HeadChip(model: model, head: i, info: h, used: used.contains(i)) }
        }
    }
}

private struct HeadChip: View {
    let model: AppModel, head: Int, info: Head, used: Bool
    @State private var open = false
    @State private var over = false
    var body: some View {
        let material = (try? model.workspace.material(head: head))?.name ?? "?"
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                ZStack {
                    Circle().fill(Color(filament: info.color, head: head))
                    Text("\(head + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(Self.dark(info.color) ? .white : .black)
                }
                .frame(width: 16, height: 16)
                Text(material).font(.system(size: 11, weight: used ? .semibold : .regular)).foregroundStyle(used ? Color.fg : .muted).lineLimit(1)
            }
            .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(over || open ? Color.surface2 : .surface))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }
        .help("Head \(head + 1): \(material)\(used ? ", printing" : ", not used yet")")
        .accessibilityLabel("Head \(head + 1), \(material)")
        .popover(isPresented: $open, arrowEdge: .bottom) { HeadEditor(model: model, head: head, info: info) }
    }
    /// Light text on dark filaments.
    static func dark(_ hex: String) -> Bool {
        guard let v = UInt32(hex.dropFirst(), radix: 16) else { return true }
        return 0.299 * Double(v >> 16 & 255) + 0.587 * Double(v >> 8 & 255) + 0.114 * Double(v & 255) < 150
    }
}

private struct HeadEditor: View {
    let model: AppModel, head: Int, info: Head
    var body: some View {
        let w = model.workspace, now = (try? w.material(head: head))?.name
        VStack(alignment: .leading, spacing: 10) {
            Text("Head \(head + 1)").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("Filament").font(.system(size: 11)).foregroundStyle(Color.muted)
                ForEach(w.library.materials, id: \.name) { m in
                    Button { model.attempt { try w.load(m.name, head: head) } } label: {
                        HStack {
                            Text(m.name).fontWeight(m.name == now ? .semibold : .regular)
                            Spacer()
                            Text("\(short(m.temp))°").foregroundStyle(Color.muted).monospacedDigit()
                            if m.name == now { IconView(.check, size: 12).foregroundStyle(Color.accentText) }
                        }
                        .font(.system(size: 12)).frame(height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(Reach()).buttonStyle(.plain)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Color").font(.system(size: 11)).foregroundStyle(Color.muted)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(20), spacing: 6), count: 8), spacing: 6) {
                    ForEach(Head.colors, id: \.self) { c in
                        Button { model.attempt { try w.color(c, head: head) } } label: {
                            Circle().fill(Color(filament: c, head: head)).overlay(Circle().strokeBorder(c == info.color ? Color.accent : Color.line, lineWidth: c == info.color ? 2 : 1)).frame(width: 20, height: 20)
                        }
                        .buttonStyle(Reach()).buttonStyle(.plain).help(c)
                    }
                }
            }
            let picked = w.scene.selection.count
            StrataButton(picked == 0 ? "Pick models to print with it" : "Print \(picked == 1 ? "the picked model" : "\(picked) models") with head \(head + 1)", kind: .primary, height: 28) {
                model.attempt { try w.print(with: head) }
            }
            .wide().disabled(picked == 0)
            if head < 9 { Text("Or pick models and press \(head + 1).").font(.system(size: 11)).foregroundStyle(Color.muted) }
        }
        .padding(14).frame(width: 240)
    }
}
