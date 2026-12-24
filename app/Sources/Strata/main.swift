import AppKit
import Render
import StrataCore
import SwiftUI

// The app draws its own icon (tools/build-app.sh).
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--make-icon" { try MainActor.assumeIsolated { try AppIcon.write(to: URL(filePath: CommandLine.arguments[2])) }; exit(0) }

// And the picture behind the icons in the disk image (tools/dmg.sh).
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--make-installer" { try MainActor.assumeIsolated { try InstallerPicture.write(to: URL(filePath: CommandLine.arguments[2]), signed: CommandLine.arguments.contains("--signed")) }; exit(0) }

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) var model: AppModel!
    private(set) var window: MainWindow!
    private var early: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        do { model = try AppModel() } catch {
            let a = NSAlert(); a.messageText = "Strata can't start"; a.informativeText = error.localizedDescription; a.runModal(); NSApp.terminate(nil); return
        }
        NSApp.mainMenu = makeMenu()
        window = MainWindow(model)
        window.delegate = self
        do {
            try FileManager.default.createDirectory(at: Home.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try model.ai.start(Home.socket.path)
        } catch { model.fail(error.localizedDescription) }
        if Home.isTest { window.orderFrontRegardless() } else { window.makeKeyAndOrderFront(nil) }
        model.open(early); early = []
        // the checks start it themselves, with a server of their own
        if !Home.isTest { model.updater.start() }
        #if CHECKS
        Checks.start(self)
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    /// Asks first when a dialog has something that isn't saved.
    func windowShouldClose(_ w: NSWindow) -> Bool { mayLeave() }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { mayLeave() ? .terminateNow : .terminateCancel }
    private func mayLeave() -> Bool {
        guard let model, model.hasEdits else { return true }
        model.closeDialog(); return false
    }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        model?.ai.shutDown(); model?.slicing.cancelAll(); model?.tools.kept.flush()
        let reset = model?.resetting
        reset?.run()                                          // last, so nothing writes its files again
        if model?.updater.quitting(reopen: reset != nil) != true, reset != nil { Reset.reopen() }
    }
    func application(_ a: NSApplication, open urls: [URL]) { if model == nil { early += urls } else { model.open(urls.filter(FileKinds.accepts)) } }
    func windowDidResize(_ n: Notification) { window.placeLights() }
    func windowWillEnterFullScreen(_ n: Notification) { model.isFullScreen = true }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { model.isFullScreen = false }
    func windowWillExitFullScreen(_ n: Notification) { model.isFullScreen = false }
    func windowDidFailToExitFullScreen(_ w: NSWindow) { model.isFullScreen = true }
    func windowDidExitFullScreen(_ n: Notification) { window.placeLights() }
    func windowDidResignKey(_ n: Notification) { window.scene?.letGoOfKeys() }
    func windowDidBecomeKey(_ n: Notification) { window.placeLights() }

    // MARK: the menu bar

    /// Only there while ⌥ is held. What's in it is in Developer.swift.
    private(set) lazy var developer = DeveloperItems()
    private lazy var recentMenu = RecentMenu { [unowned self] in model }
    /// Fills itself with the recent files each time it opens.
    final class RecentMenu: NSObject, NSMenuDelegate {
        let model: () -> AppModel
        init(_ model: @escaping () -> AppModel) { self.model = model }
        func menuNeedsUpdate(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                menu.removeAllItems()
                let list = model().tools.kept.recents
                for r in list {
                    let i = Item(title: r.name, action: #selector(Item.go), keyEquivalent: "")
                    i.target = i; i.toolTip = r.path; i.can = { [unowned self] in !model().isCovered }; i.run = { [unowned self] in model().open(r) }
                    menu.addItem(i)
                }
                if list.isEmpty { menu.addItem(NSMenuItem(title: "No Recent Files", action: nil, keyEquivalent: "")) }
            }
        }
    }

    /// Calls a closure, so every item says what it does right where it's made.
    private final class Item: NSMenuItem, NSMenuItemValidation {
        var run: () -> Void = {}, can: () -> Bool = { true }, name: (() -> String)?, on: (() -> Bool)?
        @objc func go() { run() }
        func validateMenuItem(_ i: NSMenuItem) -> Bool { if let name { title = name() }; if let on { state = on() ? .on : .off }; return can() }
    }
    /// Nothing behind a dialog changes, so only an item that says `anytime` works while one is open.
    private func item(_ title: String, _ key: String = "", _ keys: NSEvent.ModifierFlags = .command, anytime: Bool = false, can: @escaping () -> Bool = { true }, name: (() -> String)? = nil, on: (() -> Bool)? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let i = Item(title: title, action: #selector(Item.go), keyEquivalent: key)
        i.target = i; i.keyEquivalentModifierMask = keys; i.run = run; i.can = { [unowned self] in (anytime || !model.isCovered) && can() }; i.name = name; i.on = on
        return i
    }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title), top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            items.forEach(m.addItem)
            top.submenu = m
            bar.addItem(top)
        }
        func plain(_ title: String, _ a: Selector, _ key: String = "", _ keys: NSEvent.ModifierFlags = .command) -> NSMenuItem { let i = NSMenuItem(title: title, action: a, keyEquivalent: key); i.keyEquivalentModifierMask = keys; return i }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem { let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = NSMenu(title: title); items.forEach(i.submenu!.addItem); return i }
        let line = { NSMenuItem.separator() }, w = { [unowned self] in model.workspace }, some = { [unowned self] in !model.workspace.scene.models.isEmpty }, picked = { [unowned self] in model.mode == .prepare && !model.workspace.scene.selection.isEmpty }
        func typing() -> NSTextView? { MainWindow.typing }

        let developerItems = [line(), submenu("Developer", [
            item("Show the Welcome") { [unowned self] in model.startOnboarding() },
            item("Show the AI Frame", on: { [unowned self] in model.showsFrameAnyway }) { [unowned self] in model.showsFrameAnyway.toggle() }, line(),
            item("Copy Debug Info") { [unowned self] in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(BugReport.facts(model), forType: .string); model.tell("Copied.") },
            item("Open the Data Folder") { NSWorkspace.shared.open(Home.folder) },
            item("Show the Update Log", can: { FileManager.default.fileExists(atPath: Updater.log.path) }) { NSWorkspace.shared.activateFileViewerSelecting([Updater.log]) }, line(),
            item("Clear the Cache…") { [unowned self] in model.askToClearCache() },
            item("Reset Preferences and Restart…") { [unowned self] in model.askToReset(.preferences) },
            item("Erase Everything and Restart…") { [unowned self] in model.askToReset(.everything) },
        ])]
        let services = submenu("Services", [])
        NSApp.servicesMenu = services.submenu
        menu("Strata Slicer", [
            item("About Strata Slicer") { [unowned self] in model.dialog = .about },
            item("Check for Updates…", can: { [unowned self] in !model.updater.isBusy }) { [unowned self] in model.updater.check(byHand: true) },
            line(), item("Settings…", ",") { [unowned self] in model.dialog = .settings }, line(),
            item("Connect an AI…") { [unowned self] in model.showsConnect = true }] + developerItems + [line(), services, line(),
            plain("Hide Strata Slicer", #selector(NSApplication.hide(_:)), "h"), plain("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), plain("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(),
            plain("Quit Strata Slicer", #selector(NSApplication.terminate(_:)), "q"),
        ])
        developer.watch(developerItems, in: bar.items[0].submenu!)
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Open Recent"); recent.submenu!.delegate = recentMenu
        let any = { [unowned self] in !model.workspace.isEmpty }
        menu("File", [item("New Project", "n", can: { [unowned self] in any() || model.workspace.plates.count > 1 }) { [unowned self] in model.newProject() },
                      item("Open…", "o") { [unowned self] in model.chooseFiles() }, recent, line(),
                      item("Save Project", "s", can: any, name: { [unowned self] in model.projectTitle.map { "Save “\($0)”" } ?? "Save Project…" }) { [unowned self] in model.saveProject() },
                      item("Save Project As…", "S", [.command, .shift], can: any) { [unowned self] in model.saveProjectAs() }, line(),
                      item("Slice", "r", can: some) { [unowned self] in model.slice() },
                      item("Slice All Plates", "R", [.command, .shift], can: { [unowned self] in model.canSliceAll }) { [unowned self] in model.sliceAll() },
                      item("Stop Slicing", anytime: true, can: { [unowned self] in model.slicing.isBusy }) { [unowned self] in if model.slicing.isRunning { model.slicing.cancel() } else { model.slicing.cancelAll() } },
                      item("Save G-code…", can: { [unowned self] in model.sliceIsCurrent && !model.slicing.isRunning }) { [unowned self] in model.chooseExport() },
                      item("Save All G-code…", can: { [unowned self] in model.slicing.all.ready.count > 1 && !model.slicing.isBusy }) { [unowned self] in model.chooseExportAll() },
                      item("Check and Export…", "e", can: { [unowned self] in model.sliceIsCurrent && !model.slicing.isRunning }) { [unowned self] in model.showExport() },
                      item("Export for Another Slicer…", can: any) { [unowned self] in model.chooseProjectExport() },
                      item("Save to SD Card", "E", [.command, .shift], can: { [unowned self] in model.sliceIsCurrent && !model.slicing.isRunning && !model.savingToCard && !model.cards.isEmpty }, name: { [unowned self] in model.cards.first.map { "Save to \($0.name)" } ?? "Save to SD Card" }) { [unowned self] in if let c = model.cards.first { model.save(to: c) } },
                      submenu("Profile", [item("Import…") { [unowned self] in model.chooseProfileImport() }, item("Export…") { [unowned self] in model.chooseProfileExport() }]),
                      item("Connect a Printer…") { [unowned self] in model.editServer(nil) }, line(), plain("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        menu("Edit", [
            // while a number is being typed, undo is about the typing
            item("Undo", "z", anytime: true, can: { [unowned self] in typing()?.undoManager?.canUndo ?? (!model.isCovered && w().undoTitle != nil) }, name: { w().undoTitle.map { "Undo \($0)" } ?? "Undo" }) { [unowned self] in if let t = typing() { t.undoManager?.undo() } else { model.undo() } },
            item("Redo", "Z", [.command, .shift], anytime: true, can: { [unowned self] in typing()?.undoManager?.canRedo ?? (!model.isCovered && w().redoTitle != nil) }, name: { w().redoTitle.map { "Redo \($0)" } ?? "Redo" }) { [unowned self] in if let t = typing() { t.undoManager?.redo() } else { model.redo() } },
            line(), plain("Cut", #selector(NSText.cut(_:)), "x"), plain("Copy", #selector(NSText.copy(_:)), "c"), plain("Paste", #selector(NSText.paste(_:)), "v"), plain("Select All", #selector(NSResponder.selectAll(_:)), "a"),
        ])
        var actions: [NSMenuItem] = Tool.allCases.map { t in item(t.title, can: some) { [unowned self] in model.toggle(t) } } + [line()]
        for k in Action.Kind.allCases {
            guard case .menu(let key, let variants) = k.place else { continue }
            if k == .remove { actions.append(line()) }
            for v in variants { actions.append(item(v.title, key, can: k == .arrange ? some : picked) { [unowned self] in if typing() == nil || key.isEmpty { model.performOnSelection(v.action) } }) }
        }
        actions += [line(),
            submenu("Add Shape", BasicShape.allCases.map { s in item(s.title) { [unowned self] in model.add(s) } }),
            item("Merge", "g", can: { [unowned self] in model.mode == .prepare && model.workspace.scene.selection.count > 1 }) { [unowned self] in model.mergeSelection() },
            item("Split into Parts", "G", [.command, .shift], can: picked) { [unowned self] in model.splitSelection() },
            item("Replace with File…", can: { [unowned self] in model.mode == .prepare && model.workspace.selected.count == 1 }) { [unowned self] in model.chooseReplacement() },
            item("Simplify", can: { [unowned self] in picked() && model.simplifying == 0 }) { [unowned self] in model.simplifySelection() },
        ]
        menu("Model", actions)
        let several = { [unowned self] in model.workspace.plates.count > 1 }, bed = { [unowned self] in model.mode != .monitor }
        menu("Plate", [
            item("Add Plate", "N", [.command, .shift], can: bed) { [unowned self] in model.addPlate() },
            item("Duplicate Plate", can: { bed() && some() }) { [unowned self] in model.attempt { try w().duplicatePlate(w().plate.id) } },
            item("Rename Plate…", can: { bed() && several() }) { [unowned self] in model.renamingPlate = w().plate.id },
            item("Delete Plate", can: { bed() && several() }) { [unowned self] in model.attempt { try w().removePlate(w().plate.id) } }, line(),
            item("Next Plate", "]", can: { bed() && several() }) { [unowned self] in model.openPlate(by: 1) },
            item("Previous Plate", "[", can: { bed() && several() }) { [unowned self] in model.openPlate(by: -1) },
            item("Move Plate Left", can: { bed() && w().number(of: w().plate.id) > 1 }) { [unowned self] in model.movePlate(by: -1) },
            item("Move Plate Right", can: { bed() && w().number(of: w().plate.id) < w().plates.count }) { [unowned self] in model.movePlate(by: 1) }, line(),
            item("Move Selection to New Plate", can: picked) { [unowned self] in model.moveSelection(to: nil) },
            item("Spread over New Plates", can: { bed() && !w().leftOver.isEmpty }) { [unowned self] in model.spread() },
        ])
        menu("Print", [
            item("Suggest Setups", "k", can: some) { [unowned self] in model.suggest() },
            item("Chat with Claude", "j") { [unowned self] in model.showsChat.toggle() }, line(),
            item("Save Profile", "s", [.command, .option], can: { [unowned self] in model.now.isChanged }) { [unowned self] in model.saveProfile() },
            item("Save Profile As…") { [unowned self] in model.dialog = .saveProfile },
            item("Reset to the Profile", can: { [unowned self] in model.now.isChanged }) { [unowned self] in model.resetSettings() }, line(),
            item("Calibrate a Filament…") { [unowned self] in model.dialog = .calibrate },
            item("Printer…") { [unowned self] in model.dialog = .printer },
        ])
        menu("View", [Camera.Preset.home, .front, .left, .right, .back, .top, .bottom].enumerated().map { n, p in item("\(p.rawValue.capitalized)", "\(n)") { [unowned self] in model.show(p) } } + [
            line(), item("Zoom to Fit", "9") { [unowned self] in model.fit() }, item("Zoom to Selection", "8", can: picked) { [unowned self] in model.fit(w().scene.selection.sorted()) },
            line(), item("Show Preview", can: { [unowned self] in model.drawing != nil }, name: { [unowned self] in model.mode == .prepare ? "Show Preview" : "Show Prepare" }) { [unowned self] in model.mode = model.mode == .prepare ? .preview : .prepare },
            item("Monitor", on: { [unowned self] in model.mode == .monitor }) { [unowned self] in model.mode = model.mode == .monitor ? .prepare : .monitor },
            item("Hide Print Settings", "\\", name: { [unowned self] in model.preferences.showsSettings ? "Hide Print Settings" : "Show Print Settings" }) { [unowned self] in model.preferences.showsSettings.toggle() },
            line(), plain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        menu("AI", [
            item("Connect an AI…") { [unowned self] in model.showsConnect = true },
            item("Stop the AI", ".", anytime: true, can: { [unowned self] in model.ai.isOn && !model.ai.stopped }) { [unowned self] in model.ai.stop() },
            item("Let It Continue", anytime: true, can: { [unowned self] in model.ai.stopped }) { [unowned self] in model.ai.allowAgain() },
        ])
        menu("Window", [plain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), plain("Zoom", #selector(NSWindow.performZoom(_:))), line(), plain("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))])
        NSApp.windowsMenu = bar.items.last?.submenu
        menu("Help", [
            item("Strata Slicer Help", anytime: true) { NSWorkspace.shared.open(URL(string: "https://github.com/\(UpdateFeed.source)#readme")!) },
            item("Learn Strata") { [unowned self] in model.learn.go(0); model.dialog = .learn },
            item("Keyboard Shortcuts", "/", anytime: true, can: { [unowned self] in !model.isCovered || model.dialog == .shortcuts && model.question == nil }) { [unowned self] in model.dialog = model.dialog == .shortcuts ? nil : .shortcuts },
            item("Welcome to Strata") { [unowned self] in model.startOnboarding() },
            item("Show Tips Again") { [unowned self] in model.showTipsAgain() },
            item("Report a Bug…") { [unowned self] in model.dialog = .bug }, line(),
            item("Licenses and Source Code") { [unowned self] in model.dialog = .licenses },
        ])
        NSApp.helpMenu = bar.items.last?.submenu
        return bar
    }
}

final class MainWindow: NSWindow {
    private let model: AppModel
    private(set) var host: NSView!

    init(_ model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "Strata Slicer"
        titlebarAppearsTransparent = true; titleVisibility = .hidden; isMovableByWindowBackground = false; isReleasedWhenClosed = false
        minSize = NSSize(width: 1040, height: 640)
        let h = NSHostingView(rootView: MainView(model: model))
        h.sizingOptions = []
        contentView = h; host = h
        center()
        if !Home.isTest { setFrameAutosaveName("Main") }
        // macOS puts the traffic lights back now and then, like after a change from light to dark
        if let close = standardWindowButton(.closeButton) {
            for v in [close, close.superview, close.superview?.superview].compactMap({ $0 }) {
                v.postsFrameChangedNotifications = true
                lights.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.placeLights() } })
            }
        }
        placeLights()
    }
    private var lights: [Any] = []
    private var placing = false
    override var canBecomeKey: Bool { true }

    /// The keys held at the last click. Not what the keyboard says by the time a button acts.
    static private(set) var clickKeys: NSEvent.ModifierFlags = []
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown || e.type == .keyDown { Self.clickKeys = e.modifierFlags }
        if e.type == .keyDown, DropdownList.shared.items != nil, !e.modifierFlags.contains(.command) { DropdownList.shared.key(e); return }
        super.sendEvent(e)
    }

    /// The number field that's being typed in.
    static var typing: NSTextView? { NSApp.windows.lazy.compactMap { ($0 as? MainWindow)?.firstResponder as? NSTextView }.first }

    /// Ends typing, wherever it is, and uses what was typed.
    static func stopTyping() { for w in NSApp.windows where w is MainWindow { w.makeFirstResponder(nil) } }
    /// Keyboard navigation is on in System Settings.
    static var tabsThrough: Bool {
        #if CHECKS
        if pretendTabs { return true }
        #endif
        return NSApp.isFullKeyboardAccessEnabled
    }
    #if CHECKS
    static let pretendTabs = CommandLine.arguments.contains("--tabs")
    #endif

    var scene: SceneView? {
        func find(_ v: NSView) -> SceneView? { (v as? SceneView) ?? v.subviews.lazy.compactMap(find).first }
        return contentView.flatMap(find)
    }
    /// Shortcuts work wherever the last click was.
    override func keyDown(with e: NSEvent) { if scene?.handleKeyDown(e) != true { super.keyDown(with: e) } }
    override func keyUp(with e: NSEvent) { if scene?.handleKeyUp(e) != true { super.keyUp(with: e) } }

    /// Our bar is taller than the system's, so the lights move down to its middle.
    func placeLights() {
        guard !placing, !styleMask.contains(.fullScreen), let close = standardWindowButton(.closeButton), let bar = close.superview, let box = bar.superview else { return }
        placing = true
        defer { placing = false }
        let height = TopBar.height
        box.frame = NSRect(x: 0, y: frame.height - height, width: frame.width, height: height)
        for (i, b) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap({ standardWindowButton($0) }).enumerated() {
            b.setFrameOrigin(NSPoint(x: 14 + Double(i) * 21, y: (height - b.frame.height) / 2))
        }
    }
}

@MainActor enum AppIcon {
    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let side = Double(size * scale)
            // macOS icons leave a margin around the tile
            let r = ImageRenderer(content: Logo().frame(width: side * 824 / 1024, height: side * 824 / 1024).frame(width: side, height: side))
            guard let i = r.cgImage, let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { throw Refusal("The icon couldn't be drawn.") }
            try d.write(to: folder.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}
