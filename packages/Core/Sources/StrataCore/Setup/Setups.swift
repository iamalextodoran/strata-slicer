import EngineKit
import Foundation
import Observation

/// The setups suggested for what's on the bed: what the setup cards show, and what an AI picks from.
@MainActor @Observable
public final class Setups {
    public private(set) var goal = Goal.balanced
    public private(set) var list: [Suggestion] = []
    /// Real numbers for the ones that were compared.
    public private(set) var trials: [String: Trial] = [:]
    public private(set) var working = false
    public private(set) var comparing: Set<String> = []
    /// The one that was used last, until the bed changes.
    public private(set) var used: String?
    /// Whether the cards are showing.
    public var shown = false
    public private(set) var failure: String?
    /// Goes up with every suggestion, so the cards know to get numbers again.
    public private(set) var round = 0

    private let workspace: Workspace, slicing: Slicing
    private var models: [Model] = []
    private var profile: Profile?
    private var comparison: Task<Void, Never>?

    public init(_ workspace: Workspace, _ slicing: Slicing) { self.workspace = workspace; self.slicing = slicing }

    /// They still fit what's on the bed and the settings.
    public var isCurrent: Bool { !list.isEmpty && models == workspace.scene.models && profile == workspace.scene.profile }

    /// Measures the models and ranks ways to print them. Shows the cards.
    @discardableResult
    public func suggest(goal: Goal, _ ids: [Int]? = nil) async throws -> [Suggestion] {
        guard !workspace.scene.models.isEmpty else { throw Refusal("The bed is empty. Add a model first.") }
        comparison?.cancel(); comparison = nil
        working = true; failure = nil
        defer { working = false }
        let plate = workspace.plate.id
        let new = await workspace.suggest(goal: goal, ids)
        guard workspace.plate.id == plate else { throw Refusal("Another plate was opened meanwhile. Ask again for the one you want.") }
        self.goal = goal; list = new; trials = [:]; comparing = []; used = nil; round += 1
        models = workspace.scene.models; profile = workspace.scene.profile
        shown = true
        return new
    }

    public subscript(id: String) -> Suggestion? { list.first { $0.id.lowercased() == id.lowercased() } }

    /// Slices each of them on the side, one after the other, for real time and filament. The bed doesn't change.
    @discardableResult
    public func compare(_ ids: [String]) async throws -> [Trial] {
        guard isCurrent else { throw Refusal(list.isEmpty ? "There are no setups yet. Use suggest_setups first." : "The bed or the settings changed since the setups were made. Use suggest_setups again.") }
        let picked = try ids.map { id in try self[id].map { $0 } ?? { throw Refusal("There's no setup \(id). There is: \(list.map(\.id).joined(separator: ", ")).") }() }
        var out: [Trial] = []
        for s in picked {
            if let t = trials[s.id] { out.append(t); continue }
            let job = try workspace.job(for: s)
            comparing.insert(s.id)
            defer { comparing.remove(s.id) }
            let t = try await slicing.trial(s.id, job)
            try Task.checkCancellation()
            trials[s.id] = t
            out.append(t)
        }
        return out
    }

    /// Compares all of them in the background, for the cards.
    public func compareAll() {
        comparison?.cancel()
        let ids = list.map(\.id)
        comparison = Task { do { try await compare(ids) } catch is CancellationError {} catch EngineError.canceled {} catch { failure = error.localizedDescription } }
    }

    /// Uses it: one undo step. `extra` settings are changed in the same step.
    public func apply(_ id: String, extra: [String: SettingValue] = [:]) throws {
        guard isCurrent else { throw Refusal(list.isEmpty ? "There are no setups yet. Use suggest_setups first." : "The bed or the settings changed since the setups were made. Use suggest_setups again.") }
        guard var s = self[id] else { throw Refusal("There's no setup \(id). There is: \(list.map(\.id).joined(separator: ", ")).") }
        s.settings.merge(extra) { $1 }
        comparison?.cancel(); comparison = nil
        try workspace.apply(s)
        used = s.id
        shown = false
    }

    public func dismiss() { shown = false; comparison?.cancel(); comparison = nil }
}
