import AppKit
import Render
import StrataCore
import SwiftUI

/// Every key and mouse move there is. The checks compare it with the menus, so a new menu shortcut can't be forgotten here.
enum Shortcuts {
    struct Line: Identifiable { var id: String { what }; let what: String, keys: [String] }
    struct Section: Identifiable { var id: String { title }; let title: String, icon: Icon, lines: [Line] }
    private static func l(_ what: String, _ keys: String...) -> Line { Line(what: what, keys: keys) }

    static func columns(heads: Int) -> [[Section]] {
        [[
            Section(title: "Print", icon: .slice, lines: [
                l("Open files", "⌘O"), l("New project", "⌘N"), l("Save the project", "⌘S"), l("Save it as another", "⇧⌘S"), l("Suggest setups", "⌘K"), l("Slice", "⌘R"), l("Slice all plates", "⇧⌘R"), l("Check and export", "⌘E"), l("Save to SD card", "⇧⌘E"),
            ]),
            Section(title: "Tools", icon: .move, lines: Tool.allCases.map { Line(what: $0.title, keys: [$0.key]) }),
            Section(title: "Print settings", icon: .sidebar, lines: [
                l("Show or hide", "⌘\\"), l("Search", "/"), l("Save the profile", "⌥⌘S"),
            ]),
            Section(title: "AI", icon: .ai, lines: [l("Chat with Claude", "⌘J"), l("Stop the AI", "⌘.")]),
        ], [
            Section(title: "Models", icon: .models, lines: [
                l("Move 1 mm", "←", "→", "↑", "↓"), l("Move 10 mm", "⇧ arrows"), l("Pick several", "⇧ click"), l("Pick all", "⌘A"), l("Let go", "Esc"),
                l("Copy", "⌥ drag"), l("Duplicate", "⌘D"), l("Delete", "⌫"), l("Arrange", "A"), l("Mirror", "M"), l("Merge", "⌘G"), l("Split into parts", "⇧⌘G"),
                l("Rename, in the list", "Double-click"),
            ] + (heads > 1 ? [l("Print with a head", "1", "–", "\(min(9, heads))")] : [])),
            Section(title: "Plates", icon: .layers, lines: [l("Add one", "⇧⌘N"), l("Next", "⌘]"), l("Previous", "⌘[")]),
            Section(title: "Undo", icon: .undo, lines: [l("Undo", "⌘Z"), l("Redo", "⇧⌘Z")]),
        ], [
            Section(title: "View", icon: .eye, lines: [
                l("Turn", "Drag"), l("Slide", "Right-drag"), l("Slide, left button", "Space drag"), l("Zoom", "Scroll", "Pinch"), l("Zoom to a model", "Double-click"),
                l("Home", "⌘0"), l("Front, left, right", "⌘1", "⌘2", "⌘3"), l("Back, top, bottom", "⌘4", "⌘5", "⌘6"), l("Zoom to picked", "⌘8"), l("Zoom to fit", "⌘9"), l("Full screen", "⌃⌘F"),
            ]),
            Section(title: "Preview", icon: .layers, lines: [
                l("Prepare or Preview", "Tab"), l("One layer", "↑", "↓"), l("Ten layers", "⇧↑", "⇧↓"), l("Along the layer", "←", "→"), l("Play or pause", "P"), l("Back to Prepare", "Esc"),
            ]),
            Section(title: "Help", icon: .info, lines: [l("This list", "?", "⌘/"), l("Tutorials", "H"), l("Settings", "⌘,")]),
        ]]
    }

    /// Menu shortcuts that aren't in the list, apart from the ones every Mac app has. ⌘⌫ is Delete's second key.
    @MainActor static var missing: [String] {
        let known = Set(columns(heads: 9).joined().flatMap(\.lines).flatMap(\.keys)), usual: Set = ["⌘⌫"]
        func all(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        return (NSApp.mainMenu.map(all) ?? []).compactMap { i in
            guard !i.keyEquivalent.isEmpty, i.target === i else { return nil }        // ours: macOS adds some of its own
            var m = i.keyEquivalentModifierMask, k = i.keyEquivalent
            if k != k.lowercased() { m.insert(.shift) }
            k = k == "\u{8}" ? "⌫" : k.uppercased()
            let s = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "") + k
            return known.contains(s) || usual.contains(s) ? nil : "\(i.title) \(s)"
        }
    }
}

struct ShortcutsDialog: View {
    let model: AppModel
    @State private var tall: CGFloat = 600
    var body: some View {
        GeometryReader { g in
        DialogFrame(icon: .info, title: "Keyboard shortcuts", width: 800, close: { model.closeDialog() }, confirm: { model.dialog = nil }) {
            // scrolls when the window is too small for all of it
            ScrollView { list.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 } }
                .scrollBounceBehavior(.basedOnSize).frame(height: min(tall, g.size.height - 160))
        } footer: {
            StrataButton("Tutorials", icon: .play, kind: .ghost, height: 32) { model.dialog = .learn }
            Spacer()
            StrataButton("Done", kind: .primary, height: 32) { model.dialog = nil }
        }
        }
    }
    private var list: some View {
        HStack(alignment: .top, spacing: 28) {
            ForEach(Array(Shortcuts.columns(heads: model.workspace.heads.count).enumerated()), id: \.offset) { _, column in
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(column) { s in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 7) { IconView(s.icon, size: 14).foregroundStyle(Color.accent); Text(s.title).font(.system(size: 12, weight: .semibold)) }.padding(.bottom, 2)
                            ForEach(s.lines) { l in
                                HStack(spacing: 4) {
                                    Text(l.what).foregroundStyle(Color.muted).lineLimit(1)
                                    Spacer(minLength: 6)
                                    ForEach(l.keys, id: \.self) { k in if k == "–" { Text(k).foregroundStyle(Color.muted) } else { KeyCap(text: k) } }
                                }
                                .font(.system(size: 12)).accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(16)
    }
}
