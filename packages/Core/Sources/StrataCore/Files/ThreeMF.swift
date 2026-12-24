import EngineKit
import Foundation
import simd

/// Reads the models in a 3MF file: shapes, parts and where they sit, and which head each part prints with if the slicer
/// saved it. Their other settings are left alone.
public enum ThreeMF {
    public static func read(_ data: Data, name: String) throws -> [ModelFile.Content] { try open(data, name: name).models }

    public static func open(_ data: Data, name: String) throws -> ModelFile.Opened {
        guard let zip = Zip(data) else { throw Refusal("\(name) isn't a 3MF file, or it's cut short.") }
        let main = zip.file("_rels/.rels").flatMap(Self.startPart) ?? "3D/3dmodel.model"
        var parts: [String: Part] = [:]
        func part(_ path: String) throws -> Part {
            let key = path.hasPrefix("/") ? String(path.dropFirst()) : path
            if let p = parts[key] { return p }
            guard let xml = zip.file(key) else { throw Refusal("\(name) is damaged: \(key) is missing.") }
            let p = try Part(xml, file: name)
            parts[key] = p
            return p
        }

        let root = try part(main)
        var vertices: [Float] = [], indices: [UInt32] = []
        let config = zip.file("Metadata/model_settings.config"), saved = config.map(Self.heads) ?? [:], plates = config.map(Self.plates) ?? []
        let bed = zip.file("Metadata/project_settings.config").flatMap(Self.bed) ?? SIMD2.zero
        /// How many times each object was there so far.
        var copies: [Int: Int] = [:]
        /// The heads of one model's parts, by part, in the order they're listed. Two parts with the same shape can share a number.
        var partHeads: [Int: [Int?]] = [:]
        /// The model's triangles so far: which head, and how many.
        var runs: [(head: Int, paint: [UInt8]?, triangles: Int)] = []
        /// Where the seam and supports go, for the same triangles.
        var seam: [UInt8] = [], supportPaint: [UInt8] = []
        /// Whether some triangles are painted in smaller pieces than they are.
        var finer = false
        /// Parts can be made of other parts. Puts all triangles in one list.
        func collect(_ id: Int, _ path: String, _ m: simd_double4x4, head: Int, depth: Int) throws {
            guard depth < 32 else { throw Refusal("\(name) is damaged: a part contains itself.") }
            var head = head
            if let own = partHeads[id]?.first { head = own ?? head; if partHeads[id]!.count > 1 { partHeads[id]!.removeFirst() } }
            let p = try part(path)
            guard let o = p.objects[id] else { throw Refusal("\(name) is damaged: part \(id) is missing.") }
            // blockers, enforcers and modifiers from other slicers aren't part of the print
            if o.type != "model" && o.type != "" && o.type != "solidsupport" { return }
            let first = UInt32(vertices.count / 3), turned = m.upperLeft.determinant < 0
            guard vertices.count + o.vertices.count < 300_000_000, indices.count + o.triangles.count < 600_000_000 else { throw Refusal("\(name) is too big.") }
            vertices.reserveCapacity(vertices.count + o.vertices.count)
            for i in stride(from: 0, to: o.vertices.count, by: 3) {
                let v = m * SIMD4(o.vertices[i], o.vertices[i + 1], o.vertices[i + 2], 1)
                vertices.append(Float(v.x)); vertices.append(Float(v.y)); vertices.append(Float(v.z))
            }
            indices.reserveCapacity(indices.count + o.triangles.count)
            for i in stride(from: 0, to: o.triangles.count, by: 3) {
                indices.append(first + o.triangles[i])
                indices.append(first + o.triangles[turned ? i + 2 : i + 1]); indices.append(first + o.triangles[turned ? i + 1 : i + 2])
            }
            if !o.triangles.isEmpty { runs.append((head, o.paint.contains { $0 != 0 } ? o.paint : nil, o.triangles.count / 3)); seam += o.seam; supportPaint += o.supportPaint; finer = finer || o.isFiner }
            for c in o.components { try collect(c.object, c.path ?? path, m * c.transform, head: head, depth: depth + 1) }
        }

        let unit = simd_double4x4(diagonal: SIMD4(root.millimeters, root.millimeters, root.millimeters, 1))
        var found: [ModelFile.Content] = []
        for item in root.items {
            let copy = copies[item.object, default: 0]
            copies[item.object] = copy + 1
            guard item.printable else { continue }
            vertices = []; indices = []; runs = []; seam = []; supportPaint = []
            let path = item.path ?? main, config = saved[item.object]
            partHeads = config?.parts ?? [:]
            try collect(item.object, path, unit * item.transform, head: config?.head ?? 0, depth: 0)
            if indices.isEmpty { continue }
            guard vertices.allSatisfy(\.isFinite) else { throw Refusal("\(name) has broken coordinates.") }
            let head = runs[0].head
            let mesh = Mesh(vertices: vertices, indices: indices)
            var new = ModelFile.Content(name: [try part(path).objects[item.object]?.name, config?.name].compactMap { $0 }.first { !$0.isEmpty } ?? "", mesh: mesh, head: head, paint: Model.joinedPaint(head: head, runs))
            new.seam = Model.painted(seam, count: mesh.triangleCount); new.supportPaint = Model.painted(supportPaint, count: mesh.triangleCount)
            if plates.count > 1 {
                new.plate = plates.firstIndex { $0.items.contains { $0.object == item.object && $0.copy == copy } } ?? 0
                if bed.min() > 0 { let c = mesh.bounds.center, o = origin(plate: new.plate, of: plates.count, bed: bed); new.spot = SIMD2(c.x - o.x, c.y - o.y) }
            }
            found.append(new)
        }
        guard !found.isEmpty else { throw Refusal("\(name) has no models in it.") }
        var opened = ModelFile.Opened(file: name, models: found, colors: zip.file("Metadata/project_settings.config").map(Self.colors) ?? [:],
                     notes: finer ? ["Some of the painting in \(name) was made with a fine brush, which Strata can't read. Those spots stay unpainted."] : [])
        if Set(found.map(\.plate)).count > 1 { opened.plates = plates.map(\.name); opened.bed = bed } else { for i in opened.models.indices { opened.models[i].plate = 0; opened.models[i].spot = nil } }
        do { opened.project = try Project.read(zip, name: name) } catch { opened.notes.append(error.localizedDescription) }
        return opened
    }

    /// The plates of a file from another slicer, and which copy of which object stands on each.
    private static func plates(_ config: Data) -> [(name: String, items: [(object: Int, copy: Int)])] {
        var all: [(name: String, items: [(object: Int, copy: Int)])] = [], inPlate = false, inItem = false
        XML.walk(config) { tag, a in
            switch tag {
            case "plate": all.append(("", [])); inPlate = true; inItem = false
            case "object", "assemble": inPlate = false
            case "model_instance": inItem = inPlate; if inPlate { all[all.count - 1].items.append((-1, 0)) }
            case "metadata" where inPlate:
                let p = all.count - 1, value = a["value"] ?? ""
                if inItem {
                    let i = all[p].items.count - 1
                    if a["key"] == "object_id" { all[p].items[i].object = Int(value) ?? -1 }
                    if a["key"] == "instance_id" { all[p].items[i].copy = Int(value) ?? 0 }
                } else if a["key"] == "plater_name" { all[p].name = String(ModelFile.safe(value.isEmpty ? " " : value).prefix(60)); if value.trimmingCharacters(in: .whitespaces).isEmpty { all[p].name = "" } }
            default: break
            }
            return true
        }
        return all
    }

    /// How big the bed is that the file was made for, from its corners like "256x256".
    private static func bed(_ config: Data) -> SIMD2<Double>? {
        guard let all = (try? JSONSerialization.jsonObject(with: config)) as? [String: Any], let corners = all["printable_area"] as? [String] else { return nil }
        let points = corners.compactMap { c -> SIMD2<Double>? in let n = c.split(separator: "x").compactMap { Double($0) }; return n.count == 2 && n.allSatisfy(\.isFinite) ? SIMD2(n[0], n[1]) : nil }
        guard points.count > 2 else { return nil }
        let size = SIMD2(points.map(\.x).max()! - points.map(\.x).min()!, points.map(\.y).max()! - points.map(\.y).min()!)
        return size.min() > 1 && size.max() < 5000 ? size : nil
    }

    /// The name of each object, and which head it and its parts print with, from 0. The file counts from 1, and 0 there means like the object.
    private static func heads(_ config: Data) -> [Int: (name: String, head: Int?, parts: [Int: [Int?]])] {
        var all: [Int: (name: String, head: Int?, parts: [Int: [Int?]])] = [:], object: Int?, part: Int?
        XML.walk(config) { tag, a in
            switch tag {
            case "object": object = a["id"].flatMap { Int($0) }; part = nil; if let object { all[object] = ("", nil, [:]) }
            case "part": part = a["id"].flatMap { Int($0) }; if let object, let part { all[object]?.parts[part, default: []].append(nil) }
            case "plate", "assemble": object = nil
            case "metadata":
                if a["key"] == "name", let object, part == nil { all[object]!.name = a["value"] ?? "" }
                guard a["key"] == "extruder", let object, let n = a["value"].flatMap({ Int($0) }), 1...64 ~= n else { break }
                if let part { all[object]!.parts[part]![all[object]!.parts[part]!.count - 1] = n - 1 } else { all[object]!.head = n - 1 }
            default: break
            }
            return true
        }
        return all
    }

    /// The filaments' colors, by head from 0. Some come with a transparency at the end, which a head doesn't have.
    private static func colors(_ config: Data) -> [Int: String] {
        guard let all = (try? JSONSerialization.jsonObject(with: config)) as? [String: Any], let list = all["filament_colour"] as? [String] else { return [:] }
        return Dictionary(uniqueKeysWithValues: list.enumerated().compactMap { i, c in
            let c = c.wholeMatch(of: /#[0-9A-Fa-f]{8}/) != nil ? String(c.prefix(7)) : c
            return Head.isColor(c) ? (i, c.uppercased()) : nil
        })
    }

    private static func startPart(_ rels: Data) -> String? {
        var target: String?
        XML.walk(rels) { tag, a in if tag == "Relationship", a["Type"]?.hasSuffix("/3dmodel") == true { target = a["Target"] }; return true }
        return target
    }

    struct Component { var object: Int, path: String?, transform: simd_double4x4 }
    struct Item { var object: Int, path: String?, transform: simd_double4x4, printable: Bool }
    struct Object { var name = "", type = "model", vertices: [Double] = [], triangles: [UInt32] = [], components: [Component] = []
        /// The head each triangle is painted with, from 1, or 0.
        var paint: [UInt8] = [], isFiner = false
        /// 1 for here, 2 for not here.
        var seam: [UInt8] = [], supportPaint: [UInt8] = []
    }

    /// One .model file inside the 3MF.
    final class Part {
        var millimeters = 1.0, objects: [Int: Object] = [:], items: [Item] = []

        init(_ xml: Data, file: String) throws {
            var current: (id: Int, object: Object)?, bad: String?
            func close() { if let c = current { objects[c.id] = c.object }; current = nil }
            XML.walk(xml, fast: ["vertex": ["x", "y", "z"], "triangle": ["v1", "v2", "v3", "paint_color", "paint_seam", "paint_supports"]]) { tag, numbers in
                if tag == "vertex" { current?.object.vertices += numbers } else {
                    guard let count = current.map({ $0.object.vertices.count / 3 }) else { return true }
                    guard numbers[..<3].allSatisfy({ $0 >= 0 && $0 < Double(count) }) else { bad = "a triangle uses a corner that isn't there"; return false }
                    current?.object.triangles += numbers[..<3].map { UInt32($0) }
                    func value(_ n: Double, most: Int) -> UInt8 {
                        guard n >= 0 else { return 0 }
                        guard let v = ThreeMF.head(paintCode: Int(n)), v <= most else { current?.object.isFiner = true; return 0 }
                        return UInt8(v)
                    }
                    let (color, seam, support) = (value(numbers[3], most: 255), value(numbers[4], most: 2), value(numbers[5], most: 2))
                    current?.object.paint.append(color); current?.object.seam.append(seam); current?.object.supportPaint.append(support)
                }
                return true
            } tag: { tag, a in
                switch tag {
                case "model":
                    self.millimeters = ["micron": 0.001, "millimeter": 1, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][a["unit"] ?? "millimeter"] ?? 1
                case "object":
                    close()
                    current = (Int(a["id"] ?? "") ?? -1, Object(name: a["name"] ?? "", type: a["type"] ?? "model"))
                case "component":
                    guard let id = Int(a["objectid"] ?? ""), let t = Self.transform(a["transform"]) else { bad = "a part has no number or a broken position"; return false }
                    current?.object.components.append(Component(object: id, path: a["path"], transform: t))
                case "item":
                    close()
                    guard let id = Int(a["objectid"] ?? ""), let t = Self.transform(a["transform"]) else { bad = "a model has no number or a broken position"; return false }
                    self.items.append(Item(object: id, path: a["path"], transform: t, printable: a["printable"] != "0" && a["printable"] != "false"))
                default: break
                }
                return true
            }
            close()
            if let bad { throw Refusal("\(file) is damaged: \(bad).") }
        }

        /// Twelve numbers: three for each axis, then the position.
        static func transform(_ text: String?) -> simd_double4x4? {
            guard let text else { return matrix_identity_double4x4 }
            let n = text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
            guard n.count == 12, n.allSatisfy(\.isFinite) else { return nil }
            return simd_double4x4(columns: (SIMD4(n[0], n[1], n[2], 0), SIMD4(n[3], n[4], n[5], 0), SIMD4(n[6], n[7], n[8], 0), SIMD4(n[9], n[10], n[11], 1)))
        }
    }
}

private extension simd_double4x4 {
    var upperLeft: simd_double3x3 {
        func top(_ c: SIMD4<Double>) -> SIMD3<Double> { SIMD3(c.x, c.y, c.z) }
        return simd_double3x3(columns: (top(columns.0), top(columns.1), top(columns.2)))
    }
}

/// Just enough XML: start tags and their attributes, without prefixes. Much faster than the system's reader, and it never loads anything from outside.
enum XML {
    static func walk(_ data: Data, tag: (String, [String: String]) -> Bool) { walk(data, fast: [:], numbers: { _, _ in true }, tag: tag) }

    /// Tags in `fast` only give the named numbers, in order.
    static func walk(_ data: Data, fast: [String: [String]], numbers: (String, [Double]) -> Bool, tag: (String, [String: String]) -> Bool) {
        let quick = fast.map { (name: $0.key, bytes: Array($0.key.utf8), wanted: $0.value.map { Array($0.utf8) }) }
        data.withUnsafeBytes { raw in
            var s = ByteScanner(raw.bindMemory(to: UInt8.self))
            let b = s.bytes
            func matches(_ word: [UInt8], _ from: Int, _ to: Int) -> Bool {
                guard to - from == word.count else { return false }
                for i in 0..<word.count where b[from + i] != word[i] { return false }
                return true
            }
            func afterPrefix(_ from: Int, _ to: Int) -> Int { var k = from; for i in from..<to where b[i] == 58 { k = i + 1 }; return k }
            while !s.done {
                while !s.done && s.here != 60 { s.at += 1 }
                s.at += 1
                if s.here == 33 {                                              // <!-- … --> can hold tags
                    if s.at + 2 < b.count && b[s.at + 1] == 45 && b[s.at + 2] == 45 {
                        s.at += 3
                        while s.at + 2 < b.count && !(b[s.at] == 45 && b[s.at + 1] == 45 && b[s.at + 2] == 62) { s.at += 1 }
                    }
                    continue
                }
                if s.here == 47 || s.here == 63 || s.done { continue }
                let start = s.at
                while !s.done && s.here > 32 && s.here != 62 && s.here != 47 { s.at += 1 }
                let name = afterPrefix(start, s.at), end = s.at
                let q = quick.first { matches($0.bytes, name, end) }
                var attributes: [String: String] = [:], values = [Double](repeating: .nan, count: q?.wanted.count ?? 0)
                while !s.done && s.here != 62 {
                    if s.here <= 32 || s.here == 47 { s.at += 1; continue }
                    let k = s.at
                    while !s.done && s.here != 61 && s.here != 62 && s.here > 32 { s.at += 1 }
                    let key = afterPrefix(k, s.at), keyEnd = s.at
                    while !s.done && s.here != 34 && s.here != 39 && s.here != 62 { s.at += 1 }
                    guard !s.done, s.here != 62 else { break }
                    let quote = s.here
                    s.at += 1
                    let v = s.at
                    if let q, let i = q.wanted.firstIndex(where: { matches($0, key, keyEnd) }) {
                        while s.here <= 32 && !s.done { s.at += 1 }
                        values[i] = q.name == "triangle" && i == 3 ? code(b, s.at, quote) : s.number() ?? .nan
                    }
                    while !s.done && s.here != quote { s.at += 1 }
                    if q == nil, s.at <= b.count { attributes[text(b, key, keyEnd)] = unescape(text(b, v, s.at)) }
                    s.at += 1
                }
                if let q {
                    if values.contains(where: \.isNaN) { values = values.map { $0.isNaN ? -1e300 : $0 } }
                    if !numbers(q.name, values) { return }
                } else if !tag(text(b, name, end), attributes) { return }
            }
        }
    }

    /// A short hexadecimal number up to the quote. Longer ones all count as 0, and none as no number.
    private static func code(_ b: UnsafeBufferPointer<UInt8>, _ from: Int, _ quote: UInt8) -> Double {
        var i = from, v = 0
        while i < b.count, b[i] != quote, i - from < 4 {
            guard let d = Character(UnicodeScalar(b[i])).hexDigitValue else { return 0 }
            v = v << 4 | d; i += 1
        }
        return i == from ? .nan : i - from == 4 ? 0 : Double(v)
    }

    private static func text(_ b: UnsafeBufferPointer<UInt8>, _ from: Int, _ to: Int) -> String { String(decoding: UnsafeBufferPointer(rebasing: b[from..<max(from, to)]), as: UTF8.self) }
    private static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
}
