import EngineKit
import Foundation
import simd

/// All plates in one file: a 3MF that other slicers can open for its models, with what only Strata knows next to them.
public struct Project: Sendable {
    /// The printer it was made for.
    var printer: String
    var plates: [Kept.KeptPlate], open: Int

    private struct Record: Codable {
        var version = 1
        var printer: String, open: Int, plates: [Kept.Bed]
    }
    private static let folder = "Strata/", list = folder + "project.json"

    static func read(_ zip: Zip, name: String) throws -> Project? {
        guard let json = zip.file(list) else { return nil }
        struct Version: Decodable { var version: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: json).version else { throw Refusal("The project part of \(name) is damaged. Only its models can open.") }
        guard version == 1 else { throw Refusal("\(name) was saved by a newer Strata. Only its models can open here: update Strata to open the project.") }
        guard let r = try? JSONDecoder().decode(Record.self, from: json), !r.plates.isEmpty, r.plates.count <= Workspace.mostPlates else { throw Refusal("The project part of \(name) is damaged. Only its models can open.") }
        // new numbers, so a file can't pass its shape off as one that's here already
        var meshes: [UUID: Mesh] = [:]
        for id in Set(r.plates.flatMap(\.meshes)) {
            guard let m = zip.file("\(folder)\(id.uuidString).mesh").flatMap({ Kept.mesh($0) }), m.triangleCount > 0, m.vertices.allSatisfy({ $0.isFinite && abs($0) < 1e6 }) else { throw Refusal("The project part of \(name) is damaged: a model is missing.") }
            meshes[id] = m
        }
        let plates = r.plates.map { bed in
            var p = Kept.plate(bed) { meshes[$0] }
            p.name = p.name.isEmpty ? "" : String(ModelFile.safe(p.name).prefix(60))
            p.models = p.models.filter { m in abs(m.shape.determinant) > 1e-9 && simd_reduce_max(abs(m.middle)) < 1e5 }.map { m in var m = m; m.name = ModelFile.safe(m.name); return m }
            for i in p.pauses.indices { p.pauses[i].message = p.pauses[i].message.isEmpty ? "" : ModelFile.safe(p.pauses[i].message) }
            return p
        }
        return Project(printer: r.printer, plates: plates, open: min(max(r.open, 0), plates.count - 1))
    }

    /// `bed`: how big the printer's is.
    static func write(_ table: Table, printer: String, bed: SIMD2<Double>) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        let record = Record(printer: printer, open: table.open, plates: table.plates.map { Kept.record($0, profile: true) })
        var files = [(name: list, data: try e.encode(record))], there: Set<UUID> = []
        for m in table.plates.flatMap(\.scene.models) where there.insert(m.mesh.id).inserted { files.append(("\(folder)\(m.mesh.id.uuidString).mesh", Kept.data(m.mesh))) }
        return ThreeMF.write(table.plates.map { ($0.name, $0.scene.models) }, bed: bed, more: files)
    }
}

extension Workspace {
    /// What's on all plates now, for a file.
    public struct Snapshot: Sendable { var table: Table, printer: Printer }
    public var snapshot: Snapshot { Snapshot(table: table, printer: printer) }
    /// Nothing on any plate.
    public var isEmpty: Bool { table.plates.allSatisfy { $0.scene.models.isEmpty } }

    /// An empty plate instead of everything, as one undo step. It prints the way the open one does.
    public func startOver() {
        var new = Plate(id: nextPlate, scene: Scene(profile: scene.profile))
        new.scene.heads = scene.heads
        nextPlate += 1
        stepAll("New Project") { $0 = Table(plates: [new]) }
    }

    /// Takes the place of everything that's here, as one undo step. Says what couldn't stay as it was.
    public func open(_ project: Project, name: String) -> [String] {
        var notes: [String] = []
        func note(_ s: String) { if !notes.contains(s) { notes.append(s) } }
        let now = scene.profile, there = try? library.printer(project.printer), printer = there ?? printer
        if there == nil { note("The project is for a printer that isn't here: \(ModelFile.safe(project.printer)). It's on \(printer.name) now.") }
        let new = project.plates.map { p in
            guard var profile = p.profile, profile.settings.problems.isEmpty else { return made(p, profile: now, printer) }
            profile.printer = printer.name
            if let m = try? library.material(profile.material) { profile.material = m.name } else {
                note("The project prints with a material that isn't here: \(ModelFile.safe(profile.material)). It's \(now.material) now.")
                profile.material = now.material; profile.materialChanges = now.materialChanges
            }
            if let same = try? library.profile(profile.name) { profile.name = same.name } else {
                // its settings stay, as changes to one that's here
                let base = library.profiles.first { $0.printer == printer.name } ?? library.profiles[0]
                note("There's no profile called \(ModelFile.safe(profile.name)) here. Its settings are kept as changes to \(base.name).")
                profile.name = base.name
            }
            guard (try? library.setup(for: profile)) != nil else { return made(p, profile: now, printer) }
            return made(p, profile: profile, printer)
        }
        stepAll("Open \(name)") { $0 = Table(plates: new, open: project.open) }
        return notes
    }
}

extension Export {
    /// All plates with their settings, to open again in Strata.
    @concurrent public static func save(project s: Workspace.Snapshot, to file: URL, replace: Bool) async throws {
        try save(try Project.write(s.table, printer: s.printer.name, bed: SIMD2(s.printer.width, s.printer.depth)), to: file, replace: replace)
    }
    /// The models of all plates, for another slicer. Empty plates are left out.
    @concurrent public static func save(models s: Workspace.Snapshot, to file: URL, replace: Bool) async throws {
        let full = s.table.plates.filter { !$0.scene.models.isEmpty }
        guard !full.isEmpty else { throw Refusal("The bed is empty. Add a model first.") }
        try save(ThreeMF.write(full.map { ($0.name, $0.scene.models) }, bed: SIMD2(s.printer.width, s.printer.depth)), to: file, replace: replace)
    }
    private static func save(_ data: Data, to file: URL, replace: Bool) throws {
        guard data.count < 4_000_000_000 else { throw Refusal("These models are too big for one file.") }
        try write(to: file, replace: replace) { try $0.write(contentsOf: data) }
    }
}
