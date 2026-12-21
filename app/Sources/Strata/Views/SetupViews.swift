import EngineKit
import StrataCore
import SwiftUI

/// The suggested setups, as cards: how it lies, what changes, the real numbers, and why. Shown by the Suggest button or an AI.
struct SetupPanel: View {
    let model: AppModel
    var body: some View {
        let s = model.setups
        Card {
            VStack(spacing: 0) {
                CardHeader(icon: .special, title: "Setups", close: { s.dismiss() })
                Segments(all: Goal.allCases.map { ($0, $0.title) }, picked: s.goal, wide: true, small: true) { model.suggest($0) }
                    .padding(8).help("What matters most")
                Color.line.frame(height: 1)
                if s.working {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(Color.muted) }.font(.system(size: 12)).frame(height: 60)
                } else if !s.isCurrent {
                    VStack(spacing: 8) {
                        Text(s.used.map { "Using setup \($0). ⌘Z takes it back." } ?? "The bed or the settings changed since.").font(.system(size: 12)).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                        StrataButton("Suggest again", icon: .special, height: 30) { model.suggest() }
                    }
                    .padding(12)
                } else {
                    ScrollView {
                        VStack(spacing: 8) { ForEach(Array(s.list.enumerated()), id: \.element.id) { i, x in SetupCard(model: model, s: x, best: i == 0) } }.padding(8)
                    }
                    .scrollIndicators(.automatic).frame(maxHeight: 520)
                    if let f = s.failure { Text(f).font(.system(size: 11)).foregroundStyle(Color.danger).padding(.horizontal, 12).padding(.bottom, 8).lineLimit(4) }
                }
            }
        }
        .task(id: s.isCurrent ? s.round : -1) { if s.isCurrent, s.trials.count < s.list.filter(\.fits).count { s.compareAll() } }
    }
}

struct SetupCard: View {
    let model: AppModel, s: Suggestion, best: Bool
    @State private var over = false
    var body: some View {
        let setups = model.setups, trial = setups.trials[s.id]
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(s.id).font(.system(size: 11, weight: .bold)).foregroundStyle(best ? Color.white : .fg).frame(width: 20, height: 20)
                    .background(Circle().fill(best ? Color.accent : .surface3))
                Text(s.title).font(.system(size: 12, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                if best { Text("Best").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.accentText).padding(.horizontal, 6).frame(height: 18).background(Capsule().fill(Color.accent.opacity(0.14))) }
            }
            Text(changes).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let t = trial {
                let c = model.prices.cost(grams: t.grams, seconds: t.printTime)
                VStack(alignment: .leading, spacing: 4) {
                    number(.time, duration(t.printTime))
                    HStack(spacing: 12) { number(.weight, "\(short(t.grams, digits: 1)) g"); number(.cost, model.prices.text(c.total)) }
                }
                .help(t.supportGrams >= 0.1 ? "\(short(t.supportGrams, digits: 1)) g of it is supports" : "No supports")
            } else if s.fits {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(setups.comparing.contains(s.id) ? "Slicing it for the numbers…" : "Waiting to slice it…") }.font(.system(size: 11)).foregroundStyle(Color.muted).frame(height: 16)
            }
            ForEach(s.reasons.prefix(over ? 6 : 2), id: \.self) { r in
                HStack(alignment: .top, spacing: 6) { IconView(.check, size: 11).foregroundStyle(Color.good).padding(.top, 2); Text(r).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            }
            ForEach(s.warnings, id: \.self) { w in
                HStack(alignment: .top, spacing: 6) { IconView(.warning, size: 11).foregroundStyle(Color.accentText).padding(.top, 2); Text(w).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            }
            if s.fits { StrataButton("Use this", icon: .check, kind: best ? .primary : .secondary, height: 28, help: "Turns the models and changes the settings. ⌘Z takes it back.") { model.use(s.id) }.wide() }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(over ? Color.surface2 : .surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(best ? Color.accent.opacity(0.6) : .line, lineWidth: 1))
        .onHover { over = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel("Setup \(s.id): \(s.title)")
    }

    /// What changes, in a line: "Supports off · Walls 5 · Infill 40 %".
    private var changes: String {
        let order = ["supports", "supportType", "adhesion", "layerHeight", "walls", "infill", "infillPattern", "topLayers", "bottomLayers", "thinWalls"]
        let items = s.settings.sorted { (order.firstIndex(of: $0.key) ?? 99, $0.key) < (order.firstIndex(of: $1.key) ?? 99, $1.key) }.map { id, v -> String in
            let label = Workspace.setting(id)?.label ?? id
            switch (v, Workspace.setting(id)?.kind) {
            case (.toggle(let on), _): return "\(label) \(on ? "on" : "off")"
            case (.number(let n), .number(_, let unit)?): return "\(label) \(short(n))\(unit == "%" ? " %" : unit.isEmpty ? "" : " " + unit)"
            default: return "\(label) \(v)"
            }
        }
        return items.isEmpty ? "No setting changes" : items.joined(separator: " · ")
    }
    private func number(_ icon: Icon, _ text: String) -> some View {
        HStack(spacing: 4) { IconView(icon, size: 11).foregroundStyle(Color.muted); Text(text).font(.system(size: 11, weight: .semibold)).monospacedDigit().lineLimit(1) }
    }
}

/// Before saving: what would spoil the print.
struct PreFlightList: View {
    let check: PreFlight
    var body: some View {
        let items = check.items.filter { !$0.text.hasPrefix("The slicer says") }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items, id: \.text) { i in
                    HStack(alignment: .top, spacing: 8) {
                        IconView(i.blocks ? .stop : .warning, size: 14).foregroundStyle(i.blocks ? Color.danger : .accentText)
                        Text(i.text + (i.fix.map { " " + $0 } ?? "")).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
