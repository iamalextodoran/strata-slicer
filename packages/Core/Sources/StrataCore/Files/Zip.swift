import Compression
import Foundation

/// Reads files out of a ZIP, which is what a 3MF is, and makes one.
struct Zip {
    private struct Entry { var method: UInt16, packed: Int, size: Int, offset: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]
    var names: [String] { Array(entries.keys) }
    /// Nobody needs more, and a tiny file that unpacks to gigabytes shouldn't take the Mac down.
    static let most = 2_000_000_000

    init?(_ data: Data) {
        self.data = data
        let n = data.count
        func u16(_ at: Int) -> Int { at + 2 <= n ? Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8 : 0 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        func u64(_ at: Int) -> Int { Int(truncatingIfNeeded: UInt64(u32(at)) | UInt64(u32(at + 4)) << 32) }
        // the list of files is at the end, behind a comment of any length
        guard n >= 22, let end = stride(from: n - 22, through: max(0, n - 22 - 65535), by: -1).first(where: { u32($0) == 0x0605_4B50 }) else { return nil }
        var count = u16(end + 10), at = u32(end + 16)
        if at == 0xFFFF_FFFF || count == 0xFFFF {                     // ZIP64
            guard end >= 20, u32(end - 20) == 0x0706_4B50, case let far = u64(end - 12), far >= 0, far + 56 <= n, u32(far) == 0x0606_4B50 else { return nil }
            count = u64(far + 32); at = u64(far + 48)
        }
        for _ in 0..<max(0, min(count, 100_000)) {
            guard at >= 0, at + 46 <= n, u32(at) == 0x0201_4B50 else { return nil }
            let nameLength = u16(at + 28), extra = u16(at + 30), comment = u16(at + 32)
            guard at + 46 + nameLength + extra <= n else { return nil }
            var e = Entry(method: UInt16(u16(at + 10)), packed: u32(at + 20), size: u32(at + 24), offset: u32(at + 42))
            let name = String(decoding: data[(data.startIndex + at + 46)..<(data.startIndex + at + 46 + nameLength)], as: UTF8.self)
            var x = at + 46 + nameLength
            let last = x + extra
            while x + 4 <= last {
                let id = u16(x), size = u16(x + 2)
                if id == 1 {
                    var p = x + 4
                    if e.size == 0xFFFF_FFFF { e.size = u64(p); p += 8 }
                    if e.packed == 0xFFFF_FFFF { e.packed = u64(p); p += 8 }
                    if e.offset == 0xFFFF_FFFF { e.offset = u64(p) }
                }
                x += 4 + size
            }
            entries[Self.key(name)] = e
            at += 46 + nameLength + extra + comment
        }
    }

    private static func key(_ name: String) -> String { (name.hasPrefix("/") ? String(name.dropFirst()) : name).lowercased() }

    /// Smaller, or nil if it doesn't get smaller.
    static func deflated(_ d: Data) -> Data? {
        guard d.count > 64 else { return nil }
        var out = Data(count: d.count)
        let n = out.withUnsafeMutableBytes { o in d.withUnsafeBytes { i in
            compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, d.count, i.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
        } }
        return n > 0 ? Data(out.prefix(n)) : nil
    }

    func file(_ name: String) -> Data? {
        guard let e = entries[Self.key(name)], e.size >= 0, e.packed >= 0, e.size <= Self.most, e.offset >= 0, e.offset + 30 <= data.count else { return nil }
        let o = data.startIndex + e.offset
        let start = o + 30 + Int(data[o + 26]) + Int(data[o + 27]) << 8 + Int(data[o + 28]) + Int(data[o + 29]) << 8
        guard start + e.packed <= data.endIndex else { return nil }
        let packed = data[start..<start + e.packed]
        if e.method == 0 { return Data(packed) }
        guard e.method == 8, e.size > 0 else { return e.size == 0 ? Data() : nil }
        var out = Data(count: e.size)
        let got = out.withUnsafeMutableBytes { o in packed.withUnsafeBytes { i in
            compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size, i.bindMemory(to: UInt8.self).baseAddress!, e.packed, nil, COMPRESSION_ZLIB)
        } }
        return got == e.size ? out : nil
    }
}
