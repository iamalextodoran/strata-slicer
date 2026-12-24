import Foundation

/// The only thing the rest of Strata knows about slicing. Swap the engine by giving the app something else that conforms to this
/// and passes the contract tests.
public protocol SlicingEngine: Sendable {
    /// What this engine can do. Settings it doesn't list are hidden.
    func capabilities() async throws -> EngineCapabilities
    /// Quick check without slicing. Throws if the job can't be sliced.
    func validate(_ job: SliceJob) async throws -> [PrintWarning]
    /// Slices. The stream ends after `.finished`, or throws an `EngineError`. Dropping the stream cancels the job.
    func slice(_ job: SliceJob) -> AsyncThrowingStream<SliceEvent, Error>
    /// Returns once the job has really stopped. Its stream throws `EngineError.canceled`.
    func cancel(_ id: SliceJob.ID) async
}

extension SlicingEngine {
    /// Slices and waits for the result.
    public func result(of job: SliceJob, progress: (SliceProgress) -> Void = { _ in }) async throws -> SliceResult {
        for try await event in slice(job) {
            switch event {
            case .progress(let p): progress(p)
            case .finished(let result): return result
            }
        }
        throw EngineError.canceled       // the stream only ends early when its task was canceled
    }
}

public struct EngineCapabilities: Sendable, Equatable, Codable {
    public enum Feature: String, Sendable, Codable, CaseIterable { case supports, supportBlockers, supportEnforcers, layerRanges, modelSettings, pauses, heads, painting, seamPainting, supportPainting }
    public var name: String
    public var version: String
    /// Names from `Setting.all`.
    public var settings: Set<String>
    public var features: Set<Feature>

    public init(name: String, version: String, settings: Set<String>, features: Set<Feature>) {
        self.name = name; self.version = version; self.settings = settings; self.features = features
    }
}

public struct SliceProgress: Sendable, Equatable, Codable {
    public enum Stage: String, Sendable, Codable { case preparing, slicing, writing }
    public var stage: Stage
    /// 0 to 1, never goes down.
    public var fraction: Double
    public init(stage: Stage, fraction: Double) { self.stage = stage; self.fraction = fraction }
}

public struct PrintWarning: Sendable, Equatable, Codable {
    public var message: String
    /// The object it's about, if there is one.
    public var object: UUID?
    public init(message: String, object: UUID? = nil) { self.message = message; self.object = object }
}

public enum SliceEvent: Sendable {
    case progress(SliceProgress)
    case finished(SliceResult)
}

public struct SliceResult: Sendable {
    public var gcode: GCodeFile
    public var path: ToolPath
    public var layers: [Layer]
    public var warnings: [PrintWarning]
    /// Seconds.
    public var printTime: Double
    /// Millimeters of filament, everything included.
    public var filamentLength: Double
    /// The same for each head, counting from 0. Empty when only one head printed.
    public var filamentLengths: [Double]

    public init(gcode: GCodeFile, path: ToolPath, layers: [Layer], warnings: [PrintWarning], printTime: Double, filamentLength: Double, filamentLengths: [Double] = []) {
        self.gcode = gcode; self.path = path; self.layers = layers; self.warnings = warnings
        self.printTime = printTime; self.filamentLength = filamentLength; self.filamentLengths = filamentLengths
    }
}

public enum EngineError: Error, Equatable, LocalizedError {
    /// The job has mistakes that no engine could slice.
    case invalidJob([String])
    /// The engine looked at the job and won't slice it.
    case refused(String)
    /// Something went wrong along the way.
    case failed(String)
    /// The engine died. The next slice starts a new one.
    case crashed(String)
    case canceled

    public var errorDescription: String? {
        switch self {
        case .invalidJob(let problems): problems.joined(separator: "\n")
        case .refused(let why), .failed(let why): why
        case .crashed(let why): "The slicing engine stopped unexpectedly (\(why)). Nothing was lost: slice again to restart it."
        case .canceled: "Canceled."
        }
    }
}
