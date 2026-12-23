import EngineKit
import Foundation
import simd

extension ThreeMF {
    /// The models as they stand on the bed, with their heads and painting, for another slicer. Only shapes and heads: a printer, a
    /// filament or print settings in here would replace what's picked in the other slicer.
    static func write(_ models: [Model]) -> Data {
        var xml = Data(), config = Data()
        func put(_ s: String) { xml.append(contentsOf: s.utf8) }
        func note(_ s: String) { config.append(contentsOf: s.utf8) }
        put("""
            <?xml version="1.0" encoding="UTF-8"?>
            <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
             <metadata name="Application">Strata Slicer</metadata>
             <resources>\n
            """)
        note("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n")
        for (n, m) in models.enumerated() {
            let id = n + 1, (v, t) = m.placedTriangles(), c = m.bounds.center, name = escaped(m.name)
            put("  <object id=\"\(id)\" name=\"\(name)\" type=\"model\">\n   <mesh>\n    <vertices>\n")
            // corners in the same spot become one: other slicers take two for a crack and warn about the model
            var spots: [SIMD3<Float>: Int] = [:], corner: [Int] = []
            for i in stride(from: 0, to: v.count, by: 3) {
                let p = SIMD3(Float(Double(v[i]) - c.x), Float(Double(v[i + 1]) - c.y), Float(Double(v[i + 2]) - c.z)), n = spots[p] ?? spots.count
                if n == spots.count { spots[p] = n; put("     <vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>\n") }
                corner.append(n)
            }
            put("    </vertices>\n    <triangles>\n")
            let codes = (0...64).map { $0 == 0 ? "" : " paint_color=\"\(paintCode($0))\"" }
            for i in 0..<t.count / 3 {
                let a = corner[Int(t[i * 3])], b = corner[Int(t[i * 3 + 1])], c = corner[Int(t[i * 3 + 2])]
                if a != b && b != c && c != a { put("     <triangle v1=\"\(a)\" v2=\"\(b)\" v3=\"\(c)\"\(codes[Int(m.paint?[i] ?? 0)])/>\n") }
            }
            put("    </triangles>\n   </mesh>\n  </object>\n")
            let head = "<metadata key=\"extruder\" value=\"\(m.head + 1)\"/>"
            note(" <object id=\"\(id)\">\n  <metadata key=\"name\" value=\"\(name)\"/>\n  \(head)\n  <part id=\"\(id)\" subtype=\"normal_part\">\n   <metadata key=\"name\" value=\"\(name)\"/>\n   \(head)\n  </part>\n </object>\n")
        }
        put(" </resources>\n <build>\n")
        for (n, m) in models.enumerated() { let c = m.bounds.center; put("  <item objectid=\"\(n + 1)\" transform=\"1 0 0 0 1 0 0 0 1 \(c.x) \(c.y) \(c.z)\" printable=\"1\"/>\n") }
        put(" </build>\n</model>\n")
        note("</config>\n")
        return Zip.pack([
            ("[Content_Types].xml", Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/><Default Extension="config" ContentType="text/xml"/></Types>
                """.utf8)),
            ("_rels/.rels", Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
                """.utf8)),
            ("3D/3dmodel.model", xml),
            ("Metadata/model_settings.config", config),
        ])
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
