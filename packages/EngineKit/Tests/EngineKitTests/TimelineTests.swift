@testable import EngineKit
import Foundation
import Testing

@Suite("Playing a print back")
struct TimelineTests {
    /// Two layers of a 10 mm square at 10 mm/s, each said to take 8 s.
    static func square() throws -> (ToolPath, [Layer]) {
        var points: [PathPoint] = []
        for z: Float in [0.2, 0.4] {
            for (x, y) in [(0, 0), (10, 0), (10, 10), (0, 10), (0, 0)] as [(Float, Float)] {
                points.append(PathPoint(x: x, y: y, z: z, feature: .outerWall, flags: PathPoint.extrudes, speed: 100))
            }
        }
        let memory = try SharedMemory.create(name: SharedMemory.uniqueName(), byteCount: points.count * MemoryLayout<PathPoint>.stride)
        points.withUnsafeBytes { memory.pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        SharedMemory.unlink(memory.name)
        return (ToolPath(memory: memory, count: points.count), [Layer(z: 0.2, height: 0.2, firstPoint: 0, pointCount: 5, time: 8), Layer(z: 0.4, height: 0.2, firstPoint: 5, pointCount: 5, time: 8)])
    }

    @Test("Each layer takes the engine's time, each line its share")
    func times() throws {
        let (path, layers) = try Self.square(), t = Timeline(path: path, layers: layers)
        #expect(abs(t.total - 16) < 1e-4)
        #expect(abs(t.time(layer: 0, points: 3) - 4) < 1e-4)        // two of four sides
        #expect(abs(t.time(layer: 0, points: 5) - 8) < 1e-4)
        #expect(abs(t.time(layer: 1, points: 2) - 10) < 1e-4)       // the step up counts nothing, then one side
        #expect(t.position(at: 0) == (0, 1))
        #expect(t.position(at: 4.5) == (0, 3))
        #expect(t.position(at: 9) == (1, 1))
        #expect(t.position(at: 12) == (1, 3))
        #expect(t.position(at: 99) == (1, 5))
    }
}
