import EngineKit
import Foundation
import simd

/// The real numbers for a setup, from slicing it on the side.
public struct Trial: Sendable, Equatable {
    public var id: String
    public var printTime: Double
    public var grams: Double
    /// Of the grams, how much is supports.
    public var supportGrams: Double
    public var layers: Int
    public var warnings: [String]
}

extension Slicing {
    /// Slices something that isn't on the bed, to compare. Waits its turn after a slice that's running, and leaves the last slice alone.
    public func trial(_ id: String, _ job: SliceJob) async throws -> Trial {
        var result: SliceResult?
        for try await event in engine.slice(job) { if case .finished(let r) = event { result = r } }
        guard let r = result else { throw EngineError.canceled }
        let check = try await Self.check(r.gcode.url, job.printer)
        guard check.dangers.isEmpty else { throw EngineError.refused(check.dangers.joined(separator: "\n")) }
        let grams = job.material.weight(ofLength: r.filamentLength, diameter: job.printer.filamentDiameter)
        // plastic laid as supports, from the tool path
        let area = Double.pi * job.printer.filamentDiameter * job.printer.filamentDiameter / 4
        let supportLength = r.path.withPoints { p -> Double in
            var mm3 = 0.0
            for k in 1..<max(1, p.count) where p[k].extrudes && (p[k].feature == Feature.support.rawValue || p[k].feature == Feature.supportInterface.rawValue) {
                let a = p[k - 1], b = p[k]
                mm3 += Double(simd_length(SIMD3(b.x - a.x, b.y - a.y, b.z - a.z))) * Double(b.width) * Double(b.height) / 1e6
            }
            return mm3 / area
        }
        let support = job.material.weight(ofLength: supportLength, diameter: job.printer.filamentDiameter)
        return Trial(id: id, printTime: r.printTime, grams: grams, supportGrams: min(grams, support), layers: r.layers.count, warnings: r.warnings.map(\.message) + check.warnings)
    }
}
