import StrataCore
import SwiftUI

/// Test prints for a filament: put one on the bed, print it, then say which part looks best.
struct CalibrationDialog: View {
    let model: AppModel
    @State private var kind = Calibration.Kind.temperature
    @State private var span: Calibration.Span?
    @State private var picked: Double?
    @State private var name = ""
    var body: some View {
        let w = model.workspace, s = span ?? w.suggestedSpan(kind), last = model.tools.kept.test(kind)
        DialogFrame(icon: .checks, title: "Calibrate a filament", width: 620, close: { model.closeDialog() }) {
            VStack(alignment: .leading, spacing: 14) {
                Segments(all: Calibration.Kind.allCases.map { ($0, $0.title) }, picked: kind, wide: true) { open($0) }
                step(1, "Print the test") {
                    Text(what).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    if kind == .pressure, w.printer.takesAdvance { Text(Calibration.advanceNote(w.printer)).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
                    HStack(spacing: 14) {
                        number("From", s.from) { v in span = .init(from: v, to: s.to, step: s.step) }
                        number("To", s.to) { v in span = .init(from: s.from, to: v, step: s.step) }
                        number("Step", s.step) { v in span = .init(from: s.from, to: s.to, step: v) }
                    }
                    HStack {
                        Text(kind == .pressure && w.setup.material.pressureAdvance == nil ? "\(w.setup.material.name) leaves it to the printer now." : "\(w.setup.material.name) has \(w.currently(kind)) now.").font(.system(size: 11)).foregroundStyle(Color.muted)
                        Spacer()
                        StrataButton("Put it on the bed", icon: .add, kind: last == nil ? .primary : .secondary, height: 32, help: "Takes the place of what's there. ⌘Z brings that back.") { start(s) }
                    }
                }
                if let last {
                    Color.line.frame(height: 1)
                    step(2, "Pick the best part") {
                        Text(kind.advice).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 6)], spacing: 6) {
                            ForEach(last.values, id: \.self) { v in
                                Button { picked = v } label: {
                                    Text(Calibration.label(v)).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(picked == v ? Color.white : .fg).frame(maxWidth: .infinity).frame(height: 32)
                                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(picked == v ? Color.accent : .surface2)).contentShape(Rectangle())
                                }
                                .buttonStyle(Reach()).buttonStyle(.plain).accessibilityLabel(kind.amount(v)).accessibilityAddTraits(picked == v ? .isSelected : [])
                            }
                        }
                        HStack(spacing: 10) {
                            Text("Save in").font(.system(size: 12)).foregroundStyle(Color.muted)
                            TextBox(label: "Filament", text: name, hint: last.material, height: 32, live: { name = $0 }, commit: { name = $0 })
                            StrataButton("Save", icon: .save, kind: .primary, height: 32) { save(last) }.disabled(picked == nil)
                        }
                        Text("Type another name, like the brand's, to keep it as a new filament.").font(.system(size: 11)).foregroundStyle(Color.muted)
                    }
                }
            }
            .padding(16)
        } footer: {
            Text("Best in this order: temperature, flow, pressure advance, retraction. Top speed any time after temperature.").font(.system(size: 11)).foregroundStyle(Color.muted)
            Spacer()
            StrataButton("Close", height: 32) { model.dialog = nil }
        }
        .onAppear { open(model.workspace.scene.test?.kind ?? model.tools.kept.tests.first?.kind ?? .temperature) }
    }

    private var what: String {
        switch kind {
        case .temperature: "A tower that gets cooler from the bottom up. Each part has its temperature on it, with a bridge, a slope and a gap for strings."
        case .flow: "A small tile for each value, with the percentage on its tab. 100 % is exactly what's calculated."
        case .pressure: "An empty box with fast walls. Pressure advance grows from the bottom up, and each part has its number on the front."
        case .speed: "A box with one thick wall. Each part is printed faster than the one below, and its number on the front is how much plastic melts each second."
        case .retraction: "Two posts with a gap between them. Filament is pulled back more and more from the bottom up, and each part has its number on it."
        }
    }
    private func open(_ k: Calibration.Kind) { kind = k; span = nil; picked = nil; name = model.tools.kept.test(k)?.material ?? "" }
    private func start(_ s: Calibration.Span) {
        var c: Calibration?
        guard model.attempt({ c = try model.workspace.start(kind, s) }), let c else { return }
        model.tools.kept.remember(c)
        model.dialog = nil; model.mode = .prepare; model.fit(model.workspace.scene.models.map(\.id))
        model.tell("Slice and print it. Then come back to Print > Calibrate a Filament and pick the best part.")
    }
    private func save(_ c: Calibration) {
        guard let picked else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        var said = ""
        if model.attempt({ said = try model.workspace.save(picked, from: c, as: n.isEmpty ? nil : n) }) { model.dialog = nil; model.tell(said) }
    }
    private func number(_ title: String, _ v: Double, _ f: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 6) { Text(title).font(.system(size: 12)).foregroundStyle(Color.muted); NumberField(label: title, value: v, unit: kind.unit, digits: 3, change: f) }
    }
    private func step(_ n: Int, _ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.white).frame(width: 20, height: 20).background(Circle().fill(Color.accent))
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            content()
        }
    }
}
