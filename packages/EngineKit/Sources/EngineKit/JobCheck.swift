import Foundation

extension SliceJob {
    /// Mistakes that no engine could slice. Every engine checks this first, so they all refuse the same things.
    public var problems: [String] {
        var out = settings.problems
        let p = printer, m = material

        for (name, value, range) in [("Bed width", p.width, 10...2000), ("Bed depth", p.depth, 10...2000), ("Print height", p.height, 10...2000),
                                     ("Nozzle size", p.nozzle, 0.1...2), ("Filament diameter", p.filamentDiameter, 1...4),
                                     ("Retraction", p.retraction, 0...20), ("Retraction speed", p.retractionSpeed, 1...300), ("Shortest travel to retract", p.retractionMinTravel, 0...100), ("Room past the bed", p.beyondBed, 0...50),
                                     ("Fan", m.fan, 0...100), ("Bridge fan", m.bridgeFan, 0...100), ("Shortest layer time", m.minLayerTime, 0...1000),
                                     ("Slowest speed", m.minSpeed, 0.1...500), ("Flow", m.flow, 0.1...3), ("Hotend flow", m.maxFlow, 0.1...200),
                                     ("Density", m.density, 0.1...25), ("Fan-off layers", Double(m.fanOffLayers), 0...1000)] as [(String, Double, ClosedRange<Double>)]
        where !range.contains(value) {
            out.append("\(name) can't be \(SettingValue.number(value)). It must be \(SettingValue.number(range.lowerBound)) to \(SettingValue.number(range.upperBound)).")
        }
        if [p.limits.speed, p.limits.acceleration, p.limits.jerk].contains(where: { $0.count != 4 || !$0.allSatisfy { $0 > 0 && $0.isFinite } }) {
            out.append("The printer's motion limits need four numbers above 0 each: x, y, z and filament.")
        }
        for (i, m) in materials.enumerated() {
            let head = materials.count > 1 ? " (head \(i + 1))" : ""
            for (name, temp, limit) in [("Nozzle temperature", m.temp, p.maxNozzleTemp), ("First layer nozzle temperature", m.firstLayerTemp, p.maxNozzleTemp),
                                        ("Bed temperature", m.bedTemp, p.maxBedTemp), ("First layer bed temperature", m.firstLayerBedTemp, p.maxBedTemp)]
            where !(temp >= 0 && temp <= limit) {
                out.append("\(name)\(head) can't be \(SettingValue.number(temp)) °C. \(p.name) allows 0 to \(SettingValue.number(limit)) °C.")
            }
            // without a chamber heater, a chamber temperature only means "close the door": nothing to check
            if let c = m.chamberTemp, p.maxChamberTemp > 0, !(c >= 0 && c <= p.maxChamberTemp) {
                out.append("Chamber temperature\(head) can't be \(SettingValue.number(c)) °C. \(p.name) allows 0 to \(SettingValue.number(p.maxChamberTemp)) °C.")
            }
            if let c = m.color, c.wholeMatch(of: /#[0-9A-Fa-f]{6}/) == nil { out.append("A filament color must look like #F97316, not \(c).") }
        }
        if !(p.maxChamberTemp >= 0 && p.maxChamberTemp <= 100) { out.append("A chamber heater reaches 0 to 100 °C, not \(SettingValue.number(p.maxChamberTemp)).") }
        for n in p.moreNozzles where !(0.1...2).contains(n) { out.append("Nozzle size can't be \(SettingValue.number(n)). It must be 0.1 to 2.") }
        if !(1...16).contains(p.heads) { out.append("A printer has 1 to 16 heads, not \(p.heads).") }
        if materials.count > max(1, p.heads) { out.append("\(p.name) has \(p.heads == 1 ? "one head" : "\(p.heads) heads"), but \(materials.count) filaments were given.") }
        if !(p.standbyCooling >= 0 && p.standbyCooling <= 300) { out.append("A waiting head cools 0 to 300 °C, not \(SettingValue.number(p.standbyCooling)).") }
        if !(p.reheatTime >= 0 && p.reheatTime <= 600) { out.append("Reheating starts 0 to 600 seconds ahead, not \(SettingValue.number(p.reheatTime)).") }
        for head in headsUsed.sorted() where head >= materials.count {
            out.append("Something prints with head \(head + 1), but \(materials.count == 1 ? "only one filament is" : "only \(materials.count) filaments are") loaded.")
        }
        for id in ["supportHead", "supportRoofHead"] {
            let h = Int(settings.number(id))
            if h > materials.count { out.append("\(Setting.byID[id]!.label) is \(h), but only \(materials.count) \(materials.count == 1 ? "head is" : "heads are") loaded.") }
        }
        for t in temps where !(t.temp > 0 && t.temp <= p.maxNozzleTemp) { out.append("The temperature test can't use \(SettingValue.number(t.temp)) °C. \(p.name) allows up to \(SettingValue.number(p.maxNozzleTemp)) °C.") }
        if zip(temps, temps.dropFirst()).contains(where: { $0.upTo >= $1.upTo }) { out.append("The steps of a temperature test go up.") }
        if let r = retractionRamp, !(r.start >= 0 && r.perMM >= 0 && r.length(at: p.height) <= 1000 && r.start <= 20) { out.append("A retraction test starts at 0 to 20 mm and goes up.") }
        for m in materials { if let r = m.retraction, !(0...20).contains(r) { out.append("Retraction can't be \(SettingValue.number(r)). It must be 0 to 20.") } }
        for m in materials { if let a = m.pressureAdvance, !(0...2).contains(a) { out.append("Pressure advance can't be \(SettingValue.number(a)). It must be 0 to 2.") } }
        for s in advanceSteps where !(0...2).contains(s.advance) { out.append("A pressure advance test can't use \(SettingValue.number(s.advance)). It must be 0 to 2.") }
        if zip(advanceSteps, advanceSteps.dropFirst()).contains(where: { $0.upTo >= $1.upTo }) { out.append("The steps of a pressure advance test go up.") }
        if !advanceSteps.isEmpty, !p.takesAdvance { out.append("\(p.name) has no command for pressure advance.") }
        if let a = p.advanceGcode, !a.isEmpty, a.contains(where: { $0.isNewline || "[]".contains($0) }) || !a.contains("{advance}") || a.replacingOccurrences(of: "{advance}", with: "").contains(where: { "{}".contains($0) }) {
            out.append("The pressure advance command must be one line with {advance} in it, like M900 K{advance}.")
        }
        if let t = tower, !(t.x >= 0 && t.y >= 0 && t.x <= p.width && t.y <= p.depth) { out.append("The prime tower must stand on the bed.") }
        for (name, code, names) in [("start", p.startGcode, Self.placeholders + Self.startPlaceholders), ("end", p.endGcode, Self.placeholders + Self.endPlaceholders), ("pause", p.pauseGcode, Self.placeholders),
                                    ("filament change", p.filamentGcode, Self.placeholders), ("layer", p.layerGcode, Self.placeholders + Self.layerPlaceholders),
                                    ("head change", p.headGcode, Self.placeholders + Self.headPlaceholders)] {
            for line in code {
                if line.contains("\n") { out.append("Each line of the \(name) G-code must be its own entry."); break }
                if line.contains("[") || line.contains("]") { out.append("The \(name) G-code can't contain square brackets: \(line)") }
                for piece in line.matches(of: /\{([^{}]*)\}?|\}/) where !names.contains(String(piece.output.1 ?? "")) || !piece.output.0.hasSuffix("}") {
                    out.append("The \(name) G-code uses \(piece.output.0), which doesn't exist. Use \(names.map { "{\($0)}" }.joined(separator: ", ")).")
                }
            }
        }
        if pauses.contains(where: { $0.kind == .pause }) && p.pauseGcode.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) { out.append("\(p.name) has no pause G-code, so it can't pause.") }
        if pauses.contains(where: { $0.kind == .filament }) && p.filamentGcode.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) { out.append("\(p.name) has no filament change G-code, so it can't change filament.") }
        if pauses.contains(where: { !($0.z > 0) }) { out.append("A pause must be above the bed.") }
        if pauses.contains(where: { $0.message.contains(where: \.isNewline) }) { out.append("A pause message must fit on one line.") }
        if !out.isEmpty { return out }         // the checks below need sane numbers

        // every nozzle that prints has to manage the layers
        let nozzle = headsUsed.map(p.nozzle(head:)).min() ?? p.nozzle
        func tooThick(_ height: Double) -> Bool { height > nozzle * 0.8 + 1e-9 }
        let limit = SettingValue.number((nozzle * 800).rounded() / 1000)
        if tooThick(settings.number("layerHeight")) { out.append("Layer height can be at most \(limit) mm with a \(SettingValue.number(nozzle)) mm nozzle.") }
        if tooThick(settings.number("firstLayerHeight")) { out.append("First layer height can be at most \(limit) mm with a \(SettingValue.number(nozzle)) mm nozzle.") }

        if objects.isEmpty { out.append("There's nothing on the bed.") }
        if Set(objects.map(\.id)).count != objects.count { out.append("Two objects have the same id.") }
        for o in objects {
            let b = o.placement.bounds(of: o.mesh), slack = 0.01
            if o.mesh.triangleCount == 0 || b.isEmpty { out.append("\(o.name) is empty."); continue }
            if !(b.size.x.isFinite && b.size.y.isFinite && b.size.z.isFinite) { out.append("\(o.name) has broken coordinates."); continue }
            if o.mesh.indices.contains(where: { Int($0) >= o.mesh.vertexCount }) { out.append("\(o.name) is damaged: a triangle points at a corner that isn't there."); continue }
            if o.head < 0 { out.append("\(o.name) can't print with head \(o.head + 1).") }
            for paint in [o.paint, o.seam, o.supportPaint].compactMap(\.self) where paint.count != o.mesh.triangleCount { out.append("\(o.name)'s paint doesn't match its triangles.") }
            if b.min.x < -slack || b.min.y < -slack || b.max.x > p.width + slack || b.max.y > p.depth + slack {
                out.append("\(o.name) is off the bed (\(Self.size(p.width)) × \(Self.size(p.depth)) mm).")
            }
            if b.max.z > p.height + slack { out.append("\(o.name) reaches \(Self.size(b.max.z)) mm high. \(p.name) can print \(Self.size(p.height)) mm.") }
            if b.min.z > 0.05 { out.append("\(o.name) floats \(Self.size(b.min.z)) mm above the bed.") }
            if b.max.z <= 0 { out.append("\(o.name) is under the bed.") }

            out += o.settings.problems
            out += o.settings.changed.keys.sorted().compactMap { Setting.byID[$0].flatMap { $0.perModel ? nil : "\($0.label) is the same for every model." } }
            if case .number(let h)? = o.settings.changed["layerHeight"], tooThick(h) { out.append("Layer height can be at most \(limit) mm with a \(SettingValue.number(nozzle)) mm nozzle.") }

            let own = settings.merging(o.settings)
            if own.isOn("adaptiveLayers"), own.isOn("supports") || o.asksForSupports, own.choice("supportType") == "tree", own.choice("supportTreeStyle") == "organic" {
                out.append("Layers that follow the shape don't work with organic tree supports. Use the hybrid, slim or strong tree style, or normal supports.")
            }

            var last = 0.0
            for r in o.layerRanges.sorted(by: { $0.from < $1.from }) {
                if !(r.from >= 0 && r.to > r.from && r.to.isFinite) { out.append("A layer range in \(o.name) must end above where it starts.") }
                else if r.from < last - 1e-9 { out.append("Two layer ranges in \(o.name) overlap.") }
                last = max(last, r.to)
                out += r.settings.problems
                out += r.settings.changed.keys.sorted().compactMap { Setting.byID[$0].flatMap { $0.perLayer ? nil : "\($0.label) can't change partway up." } }
                if case .number(let h)? = r.settings.changed["layerHeight"], tooThick(h) { out.append("Layer height can be at most \(limit) mm with a \(SettingValue.number(nozzle)) mm nozzle.") }
            }
        }
        // the tower grows with every model, so they'd all need the same layers
        if headsUsed.count > 1, objects.count > 1, settings.isOn("primeTower"), objects.contains(where: { settings.merging($0.settings).isOn("adaptiveLayers") }) {
            out.append("Layers that follow the shape don't work with a prime tower and several models. Turn off Prime tower or Follow the shape, or merge the models into one.")
        }
        return out
    }

    public static let placeholders = ["temp", "bed_temp", "first_layer_temp", "first_layer_bed_temp", "chamber_temp"]
    /// 10 mm above the print, or as high as the printer goes.
    public static let endPlaceholders = ["end_z"]
    public static let layerPlaceholders = ["layer", "layers", "z"]
    /// The head that prints first, counting from 0.
    public static let startPlaceholders = ["first_tool"]
    /// The next head and the one before, counting from 0.
    public static let headPlaceholders = ["tool", "previous_tool"]

    private static func size(_ v: Double) -> String { SettingValue.number((v * 10).rounded() / 10).description }
}
