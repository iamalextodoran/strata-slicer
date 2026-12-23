import AppKit
import StrataCore

/// Menu items that only show while ⌥ is held, before the menu opens or while it's open. Once shown they stay until it closes,
/// so there's no need to keep holding it.
@MainActor
final class DeveloperItems: NSObject, NSMenuDelegate {
    private var items: [NSMenuItem] = []
    private var timer: Timer?

    func watch(_ items: [NSMenuItem], in menu: NSMenu) { self.items = items; menu.delegate = self; show(false) }
    func show(_ on: Bool) { for i in items where i.isHidden == on { i.isHidden = !on } }

    func menuNeedsUpdate(_ menu: NSMenu) { show(NSEvent.modifierFlags.contains(.option)) }
    func menuWillOpen(_ menu: NSMenu) {
        // an open menu gets the keyboard to itself, so no event says that ⌥ went down
        timer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if NSEvent.modifierFlags.contains(.option) { self?.show(true); self?.timer?.invalidate() } }
        }
        RunLoop.main.add(t, forMode: .eventTracking)
        timer = t
    }
    func menuDidClose(_ menu: NSMenu) { timer?.invalidate(); timer = nil }
}

/// Starting over. It happens as Strata quits, when nothing writes these files any more, and what goes is put in the Bin.
enum Reset {
    /// The preferences and the window's place, so the welcome comes back. The bed, printers, profiles and recent files stay.
    case preferences
    /// All of Strata's folder. The API key stays in the Keychain.
    case everything

    @MainActor func run() {
        let fm = FileManager.default
        let gone = switch self {
        case .preferences: [Home.folder.appending(path: "preferences.json")]
        case .everything: [Home.folder]
        }
        for f in gone where fm.fileExists(atPath: f.path) {
            // the checks' files are nobody's to get back
            do { if Home.isTest { try fm.removeItem(at: f) } else { try fm.trashItem(at: f, resultingItemURL: nil) } } catch {
                let a = NSAlert(); a.messageText = "Strata couldn't start over"; a.informativeText = error.localizedDescription; a.runModal()
                return
            }
        }
        if !Home.isTest, let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
    }

    /// Opens Strata again once this one has quit.
    static func reopen() {
        guard !Home.isTest else { return }
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", #"for _ in $(seq 1 100); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done; /usr/bin/open "$2""#, "strata-reopen", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path]
        try? p.run()
    }
}

extension AppModel {
    func askToClearCache() {
        Task {
            guard await ask("Clear the cache?\n\nThis empties Open Recent and deletes Strata's own copies of those models. Your files, the bed, settings, printers and profiles stay.", yes: "Clear", who: "Strata", .destructive) else { return }
            forgetRecents()
            URLCache.shared.removeAllCachedResponses()
            tell("The cache is empty.")
        }
    }

    func askToReset(_ what: Reset) {
        let text = switch what {
        case .preferences: "Reset the preferences and restart?\n\nStrata opens with the welcome, as on a new Mac. The theme, prices, tips, AI control and the current printer and print settings go back to how they came. The bed, recent files, and your own printers and profiles stay."
        case .everything: "Erase everything and restart?\n\nThe bed, recent files, preferences, and your own printers and profiles go to the Bin, and Strata opens as on a new Mac. Your model files stay. So does the Claude API key in the Keychain: remove that in Chat."
        }
        Task {
            guard await ask(text + (slicing.isRunning ? "\n\nThe slice that's running stops." : ""), yes: what == .everything ? "Erase and Restart" : "Reset and Restart", who: "Strata", .destructive) else { return }
            resetting = what
            NSApp.terminate(nil)
        }
    }
}
