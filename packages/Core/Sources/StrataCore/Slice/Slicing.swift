import EngineKit
import Foundation
import Observation

/// Everything that decides what the G-code looks like. Two that are equal give the same print.
public struct PrintKey: Sendable, Equatable {
    struct Item: Sendable, Equatable { var id: Int, mesh: UUID, placement: Placement, blockers: [Blocker], head: Int, paint: [UInt8]?, seam: [UInt8]?, supportPaint: [UInt8]?, enforcers: [Blocker], settings: PrintSettings }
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
    /// What takes the time, the longest first.
    public internal(set) var shares: [TimeShare] = []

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

/// Slices the plates, one at a time, and knows whether the last slice of each still fits. Without a plate, everything here is about the open one.
@MainActor @Observable
public final class Slicing {
    private var slices: [Int: Sliced] = [:]
    private var failures: [Int: String] = [:]
    private var runs: [Int: Run] = [:]
    /// The engine's settings, once it has been asked. Everything else is hidden.
    public private(set) var supported: Set<String>?

    private struct Run { var id: UUID, task: Task<Sliced, Error>, progress: SliceProgress, waits = true }
    let workspace: Workspace
    let engine: any SlicingEngine
    /// The run that was started last. The next one waits for it, because the engine does one at a time.
    @ObservationIgnored private var tail: Task<Sliced, Error>?

    public init(_ workspace: Workspace, engine: any SlicingEngine) { self.workspace = workspace; self.engine = engine }

    private var open: Int { workspace.plate.id }
    public var progress: SliceProgress? { progress(on: open) }
    public var failure: String? { failure(on: open) }
    public var last: Sliced? { last(on: open) }
    public var isRunning: Bool { isRunning(on: open) }
    /// The last slice is what would come out now.
    public var isCurrent: Bool { isCurrent(on: open) }
    /// Any plate is being sliced, or waits for its turn.
    public var isBusy: Bool { !runs.isEmpty }

    public func progress(on plate: Int) -> SliceProgress? { runs[plate]?.progress }
    public func failure(on plate: Int) -> String? { failures[plate] }
    public func isRunning(on plate: Int) -> Bool { runs[plate] != nil }
    public func isCurrent(on plate: Int) -> Bool { slices[plate].map { l in workspace.plate(plate).map { l.key == key($0.scene) } ?? false } ?? false }
    /// With several plates, the file's name says which one it is.
    public func last(on plate: Int) -> Sliced? {
        guard var s = slices[plate] else { return nil }
        if workspace.plates.count > 1 { s.fileName = Self.named(s.fileName, plate: workspace.number(of: plate)) }
        return s
    }
    static func named(_ file: String, plate: Int) -> String {
        let name = file as NSString
        return "\(name.deletingPathExtension)_plate\(plate).\(name.pathExtension)"
    }

    /// A renamed model prints the same, so the slice stays, but its file gets the new name.
    public func followNames() {
        guard let l = slices[open], isCurrent, l.models.map(\.name) != workspace.scene.models.map(\.name), let job = try? workspace.job() else { return }
        slices[open]?.models = workspace.scene.models
        slices[open]?.fileName = job.suggestedFileName
    }
    /// Frees the slices of plates that were deleted, and stops the ones still running.
    public func followPlates() {
        let there = Set(workspace.plates.map(\.id))
        for p in Set(slices.keys).union(failures.keys).union(runs.keys) where !there.contains(p) { cancel(on: p); if slices[p] != nil { slices[p] = nil }; if failures[p] != nil { failures[p] = nil } }
    }

    private func key(_ scene: Scene) -> PrintKey {
        let s = Workspace.setup(scene.profile, workspace.library)
        return PrintKey(items: scene.models.map { .init(id: $0.id, mesh: $0.mesh.id, placement: $0.placement, blockers: $0.blockers, head: $0.head, paint: $0.paint, seam: $0.seam, supportPaint: $0.supportPaint, enforcers: $0.enforcers, settings: $0.settings) },
                        printer: s.printer, material: s.material, settings: s.settings.complete, pauses: scene.pauses, ranges: scene.ranges,
                        materials: Workspace.materials(scene.models, scene, workspace.library), test: scene.test)
    }

    /// Starts over with what's on a plate now, the open one unless `plate` says another. If that plate is still being sliced, that's stopped. Another plate's slice finishes first.
    @discardableResult
    public func start(on plate: Int? = nil) -> Task<Sliced, Error> {
        let now = plate.flatMap { workspace.plate($0) } ?? workspace.plate, plate = now.id
        let before = tail, id = UUID(), key = key(now.scene), models = now.scene.models, setup = Workspace.setup(now.scene.profile, workspace.library)
        let job = Result { try workspace.job(on: plate) }
        failures[plate] = nil
        runs[plate]?.task.cancel()
        let task = Task { [engine] () throws -> Sliced in
            defer { if self.runs[plate]?.id == id { self.runs[plate] = nil } }
            do {
                _ = try? await before?.value
                try Task.checkCancellation()
                if self.runs[plate]?.id == id { self.runs[plate]?.waits = false }
                let begin = ContinuousClock.now, job = try job.get()
                let result = try await Self.slice(job, engine) { p in if self.runs[plate]?.id == id { self.runs[plate]?.progress = p } }
                let check = try await Self.check(result.gcode.url, setup.printer)
                guard check.dangers.isEmpty else { throw EngineError.refused(check.dangers.joined(separator: "\n")) }
                try Task.checkCancellation()
                let took = ContinuousClock.now - begin
                var warnings: [String] = []
                for w in result.warnings.map(\.message) + check.warnings where !warnings.contains(w) { warnings.append(w) }
                var done = Sliced(key: key, result: result, setup: setup, models: models, fileName: job.suggestedFileName, warnings: warnings,
                                  took: Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18)
                done.materials = job.materials
                done.shares = await Task.detached { TimeShare.of(result.path, result.layers) }.value
                if self.runs[plate]?.id == id { self.slices[plate] = done }
                if self.supported == nil { self.supported = (try? await engine.capabilities())?.settings }
                return done
            } catch {
                let stopped = error is CancellationError || error as? EngineError == .canceled
                if !stopped, self.runs[plate]?.id == id { self.failures[plate] = error.localizedDescription }
                throw stopped ? EngineError.canceled : error
            }
        }
        runs[plate] = Run(id: id, task: task, progress: SliceProgress(stage: .preparing, fraction: 0))
        tail = task
        return task
    }

    /// Slices every plate that has models and no slice that still fits, one after another. One that fails doesn't stop the rest.
    /// Gives the plates it started.
    @discardableResult public func startAll() -> [Int] {
        let need = workspace.plates.filter { !$0.scene.models.isEmpty && !isRunning(on: $0.id) && !isCurrent(on: $0.id) }.map(\.id)
        for p in need { start(on: p) }
        return need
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

    public func cancel() { cancel(on: open) }
    public func cancel(on plate: Int) {
        runs[plate]?.task.cancel()
        // nothing to stop yet, so it's over right away and not when its turn comes
        if runs[plate]?.waits == true { runs[plate] = nil }
    }
    public func cancelAll() { for p in Array(runs.keys) { cancel(on: p) } }
    /// Waits until this plate, or the open one, isn't being sliced, at most this long. Throws when the one who waits is canceled.
    public func wait(_ time: Duration, on plate: Int? = nil) async throws {
        let end = ContinuousClock.now + time, plate = plate ?? open
        while isRunning(on: plate) && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(15)) }
    }

    /// Asks the engine what it can do, so the settings it doesn't have can hide.
    public func askEngine() async { if supported == nil { supported = (try? await engine.capabilities())?.settings } }
    public func dismissFailure() { failures[open] = nil }
    /// Forgets the last slice and frees its memory.
    public func forget() { slices[open] = nil }
}
