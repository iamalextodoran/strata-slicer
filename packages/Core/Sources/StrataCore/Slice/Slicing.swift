import EngineKit
import Foundation
import Observation

/// Everything that decides what the G-code looks like. Two that are equal give the same print.
public struct PrintKey: Sendable, Equatable {
    struct Item: Sendable, Equatable { var id: Int, mesh: UUID, placement: Placement, blockers: [Blocker], head: Int, paint: [UInt8]?, enforcers: [Blocker], settings: PrintSettings }
    var items: [Item], printer: Printer, material: Material, settings: [String: SettingValue], pauses: [Pause], ranges: [LayerRange], materials: [Material], test: Calibration?
}

/// A finished slice.
public struct Sliced: Sendable, Identifiable {
    public let id = UUID()
    public let key: PrintKey
    public let result: SliceResult
    public let setup: Library.Setup
    /// The models as they were, for the picture on the printer's screen.
    public internal(set) var models: [Model]
    public internal(set) var fileName: String
    /// What the engine said, and what Strata saw in the G-code.
    public let warnings: [String]
    /// How long slicing took, in seconds.
    public let took: Double
    /// One for each head, up to the last one used. The first is `setup.material`.
    public var materials: [Material] = []

    /// Something was printed around the model on the first layer.
    var hasBrim: Bool {
        guard let l = result.layers.first else { return false }
        return result.path.withPoints { p in p[l.firstPoint..<l.firstPoint + l.pointCount].contains { $0.extrudes && $0.feature == Feature.skirtBrim.rawValue } }
    }

    /// What each head used, when more than one printed.
    public struct Filament: Sendable, Equatable { public var head: Int, material: Material, meters: Double, grams: Double }
    public var filaments: [Filament] {
        guard result.filamentLengths.count > 1 else { return [] }
        return result.filamentLengths.enumerated().compactMap { i, mm in
            guard mm > 0, let m = i < materials.count ? materials[i] : nil else { return nil }
            return Filament(head: i, material: m, meters: mm / 1000, grams: m.weight(ofLength: mm, diameter: setup.printer.filamentDiameter))
        }
    }

    public var layers: [Layer] { result.layers }
    public var printTime: Double { result.printTime }
    public var meters: Double { result.filamentLength / 1000 }
    public var grams: Double {
        filaments.isEmpty ? setup.material.weight(ofLength: result.filamentLength, diameter: setup.printer.filamentDiameter) : filaments.reduce(0) { $0 + $1.grams }
    }
    public var bounds: Box { models.reduce(into: .empty) { $0.add($1.bounds.min); $0.add($1.bounds.max) } }
}

/// Slices what's on the bed, one at a time, and knows whether the last one still fits.
@MainActor @Observable
public final class Slicing {
    public private(set) var progress: SliceProgress?
    public private(set) var failure: String?
    public private(set) var last: Sliced?
    /// The engine's settings, once it has been asked. Everything else is hidden.
    public private(set) var supported: Set<String>?

    private let workspace: Workspace
    let engine: any SlicingEngine
    private var running: (id: UUID, task: Task<Sliced, Error>)?

    public init(_ workspace: Workspace, engine: any SlicingEngine) { self.workspace = workspace; self.engine = engine }

    public var isRunning: Bool { running != nil }
    /// The last slice is what would come out now.
    public var isCurrent: Bool { last.map { $0.key == key } ?? false }

    /// A renamed model prints the same, so the slice stays, but its file gets the new name.
    public func followNames() {
        guard let l = last, isCurrent, l.models.map(\.name) != workspace.scene.models.map(\.name), let job = try? workspace.job() else { return }
        last?.models = workspace.scene.models
        last?.fileName = job.suggestedFileName
    }

    private var key: PrintKey {
        let s = workspace.setup
        let scene = workspace.scene
        return PrintKey(items: scene.models.map { .init(id: $0.id, mesh: $0.mesh.id, placement: $0.placement, blockers: $0.blockers, head: $0.head, paint: $0.paint, enforcers: $0.enforcers, settings: $0.settings) },
                        printer: s.printer, material: s.material, settings: s.settings.complete, pauses: scene.pauses, ranges: scene.ranges,
                        materials: Workspace.materials(scene.models, scene, workspace.library), test: scene.test)
    }

    /// Starts over with what's on the bed now. One that's still running is stopped.
    @discardableResult
    public func start() -> Task<Sliced, Error> {
        let before = running, id = UUID(), key = key, models = workspace.scene.models, setup = workspace.setup, begin = ContinuousClock.now
        let job = Result { try workspace.job() }
        failure = nil
        progress = SliceProgress(stage: .preparing, fraction: 0)
        before?.task.cancel()
        let task = Task { [engine] () throws -> Sliced in
            defer { if self.running?.id == id { self.running = nil; self.progress = nil } }
            do {
                _ = try? await before?.task.value
                try Task.checkCancellation()
                let job = try job.get()
                let result = try await Self.slice(job, engine) { p in if self.running?.id == id { self.progress = p } }
                let check = try await Self.check(result.gcode.url, setup.printer)
                guard check.dangers.isEmpty else { throw EngineError.refused(check.dangers.joined(separator: "\n")) }
                try Task.checkCancellation()
                let took = ContinuousClock.now - begin
                var warnings: [String] = []
                for w in result.warnings.map(\.message) + check.warnings where !warnings.contains(w) { warnings.append(w) }
                var done = Sliced(key: key, result: result, setup: setup, models: models, fileName: job.suggestedFileName, warnings: warnings,
                                  took: Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18)
                done.materials = job.materials
                if self.running?.id == id { self.last = done }
                if self.supported == nil { self.supported = (try? await engine.capabilities())?.settings }
                return done
            } catch {
                let stopped = error is CancellationError || error as? EngineError == .canceled
                if !stopped, self.running?.id == id { self.failure = error.localizedDescription }
                throw stopped ? EngineError.canceled : error
            }
        }
        running = (id, task)
        return task
    }

    private static func slice(_ job: SliceJob, _ engine: any SlicingEngine, progress: @MainActor (SliceProgress) -> Void) async throws -> SliceResult {
        for try await event in engine.slice(job) {
            switch event {
            case .progress(let p): progress(p)
            case .finished(let r): return r
            }
        }
        throw EngineError.canceled
    }
    @concurrent static func check(_ file: URL, _ printer: Printer) async throws -> GCodeCheck.Report { try GCodeCheck.scan(file, printer) }

    public func cancel() { running?.task.cancel() }
    /// Waits until nothing is running, at most this long. Throws when the one who waits is canceled.
    public func wait(_ time: Duration) async throws {
        let end = ContinuousClock.now + time
        while isRunning && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(15)) }
    }

    /// Asks the engine what it can do, so the settings it doesn't have can hide.
    public func askEngine() async { if supported == nil { supported = (try? await engine.capabilities())?.settings } }
    public func dismissFailure() { failure = nil }
    /// Forgets the last slice and frees its memory.
    public func forget() { last = nil }
}
