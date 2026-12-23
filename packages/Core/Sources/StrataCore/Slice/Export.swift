import CoreGraphics
import EngineKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a print costs: filament by weight, electricity by time.
public struct Prices: Codable, Sendable, Equatable {
    public var currency = "RON"
    public var spoolPrice = 100.0
    public var spoolGrams = 1000.0
    /// Per kWh, taxes included.
    public var electricity = 1.58
    /// The printer's average while printing, in watts. An Ender-3 V2 with PLA takes about 110.
    public var watts = 110.0
    public init() {}

    public struct Cost: Sendable, Equatable { public var filament: Double, electricity: Double; public var total: Double { filament + electricity } }
    /// To whole cents, so the total always adds up.
    public func cost(grams: Double, seconds: Double) -> Cost {
        func cents(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return Cost(filament: cents(spoolGrams > 0 ? grams / spoolGrams * spoolPrice : 0), electricity: cents(seconds / 3600 * watts / 1000 * electricity))
    }
    public func text(_ v: Double) -> String { String(format: "%.2f ", v) + currency }
}

/// Writes the file for the printer: what its screen shows, then the G-code.
public enum Export {
    /// `picture` is a JPEG from `ScreenPicture`. Never writes over a file unless told to.
    @concurrent public static func save(_ s: Sliced, picture: Data?, to file: URL, replace: Bool) async throws {
        try write(to: file, replace: replace) { out in
            try out.write(contentsOf: Data(header(s, picture: picture).utf8))
            try out.write(contentsOf: Data(contentsOf: s.result.gcode.url, options: .alwaysMapped))
        }
    }

    /// The models on the bed with their heads and painting, as a 3MF for another slicer. That one keeps its own printer and settings.
    @concurrent public static func save(_ models: [Model], to file: URL, replace: Bool) async throws {
        guard !models.isEmpty else { throw Refusal("The bed is empty. Add a model first.") }
        let data = ThreeMF.write(models)
        guard data.count < 4_000_000_000 else { throw Refusal("These models are too big for one file.") }
        try write(to: file, replace: replace) { try $0.write(contentsOf: data) }
    }
    /// A name for that file.
    public static func projectName(_ models: [Model]) -> String {
        let first = ModelFile.safe(models.first?.name ?? "Models").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return (models.count > 1 ? "\(first) + \(models.count - 1)" : first) + ".3mf"
    }

    private static func write(to file: URL, replace: Bool, _ content: (FileHandle) throws -> Void) throws {
        let m = FileManager.default, folder = file.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard m.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal("There's no folder \(folder.path).") }
        if m.fileExists(atPath: file.path, isDirectory: &isFolder) {
            if isFolder.boolValue { throw Refusal("\(file.path) is a folder.") }
            if !replace { throw Refusal("\(file.lastPathComponent) already exists.") }
        }
        let part = folder.appending(path: ".\(file.lastPathComponent.prefix(60)).\(UUID().uuidString.prefix(8))")
        do {
            guard m.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteNoPermission) }
            let out = try FileHandle(forWritingTo: part)
            try content(out)
            try out.synchronize()                                  // a card may be pulled out right after
            try out.close()
            try move(part, to: file, replace: replace)
            dropCompanion(of: file)
        } catch {
            try? m.removeItem(at: part)
            throw error is Refusal ? error : Refusal("Couldn't save \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Puts the finished file in its place. Without `replace`, never over another, even one that appeared just now.
    private static func move(_ part: URL, to file: URL, replace: Bool) throws {
        func failure() -> any Error { errno == EEXIST ? Refusal("\(file.lastPathComponent) already exists.") : CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]) }
        if renameatx_np(AT_FDCWD, part.path, AT_FDCWD, file.path, replace ? 0 : UInt32(RENAME_EXCL)) == 0 { return }
        guard !replace, errno == ENOTSUP else { throw failure() }
        // FAT and exFAT, as on SD cards, can't rename without replacing: take the name first, then replace our own empty file
        let taken = open(file.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard taken >= 0 else { throw failure() }
        close(taken)
        guard rename(part.path, file.path) == 0 else { let e = failure(); unlink(file.path); throw e }
    }

    /// On FAT and exFAT, macOS keeps what it notes about a file in a second one, "._name.gcode", which printers would list as a print.
    private static func dropCompanion(of file: URL) {
        let other = file.deletingLastPathComponent().appending(path: "._" + file.lastPathComponent)
        guard let h = try? FileHandle(forReadingFrom: other) else { return }
        let start = try? h.read(upToCount: 4)
        try? h.close()
        if start == Data([0x00, 0x05, 0x16, 0x07]) { unlink(other.path) }             // AppleDouble, so it's macOS's
    }

    /// For Marlin with ProUI, as on the Ender-3 V2. It reads only about the first 1000 characters for the numbers, so this comes before everything else.
    static func header(_ s: Sliced, picture: Data?) -> String {
        let b = s.bounds
        func n(_ v: Double, _ d: Int = 2) -> String { short(v, digits: d) }
        var lines = [";FLAVOR:Marlin", ";TIME:\(Int(s.printTime.rounded()))", ";Filament used: \(n(s.meters, 5))m", ";Layer height: \(n(s.setup.settings.number("layerHeight"), 3))",
                     ";MINX:\(n(b.min.x))", ";MINY:\(n(b.min.y))", ";MINZ:\(n(max(0, b.min.z)))", ";MAXX:\(n(b.max.x))", ";MAXY:\(n(b.max.y))", ";MAXZ:\(n(b.max.z))", ";Generated with Strata Slicer"]
        if let picture {
            let code = picture.base64EncodedString()
            lines.append("; thumbnail begin \(ScreenPicture.size)x\(ScreenPicture.size) \(code.utf8.count)")
            var rest = Substring(code)
            while !rest.isEmpty { lines.append("; \(rest.prefix(78))"); rest = rest.dropFirst(78) }
            lines += ["; thumbnail end", ";"]
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}

/// The picture on the printer's screen: 200 × 200, a plain JPEG that its small decoder understands, and small enough for its memory.
public enum ScreenPicture {
    public static let size = 200
    static let mostCharacters = 9000

    public static func jpeg(_ image: CGImage) -> Data? {
        for quality in [0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2, 0.1] {
            let d = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: false]] as CFDictionary)
            guard CGImageDestinationFinalize(out) else { return nil }
            let plain = strip(d as Data)
            if (plain.count + 2) / 3 * 4 <= mostCharacters { return plain }
        }
        return nil
    }

    /// Without color profiles and comments, which the decoder has no use for.
    static func strip(_ d: Data) -> Data {
        let b = [UInt8](d)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return d }
        var out: [UInt8] = [0xFF, 0xD8], i = 2
        while i + 3 < b.count, b[i] == 0xFF, b[i + 1] != 0xDA {
            let mark = b[i + 1], length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard i + 2 + length <= b.count else { return d }
            if !(0xE1...0xEF ~= mark || mark == 0xFE) { out += b[i..<i + 2 + length] }
            i += 2 + length
        }
        return Data(out + b[i...])
    }
}
