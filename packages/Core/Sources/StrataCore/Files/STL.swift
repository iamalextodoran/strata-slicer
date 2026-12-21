import EngineKit
import Foundation

/// Reads STL files, the binary and the text kind.
public enum STL {
    public typealias Problem = Refusal

    public static func read(_ url: URL) throws -> Mesh {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw Problem("Couldn't open \(url.lastPathComponent): \(error.localizedDescription)") }
        return try read(data, name: url.lastPathComponent)
    }

    public static func read(_ data: Data, name: String) throws -> Mesh {
        // Some binary files also start with "solid", so the size decides.
        if data.count >= 84 {
            let count = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }
            if count > 0 && data.count >= 84 + count * 50 && (data.count == 84 + count * 50 || !data.starts(with: Data("solid".utf8))) {
                return try Weld.weld(name: name, triangles: count) { body in
                    data.withUnsafeBytes { raw in
                        for t in 0..<count {
                            for v in 0..<3 {
                                let at = 84 + t * 50 + 12 + v * 12
                                body(raw.loadUnaligned(fromByteOffset: at, as: Float.self), raw.loadUnaligned(fromByteOffset: at + 4, as: Float.self), raw.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
                            }
                        }
                    }
                }
            }
        }
        guard data.starts(with: Data("solid".utf8)), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Problem("\(name) isn't an STL file, or it's cut short.")
        }
        var numbers: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.first?.lowercased() == "vertex" else { continue }
            let xyz = words.dropFirst().compactMap { Float($0) }
            guard xyz.count == 3 else { throw Problem("\(name) is damaged: \"\(line.trimmingCharacters(in: .whitespaces))\".") }
            numbers += xyz
        }
        return try Weld.weld(name: name, triangles: numbers.count / 9) { body in
            for i in stride(from: 0, to: numbers.count / 9 * 9, by: 3) { body(numbers[i], numbers[i + 1], numbers[i + 2]) }
        }
    }

}

enum Weld {
    /// STL repeats every corner for every triangle. This keeps each one once, which engines need to see a closed surface.
    static func weld(name: String, triangles: Int, _ each: ((Float, Float, Float) -> Void) -> Void) throws -> Mesh {
        guard triangles > 0 else { throw Refusal("\(name) has no triangles.") }
        var slots = 64
        while slots < triangles * 2 { slots *= 2 }                 // there are about half as many corners as triangles
        var table = [UInt32](repeating: .max, count: slots)
        var vertices: [Float] = [], indices: [UInt32] = [], broken = false
        vertices.reserveCapacity(triangles * 3 / 2 + 12)
        indices.reserveCapacity(triangles * 3)
        func place(_ x: Float, _ y: Float, _ z: Float) -> Int {
            var h = UInt64(x.bitPattern) &* 0x9E37_79B9_7F4A_7C15
            h = (h ^ (h >> 32) ^ UInt64(y.bitPattern)) &* 0xC2B2_AE3D_27D4_EB4F
            h = (h ^ (h >> 32) ^ UInt64(z.bitPattern)) &* 0x1656_67B1_9E37_79F9
            return Int(truncatingIfNeeded: h ^ (h >> 32)) & (slots - 1)
        }
        each { a, b, c in
            let x = a + 0, y = b + 0, z = c + 0                    // -0 and 0 are the same place
            if !(x.isFinite && y.isFinite && z.isFinite) { broken = true; return }
            if vertices.count / 3 * 2 > slots {                    // a file where nothing is shared
                slots *= 2
                table = [UInt32](repeating: .max, count: slots)
                for i in 0..<vertices.count / 3 {
                    var at = place(vertices[i * 3], vertices[i * 3 + 1], vertices[i * 3 + 2])
                    while table[at] != .max { at = (at + 1) & (slots - 1) }
                    table[at] = UInt32(i)
                }
            }
            var at = place(x, y, z)
            while table[at] != .max {
                let i = Int(table[at]) * 3
                if vertices[i] == x && vertices[i + 1] == y && vertices[i + 2] == z { break }
                at = (at + 1) & (slots - 1)
            }
            if table[at] == .max { table[at] = UInt32(vertices.count / 3); vertices.append(x); vertices.append(y); vertices.append(z) }
            indices.append(table[at])
        }
        if broken { throw Refusal("\(name) has broken coordinates.") }
        return Mesh(vertices: vertices, indices: indices)
    }
}
