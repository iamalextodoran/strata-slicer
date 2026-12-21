import EngineKit
import Foundation
import simd

/// What the print is for. Decides how the ways to lie are ranked and which settings change.
public enum Goal: String, Sendable, CaseIterable, Codable {
    case balanced, strong, looks, fast
    public var title: String { switch self { case .balanced: "Balanced"; case .strong: "Strong"; case .looks: "Looks"; case .fast: "Fast" } }
}

/// A complete way to print what's on the bed: how each model lies, and the settings that change. Nothing changes until it's used.
public struct Suggestion: Sendable, Identifiable, Equatable {
    /// A, B, C.
    public var id: String
    public var goal: Goal
    /// For each model: how it lies.
    public var options: [Int: Analysis.Option]
    /// Only what changes from the settings now.
    public var settings: [String: SettingValue]
    public var title: String
    public var reasons: [String]
    /// What could still go wrong.
    public var warnings: [String]
    public var fits: Bool

    public static func == (a: Suggestion, b: Suggestion) -> Bool { a.id == b.id && a.goal == b.goal && a.title == b.title && a.settings == b.settings && a.reasons == b.reasons }

    /// Lower is better. What matters depends on the goal.
    static func cost(_ o: Analysis.Option, _ a: Analysis, _ goal: Goal) -> Double {
        if !o.fits { return 1000 }
        let biggest = max(o.size.x, o.size.y, o.size.z), tall = o.size.z / biggest
        let support = o.supportVolume / max(a.volume, 1), marks = o.supportOnModel / max(a.area, 1), hanging = o.overhangArea / max(a.area, 1)
        let stairs = o.stairArea / max(a.area, 1), thin = o.thinArea / max(a.area, 1)
        var c = (o.stable ? 0 : 2) + (o.contactArea < 20 ? 0.6 : 0) + thin * 0.5
        // standing on a narrow foot falls over or wobbles
        let ratio = o.size.z / max(o.baseWidth, 1)
        if ratio > 3 { c += min(1, (ratio - 3) * 0.1) }
        switch goal {
        case .balanced: c += 3 * support + 0.6 * tall + 0.5 * marks + 0.3 * hanging
        // layers are the weak spot, so the more of the part that lies flat, the stronger
        case .strong: c += 2.5 * support + 1.6 * tall + 0.5 * marks
        case .looks: c += 2.5 * support + 2 * marks + 1.5 * hanging + stairs + 0.3 * tall
        case .fast: c += 3 * support + 1.5 * tall
        }
        return c
    }

    /// The best ways to print it for this goal, best first. Up to three.
    public static func suggest(_ analyses: [Int: Analysis], goal: Goal, settings now: (String) -> SettingValue?, nozzle: Double) -> [Suggestion] {
        guard !analyses.isEmpty else { return [] }
        var ranked: [Int: [Analysis.Option]] = [:]
        for (id, a) in analyses {
            let current = cost(a.now, a, goal)
            ranked[id] = a.options.sorted { x, y in
                // keep it as it is unless something is clearly better
                let cx = x.down == a.now.down ? min(cost(x, a, goal), current * 0.97) : cost(x, a, goal)
                let cy = y.down == a.now.down ? min(cost(y, a, goal), current * 0.97) : cost(y, a, goal)
                return cx < cy
            }
        }
        // the biggest model decides which alternatives are offered
        let lead = analyses.max { $0.value.volume < $1.value.volume }!.key
        var distinct: [Analysis.Option] = []
        for o in ranked[lead]! where o.fits && !distinct.contains(where: { same($0, o, analyses[lead]!) }) && distinct.count < 3 { distinct.append(o) }
        if distinct.isEmpty { distinct = [ranked[lead]![0]] }
        return distinct.enumerated().map { k, o in
            var options: [Int: Analysis.Option] = [:]
            for (id, list) in ranked { options[id] = id == lead ? o : list[min(k, list.count - 1)] }
            return make(id: String(UnicodeScalar(65 + k)!), goal: goal, options, analyses, now: now, nozzle: nozzle)
        }
    }

    /// Two ways to lie that print the same: a cube on any side.
    private static func same(_ x: Analysis.Option, _ y: Analysis.Option, _ a: Analysis) -> Bool {
        let s = simd_reduce_max(simd_max(x.size, y.size))
        // turned a quarter on the bed is the same print
        let p = SIMD3(min(x.size.x, x.size.y), max(x.size.x, x.size.y), x.size.z), q = SIMD3(min(y.size.x, y.size.y), max(y.size.x, y.size.y), y.size.z)
        return simd_reduce_max(abs(p - q)) < s * 0.02 && abs(x.supportVolume - y.supportVolume) < a.volume * 0.01 + 20
            && abs(x.contactArea - y.contactArea) < a.area * 0.01 + 5
    }

    static func make(id: String, goal: Goal, _ options: [Int: Analysis.Option], _ analyses: [Int: Analysis], now: (String) -> SettingValue?, nozzle: Double) -> Suggestion {
        var want: [String: SettingValue] = [:], reasons: [String] = [], warnings: [String] = []
        let list = options.sorted { $0.key < $1.key }
        let support = list.reduce(0) { $0 + $1.value.supportVolume }, grams = list.reduce(0) { $0 + $1.value.supportGrams }
        let needsSupport = list.contains { $0.value.supportVolume > max(30, analyses[$0.key]!.volume * 0.01) }
        let height = list.map(\.value.size.z).max() ?? 0

        switch goal {
        case .balanced: break
        case .strong:
            want = ["walls": .number(5), "infill": .number(40), "infillPattern": .choice("gyroid"), "topLayers": .number(5), "bottomLayers": .number(5)]
            reasons.append("5 walls and 40 % gyroid infill: walls carry most of the load, and gyroid is equally strong every way.")
        case .looks:
            let h = height > 80 ? 0.16 : 0.12
            want = ["layerHeight": .number(min(h, nozzle * 0.8))]
            reasons.append("\(short(h)) mm layers, so curves and slopes show fewer steps\(height > 80 ? "; finer would take very long at this height" : "").")
        case .fast:
            let h = min(0.28, (nozzle * 70).rounded(.down) / 100)
            want = ["layerHeight": .number(h), "walls": .number(2), "infill": .number(10), "infillPattern": .choice("lightning")]
            reasons.append("\(short(h)) mm layers, 2 walls and 10 % lightning infill: much quicker, fine for a test or a part without load.")
        }
        if needsSupport {
            want["supports"] = .toggle(true)
            if now("supportType") != .choice("tree") { want["supportType"] = .choice("tree") }
            let turned = list.contains { $0.value.down != analyses[$0.key]!.now.down && analyses[$0.key]!.now.supportVolume > $0.value.supportVolume + 30 }
            if !turned { reasons.append("Supports on (tree), about \(short(max(0.1, grams), digits: 1)) g of them.") }
        } else {
            want["supports"] = .toggle(false)
            if support < 30 && !list.contains(where: { $0.value.down != analyses[$0.key]!.now.down && analyses[$0.key]!.now.supportVolume > 30 }) { reasons.append("Nothing hangs in the air, so no supports.") }
        }
        let wobbly = list.filter { !$0.value.stable || $0.value.contactArea < 100 || $0.value.size.z / max($0.value.baseWidth, 1) > 4 }
        if !wobbly.isEmpty {
            want["adhesion"] = .choice("brim")
            reasons.append(wobbly.count == list.count && list.count == 1 ? "A brim, because little of it touches the bed." : "A brim, because \(wobbly.map { analyses[$0.key]!.name }.joined(separator: ", ")) barely touches the bed.")
        } else if now("adhesion") == .choice("brim") { want["adhesion"] = .choice("skirt") }
        if list.contains(where: { $0.value.thinArea > analyses[$0.key]!.area * 0.02 }) {
            want["thinWalls"] = .toggle(true)
            reasons.append("Thin walls on, so walls thinner than two lines still print.")
        }

        // how each one lies, in words
        var lies: [String] = []
        for (id, o) in list {
            let a = analyses[id]!, words = describe(o.down), change = o.down != a.now.down || o.spin != 0
            if list.count == 1 { lies.append(words.title) } else { lies.append("\(a.name): \(words.title.lowercased())") }
            if change, let why = why(o, a) { reasons.insert(why, at: 0) }
            if o.spin != 0 { reasons.insert("Turned \(short(o.spin, digits: 0))° on the bed, the only way it fits.", at: 0) }
            if !o.fits { warnings.append("\(a.name) doesn't fit the printer whichever way it lies: \(short(o.size.x, digits: 0)) × \(short(o.size.y, digits: 0)) × \(short(o.size.z, digits: 0)) mm at best. It would have to be smaller.") }
            if o.thinArea > a.area * 0.02 { warnings.append("\(a.name) has walls thinner than \(short(2 * nozzle * 1.1)) mm. They may come out weak or with gaps.") }
            if !o.stable { warnings.append("\(a.name) leans past what it stands on. Supports hold it while printing.") }
        }
        let settingsNow = want.filter { now($0.key) != $0.value }
        return Suggestion(id: id, goal: goal, options: options, settings: settingsNow, title: lies.joined(separator: "; "), reasons: reasons, warnings: warnings, fits: list.allSatisfy(\.value.fits))
    }

    /// Why this way is better than how it lies now.
    private static func why(_ o: Analysis.Option, _ a: Analysis) -> String? {
        let n = a.now
        if n.supportVolume > o.supportVolume + 30 { return o.supportVolume < 30 ? "Turned so that nothing hangs in the air: no supports, where lying as it is needs about \(short(n.supportGrams, digits: 1)) g of them." : "Turned to need less support: about \(short(o.supportGrams, digits: 1)) g instead of \(short(n.supportGrams, digits: 1)) g." }
        if !n.stable && o.stable { return "Turned so it stands on a wide, flat side instead of balancing." }
        if o.size.z < n.size.z * 0.8 { return "Lying lower, \(short(o.size.z, digits: 0)) mm high instead of \(short(n.size.z, digits: 0)) mm: quicker, steadier, and layers run along the part, which makes it stronger." }
        if o.contactArea > n.contactArea * 1.5 + 50 { return "More of it lies flat on the bed, so it holds on better." }
        if !n.fits && o.fits { return "Turned so that it fits the printer." }
        return nil
    }

    /// Which side goes down, in the user's words.
    public static func describe(_ d: SIMD3<Double>) -> (title: String, short: String) {
        let names: [(SIMD3<Double>, String, String)] = [([0, 0, -1], "As it is", "as is"), ([0, 0, 1], "Upside down", "upside down"), ([1, 0, 0], "On its right side", "right side down"),
                                                        ([-1, 0, 0], "On its left side", "left side down"), ([0, 1, 0], "On its back", "back down"), ([0, -1, 0], "On its front", "front down")]
        if let n = names.first(where: { dot($0.0, d) > 0.999 }) { return (n.1, n.2) }
        let tilt = acos(max(-1, min(1, -d.z))) * 180 / .pi
        if abs(tilt - 90) < 1 { return ("On a side", "on a side") }
        return ("Tilted \(short(tilt, digits: 0))°, on a flat side", "tilted \(short(tilt, digits: 0))°")
    }
}
