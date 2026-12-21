import EngineKit
import Foundation
import simd

extension Workspace {
    /// Measures these models, or all of them, in every way they could lie. Off the main thread, and only once per model and printer.
    public func analyze(_ ids: [Int]? = nil) async -> [Int: Analysis] {
        let models = scene.models.filter { ids?.contains($0.id) ?? true }, printer = printer
        let angle = number("supportAngle") ?? 30, width = lineWidth
        func key(_ m: Model) -> String {
            let c = m.shape.columns
            return "\(m.mesh.id) \([c.0, c.1, c.2].flatMap { [$0.x, $0.y, $0.z] }) \(printer.width) \(printer.depth) \(printer.height) \(angle) \(width)"
        }
        var out: [Int: Analysis] = [:], missing: [Model] = []
        for m in models { if var a = measured[key(m)] { a.name = m.name; out[m.id] = a } else { missing.append(m) } }
        if !missing.isEmpty {
            let new = await Self.measure(missing, printer, angle, width)
            if measured.count > 200 { measured = [:] }
            for m in missing { if let a = new[m.id] { measured[key(m)] = a; out[m.id] = a } }
        }
        return out
    }
    @concurrent private nonisolated static func measure(_ models: [Model], _ printer: Printer, _ angle: Double, _ width: Double) async -> [Int: Analysis] {
        var out: [Int: Analysis] = [:], seen: [(Model, Analysis)] = []
        for m in models {
            // copies lying the same way only need measuring once
            if let same = seen.first(where: { $0.0.mesh === m.mesh && $0.0.shape == m.shape }) { var a = same.1; a.name = m.name; out[m.id] = a; continue }
            let a = Analysis.of(m, printer: printer, supportAngle: angle, lineWidth: width)
            out[m.id] = a; seen.append((m, a))
        }
        return out
    }

    /// Up to three ways to print what's on the bed for this goal, best first. Changes nothing.
    public func suggest(goal: Goal, _ ids: [Int]? = nil) async -> [Suggestion] {
        let analyses = await analyze(ids)
        return suggest(goal: goal, from: analyses)
    }
    public func suggest(goal: Goal, from analyses: [Int: Analysis]) -> [Suggestion] {
        Suggestion.suggest(analyses, goal: goal, settings: { self.value($0) }, nozzle: printer.nozzle)
    }

    /// Turns each model the suggested way, keeps it on the bed, and changes the settings: one undo step.
    public func apply(_ s: Suggestion) throws {
        let (profile, _) = try check(s)
        let p = printer, gap = gap
        step("Use Setup \(s.id)") { scene in
            scene = Self.placed(s, in: scene, p, gap)
            scene.profile = profile
        }
    }

    /// What would be printed with this setup, for slicing it on the side. Nothing on the bed changes.
    public func job(for s: Suggestion) throws -> SliceJob {
        let (profile, _) = try check(s)
        var scene = Self.placed(s, in: scene, printer, gap)
        scene.profile = profile
        let setup = Self.setup(profile, library)
        return Self.job(scene.models, scene, setup, library, gap)
    }

    private func check(_ s: Suggestion) throws -> (Profile, String) {
        for id in s.options.keys where scene[id] == nil { throw Refusal("Model \(id) isn't on the bed any more. Ask for new suggestions.") }
        if !s.fits { throw Refusal(s.warnings.first ?? "It doesn't fit the printer.") }
        return try changed(s.settings)
    }

    nonisolated static func placed(_ s: Suggestion, in scene: Scene, _ p: Printer, _ gap: Double) -> Scene {
        var scene = scene, moved: Set<Int> = []
        for i in scene.models.indices {
            guard let o = s.options[scene.models[i].id] else { continue }
            let m = scene.models[i], at = m.position
            if o.down != [0, 0, -1] || o.spin != 0 {
                scene.models[i].reshape(o.turn * m.shape)
                let now = scene.models[i]
                scene.models[i].move(by: SIMD3(at.x - now.position.x, at.y - now.position.y, -now.bounds.min.z))
                moved.insert(m.id)
            } else if m.bounds.min.z != 0 { scene.models[i].move(by: SIMD3(0, 0, -m.bounds.min.z)) }
        }
        // turned models may stick out or overlap now
        let problems = Self.problems(scene, p).filter { $0.kind == .outside || $0.kind == .overlap }
        if !moved.isEmpty && !problems.isEmpty {
            let alone = scene.models.count == 1
            if alone, let m = scene.models.first {
                scene.models[0].move(by: SIMD3(p.width / 2 - m.bounds.center.x, p.depth / 2 - m.bounds.center.y, 0))
            } else { Arrange.place(Set(scene.models.map(\.id)), in: &scene, around: [], width: p.width, depth: p.depth, gap: gap) }
        }
        return scene
    }

    func number(_ id: String) -> Double? { if case .number(let v)? = value(id) { v } else { nil } }
    public func isOn(_ id: String) -> Bool { value(id) == .toggle(true) }
    /// What the engine uses when the line width is 0.
    var lineWidth: Double { let w = number("lineWidth") ?? 0; return w > 0 ? w : printer.nozzle * 1.125 }
}
