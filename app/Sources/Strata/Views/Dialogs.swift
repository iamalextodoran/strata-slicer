import EngineKit
import StrataCore
import SwiftUI

/// A card in the middle, with everything behind it dimmed.
struct DialogFrame<C: View, F: View>: View {
    var icon: Icon, title: String, width: CGFloat, close: () -> Void
    /// What Return does, and whether closing would lose something.
    var confirm: (() -> Void)?, isChanged: () -> Bool = { false }
    @ViewBuilder var content: C
    @ViewBuilder var footer: F
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture(perform: close)
            Card(radius: 20) {
                VStack(spacing: 0) {
                    CardHeader(icon: icon, title: title, close: close)
                    content
                    if F.self != EmptyView.self { HStack(spacing: 8) { footer }.padding(12).overlay(alignment: .top) { Color.line.frame(height: 1) } }
                }
            }
            .frame(width: width).fixedSize(horizontal: false, vertical: true).padding(.vertical, 24)
                .accessibilityElement(children: .contain).accessibilityLabel(title).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
        }
        .transition(.opacity)
        .onAppear { DialogKeys.shared.confirm = confirm; DialogKeys.shared.isChanged = isChanged }
    }
}

/// One that only shows something: the X closes it.
extension DialogFrame where F == EmptyView {
    init(icon: Icon, title: String, width: CGFloat, close: @escaping () -> Void, confirm: (() -> Void)?, @ViewBuilder content: () -> C) {
        self.init(icon: icon, title: title, width: width, close: close, confirm: confirm, content: content, footer: { EmptyView() })
    }
}

struct Dialogs: View {
    let model: AppModel
    var body: some View {
        ZStack {
            Group { switch model.dialog {
            case .export: if let s = model.slicing.last { ExportDialog(model: model, s: s) }
            case .printer: PrinterDialog(model: model, draft: model.workspace.printer, page: model.printerPage)
            case .saveProfile: SaveProfileDialog(model: model)
            case .update: UpdateDialog(model: model)
            case .licenses: LicensesDialog(model: model)
            case .shortcuts: ShortcutsDialog(model: model)
            case .learn: LearnView(model: model)
            case .about: AboutDialog(model: model)
            case .bug: BugDialog(model: model)
            case .server: ServerDialog(model: model, draft: model.editedServer)
            case .calibrate: CalibrationDialog(model: model)
            case .settings: SettingsDialog(model: model)
            case nil: EmptyView()
            } }
            .environment(\.isBehind, model.question != nil).accessibilityHidden(model.question != nil)
            if let q = model.question {
                QuestionDialog(q: q)
            }
        }
    }
}

/// The question is the title, and the answers say what they do.
struct QuestionDialog: View {
    let q: AppModel.Question
    var body: some View {
        let (title, rest) = q.parts
        ZStack {
            Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture {}
            Card(radius: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        IconView(q.fromAI ? .ai : q.weight == .destructive ? .warning : .help, size: 22).foregroundStyle(q.weight == .destructive && !q.fromAI ? Color.danger : .accent)
                        VStack(alignment: .leading, spacing: 6) {
                            if q.fromAI { Text("\(q.who) asks").font(.system(size: 12)).foregroundStyle(Color.muted) }
                            Text(title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            if !rest.isEmpty { ScrollView { Text(rest).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        StrataButton("Cancel", height: 32) { q.answer(false) }
                        StrataButton(q.yes, kind: q.weight == .destructive ? .destructive : .primary, height: 32) { q.answer(true) }
                    }
                }
                .padding(18)
            }
            .frame(width: 420).fixedSize(horizontal: false, vertical: true).padding(.vertical, 24)
            .accessibilityElement(children: .contain).accessibilityLabel(title).accessibilityAddTraits(.isModal).accessibilityAction(.escape) { q.answer(false) }
        }
        .transition(.opacity)
    }
}

struct ExportDialog: View {
    let model: AppModel, s: Sliced
    @State private var picture: CGImage?
    @State private var editsPrices = false
    @State private var check: PreFlight?
    var body: some View {
        let p = model.prices, c = p.cost(grams: s.grams, seconds: s.printTime)
        DialogFrame(icon: .export, title: "Check and export", width: 520, close: { model.closeDialog() }, confirm: { model.chooseExport() }) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 6) {
                        ZStack { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(hex: 0x1C1C1E)); if let picture { Image(decorative: picture, scale: 2).resizable().clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous)) } }.frame(width: 168, height: 168)
                        Text("On the printer's screen").font(.system(size: 11)).foregroundStyle(Color.muted)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(duration(s.printTime)).font(.system(size: 22, weight: .semibold)).monospacedDigit().padding(.bottom, 8)
                        line("Filament", "\(short(s.grams, digits: 1)) g, \(short(s.meters, digits: 1)) m", p.text(c.filament))
                        ForEach(s.filaments, id: \.head) { f in
                            line("   Head \(f.head + 1) · \(f.material.name)", "\(short(f.grams, digits: 1)) g, \(short(f.meters, digits: 1)) m", p.text(p.cost(grams: f.grams, seconds: 0).filament))
                        }
                        line("Electricity", "\(short(s.printTime / 3600 * p.watts / 1000, digits: 2)) kWh", p.text(c.electricity))
                        Color.line.frame(height: 1).padding(.vertical, 5)
                        line("Together", "", p.text(c.total), bold: true)
                        Text("\(s.filaments.isEmpty ? s.setup.material.name : s.filaments.map(\.material.name).joined(separator: " + ")) · \(short(s.setup.settings.number("layerHeight"))) mm · \(s.layers.count) layers · \(s.setup.printer.name)").font(.system(size: 11)).foregroundStyle(Color.muted).padding(.top, 8)
                        Button { editsPrices.toggle() } label: { Text(editsPrices ? "Hide prices" : "Change prices").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentText).contentShape(Rectangle()) }.buttonStyle(Reach()).buttonStyle(.plain).padding(.top, 6)
                    }
                }
                if editsPrices { PriceFields(prices: p) { model.preferences.prices = $0 } }
                ForEach(s.warnings, id: \.self) { w in HStack(alignment: .top, spacing: 8) { IconView(.warning, size: 14).foregroundStyle(Color.accentText); Text(w).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) } }
                if let check { PreFlightList(check: check) }
                Text("Check the temperatures and the preview, and stay with the printer while it starts. Strata comes with no warranty.").font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                Destinations(model: model, blocked: check?.verdict == .blocked)
            }
            .padding(16)
        } footer: {
            Text(s.fileName).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
            Spacer()
            StrataButton("Cancel", height: 32) { model.closeDialog() }
            StrataButton("Save…", icon: .export, kind: .primary, height: 32) { model.chooseExport() }
        }
        .task(id: s.id) { picture = model.screenPixels(s, size: 336); check = await model.workspace.preFlight(sliced: s, current: model.sliceIsCurrent) }
    }
    private func line(_ a: String, _ b: String, _ c: String, bold: Bool = false) -> some View {
        HStack { Text(a).foregroundStyle(bold ? Color.fg : .muted); Spacer(); Text(b).foregroundStyle(Color.muted); Text(c).frame(width: 84, alignment: .trailing) }.font(.system(size: 12, weight: bold ? .semibold : .regular)).monospacedDigit().frame(height: 22)
    }
}

struct PriceFields: View {
    var prices: Prices, change: (Prices) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 8) {
            row("Currency") {
                Dropdown(label: "Currency", items: { ["RON", "EUR", "USD", "GBP", "CHF", "HUF", "PLN", "CZK", "SEK", "NOK", "DKK", "CAD", "AUD", "JPY"].enumerated().map { i, c in .init(id: i, title: c, icon: nil, picked: c == prices.currency) { set { $0.currency = c } } } }) { Text(prices.currency) }
            }
            number("Spool", prices.spoolPrice, prices.currency, 0...100000) { v in { $0.spoolPrice = v } }
            number("On a spool", prices.spoolGrams, "g", 1...100000) { v in { $0.spoolGrams = v } }
            number("Electricity", prices.electricity, "/kWh", 0...1000) { v in { $0.electricity = v } }
            number("Printer uses", prices.watts, "W", 0...10000) { v in { $0.watts = v } }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
    }
    private func set(_ f: (inout Prices) -> Void) { var p = prices; f(&p); change(p) }
    private func number(_ title: String, _ value: Double, _ unit: String, _ range: ClosedRange<Double>, _ f: @escaping (Double) -> (inout Prices) -> Void) -> some View {
        row(title) { NumberField(label: title, value: value, unit: unit) { v in if range.contains(v) { set(f(v)) } } }
    }
    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View { HStack { Text(title).font(.system(size: 12)).foregroundStyle(Color.muted); Spacer(); content().frame(width: 104) } }
}

struct SaveProfileDialog: View {
    let model: AppModel
    @State private var name = ""
    var body: some View {
        let same = model.now.profiles.contains { $0.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        DialogFrame(icon: .save, title: "Save as a new profile", width: 380, close: { model.closeDialog() }, confirm: save) {
            VStack(alignment: .leading, spacing: 8) {
                TextBox(label: "Name", text: name, hint: "Like “PLA 0.2 fast”", height: 34, live: { name = $0 }, takesFocus: true, commit: { name = $0; save() })
                Text(same ? "There's already a profile with this name." : "Keeps the settings as they are now.").font(.system(size: 11)).foregroundStyle(same ? Color.danger : .muted)
            }
            .padding(16)
        } footer: {
            Spacer()
            StrataButton("Cancel", height: 32) { model.closeDialog() }
            StrataButton("Save", kind: .primary, height: 32, action: save).disabled(same || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, !model.now.profiles.contains(where: { $0.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else { return }
        if model.attempt({ try model.workspace.saveProfile(as: name) }) { model.dialog = nil }
    }
}

struct PrinterDialog: View {
    let model: AppModel
    @State var draft: Printer
    @State var page = 0
    var body: some View {
        let origin = model.workspace.library.origin(printer: draft.name), saved = model.workspace.printer
        DialogFrame(icon: .printer, title: saved.name, width: 560, close: { model.closeDialog() }, confirm: save, isChanged: { draft != model.workspace.printer }) {
            VStack(alignment: .leading, spacing: 12) {
                Segments(all: [(0, "Size and limits"), (1, "Nozzles"), (2, "Start G-code"), (3, "End G-code"), (4, "Pause G-code")], picked: page, wide: true) { page = $0 }
                if page == 0 {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible())], spacing: 8) {
                        ForEach(Printer.settings.filter { $0.id != "nozzle" }) { s in
                            HStack {
                                Text(s.label).font(.system(size: 12)).foregroundStyle(Color.muted).lineLimit(1)
                                Spacer()
                                if case .number(_, let unit) = s.kind { NumberField(label: s.label, value: draft[s.id]!, unit: unit) { v in if let no = s.problem(with: .number(v)) { model.fail(no) } else { draft[s.id] = v } }.frame(width: 100) }
                            }
                            .help(s.help)
                        }
                    }
                } else if page == 1 { NozzlePage(draft: $draft) } else {
                    Code(lines: page == 2 ? $draft.startGcode : page == 3 ? $draft.endGcode : $draft.pauseGcode).id(page)
                    if page == 4 {
                        HStack(spacing: 10) {
                            Text("Pressure advance command").font(.system(size: 12)).foregroundStyle(Color.muted)
                            TextBox(label: "Pressure advance command", text: draft.advanceGcode ?? "", hint: "M900 K{advance}", height: 28, live: { draft.advanceGcode = $0.trimmingCharacters(in: .whitespaces) }, commit: { draft.advanceGcode = $0.trimmingCharacters(in: .whitespaces) })
                        }
                        .help("Marlin: M900 K{advance}. Klipper: SET_PRESSURE_ADVANCE ADVANCE={advance}. Empty if the printer doesn't know it.")
                    }
                    Text("Use {temp}, {bed_temp}, {first_layer_temp} and {first_layer_bed_temp} for the temperatures.\(page == 3 ? " {end_z} is 10 mm above the print, or the top of the printer." : "")").font(.system(size: 11)).foregroundStyle(Color.muted)
                }
            }
            .padding(16).frame(minHeight: 250, alignment: .top)
        } footer: {
            if origin == .changed { StrataButton("Restore the original", icon: .reset, kind: .ghost, height: 32) { if model.attempt({ try model.workspace.deletePrinter(saved.name) }) { draft = model.workspace.printer } } }
            else if origin == .own { StrataButton("Delete", icon: .trash, kind: .ghost, height: 32) { if model.attempt({ try model.workspace.deletePrinter(saved.name) }) { model.dialog = nil } } }
            StrataButton("Duplicate", icon: .copy, kind: .ghost, height: 32) { duplicate() }
            Spacer()
            StrataButton("Cancel", height: 32) { model.closeDialog() }
            StrataButton("Save", kind: .primary, height: 32, action: save)
        }
    }
    private func save() {
        MainWindow.stopTyping()
        DispatchQueue.main.async { if model.attempt({ try model.workspace.savePrinter(draft) }) { model.dialog = nil } }
    }
    private func duplicate() {
        var p = draft, n = 2
        while model.now.printers.contains("\(draft.name) \(n)") { n += 1 }
        p.name = "\(draft.name) \(n)"
        if model.attempt({ try model.workspace.savePrinter(p); try model.workspace.use(printer: p.name) }) { draft = p }
    }
    /// Plain text: no smart quotes, which a printer wouldn't understand.
    private struct Code: NSViewRepresentable {
        @Binding var lines: [String]
        final class Delegate: NSObject, NSTextViewDelegate { var change: (String) -> Void = { _ in }; func textDidChange(_ n: Notification) { if let t = n.object as? NSTextView { change(t.string) } } }
        func makeCoordinator() -> Delegate { Delegate() }
        func makeNSView(context: Context) -> NSScrollView {
            let s = NSTextView.scrollablePlainDocumentContentTextView(), t = s.documentView as! NSTextView
            t.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular); t.textColor = NSColor(Color.fg); t.backgroundColor = NSColor(Color.surface2); t.textContainerInset = NSSize(width: 6, height: 8)
            t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false; t.isAutomaticTextReplacementEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false; t.isContinuousSpellCheckingEnabled = false; t.allowsUndo = true
            t.string = lines.joined(separator: "\n"); t.delegate = context.coordinator; t.setAccessibilityLabel("G-code")
            s.drawsBackground = false; s.borderType = .noBorder; s.wantsLayer = true; s.layer?.cornerRadius = 10; s.layer?.cornerCurve = .continuous
            return s
        }
        func updateNSView(_ s: NSScrollView, context: Context) {
            context.coordinator.change = { [$lines] t in $lines.wrappedValue = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        }
        func sizeThatFits(_ p: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? { CGSize(width: p.width ?? 500, height: 230) }
    }
}

/// How many heads the printer has, and the nozzle in each.
private struct NozzlePage: View {
    @Binding var draft: Printer
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Heads").font(.system(size: 12, weight: .medium))
                Text(draft.heads == 1 ? "One nozzle" : "Each with its own filament").font(.system(size: 12)).foregroundStyle(Color.muted)
                Spacer()
                StrataButton(icon: .minus, height: 26, help: "One head less") { draft.nozzles = draft.nozzles.dropLast() }.disabled(draft.heads < 2)
                Text("\(draft.heads)").font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 22)
                StrataButton(icon: .add, height: 26, help: "One head more") { draft.nozzles += [draft.nozzles.last ?? 0.4] }.disabled(draft.heads > 15)
            }
            Color.line.frame(height: 1)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(0..<max(1, draft.heads), id: \.self) { i in
                        HStack(spacing: 10) {
                            Text(draft.heads == 1 ? "Nozzle size" : "Head \(i + 1)").font(.system(size: 12)).foregroundStyle(Color.muted).frame(width: 74, alignment: .leading)
                            Segments(all: [0.2, 0.4, 0.6, 0.8].map { ($0, short($0)) }, picked: draft.nozzle(head: i), wide: true) { set(i, $0) }
                            NumberField(label: "Nozzle \(i + 1)", value: draft.nozzle(head: i), unit: "mm") { if (0.1...2).contains($0) { set(i, $0) } }.frame(width: 84)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize).frame(height: min(230, CGFloat(max(1, draft.heads)) * 38))
            Text(draft.heads == 1 ? "Layers get thinner by themselves if they're too thick for a smaller nozzle." : "Only count heads the printer really has. Mixed sizes can leave marks on the prime tower, so try a small print first.")
                .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func set(_ i: Int, _ v: Double) { var all = draft.nozzles; all[i] = v; draft.nozzles = all }
}
