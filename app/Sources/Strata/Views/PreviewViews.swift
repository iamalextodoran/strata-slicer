import EngineKit
import Render
import StrataCore
import SwiftUI

/// Slice, then what came out: time, filament, cost, and the file.
struct SliceCard: View {
    let model: AppModel
    var body: some View {
        let s = model.slicing, empty = model.workspace.scene.models.isEmpty, current = model.sliceIsCurrent
        if let g = model.viewing { FileCard(model: model, g: g) } else { Card {
            VStack(alignment: .leading, spacing: 10) {
                if let p = s.progress {
                    HStack { Text(p.stage == .preparing ? "Preparing" : p.stage == .slicing ? "Slicing" : "Writing G-code").font(.system(size: 13, weight: .semibold)); Spacer(); Text("\(Int(p.fraction * 100)) %").monospacedDigit().foregroundStyle(Color.muted) }
                    GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Color.surface3); Capsule().fill(Color.accent).frame(width: max(5, g.size.width * p.fraction)) } }.frame(height: 5).animation(.linear(duration: 0.1), value: p.fraction)
                    StrataButton("Stop", icon: .stop, height: 32) { s.cancel() }.wide()
                } else {
                    if let f = s.failure {
                        HStack(alignment: .top, spacing: 8) { IconView(.warning, size: 14).foregroundStyle(Color.danger); Text(f).font(.system(size: 12)).lineLimit(8).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                    } else if let r = s.last {
                        Numbers(r: r, prices: model.prices).opacity(current ? 1 : 0.45)
                        if !current { Text("Out of date: something changed since.").font(.system(size: 11)).foregroundStyle(Color.muted) }
                        else { ForEach(r.warnings, id: \.self) { w in HStack(alignment: .top, spacing: 7) { IconView(.warning, size: 13).foregroundStyle(Color.accentText); Text(w).font(.system(size: 11)).lineLimit(5).fixedSize(horizontal: false, vertical: true) }.help(w) } }
                    }
                    if current {
                        SaveButtons(model: model)
                        if model.mode == .prepare { StrataButton("Preview", icon: .eye, height: 34) { model.mode = .preview }.wide() }
                    } else {
                        StrataButton(s.last == nil ? "Slice" : "Slice again", icon: .slice, kind: .primary, height: 34, help: "Slice  ⌘R") { model.slice() }.wide().disabled(empty)
                    }
                }
                if model.workspace.plates.count(where: { !$0.scene.models.isEmpty }) > 1 { AllPlatesPart(model: model) }
            }
            .padding(12)
        } }
    }
    struct Numbers: View {
        let r: Sliced, prices: Prices
        var body: some View {
            let c = prices.cost(grams: r.grams, seconds: r.printTime)
            VStack(spacing: 7) {
                row(.time, "Time", duration(r.printTime), big: true)
                row(.weight, "Filament", "\(short(r.grams, digits: 1)) g · \(short(r.meters, digits: 1)) m")
                // with several heads, what each one uses
                ForEach(r.filaments, id: \.head) { f in
                    HStack(spacing: 8) {
                        Circle().fill(Color(filament: f.material.color, head: f.head)).frame(width: 9, height: 9).padding(.leading, 3)
                        Text("Head \(f.head + 1) · \(f.material.name)").foregroundStyle(Color.muted).lineLimit(1)
                        Spacer()
                        Text("\(short(f.grams, digits: 1)) g").monospacedDigit()
                    }
                    .font(.system(size: 11))
                }
                row(.layers, "Layers", "\(r.layers.count)")
                Color.line.frame(height: 1).padding(.vertical, 2)
                row(.material, "Filament cost", prices.text(c.filament))
                row(.fast, "Electricity", prices.text(c.electricity)).help("\(short(r.printTime / 3600 * prices.watts / 1000, digits: 2)) kWh")
                row(.cost, "Total", prices.text(c.total), big: true)
            }
        }
        private func row(_ i: Icon, _ title: String, _ value: String, big: Bool = false) -> some View {
            HStack(spacing: 8) { IconView(i, size: 14).foregroundStyle(Color.muted); Text(title).foregroundStyle(Color.muted); Spacer(); Text(value).fontWeight(big ? .semibold : .medium).monospacedDigit() }.font(.system(size: big ? 13 : 12))
        }
    }
}

/// A G-code file that's only looked at.
struct FileCard: View {
    let model: AppModel, g: ReadGCode
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) { IconView(.eye, size: 14).foregroundStyle(Color.accent); Text(g.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle) }.help(g.name)
                Text(g.maker.map { "Made with \($0). Your bed hasn't changed." } ?? "Only to look at. Your bed hasn't changed.").font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                row("Time", (g.timeIsCounted ? "about " : "") + duration(g.time)).help(g.timeIsCounted ? "Counted from its moves. The printer takes longer." : "As the file says")
                row("Filament", "\(short(g.filament / 1000, digits: 2)) m")
                row("Layers", "\(g.layers.count)")
                row("Size", "\(short(g.bounds.size.x, digits: 0)) × \(short(g.bounds.size.y, digits: 0)) × \(short(g.bounds.max.z, digits: 1)) mm")
                if g.heads.count > 1 { row("Heads", g.heads.sorted().map { "\($0 + 1)" }.joined(separator: ", ")) }
                if let r = model.viewingReport, let first = (r.dangers + r.warnings).first {
                    HStack(alignment: .top, spacing: 7) {
                        IconView(.warning, size: 13).foregroundStyle(r.dangers.isEmpty ? Color.accentText : .danger)
                        Text("On your \(model.workspace.printer.name): \(first)").font(.system(size: 11)).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    }
                }
                StrataButton("Close", icon: .close, height: 32) { model.closeGCode() }.wide().padding(.top, 3)
            }
            .padding(12)
        }
    }
    private func row(_ title: String, _ value: String) -> some View { HStack { Text(title).foregroundStyle(Color.muted); Spacer(); Text(value).fontWeight(.medium).monospacedDigit() }.font(.system(size: 12)) }
}

extension StrataButton {
    /// As wide as there's room for.
    func wide() -> some View { frame(maxWidth: .infinity).environment(\.wideButton, true) }
}
extension EnvironmentValues {
    @Entry var wideButton = false
    /// The side where a button touches another one in its group.
    @Entry var joinedEdge: HorizontalEdge?
    /// Buttons in something rounder than a card follow its corners: its radius less the space around the button.
    @Entry var buttonRadius: CGFloat = 10
}

/// Saves to the card that's in the Mac, or to disk without one. The arrow has the other places.
struct SaveButtons: View {
    let model: AppModel
    @State private var frame = CGRect.zero
    var body: some View {
        let card = model.cards.first
        HStack(spacing: 1) {
            Group {
                if let card { StrataButton("Save to \(card.name)", icon: .save, kind: .primary, height: 34, help: "Save to \(card.name)  ⇧⌘E") { model.save(to: card) }.wide() }
                else { StrataButton("Save G-code", icon: .save, kind: .primary, height: 34, help: "Choose where to save the G-code") { model.chooseExport() }.wide() }
            }
            .environment(\.joinedEdge, .trailing)
            StrataButton(icon: .down, kind: .primary, height: 34, help: "More ways to save") { DropdownList.shared.show(others(), under: frame) }
                .environment(\.joinedEdge, .leading)
        }
        .disabled(model.savingToCard)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
    private func others() -> [DropdownList.Item] {
        var items = model.cards.dropFirst().enumerated().map { i, c in DropdownList.Item(id: i, title: "Save to \(c.name)", icon: .save) { model.save(to: c) } }
        if !model.cards.isEmpty { items.append(.init(id: 100, title: "Save G-code…", icon: .open) { model.chooseExport() }) }
        if model.slicing.all.ready.count > 1 {
            if let c = model.cards.first { items.append(.init(id: 103, title: "Save all plates to \(c.name)", icon: .layers) { model.saveAll(to: c.folder, card: c) }) }
            items.append(.init(id: 104, title: "Save all plates…", icon: .layers) { model.chooseExportAll() })
        }
        items.append(.init(id: 101, title: model.preferences.servers.isEmpty ? "Check and export…" : "Export or send…", icon: .export) { model.showExport() })
        items.append(.init(id: 102, title: "For another slicer (3MF)…", icon: .export) { model.chooseProjectExport() })
        return items
    }
}

/// What the colors mean. Click a kind of line to hide it.
struct Legend: View {
    let model: AppModel
    var body: some View {
        if let d = model.drawing {
            Card {
                VStack(alignment: .leading, spacing: 0) {
                    let open = model.preferences.colorsOpen
                    HStack(spacing: 6) {
                        let several = (model.shownSlice?.filaments.count ?? 0) > 1
                        Dropdown(label: "Colors", height: 26, items: { PathColor.allCases.filter { $0 != .filament || several }.enumerated().map { i, c in .init(id: i, title: c.title, icon: nil, picked: c == model.pathColor) { model.pathColor = c } } }) { Text(model.pathColor.title).fontWeight(.medium) }
                        StrataButton(icon: .right, kind: .ghost, height: 26, on: open, help: open ? "Fold the colors away" : "What the colors mean") { withAnimation(.snappy) { model.preferences.colorsOpen.toggle() } }
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .padding(6).overlay(alignment: .bottom) { if open { Color.line.frame(height: 1) } }
                    if !open {
                        // folded: one row of the colors that are there, still clickable
                        if model.pathColor == .type {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 14, maximum: 14), spacing: 2)], alignment: .leading, spacing: 2) {
                                ForEach(d.shares, id: \.feature) { s in
                                    let on = !model.hiddenKinds.contains(s.feature)
                                    Button { if model.hiddenKinds.remove(s.feature) == nil { model.hiddenKinds.insert(s.feature) } } label: {
                                        RoundedRectangle(cornerRadius: 2.5).fill(Color(hex: s.feature.color.hex)).frame(width: 10, height: 10).opacity(on ? 1 : 0.25).padding(2).contentShape(Rectangle())
                                    }
                                    .buttonStyle(Reach()).buttonStyle(.plain).help("\(s.feature.title): click to \(on ? "hide" : "show")").accessibilityLabel(s.feature.title).accessibilityValue(on ? "Shown" : "Hidden")
                                }
                            }
                            .padding(.horizontal, 8).padding(.bottom, 7)
                        } else if model.pathColor == .filament {
                            HStack(spacing: 4) {
                                ForEach(model.shownSlice?.filaments ?? [], id: \.head) { f in
                                    RoundedRectangle(cornerRadius: 2.5).fill(Color(filament: f.material.color, head: f.head)).frame(width: 10, height: 10).padding(2).help("Head \(f.head + 1): \(f.material.name)")
                                }
                            }
                            .padding(.horizontal, 8).padding(.bottom, 7)
                        } else if d.ranges[model.pathColor] != nil {
                            LinearGradient(colors: PathView.scale.map { Color(hex: $0) }, startPoint: .leading, endPoint: .trailing).frame(height: 6).clipShape(Capsule()).padding(.horizontal, 10).padding(.bottom, 9)
                        }
                    } else if model.pathColor == .type {
                        let total = max(1e-9, d.shares.reduce(0) { $0 + $1.seconds })
                        VStack(spacing: 0) {
                            ForEach(d.shares, id: \.feature) { s in
                                Kind(color: Color(hex: s.feature.color.hex), title: s.feature.title, value: percent(s.seconds / total), on: !model.hiddenKinds.contains(s.feature)) { if model.hiddenKinds.remove(s.feature) == nil { model.hiddenKinds.insert(s.feature) } }
                                    .help("\(percent(s.seconds / total)) of the printing time. Click to \(model.hiddenKinds.contains(s.feature) ? "show" : "hide")")
                            }
                            Kind(color: Color(hex: Feature.travel.color.hex), title: "Travel", value: "", on: model.showsTravel) { model.showsTravel.toggle() }.help("Moves without printing")
                        }
                        .padding(4)
                    } else if model.pathColor == .filament, let s = model.shownSlice {
                        VStack(spacing: 0) {
                            ForEach(s.filaments, id: \.head) { f in
                                Kind(color: Color(filament: f.material.color, head: f.head), title: "Head \(f.head + 1) · \(f.material.name)", value: "\(short(f.grams, digits: 1)) g", on: true) {}
                                    .help("\(short(f.meters, digits: 2)) m of \(f.material.name)")
                            }
                        }
                        .padding(4)
                    } else if let r = d.ranges[model.pathColor] {
                        VStack(spacing: 5) {
                            LinearGradient(colors: PathView.scale.map { Color(hex: $0) }, startPoint: .leading, endPoint: .trailing).frame(height: 10).clipShape(Capsule())
                            HStack { ForEach(0..<3) { i in if i > 0 { Spacer() }; Text(model.pathColor.text(r.lowerBound + (r.upperBound - r.lowerBound) * Double(i) / 2)).monospacedDigit() } }.font(.system(size: 11)).foregroundStyle(Color.muted)
                        }
                        .padding(12)
                    }
                }
                .frame(width: model.preferences.colorsOpen ? 230 : 170)
            }
        }
    }
    private func percent(_ t: Double) -> String { t < 0.005 ? "< 1 %" : "\(Int((t * 100).rounded())) %" }
    private struct Kind: View {
        var color: Color, title: String, value: String, on: Bool, toggle: () -> Void
        @State private var over = false
        var body: some View {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 11, height: 11).opacity(on ? 1 : 0.3)
                    Text(title).foregroundStyle(on ? Color.fg : .muted).lineLimit(1)
                    Spacer()
                    if on || over { Text(over ? "" : value).foregroundStyle(Color.muted).monospacedDigit() }
                    if over || !on { IconView(on ? .eye : .eyeOff, size: 13).foregroundStyle(Color.muted) }
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 25)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(over ? Color.surface2 : .clear)).contentShape(Rectangle())
            }
            .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

extension Color {
    /// A filament's color, like #F97316, or the head's standard one.
    init(filament hex: String?, head: Int) {
        let text = hex.flatMap { Head.isColor($0) ? $0 : nil } ?? Head.standard(head).color
        self.init(hex: UInt32(text.dropFirst(), radix: 16) ?? 0xA9ADB8)
    }
}
extension Color { init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) } }
extension PathColor {
    var title: String { switch self { case .type: "Kind of line"; case .speed: "Speed"; case .flow: "Flow"; case .fan: "Fan"; case .layerTime: "Layer time"; case .filament: "Filament" } }
    func text(_ v: Double) -> String {
        switch self { case .type, .filament: ""; case .speed: "\(short(v, digits: 0)) mm/s"; case .flow: "\(short(v, digits: 1)) mm³/s"; case .fan: "\(short(v, digits: 0)) %"; case .layerTime: duration(v) }
    }
}

/// Which layers are shown. The lower handle stays small until you raise it.
struct LayerBar: View {
    let model: AppModel
    @State private var grabbed: Int?
    var body: some View {
        if let d = model.drawing {
            let last = d.layers.count - 1, lo = min(model.layers.lowerBound, last), hi = min(model.layers.upperBound, last), single = lo == hi && last > 0
            Card {
                VStack(spacing: 4) {
                    LayerNumber(value: hi + 1) { model.layers = min(lo, max(0, min(last, $0 - 1)))...max(0, min(last, $0 - 1)) }
                    Text("\(short(d.layers[hi].z, digits: 1)) mm").font(.system(size: 11)).monospacedDigit().lineLimit(1).fixedSize().foregroundStyle(Color.muted)
                    GeometryReader { g in
                        let h = g.size.height - 14, y = { (l: Int) -> Double in 7 + h * (1 - Double(l) / Double(max(1, last))) }
                        ZStack(alignment: .top) {
                            Capsule().fill(Color.surface3).frame(width: 4).frame(maxHeight: .infinity)
                            Capsule().fill(Color.accent).frame(width: 4, height: max(4, y(lo) - y(hi))).offset(y: y(hi))
                            // pauses and filament changes, at the layer they come before
                            ForEach(model.workspace.scene.pauses, id: \.z) { p in
                                if let l = model.shownSlice.flatMap({ Workspace.layer(of: p, in: $0.layers) }) {
                                    Capsule().fill(p.kind == .pause ? Color.accent : Color.good).frame(width: 18, height: 3).offset(y: y(l - 1) - 1.5)
                                        .help("\(p.kind == .pause ? "Pause" : "Filament change") before layer \(l)")
                                }
                            }
                            thumb(lo == 0 && grabbed != 0 ? 8 : 14, y(lo))
                            thumb(14, y(hi))
                        }
                        .frame(maxWidth: .infinity)
                        .overlay {
                            DragArea { at, phase in
                                let l = max(0, min(last, Int(((1 - (at.y - 7) / max(1, h)) * Double(last)).rounded())))
                                if phase == .began { let a = abs(at.y - y(lo)); grabbed = single ? 2 : a < 9 && a < abs(at.y - y(hi)) ? 0 : 1 }
                                let new = grabbed == 2 ? l...l : grabbed == 0 ? min(l, hi)...hi : min(lo, l)...l
                                if new != model.layers { model.layers = new }
                                if phase == .ended { grabbed = nil }
                            }
                        }
                    }
                    .accessibilityElement().accessibilityLabel("Shown layers").accessibilityValue("\(lo + 1) to \(hi + 1) of \(last + 1)").accessibilityAdjustableAction { model.step(layers: $0 == .increment ? 1 : -1) }
                    if lo > 0 && !single { LayerNumber(value: lo + 1) { model.layers = max(0, min(hi, $0 - 1))...hi } }
                    StrataButton(icon: .layer, kind: .ghost, height: 26, on: single, help: single ? "Show all layers below" : "Only this layer") { model.layers = single ? 0...hi : hi...hi }
                    let here = model.pause(before: hi + 1)
                    StrataButton(icon: .pause, kind: .ghost, height: 26, on: here?.kind == .pause, help: here?.kind == .pause ? "Take away the pause before layer \(hi + 1)" : "Pause before layer \(hi + 1), to drop something in") { model.pause(.pause) }
                        .disabled(hi == 0 || model.viewing != nil || !model.sliceIsCurrent || here?.kind == .filament)
                    StrataButton(icon: .filament, kind: .ghost, height: 26, on: here?.kind == .filament, help: here?.kind == .filament ? "Take away the filament change before layer \(hi + 1)" : "Change filament before layer \(hi + 1)") { model.pause(.filament) }
                        .disabled(hi == 0 || model.viewing != nil || !model.sliceIsCurrent || here?.kind == .pause)
                }
                .padding(.vertical, 8).padding(.horizontal, 4)
            }
            .frame(width: 50).frame(maxHeight: 520).help("↑ and ↓ move one layer, with ⇧ ten")
            .onAppear { model.hint(.layers) }
        }
    }
    private func thumb(_ size: Double, _ y: Double) -> some View { Circle().fill(.white).overlay(Circle().strokeBorder(Color.accent, lineWidth: 2)).shadow(color: .black.opacity(0.15), radius: 1, y: 1).frame(width: size, height: size).offset(y: y - size / 2) }
    private struct LayerNumber: View {
        var value: Int, change: (Int) -> Void
        @State private var editing = false
        var body: some View {
            LineInput(label: "Layer", text: "\(value)", alignment: .center, editing: $editing) { if let v = Int($0) { change(v) } }.frame(width: 40, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(editing ? Color.surface : .surface2)).overlay { if editing { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accent) } }
        }
    }
}

/// Follows the nozzle through the top layer.
struct MoveBar: View {
    let model: AppModel
    /// Where there's little room: only the time it has got to.
    var compact = false
    var body: some View {
        if let d = model.drawing {
            let count = d.layers[min(model.layers.upperBound, d.layers.count - 1)].pointCount, n = model.points ?? count
            Card(radius: 13) {
                HStack(spacing: 10) {
                    Button { model.togglePlay() } label: { IconView(model.playing ? .pause : .play, size: 14).foregroundStyle(model.timeline == nil ? Color.muted : .accent).frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(Reach()).buttonStyle(.plain).disabled(model.timeline == nil).help(model.playing ? "Pause  P" : "Play the print  P").accessibilityLabel(model.playing ? "Pause" : "Play the print")
                    Dropdown(label: "Playback speed", height: 24, items: { [1.0, 5, 20, 100, 500].enumerated().map { i, v in .init(id: i, title: "\(Int(v))×", icon: nil, picked: model.playSpeed == v) { model.playSpeed = v } } }) {
                        Text("\(Int(model.playSpeed))×").font(.system(size: 11)).monospacedDigit()
                    }
                    .frame(width: 64).help("How much faster than the printer")
                    StrataSlider(label: "Position in the layer", value: Double(n), range: 1...Double(max(2, count)), step: 1) { v, _ in model.points = Int(v) >= count ? nil : Int(v) }
                    if let t = model.shownTime {
                        Text(compact ? clock(t.now) : "\(clock(t.now)) of \(clock(t.total))").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.muted).frame(width: compact ? 56 : 118, alignment: .trailing)
                            .help(model.points == nil ? "Whole layer" : "Line \(n) of \(count)")
                    } else {
                        Text(model.points == nil ? "Whole layer" : "\(n) of \(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.muted).frame(width: 92, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 12).frame(height: 36)
            }
            .frame(maxWidth: 520).help("← and → move one line, with ⇧ ten. P plays the print.")
        }
    }
}

/// 1:02:03, or 2:03 under an hour.
func clock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds).rounded()), h = s / 3600, m = s / 60 % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s % 60) : String(format: "%d:%02d", m, s % 60)
}
