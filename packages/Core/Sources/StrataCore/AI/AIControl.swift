import Foundation
import Observation

/// Who may use the app, and what they're doing right now. Nothing an AI sends can change these rules.
@MainActor @Observable
public final class AIControl {
    /// Only the switch in the app's own window sets this.
    public var isOn: Bool { didSet { if isOn != oldValue { if !isOn { stopWork(); worker = nil }; stopped = false } } }
    /// The AI that's changing things, for the orange frame. nil when it's done.
    public private(set) var worker: String?
    /// What it's doing, for the message next to the name.
    public private(set) var doing = ""
    /// The user pressed Stop. Nothing works until they allow it again.
    public private(set) var stopped = false
    /// Names of the connected AI apps that have asked for something.
    public var connected: [String] { Array(Set(sessions.values.filter(\.used).map(\.name))).sorted() }
    /// Goes up with every answered request, for the Test button.
    public private(set) var answered = 0

    private struct Session { var name = "An AI", used = false, channel: LinkChannel, running: [Int: Task<Void, Never>] = [:] }
    private var sessions: [UUID: Session] = [:]
    private var last: Task<Void, Never>?
    private var quiet: Task<Void, Never>?
    private let runner: ToolRunner
    private var server: LinkServer?
    private let rest: Duration

    /// `rest`: how long the frame stays after the last change.
    public init(_ runner: ToolRunner, isOn: Bool, rest: Duration = .seconds(30)) { self.runner = runner; self.isOn = isOn; self.rest = rest }

    /// Listens all the time, so an AI gets told that control is off instead of "not found".
    public func start(_ path: String) throws {
        server = try LinkServer(path: path) { [weak self] channel in
            let id = UUID()
            // One after the other: lines from one connection stay in order.
            let (lines, feed) = AsyncStream.makeStream(of: Link.Request.self)
            channel.read(Link.Request.self) { feed.yield($0) } ended: { feed.finish() }
            Task { @MainActor in
                self?.sessions[id] = Session(channel: channel)
                for await r in lines { guard let self else { break }; self.handle(r, id) }
                self?.leave(id)
            }
        }
    }
    public func shutDown() { stopWork(); server?.stop(); server = nil; for s in sessions.values { s.channel.close() } }

    public func stop() { stopped = true; worker = nil; stopWork() }
    public func allowAgain() { stopped = false }

    private func stopWork() { for s in sessions.values { for t in s.running.values { t.cancel() } } }

    private func leave(_ id: UUID) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        for t in s.running.values { t.cancel() }
        if !sessions.values.contains(where: { $0.name == s.name }) && worker == s.name { worker = nil }
    }

    private func handle(_ r: Link.Request, _ id: UUID) {
        if let name = r.hello { sessions[id]?.name = Self.safe(name) }
        if let c = r.cancel { sessions[id]?.running[c]?.cancel() }
        guard let call = r.id, let tool = r.tool, let session = sessions[id] else { return }
        // Two AIs at once take turns, so their changes never mix.
        let before = last
        let task = Task {
            await before?.value
            let reply = await answer(call, tool, r.arguments ?? [:], session.name, id)
            session.channel.send(reply)
            sessions[id]?.running[call] = nil
        }
        sessions[id]?.running[call] = task
        last = task
    }

    private func answer(_ call: Int, _ tool: String, _ arguments: [String: JSON], _ name: String, _ id: UUID) async -> Link.Reply {
        func no(_ text: String) -> Link.Reply { Link.Reply(id: call, [.text(text)], failed: true) }
        guard isOn else { return no("AI control is off in Strata. Only the user can turn it on: ask them to click the AI button at the top right of Strata's window and switch on \"Let AI apps use Strata\".") }
        guard !stopped else { return no("The user pressed Stop in Strata. Don't try again: ask them what they'd like. They can let you continue in Strata's window.") }
        if Task.isCancelled { return no("Canceled.") }
        sessions[id]?.used = true
        let changes = ToolSpec.all.first { $0.name == tool }.map { !$0.readOnly } ?? false
        if changes { worker = name; doing = Self.words(tool, arguments); settle() }
        do {
            let content = try await runner.run(tool, arguments)
            answered += 1
            return Link.Reply(id: call, content)
        } catch is CancellationError { return no(stopped ? "The user pressed Stop in Strata. Nothing was changed." : "Canceled. Nothing was changed.")
        } catch { return no(error.localizedDescription) }
    }

    private func settle() {
        quiet?.cancel()
        quiet = Task { [rest] in
            try? await Task.sleep(for: rest)
            if !Task.isCancelled { worker = nil }
        }
    }

    static func words(_ tool: String, _ a: [String: JSON]) -> String {
        switch tool {
        case "add_models": return "Opening files"
        case "change_settings": return "Changing settings"
        case "manage_profiles": return "Working on profiles"
        case "manage_printers": return "Working on printers"
        case "slice": return "Slicing"
        case "cancel_slice": return "Stopping the slice"
        case "save_gcode": return "Saving the G-code"
        case "undo": return a["redo"] == .bool(true) ? "Redoing" : "Undoing"
        case "edit_models":
            if case .string(let s)? = a["action"], let k = Action.Kind(rawValue: s) {
                return switch k {
                case .move, .moveBy: "Moving"
                case .turn: "Rotating"
                case .layFlat: "Laying it flat"
                case .scale, .resize: "Resizing"
                case .mirror: "Mirroring"
                case .resetRotation, .resetScale: "Resetting"
                case .center: "Centering"
                case .dropToBed: "Dropping it to the bed"
                case .arrange: "Arranging"
                case .duplicate: "Duplicating"
                case .remove: "Removing"
                }
            }
            return "Selecting"
        default: return "Working"
        }
    }

    /// The name is shown in the window, and it's whatever the other program says it is.
    static func safe(_ name: String) -> String {
        let n = ModelFile.safe(name)
        return n == "Model" ? "An AI" : n.count > 40 ? n.prefix(39) + "…" : n
    }
}
