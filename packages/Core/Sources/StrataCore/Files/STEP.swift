import EngineKit
import Foundation

/// STEP files, what CAD programs export. The engine turns their curves into triangles, in a process of its own that's gone afterwards.
enum STEP {
    /// More solids than this are one model, so an assembly full of screws doesn't fill the bed.
    static let mostParts = 60

    static func read(_ url: URL, name: String, title: String, engine: URL = EngineLocation.find(), patience: TimeInterval = 300) throws -> [ModelFile.Content] {
        // anything can end in .step: the reader is only asked about files that look right
        let start = (try? FileHandle(forReadingFrom: url)).flatMap { try? $0.read(upToCount: 4096) } ?? Data()
        guard String(decoding: start, as: UTF8.self).contains("ISO-10303-21") else { throw Refusal("\(name) isn't a STEP file.") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "strata-step-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        let p = Process(), done = DispatchSemaphore(value: 0)
        p.executableURL = engine
        p.arguments = ["read-cad", url.path, folder.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { throw Refusal("Couldn't open \(name): the slicing engine isn't there.") }
        guard done.wait(timeout: .now() + patience) == .success else {
            kill(p.processIdentifier, SIGKILL)
            throw Refusal("\(name) took more than \(Int(patience / 60)) minutes to read. Export it with less detail, or as an STL.")
        }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            throw Refusal(p.terminationStatus == 4 && p.terminationReason == .exit ? "\(name) has no solid or surface in it." : "\(name) can't be read. Try exporting it again, or as an STL.")
        }
        let names = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: folder.appending(path: "names.json")))) ?? []
        let parts = try names.enumerated().map { i, n in
            guard let raw = try? Data(contentsOf: folder.appending(path: "\(i).mesh")), let m = Kept.mesh(raw), m.triangleCount > 0, m.vertices.allSatisfy(\.isFinite) else { throw Refusal("\(name) can't be read. Try exporting it again, or as an STL.") }
            return ModelFile.Content(name: n.trimmingCharacters(in: .whitespaces), mesh: m)
        }
        guard parts.count > mostParts else { return parts.count == 1 ? [.init(name: title, mesh: parts[0].mesh)] : parts }
        var vertices: [Float] = [], indices: [UInt32] = []
        for p in parts { let base = UInt32(vertices.count / 3); vertices += p.mesh.vertices; indices += p.mesh.indices.map { $0 + base } }
        return [.init(name: title, mesh: Mesh(vertices: vertices, indices: indices))]
    }
}
