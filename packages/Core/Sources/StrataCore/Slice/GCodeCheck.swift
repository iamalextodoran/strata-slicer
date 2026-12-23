import EngineKit
import Foundation

/// Reads finished G-code the way the printer will, and looks for what could hurt it.
public enum GCodeCheck {
    /// No matter what a printer's settings say.
    public static let hottestNozzle = 300.0, hottestBed = 120.0, hottestChamber = 70.0
    /// A skirt may stick out a few mm, which most printers have room for. Past this, in mm, the nozzle would hit something.
    static let mostOutside = 10.0

    public struct Report: Sendable, Equatable {
        /// Could hurt the printer. Never saved.
        public var dangers: [String] = []
        /// Moves that leave the bed a little.
        public var warnings: [String] = []
    }

    public static func scan(_ file: URL, _ p: Printer) throws -> Report {
        try Data(contentsOf: file, options: .alwaysMapped).withUnsafeBytes { read($0.bindMemory(to: UInt8.self)).report(p) }
    }
    /// What's too hot, for a piece of G-code that someone typed.
    static func tooHot(_ lines: [String], _ p: Printer) -> String? {
        Array(lines.joined(separator: "\n").utf8).withUnsafeBufferPointer { read($0).tooHot(p).first }
    }

    /// What the G-code does.
    private struct Found {
        var low = SIMD3<Double>.zero, high = SIMD3<Double>.zero
        var nozzle = 0.0, bed = 0.0, chamber = 0.0
        /// What's still heating at the end. The nozzles are by head.
        var nozzlesOn: [Int: Double] = [:], bedOn = 0.0, chamberOn = 0.0
        var movesBeforeHoming = false, inches = false

        func tooHot(_ p: Printer) -> [String] {
            var out: [String] = []
            let nozzleLimit = min(hottestNozzle, p.maxNozzleTemp), bedLimit = min(hottestBed, p.maxBedTemp), chamberLimit = min(hottestChamber, p.maxChamberTemp)
            if nozzle > nozzleLimit { out.append("The G-code would heat the nozzle to \(short(nozzle)) °C. The most is \(short(nozzleLimit)) °C.") }
            if chamber > chamberLimit { out.append(p.maxChamberTemp == 0 ? "The G-code would heat a chamber to \(short(chamber)) °C, but \(p.name) has no chamber heater." : "The G-code would heat the chamber to \(short(chamber)) °C. The most is \(short(chamberLimit)) °C.") }
            if bed > bedLimit { out.append("The G-code would heat the bed to \(short(bed)) °C. The most is \(short(bedLimit)) °C.") }
            return out
        }
        func report(_ p: Printer) -> Report {
            var r = Report(dangers: tooHot(p))
            if inches { r.dangers.append("The G-code switches to inches (G20). Strata's sizes are in mm.") }
            if movesBeforeHoming && !p.homesItself { r.dangers.append("The nozzle would move before the printer knows where it is. Put G28, or your printer's own start macro, before the first move in the start G-code.") }
            let hot = nozzlesOn.filter { $0.value > 0 }.keys.sorted()
            if !hot.isEmpty { r.dangers.append("The nozzle\(hot.count > 1 || hot[0] > 0 ? " of head \(hot.map { "\($0 + 1)" }.joined(separator: " and "))" : "") would stay hot after the print. Add M104 S0 to the end G-code\(hot.count > 1 || hot[0] > 0 ? ", with T and the head's number from 0" : "").") }
            if bedOn > 0 { r.dangers.append("The bed would stay hot after the print. Add M140 S0 to the end G-code.") }
            if chamberOn > 0 { r.dangers.append("The chamber heater would stay on after the print. Add M141 S0 to the end G-code.") }
            // a little past the edge is a warning, far past it isn't
            let e = 0.05 + max(0, p.beyondBed)
            func outside(_ by: Double, _ text: String) { if by > mostOutside { r.dangers.append(text) } else { r.warnings.append(text) } }
            let x = max(-low.x, high.x - p.width), y = max(-low.y, high.y - p.depth)
            if x > e { outside(x, "The nozzle would go \(-low.x == x ? "left of the bed, to x \(short(low.x, digits: 1))" : "right of the bed, to x \(short(high.x, digits: 1))") mm.") }
            if y > e { outside(y, "The nozzle would go \(-low.y == y ? "in front of the bed, to y \(short(low.y, digits: 1))" : "behind the bed, to y \(short(high.y, digits: 1))") mm.") }
            if low.z < -0.05 { r.dangers.append("The nozzle would go into the bed, to z \(short(low.z)) mm.") }
            if high.z > p.height + 0.05 { r.dangers.append("The nozzle would go up to \(short(high.z, digits: 1)) mm. The printer stops at \(short(p.height)) mm.") }
            return r
        }
    }

    private static func read(_ b: UnsafeBufferPointer<UInt8>) -> Found {
        var f = Found(), i = 0, at = SIMD3<Double>.zero, relative = false, homed = false, head = 0
        let n = b.count
        guard let base = b.baseAddress else { return f }

        func skipSpaces(_ j: inout Int) { while j < n, b[j] == 32 || b[j] == 9 { j += 1 } }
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
        func isLetter(_ j: Int) -> Bool { j < n && (65...90).contains(b[j] & 0xDF) }

        while i < n {
            skipSpaces(&i)
            guard i < n else { break }
            // a line number before the command
            if b[i] & 0xDF == 78 { var j = i + 1; if number(&j) != nil { skipSpaces(&j); i = j; guard i < n else { break } } }
            var j = i + 1
            let kind = b[i] & 0xDF                              // capitals or not
            if isLetter(i), isLetter(i + 1) || (i + 1 < n && b[i + 1] == 95) {
                var end = i
                while end < n, b[end] != 10, b[end] != 13, b[end] != 59 { end += 1 }
                macro(String(decoding: b[i..<end], as: UTF8.self).uppercased(), &f, &homed)
            } else if kind == 84, let t = number(&j) {
                if t >= 0 && t < 100 { head = Int(t) }
            } else if kind == 71 || kind == 77, let code = number(&j) {
                let isMove = kind == 71 && code >= 0 && code <= 3 && code == code.rounded(), isHeat = kind == 77 && [104, 109, 140, 190, 141, 191, 303].contains(code)
                if isMove || isHeat || (kind == 71 && code == 92) {
                    var target = at, sideways = false, up = false, heat: Double?, of = head
                    while j < n, b[j] != 10, b[j] != 59 {
                        let letter = b[j] & 0xDF
                        j += 1
                        guard letter >= 65 && letter <= 90 else { continue }
                        var k = j
                        skipSpaces(&k)
                        guard let v = number(&k) else { continue }
                        j = k
                        if isHeat {
                            if letter == 83 || letter == 82 { heat = v } else if letter == 84, v >= 0 && v < 100 { of = Int(v) }
                            continue
                        }
                        if letter >= 88 && letter <= 90 {
                            let a = Int(letter) - 88
                            target[a] = relative && isMove ? at[a] + v : v
                            if a == 2 { up = true } else { sideways = true }
                        }
                    }
                    if let heat {
                        switch code {
                        case 104, 109: f.nozzle = max(f.nozzle, heat); f.nozzlesOn[of] = heat
                        case 140, 190: f.bed = max(f.bed, heat); f.bedOn = heat
                        case 141, 191: f.chamber = max(f.chamber, heat); f.chamberOn = heat
                        default: f.nozzle = max(f.nozzle, heat)             // M303 tunes a heater, and turns it off itself
                        }
                    }
                    // lifting a little before homing is fine
                    if isMove, !homed, sideways || (up && !(relative && target.z > at.z)) { f.movesBeforeHoming = true }
                    at = target
                    if isMove { f.low = pointwiseMin(f.low, at); f.high = pointwiseMax(f.high, at) }
                } else if kind == 71 { if code == 90 { relative = false } else if code == 91 { relative = true } else if code == 28 { at = .zero; homed = true } else if code == 20 { f.inches = true } }
            }
            guard let end = memchr(base + i, 10, n - i) else { break }
            i = UnsafePointer(end.assumingMemoryBound(to: UInt8.self)) - base + 1
        }
        return f
    }

    /// A command with a name, as Klipper has them. What the printer's own macros do can't be seen, so their names have to do:
    /// one that starts the print homes, and one that ends it turns the heaters off.
    private static func macro(_ line: String, _ f: inout Found, _ homed: inout Bool) {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard let name = words.first else { return }
        let parts = name.split(separator: "_")
        guard !parts.contains("OBJECT") else { return }                 // EXCLUDE_OBJECT_START and _END are around every model
        func has(_ word: String) -> Bool { parts.contains { $0.hasPrefix(word) || $0.hasSuffix(word) } }
        let ends = has("END") || parts.contains("OFF") || parts.contains("FINISH")
        if has("START") || has("HOME") || has("HOMING") { homed = true }
        if ends { f.nozzlesOn = [:]; f.bedOn = 0; f.chamberOn = 0 }
        var values: [Substring: Substring] = [:]
        for w in words.dropFirst() { let kv = w.split(separator: "=", maxSplits: 1); if kv.count == 2 { values[kv[0]] = kv[1] } }
        func heat(_ which: Substring, _ v: Double, stays: Bool) {
            if which.contains("BED") { f.bed = max(f.bed, v); if stays { f.bedOn = v } }
            else if which.contains("CHAMBER") { f.chamber = max(f.chamber, v); if stays { f.chamberOn = v } }
            else { f.nozzle = max(f.nozzle, v); if stays { f.nozzlesOn[Int(which.drop { !$0.isNumber }) ?? 0] = v } }
        }
        if name == "SET_HEATER_TEMPERATURE" {
            if let h = values["HEATER"] { heat(h, values["TARGET"].flatMap { Double($0) } ?? 0, stays: true) }
            return
        }
        guard !name.contains("FAN") else { return }
        let heaters = ["EXTRUDER", "HOTEND", "NOZZLE", "TOOL", "BED", "CHAMBER"]
        for (key, value) in values {
            guard let v = Double(value), key == "TEMP" || heaters.contains(where: { key.contains($0) }) && (key.contains("TEMP") || heaters.contains(String(key))) else { continue }
            heat(key, v, stays: !ends)
        }
    }
}
