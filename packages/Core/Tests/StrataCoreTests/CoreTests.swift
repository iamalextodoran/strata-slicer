import EngineKit
import FakeEngine
import Foundation
@testable import StrataCore
import Testing

@Suite("Profiles")
struct LibraryTests {
    @Test("Every profile that comes with Strata makes a job without mistakes")
    func builtIn() async throws {
        let library = try Library.builtIn()
        #expect(library.profiles.map(\.name) == ["PLA 0.2", "PLA 0.2 Fast", "PLA 0.2 Strong", "PLA 0.12 Fine", "PLA 0.28 Draft"])
        for p in library.profiles {
            let s = try library.setup(for: p)
            let job = SliceJob(objects: [.centered(.box(20, 20, 10), name: "Box", on: s.printer)], printer: s.printer, material: s.material, settings: s.settings)
            #expect(job.problems == [], "\(p.name)")
            _ = try await FakeEngine().result(of: job)
        }
    }

    @Test("The Ender-3 V2 stays inside its limits")
    func ender() throws {
        let s = try Library.builtIn().setup(for: try Library.builtIn().profile("pla 0.2"))
        #expect(s.printer.height == 180 && s.printer.width == 220 && s.printer.depth == 220)
        #expect(s.printer.startGcode.filter { $0.hasPrefix("G28") }.count == 1)
        #expect(s.material.temp == 205 && s.material.firstLayerBedTemp == 65)
        // every move in the start and end G-code stays on the bed
        for line in s.printer.startGcode + s.printer.endGcode {
            for m in line.prefix(while: { $0 != ";" }).matches(of: /([XY])(-?[\d.]+)/) { #expect((0...220).contains(Double(m.output.2)!), "\(line)") }
        }
    }

    @Test("A profile can change the material")
    func changes() throws {
        let library = try Library.builtIn()
        #expect(try library.setup(for: library.profile("PLA 0.2 Strong")).material.temp == 210)
        var p = try library.profile("PLA 0.2")
        p.materialChanges = ["tmep": 200]
        #expect(throws: Library.Problem.self) { try library.setup(for: p) }
        #expect(throws: Library.Problem.self) { try library.profile("Nope") }
    }
}

@Suite("STL")
struct STLTests {
    static func binary(_ mesh: Mesh, header: String = "") -> Data {
        var d = Data(header.utf8) + Data(count: 80 - header.utf8.count)
        withUnsafeBytes(of: UInt32(mesh.triangleCount)) { d.append(contentsOf: $0) }
        for t in 0..<mesh.triangleCount {
            d.append(Data(count: 12))
            for c in 0..<3 { for a in 0..<3 { withUnsafeBytes(of: mesh.vertices[Int(mesh.indices[t * 3 + c]) * 3 + a]) { d.append(contentsOf: $0) } } }
            d.append(Data(count: 2))
        }
        return d
    }

    @Test("Reads binary files and joins the corners", arguments: ["", "solid but binary"])
    func reads(_ header: String) throws {
        let m = try STL.read(Self.binary(.box(10, 20, 30), header: header), name: "box")
        #expect(m.vertexCount == 8 && m.triangleCount == 12 && m.bounds.size == [10, 20, 30])
    }

    @Test("Reads text files, also with Windows line ends")
    func text() throws {
        let one = "facet normal 0 0 1\r\n outer loop\r\n  vertex 0 0 0\r\n  vertex 1e1 0 0\r\n  vertex 0 10 -0\r\n endloop\r\nendfacet\r\n"
        let m = try STL.read(Data("solid x\r\n\(one)\(one)endsolid x\r\n".utf8), name: "t")
        #expect(m.vertexCount == 3 && m.triangleCount == 2)
    }

    @Test("Nothing shared between triangles also works")
    func loose() throws {
        let n = 20_000
        let m = Mesh(vertices: (0..<n * 9).map { Float($0) }, indices: (0..<UInt32(n * 3)).map { $0 })
        let r = try STL.read(Self.binary(m), name: "loose")
        #expect(r.vertexCount == n * 3 && r.vertices == m.vertices)
    }

    @Test("Says what's wrong with a broken file")
    func broken() {
        var nan = Self.binary(.box(1, 1, 1)); withUnsafeBytes(of: Float.nan) { nan.replaceSubrange(96..<100, with: $0) }
        for d in [Data(), Data("hello".utf8), Self.binary(.box(1, 1, 1)).prefix(300), Data("solid x\nvertex 1 2\n".utf8), Data("solid x\nendsolid".utf8), nan] {
            #expect(throws: STL.Problem.self) { try STL.read(Data(d), name: "bad") }
        }
    }
}

@Test("Names say what's inside")
func fileName() throws {
    let library = try Library.builtIn(), s = try library.setup(for: library.profile("PLA 0.12 Fine"))
    let job = SliceJob(objects: [.centered(.box(1, 1, 1), name: "a/b.stl", on: s.printer)], printer: s.printer, material: s.material, settings: s.settings)
    #expect(job.suggestedFileName == "0.12mm_15pct_gyroid_a-b.gcode", "\(job.suggestedFileName)")
    #expect(duration(50) == "50 s" && duration(3600) == "1 h" && duration(5100) == "1 h 25 min" && duration(2520) == "42 min")
}

@Suite("Preferences")
struct PreferenceTests {
    @Test("The welcome shows on a new Mac, but not for someone who used Strata before it had one")
    func welcome() throws {
        #expect(Preferences().pickedPrinter == false)
        let before = try JSONDecoder().decode(Preferences.self, from: Data(#"{"theme":"dark"}"#.utf8))
        #expect(before.pickedPrinter && before.theme == .dark)
        var fresh = Preferences()
        fresh.seenTips = ["welcome"]
        let again = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(fresh))
        #expect(again.pickedPrinter == false && again.seenTips == ["welcome"])
    }
}
