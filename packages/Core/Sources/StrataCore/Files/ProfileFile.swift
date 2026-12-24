import EngineKit
import Foundation

/// A profile in a file, for another Mac or another person. Its printer and material come along, so it works where they're missing.
public struct ProfileFile: Codable, Sendable, Equatable {
    public static let ending = "strataprofile"
    var strataProfile = 1
    public var profile: Profile
    var printer: Printer?
    var material: Material?

    public init(_ p: Profile, _ l: Library) { profile = p; printer = try? l.printer(p.printer); material = try? l.material(p.material) }

    public func data() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
    public static func open(_ url: URL) throws -> ProfileFile {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw Refusal("Couldn't read \(name).") }
        guard data.count < 2_000_000 else { throw Refusal("\(name) isn't a Strata profile.") }
        // a bare profile, as Strata keeps them, will do too
        guard let f = (try? JSONDecoder().decode(ProfileFile.self, from: data)) ?? (try? JSONDecoder().decode(Profile.self, from: data)).map({ ProfileFile($0) }) else { throw Refusal("\(name) isn't a Strata profile.") }
        guard f.strataProfile == 1 else { throw Refusal("\(name) is from a newer Strata. Update this one to open it.") }
        return f
    }
    private init(_ p: Profile) { profile = p }
}

extension Workspace {
    /// Adds a profile from a file, with its printer and material if they're missing here. Nothing of the user's own is changed: with a name
    /// that's taken by another profile, it gets a number. Returns what was added.
    public func add(_ f: ProfileFile) throws -> (profile: String, printer: String?, material: String?) {
        var p = f.profile
        p.name = try Library.cleanName(p.name)
        let bad = p.settings.problems
        guard bad.isEmpty else { throw Refusal("This profile has settings Strata can't use. \(bad.prefix(3).joined(separator: " "))") }
        var new: (printer: Printer?, material: Material?) = (nil, nil), l = library
        if (try? l.printer(p.printer)) == nil {
            guard let q = f.printer, q.name == p.printer else { throw Refusal("This profile is for a printer that isn't here: \(p.printer).") }
            guard q.width > 0, q.depth > 0, q.height > 0, [q.width, q.depth, q.height, q.maxNozzleTemp, q.maxBedTemp].allSatisfy(\.isFinite), (1...16).contains(q.heads), try Library.cleanName(q.name) == q.name else { throw Refusal("The printer in this profile can't be right.") }
            if let hot = GCodeCheck.tooHot(q.startGcode + q.endGcode, q) { throw Refusal("The printer in this profile isn't safe. \(hot)") }
            new.printer = q
        }
        if (try? l.material(p.material)) == nil {
            guard let m = f.material, m.name == p.material, try Library.cleanName(m.name) == m.name else { throw Refusal("This profile uses a filament that isn't here: \(p.material).") }
            new.material = m
        }
        for (key, value) in p.materialChanges ?? [:] where (new.material ?? (try? l.material(p.material)))?[key] == nil || !value.isFinite { throw Refusal("This profile changes \"\(key)\", which filaments don't have.") }
        // the same one again stays one
        if let same = try? l.profile(p.name) {
            var had = same; had.note = p.note; had.name = p.name
            if had == p { return (same.name, nil, nil) }
            var n = 2; while (try? l.profile("\(p.name) \(n)")) != nil { n += 1 }
            p.name = try Library.cleanName("\(p.name) \(n)")
        }
        if let q = new.printer { try l.save(q) }
        if let m = new.material { try l.save(m) }
        try l.save(p)
        library = l
        return (p.name, new.printer?.name, new.material?.name)
    }
}
