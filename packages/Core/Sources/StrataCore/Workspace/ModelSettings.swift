import EngineKit
import Foundation

/// Settings for one model instead of the whole print, like more walls on the part that takes the load.
extension Workspace {
    /// Changes settings for these models only, as one undo step. A nil value takes the model's own value away, so it follows the print again.
    public func setModelSettings(_ values: [String: SettingValue?], on ids: [Int]) throws {
        guard !ids.isEmpty else { throw Refusal("Pick a model first.") }
        for id in ids where scene[id] == nil { throw Refusal("There's no model \(id).") }
        guard !values.isEmpty else { throw Refusal("Say which settings to change.") }
        var wrong: [String] = []
        for (id, v) in values.sorted(by: { $0.key < $1.key }) {
            guard let s = Setting.byID[id] else { wrong.append("There's no setting called \(id)."); continue }
            guard s.perModel else { wrong.append("\(s.label) is the same for every model, so change it for the whole print."); continue }
            if let v, let p = s.problem(with: v) { wrong.append(p) }
        }
        guard wrong.isEmpty else { throw Refusal(wrong.joined(separator: " ")) }
        let names = values.keys.compactMap { Setting.byID[$0]?.label }, cleared = values.values.allSatisfy { $0 == nil }
        let who = ids.count == 1 ? scene[ids[0]]!.name : "\(ids.count) Models"
        let title = cleared ? "Reset \(names.count == 1 ? names[0] : "Settings") for \(who)" : "Change \(names.count == 1 ? names[0] : "\(names.count) Settings") for \(who)"
        let print = setup.settings
        try step(title) { scene in
            for i in scene.models.indices where ids.contains(scene.models[i].id) {
                for (id, v) in values { scene.models[i].settings[id] = v }
                // what doesn't go together for this model, like a layer that's too thick for the nozzle
                let s = setup, m = scene.models[i]
                let job = SliceJob(objects: [PrintObject(name: m.name, mesh: .box(1, 1, 1), placement: Placement(x: s.printer.width / 2, y: s.printer.depth / 2, z: 0),
                                                         settings: m.settings)], printer: s.printer, material: s.material, settings: print)
                if let problem = job.problems.first { throw Refusal(problem) }
            }
        }
    }

    /// Back to the print's settings for these models.
    public func clearModelSettings(on ids: [Int]) throws {
        let own = Set(ids.flatMap { scene[$0]?.settings.changed.keys.map { $0 } ?? [] })
        guard !own.isEmpty else { throw Refusal("\(ids.count == 1 ? scene[ids[0]]?.name ?? "That model" : "Those models") use the print's settings already.") }
        try setModelSettings(Dictionary(uniqueKeysWithValues: own.map { ($0, nil) }), on: ids)
    }

    /// For people and AIs: each model's own settings, in a few lines.
    public var modelSettingsText: String {
        scene.models.filter { !$0.settings.changed.isEmpty || !$0.enforcers.isEmpty || $0.seam != nil || $0.supportPaint != nil }.map { m in
            var parts = m.settings.changed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            if !m.enforcers.isEmpty { parts.append("\(m.enforcers.count) support enforcer\(m.enforcers.count == 1 ? "" : "s")") }
            if m.seam != nil { parts.append("painted seam") }
            if m.supportPaint != nil { parts.append("painted supports") }
            return "\(m.name) (\(m.id)): " + parts.joined(separator: ", ")
        }.joined(separator: "\n")
    }
}
