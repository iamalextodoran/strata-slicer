import EngineKit
import Foundation
import simd

extension ThreeMF {
    /// The models as they stand on the bed, with their heads and painting, for another slicer. Only shapes and heads: a printer, a
    /// filament or print settings in here would replace what's picked in the other slicer.
    static func write(_ models: [Model]) -> Data { write([("", models)], bed: .zero) }

    /// The same for several plates. The common kind of slicer keeps them in rows next to each other, a fifth of a bed apart, so they're written like that.
    static func write(_ plates: [(name: String, models: [Model])], bed: SIMD2<Double>, more: [(name: String, data: Data)] = []) -> Data {
        var xml = Data(), config = Data()
        let models = plates.enumerated().flatMap { i, p in p.models.map { (plate: i, model: $0) } }, isSeveral = plates.count > 1
        func center(_ n: Int) -> SIMD3<Double> { let o = origin(plate: models[n].plate, of: plates.count, bed: bed); return models[n].model.bounds.center + SIMD3(o.x, o.y, 0) }
        func put(_ s: String) { xml.append(contentsOf: s.utf8) }
        func note(_ s: String) { config.append(contentsOf: s.utf8) }
        put("""
            <?xml version="1.0" encoding="UTF-8"?>
            <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
             <metadata name="Application">Strata Slicer</metadata>\n
            """)
        // how the other slicer knows a file that brings plates but no printer: the user's own stays. It wants to see a setting, and takes none unless they're listed.
        if isSeveral { put(" <metadata name=\"orca_published\">1</metadata>\n <metadata name=\"orca_published_config\">layer_height = 0.2</metadata>\n") }
        put(" <resources>\n")
        note("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n")
        for (n, item) in models.enumerated() {
            let m = item.model, id = n + 1, (v, t) = m.placedTriangles(), c = m.bounds.center, name = escaped(m.name)
            put("  <object id=\"\(id)\" name=\"\(name)\" type=\"model\">\n   <mesh>\n    <vertices>\n")
            // corners in the same spot become one: other slicers take two for a crack and warn about the model
            var spots: [SIMD3<Float>: Int] = [:], corner: [Int] = []
            for i in stride(from: 0, to: v.count, by: 3) {
                let p = SIMD3(Float(Double(v[i]) - c.x), Float(Double(v[i + 1]) - c.y), Float(Double(v[i + 2]) - c.z)), n = spots[p] ?? spots.count
                if n == spots.count { spots[p] = n; put("     <vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>\n") }
                corner.append(n)
            }
            put("    </vertices>\n    <triangles>\n")
            func codes(_ name: String, _ most: Int) -> [String] { (0...most).map { $0 == 0 ? "" : " \(name)=\"\(paintCode($0))\"" } }
            let colors = codes("paint_color", 64), seams = codes("paint_seam", 2), supports = codes("paint_supports", 2)
            for i in 0..<t.count / 3 {
                let a = corner[Int(t[i * 3])], b = corner[Int(t[i * 3 + 1])], c = corner[Int(t[i * 3 + 2])]
                if a != b && b != c && c != a { put("     <triangle v1=\"\(a)\" v2=\"\(b)\" v3=\"\(c)\"\(supports[Int(m.supportPaint?[i] ?? 0)])\(seams[Int(m.seam?[i] ?? 0)])\(colors[Int(m.paint?[i] ?? 0)])/>\n") }
            }
            put("    </triangles>\n   </mesh>\n  </object>\n")
            let head = "<metadata key=\"extruder\" value=\"\(m.head + 1)\"/>"
            note(" <object id=\"\(id)\">\n  <metadata key=\"name\" value=\"\(name)\"/>\n  \(head)\n  <part id=\"\(id)\" subtype=\"normal_part\">\n   <metadata key=\"name\" value=\"\(name)\"/>\n   \(head)\n  </part>\n </object>\n")
        }
        put(" </resources>\n <build>\n")
        for n in models.indices { let c = center(n); put("  <item objectid=\"\(n + 1)\" transform=\"1 0 0 0 1 0 0 0 1 \(c.x) \(c.y) \(c.z)\" printable=\"1\"/>\n") }
        put(" </build>\n</model>\n")
        if isSeveral {
            for (i, p) in plates.enumerated() {
                note(" <plate>\n  <metadata key=\"plater_id\" value=\"\(i + 1)\"/>\n  <metadata key=\"plater_name\" value=\"\(escaped(p.name))\"/>\n  <metadata key=\"locked\" value=\"false\"/>\n")
                for (n, m) in models.enumerated() where m.plate == i {
                    note("  <model_instance>\n   <metadata key=\"object_id\" value=\"\(n + 1)\"/>\n   <metadata key=\"instance_id\" value=\"0\"/>\n   <metadata key=\"identify_id\" value=\"\(n + 1)\"/>\n  </model_instance>\n")
                }
                note(" </plate>\n")
            }
        }
        note("</config>\n")
        return Zip.pack([
            ("[Content_Types].xml", Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/><Default Extension="config" ContentType="text/xml"/><Default Extension="json" ContentType="application/json"/><Default Extension="mesh" ContentType="application/octet-stream"/></Types>
                """.utf8)),
            ("_rels/.rels", Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
                """.utf8)),
            ("3D/3dmodel.model", xml),
            ("Metadata/model_settings.config", config),
        ] + more)
    }

    /// Where a plate's front-left corner is in a file with several.
    static func origin(plate i: Int, of count: Int, bed: SIMD2<Double>) -> SIMD2<Double> {
        let across = Int(Double(count).squareRoot().rounded(.up))
        return SIMD2(Double(i % across) * bed.x * 1.2, -Double(i / across) * bed.y * 1.2)
    }

    /// How a triangle painted all over with a head, from 1, is written: 4, 8, 0C, 1C … EC, 0FC, 1FC …
    static func paintCode(_ head: Int) -> String {
        func hex(_ n: Int) -> String { String(n, radix: 16, uppercase: true) }
        return head < 3 ? hex(head * 4) : head < 18 ? hex(head - 3) + "C" : hex(head - 18) + "FC"
    }
    /// The other way around. nil if the triangle is painted in smaller pieces.
    static func head(paintCode v: Int) -> Int? {
        switch v {
        case 4, 8: v / 4
        case 0..<0xFC where v & 0xF == 0xC: v >> 4 + 3
        case 0..<0x1000 where v & 0xFF == 0xFC: v >> 8 + 18
        default: nil
        }
    }

    private static func escaped(_ s: String) -> String {
        String(s.unicodeScalars.filter { $0.value >= 32 }.map(Character.init)).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension Zip {
    /// A ZIP with these files in it.
    static func pack(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), list = Data()
        func put(_ v: Int, _ bytes: Int, _ d: inout Data) { for i in 0..<bytes { d.append(UInt8(truncatingIfNeeded: v >> (i * 8))) } }
        for (name, data) in files {
            let small = deflated(data), body = small ?? data, at = out.count
            func facts(_ d: inout Data) {
                put(20, 2, &d); put(0x800, 2, &d); put(small == nil ? 0 : 8, 2, &d); put(0, 2, &d); put(0x21, 2, &d)       // names in UTF-8, 1 January 1980
                put(Int(checksum(data)), 4, &d); put(body.count, 4, &d); put(data.count, 4, &d); put(name.utf8.count, 2, &d); put(0, 2, &d)
            }
            put(0x0403_4B50, 4, &out); facts(&out); out.append(contentsOf: name.utf8); out.append(body)
            put(0x0201_4B50, 4, &list); put(20, 2, &list); facts(&list); put(0, 2, &list); put(0, 2, &list); put(0, 2, &list); put(0, 4, &list); put(at, 4, &list)
            list.append(contentsOf: name.utf8)
        }
        let at = out.count
        out.append(list)
        put(0x0605_4B50, 4, &out); put(0, 4, &out); put(files.count, 2, &out); put(files.count, 2, &out); put(list.count, 4, &out); put(at, 4, &out); put(0, 2, &out)
        return out
    }

    private static let table: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ c >> 1 : c >> 1 } }
    static func checksum(_ d: Data) -> UInt32 {
        let table = table
        return ~d.withUnsafeBytes { $0.reduce(~UInt32(0)) { table[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ $0 >> 8 } }
    }
}
