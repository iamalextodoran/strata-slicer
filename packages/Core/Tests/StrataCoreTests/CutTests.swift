import EngineKit
import Foundation
import simd
@testable import StrataCore
import Testing

/// Open edges and volume of a mesh, by the corners' places. A closed solid has no open edges.
private func closed(_ m: Mesh) -> (open: Int, volume: Double) {
    var edges: [UInt64: Int] = [:], v = 0.0, same: [SIMD3<Float>: UInt64] = [:]
    // a number for each place, and two of them for an edge
    func number(_ q: SIMD3<Float>) -> UInt64 { if let n = same[q] { return n }; same[q] = UInt64(same.count); return UInt64(same.count - 1) }
    func p(_ i: UInt32) -> SIMD3<Float> { SIMD3(m.vertices[Int(i) * 3], m.vertices[Int(i) * 3 + 1], m.vertices[Int(i) * 3 + 2]) }
    for t in stride(from: 0, to: m.indices.count, by: 3) {
        let c = (0..<3).map { p(m.indices[t + $0]) }, d = c.map { SIMD3<Double>($0) }
        v += dot(d[0], cross(d[1], d[2])) / 6
        let n = c.map(number)
        for k in 0..<3 { let a = n[k], b = n[(k + 1) % 3]; if a < b { edges[a << 32 | b, default: 0] += 1 } else if b < a { edges[b << 32 | a, default: 0] -= 1 } }
    }
    return (edges.values.count { $0 != 0 }, v)
}
/// A ring around the z axis: a cut through it has two islands from the side, and a hole from the top.
private func tube(_ r: Float, _ inner: Float, _ h: Float, sides n: Int = 48) -> Mesh {
    var v: [Float] = [], t: [UInt32] = []
    for (q, z) in [(r, 0), (r, h), (inner, h), (inner, 0)] as [(Float, Float)] { for i in 0..<n { let a = Float(i) / Float(n) * 2 * .pi; v += [r + q * cos(a), r + q * sin(a), z] } }
    let s = UInt32(n)
    for k in 0..<4 as Range<UInt32> { for i in 0..<s { let j = (i + 1) % s, a = k * s, b = (k + 1) % 4 * s; t += [a + i, a + j, b + j, a + i, b + j, b + i] } }
    return Mesh(vertices: v, indices: t)
}
private func ball(_ r: Float, _ n: Int = 24) -> Mesh {
    var v: [Float] = [r, r, 0], t: [UInt32] = []
    let s = UInt32(n * 2)
    for k in 1..<n { let a = Float(k) / Float(n) * .pi; for i in 0..<n * 2 { let b = Float(i) / Float(n) * .pi; v += [r + r * sin(a) * cos(b), r + r * sin(a) * sin(b), r - r * cos(a)] } }
    v += [r, r, 2 * r]; let top = UInt32(v.count / 3 - 1)
    for i in 0..<s { let j = (i + 1) % s; t += [0, 1 + j, 1 + i, top, top - s + i, top - s + j]; for k in 0..<UInt32(n - 2) { let a = 1 + k * s; t += [a + i, a + j, a + s + j, a + i, a + s + j, a + s + i] } }
    return Mesh(vertices: v, indices: t)
}

@MainActor @Suite("Cutting")
struct CutTests {
    func bed(_ m: Mesh, _ name: String = "part") throws -> (Workspace, Int) {
        let w = Workspace(library: try Library.load(own: temporary("Library")))
        return (w, try w.add([(name, m)])[0])
    }

    @Test("Both halves are closed, and together as big as before", arguments: ["box", "tube", "ball"], Axis.allCases)
    func halves(_ shape: String, _ axis: Axis) async throws {
        let mesh = shape == "box" ? Mesh.box(40, 30, 50) : shape == "tube" ? tube(20, 12, 30) : ball(20), whole = closed(mesh)
        #expect(whole.open == 0 && whole.volume > 0)
        for f in [0.13, 0.5, 0.77] {
            let (w, id) = try bed(mesh), b = w.scene[id]!.bounds, a = axis.rawValue
            let r = try await w.cut(id, Cut(axis: axis, at: b.min[a] + b.size[a] * f, connector: Cut.Connector.none))
            #expect(r.ids.count == 2 && w.scene.models.map(\.name) == ["part A", "part B"])
            let c = w.scene.models.map { closed($0.mesh) }
            #expect(c.allSatisfy { $0.open == 0 && $0.volume > 0 }, "\(shape) \(axis) \(f): \(c)")
            #expect(abs(c[0].volume + c[1].volume - whole.volume) < whole.volume * 1e-4, "\(shape) \(axis) \(f): \(c) \(whole)")
            #expect(abs(w.scene.models[0].size[a] - b.size[a] * f) < 0.01 && w.scene.models.allSatisfy { abs($0.bounds.min.z) < 1e-6 } && w.problems.isEmpty)
            #expect(w.undoTitle == "Cut part"); w.undo(); #expect(w.scene.models.map(\.id) == [id])
        }
    }

    @Test("Pegs fit their holes, with the gap that was asked for")
    func pegs() async throws {
        let (w, id) = try bed(.box(40, 30, 50)), r = try await w.cut(id, Cut(axis: .z, at: 20, size: 6, count: 3, clearance: 0.2))
        #expect(r.plan.spots.count == 3 && w.scene.models.count == 2)
        let a = w.scene.models[0], b = w.scene.models[1], ca = closed(a.mesh), cb = closed(b.mesh), depth = r.plan.depth
        #expect(ca.open == 0 && cb.open == 0 && abs(a.size.z - 20 - depth) < 0.01 && abs(b.size.z - 30) < 0.01)
        let peg = (ca.volume - 40 * 30 * 20) / 3, hole = (40 * 30 * 30 - cb.volume) / 3
        #expect(abs(peg - .pi * 9 * depth) < 8, "\(peg)"); #expect(hole > .pi * 3.2 * 3.2 * depth && hole < .pi * 3.2 * 3.2 * (depth + 0.4) + 12, "\(hole)")
        for p in r.plan.spots { for q in r.plan.spots where p != q { #expect(simd_distance(p, q) > 9) } }
    }

    @Test("Sideways cuts get dowels, which come along as models of their own")
    func dowels() async throws {
        let (w, id) = try bed(.box(60, 20, 20)), r = try await w.cut(id, Cut(axis: .x, at: 110))
        #expect(w.scene.models.map(\.name) == ["part A", "part B", "part dowel 1", "part dowel 2"] && w.problems.isEmpty, "\(w.scene.models.map(\.name))")
        #expect(w.scene.models.allSatisfy { closed($0.mesh).open == 0 && closed($0.mesh).volume > 0 })
        #expect(abs(w.scene.models[2].size.z - 2 * r.plan.depth) < 0.01 && abs(w.scene.models[2].size.x - r.plan.size) < 0.05)
        #expect(w.scene.models[0].mesh.bounds.size.x < 30.01)
        w.undo(); let f = try await w.cut(id, Cut(axis: .x, at: 110, keep: .above, flat: true)); #expect(f.ids.count == 1 && w.scene.models[0].name == "part" && abs(w.scene.models[0].size.z - 30) < 0.01)
    }

    @Test("Connectors stay out of cavities and thin places")
    func room() async throws {
        // 4 mm walls: small ones only; and nothing at all in a wall of 2 mm
        let (w, id) = try bed(tube(20, 12, 30)), plan = try Cut.plan(Cut(axis: .z, at: 15), for: w.scene[id]!), c = w.scene[id]!.bounds.center
        for p in plan.spots { let r = hypot(p.x - c.x, p.y - c.y); #expect(r - plan.size / 2 > 13 && r + plan.size / 2 < 19, "\(r) \(plan.size)") }
        let (w2, id2) = try bed(tube(20, 18, 30))
        #expect(throws: Refusal.self) { try Cut.plan(Cut(axis: .z, at: 15), for: w2.scene[id2]!) }
        await #expect(throws: Refusal.self) { try await w2.cut(id2, Cut(axis: .z, at: 15)) }; #expect(w2.scene.models.count == 1)
        _ = try await w2.cut(id2, Cut(axis: .z, at: 15, connector: Cut.Connector.none)); #expect(w2.scene.models.count == 2)
        // 3 mm under the cut is no room for a dowel, but a peg can stand on it
        let (w3, id3) = try bed(.box(40, 40, 40))
        #expect(throws: Refusal.self) { try Cut.plan(Cut(axis: .z, at: 3, connector: .dowels, size: 5), for: w3.scene[id3]!) }
        #expect(try Cut.plan(Cut(axis: .z, at: 3, connector: .pegs, size: 5), for: w3.scene[id3]!).spots.count == 2)
        for bad in [Cut(axis: .z, at: 50), Cut(axis: .z, at: 0), Cut(axis: .z, at: 20, size: 50), Cut(axis: .z, at: 20, count: 0), Cut(axis: .z, at: .nan)] { #expect(throws: Refusal.self) { try Cut.plan(bad, for: w3.scene[id3]!) } }
    }

    @Test("Corners and sides exactly on the cut, turned and mirrored models, and a second cut")
    func edges() async throws {
        // two boxes on top of each other, meeting at the cut
        let (w, id) = try bed(Mesh(vertices: Mesh.box(30, 30, 10).vertices + stride(from: 0, to: 24, by: 3).flatMap { i in let v = Mesh.box(20, 20, 10).vertices; return [v[i] + 5, v[i + 1] + 5, v[i + 2] + 10] },
                                   indices: Mesh.box(30, 30, 10).indices + Mesh.box(20, 20, 10).indices.map { $0 + 8 }))
        _ = try await w.cut(id, Cut(axis: .z, at: 10, connector: Cut.Connector.none))
        #expect(w.scene.models.map { (closed($0.mesh).volume).rounded() } == [9000, 4000] && w.scene.models.allSatisfy { closed($0.mesh).open == 0 })
        let (v, n) = try bed(ball(20)); try v.perform(.turn(.x, degrees: 33), on: [n]); try v.perform(.mirror(.y), on: [n]); try v.perform(.scale(x: 1.5, y: nil, z: nil), on: [n])
        let whole = closed(ball(20)).volume * 1.5, first = try await v.cut(n, Cut(axis: .z, at: 20)), second = try await v.cut(first.ids[1], Cut(axis: .x, at: v.scene[first.ids[1]]!.bounds.center.x))
        #expect(second.ids.count >= 3 && v.scene.models.allSatisfy { closed($0.mesh).open == 0 && closed($0.mesh).volume > 0 })
        #expect(abs(v.scene.models.filter { !$0.name.contains("dowel") }.reduce(0) { $0 + closed($1.mesh).volume } - whole) < whole * 0.1)
    }

    @Test("Painting, settings and blockers stay on the piece they were on")
    func keeps() async throws {
        let (w, id) = try bed(.box(40, 40, 40)); try w.use(printer: w.library.printers.first { $0.heads > 1 }!.name)
        try w.setModelSettings(["walls": .number(5)], on: [id]); try w.print(with: 1, [id])
        let b = w.scene[id]!.bounds
        try w.setBlockers([Box(min: b.min, max: b.min + 5)], on: id)
        let r = try await w.cut(id, Cut(axis: .z, at: 20))
        #expect(r.ids.allSatisfy { w.scene[$0]!.settings["walls"] == .number(5) && w.scene[$0]!.head == 1 })
        #expect(w.scene[r.ids[0]]!.blockers.count == 1 && w.scene[r.ids[1]]!.blockers.isEmpty)
        let bb = w.scene[r.ids[0]]!.blockerBounds[0]; #expect(simd_distance(bb.min, w.scene[r.ids[0]]!.bounds.min) < 0.01 && simd_distance(bb.size, SIMD3(repeating: 5)) < 0.01)
    }

    @Test("A detailed model is cut in good time")
    func quick() async throws {
        let (w, id) = try bed(ball(50, 60)), start = Date()          // 14 000 triangles, without optimizing
        _ = try await w.cut(id, Cut(axis: .x, at: 110.3))
        #expect(Date().timeIntervalSince(start) < 8, "\(Date().timeIntervalSince(start)) s")
        #expect(w.scene.models.allSatisfy { closed($0.mesh).open == 0 })
    }

    @Test("Following the shape with two filaments and a prime tower", .enabled(if: ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil))
    func twoFilaments() async throws {
        let engine = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../engine/build/strata-engine").standardizedFileURL
        let (w, id) = try bed(ball(12)); try w.use(printer: w.library.printers.first { $0.heads > 1 }!.name)
        let other = try w.add([("cube", .box(20, 20, 20))])[0]
        try w.print(with: 1, [other]); try w.change(["adaptiveLayers": .toggle(true)]); 
        #expect(try w.job().problems.contains { $0.contains("prime tower") })
        try w.change(["primeTower": .toggle(false)]); #expect(try await Slicing(w, engine: ProcessEngine(executable: engine)).start().value.layers.count > 90)
        try w.change(["primeTower": .toggle(true)]); _ = try w.merge([id, other]); #expect(try w.job().problems.isEmpty)
        #expect(try await Slicing(w, engine: ProcessEngine(executable: engine)).start().value.layers.count > 90)
    }
}
