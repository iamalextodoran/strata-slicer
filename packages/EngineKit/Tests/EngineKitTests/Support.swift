@testable import EngineKit
import FakeEngine
import Foundation
import Testing

let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
let realEngine = ProcessInfo.processInfo.environment["STRATA_ENGINE"].map { URL(filePath: $0) } ?? repository.appending(path: "engine/build/strata-engine")
private final class Here {}
let fakeProgram = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "fake-engine")

/// Every engine that must keep the contract. Add a new engine here.
enum TestEngine: String, CaseIterable, CustomTestStringConvertible {
    case fake = "fake engine", fakeProcess = "fake engine in its own process", real = "real engine"
    var testDescription: String { rawValue }

    /// `STRATA_SKIP_ENGINE=1` leaves out the real engine, for a machine where it isn't built.
    static let all = ProcessInfo.processInfo.environment["STRATA_SKIP_ENGINE"] == nil ? allCases : [.fake, .fakeProcess]

    func make(slow: Bool = false) -> any SlicingEngine {
        switch self {
        case .fake: FakeEngine(layerTime: slow ? .milliseconds(3) : .zero)
        case .fakeProcess: ProcessEngine(executable: fakeProgram, arguments: slow ? ["--slow", "3"] : [])
        case .real: ProcessEngine(executable: realEngine)
        }
    }
}

extension Printer {
    static let test = Printer(name: "Test printer", width: 220, depth: 220, height: 180, nozzle: 0.4, filamentDiameter: 1.75, maxNozzleTemp: 260, maxBedTemp: 100,
                              retraction: 5, retractionSpeed: 45, retractionMinTravel: 2,
                              limits: .init(speed: [500, 500, 18, 120], acceleration: [5000, 5000, 120, 5000], jerk: [10, 10, 0.4, 10]),
                              startGcode: ["M140 S{first_layer_bed_temp}", "M190 S{first_layer_bed_temp}", "G28", "G90", "M83", "M109 S{first_layer_temp}", "M117 START"],
                              endGcode: ["M117 END", "G1 Z{end_z} F600 ; LIFT", "M104 S0", "M140 S0"], layerGcode: [";LAYER:{layer} of {layers} at {z}"], pauseGcode: ["M25"], filamentGcode: ["M600"])
}
extension Material {
    static let test = Material(name: "Test PLA", type: "PLA", temp: 205, firstLayerTemp: 211, bedTemp: 60, firstLayerBedTemp: 65, minLayerTime: 0)
}

func job(_ objects: [PrintObject]? = nil, _ settings: [String: SettingValue] = [:], pauses: [Pause] = []) -> SliceJob {
    SliceJob(objects: objects ?? [cube()], printer: .test, material: .test, settings: PrintSettings(settings), pauses: pauses)
}
func cube(_ size: Float = 10, x: Double = 100, y: Double = 100) -> PrintObject {
    PrintObject(name: "Cube", mesh: .box(size, size, size), placement: Placement(x: x, y: y))
}
/// Takes every engine long enough to cancel or kill halfway.
func bigJob() -> SliceJob {
    job([PrintObject(name: "Block", mesh: .box(150, 150, 60), placement: Placement(x: 30, y: 30))], ["layerHeight": .number(0.08), "infill": .number(40)])
}
/// Several boxes in one mesh. `lean` moves the top sideways.
func boxes(_ list: [(from: SIMD3<Float>, to: SIMD3<Float>, lean: Float)]) -> Mesh {
    var vertices: [Float] = [], indices: [UInt32] = []
    for (a, b, lean) in list {
        let m = Mesh.box(b.x - a.x, b.y - a.y, b.z - a.z)
        indices += m.indices.map { $0 + UInt32(vertices.count / 3) }
        for i in stride(from: 0, to: 24, by: 3) { vertices += [m.vertices[i] + a.x + (m.vertices[i + 2] > 0 ? lean : 0), m.vertices[i + 1] + a.y, m.vertices[i + 2] + a.z] }
    }
    return Mesh(vertices: vertices, indices: indices)
}
/// A plate on one leg: the plate needs supports.
func table() -> PrintObject {
    PrintObject(name: "Table", mesh: boxes([([0, 0, 0], [8, 30, 10.1], 0), ([0, 0, 10], [30, 30, 13], 0)]), placement: Placement(x: 90, y: 90))
}
/// One object with a bit of everything, so that every setting has something to change.
func workout() -> PrintObject {
    PrintObject(name: "Workout", mesh: boxes([
        ([0, 0, 0], [30, 20, 2], 0), ([0, 0, 0], [8, 20, 12], 0),
        ([0, 0, 10], [25, 20, 12], 0),                    // a shelf above the base, so supports stand on the model
        ([-12, 0, 10], [1, 20, 12], 0),                   // a shelf above the bed
        ([35, 0, 0], [47, 3, 5], 0), ([35, 9, 0], [47, 12, 5], 0), ([35, 2, 0], [38, 10, 5], 0), ([44, 2, 0], [47, 10, 5], 0),     // a hole
        ([52, 0, 0], [53.2, 15, 5], 0),                   // a wall with a narrow gap inside
        ([0, 25, 0], [10, 35, 8], 9.5),                   // leans at 40°
    ]), placement: Placement(x: 80, y: 80))
}

extension SliceResult {
    /// What the printer does, without comments, progress and settings.
    var moves: [Substring] { get throws { try text.split(separator: "\n").filter { !$0.hasPrefix(";") && !$0.hasPrefix("M73") } } }
    var text: String { get throws { try String(contentsOf: gcode.url, encoding: .utf8) } }
    /// The G-code without the lines that say when it was made.
    var comparable: [Substring] { get throws { try text.split(separator: "\n").filter { !$0.contains("generated by") } } }
    func length(_ features: Feature...) -> Double {
        path.withPoints { p in
            var sum = 0.0
            for i in p.indices.dropFirst() where p[i].extrudes && (features.isEmpty || features.contains { $0.rawValue == p[i].feature }) {
                sum += Double(hypotf(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y))
            }
            return sum
        }
    }
    /// The box around the print itself, without skirt and priming.
    var printed: Box {
        path.withPoints { p in
            var box = Box.empty
            for q in p where q.extrudes && q.feature != Feature.skirtBrim.rawValue && q.feature != Feature.other.rawValue { box.add(SIMD3(Double(q.x), Double(q.y), Double(q.z))) }
            return box
        }
    }
}

func expect(_ a: SIMD3<Double>, near b: SIMD3<Double>, by slack: Double, _ what: String, at location: SourceLocation = #_sourceLocation) {
    #expect(abs(a.x - b.x) < slack && abs(a.y - b.y) < slack && abs(a.z - b.z) < slack, "\(what): \(a) instead of \(b)", sourceLocation: location)
}
