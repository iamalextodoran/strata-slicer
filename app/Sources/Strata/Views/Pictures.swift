import StrataCore
import SwiftUI

// Illustrated pickers for the simple settings, after the Kiri fork's adhesion picker: each choice is a small picture of
// the part on the bed, drawn in the accent color where the setting prints something. The picked one draws itself in,
// and a sentence under the pictures says what it does.

// MARK: - Adhesion

struct AdhesionPicker: View {
    let model: AppModel
    var body: some View {
        let now = model.shown, kind = now.choice("adhesion")
        let loops = now.number("skirtLoops"), brim = now.number("brimWidth"), raft = now.number("raftLayers"), ears = now.isOn("brimEars")
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 3) {
                ForEach(Self.kinds, id: \.id) { k in
                    Tile(title: k.title, help: k.help, on: k.id == kind, height: 50) {
                        Played(on: k.id == kind, duration: 0.5) { p in AdhesionPicture(kind: k.id, loops: loops, brim: brim, raft: raft, p: p) }
                    } pick: { model.set("adhesion", .choice(k.id)) }
                }
            }
            About(text: Self.kinds.first { $0.id == kind }?.about ?? "", key: kind)
            switch kind {
            case "skirt": Field(title: "Loops", value: loops, unit: "", digits: 0) { model.set("skirtLoops", .number(max(1, $0.rounded()))) }
            case "brim":
                Segments(all: [(false, "All around"), (true, "Only at the corners")], picked: ears, wide: true, small: true) { model.set("brimEars", .toggle($0)) }
                    .help("Round patches at sharp corners hold down what lifts first, with less to cut off. Round parts have no corners, so they get none.")
                Field(title: "Brim width", value: brim, unit: "mm", digits: 1) { model.set("brimWidth", .number($0)) }
            case "raft": Field(title: "Raft layers", value: raft, unit: "", digits: 0) { model.set("raftLayers", .number(max(1, $0.rounded()))) }
            default: EmptyView()
            }
        }
    }
    static let kinds: [(id: String, title: String, help: String, about: String)] = [
        ("none", "None", "Nothing around the model",
         "Prints straight onto the bed. Fine for parts with a wide, flat bottom on a bed that grips well."),
        ("skirt", "Skirt", "Loops around the model, not touching it: primes the nozzle",
         "A few loops around the part, not touching it. They get the filament flowing and show the bed is level before the part starts. Nothing to remove."),
        ("brim", "Brim", "Loops stuck to the first layer: more grip, less warping",
         "Loops stuck to the part's first layer, like a hat brim. More grip for small or tall parts and corners that lift. Peel or trim it off after."),
        ("raft", "Raft", "A thick base under the model",
         "A thick base printed first, with the part on top. For uneven beds or materials that warp. Takes longer and leaves a rougher bottom."),
    ]
}

/// The part on the bed in a 3/4 view, with what the choice prints around or under it.
struct AdhesionPicture: View {
    var kind: String, loops = 2.0, brim = 5.0, raft = 2.0, p = 1.0
    var body: some View {
        Canvas { c, size in
            var c = c
            c.scaleBy(x: size.width / 40, y: size.height / 40)
            let bed = 28.0, accent = GraphicsContext.Shading.color(.accent)
            Bed(y: bed, r: 19).draw(&c)
            var base = bed
            switch kind {
            case "skirt":
                let n = Int(min(max(loops, 1), 3)), radii = n == 1 ? [14.5] : n == 2 ? [13.5, 16] : [12.5, 14.75, 17]
                for (i, r) in radii.enumerated() {
                    c.stroke(ellipse(20, bed, r).trimmedPath(from: 0, to: part(p, Double(i) * 0.12, Double(i) * 0.12 + 0.7)), with: accent, lineWidth: 1.3)
                }
            case "brim":
                let outer = 6.6 + min(max(brim, 1), 9) * 0.55
                var c2 = c; c2.opacity = 0.2 * part(p, 0.3, 1)
                c2.fill(ellipse(20, bed, outer), with: accent)
                let radii = Array(stride(from: 6.6, to: outer - 0.4, by: 1.5)) + [outer]
                for (i, r) in radii.enumerated() {
                    c.stroke(ellipse(20, bed, r).trimmedPath(from: 0, to: part(p, Double(i) * 0.08, Double(i) * 0.08 + 0.6)), with: accent, lineWidth: 1)
                }
            case "raft":
                let lift = 2 + min(max(raft, 1), 6) * 0.75, top = bed - lift * part(p, 0, 0.65)
                Puck(r: 13, top: top, base: bed).draw(&c, fill: .accent.opacity(0.28), side: .accent.opacity(0.4), line: .accent)
                // the raft's crosshatched top layer
                var hatch = c; hatch.clip(to: ellipse(20, top, 12.4)); hatch.opacity = 0.6
                var lines = Path()
                for x in stride(from: -12.0, through: 12, by: 4) { lines.move(to: CGPoint(x: 16 + x, y: top - 5)); lines.addLine(to: CGPoint(x: 24 + x, y: top + 5)) }
                hatch.stroke(lines, with: accent, lineWidth: 0.6)
                base = bed - lift - 5 * (1 - settle(part(p, 0.1, 1, eased: false)))
            default: break
            }
            Puck(r: 5.2, top: base - 11, base: base).draw(&c)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Supports

struct SupportsPicker: View {
    let model: AppModel
    var body: some View {
        let now = model.shown, on = now.isOn("supports"), kind = on ? now.choice("supportType") : "none", plate = now.isOn("supportsBuildPlateOnly")
        let added = model.workspace.scene.models.contains { !$0.enforcers.isEmpty }
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 3) {
                ForEach(Self.kinds, id: \.id) { k in
                    Tile(title: k.title, help: k.help, on: k.id == kind, height: 48, aspect: 1.35) {
                        Played(on: k.id == kind, duration: 0.6) { p in SupportPicture(kind: k.id, p: p) }
                    } pick: {
                        if k.id == "none" { model.set("supports", .toggle(false)) }
                        else { model.set(["supports": .toggle(true), "supportType": .choice(k.id)]) }
                    }
                }
            }
            About(text: kind == "none" && added ? "Supports only where you added them with the support tool. Nothing holds up the other overhangs."
                  : Self.kinds.first { $0.id == kind }?.about ?? "", key: kind + (added ? "+" : ""))
            if on {
                HStack(spacing: 3) {
                    ForEach([(false, "Everywhere", "Supports may stand on the model too"), (true, "Plate only", "Only supports that stand on the build plate")], id: \.0) { value, title, help in
                        Tile(title: title, help: help, on: plate == value, height: 44, aspect: 1.5) {
                            Played(on: plate == value, duration: 0.5) { p in PlacementPicture(plateOnly: value, p: p) }
                        } pick: { model.set("supportsBuildPlateOnly", .toggle(value)) }
                    }
                }
                .padding(.top, 2)
                About(text: plate ? "Supports only stand on the build plate, so they never mark the model. Overhangs above the model itself get none."
                      : "Supports may stand on the model too, so every overhang is held. They can leave marks where they stand.", key: plate ? "plate" : "all")
            }
        }
    }
    static let kinds: [(id: String, title: String, help: String, about: String)] = [
        ("none", "None", "No supports",
         "Nothing under the overhangs. Fine when no flat part of the model hangs in the air."),
        ("tree", "Tree", "Branches up to the overhangs: less plastic, comes off easier",
         "Branches that reach up to the overhangs. Less plastic, and they come off cleanly. Best for curved or scattered overhangs."),
        ("normal", "Normal", "Columns under every overhang: hold large flat overhangs best",
         "Straight columns under every overhang. They hold big flat overhangs best, but use more plastic and are harder to remove."),
    ]
}

/// A mushroom on the bed in a 3/4 view, with tree or normal supports under its cap.
struct SupportPicture: View {
    var kind: String, p = 1.0
    var body: some View {
        Canvas { c, size in
            var c = c
            // the drawing fills y 10…39 of the 40 box, so that part is fitted to the tile
            let s = min(size.width / 38, size.height / 29)
            c.translateBy(x: size.width / 2 - 20 * s, y: size.height / 2 - 24.5 * s); c.scaleBy(x: s, y: s)
            let bed = 30.0, cap = 20.0, accent = GraphicsContext.Shading.color(.accent)
            Bed(y: bed, r: 18.5).draw(&c)
            Puck(r: 3, top: cap, base: bed).draw(&c)
            switch kind {
            case "normal":
                let top = bed - (bed - cap) * part(p, 0, 0.75)
                Puck(r: 8.6, top: top, base: bed).draw(&c, fill: .accent.opacity(0.16), side: .accent.opacity(0.24), line: .accent)
                // the lines inside, seen through the side
                var inside = c; inside.clip(to: Puck(r: 8.2, top: top, base: bed).side); inside.opacity = 0.55
                var lines = Path()
                for x in stride(from: -7.0, through: 7, by: 2.3) { lines.move(to: CGPoint(x: 20 + x, y: top)); lines.addLine(to: CGPoint(x: 20 + x, y: bed + 5)) }
                inside.stroke(lines, with: accent, lineWidth: 0.6)
            case "tree":
                // two trees in front of the stem: a trunk, then branches to the cap's underside
                for (side, delay) in [(-1.0, 0.0), (1.0, 0.12)] {
                    let foot = CGPoint(x: 20 + side * 6.5, y: bed + 3.2), fork = CGPoint(x: 20 + side * 6.8, y: bed - 3.5)
                    let tips = [CGPoint(x: 20 + side * 8.6, y: cap + 2.4), CGPoint(x: 20 + side * 4.6, y: cap + 3.6), CGPoint(x: 20 + side * 9.8, y: cap + 0.6)]
                    var trunk = Path(); trunk.move(to: foot); trunk.addLine(to: fork)
                    c.stroke(trunk.trimmedPath(from: 0, to: part(p, delay, delay + 0.4)), with: accent, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                    for (i, tip) in tips.enumerated() {
                        var b = Path(); b.move(to: fork); b.addQuadCurve(to: tip, control: CGPoint(x: (fork.x + tip.x) / 2, y: fork.y - 1))
                        let t = part(p, delay + 0.35 + Double(i) * 0.06, delay + 0.8 + Double(i) * 0.06)
                        c.stroke(b.trimmedPath(from: 0, to: t), with: accent, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    }
                    c.fill(ellipse(foot.x, foot.y, 1.4 * part(p, delay, delay + 0.2)), with: accent)
                }
            default: break
            }
            Puck(r: 10, top: cap - 4, base: cap).draw(&c)
        }
        .accessibilityHidden(true)
    }
}

/// From the side: a part whose top reaches out over a ledge of its own. Supports under the top stand on the bed,
/// and over the ledge only when they may stand on the model.
struct PlacementPicture: View {
    var plateOnly: Bool, p = 1.0
    var body: some View {
        Canvas { c, size in
            var c = c
            // the drawing fills x 3…37 and y 7…36 of the 40 box, so that part is fitted to the tile
            let s = min(size.width / 36, size.height / 30)
            c.translateBy(x: size.width / 2 - 20 * s, y: size.height / 2 - 21.5 * s); c.scaleBy(x: s, y: s)
            let bed = 33.0, accent = Color.accent
            // where supports go: (x from, x to, y bottom, y top); the last one stands on the ledge
            var columns: [(Double, Double, Double, Double)] = [(7.5, 15.5, bed, 13), (15.5, 23, bed, 25.5)]
            if !plateOnly { columns.append((15.5, 23, 21.5, 13)) }
            for (i, col) in columns.enumerated() {
                let t = part(p, Double(i) * 0.1, Double(i) * 0.1 + 0.7), top = col.2 - (col.2 - col.3) * t
                let box = CGRect(x: col.0 + 0.4, y: top, width: col.1 - col.0 - 0.8, height: col.2 - top)
                c.fill(Path(box), with: .color(accent.opacity(0.16)))
                var lines = Path()
                for x in stride(from: col.0 + 1.8, to: col.1 - 0.5, by: 2.2) { lines.move(to: CGPoint(x: x, y: top)); lines.addLine(to: CGPoint(x: x, y: col.2)) }
                c.stroke(lines, with: .color(accent.opacity(0.75)), lineWidth: 0.7)
                c.stroke(Path(CGRect(x: box.minX, y: top, width: box.width, height: 0)), with: .color(accent), lineWidth: 1)
            }
            if plateOnly {
                // the bare gap over the ledge
                c.stroke(Path(CGRect(x: 16, y: 13.4, width: 6.6, height: 7.7)), with: .color(.danger.opacity(0.7)), style: StrokeStyle(lineWidth: 0.7, dash: [1.4, 1.2]))
            }
            var bedLine = Path(); bedLine.move(to: CGPoint(x: 3, y: bed)); bedLine.addLine(to: CGPoint(x: 37, y: bed))
            c.fill(Path(CGRect(x: 3, y: bed, width: 34, height: 3)), with: .color(Color.fg.opacity(0.07)))
            c.stroke(bedLine, with: .color(Color.fg.opacity(0.3)), lineWidth: 0.9)
            // the part: a column on the right, an arm at the top and a ledge halfway up
            var shape = Path()
            shape.addLines([CGPoint(x: 23, y: bed), CGPoint(x: 23, y: 25.5), CGPoint(x: 15.5, y: 25.5), CGPoint(x: 15.5, y: 21.5), CGPoint(x: 23, y: 21.5),
                           CGPoint(x: 23, y: 13), CGPoint(x: 7.5, y: 13), CGPoint(x: 7.5, y: 8), CGPoint(x: 31, y: 8), CGPoint(x: 31, y: bed)])
            shape.closeSubpath()
            c.fill(shape, with: .color(.surface))
            c.stroke(shape, with: .color(.muted), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Pieces

/// A picked-or-not choice with a picture over its name.
struct Tile<Picture: View>: View {
    var title: String, help: String, on: Bool, height: Double, aspect = 1.0
    @ViewBuilder var picture: Picture
    var pick: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: pick) {
            VStack(spacing: 2) {
                picture.frame(width: height * aspect, height: height)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.accentText : .muted).frame(maxWidth: .infinity).padding(.top, 3).padding(.bottom, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? Color.accent.opacity(0.14) : over ? .surface2 : .clear))
            .overlay { if on { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accent.opacity(0.4)) } }.contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.help(help).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// What the picked choice does; fades in when the choice changes.
struct About: View {
    var text: String, key: String
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Color.muted).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(key).transition(.opacity.animation(.easeOut(duration: 0.25)))
    }
}

/// One number that belongs to the picked choice.
private struct Field: View {
    var title: String, value: Double, unit: String, digits: Int, change: (Double) -> Void
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.muted)
            Spacer()
            NumberField(label: title, value: value, unit: unit, digits: digits, change: change).frame(width: 72)
        }
    }
}

/// A picture drawn at `p` from 0 to 1: still when not picked, and played once each time it's picked.
struct Played<Picture: View>: View {
    var on: Bool, duration: Double
    var picture: (Double) -> Picture
    var body: some View {
        if on { PlaysOnce(duration: duration, picture: picture) } else { picture(1) }
    }
}

private struct PlaysOnce<Picture: View>: View {
    var duration: Double, picture: (Double) -> Picture
    @State private var p = 0.0
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Color.clear.modifier(AtStep(p: still ? 1 : p, picture: picture))
            .onAppear { withAnimation(.linear(duration: duration)) { p = 1 } }
    }
}

private struct AtStep<Picture: View>: ViewModifier, @MainActor Animatable {
    var p: Double, picture: (Double) -> Picture
    var animatableData: Double { get { p } set { p = newValue } }
    func body(content: Content) -> some View { picture(p) }
}

// Drawing helpers, in a 40 × 40 box.

private let squash = 0.46 // how flat circles look in the 3/4 view

private func ellipse(_ x: Double, _ y: Double, _ r: Double) -> Path {
    Path(ellipseIn: CGRect(x: x - r, y: y - r * squash, width: r * 2, height: r * 2 * squash))
}

/// How far along a piece is that runs from `a` to `b` of the whole, eased out.
private func part(_ p: Double, _ a: Double, _ b: Double, eased: Bool = true) -> Double {
    let t = min(max((p - a) / (b - a), 0), 1)
    return eased ? 1 - pow(1 - t, 3) : t
}

/// Lands with a little bounce: 0 → 1, overshooting on the way.
private func settle(_ t: Double) -> Double {
    let c1 = 1.70158, c3 = c1 + 1, u = t - 1
    return 1 + c3 * u * u * u + c1 * u * u
}

private struct Bed {
    var y: Double, r: Double
    func draw(_ c: inout GraphicsContext) {
        c.fill(ellipse(20, y, r), with: .color(Color.fg.opacity(0.07)))
        c.stroke(ellipse(20, y, r), with: .color(Color.fg.opacity(0.22)), lineWidth: 0.8)
    }
}

/// A cylinder standing on `base`.
private struct Puck {
    var r: Double, top: Double, base: Double
    var side: Path {
        var p = Path()
        p.move(to: CGPoint(x: 20 - r, y: top)); p.addLine(to: CGPoint(x: 20 - r, y: base))
        p.addRelativeArc(center: .zero, radius: 1, startAngle: .degrees(180), delta: .degrees(-180),
                         transform: CGAffineTransform(a: r, b: 0, c: 0, d: r * squash, tx: 20, ty: base))
        p.addLine(to: CGPoint(x: 20 + r, y: top)); p.closeSubpath()
        return p
    }
    func draw(_ c: inout GraphicsContext, fill: Color = .surface, side sideFill: Color? = nil, line: Color = .muted) {
        c.fill(side, with: .color(sideFill ?? fill)); c.stroke(side, with: .color(line), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
        c.fill(ellipse(20, top, r), with: .color(fill)); c.stroke(ellipse(20, top, r), with: .color(line), lineWidth: 1.1)
    }
}
