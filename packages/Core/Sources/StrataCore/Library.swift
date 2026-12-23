import EngineKit
import Foundation

/// A named set of print settings for one printer and material.
public struct Profile: Sendable, Codable, Equatable {
    public var name: String
    public var note: String?
    public var printer: String
    public var material: String
    /// What's different from the material itself, like a higher temperature.
    public var materialChanges: [String: Double]?
    public var settings: PrintSettings
}

/// Printers, materials and profiles, read from JSON files: the ones that come with Strata, and the user's own on top.
public struct Library: Sendable {
    public private(set) var printers: [Printer] = []
    public private(set) var materials: [Material] = []
    public private(set) var profiles: [Profile] = []
    /// Where the user's own are kept. nil for a library that can't be changed.
    private var folder: URL?
    private var original: (printers: [Printer], materials: [Material], profiles: [Profile]) = ([], [], [])
    /// Files in the user's folder that couldn't be read.
    public private(set) var broken: [String] = []

    public struct Problem: Error, LocalizedError, Equatable {
        public var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    public struct Setup: Sendable, Equatable { public var printer: Printer; public var material: Material; public var settings: PrintSettings }

    /// What comes with Strata.
    public static func builtIn() throws -> Library {
        // Inside the app it's with the other resources. Bundle.module only finds it next to a command line tool.
        let inApp = Bundle.main.resourceURL.flatMap { Bundle(url: $0.appending(path: "Core_StrataCore.bundle")) }
        return try Library(folder: (inApp ?? Bundle.module).url(forResource: "Library", withExtension: nil)!)
    }

    /// The same, with the user's own from this folder. One with the name of a built-in one takes its place.
    public static func load(own folder: URL = Home.folder.appending(path: "Library")) throws -> Library {
        var l = try builtIn()
        l.folder = folder
        l.original = (l.printers, l.materials, l.profiles)
        // a broken file only loses itself
        func read<T: Decodable>(_ name: String) -> [T] { Self.files(folder.appending(path: name)).compactMap { f in do { return try Self.decode(f) } catch { l.broken.append(error.localizedDescription); return nil } } }
        for var p in read("printers") as [Printer] {
            // saved before there was pressure advance: as the built-in one it is, or was copied from, has it
            if p.advanceGcode == nil { p.advanceGcode = (l.original.printers.first { same($0.name, p.name) } ?? l.original.printers.first { $0.startGcode == p.startGcode })?.advanceGcode ?? "M900 K{advance}" }
            p.bringUpToDate(from: l.original.printers.first { same($0.name, p.name) })
            l.put(p)
        }
        for m in read("materials") as [Material] { l.put(m) }
        for p in read("profiles") as [Profile] { l.put(p) }
        return l
    }

    public init(folder: URL) throws {
        func read<T: Decodable>(_ name: String) throws -> [T] { try Self.files(folder.appending(path: name)).map { try Self.decode($0) } }
        printers = try read("printers"); materials = try read("materials"); profiles = try read("profiles")
        sort()
    }

    private static func files(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private static func decode<T: Decodable>(_ file: URL) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: file)) }
        catch DecodingError.keyNotFound(let key, _) { throw Problem("\(file.lastPathComponent) has no \"\(key.stringValue)\".") }
        catch DecodingError.typeMismatch(_, let c) { throw Problem("\(file.lastPathComponent) has the wrong kind of value for \"\(c.codingPath.map(\.stringValue).joined(separator: "."))\".") }
        catch { throw Problem("Couldn't read \(file.lastPathComponent): \(error.localizedDescription)") }
    }
    /// For when a profile's printer is gone: the one the first built-in profile is for, the printer Strata starts with.
    public var fallbackPrinter: Printer { original.profiles.lazy.compactMap { try? self.printer($0.printer) }.first ?? printers[0] }

    private mutating func sort() {
        profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        printers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func same(_ a: String, _ b: String) -> Bool { a.localizedCaseInsensitiveCompare(b) == .orderedSame }

    // MARK: finding

    /// Finds a profile by name, whatever the capitals, or reads one from a file.
    public func profile(_ name: String) throws -> Profile {
        if let p = profiles.first(where: { Self.same($0.name, name) }) { return p }
        if name.hasSuffix(".json") { return try Self.decode(URL(filePath: name)) }
        throw Problem("There's no profile called \"\(name)\". There is: \(profiles.map(\.name).joined(separator: ", ")).")
    }
    public func printer(_ name: String) throws -> Printer {
        if let p = printers.first(where: { Self.same($0.name, name) }) { return p }
        throw Problem("There's no printer called \"\(name)\". There is: \(printers.map(\.name).joined(separator: ", ")).")
    }
    public func material(_ name: String) throws -> Material {
        if let m = materials.first(where: { Self.same($0.name, name) }) { return m }
        throw Problem("There's no material called \"\(name)\". There is: \(materials.map(\.name).joined(separator: ", ")).")
    }

    public func setup(for profile: Profile) throws -> Setup {
        guard let printer = try? printer(profile.printer) else { throw Problem("\(profile.name) is for a printer that isn't here: \(profile.printer).") }
        guard var material = try? material(profile.material) else { throw Problem("\(profile.name) uses a material that isn't here: \(profile.material).") }
        for (key, value) in profile.materialChanges ?? [:] {
            guard material[key] != nil else { throw Problem("\(profile.name) changes \"\(key)\", which materials don't have.") }
            material[key] = value
        }
        return Setup(printer: printer, material: material, settings: profile.settings)
    }

    // MARK: the user's own

    public enum Origin: Sendable { case builtIn, changed, own }
    public func origin(profile name: String) -> Origin { Self.origin(name, original.profiles.map(\.name), (try? profile(name)) == original.profiles.first { Self.same($0.name, name) }) }
    public func origin(printer name: String) -> Origin { Self.origin(name, original.printers.map(\.name), (try? printer(name)) == original.printers.first { Self.same($0.name, name) }) }
    public func origin(material name: String) -> Origin { Self.origin(name, original.materials.map(\.name), (try? material(name)) == original.materials.first { Self.same($0.name, name) }) }
    private static func origin(_ name: String, _ builtIn: [String], _ unchanged: Bool) -> Origin { !builtIn.contains { same($0, name) } ? .own : unchanged ? .builtIn : .changed }

    private mutating func put(_ p: Printer) { if let i = printers.firstIndex(where: { Self.same($0.name, p.name) }) { printers[i] = p } else { printers.append(p) } }
    private mutating func put(_ m: Material) { if let i = materials.firstIndex(where: { Self.same($0.name, m.name) }) { materials[i] = m } else { materials.append(m) } }
    private mutating func put(_ p: Profile) { if let i = profiles.firstIndex(where: { Self.same($0.name, p.name) }) { profiles[i] = p } else { profiles.append(p) }; sort() }

    /// Adds it, or takes the place of the one with the same name.
    public mutating func save(_ p: Profile) throws { try write(p, "profiles", p.name); put(p) }
    public mutating func save(_ m: Material) throws { try write(m, "materials", m.name); put(m) }
    public mutating func save(_ p: Printer) throws { try write(p, "printers", p.name); put(p) }

    /// Deletes the user's own. One that comes with Strata goes back to how it was.
    public mutating func remove(profile name: String) throws {
        let p = try profile(name)
        switch origin(profile: name) {
        case .builtIn: throw Problem("\(p.name) comes with Strata, so it can't be deleted.")
        case .changed: try delete("profiles", p.name); put(original.profiles.first { Self.same($0.name, name) }!)
        case .own: try delete("profiles", p.name); profiles.removeAll { Self.same($0.name, name) }
        }
    }
    public mutating func remove(printer name: String) throws {
        let p = try printer(name)
        switch origin(printer: name) {
        case .builtIn: throw Problem("\(p.name) comes with Strata, so it can't be deleted.")
        case .changed: try delete("printers", p.name); put(original.printers.first { Self.same($0.name, name) }!)
        case .own: try delete("printers", p.name); printers.removeAll { Self.same($0.name, name) }
        }
    }

    public mutating func remove(material name: String) throws {
        let m = try material(name)
        switch origin(material: name) {
        case .builtIn: throw Problem("\(m.name) comes with Strata, so it can't be deleted.")
        case .changed: try delete("materials", m.name); put(original.materials.first { Self.same($0.name, name) }!)
        case .own: try delete("materials", m.name); materials.removeAll { Self.same($0.name, name) }
        }
    }

    /// Names become file names, so they have to be good ones.
    public static func cleanName(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(n.count), !n.hasPrefix("."), !n.contains(where: { "/:\\".contains($0) || $0.isNewline }), !n.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) else {
            throw Problem("A name needs 1 to 60 characters, doesn't start with a dot, and has no / : or \\ in it.")
        }
        return n
    }
    private func file(_ kind: String, _ name: String) throws -> URL {
        guard let folder else { throw Problem("This library can't be changed.") }
        return folder.appending(path: kind).appending(path: try Self.cleanName(name) + ".json")
    }
    private func write(_ value: some Encodable, _ kind: String, _ name: String) throws {
        let f = try file(kind, name), e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try e.encode(value).write(to: f, options: .atomic)
        } catch { throw Problem("Couldn't save \(name): \(error.localizedDescription)") }
    }
    private func delete(_ kind: String, _ name: String) throws {
        do { try FileManager.default.removeItem(at: try file(kind, name)) } catch CocoaError.fileNoSuchFile {} catch { throw Problem("Couldn't delete \(name): \(error.localizedDescription)") }
    }
}
