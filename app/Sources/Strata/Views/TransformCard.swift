import Render
import StrataCore
import SwiftUI

/// The numbers behind the handles.
struct TransformCard: View {
    let model: AppModel, tool: Tool
    var body: some View {
        Card {
            VStack(spacing: 0) {
                CardHeader(icon: tool.icon, title: tool.title) { model.tool = nil }
                VStack(alignment: .leading, spacing: 8) {
                    switch tool {
                    case .move: MoveFields(model: model)
                    case .rotate: RotateFields(model: model)
                    case .scale: ScaleFields(model: model)
                    case .layFlat:
                        Text("Click the side that should lie on the bed.").foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    case .block: BlockFields(model: model)
                    case .paint: PaintFields(model: model)
                    case .cut: CutFields(model: model)
                    }
                }
                .font(.system(size: 12)).padding(12)
            }
        }
    }
}

private struct AxisLabel: View {
    var axis: Int
    var body: some View { Text(["X", "Y", "Z"][axis]).font(.system(size: 12, weight: .bold)).foregroundStyle(Color.axes[axis]).frame(width: 14) }
}

private struct MoveFields: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, b = w.scene.bounds(of: w.scene.selection), at = [b.center.x, b.center.y, b.min.z]
        ForEach(0..<3, id: \.self) { a in
            HStack(spacing: 8) {
                AxisLabel(axis: a)
                NumberField(label: ["X", "Y", "Z"][a], value: at[a], unit: "mm") { v in model.performOnSelection(.move(x: a == 0 ? v : nil, y: a == 1 ? v : nil, z: a == 2 ? v : nil)) }
            }
        }
        HStack(spacing: 6) {
            StrataButton("Center", icon: .center) { model.performOnSelection(.center) }
            StrataButton("Drop to bed", icon: .layFlat) { model.performOnSelection(.dropToBed) }
        }
        .padding(.top, 2)
    }
}

private struct RotateFields: View {
    let model: AppModel
    @State private var by = 90.0
    var body: some View {
        HStack(spacing: 8) {
            Text("Turn by").foregroundStyle(Color.muted)
            NumberField(label: "Degrees", value: by, unit: "°", digits: 1) { by = max(0.1, min(360, abs($0))) }
        }
        ForEach(0..<3, id: \.self) { a in
            HStack(spacing: 8) {
                AxisLabel(axis: a)
                if model.workspace.selected.count == 1, let m = model.workspace.selected.first { Text("\(short(m.rotation[a], digits: 1))°").foregroundStyle(Color.muted).monospacedDigit() }
                Spacer()
                StrataButton(icon: .reset, help: "Turn \(short(by, digits: 1))° counterclockwise around \(["X", "Y", "Z"][a])") { model.performOnSelection(.turn(Axis(rawValue: a)!, degrees: by)) }
                StrataButton(icon: .turn, help: "Turn \(short(by, digits: 1))° clockwise around \(["X", "Y", "Z"][a])") { model.performOnSelection(.turn(Axis(rawValue: a)!, degrees: -by)) }
            }
        }
        StrataButton("Reset rotation") { model.performOnSelection(.resetRotation) }.padding(.top, 2)
    }
}

private struct ScaleFields: View {
    let model: AppModel
    var body: some View {
        if let m = model.workspace.selected.first {
            // With more than one picked, the numbers are of the first one, and typing sets all of them.
            let size = m.size, scale = m.scale
            ForEach(0..<3, id: \.self) { a in
                HStack(spacing: 8) {
                    AxisLabel(axis: a)
                    NumberField(label: "Size \(["X", "Y", "Z"][a])", value: size[a], unit: "mm") { v in
                        model.performOnSelection(.resize(x: a == 0 ? v : nil, y: a == 1 ? v : nil, z: a == 2 ? v : nil, proportional: model.keepProportions))
                    }
                    NumberField(label: "Scale \(["X", "Y", "Z"][a])", value: scale[a] * 100, unit: "%", digits: 1) { v in
                        let f = v / 100, all = model.keepProportions ? f / scale[a] : 1
                        model.performOnSelection(.scale(x: a == 0 ? f : model.keepProportions ? scale.x * all : nil, y: a == 1 ? f : model.keepProportions ? scale.y * all : nil, z: a == 2 ? f : model.keepProportions ? scale.z * all : nil))
                    }
                }
            }
            HStack(spacing: 8) {
                StrataSwitch(label: "Keep proportions", isOn: model.keepProportions) { model.keepProportions = $0 }
                Text("Keep proportions")
            }
            .padding(.vertical, 2)
            HStack(spacing: 6) {
                StrataButton("Reset") { model.performOnSelection(.resetScale) }
                Spacer()
                IconView(.mirror, size: 14).foregroundStyle(Color.muted)
                ForEach(0..<3, id: \.self) { a in
                    Button { model.performOnSelection(.mirror(Axis(rawValue: a)!)) } label: { Text(["X", "Y", "Z"][a]).foregroundStyle(Color.axes[a]) }
                        .buttonStyle(Reach()).buttonStyle(StrataButtonStyle(square: true)).help("Mirror along \(["X", "Y", "Z"][a])").accessibilityLabel("Mirror along \(["X", "Y", "Z"][a])")
                }
            }
        }
    }
}

private struct BlockFields: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, kind = model.boxKind, count = w.scene.models.reduce(0) { $0 + $1.bounds(kind).count }
        Segments(all: [(SupportBox.blocker, "Block"), (.enforcer, "Add")], picked: kind, wide: true) { model.boxKind = $0 }
        Text(kind == .blocker ? "Click a model where supports must not grow. Click a red box to take it away."
             : "Click a model where supports must grow. With supports off, they grow only there. Click a green box to take it away.")
            .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Text("Box size").foregroundStyle(Color.muted)
            Spacer()
            NumberField(label: "Box size", value: model.blockerSize, unit: "mm", digits: 1) { model.blockerSize = min(200, max(1, $0)) }.frame(width: 80)
        }
        if kind == .blocker, !w.isOn("supports") { Text("Supports are off, so blockers do nothing until they're on.").foregroundStyle(Color.accentText).fixedSize(horizontal: false, vertical: true) }
        if count > 0 {
            HStack {
                Text("\(count) \(kind == .blocker ? "blocker" : "enforcer")\(count == 1 ? "" : "s")").foregroundStyle(Color.muted)
                Spacer()
                StrataButton("Remove all", icon: .trash, height: 26) { model.attempt { try w.removeAllBoxes(kind) } }
            }
        }
    }
}

private struct CutFields: View {
    let model: AppModel
    private struct Job: Equatable { var cut: Cut, model: Model }
    private static let places = [(0.25, "1/4"), (1.0 / 3, "1/3"), (0.5, "1/2"), (2.0 / 3, "2/3"), (0.75, "3/4")]
    var body: some View {
        if let cut = model.cut, let m = model.workspace.selected.first {
            let a = cut.axis.rawValue, b = m.bounds, usual = Cut.usual(cut.axis)
            Segments(all: [(Axis.z, "Level"), (.x, "Left, right"), (.y, "Front, back")], picked: cut.axis, wide: true) { model.cutAxis = $0; model.cutPlan = nil }
            HStack(spacing: 8) {
                StrataSlider(label: "Where to cut", value: model.cutPart, range: 0.01...0.99, step: 0.001) { v, _ in model.cutPart = v }
                NumberField(label: "Cut at", value: cut.at, unit: "mm") { model.cutPart = max(0, min(1, ($0 - b.min[a]) / max(1e-9, b.size[a]))) }.frame(width: 80)
            }
            // exact places, lit up when the cut is on one; within half the last digit the field shows
            Segments(all: Self.places, picked: Self.places.first { abs($0.0 - model.cutPart) * b.size[a] < 0.005 }?.0 ?? -1, wide: true) { model.cutPart = $0 }
                .help("Parts of the model's size, from \(cut.axis == .z ? "the bottom" : cut.axis == .x ? "the left" : "the front")")
            Segments(all: [(Cut.Connector.pegs, "Pegs"), (.dowels, "Dowels"), (.none, "None")], picked: cut.connector, wide: true) { model.cutConnector = $0 == usual ? nil : $0; model.cutPlan = nil }
            Text(about(cut)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            if cut.connector != .none {
                HStack(spacing: 6) {
                    field("How many") { NumberField(label: "How many", value: Double(cut.count), unit: "", digits: 0) { model.cutCount = max(1, min(12, Int($0.rounded()))) } }
                    field("Across") { NumberField(label: "Across", value: cut.size ?? planned?.size ?? 0, unit: "mm", digits: 1) { model.cutSize = max(2, min(30, $0)) } }
                    field("Gap") { NumberField(label: "Gap around them", value: cut.clearance, unit: "mm") { model.cutClearance = max(0, min(1, $0)) } }
                }
                if cut.size != nil { StrataButton("As big as fits", icon: .reset, kind: .ghost, height: 24) { model.cutSize = nil } }
            }
            HStack { Text("Keep").foregroundStyle(Color.muted); Spacer(); Segments(all: [(Cut.Keep.both, "Both"), (.below, cut.axis == .z ? "Lower" : cut.axis == .x ? "Left" : "Front"), (.above, cut.axis == .z ? "Upper" : cut.axis == .x ? "Right" : "Back")], picked: cut.keep) { model.cutKeep = $0 } }
            if case .failure(let r)? = model.cutPlan { Text(r.localizedDescription).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
            else if case .success(let p)? = model.cutPlan, cut.connector != .none, p.spots.count < cut.count { Text("Only \(p.spots.count) \(p.spots.count == 1 ? "fits" : "fit") here.").foregroundStyle(Color.accentText) }
            HStack(spacing: 8) {
                StrataSwitch(label: "Stand the pieces on the cut", isOn: cut.flat) { model.cutFlat = $0 }
                Text("Stand on the cut").help("Turns the pieces so the cut lies on the bed. A piece with pegs stays as it is.")
                Spacer()
                StrataButton(model.isCutting ? "Cutting…" : "Cut", icon: .slice, kind: .primary) { model.cutSelection() }.disabled(model.isCutting || failed)
            }
                .task(id: Job(cut: cut, model: m)) {
                    // the last place counts while the slider moves
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                    let r = await Task.detached(priority: .userInitiated) { () -> Result<Cut.Plan, Refusal> in
                        do { return .success(try Cut.plan(cut, for: m)) } catch { return .failure(error as? Refusal ?? Refusal(error.localizedDescription)) }
                    }.value
                    if !Task.isCancelled { model.cutPlan = r }
                }
        } else {
            Text("Pick one model to cut.").foregroundStyle(Color.muted)
        }
    }
    private var failed: Bool { if case .failure? = model.cutPlan { true } else { false } }
    private var planned: Cut.Plan? { if case .success(let p)? = model.cutPlan { p } else { nil } }
    private func field<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(title).font(.system(size: 11)).foregroundStyle(Color.muted); c() }
    }
    private func about(_ c: Cut) -> String {
        switch c.connector {
        case .none: "Flat faces, to glue together."
        case .dowels: "Holes in both pieces, and loose pins to print and glue in."
        case .pegs: c.axis == .z ? "Pegs on the lower piece, holes in the upper one." : "Pegs on one piece, holes in the other. They'd stick out sideways and need supports. Dowels don't."
        }
    }
}

private struct PaintFields: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, heads = w.heads, picked = w.scene.selection.sorted(), kind = model.brushKind
        Segments(all: AppModel.BrushKind.allCases.filter { $0 != .color || heads.count > 1 }.map { ($0, $0.rawValue.capitalized) }, picked: kind, wide: true) { model.brushKind = $0 }
        Text(about).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        if kind != .color {
            Segments(all: [(Brush.Mark.here, kind == .seam ? "Seam here" : "Add"), (.avoid, kind == .seam ? "Not here" : "Block"), (.clear, "Erase")], picked: model.brushMark, wide: true) { model.brushMark = $0 }
        } else { HStack(spacing: 4) {
            ForEach(Array(heads.enumerated()), id: \.offset) { i, h in
                Button { model.paintHead = i } label: {
                    ZStack {
                        Circle().fill(Color(filament: h.color, head: i))
                        Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 1)
                    }
                    .frame(width: 24, height: 24)
                    .overlay(Circle().inset(by: -3).strokeBorder(model.paintHead == i ? Color.accent : .clear, lineWidth: 2))
                    .padding(3).contentShape(Rectangle())
                }
                .buttonStyle(Reach()).buttonStyle(.plain).help("Head \(i + 1): \((try? w.material(head: i))?.name ?? "?")").accessibilityLabel("Paint with head \(i + 1)")
                .accessibilityAddTraits(model.paintHead == i ? .isSelected : [])
            }
        } }
        HStack(spacing: 8) {
            Text("Brush").foregroundStyle(Color.muted)
            Spacer()
            NumberField(label: "Brush", value: model.brushSize, unit: "mm", digits: 1) { model.brushSize = min(50, max(0.5, $0)) }.frame(width: 80)
        }
        .help("How far from the pointer it paints")
        if !picked.isEmpty {
            HStack {
                if kind == .color { StrataButton("All of it", height: 26) { model.attempt { try w.print(with: model.paintHead, picked) } }.help("The picked models print with head \(model.paintHead + 1)") }
                Spacer()
                StrataButton("Clear", icon: .trash, height: 26) { model.attempt { try w.clearPaint(picked, of: model.brush) } }.disabled(!picked.contains { w.isPainted($0, by: model.brush) }).help("Takes this painting off the picked models")
            }
        }
    }
    private var about: String {
        switch model.brushKind {
        case .color: "Drag over a model to print that part with head \(model.paintHead + 1). With the model's own head, it takes painting away."
        case .seam: "The seam is the small line where each layer starts and ends. Drag up an edge or the back to put it there."
        case .supports: "Drag where supports should grow, even with supports off, or where they never should."
        }
    }
}
