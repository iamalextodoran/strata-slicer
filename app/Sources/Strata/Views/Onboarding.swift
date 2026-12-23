import AppKit
import EngineKit
import StrataCore
import SwiftUI

/// The welcome, in the real window. Only the printer has to be picked: everything else can be skipped.
enum Onboarding: Int, CaseIterable {
    case welcome, printer, filaments, tour, ai, done
    var canSkip: Bool { self != .printer }
}

/// What opens once the welcome closes.
enum AfterOnboarding { case connect, chat }

/// The parts of the window that the tour points at.
enum TourSpot: Hashable { case settings, heads, tools, suggest, modes, slice, ai }

struct TourSpots: PreferenceKey {
    static let defaultValue: [TourSpot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourSpot: Anchor<CGRect>], nextValue: () -> [TourSpot: Anchor<CGRect>]) { value.merge(nextValue()) { $1 } }
}

extension View {
    /// Where the tour can point at this.
    func tourSpot(_ spot: TourSpot) -> some View { anchorPreference(key: TourSpots.self, value: .bounds) { [spot: $0] } }
}

extension AppModel {
    func startOnboarding(at step: Onboarding = .welcome) {
        mode = .prepare; tool = nil; dialog = nil; showsConnect = false; showsChat = false; dismissTip()
        if setups.shown { setups.dismiss() }
        tourStop = 0; choseOnboardingPrinter = false; afterOnboarding = nil; skippingOnboarding = false
        onboarding = step
    }

    /// The printer step lets you on once a printer was picked, now or before.
    var canLeavePrinterStep: Bool { choseOnboardingPrinter || preferences.pickedPrinter }

    var tourStops: [TourSpot] { [.settings] + (workspace.heads.count > 1 ? [.heads] : []) + [.tools, .suggest, .slice, .modes, .ai] }

    func onboardingNext() {
        guard let step = onboarding else { return }
        switch step {
        case .welcome: rememberWelcome(); onboarding = .printer
        case .printer:
            guard canLeavePrinterStep else { return }
            preferences.pickedPrinter = true
            if skippingOnboarding { finishOnboarding() } else { onboarding = .filaments }
        case .filaments: tourStop = 0; preferences.showsSettings = true; mode = .prepare; tool = nil; onboarding = .tour
        case .tour: if tourStop + 1 < tourStops.count { tourStop += 1 } else { onboarding = .ai }
        case .ai: onboarding = .done
        case .done: finishOnboarding()
        }
    }

    /// Past this step, as it is. Skipping the welcome skips everything but the printer.
    func onboardingSkip() {
        guard let step = onboarding, step.canSkip else { return }
        switch step {
        case .welcome: skipAllOnboarding()
        case .tour: onboarding = .ai
        case .ai: afterOnboarding = nil; onboarding = .done
        case .done: finishOnboarding()
        default: onboardingNext()
        }
    }

    func onboardingBack() {
        guard let step = onboarding else { return }
        if step == .tour, tourStop > 0 { tourStop -= 1; return }
        if step == .ai { tourStop = tourStops.count - 1; onboarding = .tour; return }
        if let before = Onboarding(rawValue: step.rawValue - 1) { onboarding = before }
    }

    func skipAllOnboarding() {
        rememberWelcome()
        if preferences.pickedPrinter { finishOnboarding() } else { skippingOnboarding = true; onboarding = .printer }
    }

    func finishOnboarding() {
        guard preferences.pickedPrinter else { onboarding = .printer; return }
        onboarding = nil; skippingOnboarding = false
        switch afterOnboarding { case .connect?: showsConnect = true; case .chat?: showsChat = true; case nil: break }
        afterOnboarding = nil
    }

    /// Quit after the welcome, and next time it starts at the printer.
    private func rememberWelcome() { if !preferences.seenTips.contains("welcome") { preferences.seenTips.append("welcome") } }

    func pickPrinter(_ name: String) {
        guard attempt({ try workspace.use(printer: name) }) else { return }
        choseOnboardingPrinter = true
        if workspace.scene.models.isEmpty { fit() }
    }

    private static func printerSearch(in v: NSView?) -> NSTextField? {
        guard let v else { return nil }
        if let f = v as? LineInput.Field, f.placeholderString == "Search printers" { return f }
        return v.subviews.lazy.compactMap { printerSearch(in: $0) }.first
    }

    /// Return goes on, Esc skips, the arrows go back and on.
    func onboardingKey(_ e: NSEvent) {
        switch e.specialKey {
        case .leftArrow?: onboardingBack(); return
        case .rightArrow?: onboardingNext(); return
        default: break
        }
        // on the printer step, typing searches, wherever the keyboard was
        if onboarding == .printer, let typed = e.characters, !typed.isEmpty, typed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || " -+".unicodeScalars.contains($0) }),
           let w = NSApp.windows.first(where: { $0 is MainWindow }), let field = Self.printerSearch(in: w.contentView) {
            w.makeFirstResponder(field)
            (w.firstResponder as? NSTextView)?.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        switch e.charactersIgnoringModifiers {
        case "\r": onboardingNext()
        case "\u{1B}": onboardingSkip()
        default: break
        }
    }
}

// MARK: - The views

struct OnboardingView: View {
    let model: AppModel, spots: [TourSpot: CGRect], size: CGSize
    var body: some View {
        if let step = model.onboarding {
            ZStack {
                if step == .tour {
                    TourLayer(model: model, spots: spots, size: size)
                } else {
                    let middle = step == .welcome || step == .done
                    Rectangle()
                        .fill(middle ? AnyShapeStyle(Color.black.opacity(0.42))
                              : AnyShapeStyle(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.32), .black.opacity(0.06)], startPoint: .leading, endPoint: .trailing)))
                        .contentShape(Rectangle()).onTapGesture {}
                    OnboardingCard(model: model, step: step)
                        .frame(width: middle ? 480 : 456)
                        .frame(maxHeight: size.height - 72)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: middle ? .center : .leading)
                        .padding(.leading, middle ? 0 : 32)
                        .id(step)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: middle ? 0 : -16)), removal: .opacity))
                }
            }
            .animation(.spring(duration: 0.35, bounce: 0.15), value: step)
            .accessibilityAddTraits(.isModal)
        }
    }
}

private struct OnboardingCard: View {
    let model: AppModel, step: Onboarding
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if step != .welcome && step != .done {
                HStack {
                    Progress(step: step)
                    Spacer()
                    if step != .printer {
                        Button("Skip all") { model.skipAllOnboarding() }.buttonStyle(Reach()).buttonStyle(.plain)
                            .font(.system(size: 12)).foregroundStyle(Color.muted).help("Keep the rest as it is")
                    }
                }
            }
            switch step {
            case .welcome: WelcomeStep()
            case .printer: PrinterStep(model: model)
            case .filaments: FilamentStep(model: model)
            case .ai: AIStep(model: model)
            case .done: DoneStep(model: model)
            case .tour: EmptyView()
            }
            if let m = model.message?.text, step == .printer {
                Text(m).font(.system(size: 11.5)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.surface).shadow(color: .black.opacity(0.25), radius: 30, y: 12))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.line))
        .accessibilityElement(children: .contain).accessibilityLabel("Welcome")
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            if step != .welcome { StrataButton("Back", icon: .left, kind: .ghost, height: 32) { model.onboardingBack() } }
            Spacer()
            switch step {
            case .welcome:
                StrataButton("Skip", kind: .ghost, height: 32, help: "Only pick the printer") { model.onboardingSkip() }
                StrataButton("Get started", kind: .primary, height: 32) { model.onboardingNext() }
            case .printer:
                StrataButton(model.skippingOnboarding ? "Done" : "Continue", kind: .primary, height: 32, help: model.canLeavePrinterStep ? nil : "Pick your printer first") { model.onboardingNext() }
                    .disabled(!model.canLeavePrinterStep)
            case .ai:
                StrataButton("Maybe later", kind: .ghost, height: 32) { model.onboardingSkip() }
                StrataButton("Continue", kind: .primary, height: 32) { model.onboardingNext() }
            case .done:
                StrataButton(model.afterOnboarding == .connect ? "Connect an AI" : model.afterOnboarding == .chat ? "Open the chat" : "Start", kind: .primary, height: 32) { model.onboardingNext() }
            default:
                StrataButton("Skip", kind: .ghost, height: 32) { model.onboardingSkip() }
                StrataButton("Continue", kind: .primary, height: 32) { model.onboardingNext() }
            }
        }
    }
}

/// Where you are: a dot for each step.
private struct Progress: View {
    let step: Onboarding
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Onboarding.allCases.dropFirst(), id: \.self) { s in
                Capsule().fill(s == step ? Color.accent : s.rawValue < step.rawValue ? Color.accent.opacity(0.4) : Color.line)
                    .frame(width: s == step ? 18 : 6, height: 6)
            }
        }
        .animation(.spring(duration: 0.3), value: step)
        .accessibilityElement().accessibilityLabel("Step \(step.rawValue) of \(Onboarding.allCases.count - 1)")
    }
}

private struct Title: View {
    let text: String, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.system(size: 20, weight: .semibold))
            Text(detail).font(.system(size: 12.5)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: welcome

private struct WelcomeStep: View {
    var body: some View {
        VStack(spacing: 18) {
            BuildingLogo().frame(width: 104, height: 104).padding(.top, 6)
            VStack(spacing: 8) {
                Text("Welcome to Strata Slicer").font(.system(size: 22, weight: .semibold))
                Text("A minute to set it up for your printer. Only the printer is needed: the rest you can skip.")
                    .font(.system(size: 13)).foregroundStyle(Color.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                row(.fast, "Slices in seconds, and the preview is there right away")
                row(.special, "Suggest works out how to lie, support and set up a model")
                row(.ai, "AI apps on this Mac can drive it, within limits they can't change")
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
        }
        .frame(maxWidth: .infinity)
    }
    private func row(_ icon: Icon, _ text: String) -> some View {
        HStack(spacing: 10) { IconView(icon, size: 15).foregroundStyle(Color.accentText); Text(text).font(.system(size: 12.5)) }
    }
}

/// The logo, printed a layer at a time.
struct BuildingLogo: View {
    @State private var start = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { t in
            let p = min(1, t.date.timeIntervalSince(start) / 2.4)
            Canvas { c, size in
                let s = size.width / 64
                c.scaleBy(x: s, y: s)
                c.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerRadius: 15, style: .continuous),
                       with: .linearGradient(Gradient(colors: [Color(.sRGB, red: 1, green: 0.56, blue: 0.25), Color(.sRGB, red: 0.89, green: 0.33, blue: 0.04)]), startPoint: .zero, endPoint: CGPoint(x: 64, y: 64)))
                let bars: [(x: Double, y: Double, w: Double, a: Double)] = [(12, 44.5, 40, 1), (15, 35, 34, 0.92), (18, 25.5, 28, 0.84), (21, 16, 13, 0.76)]
                var nozzle = CGPoint(x: 15.5, y: 44.5)
                for (i, b) in bars.enumerated() {
                    // an easy start and stop on each layer
                    let raw = max(0, min(1, p * 4.4 - Double(i) * 1.1)), done = raw * raw * (3 - 2 * raw)
                    if done > 0 { c.fill(Path(roundedRect: CGRect(x: b.x, y: b.y, width: max(6.6, b.w * done), height: 6.6), cornerRadius: 3.3), with: .color(.white.opacity(b.a))) }
                    if raw > 0 { nozzle = CGPoint(x: b.x + b.w * done + 3.5, y: b.y) }
                }
                c.fill(Path(ellipseIn: CGRect(x: nozzle.x, y: nozzle.y, width: 6.6, height: 6.6)), with: .color(.white))
            }
        }
        .shadow(color: Color.accent.opacity(0.35), radius: 18, y: 8)
        .accessibilityHidden(true)
    }
}

// MARK: printer

private struct PrinterStep: View {
    let model: AppModel
    @State private var query = ""
    @State private var other = false
    var body: some View {
        let w = model.workspace, all = w.library.printers
        let shown = all.filter { p in query.lowercased().split(separator: " ").allSatisfy { p.name.lowercased().contains($0) } }
        let picked = model.canLeavePrinterStep ? w.printer.name : nil
        let biggest = max(all.map { max($0.width, $0.depth) }.max() ?? 250, 250)
        VStack(alignment: .leading, spacing: 14) {
            Title(text: "Which printer do you have?", detail: "Strata sizes the bed, the heads and the start G-code to it. You can change it any time in Print > Printer…")
            TextBox(label: "Search printers", text: query, hint: "Search printers", icon: .search, live: { query = $0 }, takesFocus: true) { _ in submit(shown) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(shown, id: \.name) { p in
                        PrinterCard(printer: p, picked: p.name == picked, biggest: biggest) { other = false; model.pickPrinter(p.name) }
                    }
                    OtherCard(open: other) { other.toggle() }
                }
                if other { OtherPrinter(model: model) { other = false } .padding(.top, 10).transition(.opacity) }
            }
            .scrollIndicators(.automatic).frame(maxHeight: 340)
            SafetyNote()
        }
        .animation(.snappy, value: other)
    }
    /// Return picks the first printer that fits the search, or goes on once it's picked.
    private func submit(_ shown: [Printer]) {
        if !query.isEmpty, let first = shown.first, !(model.canLeavePrinterStep && first.name == model.workspace.printer.name) { model.pickPrinter(first.name) }
        else if model.canLeavePrinterStep { model.onboardingNext() }
    }
}

/// On the one step nobody can skip, and in About.
struct SafetyNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            IconView(.warning, size: 13).foregroundStyle(Color.accentText).padding(.top, 1)
            Text("Strata comes with no warranty. A wrong setting can damage a printer or start a fire: check the temperatures and the preview, and stay with the printer, above all for a first print.")
                .font(.system(size: 11.5)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PrinterCard: View {
    let printer: Printer, picked: Bool, biggest: Double, pick: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                BedSketch(printer: printer, picked: picked, biggest: biggest).frame(width: 54, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(printer.name).font(.system(size: 12, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text("\(short(printer.width)) × \(short(printer.depth)) × \(short(printer.height)) mm").font(.system(size: 11)).foregroundStyle(Color.muted).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    if printer.untested { Text("Not tried on a real one yet").font(.system(size: 11)).foregroundStyle(Color.muted).help("Its settings come from published ones. Watch your first print.") }
                    if printer.heads > 1 { Text("\(printer.heads) heads").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentText) }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(8).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(picked ? Color.accent.opacity(0.1) : over ? Color.surface2 : .surface))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(picked ? Color.accent : .line, lineWidth: picked ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }
        .accessibilityLabel(printer.name).accessibilityValue("\(short(printer.width)) by \(short(printer.depth)) by \(short(printer.height)) mm\(printer.untested ? ", not tried on a real one yet" : "")").accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// The bed from above, to scale with the others, and a nozzle for each head.
private struct BedSketch: View {
    let printer: Printer, picked: Bool, biggest: Double
    var body: some View {
        Canvas { c, size in
            let k = min(size.width - 4, size.height - 10) / biggest, w = printer.width * k, d = printer.depth * k
            let r = CGRect(x: (size.width - w) / 2, y: size.height - d - 2, width: w, height: d)
            c.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(picked ? Color.accent.opacity(0.18) : Color.surface3))
            for i in 1..<4 {
                let f = Double(i) / 4
                var g = Path(); g.move(to: CGPoint(x: r.minX + r.width * f, y: r.minY)); g.addLine(to: CGPoint(x: r.minX + r.width * f, y: r.maxY))
                g.move(to: CGPoint(x: r.minX, y: r.minY + r.height * f)); g.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * f))
                c.stroke(g, with: .color(Color.line), lineWidth: 0.5)
            }
            c.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(picked ? Color.accent : Color.muted.opacity(0.6)), lineWidth: 1)
            let n = max(1, printer.heads), gap = 6.0, x0 = r.midX - gap * Double(n - 1) / 2
            for i in 0..<n {
                c.fill(Path(ellipseIn: CGRect(x: x0 + gap * Double(i) - 2, y: r.minY - 5, width: 4, height: 4)),
                       with: .color(n > 1 ? Color(filament: Head.standard(i).color, head: i) : Color.muted))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct OtherCard: View {
    let open: Bool, toggle: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                IconView(.add, size: 18).foregroundStyle(Color.muted).frame(width: 54, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Another printer").font(.system(size: 12, weight: .semibold))
                    Text("Type in its size").font(.system(size: 11)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(open ? Color.surface2 : over ? Color.surface2 : .surface))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel("Another printer")
    }
}

/// A printer that isn't in the list: its name and size, with a Marlin printer's G-code to start from.
private struct OtherPrinter: View {
    let model: AppModel, done: () -> Void
    @State private var name = "My Printer"
    @State private var width = "220"
    @State private var depth = "220"
    @State private var height = "250"
    @State private var nozzleTemp = "240"
    @State private var bedTemp = "80"
    var body: some View {
        let base = model.workspace.library.fallbackPrinter
        VStack(alignment: .leading, spacing: 10) {
            TextBox(label: "Printer name", text: name, hint: "Name", live: { name = $0 })
            HStack(spacing: 8) {
                size("Width", width) { width = $0 }
                size("Depth", depth) { depth = $0 }
                size("Height", height) { height = $0 }
            }
            HStack(spacing: 8) {
                size("Hottest nozzle", nozzleTemp, "°C") { nozzleTemp = $0 }
                size("Hottest bed", bedTemp, "°C") { bedTemp = $0 }
            }
            Text("Look up both temperatures in its manual: 240 °C is the most for a hotend with a PTFE tube down to the nozzle. The start and end G-code are for a Marlin printer that homes to the front left. Check them in Print > Printer… and watch the first print.")
                .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            StrataButton("Add this printer", icon: .add, kind: .primary, height: 30) { add(base) }.wide()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
    }
    private func size(_ label: String, _ text: String, _ unit: String = "mm", _ set: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(label), \(unit)").font(.system(size: 11)).foregroundStyle(Color.muted)
            TextBox(label: "\(label) in \(unit)", text: text, live: set)
        }
    }
    private func add(_ base: Printer) {
        guard let w = Double(width), let d = Double(depth), let h = Double(height), w > 0, d > 0, h > 0 else { model.fail("The size is three numbers in mm, like 220, 220 and 250."); return }
        let clean = (try? Library.cleanName(name)) ?? name
        if (try? model.workspace.library.printer(clean)) != nil { model.fail("There's already a printer called \(clean). Pick it, or use another name."); return }
        guard let hot = Double(nozzleTemp), let bed = Double(bedTemp), 150...GCodeCheck.hottestNozzle ~= hot, 0...GCodeCheck.hottestBed ~= bed else { model.fail("The nozzle's limit is 150 to 300 °C and the bed's is 0 to 120 °C."); return }
        let p = Printer.custom(clean, width: w, depth: d, height: h, maxNozzleTemp: hot, maxBedTemp: bed, from: base)
        if model.attempt({ try model.workspace.savePrinter(p) }) { model.pickPrinter(clean); done() }
    }
}

// MARK: filaments

private struct FilamentStep: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, heads = w.heads
        VStack(alignment: .leading, spacing: 14) {
            if heads.count == 1 {
                Title(text: "What's loaded?", detail: "The filament you print with most. You can change it any time above the settings.")
                let now = (try? w.material(head: 0))?.name
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(w.library.materials, id: \.name) { m in
                        Chip(title: m.name, detail: "\(short(m.temp)) °C · bed \(short(m.bedTemp)) °C", picked: m.name == now) { model.attempt { try w.load(m.name, head: 0) } }
                    }
                }
            } else {
                Title(text: "What's in each head?", detail: "Each head can hold its own filament. Its color is how the bed and the preview show it.")
                VStack(spacing: 10) {
                    ForEach(Array(heads.enumerated()), id: \.offset) { i, h in HeadLine(model: model, head: i, info: h) }
                }
                Text("Pick models and press 1 to \(heads.count) to print them with that head, or paint with P.").font(.system(size: 11.5)).foregroundStyle(Color.muted)
            }
        }
    }
}

private struct Chip: View {
    let title: String, detail: String, picked: Bool, pick: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if picked { IconView(.check, size: 12).foregroundStyle(Color.accentText) }
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(Color.muted).monospacedDigit()
            }
            .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(picked ? Color.accent.opacity(0.1) : over ? Color.surface2 : .surface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(picked ? Color.accent : .line, lineWidth: picked ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel(title).accessibilityAddTraits(picked ? .isSelected : [])
    }
}

private struct HeadLine: View {
    let model: AppModel, head: Int, info: Head
    var body: some View {
        let w = model.workspace, now = (try? w.material(head: head))?.name ?? "?"
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color(filament: info.color, head: head))
                Text("\(head + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(darkColor(info.color) ? .white : .black)
            }
            .frame(width: 24, height: 24)
            Dropdown(label: "Filament in head \(head + 1)", height: 28, items: {
                w.library.materials.enumerated().map { i, m in DropdownList.Item(id: i, title: m.name, detail: "\(short(m.temp))°", picked: m.name == now) { model.attempt { try w.load(m.name, head: head) } } }
            }) { Text(now).lineLimit(1) }
            .frame(width: 150)
            HStack(spacing: 4) {
                ForEach(Head.colors.prefix(8), id: \.self) { c in
                    Button { model.attempt { try w.color(c, head: head) } } label: {
                        Circle().fill(Color(filament: c, head: head))
                            .overlay(Circle().strokeBorder(c == info.color ? Color.accent : Color.line, lineWidth: c == info.color ? 2 : 1))
                            .frame(width: 18, height: 18).contentShape(Circle())
                    }
                    .buttonStyle(Reach()).buttonStyle(.plain).help(c).accessibilityLabel("Color \(c) for head \(head + 1)")
                }
            }
        }
    }
}

/// Black or white writing goes on it.
private func darkColor(_ hex: String) -> Bool {
    let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
    let r = Double(v >> 16 & 255), g = Double(v >> 8 & 255), b = Double(v & 255)
    return 0.299 * r + 0.587 * g + 0.114 * b < 150
}

// MARK: AI

private struct AIStep: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title(text: "Want an AI to help?", detail: "Optional, and Strata works just the same without it. Pick one to set it up when you're done here.")
            Option(icon: .ai, title: "Connect an AI app", detail: "Claude Code, Codex, the Claude app or any app that uses MCP. Strata shows what to copy.", picked: model.afterOnboarding == .connect) {
                model.afterOnboarding = model.afterOnboarding == .connect ? nil : .connect
            }
            Option(icon: .chat, title: "Chat with Claude in Strata", detail: "On your own Anthropic API key, which stays in your Mac's Keychain.", picked: model.afterOnboarding == .chat) {
                model.afterOnboarding = model.afterOnboarding == .chat ? nil : .chat
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Whatever you pick, an AI here can never:").font(.system(size: 12, weight: .semibold))
                ForEach(["Heat the nozzle past 300 °C, the bed past 120 °C or the chamber past 70 °C",
                         "Replace your files, or change your saved profiles, filaments or printers, without your yes in this window",
                         "Send anything to your printer",
                         "Change anything while AI control is off. It starts off."], id: \.self) { t in
                    HStack(alignment: .top, spacing: 8) {
                        IconView(.stop, size: 12).foregroundStyle(Color.muted).padding(.top, 2)
                        Text(t).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
        }
    }
}

private struct Option: View {
    let icon: Icon, title: String, detail: String, picked: Bool, pick: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: pick) {
            HStack(alignment: .top, spacing: 12) {
                IconView(icon, size: 18).foregroundStyle(picked ? Color.accentText : .muted).frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(picked ? Color.accent.opacity(0.14) : Color.surface2))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Circle().strokeBorder(picked ? Color.accent : .line, lineWidth: picked ? 5 : 1.5).frame(width: 16, height: 16).padding(.top, 2)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(over ? Color.surface2.opacity(0.6) : .surface))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(picked ? Color.accent : .line, lineWidth: picked ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel(title).accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// MARK: done

private struct DoneStep: View {
    let model: AppModel
    var body: some View {
        let w = model.workspace, names = w.heads.indices.compactMap { (try? w.material(head: $0))?.name }
        let loaded = names.count == 1 ? names[0] : Set(names).count == 1 ? "\(names[0]) in all \(names.count) heads" : names.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: ", ")
        VStack(spacing: 16) {
            IconView(.check, size: 26).foregroundStyle(.white).frame(width: 56, height: 56).background(Circle().fill(Color.good)).padding(.top, 4)
            VStack(spacing: 6) {
                Text("You're set").font(.system(size: 22, weight: .semibold))
                Text("\(w.printer.name), with \(loaded).").font(.system(size: 12.5)).foregroundStyle(Color.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text("Drop a model on the window to start.").font(.system(size: 12.5)).foregroundStyle(Color.muted)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow { key("Open a model", "⌘O"); key("Suggest a setup", "⌘K") }
                GridRow { key("Slice", "⌘R"); key("Export G-code", "⌘E") }
                GridRow { key("Prepare or Preview", "Tab"); key("Search settings", "/") }
            }
            .padding(14).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
            Text("See this again from Help > Welcome to Strata.").font(.system(size: 11)).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity)
    }
    private func key(_ what: String, _ keys: String) -> some View {
        HStack(spacing: 8) {
            Text(keys).font(.system(size: 11, weight: .semibold)).monospacedDigit().padding(.horizontal, 6).frame(minWidth: 30, minHeight: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.surface)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.line))
            Text(what).font(.system(size: 12))
        }
    }
}

// MARK: the tour

private struct TourLayer: View {
    let model: AppModel, spots: [TourSpot: CGRect], size: CGSize
    var body: some View {
        let stops = model.tourStops, i = min(model.tourStop, stops.count - 1), spot = stops[i]
        // Around it, but never past the window's edge. The settings are the edge, so there it's drawn along the panel itself.
        let docked = spot == .settings
        let r = spots[spot].map { docked ? $0 : $0.insetBy(dx: -6, dy: -6).intersection(CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)) }
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.black.opacity(0.45))
                .mask {
                    Rectangle().overlay {
                        if let r { Outline(docked: docked).frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY).blendMode(.destinationOut) }
                    }
                    .compositingGroup()
                }
                .contentShape(Rectangle()).onTapGesture {}
            if let r {
                Outline(docked: docked, inset: 1).stroke(Color.accent, lineWidth: 2)
                    .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY).allowsHitTesting(false)
            }
            Callout(model: model, spot: spot, number: i + 1, of: stops.count)
                .frame(width: 300).fixedSize(horizontal: false, vertical: true)
                .position(place(r))
        }
        .frame(width: size.width, height: size.height)
        .animation(.spring(duration: 0.4, bounce: 0.12), value: model.tourStop)
    }
    /// Next to what it points at, inside the window.
    private func place(_ r: CGRect?) -> CGPoint {
        let w = 300.0, h = 170.0, m = 16.0
        guard let r else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        func clampX(_ x: Double) -> Double { min(max(x, w / 2 + m), size.width - w / 2 - m) }
        func clampY(_ y: Double) -> Double { min(max(y, h / 2 + m), size.height - h / 2 - m) }
        if r.height < 80 { return CGPoint(x: clampX(r.midX), y: clampY(r.maxY + m + h / 2)) }      // small things in the top bar: under them
        if r.maxX + m + w < size.width - m { return CGPoint(x: r.maxX + m + w / 2, y: clampY(r.midY)) }
        return CGPoint(x: r.minX - m - w / 2, y: clampY(r.midY))
    }
}

/// Rounded around things that float. Docked at the window's left side: square, except for the window's own corner.
private struct Outline: Shape {
    var docked: Bool, inset: CGFloat = 0
    func path(in r: CGRect) -> Path {
        let r = r.insetBy(dx: inset, dy: inset)
        if !docked { return Path(roundedRect: r, cornerRadius: 12 - inset, style: .continuous) }
        let full = NSApp.windows.first { $0 is MainWindow }?.styleMask.contains(.fullScreen) ?? false
        return UnevenRoundedRectangle(bottomLeadingRadius: full ? 0 : 16 - inset, style: .continuous).path(in: r)
    }
}

private struct Callout: View {
    let model: AppModel, spot: TourSpot, number: Int, of: Int
    var body: some View {
        let (title, text) = words
        VStack(alignment: .leading, spacing: 8) {
            Text("\(number) of \(of)").font(.system(size: 11)).foregroundStyle(Color.muted).monospacedDigit()
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Skip tour") { model.onboardingSkip() }.buttonStyle(Reach()).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.muted)
                Spacer()
                StrataButton(icon: .left, kind: .ghost, height: 28, help: "Back") { model.onboardingBack() }
                StrataButton(number == of ? "Done" : "Next", kind: .primary, height: 28) { model.onboardingNext() }
            }
            .padding(.top, 4)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.surface).shadow(color: .black.opacity(0.25), radius: 24, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.line))
        .id(spot).transition(.opacity)
        .accessibilityElement(children: .contain).accessibilityLabel("Tour: \(title)")
    }
    private var words: (String, String) {
        let heads = model.workspace.heads.count
        switch spot {
        case .settings: return ("Print settings", "Simple shows what changes from print to print, Expert shows all of them. Press / to search them.")
        case .heads: return ("Your heads", "Click one to change its filament or color. Pick models and press 1 to \(heads) to print them with that head.")
        case .tools: return ("Tools", "Move, rotate, scale or lay flat the picked model, block or add supports\(heads > 1 ? ", and paint parts with another head" : ""). Each has a key: T, R, S, F, B\(heads > 1 ? ", P" : "").")
        case .suggest: return ("Suggest", "Not sure how to print a model? Suggest (⌘K) works out how it lies, its supports and settings, and slices each way for the real time and grams.")
        case .slice: return ("Slice and export", "Slice (⌘R) when it's ready, look through the layers, then export the G-code (⌘E) for the printer.")
        case .modes: return ("Prepare, Preview, Monitor", "Place models, check the slice layer by layer, then watch a connected printer. Tab switches the first two.")
        case .ai: return ("AI", "Let an AI app like Claude Code or Codex drive Strata, or chat with Claude right here. Both stay off until you turn them on.")
        }
    }
}
