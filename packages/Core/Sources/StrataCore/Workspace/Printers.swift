import EngineKit
import Foundation

extension Printer {
    /// A printer that isn't in the library: `base`'s G-code, with its moves fitted to this bed, and heat limits that suit a simple hotend.
    public static func custom(_ name: String, width: Double, depth: Double, height: Double, maxNozzleTemp: Double, maxBedTemp: Double, from base: Printer) -> Printer {
        var p = base
        p.name = name; p.width = width; p.depth = depth; p.height = height
        p.maxNozzleTemp = maxNozzleTemp; p.maxBedTemp = maxBedTemp; p.maxChamberTemp = 0
        p.heads = 1; p.moreNozzles = []; p.headGcode = []; p.beyondBed = 0; p.homesItself = false; p.untested = true
        // two purge lines up the left edge, as long as the bed has room for
        let from = min(20, depth / 4), to = max(from, min(150, depth - 20)), length = to - from
        func n(_ v: Double) -> String { short(v, digits: 2) }
        p.startGcode = [
            "M140 S{first_layer_bed_temp} ; start heating the bed",
            "M104 S150 ; warm the nozzle, but not enough to ooze while probing",
            "M190 S{first_layer_bed_temp} ; wait for the bed",
            "G28 ; home",
            "G90 ; absolute positions",
            "M83 ; relative extrusion",
            "G1 Z5 F600",
            "G1 X2 Y\(n(from)) F6000 ; go to the left edge",
            "M109 S{first_layer_temp} ; wait for the nozzle",
            "G1 Z0.28 F600",
            "G1 Y\(n(to)) E\(n(length * 0.092)) F1500 ; purge line 1",
            "G1 X2.4 F3000",
            "G1 Y\(n(from)) E\(n(length * 0.077)) F1500 ; purge line 2",
            "G1 Z1 F600 ; lift before the first move",
        ]
        p.endGcode = [
            "G1 Z{end_z} F600 ; lift the nozzle, but never past the top of the printer",
            "G1 X0 Y\(n(depth)) F3000 ; bring the print forward",
            "M106 S0 ; fan off",
            "M104 S0 ; nozzle off",
            "M140 S0 ; bed off",
            "M84 X Y E ; motors off, except Z",
        ]
        return p
    }

    /// For a printer saved by an older Strata: what the built-in one of that name has learned since, and heads that weren't told to cool down.
    mutating func bringUpToDate(from builtIn: Printer?) {
        if let builtIn { homesItself = homesItself || builtIn.homesItself; untested = builtIn.untested }
        guard heads > 1 else { return }
        startGcode = startGcode.map { $0 == "M104 S{first_layer_temp} ; start heating the nozzle" ? "M104 S{first_layer_temp} T{first_tool} ; start heating the nozzle that prints first" : $0 }
        endGcode = endGcode.flatMap { $0 == "M104 S0 ; nozzle off" ? (0..<heads).map { "M104 S0 T\($0) ; nozzle \($0 + 1) off" } : [$0] }
    }
}
