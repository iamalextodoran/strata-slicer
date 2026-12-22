@testable import EngineKit
import Foundation
import Testing

/// Settings for how a print looks and holds, measured in the real engine's G-code.
@Suite("Finish", .enabled(if: ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil))
struct FinishTests {
    func slice(_ objects: [PrintObject]? = nil, _ settings: [String: SettingValue] = [:]) async throws -> SliceResult { try await ProcessEngine(executable: realEngine).result(of: job(objects, settings)) }
    struct Dot { var x: Double, y: Double, z: Double, layer: Int }
    func dots(_ r: SliceResult, _ f: Feature...) -> [Dot] {
        r.path.withPoints { p in r.layers.enumerated().flatMap { i, l in p[l.firstPoint..<l.firstPoint + l.pointCount].filter { q in q.extrudes && f.contains { $0.rawValue == q.feature } }.map { Dot(x: Double($0.x), y: Double($0.y), z: l.z, layer: i) } } }
    }
    /// How far the outer walls of a 20 mm cube at 100, 100 stray from straight lines, in mm from the innermost to the outermost.
    func roughness(_ d: [Dot]) -> Double {
        let left = d.filter { $0.x < 102 && $0.y > 103 && $0.y < 117 }.map(\.x)
        return left.isEmpty ? 0 : left.max()! - left.min()!
    }
    /// A block with a square hole through it.
    var ring: PrintObject {
        PrintObject(name: "Ring", mesh: boxes([([0, 0, 0], [20, 5, 6], 0), ([0, 15, 0], [20, 20, 6], 0), ([0, 4, 0], [5, 16, 6], 0), ([15, 4, 0], [20, 16, 6], 0)]), placement: Placement(x: 100, y: 100))
    }
    func inHole(_ d: Dot) -> Bool { d.x > 103 && d.x < 117 && d.y > 103 && d.y < 117 }

    @Test("Fuzzy skin is as deep as it says, not on the first layer, and leaves holes alone")
    func fuzzy() async throws {
        let plain = dots(try await slice([cube(20)]), .outerWall)
        #expect(roughness(plain) < 0.02)
        for depth in [0.2, 0.4] {
            let r = try await slice([cube(20)], ["fuzzySkin": .choice("outside"), "fuzzyThickness": .number(depth)]), d = dots(r, .outerWall)
            let rough = roughness(d.filter { $0.layer > 0 })
            #expect(rough > depth && rough < depth * 2.1, "\(depth): \(rough)"); #expect(roughness(d.filter { $0.layer == 0 }) < 0.02)
            #expect(r.warnings.isEmpty)
        }
        func hole(_ kind: String) async throws -> Int { dots(try await slice([ring], ["fuzzySkin": .choice(kind)]), .outerWall).count(where: inHole) }
        let none = try await hole("none"), outside = try await hole("outside"), all = try await hole("all")
        #expect(outside < none * 2 && all > none * 5, "\(none) \(outside) \(all)")
    }

    @Test("Fuzzy skin on one model, or between two heights")
    func fuzzyParts() async throws {
        var a = cube(20), b = cube(20, x: 140); b.settings = PrintSettings(["fuzzySkin": .choice("outside")])
        let d = dots(try await slice([a, b]), .outerWall)
        #expect(roughness(d) < 0.02 && roughness(d.map { Dot(x: $0.x - 40, y: $0.y, z: $0.z, layer: $0.layer) }.filter { $0.x > 95 }) > 0.2)
        a.layerRanges = [LayerRange(from: 8, to: 12, settings: PrintSettings(["fuzzySkin": .choice("outside")]))]
        let r = dots(try await slice([a]), .outerWall)
        #expect(roughness(r.filter { $0.z > 8.3 && $0.z < 11.9 }) > 0.2 && roughness(r.filter { $0.z < 7.9 || $0.z > 12.3 }) < 0.02)
    }

    @Test("One wall on top leaves the others where they are")
    func oneWall() async throws {
        let off = try await slice([cube(20)]), on = try await slice([cube(20)], ["oneWallTop": .toggle(true)]), top = off.layers.count - 1
        func inner(_ r: SliceResult, _ l: Int) -> Int { dots(r, .innerWall).count { $0.layer == l } }
        #expect(inner(off, top) > 0 && inner(on, top) == 0 && inner(on, 20) == inner(off, 20))
        func reach(_ r: SliceResult) -> Double { let x = dots(r, .topSurface).filter { $0.layer == top }.map(\.x); return x.max()! - x.min()! }
        #expect(reach(on) > reach(off) + 1.2, "\(reach(off)) \(reach(on))"); #expect(on.warnings.isEmpty)
    }

    @Test("The exact outer wall is on, moves only the walls behind it, and never warns about other orders")
    func precise() async throws {
        let on = try await slice([cube(20)]), off = try await slice([cube(20)], ["preciseWall": .toggle(false)])
        func edge(_ r: SliceResult, _ f: Feature) -> Double { dots(r, f).filter { $0.layer == 20 }.map(\.x).min()! }
        #expect(abs(edge(on, .outerWall) - edge(off, .outerWall)) < 0.03, "\(edge(on, .outerWall)) \(edge(off, .outerWall))")
        #expect(edge(on, .innerWall) > edge(off, .innerWall) + 0.01, "\(edge(on, .innerWall)) \(edge(off, .innerWall))")
        for order in ["outerFirst", "innerOuterInner"] { let r = try await slice([cube(20)], ["wallOrder": .choice(order)]); #expect(r.warnings.isEmpty, "\(order): \(r.warnings)") }
    }

    @Test("Brim ears are at the corners only, for the models that want them")
    func ears() async throws {
        let whole = try await slice([cube(40)], ["adhesion": .choice("brim")]), ears = try await slice([cube(40)], ["adhesion": .choice("brim"), "brimEars": .toggle(true)])
        let d = dots(ears, .skirtBrim)
        #expect(!d.isEmpty && d.allSatisfy { e in [100.0, 140].contains { abs(e.x - $0) < 5.6 } && [100.0, 140].contains { abs(e.y - $0) < 5.6 } })
        #expect(Set(d.map { "\($0.x > 120) \($0.y > 120)" }).count == 4)
        #expect(ears.length(.skirtBrim) < whole.length(.skirtBrim) * 0.6 && ears.warnings.isEmpty, "\(ears.length(.skirtBrim)) \(whole.length(.skirtBrim))")
        let round = PrintObject(name: "Round", mesh: cylinder(15, 5), placement: Placement(x: 60, y: 60))
        #expect(try await slice([round], ["adhesion": .choice("brim"), "brimEars": .toggle(true)]).length(.skirtBrim) == 0)
        var own = round; own.settings = PrintSettings(["brimEars": .toggle(false)])
        let both = dots(try await slice([cube(40), own], ["adhesion": .choice("brim"), "brimEars": .toggle(true)]), .skirtBrim)
        #expect(both.contains { $0.x < 90 } && !both.contains { $0.x > 110 && $0.x < 130 })
    }

    @Test("Each tree style is its own, and normal supports don't care")
    func trees() async throws {
        var used: [String: Double] = [:], plain: [Substring]?
        for style in ["organic", "slim", "strong", "hybrid"] {
            let s: [String: SettingValue] = ["supports": .toggle(true), "supportTreeStyle": .choice(style)]
            let r = try await slice([table()], s), mm = r.length(.support, .supportInterface)
            #expect(mm > 500 && r.warnings.isEmpty, "\(style): \(mm) \(r.warnings)"); used[style] = mm
            let normal = try await slice([table()], s.merging(["supportType": .choice("normal")]) { $1 }).moves
            #expect(plain == nil || plain == normal, "\(style)"); plain = normal
        }
        // what the help says: slim saves plastic under something low, strong uses the most
        let u = { used[$0]! }
        #expect(u("slim") < u("organic") * 0.9 && u("strong") > u("slim") * 1.4 && u("strong") > u("organic") && u("hybrid") < u("strong") * 0.7, "\(used)")
    }

    @Test("Layers follow the shape: thin on top of a dome, thick on its straight side, and as high as the model")
    func adaptive() async throws {
        let on: [String: SettingValue] = ["adaptiveLayers": .toggle(true)]
        // a post of 15 mm with a half ball on it
        let post = PrintObject(name: "Dome", mesh: dome(15, 15), placement: Placement(x: 80, y: 80)), r = try await slice([post], on), l = r.layers
        #expect(abs(l.last!.z - 30) < 0.09 && r.warnings.isEmpty, "\(l.last!.z) \(r.warnings)")
        #expect(l.dropFirst().allSatisfy { $0.height > 0.075 && $0.height < 0.285 })
        #expect(l.filter { $0.z > 4 && $0.z < 11 }.allSatisfy { $0.height > 0.26 }); #expect(l.filter { $0.z > 28.5 }.allSatisfy { $0.height < 0.14 } && l.last!.height < 0.09)
        for (a, b) in zip(l.dropFirst(), l.dropFirst(2)) { #expect(abs(a.height - b.height) < 0.06, "\(a.z)") }
        // smoother takes more layers
        func layers(_ detail: Double) async throws -> Int { try await slice([post], on.merging(["adaptiveDetail": .number(detail)]) { $1 }).layers.count }
        let rough = try await layers(10), fine = try await layers(90); #expect(rough < l.count && l.count < fine, "\(rough) \(l.count) \(fine)")
    }

    @Test("Following the shape goes with layer ranges, one model alone and hybrid trees, and says no to organic ones")
    func adaptiveWith() async throws {
        let on: [String: SettingValue] = ["adaptiveLayers": .toggle(true)]
        var post = PrintObject(name: "Dome", mesh: dome(15, 15), placement: Placement(x: 80, y: 80))
        post.layerRanges = [LayerRange(from: 5, to: 8, settings: PrintSettings(["layerHeight": .number(0.1)])), LayerRange(from: 20, to: 22, settings: PrintSettings(["infill": .number(60)]))]
        let l = try await slice([post], on).layers
        #expect(l.filter { $0.z > 5.3 && $0.z < 7.9 }.allSatisfy { abs($0.height - 0.1) < 0.011 } && l.filter { $0.z > 5.3 && $0.z < 7.9 }.count > 24, "\(l.filter { $0.z > 4 && $0.z < 9 }.map(\.height))")
        #expect(l.filter { $0.z > 9 && $0.z < 11 }.allSatisfy { $0.height > 0.26 }); #expect(l.filter { $0.z > 20.3 && $0.z < 21.8 }.contains { abs($0.height - 0.2) > 0.02 }); #expect(abs(l.last!.z - 30) < 0.09)
        post.layerRanges = []; post.settings = PrintSettings(on)
        #expect(try await slice([post, cube(10, x: 150)]).layers.count > 140)
        let tree = on.merging(["supports": .toggle(true)]) { $1 }
        await #expect(throws: (any Error).self) { try await slice([table()], tree) }
        #expect(job([table()], tree).problems.contains { $0.contains("organic") })
        for style in ["hybrid", "slim", "strong"] { #expect(try await slice([table()], tree.merging(["supportTreeStyle": .choice(style)]) { $1 }).length(.support) > 100) }
    }
}

/// A round post with a half ball on top.
func dome(_ r: Float, _ post: Float, sides: Int = 96, rings: Int = 48) -> Mesh {
    var v: [Float] = [r, r, 0, r, r, post + r], t: [UInt32] = []
    let levels: [(Float, Float)] = [(r, 0)] + (0..<rings).map { let a = Float($0) / Float(rings) * .pi / 2; return (r * cos(a), post + r * sin(a)) }
    for (q, z) in levels { for i in 0..<sides { let a = Float(i) / Float(sides) * 2 * .pi; v += [r + q * cos(a), r + q * sin(a), z] } }
    let n = UInt32(sides)
    for i in 0..<n {
        let j = (i + 1) % n, last = UInt32(levels.count - 1) * n + 2
        t += [0, 2 + j, 2 + i, 1, last + i, last + j]
        for k in 0..<UInt32(levels.count - 1) { let a = 2 + k * n; t += [a + i, a + j, a + n + j, a + i, a + n + j, a + n + i] }
    }
    return Mesh(vertices: v, indices: t)
}

func cylinder(_ r: Float, _ h: Float, sides: Int = 96) -> Mesh {
    var v: [Float] = [r, r, 0, r, r, h], t: [UInt32] = []
    for i in 0..<sides { let a = Float(i) / Float(sides) * 2 * .pi; for z in [0, h] { v += [r + r * cos(a), r + r * sin(a), z] } }
    for i in 0..<sides { let a = UInt32(2 + 2 * i), b = UInt32(2 + 2 * ((i + 1) % sides)); t += [0, b, a, 1, a + 1, b + 1, a, b, b + 1, a, b + 1, a + 1] }
    return Mesh(vertices: v, indices: t)
}
