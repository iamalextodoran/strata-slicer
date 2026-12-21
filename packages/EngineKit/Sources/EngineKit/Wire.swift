import Foundation

/// The messages in PROTOCOL.md.
public enum Wire {
    public static let version = 1

    public struct MeshRef: Codable, Sendable {
        public var id: UUID
        public var memory: String
        public var vertices: Int
        public var triangles: Int
    }
    public struct Placed: Codable, Sendable {
        public var mesh: UUID
        public var placement: Placement
    }
    public struct Object: Codable, Sendable {
        public var id: UUID
        public var name: String
        public var mesh: UUID
        public var placement: Placement
        public var supportBlockers: [Placed]
        public var supportEnforcers: [Placed]
        public var layerRanges: [LayerRange]
        /// Only what's different from the job's.
        public var settings: [String: SettingValue]
    }
    public struct Job: Codable, Sendable {
        public var id: UUID
        public var meshes: [MeshRef]
        public var objects: [Object]
        public var printer: Printer
        public var material: Material
        public var settings: [String: SettingValue]
        public var pauses: [Pause]
        /// Where the results go. Empty when validating.
        public var gcode: String
        public var path: String
    }

    public struct Request: Codable, Sendable {
        public enum Kind: String, Codable, Sendable { case slice, validate, cancel }
        public var type: Kind
        public var job: Job?
        public var id: UUID?
        public init(type: Kind, job: Job? = nil, id: UUID? = nil) { self.type = type; self.job = job; self.id = id }
    }

    public enum StopReason: String, Codable, Sendable { case canceled, refused, failed }

    public struct Reply: Codable, Sendable {
        public enum Kind: String, Codable, Sendable { case ready, progress, done, validated, stopped }
        public var type: Kind
        public var id: UUID?
        public var `protocol`: Int?
        public var capabilities: EngineCapabilities?
        public var stage: SliceProgress.Stage?
        public var fraction: Double?
        public var points: Int?
        public var layers: [Layer]?
        public var warnings: [PrintWarning]?
        public var printTime: Double?
        public var filamentLength: Double?
        public var reason: StopReason?
        public var message: String?
        public init(type: Kind, id: UUID? = nil) { self.type = type; self.id = id }
    }

    /// Puts a job's meshes in shared memory. Keep the returned blocks until the job is over, then unlink their names.
    public static func pack(_ job: SliceJob, gcode: String, path: String) throws -> (Job, [SharedMemory]) {
        var blocks: [SharedMemory] = [], refs: [UUID: MeshRef] = [:]
        func add(_ mesh: Mesh) throws {
            if refs[mesh.id] != nil { return }
            let vertexBytes = mesh.vertices.count * 4, indexBytes = mesh.indices.count * 4
            let block = try SharedMemory.create(name: SharedMemory.uniqueName(), byteCount: vertexBytes + indexBytes)
            blocks.append(block)
            mesh.vertices.withUnsafeBytes { if let p = $0.baseAddress { block.pointer.copyMemory(from: p, byteCount: vertexBytes) } }
            mesh.indices.withUnsafeBytes { if let p = $0.baseAddress { (block.pointer + vertexBytes).copyMemory(from: p, byteCount: indexBytes) } }
            refs[mesh.id] = MeshRef(id: mesh.id, memory: block.name, vertices: mesh.vertexCount, triangles: mesh.triangleCount)
        }
        do {
            for o in job.objects {
                try add(o.mesh)
                for b in o.supportBlockers + o.supportEnforcers { try add(b.mesh) }
            }
        } catch {
            blocks.forEach { SharedMemory.unlink($0.name) }
            throw error
        }
        let objects = job.objects.map { o in
            Object(id: o.id, name: o.name, mesh: o.mesh.id, placement: o.placement,
                   supportBlockers: o.supportBlockers.map { Placed(mesh: $0.mesh.id, placement: $0.placement) },
                   supportEnforcers: o.supportEnforcers.map { Placed(mesh: $0.mesh.id, placement: $0.placement) }, layerRanges: o.layerRanges, settings: o.settings.changed)
        }
        return (Job(id: job.id, meshes: Array(refs.values), objects: objects, printer: job.printer, material: job.material,
                    settings: job.settings.complete, pauses: job.pauses, gcode: gcode, path: path), blocks)
    }

    /// The other way around, for engines written in Swift.
    public static func unpack(_ job: Job) throws -> SliceJob {
        var meshes: [UUID: Mesh] = [:]
        for ref in job.meshes {
            let block = try SharedMemory.open(name: ref.memory, byteCount: ref.vertices * 12 + ref.triangles * 12)
            let v = UnsafeBufferPointer(start: block.pointer.assumingMemoryBound(to: Float.self), count: ref.vertices * 3)
            let i = UnsafeBufferPointer(start: (block.pointer + ref.vertices * 12).assumingMemoryBound(to: UInt32.self), count: ref.triangles * 3)
            meshes[ref.id] = withExtendedLifetime(block) { Mesh(id: ref.id, vertices: Array(v), indices: Array(i)) }
        }
        func mesh(_ id: UUID) throws -> Mesh {
            guard let m = meshes[id] else { throw EngineError.failed("The job mentions a mesh that wasn't sent.") }
            return m
        }
        let objects = try job.objects.map { o in
            PrintObject(id: o.id, name: o.name, mesh: try mesh(o.mesh), placement: o.placement,
                        supportBlockers: try o.supportBlockers.map { PlacedMesh(mesh: try mesh($0.mesh), placement: $0.placement) },
                        supportEnforcers: try o.supportEnforcers.map { PlacedMesh(mesh: try mesh($0.mesh), placement: $0.placement) },
                        layerRanges: o.layerRanges, settings: PrintSettings(o.settings))
        }
        return SliceJob(id: job.id, objects: objects, printer: job.printer, material: job.material, settings: PrintSettings(job.settings), pauses: job.pauses)
    }
}
