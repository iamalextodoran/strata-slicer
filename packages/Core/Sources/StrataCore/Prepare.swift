import EngineKit
import Foundation

extension PrintObject {
    /// In the middle of the bed, standing on it.
    public static func centered(_ mesh: Mesh, name: String, on printer: Printer) -> PrintObject {
        let b = mesh.bounds
        return PrintObject(name: name, mesh: mesh, placement: Placement(x: printer.width / 2 - b.center.x, y: printer.depth / 2 - b.center.y, z: -b.min.z))
    }
}

extension SliceJob {
    /// A name that says what's inside, like `0.2mm_15pct_gyroid_bracket.gcode`. The numbers come first, because a printer's screen cuts long names.
    public var suggestedFileName: String {
        let s = settings, infill = s.number("infill")
        var parts = ["\(short(s.number("layerHeight")))mm"]
        if s.isOn("vase") { parts.append("vase") } else {
            parts.append("\(short(infill))pct")
            if infill > 0 { parts.append(s.choice("infillPattern")) }
        }
        var names: [String] = []
        for o in objects {
            let name = ModelFile.kinds.contains((o.name as NSString).pathExtension.lowercased()) ? (o.name as NSString).deletingPathExtension : o.name
            if !names.contains(name) { names.append(name) }
        }
        var safe = (names.first ?? "print").map { $0.isLetter || $0.isNumber || "._".contains($0) ? $0 : "-" }.reduce(into: "") { if !($1 == "-" && $0.last == "-") { $0.append($1) } }
        while let c = safe.first, "-.".contains(c) { safe.removeFirst() }
        while let c = safe.last, "-.".contains(c) { safe.removeLast() }
        parts.append((safe.isEmpty ? "print" : String(safe.prefix(60))) + (names.count > 1 ? "+\(names.count - 1)" : ""))
        return parts.joined(separator: "_") + ".gcode"
    }
}

/// `1 h 25 min`, `42 min`, `50 s`
public func duration(_ seconds: Double) -> String {
    if seconds < 90 { return "\(Int(seconds.rounded())) s" }
    let minutes = Int((seconds / 60).rounded())
    return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
}
