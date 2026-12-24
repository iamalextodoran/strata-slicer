import EngineKit
import Foundation

/// What's loaded in one of the printer's heads.
public struct Head: Sendable, Codable, Equatable {
    /// The material's name. nil for the profile's own, which is what the first head always has.
    public var material: String?
    /// Like #F97316. What the bed and the preview show it as.
    public var color: String

    public init(material: String? = nil, color: String) { self.material = material; self.color = color }

    /// Strata's orange, then colors that are easy to tell apart.
    public static let colors = ["#F97316", "#2563EB", "#16A34A", "#E11D48", "#A855F7", "#EAB308", "#0EA5E9", "#F5F5F4",
                                "#78716C", "#14B8A6", "#F472B6", "#84CC16", "#1E3A8A", "#7C2D12", "#4C1D95", "#171717"]
    public static func standard(_ i: Int) -> Head { Head(color: colors[i % colors.count]) }

    public static func isColor(_ s: String) -> Bool { s.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil }
}

extension Workspace {
    /// Every head of the printer, with what's loaded in it.
    public var heads: [Head] { Self.heads(scene, printer) }

    nonisolated public static func heads(_ scene: Scene, _ p: Printer) -> [Head] {
        (0..<max(1, p.heads)).map { i in
            var h = i < scene.heads.count ? scene.heads[i] : Head.standard(i)
            if i == 0 { h.material = nil }
            return h
        }
    }

    /// What's in a head: the profile's material, with its changes, for the first one.
    public func material(head: Int) throws -> Material { try Self.material(head, scene, library) }

    nonisolated static func material(_ head: Int, _ scene: Scene, _ library: Library) throws -> Material {
        let all = heads(scene, setup(scene.profile, library).printer)
        guard all.indices.contains(head) else { throw Refusal("This printer has \(all.count == 1 ? "one head" : "\(all.count) heads"), not \(head + 1).") }
        var m = head == 0 || all[head].material == nil ? setup(scene.profile, library).material : (try? library.material(all[head].material!)) ?? setup(scene.profile, library).material
        m.color = all[head].color
        return m
    }

    /// The heads something on the bed prints with, from 0.
    public var headsUsed: Set<Int> { Self.headsUsed(scene.models) }
    nonisolated static func headsUsed(_ models: [Model]) -> Set<Int> {
        var used: Set<Int> = []
        for m in models {
            used.insert(m.head)
            if let paint = m.paint { for v in Set(paint) where v > 0 { used.insert(Int(v) - 1) } }
        }
        return used
    }

    /// Loads a material in a head. In the first head it's the profile's material.
    public func load(_ material: String, head: Int) throws { try fill(head: head, material: material) }
    public func color(_ color: String, head: Int) throws { try fill(head: head, color: color) }

    /// Loads a material in a head, sets the color it shows in, or both, as one step.
    public func fill(head: Int, material name: String? = nil, color: String? = nil) throws {
        let all = heads
        guard all.indices.contains(head) else { throw Refusal("\(printer.name) has \(all.count == 1 ? "one head" : "\(all.count) heads"), not \(head + 1).") }
        if let color, !Head.isColor(color) { throw Refusal("A color is # and six digits from 0 to F, like #F97316, not \(color).") }
        let new = try name.map { try library.material($0).name }
        let loads = new != nil && new != (head == 0 ? profile.material : all[head].material), colors = color != nil && color!.uppercased() != all[head].color
        guard loads || colors else { return }
        // the first head holds the profile's material
        let (profile, use) = loads && head == 0 ? try changed([:], material: new) : (scene.profile, "Load \(new ?? "") in Head \(head + 1)")
        step(loads && colors ? "\(use) and Color It" : loads ? use : "Color Head \(head + 1)") { scene in
            scene.profile = profile
            guard head > 0 || colors else { return }
            scene.heads = all
            if loads && head > 0 { scene.heads[head].material = new }
            if colors { scene.heads[head].color = color!.uppercased() }
        }
    }

    /// Prints these models with one head. Their painting stays.
    public func print(with head: Int, _ ids: [Int]? = nil) throws {
        let ids = ids ?? Array(scene.selection)
        guard !ids.isEmpty else { throw Refusal("Pick a model first.") }
        guard heads.indices.contains(head) else { throw Refusal("\(printer.name) has \(heads.count == 1 ? "one head" : "\(heads.count) heads"), not \(head + 1).") }
        for id in ids where scene[id] == nil { throw Refusal("There's no model \(id).") }
        guard scene.models.contains(where: { ids.contains($0.id) && $0.head != head }) else { return }
        let all = heads
        step("Print with Head \(head + 1)") { scene in
            scene.heads = all
            for i in scene.models.indices where ids.contains(scene.models[i].id) { scene.models[i].head = head }
        }
    }

    /// The materials the job needs: one for each head, up to the last one something prints with.
    nonisolated static func materials(_ models: [Model], _ scene: Scene, _ library: Library) -> [Material] {
        let last = headsUsed(models).max() ?? 0
        return (0...last).compactMap { try? material($0, scene, library) }
    }

    /// A corner of the bed with room for the prime tower, away from the models. nil if none has room: the engine picks.
    nonisolated static func tower(_ models: [Model], _ p: Printer, gap: Double) -> SIMD2<Double>? {
        // roughly what a 30 mm tower with a few heads takes, with its brim
        let w = 40.0, d = 70.0, edge = 5.0
        let spots = [SIMD2(p.width - w - edge, p.depth - d - edge), SIMD2(edge, p.depth - d - edge), SIMD2(p.width - w - edge, edge), SIMD2(edge, edge)]
        return spots.first { s in
            s.x >= 0 && s.y >= 0 && !models.contains { m in
                m.bounds.min.x < s.x + w + gap && m.bounds.max.x > s.x - gap && m.bounds.min.y < s.y + d + gap && m.bounds.max.y > s.y - gap
            }
        }.map { SIMD2($0.x + 5, $0.y + 5) }        // the tower's corner, inside its brim
    }

    /// A printer with fewer heads: models move to heads it has.
    nonisolated static func fit(_ scene: inout Scene, heads count: Int) {
        let count = max(1, count)
        for i in scene.models.indices {
            if scene.models[i].head >= count { scene.models[i].head = 0 }
            if let paint = scene.models[i].paint {
                let kept = paint.map { Int($0) > count ? 0 : $0 }
                scene.models[i].paint = kept.contains { $0 != 0 } ? kept : nil
            }
        }
        if scene.heads.count > count { scene.heads.removeLast(scene.heads.count - count) }
    }
}
