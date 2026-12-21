import EngineKit
import Foundation

/// Reads finished G-code the way the printer will, and looks for what could hurt it.
public enum GCodeCheck {
    /// No matter what a printer's settings say.
    public static let hottestNozzle = 300.0, hottestBed = 120.0, hottestChamber = 70.0

    public struct Report: Sendable, Equatable {
        /// Too hot. Never saved.
        public var dangers: [String] = []
        /// Moves that leave the bed or go too high.
        public var warnings: [String] = []
    }

    public static func scan(_ file: URL, _ p: Printer) throws -> Report {
        try Data(contentsOf: file, options: .alwaysMapped).withUnsafeBytes { scan($0.bindMemory(to: UInt8.self), p) }
    }
    /// The first line that's too hot, for G-code someone typed.
    static func tooHot(_ lines: [String], _ p: Printer) -> String? { Array(lines.joined(separator: "\n").utf8).withUnsafeBufferPointer { scan($0, p).dangers.first } }

    private static func scan(_ b: UnsafeBufferPointer<UInt8>, _ p: Printer) -> Report {
        var i = 0, at = SIMD3<Double>.zero, low = SIMD3<Double>.zero, high = SIMD3<Double>.zero, nozzle = 0.0, bed = 0.0, chamber = 0.0, relative = false
        let n = b.count
        guard let base = b.baseAddress else { return Report() }

        /// Reads the number at j and moves past it. nil if there's none.
        func number(_ j: inout Int) -> Double? {
            var v = 0.0, scale = 0.0, negative = false, any = false
            if j < n, b[j] == 45 || b[j] == 43 { negative = b[j] == 45; j += 1 }
            while j < n {
                let c = b[j]
                if c >= 48 && c <= 57 { any = true; if scale == 0 { v = v * 10 + Double(c - 48) } else { v += Double(c - 48) * scale; scale /= 10 } }
                else if c == 46 && scale == 0 { scale = 0.1 } else { break }
                j += 1
            }
            return any ? (negative ? -v : v) : nil
        }

        while i < n {
            while i < n, b[i] == 32 || b[i] == 9 { i += 1 }
            guard i < n else { break }
            var j = i + 1
            let kind = b[i] & 0xDF                              // capitals or not
            if kind == 71 || kind == 77, let code = number(&j) {
                let isMove = kind == 71 && code >= 0 && code <= 3 && code == code.rounded(), isHeat = kind == 77 && [104, 109, 140, 190, 141, 191].contains(code)
                if isMove || isHeat || (kind == 71 && code == 92) {
                    var target = at
                    while j < n, b[j] != 10, b[j] != 59 {
                        let letter = b[j] & 0xDF
                        j += 1
                        guard letter >= 65 && letter <= 90, let v = number(&j) else { continue }
                        if isHeat { if letter == 83 || letter == 82 { if code < 140 { nozzle = max(nozzle, v) } else if code == 141 || code == 191 { chamber = max(chamber, v) } else { bed = max(bed, v) } }; continue }
                        if letter >= 88 && letter <= 90 { let a = Int(letter) - 88; target[a] = relative && isMove ? at[a] + v : v }
                    }
                    at = target
                    if isMove { low = pointwiseMin(low, at); high = pointwiseMax(high, at) }
                } else if kind == 71 { if code == 90 { relative = false } else if code == 91 { relative = true } else if code == 28 { at = .zero } }
            }
            guard let end = memchr(base + i, 10, n - i) else { break }
            i = UnsafePointer(end.assumingMemoryBound(to: UInt8.self)) - base + 1
        }

        var r = Report()
        let nozzleLimit = min(hottestNozzle, p.maxNozzleTemp), bedLimit = min(hottestBed, p.maxBedTemp)
        if nozzle > nozzleLimit { r.dangers.append("The G-code would heat the nozzle to \(short(nozzle)) °C. The most is \(short(nozzleLimit)) °C.") }
        let chamberLimit = min(hottestChamber, p.maxChamberTemp)
        if chamber > chamberLimit { r.dangers.append(p.maxChamberTemp == 0 ? "The G-code would heat a chamber to \(short(chamber)) °C, but \(p.name) has no chamber heater." : "The G-code would heat the chamber to \(short(chamber)) °C. The most is \(short(chamberLimit)) °C.") }
        if bed > bedLimit { r.dangers.append("The G-code would heat the bed to \(short(bed)) °C. The most is \(short(bedLimit)) °C.") }
        let e = 0.05 + max(0, p.beyondBed)
        if low.x < -e || high.x > p.width + e { r.warnings.append("The nozzle would go \(low.x < -e ? "left of the bed, to x \(short(low.x, digits: 1))" : "right of the bed, to x \(short(high.x, digits: 1))") mm.") }
        if low.y < -e || high.y > p.depth + e { r.warnings.append("The nozzle would go \(low.y < -e ? "in front of the bed, to y \(short(low.y, digits: 1))" : "behind the bed, to y \(short(high.y, digits: 1))") mm.") }
        if low.z < -e { r.warnings.append("The nozzle would go below the bed, to z \(short(low.z)) mm.") }
        if high.z > p.height + e { r.warnings.append("The nozzle would go up to \(short(high.z, digits: 1)) mm. The printer stops at \(short(p.height)) mm.") }
        return r
    }
}
