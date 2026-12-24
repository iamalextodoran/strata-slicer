#if CHECKS
import AppKit
import Render
import StrataCore
import SwiftUI

/// Answers the first question with a look at the workspace, and everything else with words.
final class PretendAnthropic: ChatTransport, @unchecked Sendable {
    private var asked = 0
    func send(_ body: Data, key: String, headers: [String: String]) async throws -> (status: Int, body: Data, retryAfter: Double?) {
        asked += 1
        try await Task.sleep(for: .milliseconds(100))
        let reply: JSON = asked == 1
            ? ["content": [["type": "text", "text": "Let me look."], ["type": "tool_use", "id": "t1", "name": "get_workspace", "input": [:]]], "stop_reason": "tool_use"]
            : ["content": [["type": "text", "text": "There's **one model** on the bed."]], "stop_reason": "end_turn"]
        return (200, try JSONEncoder().encode(reply), nil)
    }
}

/// Only in the test build (tools/build-app.sh --checks): reads commands from stdin, uses real mouse and key events, and takes pictures of the window.
@MainActor enum Checks {
    static func start(_ app: AppDelegate) {
        let (lines, feed) = AsyncStream.makeStream(of: String.self)
        Thread.detachNewThread { while let l = readLine() { feed.yield(l) }; feed.finish() }
        Task { for await l in lines { let r = await run(l.split(separator: " ").map(String.init), app); print(r); fflush(stdout) } }
        print("ready \(Int(ProcessInfo.processInfo.systemUptime * 1000) - startMilliseconds) ms"); fflush(stdout)
    }
    /// From the moment macOS started the program.
    static var startMilliseconds: Int {
        var i = kinfo_proc(), n = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &i, &n, nil, 0)
        let t = i.kp_proc.p_starttime, started = Double(t.tv_sec) + Double(t.tv_usec) / 1e6
        return Int((ProcessInfo.processInfo.systemUptime - (Date().timeIntervalSince1970 - started)) * 1000)
    }

    /// Positions are in points from the top left of the window.
    static func run(_ a: [String], _ app: AppDelegate) async -> String {
        let m = app.model!, w = app.window!, h = w.contentView!.bounds.height
        func n(_ i: Int) -> Double { Double(a[i])! }
        func mouse(_ t: NSEvent.EventType, _ x: Double, _ y: Double, clicks: Int = 1, _ keys: NSEvent.ModifierFlags = []) {
            w.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: h - y), modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!)
        }
        func rest(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        switch a.first {
        case "open": m.open(a.dropFirst().map { URL(filePath: $0) }); repeat { await rest(20) } while m.opening > 0; await rest(400)
        case "click": mouse(.leftMouseDown, n(1), n(2), clicks: a.count > 3 ? Int(a[3])! : 1); await rest(30); mouse(.leftMouseUp, n(1), n(2)); await rest(400)
        case "shiftclick", "cmdclick":
            let k: NSEvent.ModifierFlags = a[0] == "cmdclick" ? .command : .shift
            mouse(.leftMouseDown, n(1), n(2), k); await rest(30); mouse(.leftMouseUp, n(1), n(2), k); await rest(400)
        case "twice":                                               // a double-click
            for k in 1...2 { mouse(.leftMouseDown, n(1), n(2), clicks: k); await rest(30); mouse(.leftMouseUp, n(1), n(2), clicks: k); await rest(60) }
            await rest(300)
        case "drag", "right", "optdrag":                            // optdrag: holding ⌥
            let r = a[0] == "right", steps = 20, k: NSEvent.ModifierFlags = a[0] == "optdrag" ? .option : []
            mouse(r ? .rightMouseDown : .leftMouseDown, n(1), n(2), k)
            for i in 1...steps { let t = Double(i) / Double(steps); mouse(r ? .rightMouseDragged : .leftMouseDragged, n(1) + (n(3) - n(1)) * t, n(2) + (n(4) - n(2)) * t, k); await rest(8) }
            if a.count > 5 { await rest(100); let s = await shot(a[5], w); if s != "ok" { return s } }
            mouse(r ? .rightMouseUp : .leftMouseUp, n(3), n(4), k); await rest(300)
        case "over": w.scene?.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: n(1), y: h - n(2)), modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!); await rest(200)
        case "key", "menu":                                         // key t, key esc, menu z, menu shift+z
            let names = ["esc": "\u{1B}", "return": "\r", "delete": "\u{7F}", "left": "\u{F702}", "right": "\u{F703}", "up": "\u{F700}", "down": "\u{F701}", "tab": "\t"], parts = a[1].split(separator: "+").map(String.init), c = names[parts.last!] ?? (parts.contains("shift") ? parts.last!.uppercased() : parts.last!)
            var keys: NSEvent.ModifierFlags = a[0] == "menu" ? .command : []
            if parts.contains("shift") { keys.insert(.shift) }; if parts.contains("alt") { keys.insert(.option) }
            let codes = ["esc": 53, "return": 36, "delete": 51, "left": 123, "right": 124, "up": 126, "down": 125, "tab": 48, "r": 15, "e": 14, "s": 1, "\\": 42, "/": 44, "z": 6, "d": 2, "0": 29, "1": 18, "5": 23, "a": 0, "k": 40]
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: UInt16(codes[parts.last!] ?? 0))!
                if a[0] == "menu" { if t == .keyDown, !NSApp.mainMenu!.performKeyEquivalent(with: e) { return "no menu item" } } else { w.sendEvent(e) }
            }
            await rest(300)
        case "type": (w.firstResponder as? NSTextView)?.insertText(a.dropFirst().joined(separator: " "), replacementRange: NSRange(location: NSNotFound, length: 0)); await rest(100)
        case "unnamed":                                              // the controls VoiceOver would have no name for, and how many it finds
            NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface")); await rest(300)     // SwiftUI only names things when something listens
            var all = 0, without: [String] = [], seen: Set<ObjectIdentifier> = []
            func ask(_ x: NSObject, _ what: String) -> Any? { let s = NSSelectorFromString(what); return x.responds(to: s) ? x.perform(s)?.takeUnretainedValue() : nil }
            func walk(_ x: NSObject, _ deep: Int) {
                guard deep < 80, seen.insert(ObjectIdentifier(x)).inserted else { return }
                if let r = ask(x, "accessibilityRole") as? String, ["AXButton", "AXCheckBox", "AXSlider", "AXTextField", "AXPopUpButton", "AXRadioButton", "AXMenuButton"].contains(r), !(x is NSButton), !(x is NSCell) {
                    all += 1
                    if ["accessibilityLabel", "accessibilityTitle"].allSatisfy({ (ask(x, $0) as? String ?? "").isEmpty }) { let f = (x as? NSAccessibilityProtocol)?.accessibilityFrame() ?? .zero; without.append("\(r) at \(Int(f.midX - w.frame.minX)) \(Int(w.frame.maxY - f.midY))") }
                }
                if ask(x, "accessibilityRole") as? String == "AXScrollBar" { return }      // macOS's own
                for c in ask(x, "accessibilityChildren") as? [NSObject] ?? [] { walk(c, deep + 1) }
            }
            if let v = w.contentView { walk(v, 0) }
            return "\(all) found, without a name: \(without.isEmpty ? "none" : without.joined(separator: ", "))"
        case "titles": NSApp.mainMenu!.items.forEach { $0.submenu?.update() }; return NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }.joined(separator: ", ")
        case "next", "back":                                         // what Tab and ⇧Tab do, which macOS only does itself in the app in front
            if let t = w.firstResponder as? NSTextView, t.isFieldEditor { if a[0] == "next" { t.insertTab(nil) } else { t.insertBacktab(nil) } }
            else if a[0] == "next" { w.selectNextKeyView(nil) } else { w.selectPreviousKeyView(nil) }
            await rest(60); return Focused.now.map { "\(Int($0.frame.midX)) \(Int($0.frame.midY))" } ?? ((w.firstResponder as? NSTextView)?.delegate as? NSTextField)?.accessibilityLabel() ?? String(describing: type(of: w.firstResponder!))
        case "focus": return String(describing: type(of: w.firstResponder!))
        case "theme": m.preferences.theme = Preferences.Theme(rawValue: a[1])!; await rest(300)
        case "size": w.setContentSize(NSSize(width: n(1), height: n(2))); await rest(300)
        case "resizes":                                              // resizes n: drags the window's edge n steps, as a live resize does, and times each step
            let steps = a.count > 1 ? Int(a[1])! : 60, start = w.contentRect(forFrameRect: w.frame).size
            var times: [Double] = [], parts: [Double] = []
            SceneView.pretendLive = !a.contains("nodraw"); w.scene?.viewWillStartLiveResize()
            for i in 0..<steps {
                let t0 = CACurrentMediaTime(), dx = 220 * sin(Double(i) / Double(steps) * 2 * .pi)
                w.setContentSize(NSSize(width: start.width + dx, height: start.height - dx / 3))
                let t1 = CACurrentMediaTime()
                w.layoutIfNeeded(); w.displayIfNeeded(); CATransaction.flush()
                times.append((CACurrentMediaTime() - t0) * 1000); parts.append((t1 - t0) * 1000)
                await rest(1)
            }
            SceneView.pretendLive = false; w.scene?.viewDidEndLiveResize()
            w.setContentSize(start); await rest(300)
            let sorted = times.sorted()
            let p = parts.sorted()
            return String(format: "resize steps: middle %.1f ms, slowest tenth %.1f ms, worst %.1f ms (setting the size: middle %.1f, worst %.1f)", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last!, p[p.count / 2], p.last!)
        case "tips": m.tipsOn = a[1] == "on"; if a[1] == "on" { m.preferences.seenTips = [] }
        case "tip": return m.tip?.rawValue ?? "none"
        case "guide":                                                // guide supports /path.png: the "Which one?" guide as a picture
            let g = ["infill": Guide.infill, "supports": .supports, "adhesion": .adhesion][a[1]]!
            let r = ImageRenderer(content: GuideView(guide: g).background(Color.surface).environment(\.colorScheme, w.effectiveAppearance.name == .darkAqua ? .dark : .light))
            r.scale = 2
            guard let i = r.nsImage, let t = i.tiffRepresentation, let b = NSBitmapImageRep(data: t), let png = b.representation(using: .png, properties: [:]) else { return "no picture" }
            try? png.write(to: URL(filePath: a[2])); return "ok"
        case "wait": await rest(Int(a[1])!)
        case "connect": m.showsConnect = a[1] == "on"; await rest(300)
        case "ai": m.ai.stop(); return "stopped"
        case "sliced":                                               // waits until the slice is done and its preview is ready
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 11, m.slicing.isRunning || (m.slicing.failure == nil && m.drawing?.path !== m.slicing.last?.result.path) { await rest(2) }
            if let f = m.slicing.failure { return "failed: \(f)" }
            guard let s = m.slicing.last, let d = m.drawing, d.path === s.result.path else { return "nothing" }
            let before = w.scene?.framesDrawn ?? 0
            while (w.scene?.framesDrawn ?? 0) == before, CACurrentMediaTime() - start < 11 { await rest(1) }
            return "\(s.layers.count) layers, \(s.result.path.count) points, slicing took \(Int(s.took * 1000)) ms, preview \(Int(Date().timeIntervalSince(m.slicedAt ?? Date()) * 1000)) ms later"
        case "scrub":                                                // moves the top layer up and down
            guard let d = m.drawing, let s = w.scene else { return "no preview" }
            let before = s.framesDrawn, start = CACurrentMediaTime(); var worst = 0.0, last = start
            while CACurrentMediaTime() - start < 3 { m.layers = 0...Int((sin((CACurrentMediaTime() - start) * 2) * 0.5 + 0.5) * Double(d.layers.count - 1)); await rest(2); let t = CACurrentMediaTime(); worst = max(worst, t - last); last = t }
            return "\(Int(Double(s.framesDrawn - before) / (CACurrentMediaTime() - start))) frames per second, longest wait on the main thread \(Int(worst * 1000)) ms"
        case "export": guard let s = m.slicing.last else { return "nothing sliced" }; m.export(s, to: URL(filePath: a.dropFirst().joined(separator: " "))); await rest(400); return m.message?.text ?? "no message"
        case "list": return DropdownList.shared.items.map { $0.map(\.title).joined(separator: ", ") } ?? "closed"      // what the open menu has
        case "pick": guard let i = DropdownList.shared.items?.first(where: { $0.title == a.dropFirst().joined(separator: " ") }) else { return "not there" }; DropdownList.shared.close(); i.run(); await rest(400)
        case "lesson": m.learn.go(Int(a[1])!, Int(a[2])!); return "\(Lesson.all.count) lessons, \(Lesson.all[m.learn.lesson].steps.count) steps"
        case "tab": m.mode = a[1] == "monitor" ? .monitor : .prepare; await rest(400); return "\(m.mode)"
        case "monitor": let s = m.monitor.status; return "\(m.mode) \(m.monitor.trouble ?? s.map { "\($0.state) \($0.file ?? "-") \(Int(($0.progress ?? 0) * 100)) %" } ?? "nothing") camera \(m.monitor.camera != nil)"
        case "nozzles": var p = m.workspace.printer; p.nozzles = a.dropFirst().map { Double($0)! }; return m.attempt { try m.workspace.savePrinter(p) } ? p.nozzles.map { short($0) }.joined(separator: " ") : "refused"
        case "file": guard let g = m.viewing else { return "none" }; return "\(g.name) \(g.layers.count) layers, \(Int(g.time)) s, \(Int(g.filament)) mm, mode \(m.mode)"
        case "closefile": m.closeGCode(); await rest(500); return "\(m.viewing == nil) \(m.mode)"
        case "shape": m.add(BasicShape(rawValue: a[1])!); await rest(300)
        case "exportprofile": m.export(m.workspace.profile, to: URL(filePath: a.dropFirst().joined(separator: " "))); await rest(200)
        case "brush": m.brushKind = .init(rawValue: a[1])!; m.brushMark = a.count > 2 ? [.clear, .here, .avoid][Int(a[2])!] : .here; await rest(100)
        case "project":                                              // project save|open|export /file, or which one is open
            if a.count > 2 {
                let f = URL(filePath: a.dropFirst(2).joined(separator: " "))
                switch a[1] { case "save": m.write(project: f); case "export": m.exportProject(to: f); default: m.open([f]) }
                await rest(200); while m.opening > 0 { await rest(20) }; await rest(300)
            }
            return "\(m.projectTitle ?? "none") | \(m.message?.text.replacingOccurrences(of: "\n", with: " / ") ?? "no message")"
        case "all":                                                  // all: waits for every plate. all /folder: saves them there
            while m.slicing.isBusy { await rest(20) }
            if a.count > 1 { m.saveAll(to: URL(filePath: a[1])); while m.savingToCard, m.question == nil { await rest(20) } } else { await rest(300) }
            let x = m.slicing.all
            return "\(x.ready.count) of \(x.count) sliced, \(x.failed.count) failed | \(m.question?.text ?? m.message?.text.replacingOccurrences(of: "\n", with: " / ") ?? "no message")"
        case "plates": return m.workspace.plates.map { p in "\(m.workspace.title(of: p.id))\(p.id == m.workspace.plate.id ? "*" : ""): \(p.scene.models.count)\(m.slicing.isCurrent(on: p.id) ? " sliced" : "")\(m.plateImages[p.id] == nil ? "" : " pictured")" }.joined(separator: ", ")
        case "shortcuts": return Shortcuts.missing.isEmpty ? "all there" : Shortcuts.missing.joined(separator: ", ")
        case "cards": return m.cards.isEmpty ? "none" : m.cards.map(\.name).joined(separator: ", ")
        case "tocard": guard let c = m.cards.first(where: { $0.name == a[1] }) else { return "no card" }; m.save(to: c); await rest(600); return m.question?.text ?? m.message?.text ?? "no message"
        case "eject": guard let c = m.cards.first(where: { $0.name == a[1] }) else { return "no card" }; m.eject(c); for _ in 0..<500 where m.message?.text.hasPrefix("Ejecting") != false { await rest(100) }; return m.message?.text ?? "no message"
        case "server":                                               // server octoPrint 127.0.0.1:5000 key: connects one
            var s = PrintServer(kind: .init(rawValue: a[1])!, name: a[1], address: a[2]); s.user = "maker"; s.printer = a.count > 4 ? a.dropFirst(4).joined(separator: " ") : m.workspace.printer.name
            m.saveServer(s, secret: a[3]); await rest(300); return "\(m.preferences.servers.count) printers"
        case "send":                                                 // send octoPrint [print]
            guard let s = m.preferences.servers.last(where: { $0.name == a[1] }) else { return "no printer" }
            m.send(to: s, print: a.count > 2); await rest(300); if m.question != nil { m.question?.answer(true) }
            while m.sending != nil { await rest(20) }
            return m.message?.text ?? "no message"
        case "stop": let t = CACurrentMediaTime(); m.slicing.cancel(); while m.slicing.isRunning { await rest(2) }; return "stopped in \(Int((CACurrentMediaTime() - t) * 1000)) ms"
        case "answer": guard let q = m.question else { return "no question" }; q.answer(a[1] == "yes"); return q.text.replacingOccurrences(of: "\n", with: " | ")
        case "setups":                                               // waits until the setups are measured and sliced, then lists them
            let start = CACurrentMediaTime(), x = m.setups
            while CACurrentMediaTime() - start < 30, x.working || (x.isCurrent && x.trials.count < x.list.filter(\.fits).count && x.failure == nil) { await rest(20) }
            guard x.shown else { return "hidden" }
            return x.list.map { s in "\(s.id) \(s.title)" + (x.trials[s.id].map { " \(Int($0.printTime)) s \(short($0.grams, digits: 1)) g" } ?? "") }.joined(separator: " | ") + (x.failure.map { " | failed: \($0)" } ?? "")
        case "state": return m.tools.describe().replacingOccurrences(of: "\n", with: " | ") + " | tool \(m.tool?.rawValue ?? "none") | camera turn \(short(m.camera.turn)) tilt \(short(m.camera.tilt)) distance \(short(m.camera.distance)) | worker \(m.ai.worker ?? "none") | mode \(m.mode) layers \(m.layers.lowerBound + 1)-\(m.layers.upperBound + 1) points \(m.points.map(String.init) ?? "all") color \(m.pathColor.rawValue) hidden \(m.hiddenKinds.map(\.title).sorted()) travel \(m.showsTravel) | dialog \(m.dialog.map { "\($0)" } ?? "none") | question \(m.question?.text.replacingOccurrences(of: "\n", with: " ") ?? "none") | changed \(m.now.changed.sorted()) | message \(m.message?.text ?? "none") | playing \(m.playing) | scope \(m.scopedModels.map(\.name)) | boxes \(m.boxKind.rawValue) | onboarding \(m.onboarding.map { "\($0)" } ?? "none") stop \(m.tourStop + 1) after \(m.afterOnboarding.map { "\($0)" } ?? "none") | connect \(m.showsConnect) chat \(m.showsChat)"
        case "frames":                                               // turns the view for a few seconds and counts
            guard let s = w.scene else { return "no view" }
            let before = s.framesDrawn, start = CACurrentMediaTime()
            var worst = 0.0, last = start
            while CACurrentMediaTime() - start < 3 { m.camera.orbit(dx: 2, dy: 0); await rest(2); let t = CACurrentMediaTime(); worst = max(worst, t - last); last = t }
            return "\(Int(Double(s.framesDrawn - before) / (CACurrentMediaTime() - start))) frames per second, longest wait on the main thread \(Int(worst * 1000)) ms, visible \(w.occlusionState.contains(.visible))"
        case "space": w.sendEvent(NSEvent.keyEvent(with: a[1] == "down" ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!); await rest(100)
        case "press", "release": mouse(a[0] == "press" ? .leftMouseDown : .leftMouseUp, n(1), n(2)); await rest(50)
        case "pointer": let c = w.scene?.pointer; return c == .openHand ? "open hand" : c == .closedHand ? "closed hand" : "arrow"
        case "frame": m.showsFrameAnyway = a[1] == "on"; await rest(400)
        case "fullscreen": if w.styleMask.contains(.fullScreen) != (a[1] == "on") { w.toggleFullScreen(nil); await rest(2500) }; return "full screen \(w.styleMask.contains(.fullScreen))"
        case "devmenu":                                              // devmenu on|off: as if the menu opened with ⌥ held or not, then what it shows
            let menu = NSApp.mainMenu!.items[0].submenu!
            app.developer.show(a[1] == "on")
            let shown = menu.items.filter { !$0.isHidden && $0.submenu != nil && $0.submenu !== NSApp.servicesMenu }.flatMap { [$0.title] + $0.submenu!.items.map(\.title).filter { !$0.isEmpty } }
            return shown.isEmpty ? "none" : shown.joined(separator: " | ")
        case "reset": if a[1] == "cache" { m.askToClearCache() } else { m.askToReset(a[1] == "everything" ? .everything : .preferences) }; await rest(300); return m.question?.text.replacingOccurrences(of: "\n", with: " ") ?? "no question"
        case "drawn": return "\(w.scene?.framesDrawn ?? 0)"
        case "shot": return await shot(a[1], w)
        case "draw":                                                 // the window's views drawn into a picture, for when the screen is off. No 3D view.
            guard let v = w.contentView, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "no view" }
            rep.size = v.bounds.size
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: a[1]))
            return "ok"
        case "update":                                               // update check, update (says how it stands), update restart
            if a.count > 1, a[1] == "check" { m.updater.check(byHand: true); await rest(50) }
            if a.count > 1, a[1] == "restart" { m.updater.restart(); return "restarting" }
            return "\(m.updater.status)"
        case "dialog" where a.count == 1: return "\(m.dialog.map { "\($0)" } ?? "none") | \(m.updater.answer ?? "-") | \(m.message?.text ?? "-")"
        case "dialog": m.dialog = a[1] == "none" ? nil : [AppModel.Dialog.update, .licenses, .bug, .server, .export, .calibrate, .printer, .learn, .about, .settings].first { "\($0)" == a[1] }; await rest(300); return "\(m.dialog.map { "\($0)" } ?? "none")"
        case "report": return BugReport.facts(m).replacingOccurrences(of: "\n", with: " | ")
        case "play": if a.count > 1 { m.playSpeed = Double(a[1])! }; m.togglePlay(); await rest(50); return "playing \(m.playing)"
        case "playhead": return m.shownTime.map { "\(Int($0.now)) of \(Int($0.total))" } ?? "no timeline"
        case "scope": m.settingsForSelection = a[1] == "model"; await rest(100); return "scope \(m.scopedModels.map(\.name))"
        case "chat":
            // A pretend Anthropic: Claude looks at what's open, then answers. No key or network is used.
            switch a[1] {
            case "open": m.showsChat = true; await rest(300); return "chat open \(m.showsChat) key \(m.chat.hasKey)"
            case "key": try? m.chat.setKey(a.count > 2 ? a[2] : nil); await rest(100); return "key \(m.chat.hasKey)"
            case "fake":
                m.chat.transport = PretendAnthropic(); return "pretend"
            default:
                m.chat.send(a.dropFirst().joined(separator: " ")); await m.chat.finish(); await rest(200)
                return m.chat.lines.map { "\($0.kind): \($0.text)" }.joined(separator: " | ")
            }
        case "cut":                                                  // cut z 0.5: sets the cut up. cut go: does it. cut: where it is
            if a.count == 1 { return m.cut.map { "\($0.axis.name) \($0.at)" } ?? "no cut" }
            if a[1] == "go" { m.cutSelection(); for _ in 0..<200 where m.isCutting { await rest(50) }; return m.message?.text ?? "ok" }
            m.cutAxis = ["x": Axis.x, "y": .y, "z": .z][a[1]]!; m.cutPart = n(2); m.cutPlan = nil
            for _ in 0..<100 where m.cutPlan == nil { await rest(30) }
            switch m.cutPlan { case .success(let p)?: return "\(p.spots.count) fit, \(short(p.size)) mm"; case .failure(let r)?: return r.localizedDescription; case nil: return "no plan" }
        case "boxes": m.boxKind = a[1] == "enforcer" ? .enforcer : .blocker; await rest(50)
        case "quit": NSApp.terminate(nil)
        default: return "?"
        }
        return "ok"
    }

    /// An app may take pictures of its own window without asking for screen recording.
    static func shot(_ path: String, _ w: NSWindow) async -> String {
        typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return "no such function" }
        guard let i = unsafeBitCast(f, to: Take.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { return "no picture" }
        try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
        return "ok"
    }
}
#endif
