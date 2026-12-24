import EngineKit
import Foundation
import simd

/// Copies of models that Strata keeps itself: for the recent files, which open without the original, and for the bed as it was when
/// Strata last closed. Each mesh is kept once, under its id, in a plain binary file that loads in milliseconds.
public final class Kept: @unchecked Sendable {
    public struct Recent: Codable, Sendable, Equatable, Identifiable {
        public var name: String
        /// Where it was opened from. May be gone by now.
        public var path: String
        public var opened: Date
        public var parts: [Part]
        /// The filaments' colors that came with it, by head from 0.
        var colors: [Int: String]?
        /// The names of its plates and how big that bed was, if it has several.
        var plates: [String]?, bed: [Double]?
        /// A project: it opens from its file, because the copies only have its models.
        public var isProject: Bool?
        public var id: String { path }
        public struct Part: Codable, Sendable, Equatable {
            public var name: String, mesh: UUID, triangles: Int
            var head: Int?
            /// Its painting, as how many triangles in a row, then with what, and so on.
            var paint: [Int]?, seam: [Int]?, supportPaint: [Int]?
            var plate: Int?, spot: [Double]?
        }
        public var triangles: Int { parts.reduce(0) { $0 + $1.triangles } }
    }

    /// The bed as it was.
    public struct Bed: Codable, Sendable, Equatable {
        public struct Item: Codable, Sendable, Equatable {
            var name: String, mesh: UUID
            /// The model's turn and stretch, column by column, then its middle.
            var shape: [Double], middle: [Double]
            var blockers: [Placement]
            var enforcers: [Placement]?
            var settings: PrintSettings?
            var head: Int?
            var paint: Data?, seam: Data?, supportPaint: Data?
        }
        var models: [Item] = []
        var pauses: [Pause] = []
        var ranges: [LayerRange] = []
        var heads: [Head]?
        var calibration: Calibration?
        // Only with several plates. The open one is out here, where an older Strata finds it too, and the others are around it.
        var name: String?
        var profile: Profile?
        var before: [Bed]?, after: [Bed]?
        var meshes: [UUID] { models.map(\.mesh) + ((before ?? []) + (after ?? [])).flatMap(\.meshes) }
    }

    public static let mostRecents = 20
    private let folder: URL
    private let queue = DispatchQueue(label: "Strata kept files", qos: .utility)
    private let lock = NSLock()
    private var recentList: [Recent]
    private var testList: [Calibration]

    public init(folder: URL = Home.folder) {
        self.folder = folder
        recentList = (try? JSONDecoder.dated.decode([Recent].self, from: Data(contentsOf: folder.appending(path: "recent.json")))) ?? []
        testList = ((try? JSONDecoder().decode([Calibration].self, from: Data(contentsOf: folder.appending(path: "tests.json")))) ?? []).filter { $0.values.count >= 3 }
    }

    private var meshes: URL { folder.appending(path: "models") }
    private func file(_ id: UUID) -> URL { meshes.appending(path: id.uuidString + ".mesh") }

    // MARK: recent files

    public var recents: [Recent] { lock.withLock { recentList } }

    /// Puts a file at the top of the list. Its copy is written in the background.
    public func remember(_ url: URL, _ opened: ModelFile.Opened) {
        let parts = opened.models
        guard !parts.isEmpty else { return }
        var r = Recent(name: url.lastPathComponent, path: url.path, opened: Date(), parts: parts.map { Recent.Part(name: $0.name, mesh: $0.mesh.id, triangles: $0.mesh.triangleCount, head: $0.head == 0 ? nil : $0.head, paint: $0.paint.map(Self.packed), seam: $0.seam.map(Self.packed), supportPaint: $0.supportPaint.map(Self.packed), plate: $0.plate == 0 ? nil : $0.plate, spot: $0.spot.map { [$0.x, $0.y] }) },
                       colors: opened.colors.isEmpty ? nil : opened.colors)
        if !opened.plates.isEmpty { r.plates = opened.plates; r.bed = [opened.bed.x, opened.bed.y] }
        if opened.project != nil { r.isProject = true }
        lock.withLock {
            recentList.removeAll { $0.path == r.path }
            recentList.insert(r, at: 0)
            if recentList.count > Self.mostRecents { recentList.removeLast(recentList.count - Self.mostRecents) }
        }
        let list = recents, meshes = parts.map(\.mesh)
        queue.async { [self] in
            for m in meshes { write(m) }
            save(list, "recent.json")
            sweep()
        }
    }

    /// The models of a recent file, from Strata's own copy.
    public func open(_ r: Recent) throws -> ModelFile.Opened {
        queue.sync {}                      // a copy that's still being written
        var opened = ModelFile.Opened(file: r.name, models: try r.parts.map { p in
            guard let m = read(p.mesh) else { throw Refusal("Strata's copy of \(r.name) is gone. Open the file itself.") }
            var c = ModelFile.Content(name: p.name, mesh: m, head: min(max(p.head ?? 0, 0), 63), paint: p.paint.flatMap { Self.unpacked($0, count: m.triangleCount) })
            c.seam = p.seam.flatMap { Self.unpacked($0, count: m.triangleCount) }; c.supportPaint = p.supportPaint.flatMap { Self.unpacked($0, count: m.triangleCount) }
            if let all = r.plates { c.plate = min(max(p.plate ?? 0, 0), max(0, all.count - 1)); if let s = p.spot, s.count == 2 { c.spot = SIMD2(s[0], s[1]) } }
            return c
        }, colors: r.colors ?? [:])
        if let all = r.plates, let b = r.bed, b.count == 2 { opened.plates = all; opened.bed = SIMD2(b[0], b[1]) }
        return opened
    }

    private static func packed(_ paint: [UInt8]) -> [Int] {
        var out: [Int] = []
        for v in paint { if out.last == Int(v) { out[out.count - 2] += 1 } else { out += [1, Int(v)] } }
        return out
    }
    private static func unpacked(_ runs: [Int], count: Int) -> [UInt8]? {
        var out: [UInt8] = []
        for i in stride(from: 0, to: runs.count - 1, by: 2) {
            guard runs[i] > 0, runs[i] <= count - out.count, 0...64 ~= runs[i + 1] else { return nil }
            out += Array(repeating: UInt8(runs[i + 1]), count: runs[i])
        }
        return out.count == count ? out : nil
    }

    public func forget(_ path: String) {
        lock.withLock { recentList.removeAll { $0.path == path } }
        let list = recents
        queue.async { [self] in save(list, "recent.json"); sweep() }
    }

    /// Empties the list. The copies go too, except those of models on the bed. Doesn't return until it's done.
    public func forgetAll() {
        lock.withLock { recentList = [] }
        queue.sync { save([Recent](), "recent.json"); sweep() }
    }

    public func rename(_ path: String, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else { throw Refusal("A name needs 1 to 200 letters.") }
        try lock.withLock {
            guard let i = recentList.firstIndex(where: { $0.path == path }) else { throw Refusal("That isn't in the recent files.") }
            recentList[i].name = name
        }
        let list = recents
        queue.async { [self] in save(list, "recent.json") }
    }

    // MARK: tests

    /// The last test of each kind, for reading the result when the print is done, even if the bed has changed since.
    public var tests: [Calibration] { lock.withLock { testList } }
    public func test(_ kind: Calibration.Kind) -> Calibration? { tests.first { $0.kind == kind } }
    public func remember(_ c: Calibration) {
        let list = lock.withLock { testList.removeAll { $0.kind == c.kind }; testList.insert(c, at: 0); return testList }
        queue.async { [self] in save(list, "tests.json") }
    }

    // MARK: the bed

    private var bedFile: URL { folder.appending(path: "bed.json") }
    private var lastBed: Bed?

    /// Remembers every plate, in the background. Nothing is written if nothing changed.
    @MainActor public func keep(_ workspace: Workspace) { keep(workspace.table) }
    func keep(_ table: Table) {
        let several = table.plates.count > 1
        func kept(_ p: Plate) -> Bed { Self.record(p, profile: several) }
        var bed = kept(table.plates[table.open])
        if table.plates.count > 1 { bed.before = table.plates[..<table.open].map(kept); bed.after = table.plates[(table.open + 1)...].map(kept) }
        let meshes = table.plates.flatMap { $0.scene.models.map(\.mesh) }
        queue.async { [self, bed] in
            guard bed != lastBed else { return }
            for m in meshes { write(m) }
            save(bed, "bed.json")
            lastBed = bed
            sweep()
        }
    }

    /// The bed as it was, with the models whose copies are still there.
    typealias KeptModel = (name: String, mesh: Mesh, shape: simd_double3x3, middle: SIMD3<Double>, blockers: [Blocker], enforcers: [Blocker], settings: PrintSettings,
                           head: Int, paint: [UInt8]?, seam: [UInt8]?, supportPaint: [UInt8]?)
    typealias KeptPlate = (name: String, profile: Profile?, models: [KeptModel], pauses: [Pause], ranges: [LayerRange], heads: [Head], calibration: Calibration?)
    func bed() -> (plates: [KeptPlate], open: Int)? {
        guard let bed = try? JSONDecoder().decode(Bed.self, from: Data(contentsOf: bedFile)) else { return nil }
        queue.sync { lastBed = bed }
        // copies of a model share one mesh
        var meshes: [UUID: Mesh] = [:]
        func mesh(_ id: UUID) -> Mesh? { if let m = meshes[id] { return m }; meshes[id] = read(id); return meshes[id] }
        func plate(_ bed: Bed) -> KeptPlate { Self.plate(bed, mesh: mesh) }
        let before = (bed.before ?? []).prefix(Workspace.mostPlates - 1), after = (bed.after ?? []).prefix(Workspace.mostPlates - 1 - before.count)
        return (before.map(plate) + [plate(bed)] + after.map(plate), before.count)
    }

    /// A plate as it's written down, and back.
    static func record(_ p: Plate, profile: Bool) -> Bed {
        let scene = p.scene
        var bed = Bed(models: scene.models.map { m in
            let c = m.shape.columns
            return Bed.Item(name: m.name, mesh: m.mesh.id, shape: [c.0, c.1, c.2].flatMap { [$0.x, $0.y, $0.z] }, middle: [m.middle.x, m.middle.y, m.middle.z], blockers: m.blockers.map(\.inModel),
                            enforcers: m.enforcers.isEmpty ? nil : m.enforcers.map(\.inModel), settings: m.settings.changed.isEmpty ? nil : m.settings,
                            head: m.head == 0 ? nil : m.head, paint: m.paint.map { Data($0) }, seam: m.seam.map { Data($0) }, supportPaint: m.supportPaint.map { Data($0) })
        }, pauses: scene.pauses, ranges: scene.ranges, heads: scene.heads.isEmpty ? nil : scene.heads, calibration: scene.test)
        bed.name = p.name.isEmpty ? nil : p.name
        if profile { bed.profile = scene.profile }
        return bed
    }
    static func plate(_ bed: Bed, mesh: (UUID) -> Mesh?) -> KeptPlate {
        let models = bed.models.compactMap { item -> KeptModel? in
            guard item.shape.count == 9, item.middle.count == 3, let mesh = mesh(item.mesh) else { return nil }
            let s = item.shape
            return (item.name, mesh, simd_double3x3(columns: (SIMD3(s[0], s[1], s[2]), SIMD3(s[3], s[4], s[5]), SIMD3(s[6], s[7], s[8]))),
                    SIMD3(item.middle[0], item.middle[1], item.middle[2]), item.blockers.map(Blocker.init), (item.enforcers ?? []).map(Blocker.init),
                    item.settings.map { PrintSettings($0.changed.filter { Setting.byID[$0.key]?.perModel == true }) } ?? .init(),
                    min(max(item.head ?? 0, 0), 15), item.paint.map { [UInt8]($0) }, item.seam.map { [UInt8]($0) }, item.supportPaint.map { [UInt8]($0) })
        }
        return (String((bed.name ?? "").prefix(60)), bed.profile, models, bed.pauses, bed.ranges, (bed.heads ?? []).filter { Head.isColor($0.color) }.prefix(16).map { $0 }, bed.calibration.flatMap { $0.values.count >= 3 ? $0 : nil })
    }

    /// Waits until everything is written. For tests and quitting.
    public func flush() { queue.sync {} }

    // MARK: files

    private func save(_ value: some Encodable, _ name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]
        try? e.encode(value).write(to: folder.appending(path: name), options: .atomic)
    }

    /// "STRM", the number of corners and of triangle corners, then the corners as floats and the triangles as whole numbers.
    private func write(_ m: Mesh) {
        let url = file(m.id)
        if FileManager.default.fileExists(atPath: url.path) { return }
        try? FileManager.default.createDirectory(at: meshes, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Self.data(m).write(to: url, options: .atomic)
    }
    static func data(_ m: Mesh) -> Data {
        var data = Data("STRM".utf8)
        withUnsafeBytes(of: UInt32(m.vertices.count).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(m.indices.count).littleEndian) { data.append(contentsOf: $0) }
        m.vertices.withUnsafeBytes { data.append(contentsOf: $0) }
        m.indices.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    private func read(_ id: UUID) -> Mesh? {
        (try? Data(contentsOf: file(id), options: .alwaysMapped)).flatMap { Self.mesh($0, id: id) }
    }
    static func mesh(_ data: Data, id: UUID = UUID()) -> Mesh? {
        guard data.count >= 12, data.prefix(4) == Data("STRM".utf8) else { return nil }
        let nv = Int(data.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }), ni = Int(data.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard nv % 3 == 0, ni % 3 == 0, data.count == 12 + nv * 4 + ni * 4 else { return nil }
        var vertices = [Float](repeating: 0, count: nv), indices = [UInt32](repeating: 0, count: ni)
        _ = vertices.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 12..<12 + nv * 4) }
        _ = indices.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 12 + nv * 4..<data.count) }
        guard indices.allSatisfy({ Int($0) < nv / 3 }) else { return nil }
        return Mesh(id: id, vertices: vertices, indices: indices)
    }

    /// Deletes copies that neither the recent files nor the bed use.
    private func sweep() {
        var used = Set(recents.flatMap { $0.parts.map(\.mesh) })
        used.formUnion(lastBed?.meshes ?? [])
        if lastBed == nil, let bed = try? JSONDecoder().decode(Bed.self, from: Data(contentsOf: bedFile)) { used.formUnion(bed.meshes) }
        guard let files = try? FileManager.default.contentsOfDirectory(at: meshes, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "mesh" {
            if let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !used.contains(id) { try? FileManager.default.removeItem(at: f) }
        }
    }
}

extension JSONDecoder {
    static var dated: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

extension Workspace {
    /// Puts back the plates from last time. Nothing to undo.
    public func restore(_ kept: Kept) {
        guard let (plates, open) = kept.bed(), plates.count > 1 || !plates[0].models.isEmpty || !plates[0].pauses.isEmpty || !plates[0].ranges.isEmpty else { return }
        let printer = printer
        nextPlate = 1
        // the open plate's profile is in the preferences, like with a single plate
        let new = plates.enumerated().map { i, p in
            var profile = i == open ? nil : p.profile
            profile?.printer = scene.profile.printer
            if let p = profile, !p.settings.problems.isEmpty || (try? library.setup(for: p)) == nil || (try? library.profile(p.name)) == nil { profile = nil }
            return made(p, profile: profile ?? scene.profile, printer)
        }
        replaceWithoutUndo(Table(plates: new, open: open))
    }

    /// A plate from its record, with new numbers for it and its models.
    func made(_ kept: Kept.KeptPlate, profile: Profile, _ printer: Printer) -> Plate {
        var scene = Scene(profile: profile)
        scene.models = kept.models.prefix(Self.mostModels).map { item in
            defer { nextID += 1 }
            return Model(id: nextID, name: item.name, mesh: item.mesh, shape: item.shape, middle: item.middle, blockers: item.blockers,
                         enforcers: item.enforcers, settings: item.settings, head: item.head, paint: item.paint, seam: item.seam, supportPaint: item.supportPaint)
        }
        scene.pauses = kept.pauses; scene.ranges = kept.ranges; scene.heads = kept.heads; scene.calibration = kept.calibration
        Self.fit(&scene, heads: printer.heads)
        defer { nextPlate += 1 }
        return Plate(id: nextPlate, name: kept.name, scene: scene)
    }
}
