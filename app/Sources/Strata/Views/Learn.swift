import Render
import StrataCore
import SwiftUI

/// Where the tutorials are.
@Observable @MainActor final class LearnState {
    private(set) var lesson = 0
    private(set) var step = 0
    /// Goes up when a step starts again.
    private(set) var run = 0
    func go(_ l: Int, _ s: Int = 0) { lesson = min(max(l, 0), Lesson.all.count - 1); step = min(max(s, 0), Lesson.all[lesson].steps.count - 1); run += 1 }
    var isLast: Bool { step == Lesson.all[lesson].steps.count - 1 }
    func next() { if !isLast { go(lesson, step + 1) } else if lesson < Lesson.all.count - 1 { go(lesson + 1) } }
    func back() { if step > 0 { go(lesson, step - 1) } else if lesson > 0 { go(lesson - 1, .max) } }
}

struct Lesson {
    struct Step { var text: String, keys: [String] = [], seconds = 3.4, draw: (inout Stage, Double) -> Void }
    var title: String, icon: Icon, steps: [Step], tryIt: @MainActor @Sendable (AppModel) -> Void
}

struct LearnView: View {
    let model: AppModel
    @State private var started = Date()
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let at = model.learn, lesson = Lesson.all[at.lesson], step = lesson.steps[at.step]
        ZStack {
            Color.black.opacity(0.6).contentShape(Rectangle()).onTapGesture { model.dialog = nil }
            Card(radius: 24) {
                HStack(spacing: 0) {
                    list(at)
                    Color.line.frame(width: 1)
                    VStack(spacing: 0) {
                        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { t in
                            let p = still ? 1 : min(1, max(0, t.date.timeIntervalSince(started) / step.seconds))
                            ZStack(alignment: .top) {
                                Canvas { c, size in var s = Stage(c: c, size: size); step.draw(&s, p) }.accessibilityHidden(true)
                                HStack(spacing: 5) {
                                    ForEach(lesson.steps.indices, id: \.self) { i in
                                        Capsule().fill(Color.surface3).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color.accent).frame(width: g.size.width * (i < at.step ? 1 : i == at.step ? p : 0)) } }
                                            .frame(height: 4).padding(.vertical, 8).contentShape(Rectangle()).onTapGesture { at.go(at.lesson, i) }
                                    }
                                }
                                .padding(.horizontal, 20).padding(.top, 10).padding(.trailing, 34)
                            }
                        }
                        .background(RadialGradient(colors: [.surface3, .surface2], center: .center, startRadius: 0, endRadius: 420))
                        .clipped()
                        bar(at, lesson, step)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .topTrailing) { StrataButton(icon: .close, kind: .ghost, height: 26, help: "Close  Esc") { model.dialog = nil }.padding(8) }
            }
            .frame(maxWidth: 940, maxHeight: 600).padding(28)
        }
        .transition(.opacity)
        .onAppear { started = Date() }
        .task(id: at.run) {
            started = Date()
            guard !still, !at.isLast else { return }
            try? await Task.sleep(for: .seconds(step.seconds + 0.9))
            if !Task.isCancelled { at.next() }
        }
    }
    private func list(_ at: LearnState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Learn Strata").font(.system(size: 15, weight: .semibold)).padding(.horizontal, 10).padding(.bottom, 10)
            ForEach(Lesson.all.indices, id: \.self) { i in
                let on = i == at.lesson
                Button { at.go(i) } label: {
                    HStack(spacing: 9) { IconView(Lesson.all[i].icon, size: 15); Text(Lesson.all[i].title).lineLimit(1); Spacer(minLength: 0) }
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(on ? Color.accentText : .fg).padding(.horizontal, 10).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(on ? Color.accent.opacity(0.14) : .clear)).contentShape(Rectangle())
                }
                .buttonStyle(Reach()).buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 8)
            StrataButton("All shortcuts", icon: .info, kind: .ghost, height: 30) { model.dialog = .shortcuts }
        }
        .padding(.horizontal, 10).padding(.vertical, 16).frame(width: 196)
    }
    private func bar(_ at: LearnState, _ lesson: Lesson, _ step: Lesson.Step) -> some View {
        HStack(spacing: 8) {
            Text(step.text).font(.system(size: 19, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.opacity)
            ForEach(step.keys, id: \.self) { KeyCap(text: $0, large: true) }
            Spacer(minLength: 8)
            StrataButton(icon: .left, kind: .ghost, height: 34, help: "Back  ←") { at.back() }.disabled(at.lesson == 0 && at.step == 0)
            StrataButton(icon: .right, kind: .ghost, height: 34, help: "Next  →") { at.next() }.disabled(at.isLast && at.lesson == Lesson.all.count - 1)
            StrataButton("Try it", kind: .primary, height: 34) { model.dialog = nil; lesson.tryIt(model) }
        }
        .padding(.horizontal, 20).frame(height: 68).overlay(alignment: .top) { Color.line.frame(height: 1) }
    }
}

/// A key, the way it looks on the keyboard.
struct KeyCap: View {
    let text: String, large: Bool
    init(text: String, large: Bool = false) { self.text = text; self.large = large }
    var body: some View {
        let r = RoundedRectangle(cornerRadius: large ? 7 : 5, style: .continuous)
        Text(text).font(.system(size: large ? 13 : 11, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, large ? 9 : 6).frame(minWidth: large ? 28 : 20, minHeight: large ? 28 : 20)
            .background(r.fill(Color.surface2)).overlay(r.strokeBorder(Color.line))
    }
}

// MARK: - the lessons

extension Lesson {
    private typealias S = Stage
    private typealias P = Stage.P
    @MainActor private static func use(_ t: Tool) -> @MainActor @Sendable (AppModel) -> Void { { m in if m.workspace.scene.models.isEmpty { m.chooseFiles() } else if m.tool != t { m.toggle(t) } } }
    private static let box = S.square(34, 28)
    private static func fade(_ t: Double) -> Double { S.ease(t, 0, 0.15) }
    /// A table-like shape: a post with a wide top.
    private static func table(_ s: Stage, _ color: Color = Stage.gray) { s.solid(S.square(12, 12), 0, 30, color); s.solid(S.square(56, 32), 30, 40, color) }
    /// A post that branches out, up to the table's top.
    private static func tree(_ s: Stage, _ x: Double, _ grown: Double) {
        guard grown > 0.02 else { return }
        let c = Color.accent
        s.solid(S.round(2.6, x, 4), 0, 18 * min(1, grown * 1.6), c)
        let g = S.ease(grown, 0.55, 1); guard g > 0 else { return }
        for d in [-6.0, 0, 6] { s.solid(S.round(1.5, x, 4), 18, 18 + 11.5 * g, c) { p in P(p.x + d * (p.z - 18) / 11.5, p.y, p.z) } }
    }

    @MainActor static let all: [Lesson] = [
        Lesson(title: "Your first print", icon: .play, steps: [
            Step(text: "Drop in a model", keys: ["⌘O"]) { s, t in
                s.bed()
                let f = S.ease(t, 0.1, 0.55), hop = t > 0.55 ? abs(sin((t - 0.55) * 14)) * 7 * max(0, 1 - (t - 0.55) * 4) : 0
                s.solid(box, 0, 32) { P($0.x, $0.y, $0.z + (1 - f) * 90 + hop) }
            },
            Step(text: "Slice it into layers", keys: ["⌘R"]) { s, t in
                s.bed(); let k = S.ease(t, 0.12, 0.85)
                s.layers(box, 0, 32, count: 16, share: k) { $0 % 2 == 0 ? .accent : .accentHover }
                if k < 1 { s.solid(box, 32 * k, 32, opacity: 0.45) ; s.sheet([P(-26, -23, 32 * k), P(26, -23, 32 * k), P(26, 23, 32 * k), P(-26, 23, 32 * k)]) }
            },
            Step(text: "Save it to your SD card", keys: ["⇧⌘E"]) { s, t in
                let k = S.ease(t, 0.15, 0.6), w = s.size.width, h = s.size.height, m = CGPoint(x: w / 2, y: h * 0.56), u = min(w / 520, h / 430)
                var card = Path(); card.addLines([.init(x: -52, y: -70), .init(x: 26, y: -70), .init(x: 52, y: -44), .init(x: 52, y: 70), .init(x: -52, y: 70)]); card.closeSubpath()
                let q = card.applying(.init(scaleX: u * 1.25, y: u * 1.25)).applying(.init(translationX: m.x, y: m.y + 20 * u))
                s.c.fill(q, with: .color(.surface)); s.c.stroke(q, with: .color(.muted), style: .init(lineWidth: 2, lineJoin: .round))
                for i in 0..<5 { s.c.fill(Path(roundedRect: CGRect(x: m.x + (-50 + Double(i) * 16) * u * 1.25, y: m.y + 20 * u - 62 * u * 1.25, width: 9 * u, height: 26 * u), cornerRadius: 2), with: .color(.accent.opacity(0.8))) }
                var small = s; small.zoom = 0.75 - 0.42 * k; small.shift = .init(width: 0, height: -h * 0.26 * (1 - k) + h * 0.06 * k)
                small.layers(box, 0, 32, count: 16) { $0 % 2 == 0 ? .accent : .accentHover }
                s.tick(.init(x: m.x + 62 * u, y: m.y + 100 * u), S.ease(t, 0.66, 0.78) * 1.2)
            },
        ]) { $0.chooseFiles() },
        Lesson(title: "Look around", icon: .eye, steps: [
            Step(text: "Drag to turn", keys: ["Drag"]) { s, t in
                let k = S.ease(t, 0.1, 0.9); s.turn = -28 + 100 * k; s.bed(); table(s)
                s.pointer(.init(x: s.size.width * (0.3 + 0.4 * k), y: s.size.height * 0.84), pressed: t > 0.08 && t < 0.92)
            },
            Step(text: "Right-drag to slide", keys: ["Right-drag"]) { s, t in
                let k = sin(S.ease(t, 0.1, 0.9) * .pi) * 0.2; s.shift = .init(width: s.size.width * k, height: -s.size.height * k * 0.3); s.bed(); table(s)
                s.pointer(.init(x: s.size.width * (0.35 + k), y: s.size.height * (0.84 - k * 0.3)), pressed: t > 0.08 && t < 0.92)
            },
            Step(text: "Scroll to zoom", keys: ["Scroll", "Pinch"]) { s, t in s.zoom = 1 + 0.9 * sin(S.ease(t, 0.1, 0.95) * .pi); s.bed(); table(s) },
            Step(text: "Jump to a side", keys: ["⌘0", "–", "⌘6"], seconds: 4) { s, t in
                let stops = [-28.0, 0, 90, 180, 332], i = min(3, Int(t * 4)), k = S.ease(t * 4 - Double(i), 0, 0.45); s.turn = stops[i] + (stops[i + 1] - stops[i]) * k; s.bed(); table(s)
            },
        ]) { _ in },
        Lesson(title: "Place models", icon: .move, steps: [
            Step(text: "Move", keys: ["T", "←", "→"]) { s, t in
                s.bed(); let x = -30 + 58 * S.ease(t, 0.15, 0.85)
                s.solid(box, 0, 26, .accent) { P($0.x + x, $0.y, $0.z) }
                let p = s.at(P(x, 0, 26)); s.pointer(p, pressed: t > 0.12 && t < 0.88)
            },
            Step(text: "Rotate", keys: ["R"]) { s, t in
                s.bed(); let a = S.ease(t, 0.12, 0.85) * .pi / 2
                s.c.stroke(Path { p in p.addLines((0...60).map { let b = Double($0) / 30 * .pi; return s.at(P(34 * cos(b), 34 * sin(b), 0)) }) }, with: .color(.accent), lineWidth: 2)
                s.solid(S.square(44, 20), 0, 26) { P($0.x * cos(a) - $0.y * sin(a), $0.x * sin(a) + $0.y * cos(a), $0.z) }
                s.pointer(s.at(P(34 * cos(a), 34 * sin(a), 0)), pressed: t > 0.1 && t < 0.88)
            },
            Step(text: "Click a side to lay it flat", keys: ["F"]) { s, t in
                s.bed(); let a = (1 - S.ease(t, 0.4, 0.8)) * 0.62
                // leans on its lower right edge
                func lean(_ p: P) -> P { let x = p.x - 17; return P(17 + x * cos(a) + p.z * sin(a) * 1, p.y, p.z * cos(a) - x * sin(a)) }
                s.solid(box, 0, 26, place: lean)
                if t < 0.45 { let f = S.square(34, 28).map { lean(P($0.x, $0.y, 0)) }; s.sheet(f); s.pointer(s.at((f[2] + f[3]) / 2), pressed: t > 0.3) }
            },
            Step(text: "Arrange them all", keys: ["A"]) { s, t in
                s.bed(); let k = S.ease(t, 0.25, 0.75)
                let from = [P(-44, -30, 0), P(-30, -18, 0), P(48, 26, 0), P(42, 40, 0)], to = [P(-17, -17, 0), P(17, -17, 0), P(-17, 17, 0), P(17, 17, 0)]
                for (a, b) in zip(from, to) { let p = a + (b - a) * k; s.solid(S.square(24, 24), 0, 18, k < 0.5 ? .danger : .gray) { $0 + p } }
            },
        ], tryIt: use(.move)),
        Lesson(title: "Supports", icon: .supports, steps: [
            Step(text: "Parts in the air need supports") { s, t in
                s.bed(); table(s); let a = 0.35 + 0.65 * abs(sin(t * .pi * 3))
                for x in [-28.0, 6] { s.sheet([P(x, -16, 30), P(x + 22, -16, 30), P(x + 22, 16, 30), P(x, 16, 30)], .danger.opacity(a)) }
            },
            Step(text: "Tree saves plastic, Normal is sturdier") { s, t in
                s.bed(); for x in [-20.0, 20] { tree(s, x, S.ease(t, 0.1, 0.8)) }; table(s)
            },
            Step(text: "Keep them out with a box", keys: ["B"]) { s, t in
                s.bed(); tree(s, -20, 1); let k = S.ease(t, 0.2, 0.55); tree(s, 20, 1 - S.ease(t, 0.6, 0.8)); table(s)
                if k > 0 { s.solid(S.square(24 * k, 34 * k, 20, 0), 0, 29 * k, .danger, opacity: 0.3, outline: true) }
                if t < 0.62 { s.pointer(s.at(P(20, 16, 14)), pressed: t > 0.15) }
            },
        ], tryIt: use(.block)),
        Lesson(title: "Settings that fit", icon: .sidebar, steps: [
            Step(text: "Change the whole print") { s, t in
                s.bed(); let k = S.ease(t, 0.3, 0.6)
                for x in [-25.0, 25] { s.layers(S.square(28, 28, x, 0), 0, 30, count: 10) { _ in k > 0.5 ? .accent : .gray } }
            },
            Step(text: "Or just the model you picked") { s, t in
                s.bed(); let on = t > 0.35
                s.layers(S.square(28, 28, -25, 0), 0, 30, count: 10) { _ in .gray }; s.layers(S.square(28, 28, 25, 0), 0, 30, count: on ? 20 : 10) { _ in on ? .accent : .gray }
                s.pointer(s.at(P(25, 6, 30)), pressed: t > 0.25 && t < 0.5)
            },
            Step(text: "Or from one height to another") { s, t in
                s.bed(); let k = S.ease(t, 0.2, 0.75), top = 12 + 14 * k
                s.layers(S.round(20), 0, 40, count: 20) { let z = Double($0) * 2; return z >= 12 && z < top ? .accent : .gray }
                let a = s.at(P(27, 0, 12)), b = s.at(P(27, 0, top)); s.c.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(.accent), style: .init(lineWidth: 3, lineCap: .round))
            },
            Step(text: "Search every setting", keys: ["/"]) { s, t in
                let w = s.size.width, h = s.size.height, r = CGRect(x: w * 0.22, y: h * 0.26, width: w * 0.56, height: 42), word = "seam", n = min(4, Int(max(0, t - 0.15) * 12))
                s.c.fill(Path(roundedRect: r, cornerRadius: 10), with: .color(.surface)); s.c.stroke(Path(roundedRect: r, cornerRadius: 10), with: .color(.accent), lineWidth: 1.5)
                s.c.draw(Text(String(word.prefix(n)) + (Int(t * 12) % 2 == 0 ? "|" : "")).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.fg), at: .init(x: r.minX + 16, y: r.midY), anchor: .leading)
                for (i, name) in ["Seam position", "Seam gap", "Hide the seam in corners"].enumerated() {
                    let k = S.ease(t, 0.5 + Double(i) * 0.08, 0.62 + Double(i) * 0.08), q = CGRect(x: r.minX, y: r.maxY + 12 + Double(i) * 46 + (1 - k) * 14, width: r.width, height: 38)
                    var c = s.c; c.opacity = k; c.fill(Path(roundedRect: q, cornerRadius: 9), with: .color(.surface))
                    c.draw(Text(name).font(.system(size: 13)).foregroundStyle(Color.fg), at: .init(x: q.minX + 16, y: q.midY), anchor: .leading)
                }
            },
        ]) { $0.preferences.showsSettings = true },
        Lesson(title: "Cut big models", icon: .slice, steps: [
            Step(text: "Too tall? Cut it", keys: ["C"]) { s, t in
                s.bed(); let z = 66 - 36 * S.ease(t, 0.15, 0.8)
                s.solid(S.round(16), 0, z); s.sheet([P(-26, -26, z), P(26, -26, z), P(26, 26, z), P(-26, 26, z)]); s.solid(S.round(16), z, 66, opacity: 0.75)
            },
            Step(text: "Pegs line the halves up") { s, t in
                s.bed(); let k = S.ease(t, 0.1, 0.45), gap = 16 * k
                s.solid(S.round(16), 0, 30); for x in [-7.0, 7] { s.solid(S.round(2.4, x, 0), 30, 30 + 7 * S.ease(t, 0.4, 0.65), .accent) }
                s.solid(S.round(16), 30 + gap, 54 + gap)
            },
            Step(text: "Print both, then join them") { s, t in
                s.bed(); let k = S.ease(t, 0.35, 0.8), up = sin(k * .pi) * 22
                s.solid(S.round(16, -22, 0), 0, 30, .accent); if k < 0.98 { for x in [-29.0, -15] { s.solid(S.round(2.4, x, 0), 30, 37, .accent) } }
                s.solid(S.round(16, 22, 0), 0, 32, .accent) { P($0.x - 44 * k, $0.y, $0.z + 30 * k + up) }
            },
        ], tryIt: use(.cut)),
        Lesson(title: "Check the preview", icon: .layers, steps: [
            Step(text: "Step through the layers", keys: ["↑", "↓"]) { s, t in
                s.bed(); let k = 0.25 + 0.75 * abs(cos(t * .pi * 1.5)); s.layers(S.round(22), 0, 44, count: 22, share: k) { $0 % 2 == 0 ? .accent : .accentHover }
            },
            Step(text: "Play the print", keys: ["P"], seconds: 4.4) { s, t in
                s.bed(); s.layers(S.round(22), 0, 44, count: 22, share: t) { $0 % 2 == 0 ? .accent : .accentHover }
                let a = t * 90; s.nozzle(P(22 * cos(a), 22 * sin(a), max(1, t * 44)))
            },
            Step(text: "Change color at a layer") { s, t in
                s.bed(); let k = S.ease(t, 0.3, 0.8); s.layers(S.round(22), 0, 44, count: 22) { Double($0) >= 11 && Double($0) < 11 + 11 * k ? Color(.sRGB, red: 0.15, green: 0.45, blue: 0.95) : .accent }
                s.sheet([P(-30, -30, 22), P(30, -30, 22), P(30, 30, 22), P(-30, 30, 22)].map { $0 }, .muted.opacity(1 - k))
            },
        ]) { m in if m.drawing != nil { m.mode = .preview } else if m.workspace.scene.models.isEmpty { m.chooseFiles() } else { m.slice() } },
        Lesson(title: "Calibrate a filament", icon: .heat, steps: [
            Step(text: "Print a test tower") { s, t in s.bed(); tower(s, share: S.ease(t, 0.05, 0.9)); if t < 0.92 { let a = t * 80; s.nozzle(P(13 * cos(a), 11 * sin(a), max(1, S.ease(t, 0.05, 0.9) * 56))) } },
            Step(text: "Click the part that looks best") { s, t in
                s.bed(); tower(s, best: t > 0.5); let p = s.at(P(0, 13, 28)); s.pointer(.init(x: p.x + 130 * (1 - S.ease(t, 0.05, 0.42)), y: p.y + 60 * (1 - S.ease(t, 0.05, 0.42))), pressed: t > 0.45 && t < 0.65)
            },
            Step(text: "It's saved with the filament") { s, t in
                s.bed(); tower(s, best: true); let p = s.at(P(38, 0, 30)); s.tick(p, S.ease(t, 0.15, 0.35) * 1.5); if t > 0.35 { s.label("205 °C", .init(x: p.x, y: p.y + 38), size: 16) }
            },
        ]) { $0.dialog = .calibrate },
        Lesson(title: "Send and watch", icon: .printer, steps: [
            Step(text: "Connect OctoPrint, Klipper or PrusaLink") { s, t in wire(s, t, sent: false) },
            Step(text: "Slice, then Send and print", keys: ["⌘R", "⌘E"]) { s, t in wire(s, t, sent: true) },
            Step(text: "Watch it in Monitor", seconds: 4.4) { s, t in
                s.bed(); let k = 0.2 + 0.6 * t; s.layers(box, 0, 44, count: 22, share: k) { $0 % 2 == 0 ? .accent : .accentHover }
                let a = t * 60; s.nozzle(P(17 * cos(a), 14 * sin(a), k * 44))
                let w = s.size.width * 0.5, r = CGRect(x: s.size.width / 2 - w / 2, y: s.size.height * 0.92, width: w, height: 8)
                s.c.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(.surface3)); s.c.fill(Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: w * k, height: 8), cornerRadius: 4), with: .color(.accent))
                s.label("\(Int(k * 100)) %", .init(x: r.maxX + 28, y: r.midY))
            },
        ]) { $0.mode = .monitor },
    ]

    /// Five parts, each a bit cooler than the one below.
    private static func tower(_ s: Stage, share: Double = 1, best: Bool = false) {
        for i in 0..<5 {
            let low = Double(i) * 11.2, k = min(1, max(0, share * 5 - Double(i))); guard k > 0 else { continue }
            s.solid(S.square(30, 24), low, low + 1.6 * min(1, k * 4), .surface3)
            s.layers(S.square(26, 20), low + 1.6, low + 11.2, count: 5, share: k) { _ in !best ? .accent : i == 2 ? .good : .gray }
            if k == 1 { s.label("\(215 - i * 5)", s.at(P(0, 10, low + 6)), best && i != 2 ? .black.opacity(0.75) : .white, size: 12) }
        }
    }
    /// The Mac on the left, the printer on the right.
    private static func wire(_ s: Stage, _ t: Double, sent: Bool) {
        // drawn small, shown larger
        var s = s; let big = 1.5; s.c.translateBy(x: s.size.width * (1 - big) / 2, y: s.size.height * (1 - big) / 2); s.c.scaleBy(x: big, y: big)
        let w = s.size.width, h = s.size.height, y = h * 0.5, a = CGPoint(x: w * 0.3, y: y), b = CGPoint(x: w * 0.7, y: y), k = sent ? 1 : S.ease(t, 0.1, 0.6)
        s.c.stroke(Path { $0.move(to: .init(x: a.x + 62, y: y)); $0.addLine(to: .init(x: a.x + 62 + (b.x - a.x - 118) * k, y: y)) }, with: .color(.accent), style: .init(lineWidth: 3, lineCap: .round, dash: [2, 9]))
        // the Mac
        s.c.fill(Path(roundedRect: CGRect(x: a.x - 50, y: y - 38, width: 100, height: 66), cornerRadius: 7), with: .color(.surface)); s.c.stroke(Path(roundedRect: CGRect(x: a.x - 50, y: y - 38, width: 100, height: 66), cornerRadius: 7), with: .color(.muted), lineWidth: 2)
        s.c.fill(Path(roundedRect: CGRect(x: a.x - 62, y: y + 30, width: 124, height: 7), cornerRadius: 3.5), with: .color(.muted))
        var mini = s; mini.zoom = 0.24; mini.shift = .init(width: a.x - w / 2, height: y + 12 - h * 0.62); mini.layers(box, 0, 40, count: 6)
        // the printer
        s.c.stroke(Path(roundedRect: CGRect(x: b.x - 46, y: y - 48, width: 92, height: 88), cornerRadius: 9), with: .color(.muted), lineWidth: 5)
        s.c.fill(Path(roundedRect: CGRect(x: b.x - 30, y: y + 22, width: 60, height: 5), cornerRadius: 2), with: .color(.fg))
        s.c.fill(Path(roundedRect: CGRect(x: b.x - 9, y: y - 40, width: 18, height: 20), cornerRadius: 4), with: .color(.muted))
        if sent {
            let f = S.ease(t, 0.15, 0.65), x = a.x + 70 + (b.x - a.x - 140) * f
            if f < 1 { s.c.fill(Path(roundedRect: CGRect(x: x - 11, y: y - 14, width: 22, height: 28), cornerRadius: 4), with: .color(.accent)); s.label("G", .init(x: x, y: y), .white) }
            let grown = S.ease(t, 0.68, 1) * 32; s.c.fill(Path(roundedRect: CGRect(x: b.x - 18, y: y + 22 - grown, width: 36, height: grown), cornerRadius: 2), with: .color(.accent))
        } else { s.tick(.init(x: b.x + 46, y: y - 48), S.ease(t, 0.62, 0.78)) }
    }
}

private extension Color { static var gray: Color { Stage.gray } }
