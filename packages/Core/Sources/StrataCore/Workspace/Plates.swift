import EngineKit
import Foundation

/// One bed full of models, with its own profile, heads and layer changes. The printer is the same for all of them.
public struct Plate: Sendable, Equatable, Identifiable {
    /// Stays the same when plates are moved around.
    public let id: Int
    /// What the user called it. Empty for "Plate 2".
    public internal(set) var name = ""
    public internal(set) var scene: Scene

    /// The same, apart from what's selected.
    func isSamePrint(as o: Plate) -> Bool {
        let a = scene, b = o.scene
        return id == o.id && name == o.name && a.models == b.models && a.profile == b.profile && a.pauses == b.pauses && a.ranges == b.ranges && a.heads == b.heads && a.calibration == b.calibration
    }
}

/// All the plates, and which one is open, from 0.
struct Table: Sendable, Equatable {
    var plates: [Plate], open = 0
    mutating func show(_ id: Int) { open = plates.firstIndex { $0.id == id } ?? min(open, plates.count - 1) }
    func isSamePrint(as o: Table) -> Bool { plates.count == o.plates.count && zip(plates, o.plates).allSatisfy { $0.isSamePrint(as: $1) } }
}

extension Workspace {
    public nonisolated static let mostPlates = 36

    public var plates: [Plate] { table.plates }
    /// The open one.
    public var plate: Plate { table.plates[table.open] }
    public func plate(_ id: Int) -> Plate? { table.plates.first { $0.id == id } }
    public func plate(holding model: Int) -> Plate? { table.plates.first { $0.scene[model] != nil } }
    /// Where it stands, from 1.
    public func number(of plate: Int) -> Int { (table.plates.firstIndex { $0.id == plate } ?? 0) + 1 }
    public func title(of plate: Int) -> String { self.plate(plate).flatMap { $0.name.isEmpty ? nil : $0.name } ?? "Plate \(number(of: plate))" }
    /// A model on any plate.
    public func model(_ id: Int) -> Model? { table.plates.lazy.compactMap { $0.scene[id] }.first }

    private func known(_ id: Int) throws -> Int {
        guard let i = table.plates.firstIndex(where: { $0.id == id }) else { throw Refusal("That plate is gone.") }
        return i
    }
    private func room(for n: Int = 1) throws { guard table.plates.count + n <= Self.mostPlates else { throw Refusal("\(Self.mostPlates) plates at most.") } }
    /// An empty plate that prints the way another one does.
    private func empty(like s: Scene) -> Plate {
        defer { nextPlate += 1 }
        var new = Scene(profile: s.profile)
        new.heads = s.heads
        return Plate(id: nextPlate, scene: new)
    }

    /// An empty plate after the last one, with the profile and heads of the open one. Opens it.
    @discardableResult public func addPlate(name: String = "") throws -> Int {
        try room()
        var new = empty(like: scene)
        new.name = try Self.clean(name)
        stepAll("Add Plate") { $0.plates.append(new); $0.open = $0.plates.count - 1 }
        return new.id
    }

    /// The same again, right after it. Opens the copy.
    @discardableResult public func duplicatePlate(_ id: Int) throws -> Int {
        try room()
        let i = try known(id)
        var new = Plate(id: nextPlate, name: table.plates[i].name.isEmpty ? "" : "\(table.plates[i].name) copy", scene: table.plates[i].scene)
        nextPlate += 1
        new.scene.models = new.scene.models.map { m in defer { nextID += 1 }; return m.copy(id: nextID, name: m.name) }
        new.scene.selection = []
        stepAll("Duplicate Plate") { $0.plates.insert(new, at: i + 1); $0.open = i + 1 }
        return new.id
    }

    /// With everything on it.
    public func removePlate(_ id: Int) throws {
        let i = try known(id)
        guard table.plates.count > 1 else { throw Refusal("This is the only plate.") }
        stepAll("Delete \(title(of: id))") { t in
            t.plates.remove(at: i)
            if t.open > i || t.open == t.plates.count { t.open -= 1 }
        }
    }

    private static func clean(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 60 else { throw Refusal("A plate's name has 60 letters at most.") }
        return name
    }
    /// An empty name goes back to its number.
    public func renamePlate(_ id: Int, to name: String) throws {
        let i = try known(id), name = try Self.clean(name)
        stepAll("Rename \(title(of: id))") { $0.plates[i].name = name }
    }

    /// `position`: where it goes, from 1.
    public func movePlate(_ id: Int, to position: Int) throws {
        let i = try known(id)
        guard 1...table.plates.count ~= position else { throw Refusal("The position has to be between 1 and \(table.plates.count).") }
        stepAll("Move \(title(of: id))") { t in
            let shown = t.plates[t.open].id
            t.plates.insert(t.plates.remove(at: i), at: position - 1)
            t.show(shown)
        }
    }

    /// Moves models to free spots on another plate, or on a new one. The open plate stays open. They keep their head, but print with that plate's filaments and settings.
    @discardableResult public func moveModels(_ ids: [Int], to target: Int? = nil) throws -> Int {
        let ids = Set(ids)
        guard let first = ids.first else { throw Refusal("Pick a model first.") }
        guard let from = plate(holding: first) else { throw Refusal("There's no model \(first).") }
        if let stray = ids.first(where: { from.scene[$0] == nil }) { throw Refusal(model(stray) == nil ? "There's no model \(stray)." : "Those models are on different plates. Move them from one plate at a time.") }
        guard target != from.id else { throw Refusal("They're on \(title(of: from.id)) already.") }
        let p = printer, there: Plate
        if let target { there = table.plates[try known(target)] } else { try room(); there = empty(like: from.scene) }
        guard there.scene.models.count + ids.count <= Self.mostModels else { throw Refusal("A plate can hold \(Self.mostModels) models at most.") }
        stepAll(ids.count == 1 ? "Move \(from.scene[first]!.name) to Another Plate" : "Move \(ids.count) Models to Another Plate") { t in
            if target == nil { t.plates.append(there) }
            let a = t.plates.firstIndex { $0.id == from.id }!, b = t.plates.firstIndex { $0.id == there.id }!
            // through a copy, because two plates of one list can't change at once
            var source = t.plates[a].scene
            Self.hand(ids, from: &source, to: &t.plates[b].scene, p, gap)
            t.plates[a].scene = source
        }
        return there.id
    }

    nonisolated private static func hand(_ ids: Set<Int>, from: inout Scene, to: inout Scene, _ p: Printer, _ gap: Double) {
        let rest = to.models.map(\.id)
        to.models += from.models.filter { ids.contains($0.id) }
        from.models.removeAll { ids.contains($0.id) }
        from.selection.subtract(ids)
        Arrange.place(ids, in: &to, around: rest, width: p.width, depth: p.depth, gap: gap)
        to.selection = ids
    }

    /// The models that stand outside this bed but would fit on an empty one.
    nonisolated static func leftOver(_ scene: Scene, _ p: Printer) -> Set<Int> {
        let e = 0.005
        return Set(scene.models.filter { m in
            let b = m.bounds
            return (b.min.x < -e || b.min.y < -e || b.max.x > p.width + e || b.max.y > p.depth + e) && m.size.x <= p.width && m.size.y <= p.depth
        }.map(\.id))
    }
    public var leftOver: Set<Int> { Self.leftOver(scene, printer) }

    /// Models outside the bed go to free spots on it, and the rest to as many new plates as they need. What's on the bed stays where it is, and
    /// so does what's bigger than the bed. Gives the new plates.
    @discardableResult public func spread() throws -> [Int] {
        let p = printer, gap = gap
        guard !Self.leftOver(scene, p).isEmpty else { throw Refusal("Everything that fits the bed is on it already.") }
        var new: [Int] = []
        stepAll("Spread over Plates") { t in
            let first = t.open
            var left = Self.leftOver(t.plates[first].scene, p)
            Arrange.place(left, in: &t.plates[first].scene, around: t.plates[first].scene.models.map(\.id).filter { !left.contains($0) }, width: p.width, depth: p.depth, gap: gap)
            left = Self.leftOver(t.plates[first].scene, p)
            var from = first
            while !left.isEmpty && t.plates.count < Self.mostPlates {
                t.plates.append(empty(like: t.plates[first].scene))
                let to = t.plates.count - 1
                // through a copy, because two plates of one list can't change at once
                var source = t.plates[from].scene
                Self.hand(left, from: &source, to: &t.plates[to].scene, p, gap)
                t.plates[from].scene = source
                new.append(t.plates[to].id)
                from = to
                left = Self.leftOver(t.plates[to].scene, p)
            }
            for i in t.plates.indices where new.contains(t.plates[i].id) { t.plates[i].scene.selection = [] }
        }
        return new
    }
}
