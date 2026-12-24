import EngineKit
import Foundation

/// Whether what's on the bed is ready to print, and if not, why.
public struct PreFlight: Sendable, Equatable {
    public enum Verdict: String, Sendable { case pass, warnings, blocked }
    public struct Item: Sendable, Equatable {
        public var blocks: Bool
        public var text: String
        /// What to do about it.
        public var fix: String?
        public var models: [Int] = []
    }
    public var items: [Item]
    public var verdict: Verdict { items.contains(where: \.blocks) ? .blocked : items.isEmpty ? .pass : .warnings }

    public var text: String {
        switch verdict {
        case .pass: return "Ready to print. Nothing found that would spoil it."
        case .warnings, .blocked:
            let head = verdict == .blocked ? "Not ready to print:" : "Can be printed, but check these:"
            return ([head] + items.sorted { $0.blocks && !$1.blocks }.map { "- \($0.blocks ? "Blocked" : "Warning"): \($0.text)\($0.fix.map { " \($0)" } ?? "")" }).joined(separator: "\n")
        }
    }
}

extension Workspace {
    /// Looks at the bed, the settings and the last slice for what would spoil the print.
    public func preFlight(sliced: Sliced?, current: Bool) async -> PreFlight {
        var items: [PreFlight.Item] = []
        guard !scene.models.isEmpty else { return PreFlight(items: [.init(blocks: true, text: "The bed is empty.", fix: "Add a model first.")]) }
        for p in problems {
            let blocks = [.outside, .tooTall, .belowBed, .overlap].contains(p.kind)
            let fix: String? = switch p.kind {
            case .outside where leftOver.isSuperset(of: p.models): "Arrange the bed, or move it to another plate."
            case .outside: "Move it onto the bed, turn it, or make it smaller."
            case .tooTall: "Lay it down another way, or make it smaller."
            case .belowBed, .floating: "Drop it to the bed."
            case .overlap: "Arrange the bed."
            case .tiny: "Scale it up if it's meant to be bigger."
            }
            items.append(.init(blocks: blocks, text: p.text, fix: fix, models: p.models))
        }
        let analyses = await analyze()
        let supports = isOn("supports"), adhesion = value("adhesion"), vase = isOn("vase")
        for m in scene.models {
            // a test hangs, tilts and gets thin on purpose
            guard !scene.isTest(m), let a = analyses[m.id] else { continue }
            let o = a.now, grams = max(0.1, o.supportGrams)
            if !supports && o.supportVolume > max(50, a.volume * 0.02) {
                let better = a.options.filter { $0.fits && $0.supportVolume < 30 }.first
                items.append(.init(blocks: false, text: "\(m.name) has parts that hang in the air (about \(short(grams, digits: 1)) g of supports would hold them), and supports are off. They will sag or fail.",
                                   fix: better.map { "Turn it \(Suggestion.describe($0.down).short) so nothing hangs, or turn supports on." } ?? "Turn supports on.", models: [m.id]))
            }
            if supports && isOn("supportsBuildPlateOnly") && o.supportOnModel > 25 {
                items.append(.init(blocks: false, text: "\(m.name) has about \(short(o.supportOnModel, digits: 0)) mm² hanging over itself. With supports from the build plate only, that gets no support and will sag.",
                                   fix: "Turn off From the build plate only, or lay it another way.", models: [m.id]))
            }
            if !supports && !m.blockers.isEmpty {
                items.append(.init(blocks: false, text: "\(m.name) has support blockers, but supports are off, so they do nothing.", fix: "Turn supports on, or take the blockers away.", models: [m.id]))
            }
            if !o.stable && !supports { items.append(.init(blocks: false, text: "\(m.name) leans past what it stands on and may tip over.", fix: "Lay it on a flatter side, or turn supports on.", models: [m.id])) }
            let narrow = o.size.z / max(o.baseWidth, 1) > 4 || o.contactArea < 0.03 * a.area && o.contactArea < 150
            if narrow && adhesion != .choice("brim") && adhesion != .choice("raft") {
                items.append(.init(blocks: false, text: "\(m.name) barely touches the bed (\(short(o.contactArea, digits: 0)) mm²) and may come loose.", fix: "Use a brim, or lay it on a wider side.", models: [m.id]))
            }
            if o.thinArea > a.area * 0.02 && !isOn("thinWalls") && !vase {
                items.append(.init(blocks: false, text: "\(m.name) has walls thinner than two lines (\(short(2 * lineWidth)) mm). They may get gaps or be left out.", fix: "Turn thin walls on.", models: [m.id]))
            }
        }
        let top = scene.bounds(of: scene.models.map(\.id)).max.z
        for p in scene.pauses where p.z >= top {
            items.append(.init(blocks: false, text: "The \(p.kind == .pause ? "pause" : "filament change") at \(short(p.z, digits: 2)) mm won't happen: the print is \(short(top, digits: 1)) mm high.", fix: "Move it lower or take it away."))
        }
        for r in scene.ranges where r.from >= top {
            items.append(.init(blocks: false, text: "The layer range from \(short(r.from)) to \(short(r.to)) mm starts above the print, which is \(short(top, digits: 1)) mm high.", fix: "Move it lower or take it away."))
        }
        if vase && scene.models.count > 1 { items.append(.init(blocks: true, text: "Vase mode prints one model at a time.", fix: "Keep one model on the bed, or turn vase mode off.")) }
        if let job = try? job(), !job.problems.isEmpty { items.append(.init(blocks: true, text: job.problems.joined(separator: " "), fix: "Change the settings named.")) }
        if let s = sliced, current {
            if adhesion == .choice("brim"), isOn("brimEars"), !s.hasBrim {
                items.append(.init(blocks: false, text: "There's no brim: it's only at the corners, and nothing here has a sharp corner on the bed.", fix: "Turn Only at the corners off for a brim all around."))
            }
            for w in s.warnings { items.append(.init(blocks: false, text: "The slicer says: \(w)")) }
        } else {
            items.append(.init(blocks: false, text: sliced == nil ? "It isn't sliced yet." : "The last slice is out of date.", fix: "Slice it before saving the G-code."))
        }
        return PreFlight(items: items)
    }
}
