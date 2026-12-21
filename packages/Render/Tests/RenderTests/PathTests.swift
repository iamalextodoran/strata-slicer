import EngineKit
import Foundation
@testable import Render
import simd
import Testing

@MainActor @Suite("The sliced print", .serialized)
struct PathTests {
    /// Square rings with one line of infill across, one per layer. `grid` adds a normal infill of 5 mm squares.
    static func drawing(_ r: Renderer, layers n: Int = 30, big: Int = PathDrawing.big, grid: Bool = false) throws -> PathDrawing {
        var p: [PathPoint] = [], layers: [Layer] = []
        for i in 0..<n {
            let z = Float(i + 1) * 0.2, first = p.count
            func add(_ x: Float, _ y: Float, _ f: Feature, speed: Double, _ on: Bool = true) { p.append(PathPoint(x: x, y: y, z: z, width: 450, height: 200, feature: on ? f : .travel, flags: on ? 1 : 0, fan: i == 0 ? 0 : 100, speed: UInt16(speed * 10), flow: UInt16(speed * 9))) }
            add(80, 80, .travel, speed: 150, false)
            for (x, y) in [(140, 80), (140, 140), (80, 140), (80, 80)] { add(Float(x), Float(y), .outerWall, speed: 30) }
            add(80, 110, .travel, speed: 150, false); add(140, 110, .infill, speed: 60)
            if grid { for k in 1..<12 { let q = Float(80 + k * 5); add(80, q, .travel, speed: 150, false); add(140, q, .infill, speed: 60); add(q, 80, .travel, speed: 150, false); add(q, 140, .infill, speed: 60) } }
            layers.append(Layer(z: Double(z), height: 0.2, firstPoint: first, pointCount: p.count - first, time: Double(10 + i)))
        }
        let m = try SharedMemory.create(name: SharedMemory.uniqueName(), byteCount: p.count * 24); SharedMemory.unlink(m.name)
        p.withUnsafeBytes { m.pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return try #require(PathDrawing(ToolPath(memory: m, count: p.count), layers: layers, device: r.device, big: big))
    }
    static let w = 800, h = 600
    static func camera(_ turn: Double, _ tilt: Double) -> Camera { var c = Camera(turn: turn, tilt: tilt); c.fit(Box(min: [80, 80, 0], max: [140, 140, 6]), aspect: 800.0 / 600); return c }
    static func shot(_ r: Renderer, _ v: PathView, _ c: Camera) throws -> Data { var p = DrawTests.picture([]); p.showsSpace = false; p.path = v; return try #require(r.image(p, c, width: w, height: h)) }
    static func pixel(_ d: Data, _ c: Camera, _ at: SIMD3<Double>) -> SIMD3<Int> { let q = c.project(at, in: CGSize(width: w, height: h))!, i = (Int(q.y) * w + Int(q.x)) * 4; return [Int(d[i + 2]), Int(d[i + 1]), Int(d[i])] }

    @Test("Adds up what's in it")
    func numbers() throws {
        let d = try Self.drawing(try Renderer())
        #expect(d.all.count == 150 && d.travels.count == 59 && d.skin == nil)                 // nothing comes before the very first point
        #expect(d.ranges[.speed] == 30...60 && d.ranges[.layerTime] == 10...39)
        let wall = try #require(d.shares.first { $0.feature == .outerWall }), infill = try #require(d.shares.first { $0.feature == .infill })
        #expect(abs(wall.seconds - 30 * 240 / 30) < 0.1 && abs(infill.seconds - 30) < 0.1 && abs(wall.volume - 7200 * 0.09) < 1)
        #expect(d.span(d.all, 3..<5) == 15..<25 && d.span(d.all, 0..<5, points: 3) == 0..<22 && d.span(d.all, 0..<5, points: 1) == 0..<20 && d.span(d.all, 0..<5, points: 7) == 0..<25)
        #expect(d.nozzle(layer: 0, points: 2) == [140, 80, Double(Float(0.2))])
    }

    @Test("Colors, layers and hidden kinds show up in the picture")
    func looks() throws {
        let r = try Renderer(), d = try Self.drawing(r), c = Self.camera(0, 90)
        let infill = SIMD3(100.0, 110, 6), wall = SIMD3(110.0, 80, 6), air = SIMD3(100.0, 95, 0)
        func red(_ p: SIMD3<Int>) -> Bool { p.x > p.y + 40 && p.x > p.z + 40 }
        var s = try Self.shot(r, PathView(drawing: d), c)
        #expect(red(Self.pixel(s, c, infill)) && red(Self.pixel(s, c, wall)) && !red(Self.pixel(s, c, air)))
        s = try Self.shot(r, PathView(drawing: d, hidden: [.infill]), c); #expect(!red(Self.pixel(s, c, infill)) && red(Self.pixel(s, c, wall)))
        s = try Self.shot(r, PathView(drawing: d, color: .speed), c)
        let slow = Self.pixel(s, c, wall), fast = Self.pixel(s, c, infill); #expect(slow.z > slow.x + 40 && red(fast), "\(slow) \(fast)")
        s = try Self.shot(r, PathView(drawing: d, color: .layerTime), c); #expect(red(Self.pixel(s, c, wall)))
        s = try Self.shot(r, PathView(drawing: d, layers: 0..<1, color: .layerTime), c); #expect(Self.pixel(s, c, [110, 80, 0.2]).z > 100 && !red(Self.pixel(s, c, [110, 80, 0.2])))
        // only the first side of the top layer, seen from the front: the rest of that layer isn't there yet
        let front = Self.camera(90, 0), top = SIMD3(140.0, 110, 5.9)
        #expect(red(Self.pixel(try Self.shot(r, PathView(drawing: d), front), front, top)))
        #expect(!red(Self.pixel(try Self.shot(r, PathView(drawing: d, points: 2), front), front, top)))
        #expect(!red(Self.pixel(try Self.shot(r, PathView(drawing: d, layers: 0..<20), front), front, top)))
        for (i, v) in [PathView(drawing: d), PathView(drawing: d, color: .speed, travels: true), PathView(drawing: d, layers: 4..<20, points: 4)].enumerated() { DrawTests.save(try Self.shot(r, v, Self.camera(-32, 32)), "path-\(i)", Self.w, Self.h) }
    }

    @Test("Leaving out hidden lines of a big print doesn't change the picture")
    func skin() throws {
        let r = try Renderer(), a = try Self.drawing(r, layers: 120, grid: true), b = try Self.drawing(r, layers: 120, big: 10, grid: true)
        #expect(b.skin != nil)
        for v in [0..<120, 0..<60, 30..<90] {
          for tilt in [20.0, 45, 90] {
            let c = Self.camera(-32, tilt), x = try Self.shot(r, PathView(drawing: a, layers: v), c), y = try Self.shot(r, PathView(drawing: b, layers: v), c)
            let different = zip(x, y).lazy.filter { abs(Int($0) - Int($1)) > 24 }.count
            #expect(different < x.count / 100, "\(v) \(tilt): \(different)")
            DrawTests.save(y, "skin-\(v.upperBound)-\(Int(tilt))", Self.w, Self.h)
          }
        }
    }

    @Test("The printer's picture has nothing but the model")
    func plain() throws {
        let r = try Renderer(), c = Self.camera(-32, 32)
        var p = DrawTests.picture([DrawTests.item(1, .box(60, 60, 6), 80, 80, selected: true)], .dark); p.plain = RGBA(0x1C1C1E)
        let d = try #require(r.image(p, c, width: Self.w, height: Self.h))
        #expect((0..<3).allSatisfy { abs(Int(d[$0]) - [0x1E, 0x1C, 0x1C][$0]) < 3 } && Self.pixel(d, c, [110, 110, 6]).x > 150)
    }
}
