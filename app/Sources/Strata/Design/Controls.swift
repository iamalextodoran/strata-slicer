import AppKit
import StrataCore
import SwiftUI

/// `destructive` is for the answer that loses something: red words, never the button that stands out.
enum ButtonKind { case primary, secondary, ghost, danger, destructive }

/// Every button in the app.
struct StrataButtonStyle: ButtonStyle {
    var kind = ButtonKind.secondary, height: CGFloat = 28, square = false, on = false
    func makeBody(configuration c: Configuration) -> some View { Face(kind: kind, height: height, square: square, on: on, pressed: c.isPressed, label: c.label) }

    private struct Face<L: View>: View {
        var kind: ButtonKind, height: CGFloat, square: Bool, on: Bool, pressed: Bool, label: L
        @State private var over = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.wideButton) private var wide
        @Environment(\.joinedEdge) private var joined
        @Environment(\.buttonRadius) private var radius
        var body: some View {
            label.font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(ink)
                .padding(.horizontal, square ? 0 : 10).frame(maxWidth: wide ? .infinity : nil).frame(width: square ? height : nil, height: height)
                .background(shape.fill(fill))
                .overlay { if kind == .secondary || kind == .destructive { shape.strokeBorder(Color.line) } }
                .contentShape(Rectangle())
                .scaleEffect(pressed && joined == nil ? 0.97 : 1).opacity(enabled ? 1 : 0.45)
                .onHover { over = $0 }
                .animation(.snappy, value: pressed).animation(.snappy, value: over)
        }
        /// Square on the side where another button touches it.
        private var shape: UnevenRoundedRectangle {
            let l: CGFloat = joined == .leading ? 0 : radius, r: CGFloat = joined == .trailing ? 0 : radius
            return UnevenRoundedRectangle(topLeadingRadius: l, bottomLeadingRadius: l, bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
        }
        private var ink: Color {
            switch kind { case .primary, .danger: .white; case .destructive: .danger; case .secondary, .ghost: on ? .accentText : .fg }
        }
        private var fill: Color {
            switch kind {
            case .primary: pressed ? .accentPressed : over ? .accentHover : .accentFill
            case .danger: .dangerFill.opacity(pressed ? 0.8 : over ? 0.9 : 1)
            case .secondary, .destructive: pressed ? .surface3 : over ? .surface2 : .surface
            case .ghost: on ? .accent.opacity(0.16) : pressed ? .surface3 : over ? .surface2 : .clear
            }
        }
    }
}

/// Words, an icon, or both.
struct StrataButton: View {
    var title: String?, icon: Icon?, kind = ButtonKind.secondary, height: CGFloat = 28, on = false, busy = false, web = false, help: String?, action: () -> Void
    /// `busy` turns the icon into a spinner. `web` marks one that leaves Strata for the browser.
    init(_ title: String? = nil, icon: Icon? = nil, kind: ButtonKind = .secondary, height: CGFloat = 28, on: Bool = false, busy: Bool = false, web: Bool = false, help: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.busy = busy; self.web = web; self.kind = kind; self.height = height; self.on = on; self.help = help; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy { Spinner(light: kind == .primary || kind == .danger) } else if let icon { IconView(icon, size: title == nil ? min(17, height * 0.56) : 14) }
                if let title { Text(title) }
                if web { IconView(.external, size: 12).opacity(0.65) }
            }
        }
        .buttonStyle(Reach()).buttonStyle(StrataButtonStyle(kind: kind, height: height, square: title == nil, on: on))
        .help(help ?? (web ? "Opens in your browser" : "")).accessibilityLabel(title ?? help ?? "").accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct Spinner: View {
    var light: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View { ProgressView().controlSize(.mini).frame(width: 14, height: 14).environment(\.colorScheme, light ? .dark : scheme) }
}

/// Something that floats above the 3D view.
struct Card<Content: View>: View {
    var radius: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content.background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.surface).shadow(color: .black.opacity(0.16), radius: 12, y: 6))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.line))
            .foregroundStyle(Color.fg)
    }
}

struct CardHeader: View {
    var icon: Icon, title: String, close: (() -> Void)?
    var body: some View {
        HStack(spacing: 8) {
            IconView(icon).foregroundStyle(Color.accent)
            Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let close { StrataButton(icon: .close, kind: .ghost, height: 24, help: "Close", action: close) }
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 38)
        .overlay(alignment: .bottom) { Color.line.frame(height: 1) }
    }
}

/// A number you can type. Return, Tab or clicking elsewhere uses it, Escape takes it back.
struct NumberField: View {
    var label: String, value: Double, unit: String, digits = 2, change: (Double) -> Void
    @State private var over = false
    @State private var editing = false

    var body: some View {
        HStack(spacing: 4) {
            LineInput(label: label, text: StrataFormat.number(value, digits), editing: $editing) { if let v = StrataFormat.parse($0) { change(v) } }
            if !unit.isEmpty { Text(unit).foregroundStyle(Color.muted).font(.system(size: 11)).allowsHitTesting(false).fixedSize() }
        }
        .font(.system(size: 12)).foregroundStyle(Color.fg).padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(editing ? Color.accent : over ? Color.muted.opacity(0.5) : Color.line))
        .overlay { if editing { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.accent.opacity(0.2), lineWidth: 3).padding(-2) } }
        .onHover { over = $0 }
    }
}

/// SwiftUI's own field puts the cursor somewhere in the text on the first click. This one selects all of it.
struct LineInput: NSViewRepresentable {
    var label: String, text: String, hint = "", alignment = NSTextAlignment.right
    @Binding var editing: Bool
    // First of the closures: the one a trailing closure goes to.
    var commit: (String) -> Void = { _ in }
    /// With every letter, not just at the end.
    var live: ((String) -> Void)?
    var takesFocus = false

    final class Field: NSTextField {
        var began: () -> Void = {}, takesFocus = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if takesFocus, window != nil { takesFocus = false; DispatchQueue.main.async { self.window?.makeFirstResponder(self) } }
        }
        /// The window has already started typing here when the click that did it arrives.
        private var fresh = false
        override func mouseDown(with e: NSEvent) { if !fresh { super.mouseDown(with: e) } }
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            currentEditor()?.selectAll(nil)
            fresh = true
            DispatchQueue.main.async { self.fresh = false }
            began()
            return true
        }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height) }
    }
    final class Delegate: NSObject, NSTextFieldDelegate {
        var parent: LineInput
        init(_ p: LineInput) { parent = p }
        func controlTextDidChange(_ n: Notification) { if let f = n.object as? Field { parent.live?(f.stringValue) } }
        func controlTextDidEndEditing(_ n: Notification) {
            guard let f = n.object as? Field else { return }
            parent.editing = false
            if parent.live != nil { return }
            let typed = f.stringValue
            f.stringValue = parent.text                    // SwiftUI brings the new one if it was accepted
            if typed != parent.text { parent.commit(typed) }
        }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            if s == #selector(NSResponder.cancelOperation(_:)) {
                let back = parent.live == nil ? parent.text : ""
                c.stringValue = back; textView.string = back; parent.live?(back); c.window?.makeFirstResponder(nil); return true
            }
            if s == #selector(NSResponder.insertNewline(_:)) { let typed = c.stringValue; c.window?.makeFirstResponder(nil); if parent.live != nil { parent.commit(typed) }; return true }
            return false
        }
    }
    func makeCoordinator() -> Delegate { Delegate(self) }
    func makeNSView(context: Context) -> Field {
        let f = Field(string: text)
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none; f.alignment = alignment; f.usesSingleLineMode = true; f.cell?.isScrollable = true
        f.font = alignment == .right ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12); f.textColor = NSColor(Color.fg)
        f.refusesFirstResponder = context.environment.isBehind
        f.placeholderString = hint; f.takesFocus = takesFocus
        f.delegate = context.coordinator
        f.setAccessibilityLabel(label)
        return f
    }
    func updateNSView(_ f: Field, context: Context) {
        context.coordinator.parent = self
        f.refusesFirstResponder = context.environment.isBehind
        f.began = { [binding = $editing] in binding.wrappedValue = true }
        if f.currentEditor() == nil && f.stringValue != text { f.stringValue = text }
    }
}

/// A line of text: a name, or words to search for.
struct TextBox: View {
    var label: String, text: String, hint = "", icon: Icon? = nil, height: CGFloat = 30, live: ((String) -> Void)? = nil, takesFocus = false, commit: (String) -> Void = { _ in }
    @State private var editing = false
    var body: some View {
        HStack(spacing: 6) {
            if let icon { IconView(icon, size: 13).foregroundStyle(Color.muted) }
            LineInput(label: label, text: text, hint: hint, alignment: .left, editing: $editing, commit: commit, live: live, takesFocus: takesFocus)
            if live != nil, icon == .search, !text.isEmpty { Button { live?("") } label: { IconView(.close, size: 12).foregroundStyle(Color.muted).contentShape(Rectangle()) }.buttonStyle(Reach()).buttonStyle(.plain).help("Clear") }
        }
        .padding(.horizontal, 9).frame(height: height)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(editing ? Color.surface : .surface2))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(editing ? Color.accent : Color.line))
    }
}

/// The list that's open under a dropdown. The window draws it on top of everything else.
@MainActor @Observable final class DropdownList {
    static let shared = DropdownList()
    struct Item: Identifiable { var id: Int, title: String, detail: String? = nil, icon: Icon? = nil, picked = false, danger = false, line = false, run: () -> Void }
    private(set) var items: [Item]?
    private(set) var frame = CGRect.zero
    /// The one the arrow keys are on.
    var current: Int?
    func show(_ new: [Item], under f: CGRect) { items = new; frame = f; current = nil }
    func key(_ e: NSEvent) {
        guard let items, !items.isEmpty else { return close() }
        let at = items.firstIndex { $0.id == current } ?? items.firstIndex(where: \.picked)
        switch e.specialKey {
        case .downArrow: current = items[current == nil ? at ?? 0 : min(items.count - 1, at! + 1)].id
        case .upArrow: current = items[current == nil ? at ?? items.count - 1 : max(0, at! - 1)].id
        default:
            switch e.charactersIgnoringModifiers {
            case "\u{1B}", "\t": close()
            case "\r", " ": if let i = items.first(where: { $0.id == current }) { close(); i.run() }
            default: break
            }
        }
    }
    func close() { items = nil }
}

struct DropdownLayer: View {
    let list = DropdownList.shared
    var body: some View {
        if let items = list.items {
            GeometryReader { g in
                let height = min(g.size.height - 24, items.reduce(8) { $0 + ($1.detail == nil ? 30 : 42) + ($1.line ? 9 : 0) }), width = max(list.frame.width, items.contains { $0.detail != nil } ? 256 : 180)
                let below = list.frame.maxY + 4 + height < g.size.height - 8
                let y = below ? list.frame.maxY + 4 : max(12, list.frame.minY - 4 - height)
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001).onTapGesture { list.close() }
                    Card(radius: 13) {
                        ScrollViewReader { r in
                            ScrollView { VStack(spacing: 0) { ForEach(items) { i in if i.line { Color.line.frame(height: 1).padding(.vertical, 4) }; Row(item: i).id(i.id) } }.padding(4) }.scrollIndicators(.automatic)
                                .onChange(of: list.current) { if let c = list.current { r.scrollTo(c) } }
                        }
                    }
                    .frame(width: width, height: height).offset(x: min(list.frame.minX, g.size.width - width - 8), y: y)
                }
            }
            .transition(.opacity)
        }
    }
    private struct Row: View {
        let item: DropdownList.Item
        @State private var over = false
        var body: some View {
            Button { DropdownList.shared.close(); item.run() } label: {
                HStack(spacing: 8) {
                    if let icon = item.icon { IconView(icon, size: 14).foregroundStyle(item.danger ? Color.danger : .muted) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 12, weight: item.picked ? .semibold : .regular)).foregroundStyle(item.danger ? Color.danger : item.picked ? .accentText : .fg).lineLimit(1)
                        if let d = item.detail { Text(d).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if item.picked { IconView(.check, size: 13).foregroundStyle(Color.accentText) }
                }
                .padding(.horizontal, 8).frame(height: item.detail == nil ? 30 : 42)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(over || DropdownList.shared.current == item.id ? Color.surface2 : .clear)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false).onHover { over = $0 }.accessibilityAddTraits(item.picked ? .isSelected : [])
        }
    }
}

/// Shows what's picked, and a list when you click it.
struct Dropdown<L: View>: View {
    var label: String, height: CGFloat = 28, items: () -> [DropdownList.Item]
    @ViewBuilder var content: L
    @State private var over = false
    @State private var frame = CGRect.zero
    var body: some View {
        Button { DropdownList.shared.show(items(), under: frame) } label: {
            HStack(spacing: 6) { content; Spacer(minLength: 2); IconView(.down, size: 12).foregroundStyle(Color.muted) }
                .font(.system(size: 12)).padding(.leading, 9).padding(.trailing, 7).frame(height: height)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(over ? Color.surface2 : .surface))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.line)).contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel(label)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

/// Presses and drags, straight from the mouse: no waiting to see whether it might be another gesture.
struct DragArea: NSViewRepresentable {
    enum Phase { case began, moved, ended }
    var change: (CGPoint, Phase) -> Void
    final class Area: NSView {
        var change: (CGPoint, Phase) -> Void = { _, _ in }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) { send(e, .began) }
        override func mouseDragged(with e: NSEvent) { send(e, .moved) }
        override func mouseUp(with e: NSEvent) { send(e, .ended) }
        private func send(_ e: NSEvent, _ p: Phase) { change(convert(e.locationInWindow, from: nil), p) }
    }
    func makeNSView(context: Context) -> Area { let a = Area(); a.change = change; a.setAccessibilityElement(false); return a }
    func updateNSView(_ a: Area, context: Context) { a.change = change }
}

/// Drag, click, or use it with the keyboard through the number next to it.
struct StrataSlider: View {
    var label: String, value: Double, range: ClosedRange<Double>, step: Double, change: (Double, _ done: Bool) -> Void
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 14, t = (value - range.lowerBound) / max(1e-9, range.upperBound - range.lowerBound), x = 7 + w * max(0, min(1, t))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.surface3).frame(height: 4)
                Capsule().fill(Color.accent).frame(width: x, height: 4)
                Circle().fill(.white).overlay(Circle().strokeBorder(Color.accent, lineWidth: 2)).shadow(color: .black.opacity(0.15), radius: 1, y: 1).frame(width: 14, height: 14).offset(x: x - 7)
            }
            .frame(maxHeight: .infinity).overlay { DragArea { change(at($0.x, w), $1 == .ended) } }
        }
        .frame(height: 20).accessibilityElement().accessibilityLabel(label).accessibilityValue(short(value))
        .accessibilityAdjustableAction { d in change(max(range.lowerBound, min(range.upperBound, value + (d == .increment ? step : -step))), true) }
    }
    private func at(_ x: Double, _ w: Double) -> Double {
        let v = range.lowerBound + max(0, min(1, (x - 7) / w)) * (range.upperBound - range.lowerBound)
        return max(range.lowerBound, min(range.upperBound, (v / step).rounded() * step))
    }
}

enum StrataFormat {
    static func number(_ v: Double, _ digits: Int) -> String { short(v, digits: digits) }
    /// Also reads 12,5
    static func parse(_ s: String) -> Double? {
        let v = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        return v?.isFinite == true ? v : nil
    }
}

struct StrataSwitch: View {
    var label: String, isOn: Bool, change: (Bool) -> Void
    var body: some View {
        Button { change(!isOn) } label: {
            Capsule().fill(isOn ? Color.accentFill : .track).frame(width: 34, height: 20)
                .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 1).padding(2) }
                .animation(.snappy, value: isOn).contentShape(Rectangle())
        }
        .buttonStyle(Reach(radius: 10)).buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(isOn ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

/// A small box to tick, with its words. Clicking the words works too.
struct StrataCheckbox: View {
    var title: String, isOn: Bool, change: (Bool) -> Void
    var body: some View {
        Button { change(!isOn) } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(isOn ? Color.accentFill : .surface)
                    .overlay { if isOn { IconView(.check, size: 12).foregroundStyle(.white) } else { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.track, lineWidth: 1.5) } }
                    .frame(width: 16, height: 16)
                Text(title).font(.system(size: 12))
            }
            .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(Reach()).buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(isOn ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

/// One of a few choices, side by side.
struct Segments<T: Hashable>: View {
    var all: [(T, String)], picked: T, wide = false, small = false, pick: (T) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(all, id: \.0) { value, title in
                Button { pick(value) } label: {
                    Text(title).font(.system(size: small ? 11 : 12, weight: .medium)).monospacedDigit().lineLimit(1).foregroundStyle(value == picked ? Color.accentText : .fg).padding(.horizontal, wide ? 2 : 10).frame(maxWidth: wide ? .infinity : nil).frame(height: 24)
                        .background { if value == picked { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.surface).shadow(color: .black.opacity(0.12), radius: 1.5, y: 1) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(Reach()).buttonStyle(.plain).accessibilityAddTraits(value == picked ? .isSelected : [])
            }
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.surface2))
    }
}
