import EngineKit
import Foundation

/// Pauses, filament changes and settings that change partway up. They're for the whole bed, by height.
extension Workspace {
    /// Adds a pause or filament change before the first layer above `z`, as one undo step. One at the same height is replaced.
    public func addPause(z: Double, kind: Pause.Kind) throws {
        guard z.isFinite, z > 0 else { throw Refusal("A pause must be above the bed.") }
        let top = scene.bounds(of: scene.models.map(\.id)).max.z
        if !scene.models.isEmpty && z >= top { throw Refusal("The print is only \(short(top, digits: 1)) mm high, so it would never get to \(short(z, digits: 2)) mm.") }
        try step(kind == .pause ? "Add Pause" : "Add Filament Change") { scene in
            scene.pauses.removeAll { abs($0.z - z) < 1e-3 }
            scene.pauses.append(Pause(z: z, kind: kind, message: "\(kind == .pause ? "Paused" : "Change filament") at \(short(z, digits: 1)) mm"))
            scene.pauses.sort { $0.z < $1.z }
            guard scene.pauses.count <= 50 else { throw Refusal("50 pauses at most.") }
        }
    }

    /// Takes away the pause at this height, or nearest to it within half a millimeter.
    public func removePause(near z: Double) throws {
        guard let p = scene.pauses.min(by: { abs($0.z - z) < abs($1.z - z) }), abs(p.z - z) < 0.5 else {
            throw Refusal(scene.pauses.isEmpty ? "There are no pauses." : "There's no pause at \(short(z, digits: 2)) mm. They're at \(scene.pauses.map { short($0.z, digits: 2) }.joined(separator: ", ")) mm.")
        }
        step(p.kind == .pause ? "Remove Pause" : "Remove Filament Change") { $0.pauses.removeAll { $0 == p } }
    }

    /// The height to pause at so it happens before this layer of a slice (counted from 1). Between that layer and the one under it.
    public static func z(beforeLayer n: Int, in layers: [Layer]) throws -> Double {
        guard layers.count > 1 else { throw Refusal("Slice it first, so the layers are known.") }
        guard (2...layers.count).contains(n) else { throw Refusal("Layer \(n) doesn't exist: the slice has layers 2 to \(layers.count) to pause before.") }
        return (layers[n - 2].z + layers[n - 1].z) / 2
    }

    /// The layer a pause happens before, in a slice.
    public static func layer(of pause: Pause, in layers: [Layer]) -> Int? { layers.firstIndex { $0.z > pause.z }.map { $0 + 1 } }

    /// Other settings from one height to another. A range that starts and ends at the same heights is replaced; empty values take it away.
    /// `replacing` takes the place of another range, for new heights in one undo step.
    public func setRange(from: Double, to: Double, values: [String: SettingValue], replacing: LayerRange? = nil) throws {
        guard from.isFinite, to.isFinite, from >= 0, to > from else { throw Refusal("A layer range must end above where it starts, from 0 mm up.") }
        let replaced = replacing.flatMap { r in scene.ranges.first { $0 == r } } ?? scene.ranges.first { abs($0.from - from) < 1e-6 && abs($0.to - to) < 1e-6 }
        if values.isEmpty {
            guard replaced != nil else { throw Refusal("There's no layer range from \(short(from)) to \(short(to)) mm.") }
            step("Remove Layer Range") { $0.ranges.removeAll { $0 == replaced } }
            return
        }
        var wrong: [String] = []
        for (id, v) in values.sorted(by: { $0.key < $1.key }) {
            guard let s = Setting.byID[id] else { wrong.append("There's no setting called \(id)."); continue }
            guard s.perLayer else { wrong.append("\(s.label) can't change partway up. These can: \(Setting.all.filter(\.perLayer).map(\.id).joined(separator: ", "))."); continue }
            if let p = s.problem(with: v) { wrong.append(p) }
        }
        guard wrong.isEmpty else { throw Refusal(wrong.joined(separator: " ")) }
        if let other = scene.ranges.first(where: { $0 != replaced && $0.from < to - 1e-6 && from < $0.to - 1e-6 }) {
            throw Refusal("That overlaps the range from \(short(other.from)) to \(short(other.to)) mm. Change that one, or pick other heights.")
        }
        try step(replaced == nil ? "Add Layer Range" : "Change Layer Range") { scene in
            scene.ranges.removeAll { $0 == replaced }
            scene.ranges.append(LayerRange(from: from, to: to, settings: PrintSettings(values)))
            scene.ranges.sort { $0.from < $1.from }
            guard scene.ranges.count <= 20 else { throw Refusal("20 layer ranges at most.") }
        }
    }

    /// For people and AIs: what's set, in a few lines.
    public var layerText: String {
        var lines: [String] = []
        for p in scene.pauses { lines.append("\(p.kind == .pause ? "Pause" : "Filament change") at \(short(p.z, digits: 2)) mm") }
        for r in scene.ranges {
            let values = r.settings.changed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            lines.append("From \(short(r.from)) to \(short(r.to)) mm: \(values)")
        }
        return lines.isEmpty ? "No pauses, filament changes or layer ranges." : lines.joined(separator: "\n")
    }
}
