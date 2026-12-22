import EngineKit
import Foundation

/// Pretends to slice: every object becomes a stack of rectangles the size of its box. Quick and always the same, for tests and for
/// working on the app without the real engine. Not printable.
public actor FakeEngine: SlicingEngine {
    private let layerTime: Duration
    private var canceled: Set<UUID> = []
    private var active: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private let announced = Jobs()

    /// - layerTime: makes slicing slower, to test progress and cancel.
    public init(layerTime: Duration = .zero) { self.layerTime = layerTime }

    public static let capabilities = EngineCapabilities(name: "Fake", version: "1", settings: Set(Setting.all.map(\.id)), features: [.pauses, .heads])

    public func capabilities() -> EngineCapabilities { Self.capabilities }

    public func validate(_ job: SliceJob) throws -> [PrintWarning] {
        if !job.problems.isEmpty { throw EngineError.invalidJob(job.problems) }
        return []
    }

    public nonisolated func slice(_ job: SliceJob) -> AsyncThrowingStream<SliceEvent, Error> {
        announced.add(job.id)
        return AsyncThrowingStream { stream in
            Task {
                do { stream.yield(.finished(try await run(job) { stream.yield(.progress($0)) })); stream.finish() }
                catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { if case .cancelled = $0 { Task { await self.cancel(job.id) } } }
        }
    }

    public func cancel(_ id: UUID) async {
        guard announced.has(id) else { return }
        canceled.insert(id)
        if active[id] != nil { await withCheckedContinuation { active[id]?.append($0) } }
    }

    private func run(_ job: SliceJob, progress: (SliceProgress) -> Void) async throws -> SliceResult {
        active[job.id] = []
        defer {
            announced.remove(job.id)
            canceled.remove(job.id)
            active.removeValue(forKey: job.id)?.forEach { $0.resume() }
        }
        _ = try validate(job)
        progress(SliceProgress(stage: .preparing, fraction: 0))

        let first = job.settings.number("firstLayerHeight"), step = job.settings.number("layerHeight")
        let boxes = job.objects.map { $0.placement.bounds(of: $0.mesh) }, heads = job.objects.map(\.head)
        let top = boxes.map(\.max.z).max()!
        let layerCount = 1 + max(0, Int(((top - first) / step - 1e-6).rounded(.up)))
        let width = 0.45, m = job.material, p = job.printer
        let filamentArea = Double.pi * p.filamentDiameter * p.filamentDiameter / 4

        func fill(_ line: String, layer: Int = 0, z: Double = 0, tool: Int = 0, previous: Int = 0) -> String {
            let values: [String: Double] = ["tool": Double(tool), "previous_tool": Double(previous), "first_tool": Double(heads.min() ?? 0),"temp": m.temp, "bed_temp": m.bedTemp, "first_layer_temp": m.firstLayerTemp, "first_layer_bed_temp": m.firstLayerBedTemp,
                                            "chamber_temp": job.materials.map { min($0.chamberTemp ?? 0, p.maxChamberTemp) }.max() ?? 0,
                                            "layer": Double(layer), "layers": Double(layerCount), "z": z, "end_z": min(p.height, first + Double(layerCount - 1) * step + 10)]
            return line.replacing(/\{(\w+)\}/) { "\(SettingValue.number(values[String($0.output.1)]!))" }
        }

        var code = p.startGcode.map { fill($0) }, points: [PathPoint] = [], layers: [Layer] = []
        var length = 0.0, time = 0.0, each = Array(repeating: 0.0, count: job.materials.count), head = heads.min() ?? 0, pauses = job.pauses.sorted { $0.z < $1.z }[...]
        for n in 0..<layerCount {
            if layerTime > .zero { try? await Task.sleep(for: layerTime) } else { await Task.yield() }
            if canceled.contains(job.id) { throw EngineError.canceled }
            let height = n == 0 ? first : step, z = first + Double(n) * step
            let from = points.count
            while let pause = pauses.first, pause.z < z - 1e-6 { pauses.removeFirst(); code += (pause.message.isEmpty ? [] : ["M117 \(pause.message)"]) + (pause.kind == .pause ? p.pauseGcode : p.filamentGcode).map { fill($0) } }
            code += p.layerGcode.map { fill($0, layer: n + 1, z: z) }
            let outline = boxes.filter { $0.max.z > z - height + 1e-6 && $0.min.z < z }.reduce(0) { $0 + 2 * ($1.size.x + $1.size.y - 2 * width) }
            let speed = min(job.settings.number(n == 0 ? "firstLayerSpeed" : "outerWallSpeed"), m.minLayerTime > 0 ? outline / m.minLayerTime : .infinity)
            let fan = n < m.fanOffLayers ? 0 : m.fan
            code.append("M106 S\(Int((fan * 2.55).rounded()))")
            for (box, h) in zip(boxes, heads) where box.max.z > z - height + 1e-6 && box.min.z < z {
                if h != head {
                    code += p.headGcode.map { fill($0, tool: h, previous: head) } + ["T\(h)", "M109 S\(SettingValue.number(job.materials[h].temp)) T\(h)"]
                    head = h
                }
                let width = p.nozzle(head: h) * 1.125, i = width / 2, e = width * height / filamentArea
                let corners = [(box.min.x + i, box.min.y + i), (box.max.x - i, box.min.y + i), (box.max.x - i, box.max.y - i), (box.min.x + i, box.max.y - i), (box.min.x + i, box.min.y + i)]
                for (k, c) in corners.enumerated() {
                    let d = k == 0 ? 0 : hypot(c.0 - corners[k - 1].0, c.1 - corners[k - 1].1)
                    points.append(PathPoint(x: Float(c.0), y: Float(c.1), z: Float(z), width: UInt16(width * 1000), height: UInt16((height * 1000).rounded()),
                                            feature: k == 0 ? .travel : .outerWall, flags: k == 0 ? 0 : PathPoint.extrudes, tool: UInt8(h), fan: UInt8(fan), speed: UInt16(speed * 10)))
                    code.append(String(format: k == 0 ? "G1 X%.3f Y%.3f Z%.3f" : "G1 X%.3f Y%.3f E%.5f", c.0, c.1, k == 0 ? z : d * e))
                    length += d * e
                    each[h] += d * e
                    time += d / speed
                }
            }
            layers.append(Layer(z: z, height: height, firstPoint: from, pointCount: points.count - from, time: time - layers.reduce(0) { $0 + $1.time }))
            progress(SliceProgress(stage: .slicing, fraction: Double(n + 1) / Double(layerCount)))
        }
        code += p.endGcode.map { fill($0) }
        code += job.settings.complete.sorted { $0.key < $1.key }.map { "; \($0.key) = \($0.value)" }

        let file = GCodeFile(temporary: FileManager.default.temporaryDirectory.appending(path: "strata-fake-\(UUID().uuidString).gcode"))
        try code.joined(separator: "\n").appending("\n").write(to: file.url, atomically: false, encoding: .utf8)
        let name = SharedMemory.uniqueName(), bytes = points.count * MemoryLayout<PathPoint>.stride
        let memory = try SharedMemory.create(name: name, byteCount: bytes)
        SharedMemory.unlink(name)
        points.withUnsafeBytes { memory.pointer.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        return SliceResult(gcode: file, path: ToolPath(memory: memory, count: points.count), layers: layers, warnings: [], printTime: time, filamentLength: length,
                           filamentLengths: job.materials.count > 1 ? each : [])
    }
}

private final class Jobs: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<UUID> = []
    func add(_ id: UUID) { _ = lock.withLock { ids.insert(id) } }
    func remove(_ id: UUID) { _ = lock.withLock { ids.remove(id) } }
    func has(_ id: UUID) -> Bool { lock.withLock { ids.contains(id) } }
}
