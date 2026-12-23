import StrataCore
import SwiftUI

/// Little hints that come once, when they're useful, and go away on their own.
enum Tip: String, CaseIterable {
    case tools, arrows, camera, layers
    var text: String {
        switch self {
        case .tools: "T moves, R rotates, S scales and F lays a face flat on the bed. A arranges everything."
        case .arrows: "The arrow keys move the picked model 1 mm at a time, or 10 mm with ⇧."
        case .camera: "Drag empty space to turn the view. Right-drag, or hold Space, to slide it. Scroll or pinch to zoom."
        case .layers: "↑ and ↓ step through the layers, ten at a time with ⇧. ← and → follow the nozzle, and P plays the print."
        }
    }
    /// How long it stays, unless the pointer is over it.
    var seconds: Double { max(6, Double(text.count) / 12) }
}

/// The tip that's showing, at the bottom of the view.
struct TipView: View {
    let model: AppModel
    var body: some View {
        if let t = model.tip {
            HStack(spacing: 8) {
                IconView(.bulb, size: 14).foregroundStyle(Color.accent)
                Text(t.text).font(.system(size: 12)).foregroundStyle(Color.fg).fixedSize(horizontal: false, vertical: true)
                Button { model.dismissTip() } label: { IconView(.close, size: 12).foregroundStyle(Color.muted).frame(width: 18, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(Reach()).buttonStyle(.plain).help("Close")
            }
            .padding(.leading, 11).padding(.trailing, 6).padding(.vertical, 6)
            .background(Capsule().fill(Color.surface).shadow(color: .black.opacity(0.1), radius: 8, y: 2))
            .overlay(Capsule().strokeBorder(Color.line))
            .frame(maxWidth: 520)
            .onHover { model.tipHeld = $0 }
            .transition(.opacity.combined(with: .offset(y: 6)))
            .accessibilityElement(children: .combine).accessibilityLabel("Tip: \(t.text)")
        }
    }
}

// MARK: - Which one?

/// A small "Which one?" next to a group of choices, opening a short guide to them.
struct WhichOne: View {
    let guide: Guide
    @State private var open = false
    @State private var over = false
    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                IconView(.info, size: 13)
                Text("Which one?").font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(over || open ? Color.accentText : Color.accentText.opacity(0.8))
            .padding(.horizontal, 6).frame(height: 20)
            .background(Capsule().fill(Color.accent.opacity(over || open ? 0.16 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.help("What each choice is good for")
        .popover(isPresented: $open, arrowEdge: .trailing) { GuideView(guide: guide) }
        .accessibilityLabel("Which \(guide.title.lowercased()) should I pick?")
    }
}

struct Guide {
    var title: String
    var rows: [(name: String, picture: AnyView, when: String)]
    var footer: String
}

struct GuideView: View {
    let guide: Guide
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(guide.title).font(.system(size: 13, weight: .semibold))
            ForEach(Array(guide.rows.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .top, spacing: 10) {
                    r.picture.frame(width: 40, height: 40).foregroundStyle(Color.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.system(size: 12, weight: .semibold))
                        Text(r.when).font(.system(size: 11.5)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(guide.footer).font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2).overlay(alignment: .top) { Color.line.frame(height: 1).offset(y: -5) }
        }
        .padding(14).frame(width: 300)
    }
}

extension Guide {
    @MainActor static let infill = Guide(title: "Infill pattern", rows: [
        ("Gyroid", AnyView(PatternIcon(id: "gyroid").padding(5)), "Parts that get pushed or pulled from any side. The safe pick when you're not sure."),
        ("Grid", AnyView(PatternIcon(id: "grid").padding(5)), "Everyday parts. Quick to print and strong enough for most things."),
        ("Triangle", AnyView(PatternIcon(id: "triangles").padding(5)), "Brackets, mounts and anything pushed from the side: the stiffest."),
        ("Hex", AnyView(PatternIcon(id: "honeycomb").padding(5)), "Strong and light, when the print can take a bit longer."),
        ("Light", AnyView(PatternIcon(id: "lightning").padding(5)), "Figures, vases and display pieces: only holds up the top, adds no strength."),
    ], footer: "How much: 10 to 15 % for display pieces, 20 to 30 % for everyday parts, 40 % and up for parts that take a beating. Walls add more strength than infill. Not sure? Suggest (⌘K) picks for your model.")

    @MainActor static let supports = Guide(title: "Supports", rows: [
        ("None", AnyView(SupportPicture(kind: "none")), "Nothing hangs in the air: no overhangs steeper than about 45°, and bridges are short."),
        ("Tree", AnyView(SupportPicture(kind: "tree")), "Figures, curved shapes and scattered overhangs. Less plastic, and easy to snap off."),
        ("Normal", AnyView(SupportPicture(kind: "normal")), "Big flat overhangs, like a shelf or the edge of a lid. Holds them flattest."),
        ("Plate only", AnyView(PlacementPicture(plateOnly: true)), "When marks on the part matter more than holding every overhang."),
    ], footer: "Not sure? Suggest (⌘K) looks at your model and picks.")

    @MainActor static let adhesion = Guide(title: "Adhesion", rows: [
        ("None", AnyView(AdhesionPicture(kind: "none")), "A wide, flat bottom on a bed that grips well."),
        ("Skirt", AnyView(AdhesionPicture(kind: "skirt")), "Most prints. Primes the nozzle and shows the first layer is going down well."),
        ("Brim", AnyView(AdhesionPicture(kind: "brim")), "Small or narrow footprints, tall thin parts, sharp corners that lift, and PETG or ABS."),
        ("Raft", AnyView(AdhesionPicture(kind: "raft")), "A bed that isn't level, or a material that warps badly. A last resort: slower, rougher bottom."),
    ], footer: "If corners lift or the part comes loose, go one step down the list.")
}
