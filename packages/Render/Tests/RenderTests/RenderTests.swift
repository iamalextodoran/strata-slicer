import CoreGraphics
import EngineKit
import Foundation
import ImageIO
@testable import Render
import simd
import Testing

let size = CGSize(width: 1000, height: 700)
func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ e: Double = 1e-6) -> Bool { simd_reduce_max(abs(a - b)) < e }
let cameras = Camera.Preset.allCases.map { Camera(target: [110, 110, 20], distance: 600, turn: $0.angles.turn, tilt: $0.angles.tilt) }

@Suite("Camera")
struct CameraTests {
    @Test("A point in the picture and the ray through it agree", arguments: cameras)
    func roundTrip(_ c: Camera) throws {
        for p in [CGPoint(x: 10, y: 20), CGPoint(x: 500, y: 350), CGPoint(x: 900, y: 600)] {
            let q = try #require(c.project(c.ray(p, in: size).at(432), in: size))
            #expect(hypot(p.x - q.x, p.y - q.y) < 1e-6)
        }
    }
    @Test("The graphics matrices put points in the same place", arguments: cameras)
    func matrices(_ c: Camera) throws {
        let w = SIMD3(130.0, 90, 35), q = c.projection(aspect: size.width / size.height) * c.view * SIMD4(w, 1), p = try #require(c.project(w, in: size))
        #expect(abs((q.x / q.w + 1) / 2 * size.width - p.x) < 1e-6 && abs((1 - q.y / q.w) / 2 * size.height - p.y) < 1e-6 && q.z / q.w > 0 && q.z / q.w < 1)
    }
    @Test("Front looks along y, right is right, up is up")
    func directions() {
        #expect(near(cameras[1].right, [1, 0, 0]) && near(cameras[1].up, [0, 0, 1]) && near(cameras[1].back, [0, -1, 0]))
        #expect(near(cameras[5].right, [1, 0, 0]) && near(cameras[5].up, [0, 1, 0]))
        #expect(near(cameras[4].back, [1, 0, 0]) && near(cameras[4].right, [0, 1, 0]))
    }
    @Test("Zoom and pan keep what's under the pointer", arguments: cameras)
    func zoom(_ start: Camera) {
        let p = CGPoint(x: 800, y: 130)
        var c = start
        let spot = c.ray(p, in: size).hit(plane: c.target, normal: c.back)!
        c.zoom(1.7, at: p, in: size)
        var q = c.project(spot, in: size)!
        #expect(hypot(q.x - p.x, q.y - p.y) < 1e-6 && abs(c.distance - start.distance / 1.7) < 1e-9)
        c.pan(dx: 30, dy: -12, in: size); q = c.project(spot, in: size)!
        #expect(hypot(q.x - p.x - 30, q.y - p.y + 12) < 1e-6)
    }
    @Test("Fit shows all of it, and fills the picture", arguments: cameras)
    func fit(_ start: Camera) {
        for box in [Box(min: [0, 0, 0], max: [220, 220, 180]), Box(min: [50, 60, 0], max: [60, 160, 5])] {
            var c = start
            c.fit(box, aspect: size.width / size.height)
            var most = 0.0
            for i in 0..<8 {
                let p = c.project(SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y, i & 4 == 0 ? box.min.z : box.max.z), in: size)!
                most = max(most, abs(p.x / size.width - 0.5), abs(p.y / size.height - 0.5))
            }
            #expect(most <= 0.5 && most > 0.38, "\(most)")
        }
    }
    @Test("Turns the short way round")
    func blend() {
        #expect(abs(Camera(turn: 170).blend(to: Camera(turn: -170), 0.5).turn - 180) < 1e-9)
    }
}

@Suite("Picking and handles")
struct PickTests {
    @Test("Finds the nearest triangle, also when turned and stretched")
    func picks() throws {
        let box = Mesh.box(10, 20, 30), p = Placement(rows: [0, -2, 0, 100, 1, 0, 0, 50, 0, 0, 1, 0])      // a quarter turn, twice as long
        let b = p.bounds(of: box)
        #expect(near(b.min, [60, 50, 0]) && near(b.max, [100, 60, 30]))
        let hit = try #require(pick(box, p, Ray(origin: [80, 55, 500], direction: [0, 0, -1])))
        #expect(abs(hit.distance - 470) < 1e-9 && box.indices[hit.triangle * 3] >= 4)
        #expect(pick(box, p, Ray(origin: [59, 55, 500], direction: [0, 0, -1])) == nil)
        #expect(pick(box, p, Ray(origin: [80, 55, 500], direction: [0, 0, 1])) == nil)
    }

    let camera = Camera(target: [110, 110, 0], distance: 600)
    @Test("Dragging an arrow follows the pointer", arguments: [0, 1, 2])
    func arrows(_ i: Int) throws {
        let h = Handles(tool: .move, center: [110, 110, 10]), a = Handles.axis(i), s = camera.scale(at: h.center, in: size)
        let start = try #require(camera.project(h.center + a * 70 * s, in: size)), end = try #require(camera.project(h.center + a * (70 * s + 25), in: size))
        let part = try #require(h.part(at: start, camera, in: size))
        #expect(part.axis == i)
        #expect(abs(HandleDrag(h, part, at: start, camera, in: size).distance(to: end) - 25) < 1e-6)
    }
    @Test("Dragging a ring turns by the angle the pointer went around", arguments: [0, 1, 2], [20.0, -75, 150])
    func rings(_ i: Int, _ degrees: Double) throws {
        let h = Handles(tool: .rotate, center: [110, 110, 10]), (u, v) = Handles.across(i), s = camera.scale(at: h.center, in: size) * Handles.ring
        func on(_ d: Double) -> CGPoint { let r = d * .pi / 180; return camera.project(h.center + (u * cos(r) + v * sin(r)) * s, in: size)! }
        #expect((0..<36).contains { h.part(at: on(Double($0) * 10), camera, in: size)?.axis == i })
        #expect(abs(HandleDrag(h, .axis(i), at: on(40), camera, in: size).angle(to: on(40 + degrees)) - degrees) < 1e-6)
    }
    @Test("A ring seen from the side still turns")
    func edgeOn() {
        let c = Camera(target: [0, 0, 0], distance: 600, turn: 0, tilt: 0), h = Handles(tool: .rotate, center: .zero)
        let d = HandleDrag(h, .z, at: CGPoint(x: 500, y: 350), c, in: size)
        #expect(abs(d.angle(to: CGPoint(x: 500 + Handles.ring * .pi / 2, y: 350)) - 90) < 0.5)
    }
    @Test("Scaling: twice as far out is twice as big")
    func scale() throws {
        let h = Handles(tool: .scale, center: [110, 110, 10]), s = camera.scale(at: h.center, in: size), x = Handles.axis(0)
        let a = camera.project(h.center + x * 60 * s, in: size)!, b = camera.project(h.center + x * 120 * s, in: size)!
        #expect(abs(HandleDrag(h, .x, at: a, camera, in: size).factor(to: b) - 2) < 1e-6)
        #expect(h.part(at: camera.project(h.center, in: size)!, camera, in: size) == .all)
    }
}

@MainActor @Suite("Drawing", .serialized)
struct DrawTests {
    static func picture(_ items: [Picture.Item], _ look: Look = .light, handles: Handles? = nil) -> Picture { Picture(bed: [220, 220, 180], items: items, look: look, handles: handles, showsSpace: true) }
    static func item(_ id: Int, _ m: Mesh, _ x: Double, _ y: Double, _ z: Double = 0, selected: Bool = false) -> Picture.Item { .init(id: id, mesh: m, placement: Placement(x: x, y: y, z: z), selected: selected) }

    /// Set STRATA_PICTURES to a folder to look at them.
    static func save(_ data: Data, _ name: String, _ w: Int, _ h: Int) {
        guard let folder = ProcessInfo.processInfo.environment["STRATA_PICTURES"] else { return }
        let c = data.withUnsafeBytes { CGContext(data: UnsafeMutableRawPointer(mutating: $0.baseAddress!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()! }
        let d = CGImageDestinationCreateWithURL(URL(filePath: folder).appending(path: "\(name).png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c, nil); CGImageDestinationFinalize(d)
    }

    @Test("Models show up where the camera says, in their colors")
    func colors() throws {
        let r = try Renderer(), w = 1000, h = 700
        let items = [Self.item(1, .box(40, 40, 40), 40, 90), Self.item(2, .box(40, 40, 40), 120, 90, selected: true), Self.item(3, .box(40, 40, 40), 200, 20)]
        var c = Camera(); c.fit(Box(min: .zero, max: [240, 220, 60]), aspect: Double(w) / Double(h))
        for (name, look) in [("light", Look.light), ("dark", .dark)] {
            let d = try #require(r.image(Self.picture(items, look), c, width: w, height: h))
            func pixel(_ p: SIMD3<Double>) -> (r: Int, g: Int, b: Int) { let q = c.project(p, in: CGSize(width: w, height: h))!, i = (Int(q.y) * w + Int(q.x)) * 4; return (Int(d[i + 2]), Int(d[i + 1]), Int(d[i])) }
            let gray = pixel([60, 110, 40]), orange = pixel([140, 110, 40]), red = pixel([236, 40, 40]), plain = pixel([206, 40, 40])
            #expect(abs(gray.r - gray.b) < 40 && orange.r > orange.b + 100 && red.r > red.g + 60 && abs(plain.r - plain.b) < 40, "\(gray) \(orange) \(red) \(plain)")
            Self.save(d, name, w, h)
        }
        for (i, p) in Camera.Preset.allCases.enumerated() {
            var c = Camera(turn: p.angles.turn, tilt: p.angles.tilt); c.fit(Box(min: .zero, max: [220, 220, 60]), aspect: Double(w) / Double(h))
            let tool = [Tool.move, .rotate, .scale][i % 3]
            let d = try #require(r.image(Self.picture(items, i % 2 == 0 ? .light : .dark, handles: Handles(tool: tool, center: [140, 110, 20], active: i % 2 == 0 ? .x : nil)), c, width: w, height: h))
            Self.save(d, "\(p.rawValue)-\(tool.rawValue)", w, h)
        }
    }

    @Test("The bed is darker right next to a model, on every side")
    func shadow() throws {
        let r = try Renderer(), c = Camera(target: [110, 110, 0], distance: 700, turn: 0, tilt: 90), w = 800, h = 600
        // off the middle, so a shadow that's turned over or shifted would show
        let d = try #require(r.image(Self.picture([Self.item(1, .box(30, 30, 1), 42, 152)]), c, width: w, height: h))
        func light(_ x: Double, _ y: Double) -> Int { let q = c.project([x, y, 0], in: CGSize(width: w, height: h))!; return Int(d[(Int(q.y) * w + Int(q.x)) * 4 + 1]) }
        let plain = light(155, 65)
        for (x, y) in [(39.0, 165.0), (75, 165), (55, 149), (55, 185)] { #expect(light(x, y) < plain - 6, "\(x) \(y): \(light(x, y)), \(plain)") }
    }

    @Test("A removed model leaves nothing behind")
    func forgets() throws {
        let r = try Renderer(), c = Camera(target: [110, 110, 0], distance: 700)
        let empty = try #require(r.image(Self.picture([]), c, width: 300, height: 200))
        _ = r.image(Self.picture([Self.item(1, .box(50, 50, 50), 80, 80)]), c, width: 300, height: 200)
        #expect(try #require(r.image(Self.picture([]), c, width: 300, height: 200)) == empty)
    }
}
