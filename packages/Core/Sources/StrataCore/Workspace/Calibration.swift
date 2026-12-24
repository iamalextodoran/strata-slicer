import EngineKit
import Foundation
import simd

/// A print that tries several values of one number, so the best one can be read off it.
public struct Calibration: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case temperature, flow, pressure, retraction, speed
        public var title: String { self == .pressure ? "Pressure advance" : self == .speed ? "Top speed" : rawValue.capitalized }
        public var name: String { title.lowercased() }
        public var unit: String { switch self { case .temperature: "°C"; case .flow: "%"; case .retraction: "mm"; case .speed: "mm³/s"; case .pressure: "" } }
        /// 205 °C, or 0.04
        public func amount(_ v: Double) -> String { Calibration.label(v) + (unit.isEmpty ? "" : " " + unit) }
        /// What to look for on the finished print.
        public var advice: String {
            switch self {
            case .temperature: "Pick the part with the cleanest bridge, the sharpest numbers and the fewest strings. If two look the same, take the hotter one: it's stronger. Try to snap the tower too: a part that breaks easily was too cold."
            case .flow: "Run a finger over the tops. Too much flow leaves ridges, too little leaves gaps between the lines. Pick the smoothest one that has no gaps."
            case .pressure: "Look at the corners, from the bottom up. Too little leaves them bulging, too much leaves them rounded or with gaps next to them. Pick the lowest part with sharp, even corners. If all parts look the same, the printer's firmware doesn't know pressure advance."
            case .speed: "Look at the walls from the bottom up, and squeeze them. Where the nozzle can't melt filament fast enough, they turn dull or rough, then thin, with gaps, and tear easily. Pick the highest part that still looks and feels like the ones below. If you're not sure, take one lower."
            case .retraction: "Look between the two posts, from the bottom up. Pick the lowest part from which there are no more strings. More than that only wears the filament."
            }
        }
        var most: Int { self == .retraction || self == .pressure || self == .speed ? 20 : 12 }
    }
    /// From the first value to the last.
    public struct Span: Sendable, Equatable {
        public var from: Double, to: Double, step: Double
        public init(from: Double, to: Double, step: Double) { self.from = from; self.to = to; self.step = step }
    }

    public var kind: Kind
    /// Bottom to top on a tower, or one for each tile. Flow is in percent of what's calculated.
    public var values: [Double]
    /// The filament it's for.
    public var material: String
    /// The test's own models: one tower, or a tile for each value.
    var meshes: [UUID] = []

    /// 97, 0.8 or 0.025
    public static func label(_ v: Double) -> String { short(v, digits: 3) }

    /// What the printer has to know for a pressure advance test, and what it's sent.
    public static func advanceNote(_ p: Printer) -> String {
        let command = (p.advanceGcode ?? "").replacingOccurrences(of: "{advance}", with: "…")
        return command.hasPrefix("M900") ? "The printer is sent \(command), which needs Linear Advance in its firmware. Many printers come without it, like most older Creality ones." : "The printer is sent \(command)."
    }

    // MARK: the values

    static func values(_ kind: Kind, _ s: Span) throws -> [Double] {
        guard s.from.isFinite, s.to.isFinite, s.step.isFinite, s.step > 0 else { throw Refusal("The step has to be above 0.") }
        let tenths = kind == .retraction || kind == .speed
        let least = kind == .retraction || kind == .speed ? 0.1 : kind == .pressure ? 0.005 : 1
        guard s.step >= least - 1e-9 else { throw Refusal("Steps smaller than \(kind.amount(least)) can't be told apart.") }
        let count = (abs(s.to - s.from) / s.step + 1e-6).rounded(.down) + 1
        guard count >= 3 else { throw Refusal("That's only \(short(count)) \(count == 1 ? "value" : "values"). A test needs at least 3: make the step smaller or the range wider.") }
        guard count <= Double(kind.most) else { throw Refusal("That's \(short(count)) values. \(kind.most) is the most: make the step bigger or the range narrower.") }
        let up = s.to > s.from ? 1.0 : -1.0
        if kind == .pressure, [s.from, s.step].contains(where: { abs($0 * 1000 - ($0 * 1000).rounded()) > 1e-6 }) { throw Refusal("Use up to three digits after the point, like 0.025: that's what fits on the test.") }
        let list = (0..<Int(count)).map { ((s.from + up * Double($0) * s.step) * 1000).rounded() / 1000 }
        for v in list where kind != .pressure && abs(v * (tenths ? 10 : 1) - (v * (tenths ? 10 : 1)).rounded()) > 1e-6 {
            throw Refusal(tenths ? "Use one digit after the point, like 0.8: that's what fits on the test." : "Use whole numbers: that's what fits on the test.")
        }
        return list
    }

    // MARK: the models

    static let temperatureBand = 10.0, temperatureBase = 1.0
    static let retractionBand = 5.0, retractionBase = 1.4
    static let pressureBand = 5.0, speedBand = 5.0

    /// The speed test prints one thick line in thick layers: that melts a lot without moving so fast that only the corners count.
    static func speedLine(_ nozzle: Double) -> (width: Double, height: Double) {
        ((nozzle * 175).rounded() / 100, speedBand / (speedBand / (nozzle * 0.75)).rounded(.up))
    }
    /// mm/s that push this many mm³/s. A line is a box with round sides.
    static func speed(pushing v: Double, _ nozzle: Double, flow: Double) -> Double {
        let l = speedLine(nozzle)
        return v / (l.height * (l.width - l.height * (1 - .pi / 4)) * flow)
    }

    /// Where the values change on a temperature tower.
    var temps: [TempStep] { values.enumerated().map { i, v in TempStep(upTo: Self.temperatureBase + Self.temperatureBand * Double(i + 1), temp: v) } }
    var advanceSteps: [AdvanceStep] { values.enumerated().map { i, v in AdvanceStep(upTo: Self.pressureBand * Double(i + 1), advance: v) } }
    /// The engine can only let it grow evenly, a bit each millimeter, so each part ends at the number on it.
    var ramp: RetractionRamp {
        let step = values[1] - values[0]
        return RetractionRamp(start: values[0] - step, perMM: step / Self.retractionBand)
    }

    func models(nozzle: Double) -> [(name: String, mesh: Mesh)] {
        switch kind {
        case .temperature: [("Temperature tower", temperatureTower(nozzle))]
        case .retraction: [("Retraction tower", retractionTower(nozzle))]
        case .pressure: [("Pressure advance tower", pressureTower(nozzle))]
        case .speed: [("Top speed tower", speedTower(nozzle))]
        case .flow: values.map { ("Flow \(Self.label($0)) %", flowTile($0, nozzle)) }
        }
    }

    /// Settings that a test needs, whatever the print's are. Only for its own models.
    func settings(nozzle: Double) -> [String: SettingValue] {
        var s: [String: SettingValue] = ["supports": .toggle(false), "ironing": .choice("none"), "printFlow": .number(1), "outlineSize": .number(0),
                                             "fuzzySkin": .choice("none"), "oneWallTop": .toggle(false), "brimEars": .toggle(false), "adaptiveLayers": .toggle(false)]
        switch kind {
        case .temperature, .retraction: s["adhesion"] = .choice("brim"); s["walls"] = .number(2); s["infill"] = .number(15)
        // An empty shell with fast walls: slow ones hide the difference.
        case .pressure:
            s["adhesion"] = .choice("brim"); s["walls"] = .number(2); s["infill"] = .number(0); s["topLayers"] = .number(0); s["bottomLayers"] = .number(0); s["seam"] = .choice("back")
            s["outerWallSpeed"] = .number(80); s["innerWallSpeed"] = .number(80)
        // One wall, so nothing hides behind it.
        case .speed:
            let l = Self.speedLine(nozzle)
            s["adhesion"] = .choice("brim"); s["walls"] = .number(1); s["infill"] = .number(0); s["topLayers"] = .number(0); s["bottomLayers"] = .number(0); s["seam"] = .choice("back")
            s["lineWidth"] = .number(l.width); s["layerHeight"] = .number(l.height); s["thinWalls"] = .toggle(false)
        // Solid all the way: too much or too little adds up, so the top shows it.
        case .flow: s["adhesion"] = .choice("skirt"); s["topLayers"] = .number(100); s["bottomLayers"] = .number(1); s["walls"] = .number(2); s["topPattern"] = .choice("monotonicLines")
        }
        return s
    }

    /// Each part: a post with its number, a slope, and a bridge to a thin post, with room for strings under it.
    private func temperatureTower(_ nozzle: Double) -> Mesh {
        var b = Bricks(nozzle: nozzle)
        let h = Self.temperatureBand, base = Self.temperatureBase
        // the post is as wide as its numbers
        let left = 21 - max(15, values.map { b.width(Self.label($0), height: 6) }.max()! + 1.5)
        b.box(left - 6, 0, 0, 62, 14, base)
        for (i, v) in values.enumerated() {
            let z = base + h * Double(i)
            b.box(left, 1, z, 21, 13, z + h)
            b.slope(x: left + 0.2, out: left - 5, y: 3, 11, z + 4, z + 9)
            b.box(20.8, 3, z + h - 1.2, 52.2, 11, z + h)
            b.box(52, 4, z, 58, 10, z + h)
            b.text(Self.label(v), middle: SIMD3((left + 21) / 2, 1, z + 4.6), height: 6, standing: true)
        }
        return b.mesh
    }

    /// Two posts, so the nozzle travels between them at every layer. A small ledge marks where each part starts.
    private func retractionTower(_ nozzle: Double) -> Mesh {
        var b = Bricks(nozzle: nozzle)
        let h = Self.retractionBand, base = Self.retractionBase
        b.box(0, 0, 0, 62, 14, base)
        for (i, v) in values.enumerated() {
            let z = base + h * Double(i)
            for (x0, x1, y0, y1) in [(3.0, 17.0, 2.0, 12.0), (51.0, 59.0, 3.0, 11.0)] {
                b.box(x0, y0, z, x1, y1, z + h)
                b.box(x0 - 0.3, y0 - 0.3, z, x1 + 0.3, y1 + 0.3, z + 0.6)
            }
            b.text(Self.label(v), middle: SIMD3(10, 2, z + 2.9), height: 3.6, standing: true)
        }
        return b.mesh
    }

    /// A box with long sides, so the nozzle gets up to speed between the corners. Small ledges in the middle of the front mark where each part starts.
    private func pressureTower(_ nozzle: Double) -> Mesh { box(60, 40, Self.pressureBand, nozzle) }
    /// The same, longer: the faster, the more room it takes to get up to speed.
    private func speedTower(_ nozzle: Double) -> Mesh { box(100, 50, Self.speedBand, nozzle) }
    private func box(_ w: Double, _ d: Double, _ h: Double, _ nozzle: Double) -> Mesh {
        var b = Bricks(nozzle: nozzle)
        let mid = w / 2
        b.box(0, 0, 0, w, d, h * Double(values.count))
        for (i, v) in values.enumerated() {
            let z = h * Double(i), half = b.width(Self.label(v), height: 3.6) / 2 + 1
            if i > 0 { b.box(mid - half, -0.3, z, mid + half, 0.3, z + 0.6) }
            b.text(Self.label(v), middle: SIMD3(mid, 0, z + 2.9), height: 3.6, standing: true)
        }
        return b.mesh
    }

    /// A flat tile with a tab that says its value.
    private func flowTile(_ v: Double, _ nozzle: Double) -> Mesh {
        var b = Bricks(nozzle: nozzle)
        b.box(0, 8, 0, 28, 36, 2)
        let tall = max(5.4, b.stroke * 4.8), half = max(16, b.width(Self.label(v), height: tall) + 2) / 2, y = 8 - tall - 2.4
        b.box(14 - half, y, 0, 14 + half, 8.2, 0.8)
        b.text(Self.label(v), middle: SIMD3(14, y + 1.2 + tall / 2, 0.8), height: tall, standing: false)
        return b.mesh
    }
}

/// Puts a mesh together from simple solids. They reach into each other a little, so the slicer makes one part of them.
private struct Bricks {
    /// Strokes thinner than two lines would be left out.
    let stroke: Double
    init(nozzle: Double) { stroke = max(1.1, nozzle * 2.75) }
    var vertices: [Float] = [], indices: [UInt32] = []
    var mesh: Mesh { Mesh(vertices: vertices, indices: indices) }

    /// Four corners at the bottom, then the same four at the top, counterclockwise from above.
    mutating func solid(_ p: [SIMD3<Double>]) {
        let n = UInt32(vertices.count / 3)
        for v in p { vertices += [Float(v.x), Float(v.y), Float(v.z)] }
        indices += ([0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4, 1, 2, 6, 1, 6, 5, 2, 3, 7, 2, 7, 6, 3, 0, 4, 3, 4, 7] as [UInt32]).map { $0 + n }
    }
    mutating func box(_ x0: Double, _ y0: Double, _ z0: Double, _ x1: Double, _ y1: Double, _ z1: Double) {
        solid([z0, z1].flatMap { z in [SIMD3(x0, y0, z), SIMD3(x1, y0, z), SIMD3(x1, y1, z), SIMD3(x0, y1, z)] })
    }
    /// Leans out to the left, from x to `out`.
    mutating func slope(x: Double, out: Double, y y0: Double, _ y1: Double, _ z0: Double, _ z1: Double) {
        solid([SIMD3(x - 0.2, y0, z0), SIMD3(x + 0.2, y0, z0), SIMD3(x + 0.2, y1, z0), SIMD3(x - 0.2, y1, z0),
               SIMD3(out, y0, z1), SIMD3(x + 0.2, y0, z1), SIMD3(x + 0.2, y1, z1), SIMD3(out, y1, z1)])
    }

    private func digit(_ height: Double) -> Double { max(height * 0.6, stroke * 2 + 1) }
    private static let space = 1.0
    func width(_ s: String, height: Double) -> Double { s.reduce(-Self.space) { $0 + ($1 == "." ? stroke : digit(height)) + Self.space } }

    /// Digits like on a calculator, 0.6 mm proud of a wall that faces the front, or of a flat top.
    mutating func text(_ s: String, middle: SIMD3<Double>, height: Double, standing: Bool) {
        // top, top left, top right, middle, bottom left, bottom right, bottom
        let lit: [Character: String] = ["0": "1110111", "1": "0010010", "2": "1011101", "3": "1011011", "4": "0111010", "5": "1101011", "6": "1101111", "7": "1010010", "8": "1111111", "9": "1111011"]
        // on a wall, a flat stroke is made of layers, so it can be thinner
        let w = digit(height), line = stroke, flat = standing ? 0.7 : stroke, half = height / 2
        var x = middle.x - width(s, height: height) / 2
        func bar(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            let a = (standing ? middle.z : middle.y) - half
            if standing { box(x0, middle.y - 0.6, a + y0, x1, middle.y + 0.3, a + y1) } else { box(x0, a + y0, middle.z - 0.3, x1, a + y1, middle.z + 0.6) }
        }
        for c in s {
            if c == "." { bar(x, 0, x + line, max(flat, 0.8)) } else if let on = lit[c].map(Array.init) {
                let r = x + w
                for (i, b) in [(x, height - flat, r, height), (x, half, x + line, height), (r - line, half, r, height), (x, half - flat / 2, r, half + flat / 2),
                               (x, 0, x + line, half), (r - line, 0, r, half), (x, 0, r, flat)].enumerated() where on[i] == "1" { bar(b.0, b.1, b.2, b.3) }
            }
            x += (c == "." ? line : w) + Self.space
        }
    }
}

extension Scene {
    /// The test that's on the bed now. nil once its models are gone.
    public var test: Calibration? { calibration.flatMap { c in models.contains { c.meshes.contains($0.mesh.id) } ? c : nil } }
    func isTest(_ m: Model) -> Bool { calibration?.meshes.contains(m.mesh.id) == true }
}

extension Workspace {
    /// What the filament uses now, in the test's unit.
    public func current(_ kind: Calibration.Kind) -> Double {
        let s = setup
        return switch kind {
        case .temperature: s.material.temp
        case .flow: s.material.flow * 100
        case .pressure: s.material.pressureAdvance ?? 0
        case .retraction: s.material.retraction ?? s.printer.retraction
        case .speed: s.material.maxFlow
        }
    }
    /// The same, in words.
    public func currently(_ kind: Calibration.Kind) -> String { kind == .pressure && setup.material.pressureAdvance == nil ? "the printer's own" : kind.amount(current(kind)) }

    /// A range around what's used now.
    public func suggestedSpan(_ kind: Calibration.Kind) -> Calibration.Span {
        let now = current(kind)
        switch kind {
        case .temperature:
            let top = min((now / 5).rounded() * 5 + 15, hottest)
            return .init(from: top, to: top - 30, step: 5)
        case .flow: let m = min(max(now.rounded(), 60), 140); return .init(from: m - 8, to: m + 8, step: 2)
        // a direct extruder needs little, one with a tube a lot
        case .pressure: return printer.retraction <= 2.5 ? .init(from: 0.01, to: 0.1, step: 0.01) : .init(from: 0.1, to: 1, step: 0.1)
        // from half of what's allowed now to twice as much, or a bit more
        case .speed:
            let step = now >= 15 ? 3.0 : now >= 7 ? 2 : now >= 4 ? 1 : 0.5, from = max(step, (now / 2 / step).rounded() * step)
            // no further than the printer can move
            let most = min(printer.limits.speed[0], printer.limits.speed[1]) / Calibration.speed(pushing: 1, printer.nozzle, flow: setup.material.flow)
            return .init(from: from, to: from + step * min(9, max(2, ((most - from) / step).rounded(.down))), step: step)
        case .retraction: return now <= 2.5 ? .init(from: 0.2, to: 2, step: 0.2) : .init(from: 1, to: 8, step: 1)
        }
    }
    private var hottest: Double { min(GCodeCheck.hottestNozzle, printer.maxNozzleTemp) }

    /// Puts a test on the bed, instead of what's there, as one undo step.
    @discardableResult
    public func start(_ kind: Calibration.Kind, _ span: Calibration.Span? = nil) throws -> Calibration {
        let s = setup, p = s.printer
        guard !s.settings.isOn("vase") else { throw Refusal("Turn vase mode off first: a test needs whole layers.") }
        let values = try Calibration.values(kind, span ?? suggestedSpan(kind))
        let low = values.min()!, high = values.max()!
        switch kind {
        case .temperature:
            guard low >= 150 else { throw Refusal("Below 150 °C no filament comes out, and most printers refuse to push it.") }
            guard high <= hottest else { throw Refusal("\(p.name) allows up to \(short(hottest)) °C, not \(short(high)).") }
        case .flow: guard (50...150).contains(low), (50...150).contains(high), low / 100 / s.material.flow >= 0.5, high / 100 / s.material.flow <= 1.5 else { throw Refusal("Flow can be tested from 50 to 150 %, and up to half more or less than it is now.") }
        case .pressure:
            guard p.takesAdvance else { throw Refusal("\(p.name) has no command for pressure advance. Add it in Print > Printer…, under Pause G-code.") }
            guard values[0] < values[1] else { throw Refusal("A pressure advance test goes from less to more.") }
            guard low >= 0.005, high <= 2 else { throw Refusal("Pressure advance can be tested from 0.005 to 2. A direct extruder usually needs 0.02 to 0.1, one with a tube 0.2 to 1.") }
        case .retraction:
            guard values[0] < values[1] else { throw Refusal("A retraction test goes from less to more.") }
            guard values[0] >= values[1] - values[0] - 1e-9 else { throw Refusal("Start at \(Calibration.label(values[1] - values[0])) mm or more, one step above 0.") }
            guard high <= 15 else { throw Refusal("More than 15 mm of retraction can pull the filament out of the nozzle and clog it.") }
        case .speed:
            guard values[0] < values[1] else { throw Refusal("A top speed test goes from less to more.") }
            guard high <= 100 else { throw Refusal("No hotend melts more than 100 mm³/s.") }
            let fastest = min(p.limits.speed[0], p.limits.speed[1]), need = Calibration.speed(pushing: high, p.nozzle, flow: s.material.flow)
            guard need <= fastest else { throw Refusal("\(short(high)) mm³/s takes \(short(need, digits: 0)) mm/s, and \(p.name) can move at \(short(fastest, digits: 0)). Go up to \(short((high * fastest / need).rounded(.down))) at most.") }
        }
        var c = Calibration(kind: kind, values: values, material: s.material.name)
        let new = c.models(nozzle: p.nozzle)
        c.meshes = new.map(\.mesh.id)
        let tall = new.map(\.mesh.bounds.size.z).max()!
        guard tall <= p.height else { throw Refusal("That tower would be \(short(tall)) mm high. \(p.name) can print \(short(p.height)) mm: use fewer values.") }
        try step("Start \(kind.title.capitalized) Test") { scene in
            scene.models = new.map { item in
                defer { nextID += 1 }
                var m = Model(id: nextID, name: item.name, mesh: item.mesh)
                m.settings = PrintSettings(c.settings(nozzle: p.nozzle))
                return m
            }
            scene.pauses = []; scene.ranges = []; scene.selection = []
            scene.calibration = c
            // in rows, like reading: tiles next to each other are the ones to compare
            let gap = 3.0, size = scene.models[0].size, n = scene.models.count
            let across = min(max(1, Int((p.width + gap) / (size.x + gap))), Int(Double(n).squareRoot().rounded(.up))), rows = (n + across - 1) / across
            for i in scene.models.indices {
                let c = scene.models[i].bounds.center
                let x = p.width / 2 + (Double(i % across) - Double(across - 1) / 2) * (size.x + gap), y = p.depth / 2 - (Double(i / across) - Double(rows - 1) / 2) * (size.y + gap)
                scene.models[i].move(by: SIMD3(x - c.x, y - c.y, 0))
            }
            let b = scene.bounds(of: scene.models.map(\.id))
            guard b.min.x >= -0.01, b.min.y >= -0.01, b.max.x <= p.width + 0.01, b.max.y <= p.depth + 0.01 else { throw Refusal("\(new.count) tiles don't fit on this bed. Use fewer values.") }
        }
        return c
    }

    /// The numbers on a tower only fit while it stands as it was made.
    func checkTest(_ scene: Scene) throws {
        guard let c = scene.test, c.kind != .flow else { return }
        for m in scene.models where scene.isTest(m) {
            guard abs(m.bounds.min.z) < 0.01, abs(m.shape.columns.2.z - 1) < 1e-6 else { throw Refusal("\(m.name) was turned, stretched or lifted, so the numbers on it no longer fit. Undo that, or start the test again.") }
        }
    }

    /// Adds what the test on the bed needs to a job.
    nonisolated static func apply(_ c: Calibration, _ scene: Scene, to job: inout SliceJob) {
        switch c.kind {
        case .temperature:
            job.temps = c.temps
            // the start of the print, and the plate it stands on
            job.materials[0].temp = c.values[0]; job.materials[0].firstLayerTemp = c.values[0]
        case .retraction: job.retractionRamp = c.ramp
        case .pressure:
            job.advanceSteps = c.advanceSteps
            // slowing down for cooling would hide the difference
            job.materials[0].minLayerTime = min(job.materials[0].minLayerTime, 1)
        case .speed:
            let n = job.printer.nozzle, flow = job.materials[0].flow
            for i in job.objects.indices {
                job.objects[i].layerRanges = c.values.enumerated().map { k, v in
                    LayerRange(from: Calibration.speedBand * Double(k), to: Calibration.speedBand * Double(k + 1), settings: PrintSettings(["layerHeight": .number(Calibration.speedLine(n).height), "outerWallSpeed": .number(Calibration.speed(pushing: v, n, flow: flow))]))
                }
            }
            // the limit it's looking for mustn't get in the way, and neither must slowing down for cooling
            job.materials[0].maxFlow = c.values.max()! * 1.1
            job.materials[0].minLayerTime = min(job.materials[0].minLayerTime, 1)
        case .flow:
            for (i, m) in scene.models.enumerated() where i < job.objects.count {
                guard let n = c.meshes.firstIndex(of: m.mesh.id), n < c.values.count, job.materials.indices.contains(m.head) else { continue }
                job.objects[i].settings["printFlow"] = .number(c.values[n] / 100 / job.materials[m.head].flow)
            }
        }
    }

    // MARK: saving the result

    /// Keeps the best value in the filament, or in a new one with this name. Writes a file, so undo doesn't take it back.
    /// Says what changed.
    @discardableResult
    public func save(_ value: Double, from c: Calibration, as name: String? = nil) throws -> String {
        guard value.isFinite, value >= c.values.min()! - 1e-6, value <= c.values.max()! + 1e-6 else {
            throw Refusal("The test went from \(Calibration.label(c.values.min()!)) to \(c.kind.amount(c.values.max()!)), so \(short(value)) wasn't on it.")
        }
        var m = try library.material(c.material)
        let old = m.name, new = try Library.cleanName(name ?? old), same = new.localizedCaseInsensitiveCompare(old) == .orderedSame
        if !same, let there = try? library.material(new) { throw Refusal("There's already a filament called \(there.name). Pick another name.") }
        var ids: [String], what: String
        switch c.kind {
        case .temperature:
            guard value <= hottest else { throw Refusal("\(printer.name) allows up to \(short(hottest)) °C.") }
            // the first layer stays as much hotter as it was
            let first = min(hottest, value + max(0, m.firstLayerTemp - m.temp))
            m.temp = value; m.firstLayerTemp = first
            ids = ["temp", "firstLayerTemp"]; what = "\(short(value)) °C, first layer \(short(first)) °C"
        case .flow: m.flow = (value * 10).rounded() / 1000; ids = ["flow"]; what = "flow \(short(m.flow, digits: 3))"
        case .pressure: m.pressureAdvance = value; ids = ["pressureAdvance"]; what = "pressure advance \(Calibration.label(value))"
        case .speed: m.maxFlow = value; ids = ["maxFlow"]; what = "a limit of \(short(value)) mm³/s"
        case .retraction: m.retraction = value; ids = ["retraction"]; what = "\(short(value)) mm of retraction"
        }
        if !same { m.name = new }
        try library.save(m)
        // the print's own number would hide the new one
        if scene.profile.material == old {
            step("Use \(m.name)") { scene in
                scene.profile.material = m.name
                scene.profile.materialChanges = same ? scene.profile.materialChanges?.filter { !ids.contains($0.key) } : nil
                if scene.profile.materialChanges?.isEmpty == true { scene.profile.materialChanges = nil }
            }
        }
        let own = library.profiles.filter { $0.material == m.name && $0.materialChanges?.keys.contains { ids.contains($0) } == true }.map(\.name)
        return "\(m.name) now has \(what)." + (own.isEmpty ? "" : " \(own.joined(separator: " and ")) \(own.count == 1 ? "has its" : "have their") own number and keep\(own.count == 1 ? "s" : "") it.")
    }

    /// Deletes the user's own filament. One that comes with Strata goes back to how it was.
    public func deleteMaterial(_ name: String) throws {
        let had = try library.material(name)
        if library.origin(material: had.name) == .own {
            let used = library.profiles.filter { $0.material.localizedCaseInsensitiveCompare(had.name) == .orderedSame }.map(\.name)
            guard used.isEmpty else { throw Refusal("\(used.joined(separator: ", ")) \(used.count == 1 ? "uses" : "use") \(had.name). Delete \(used.count == 1 ? "that profile" : "those profiles") first, or save \(used.count == 1 ? "it" : "them") with another filament.") }
        }
        try library.remove(material: had.name)
        guard (try? library.material(had.name)) == nil else { return }
        let next = library.materials.first { $0.type == had.type } ?? library.materials[0]
        step("Use \(next.name)") { scene in
            if scene.profile.material == had.name { scene.profile.material = next.name; scene.profile.materialChanges = nil }
            for i in scene.heads.indices where scene.heads[i].material == had.name { scene.heads[i].material = nil }
        }
    }
}
