import EngineKit
import Foundation

/// Opens any kind of model file.
public enum ModelFile {
    public static let kinds = ["stl", "obj", "3mf", "step", "stp"]

    public struct Content: Sendable {
        public var name: String, mesh: Mesh
        /// The head it prints with, from 0, and its painted triangles, like a `Model`'s.
        public var head = 0, paint: [UInt8]?
        /// Where the seam and supports go, like a `Model`'s.
        var seam: [UInt8]?, supportPaint: [UInt8]?
        /// The plate it was on, from 0, and where its middle was on that bed, in files with several.
        var plate = 0, spot: SIMD2<Double>?
        public init(name: String, mesh: Mesh, head: Int = 0, paint: [UInt8]? = nil) { self.name = name; self.mesh = mesh; self.head = head; self.paint = paint }

        /// The heads it needs, from 0.
        var heads: Set<Int> { Set((paint.map(Set.init) ?? [0]).map { $0 == 0 ? head : Int($0) - 1 }) }
        /// For a printer with this many heads: what's for a head it doesn't have prints with the first one.
        func fitted(heads count: Int) -> Content {
            guard let most = heads.max(), most >= count || head >= count else { return self }
            var c = self
            c.head = head < count ? head : 0
            let first: UInt8 = c.head == 0 ? 0 : 1
            c.paint = Model.joinedPaint(head: c.head, [(c.head, paint?.map { v in v == 0 ? (head < count ? 0 : first) : Int(v) > count ? first : v }, mesh.triangleCount)])
            return c
        }
    }
    /// Everything in a file.
    public struct Opened: Sendable {
        /// The file's name, for messages.
        public var file: String, models: [Content]
        /// The filaments' colors, by head from 0, if the file has them.
        public var colors: [Int: String] = [:]
        /// What couldn't stay as it was in the file.
        public var notes: [String] = []
        /// The names of the plates, if the models are on more than one, and how big that bed was.
        var plates: [String] = [], bed = SIMD2<Double>.zero
        /// Everything else, if Strata saved it.
        public internal(set) var project: Project?
        public init(file: String, models: [Content], colors: [Int: String] = [:], notes: [String] = []) { self.file = file; self.models = models; self.colors = colors; self.notes = notes }
        var heads: Set<Int> { models.reduce(into: []) { $0.formUnion($1.heads) } }
    }

    public static func read(_ url: URL) throws -> [Content] { try open(url).models }

    /// One or more models. Slow for big files, so don't call it where the window is drawn.
    public static func open(_ url: URL) throws -> Opened {
        let file = url.lastPathComponent, kind = url.pathExtension.lowercased()
        guard kinds.contains(kind) else { throw Refusal("\(file) isn't a model Strata can open. It opens STL, 3MF, OBJ and STEP files.") }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { throw Refusal("There's no file \(url.path).") }
        let name = safe((file as NSString).deletingPathExtension)
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw Refusal("Couldn't open \(file): \(error.localizedDescription)") }
        var opened = switch kind {
        case "stl": Opened(file: file, models: [Content(name: name, mesh: try STL.read(data, name: file))])
        case "obj": Opened(file: file, models: [Content(name: name, mesh: try OBJ.read(data, name: file))])
        case "step", "stp": Opened(file: file, models: try STEP.read(url, name: file, title: name))
        default: try ThreeMF.open(data, name: file)
        }
        for i in opened.models.indices { opened.models[i].name = opened.models[i].name.isEmpty ? name : safe(opened.models[i].name) }
        let models = opened.models
        for m in models where m.mesh.bounds.size.max() > 5000 { throw Refusal("\(file) is \(short(m.mesh.bounds.size.max(), digits: 0)) mm big. The most is 5000 mm.") }
        for m in models where m.mesh.bounds.size.max() <= 0 { throw Refusal("\(file) has no size.") }
        return opened
    }

    /// Names come from files that others made, so: one line, no control characters, not too long.
    static func safe(_ name: String) -> String {
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 })).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Model" : clean.count > 80 ? clean.prefix(79) + "…" : clean
    }
}

/// Walks through text quickly, byte by byte.
struct ByteScanner {
    let bytes: UnsafeBufferPointer<UInt8>
    var at = 0
    init(_ bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    var done: Bool { at >= bytes.count }
    var here: UInt8 { at < bytes.count ? bytes[at] : 0 }

    mutating func skipSpaces() { while here == 32 || here == 9 || here == 13 { at += 1 } }
    mutating func skipLine() { while !done && here != 10 { at += 1 }; at += 1 }

    /// A number like -1.25e-3. nil, without moving, if there's none.
    mutating func number() -> Double? {
        let start = at
        var negative = false, digits: UInt64 = 0, places = 0, seen = 0
        if here == 45 { negative = true; at += 1 } else if here == 43 { at += 1 }
        while case let c = here, c >= 48 && c <= 57 { if seen < 18 { digits = digits * 10 + UInt64(c - 48); if digits > 0 { seen += 1 } } else { places += 1 }; at += 1 }
        let whole = at
        if here == 46 {
            at += 1
            while case let c = here, c >= 48 && c <= 57 { if seen < 18 { digits = digits * 10 + UInt64(c - 48); places -= 1; if digits > 0 { seen += 1 } }; at += 1 }
            if at == whole + 1 && whole == start + (bytes[start] == 45 || bytes[start] == 43 ? 1 : 0) { at = start; return nil }
        } else if at == start || (at == start + 1 && (negative || bytes[start] == 43)) { at = start; return nil }
        if here == 101 || here == 69 {
            let back = at
            at += 1
            var minus = false, e = 0, any = false
            if here == 45 { minus = true; at += 1 } else if here == 43 { at += 1 }
            while case let c = here, c >= 48 && c <= 57 { e = min(e * 10 + Int(c - 48), 999); any = true; at += 1 }
            if any { places += minus ? -e : e } else { at = back }
        }
        var v = Double(digits)
        if places < 0 { v = places >= -22 ? v / Self.tens[-places] : v * pow(10, Double(places)) } else if places > 0 { v *= places <= 22 ? Self.tens[places] : pow(10, Double(places)) }
        return negative ? -v : v
    }
    private static let tens: [Double] = (0...22).map { pow(10, Double($0)) }
}

/// Reads the shapes in an OBJ file. Colors and textures don't matter for printing.
public enum OBJ {
    public static func read(_ data: Data, name: String) throws -> Mesh {
        var corners: [Float] = [], indices: [UInt32] = [], bad: String?
        data.withUnsafeBytes { raw in
            var s = ByteScanner(raw.bindMemory(to: UInt8.self)), line = 0, face: [UInt32] = []
            while !s.done && bad == nil {
                line += 1
                s.skipSpaces()
                let c = s.here, next = s.at + 1 < s.bytes.count ? s.bytes[s.at + 1] : 0
                if c == 118 /* v */ && (next == 32 || next == 9) {
                    s.at += 1
                    for _ in 0..<3 {
                        s.skipSpaces()
                        guard let n = s.number(), n.isFinite, abs(n) < 1e30 else { bad = "line \(line) isn't a valid corner"; break }
                        corners.append(Float(n))
                    }
                } else if c == 102 /* f */ && (next == 32 || next == 9) {
                    s.at += 1
                    face.removeAll(keepingCapacity: true)
                    while true {
                        s.skipSpaces()
                        if s.here == 92 { s.skipLine(); line += 1; continue }            // "\" goes on with the next line
                        guard let n = s.number() else { break }
                        let count = corners.count / 3, i = abs(n) < 1e10 ? (n > 0 ? Int(n) - 1 : count + Int(n)) : -1
                        guard n == n.rounded(), i >= 0, i < count else { bad = "line \(line) uses a corner that isn't there"; break }
                        face.append(UInt32(i))
                        while s.here > 32 { s.at += 1 }                                  // /texture/normal
                    }
                    if face.count > 2 { for k in 1..<face.count - 1 { indices += [face[0], face[k], face[k + 1]] } }
                }
                s.skipLine()
            }
        }
        if let bad { throw Refusal("\(name) is damaged: \(bad).") }
        guard !indices.isEmpty else { throw Refusal("\(name) has no surfaces.") }
        // Some programs write every corner once per face, others leave unused ones. Welding fixes both.
        return try Weld.weld(name: name, triangles: indices.count / 3) { body in
            for i in indices { let k = Int(i) * 3; body(corners[k], corners[k + 1], corners[k + 2]) }
        }
    }
}
