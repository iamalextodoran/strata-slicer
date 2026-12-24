import EngineKit
import Foundation

/// How far all plates are together. Empty ones don't count.
public struct AllPlates: Sendable {
    /// The slices that still fit, in the order of the plates.
    public var ready: [(plate: Int, slice: Sliced)] = []
    public var failed: [(plate: Int, why: String)] = []
    /// Being sliced, or waiting for their turn.
    public var running: [Int] = []
    /// Never sliced, or changed since.
    public var missing: [Int] = []
    public var count: Int { ready.count + failed.count + running.count + missing.count }
    public var isDone: Bool { count > 0 && ready.count == count }

    public var printTime: Double { ready.reduce(0) { $0 + $1.slice.printTime } }
    public var grams: Double { ready.reduce(0) { $0 + $1.slice.grams } }
    public var meters: Double { ready.reduce(0) { $0 + $1.slice.meters } }
    /// Each plate in whole cents, so it's the sum of what the plates say.
    public func cost(_ p: Prices) -> Double { ready.reduce(0) { $0 + p.cost(grams: $1.slice.grams, seconds: $1.slice.printTime).total } }
}

extension Slicing {
    public var all: AllPlates {
        var a = AllPlates()
        for p in workspace.plates where !p.scene.models.isEmpty {
            if isRunning(on: p.id) { a.running.append(p.id) }
            else if let f = failure(on: p.id) { a.failed.append((p.id, f)) }
            else if isCurrent(on: p.id), let s = last(on: p.id) { a.ready.append((p.id, s)) }
            else { a.missing.append(p.id) }
        }
        return a
    }
    /// Waits until no plate is being sliced, at most this long.
    public func waitForAll(_ time: Duration) async throws {
        let end = ContinuousClock.now + time
        while isBusy && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(15)) }
    }
}

extension Export {
    /// The files that are in the folder already, of those that `save` would write.
    public static func taken(_ slices: [Sliced], in folder: URL) -> [String] {
        slices.map(\.fileName).filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }
    /// A file for each plate, under its own name. One that can't be saved doesn't stop the rest. `pictures` go with the slices, in the same order.
    @concurrent public static func save(_ slices: [Sliced], pictures: [Data?], in folder: URL, replace: Bool) async -> (saved: [URL], failed: [String]) {
        var saved: [URL] = [], failed: [String] = []
        for (s, picture) in zip(slices, pictures) {
            let file = folder.appending(path: s.fileName)
            do { try await save(s, picture: picture, to: file, replace: replace); saved.append(file) } catch { failed.append(error.localizedDescription) }
        }
        return (saved, failed)
    }
}
