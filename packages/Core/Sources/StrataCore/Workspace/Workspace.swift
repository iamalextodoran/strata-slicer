import EngineKit
import Foundation
import Observation
import simd

/// What's on the bed and how it will be printed. Copying it is cheap, because the triangles are shared.
public struct Scene: Sendable, Equatable {
    public internal(set) var models: [Model] = []
    /// The profile that was picked, with the changes made since.
    public internal(set) var profile: Profile
    public internal(set) var selection: Set<Int> = []
    /// Pauses and filament changes, by height.
    public internal(set) var pauses: [Pause] = []
    /// Other settings between two heights, for every model.
    public internal(set) var ranges: [LayerRange] = []
    /// What's loaded in the printer's heads, as far as it was changed. `Workspace.heads` has all of them.
    public internal(set) var heads: [Head] = []
    /// The test that was started last. `test` is the one that's still on the bed.
    var calibration: Calibration?

    public subscript(id: Int) -> Model? { models.first { $0.id == id } }
    public func bounds(of ids: some Sequence<Int>) -> Box {
        let ids = Set(ids)
        return models.reduce(into: Box.empty) { box, m in if ids.contains(m.id) { box.add(m.bounds.min); box.add(m.bounds.max) } }
    }
}

@MainActor @Observable
public final class Workspace {
    /// All the plates and which one is open. At least one is always there.
    private(set) var table: Table
    /// The open plate: what the window shows and what every action works on.
    public private(set) var scene: Scene {
        get { table.plates[table.open].scene }
        set { table.plates[table.open].scene = newValue }
    }
    public internal(set) var library: Library
    /// Between models that Strata places itself.
    public var gap = 5.0

    /// `other`: the plate that's open on the far side of the step, so undo and redo show where something changed.
    private struct Step { var title: String, table: Table, other: Int }
    private var past: [Step] = []
    private var future: [Step] = []
    /// before: what undo goes back to. start: what each drag step starts over from (the same, unless copies were made first).
    private var dragging: (title: String, before: Table, start: Scene)?
    var nextID = 1
    var nextPlate = 2
    /// Measurements of models, kept until the model or the printer changes.
    @ObservationIgnored var measured: [String: Analysis] = [:]
    private static let mostSteps = 100
    static let mostModels = 200

    /// `setup`: how things were last time. Only used if it still makes sense.
    public init(library: Library, setup: Profile? = nil) {
        self.library = library
        let usable = setup.flatMap { s in s.settings.problems.isEmpty && (try? library.setup(for: s)) != nil && (try? library.profile(s.name)) != nil ? s : nil }
        table = Table(plates: [Plate(id: 1, scene: Scene(profile: usable ?? (try? library.profile("PLA 0.2")) ?? library.profiles[0]))])
    }

    public var undoTitle: String? { past.last?.title }
    public var redoTitle: String? { future.last?.title }
    public var selected: [Model] { scene.models.filter { scene.selection.contains($0.id) } }

    // MARK: changing things

    /// Does it as one undo step. Nothing changes if it can't be done.
    public func perform(_ action: Action, on ids: [Int]? = nil) throws {
        let ids = try targets(action, ids)
        try step(action.kind.title) { try Self.apply(action, to: ids, in: &$0, self) }
    }

    /// Puts new models on free spots on the bed, as one undo step, and selects them.
    @discardableResult
    public func add(_ new: [(name: String, mesh: Mesh)]) throws -> [Int] { try add(new.map { ModelFile.Content(name: $0.name, mesh: $0.mesh) }) }

    /// The same for models that bring their heads along, and the colors of those heads, by head from 0.
    @discardableResult
    public func add(_ new: [ModelFile.Content], colors: [Int: String] = [:], to plate: Int? = nil) throws -> [Int] {
        guard !new.isEmpty else { return [] }
        let there = plate.flatMap { self.plate($0) }?.scene ?? scene
        guard there.models.count + new.count <= Self.mostModels else { throw Refusal("The bed can hold \(Self.mostModels) models at most.") }
        var ids: [Int] = []
        step(new.count == 1 ? "Add \(new[0].name)" : "Add \(new.count) Models", on: plate) { scene in
            for item in new.map({ $0.fitted(heads: heads.count) }) {
                var m = Model(id: nextID, name: item.name, mesh: item.mesh)
                m.head = item.head; m.paint = item.paint; m.seam = item.seam; m.supportPaint = item.supportPaint
                nextID += 1
                ids.append(m.id)
                scene.models.append(m)
            }
            scene.heads = Self.colored(scene, printer, colors) ?? scene.heads
            // keeps what's already there where it is
            Arrange.place(Set(ids), in: &scene, around: scene.models.map(\.id).filter { !ids.contains($0) }, width: printer.width, depth: printer.depth, gap: gap)
            scene.selection = Set(ids)
        }
        return ids
    }

    /// Puts opened files on the bed, as one undo step. A file with several plates keeps them: the first goes on this plate if it's empty, the others on new ones.
    @discardableResult
    func add(_ files: [ModelFile.Opened], colors: [Int: String], to plate: Int) throws -> [Int] {
        let loose = files.filter { $0.plates.isEmpty }.flatMap(\.models)
        var sheets: [(name: String, models: [ModelFile.Content], bed: SIMD2<Double>)] = []
        for f in files where !f.plates.isEmpty { for i in f.plates.indices { let m = f.models.filter { $0.plate == i }; if !m.isEmpty { sheets.append((f.plates[i], m, f.bed)) } } }
        guard !sheets.isEmpty else { return try add(loose, colors: colors, to: plate) }
        let isFree = loose.isEmpty && self.plate(plate)?.scene.models.isEmpty != false, new = sheets.count - (isFree ? 1 : 0), p = printer
        guard table.plates.count + new <= Self.mostPlates else { throw Refusal("That makes \(table.plates.count + new) plates. \(Self.mostPlates) at most.") }
        guard (sheets.map(\.models.count).max() ?? 0) <= Self.mostModels, (self.plate(plate)?.scene.models.count ?? 0) + loose.count <= Self.mostModels else { throw Refusal("A plate can hold \(Self.mostModels) models at most.") }
        var ids: [Int] = []
        func put(_ new: [ModelFile.Content], in scene: inout Scene, bed: SIMD2<Double>) {
            let old = scene.models.map(\.id), first = scene.models.count
            for item in new.map({ $0.fitted(heads: p.heads) }) {
                var m = Model(id: nextID, name: item.name, mesh: item.mesh)
                m.head = item.head; m.paint = item.paint; m.seam = item.seam; m.supportPaint = item.supportPaint
                nextID += 1; ids.append(m.id)
                scene.models.append(m)
            }
            scene.heads = Self.colored(scene, p, colors) ?? scene.heads
            // where they stood in the file, if that works on this bed
            if old.isEmpty, bed.min() > 0, new.allSatisfy({ $0.spot != nil }) {
                var moved = scene
                for (i, item) in new.enumerated() {
                    let c = moved.models[first + i].bounds.center, to = item.spot! + (SIMD2(p.width, p.depth) - bed) / 2
                    moved.models[first + i].move(by: SIMD3(to.x - c.x, to.y - c.y, 0))
                }
                if moved.models.allSatisfy({ $0.bounds.min.x >= -0.005 && $0.bounds.min.y >= -0.005 && $0.bounds.max.x <= p.width + 0.005 && $0.bounds.max.y <= p.depth + 0.005 }) { scene = moved; return }
            }
            Arrange.place(Set(scene.models.map(\.id)).subtracting(old), in: &scene, around: old, width: p.width, depth: p.depth, gap: gap)
        }
        let count = sheets.reduce(loose.count) { $0 + $1.models.count }
        stepAll("Add \(count) Models") { t in
            let at = t.plates.firstIndex { $0.id == plate } ?? t.open
            if !loose.isEmpty { put(loose, in: &t.plates[at].scene, bed: .zero) }
            for (n, s) in sheets.enumerated() {
                var i = at
                if n > 0 || !isFree { i = t.plates.count; t.plates.append(empty(like: t.plates[at].scene)) }
                if !s.name.isEmpty { t.plates[i].name = s.name }
                put(s.models, in: &t.plates[i].scene, bed: s.bed)
            }
        }
        return ids
    }
    /// The heads with these colors, by head from 0. nil if nothing changes.
    nonisolated static func colored(_ scene: Scene, _ printer: Printer, _ colors: [Int: String]) -> [Head]? {
        let had = heads(scene, printer)
        var all = had
        for (i, c) in colors where all.indices.contains(i) && Head.isColor(c) { all[i].color = c.uppercased() }
        return all == had ? nil : all
    }

    public func select(_ ids: Set<Int>) {
        let known = ids.intersection(scene.models.map(\.id))
        if known != scene.selection { scene.selection = known }
    }

    @discardableResult public func undo() -> String? { travel(&past, &future) }
    @discardableResult public func redo() -> String? { travel(&future, &past) }

    private func travel(_ from: inout [Step], _ to: inout [Step]) -> String? {
        endDrag()
        guard let step = from.popLast() else { return nil }
        var now = table
        now.show(step.other)
        to.append(Step(title: step.title, table: now, other: step.table.plates[step.table.open].id))
        table = step.table
        return step.title
    }

    /// For putting back the bed from last time: no undo step, and nothing to undo before it.
    func replaceWithoutUndo(_ new: Table) {
        endDrag()
        table = new
        past = []; future = []
    }

    /// An empty name, or the one it has, changes nothing.
    public func rename(model id: Int, to name: String) throws {
        guard let i = scene.models.firstIndex(where: { $0.id == id }) else { throw Refusal("There's no model \(id).") }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != scene.models[i].name else { return }
        guard name.count <= 200 else { throw Refusal("A name needs 1 to 200 letters.") }
        step("Rename \(scene.models[i].name)") { $0.models[i].name = name }
    }
    /// Saving under another name isn't a change to the print.
    func rename(profile name: String) { scene.profile.name = name }
    /// A deleted profile, on every plate that used it.
    func rename(profile old: String, to name: String) { for i in table.plates.indices where table.plates[i].scene.profile.name == old { table.plates[i].scene.profile.name = name } }

    /// Changes one plate, the open one unless `plate` says another. Work that took a while uses that, because the user may have opened another one meanwhile.
    func step(_ title: String, on plate: Int? = nil, _ change: (inout Scene) throws -> Void) rethrows {
        try stepAll(title) { t in
            let i = plate.flatMap { p in t.plates.firstIndex { $0.id == p } } ?? t.open
            try change(&t.plates[i].scene)
        }
    }
    /// Changes the plates themselves, or several of them, as one undo step.
    func stepAll(_ title: String, _ change: (inout Table) throws -> Void) rethrows {
        endDrag()
        var new = table
        try change(&new)
        commit(title, new, before: table)
    }

    private func commit(_ title: String, _ new: Table, before: Table) {
        table = new
        guard !new.isSamePrint(as: before) else { return }            // selecting isn't a step, and neither is opening a plate
        // a change on another plate than the open one: undo shows that one
        let changed = new.plates.first { p in before.plates.contains { $0.id == p.id && !$0.isSamePrint(as: p) } }?.id
        var from = before, other = new.plates[new.open].id
        if new.plates.map(\.id) == before.plates.map(\.id), let changed, before.plates[before.open].isSamePrint(as: new.plates[new.open]) { from.show(changed); other = changed }
        past.append(Step(title: title, table: from, other: other))
        if past.count > Self.mostSteps { past.removeFirst() }
        future = []
    }

    // MARK: dragging: many small changes, one undo step

    /// Every `drag` starts over from how things were here, so rounding never adds up.
    public func beginDrag(_ title: String) { endDrag(); dragging = (title, table, scene) }
    /// ⌥-drag: copies of the models, right where they are, picked and ready to move. Copy and move are one undo step.
    @discardableResult public func beginCopyDrag(_ ids: [Int]) -> [Int] {
        endDrag()
        let before = table
        let ids = ids.filter { scene[$0] != nil }
        guard !ids.isEmpty, scene.models.count + ids.count <= Self.mostModels else { beginDrag("Move"); return ids }
        var new: [Int] = []
        for id in ids {
            let m = scene[id]!
            scene.models.append(m.copy(id: nextID, name: m.name))
            new.append(nextID); nextID += 1
        }
        scene.selection = Set(new)
        dragging = ("Copy", before, scene)
        return new
    }

    public func drag(_ action: Action, on ids: [Int]) {
        guard let d = dragging else { return }
        var new = d.start
        guard (try? Self.apply(action, to: ids, in: &new, self)) != nil else { return }
        if new != scene { scene = new }
    }
    /// For the scale handles: times its size at the start, per model and along each axis.
    public func dragScale(_ f: SIMD3<Double>, on ids: [Int]) {
        guard let d = dragging else { return }
        var new = d.start
        for i in new.models.indices where ids.contains(new.models[i].id) { guard (try? new.models[i].stretch(f)) != nil else { return } }
        if new != scene { scene = new }
    }
    /// For the brush: each change goes on top of the last, all one undo step when the drag ends.
    func dragChange(_ change: (inout Scene) -> Void) {
        guard dragging != nil else { return }
        var new = scene
        change(&new)
        if new != scene { scene = new }
    }
    public func endDrag() {
        guard let d = dragging else { return }
        dragging = nil
        commit(d.title, table, before: d.before)
    }
    public func cancelDrag() {
        guard let d = dragging else { return }
        dragging = nil
        table = d.before
    }
    public var isDragging: Bool { dragging != nil }

    /// Shows another plate. Not an undo step.
    public func open(plate id: Int) {
        guard id != table.plates[table.open].id, table.plates.contains(where: { $0.id == id }) else { return }
        endDrag()
        table.show(id)
    }

    // MARK: how each action works

    /// These, or else the selected ones, or the only one. All of them for arranging.
    func targets(_ action: Action? = nil, _ ids: [Int]?) throws -> [Int] {
        if scene.models.isEmpty { throw Refusal("The bed is empty. Add a model first.") }
        if let ids {
            for id in ids where scene[id] == nil {
                throw Refusal("There's no model \(id). On the bed: \(scene.models.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
            }
            if !ids.isEmpty { return Array(Set(ids)).sorted() }
        }
        if action?.kind == .arrange { return scene.models.map(\.id) }
        if !scene.selection.isEmpty { return scene.selection.sorted() }
        if scene.models.count == 1 { return [scene.models[0].id] }
        throw Refusal("Which model? On the bed: \(scene.models.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
    }

    private static func apply(_ action: Action, to ids: [Int], in scene: inout Scene, _ w: Workspace) throws {
        func each(_ change: (inout Model) throws -> Void) throws {
            for i in scene.models.indices where ids.contains(scene.models[i].id) { try change(&scene.models[i]) }
        }
        func number(_ values: Double?..., name: String, in range: ClosedRange<Double>) throws {
            for case let v? in values where !range.contains(v) { throw Refusal("\(name) has to be between \(short(range.lowerBound)) and \(short(range.upperBound)), not \(short(v)).") }
        }
        let box = scene.bounds(of: ids)

        switch action {
        case .move(let x, let y, let z):
            try number(x, y, z, name: "A position", in: -1000...1000)
            let d = SIMD3(x.map { $0 - box.center.x } ?? 0, y.map { $0 - box.center.y } ?? 0, z.map { $0 - box.min.z } ?? 0)
            try each { $0.move(by: d) }
        case .moveBy(let x, let y, let z):
            try number(x, y, z, name: "A distance", in: -1000...1000)
            try each { $0.move(by: SIMD3(x, y, z)) }
        case .turn(let axis, let degrees):
            try number(degrees, name: "An angle", in: -3600...3600)
            try each { $0.reshape(.turn(axis.vector, degrees: degrees) * $0.shape) }
        case .layFlat(let side):
            guard length(side).isFinite, length(side) > 0 else { throw Refusal("That side has no direction.") }
            try each {
                $0.reshape(.turn(from: normalize(side), to: SIMD3(0, 0, -1)) * $0.shape)
                $0.move(by: SIMD3(0, 0, -$0.bounds.min.z))
            }
        case .scale(let x, let y, let z):
            try number(x, y, z, name: "A scale", in: 0.001...1000)
            try each { m in
                let now = m.scale
                try m.stretch(SIMD3((x ?? now.x) / now.x, (y ?? now.y) / now.y, (z ?? now.z) / now.z))
            }
        case .resize(let x, let y, let z, let proportional):
            let wanted = [x, y, z]
            guard wanted.contains(where: { $0 != nil }) else { throw Refusal("Say at least one size.") }
            try number(x, y, z, name: "A size", in: 0.01...5000)
            try each { m in
                let size = [m.size.x, m.size.y, m.size.z]
                for a in 0..<3 where wanted[a] != nil && size[a] <= 0 { throw Refusal("\(m.name) is flat along \(Axis(rawValue: a)!.name), so it can't be resized that way.") }
                let factors = (0..<3).map { a in wanted[a].map { $0 / size[a] } }
                let given = factors.compactMap { $0 }
                if proportional && given.count > 1 && given.max()! / given.min()! > 1.001 {
                    throw Refusal("Those sizes don't fit together in the same proportions. Give one size, or turn proportions off.")
                }
                let rest = proportional ? given[0] : 1
                try m.stretch(SIMD3(factors[0] ?? rest, factors[1] ?? rest, factors[2] ?? rest))
            }
        case .mirror(let axis):
            var f = SIMD3<Double>(repeating: 1); f[axis.rawValue] = -1
            try each { $0.reshape(simd_double3x3(diagonal: f) * $0.shape) }
        case .resetRotation:
            try each { m in m.reshape(m.plainTurn.inverse * m.shape) }
        case .resetScale:
            try each { $0.reshape($0.turn) }
        case .center:
            let d = SIMD3(w.printer.width / 2 - box.center.x, w.printer.depth / 2 - box.center.y, 0)
            try each { $0.move(by: d) }
        case .dropToBed:
            try each { $0.move(by: SIMD3(0, 0, -$0.bounds.min.z)) }
        case .arrange:
            let rest = scene.models.map(\.id).filter { !ids.contains($0) }
            Arrange.place(Set(ids), in: &scene, around: rest, width: w.printer.width, depth: w.printer.depth, gap: w.gap)
        case .duplicate(let count):
            guard 1...50 ~= count else { throw Refusal("Between 1 and 50 copies at a time, not \(count).") }
            guard scene.models.count + ids.count * count <= mostModels else { throw Refusal("The bed can hold \(mostModels) models at most.") }
            var new: Set<Int> = []
            let rest = scene.models.map(\.id)
            for _ in 0..<count {
                for id in ids {
                    let m = scene[id]!
                    scene.models.append(m.copy(id: w.nextID, name: m.name))
                    new.insert(w.nextID)
                    w.nextID += 1
                }
            }
            Arrange.place(new, in: &scene, around: rest, width: w.printer.width, depth: w.printer.depth, gap: w.gap)
            scene.selection = new
        case .remove:
            scene.models.removeAll { ids.contains($0.id) }
            scene.selection.subtract(ids)
        }
    }
}

private extension Model {
    mutating func stretch(_ f: SIMD3<Double>) throws {
        let new = size * f
        guard new.max() <= 5000 else { throw Refusal("That would make \(name) \(short(new.max())) mm big. The most is 5000 mm.") }
        guard new.max() >= 0.01 else { throw Refusal("That would make \(name) too small to see.") }
        reshape(simd_double3x3(diagonal: f) * shape)
    }
}

/// 12.5, not 12.50000001
public func short(_ v: Double, digits: Int = 2) -> String {
    var s = String(format: "%.\(digits)f", v)
    if s.contains(".") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
    return s == "-0" ? "0" : s
}
