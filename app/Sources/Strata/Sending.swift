import AppKit
import StrataCore

/// Straight to an SD card, or over the network to a printer.
extension AppModel {
    // MARK: cards

    /// Keeps `cards` as they are in the Mac.
    func watchCards() {
        cards = allCards()
        let center = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshCards() } }
        }
    }
    /// Checks only see their own pretend card, never one that happens to be in the Mac.
    private func allCards() -> [MemoryCard] { MemoryCard.all().filter { !Home.isTest || $0.name.hasPrefix("SD") } }
    func refreshCards() { let new = allCards(); if new != cards { cards = new } }

    func save(to card: MemoryCard) {
        guard let s = slicing.last, slicing.isCurrent, !slicing.isRunning, !savingToCard else { return }
        let file = card.folder.appending(path: s.fileName), picture = screenPicture(s)
        savingToCard = true
        Task {
            defer { savingToCard = false }
            let there = FileManager.default.fileExists(atPath: file.path)
            if there { guard await ask("\(card.name) already has “\(s.fileName)”. Replace it?", yes: "Replace", who: "Strata", .destructive) else { return } }
            do { try await Export.save(s, picture: picture, to: file, replace: there); dialog = nil; tell("Saved to \(card.name)", show: file, card: card) }
            catch { fail(error.localizedDescription) }
        }
    }
    func eject(_ card: MemoryCard) {
        tell("Ejecting \(card.name)… Leave it in.", stays: true)                // until it's out, which can take a while
        Task {
            do { try await card.eject(); refreshCards(); tell("You can take \(card.name) out now.") } catch { fail(error.localizedDescription) }
        }
    }

    // MARK: printers

    func secret(of s: PrintServer) -> String? { Home.isTest ? testSecrets[s.id] : s.keys.read() }
    private func keep(_ secret: String?, for s: PrintServer) throws { if Home.isTest { testSecrets[s.id] = secret } else { try s.keys.save(secret) } }

    func editServer(_ s: PrintServer?) {
        var new = PrintServer()
        new.printer = workspace.printer.name
        editedServer = s ?? new
        dialog = .server
    }
    /// `secret` is nil when it wasn't changed.
    func saveServer(_ s: PrintServer, secret: String?) {
        guard attempt({
            _ = try s.checked()
            if let secret { try keep(secret, for: s) }
        }) else { return }
        if let i = preferences.servers.firstIndex(where: { $0.id == s.id }) { preferences.servers[i] = s } else { preferences.servers.append(s) }
        dialog = sliceIsCurrent && mode != .monitor ? .export : nil
    }
    func removeServer(_ s: PrintServer) {
        try? keep(nil, for: s)
        preferences.servers.removeAll { $0.id == s.id }
        dialog = sliceIsCurrent && mode != .monitor ? .export : nil
    }

    /// Only from the window: AIs have no tool for it.
    func send(to server: PrintServer, print: Bool) {
        guard let s = slicing.last, slicing.isCurrent, !slicing.isRunning, sending == nil else { return }
        let picture = screenPicture(s), sender = PrintSender(server, secret: secret(of: server))
        sending = Sending(server: server.id, fraction: 0)
        sendTask = Task {
            defer { sending = nil; sendTask = nil }
            let made = s.setup.printer
            switch server.match(made.name) {
            case .same: break
            case .other: return fail("Not sent: this G-code is for the \(made.name), and \(server.title) is the \(server.printer ?? ""). Pick that printer and slice again, or change the connection.")
            case .unknown:
                guard await ask("Is \(server.title) the \(made.name)?\n\nThis G-code was made for the \(made.name). On another printer it could crash the nozzle or overheat it. Strata remembers your answer.", yes: "Yes, it is", who: "Strata", .careful) else { return }
                if let i = preferences.servers.firstIndex(where: { $0.id == server.id }) { preferences.servers[i].printer = made.name }
            }
            if print {
                // checked again here, since the window may not have finished its own check
                guard await workspace.preFlight(sliced: s, current: slicing.isCurrent).verdict != .blocked, slicing.isCurrent, slicing.last?.id == s.id else { return fail("Not sent: something blocks this print. The export window says what.") }
                let new = made.untested ? "\n\nStrata's settings for the \(made.name) haven't been tried on a real one yet." : ""
                guard await ask("Start printing on \(server.title) right after sending? It's for the \(made.name). Make sure the bed is empty, and stay nearby while it starts.\(new)", yes: "Print", who: "Strata", .careful) else { return }
            }
            let folder = FileManager.default.temporaryDirectory.appending(path: "strata-send-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appending(path: "print.gcode")
                try await Export.save(s, picture: picture, to: file, replace: false)
                let started = try await sender.send(file, as: s.fileName, print: print) { f in Task { @MainActor [weak self] in if self?.sending != nil { self?.sending?.fraction = f } } }
                if dialog == .export { dialog = nil }
                if started { monitor.picked = server.id; mode = .monitor }
                tell(!print ? "Sent to \(server.title)" : started ? "\(server.title) is printing it" : "Sent to \(server.title), but it didn't start printing. Start it there.", isProblem: print && !started)
            } catch is CancellationError {} catch let e as URLError where e.code == .cancelled {} catch { fail(error.localizedDescription) }
        }
    }
    func stopSending() { sendTask?.cancel() }
}

struct Sending: Equatable { var server: UUID, fraction: Double }
