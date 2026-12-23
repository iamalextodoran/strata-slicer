import EngineKit
import StrataCore
import SwiftUI

/// Pauses, filament changes and settings that change partway up, under the settings.
struct LayerChanges: View {
    let model: AppModel
    var body: some View {
        let s = model.workspace.scene
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                IconView(.ranges, size: 15).foregroundStyle(Color.accent)
                Text("Partway up").font(.system(size: 12, weight: .semibold))
                Spacer()
                StrataButton("Add range", icon: .add, kind: .ghost, height: 24, help: "Other settings from one height to another") { addRange() }
                    .disabled(s.models.isEmpty || s.ranges.count >= 20)
            }
            if s.pauses.isEmpty && s.ranges.isEmpty {
                Text("Pause or change filament from the layer bar in the preview. A range changes infill, walls and the like for some heights only.")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(s.pauses, id: \.z) { p in
                HStack(spacing: 7) {
                    IconView(p.kind == .pause ? .pause : .filament, size: 14).foregroundStyle(p.kind == .pause ? Color.accent : .good)
                    Text("\(p.kind == .pause ? "Pause" : "Filament change") at \(short(p.z, digits: 2)) mm").font(.system(size: 12))
                    Spacer()
                    StrataButton(icon: .trash, kind: .ghost, height: 24, help: "Take it away") { model.attempt { try model.workspace.removePause(near: p.z) } }
                }
            }
            ForEach(Array(s.ranges.enumerated()), id: \.offset) { _, r in RangeBlock(model: model, range: r) }
        }
        .padding(12)
    }

    /// Above the last range, 5 mm high, with the infill it has now.
    private func addRange() {
        let s = model.workspace.scene, top = s.models.map(\.bounds.max.z).max() ?? 10
        let from = (s.ranges.map(\.to).max() ?? 0), to = min(max(top, from + 1), from + 5)
        model.attempt { try model.workspace.setRange(from: from, to: to, values: ["infill": model.now["infill"]]) }
    }
}

private struct RangeBlock: View {
    let model: AppModel, range: LayerRange
    var body: some View {
        let values = range.settings.changed, ids = Setting.all.filter { values[$0.id] != nil }
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                NumberField(label: "From", value: range.from, unit: "mm", digits: 2) { set(from: $0) }.frame(width: 78)
                Text("to").foregroundStyle(Color.muted)
                NumberField(label: "To", value: range.to, unit: "mm", digits: 2) { set(to: $0) }.frame(width: 78)
                Spacer()
                StrataButton(icon: .trash, kind: .ghost, height: 24, help: "Take this range away") { model.attempt { try model.workspace.setRange(from: range.from, to: range.to, values: [:], replacing: range) } }
            }
            ForEach(ids) { s in
                HStack(spacing: 6) {
                    Text(s.label).font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 4)
                    field(s, values[s.id]!)
                    StrataButton(icon: .close, kind: .ghost, height: 22, help: "Use the normal \(s.label.lowercased()) here") { change(s.id, nil) }.disabled(ids.count == 1)
                }
                .frame(height: 28)
            }
            let more = Setting.all.filter { $0.perLayer && values[$0.id] == nil }
            if !more.isEmpty {
                HStack {
                    Dropdown(label: "Add a setting", height: 24, items: { more.enumerated().map { i, s in .init(id: i, title: s.label, icon: nil, picked: false) { change(s.id, model.now[s.id]) } } }) {
                        Text("Add a setting").font(.system(size: 11)).foregroundStyle(Color.muted)
                    }
                    .frame(width: 130)
                    Spacer()
                }
            }
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Color.surface2))
    }
    @ViewBuilder private func field(_ s: Setting, _ v: SettingValue) -> some View {
        switch (s.kind, v) {
        case (.number(_, let unit), .number(let n)): NumberField(label: s.label, value: n, unit: unit, digits: 3) { change(s.id, .number($0)) }.frame(width: 80)
        case (.whole, .number(let n)): NumberField(label: s.label, value: n, unit: "", digits: 0) { change(s.id, .number($0.rounded())) }.frame(width: 64)
        case (.choice(let all), .choice(let c)):
            Dropdown(label: s.label, height: 26, items: { all.enumerated().map { i, x in .init(id: i, title: words(x), icon: nil, picked: x == c) { change(s.id, .choice(x)) } } }) { Text(words(c)).lineLimit(1) }.frame(width: 112)
        default: Text("\(v)").foregroundStyle(Color.muted)
        }
    }
    private func change(_ id: String, _ v: SettingValue?) {
        var values = range.settings.changed
        values[id] = v
        model.attempt { try model.workspace.setRange(from: range.from, to: range.to, values: values, replacing: range) }
    }
    private func set(from: Double? = nil, to: Double? = nil) {
        model.attempt { try model.workspace.setRange(from: from ?? range.from, to: to ?? range.to, values: range.settings.changed, replacing: range) }
    }
}
