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
                        .buttonStyle(StrataButtonStyle(square: true)).focusable(false).help("Mirror along \(["X", "Y", "Z"][a])").accessibilityLabel("Mirror along \(["X", "Y", "Z"][a])")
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

private struct PaintFields: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, heads = w.heads, picked = w.scene.selection.sorted()
        Text("Drag over a model to print that part with head \(model.paintHead + 1). With the model's own head, it takes painting away.")
            .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 4) {
            ForEach(Array(heads.enumerated()), id: \.offset) { i, h in
                Button { model.paintHead = i } label: {
                    ZStack {
                        Circle().fill(Color(filament: h.color, head: i))
                        Text("\(i + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 1)
                    }
                    .frame(width: 24, height: 24)
                    .overlay(Circle().inset(by: -3).strokeBorder(model.paintHead == i ? Color.accent : .clear, lineWidth: 2))
                    .padding(3).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).help("Head \(i + 1): \((try? w.material(head: i))?.name ?? "?")").accessibilityLabel("Paint with head \(i + 1)")
                .accessibilityAddTraits(model.paintHead == i ? .isSelected : [])
            }
        }
        HStack(spacing: 8) {
            Text("Brush").foregroundStyle(Color.muted)
            Spacer()
            NumberField(label: "Brush", value: model.brushSize, unit: "mm", digits: 1) { model.brushSize = min(50, max(0.5, $0)) }.frame(width: 80)
        }
        .help("How far from the pointer it paints")
        if !picked.isEmpty {
            HStack {
                StrataButton("All of it", height: 26) { model.attempt { try w.print(with: model.paintHead, picked) } }.help("The picked models print with head \(model.paintHead + 1)")
                Spacer()
                StrataButton("Clear", icon: .trash, height: 26) { model.attempt { try w.clearPaint(picked) } }.disabled(!picked.contains { w.scene[$0]?.paint != nil })
            }
        }
    }
}
