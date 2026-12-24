import EngineKit
import Foundation

/// Printer, material and settings: part of the workspace, so changing them can be undone like everything else.
extension Workspace {
    /// Everything that can be changed for a print: the material's numbers and the print settings.
    public nonisolated static let settings: [Setting] = Setting.all + Material.settings
    public nonisolated static func setting(_ id: String) -> Setting? { byID[id] }
    private nonisolated static let byID = Dictionary(uniqueKeysWithValues: settings.map { ($0.id, $0) })

    public var profile: Profile { scene.profile }
    public var setup: Library.Setup { Self.setup(scene.profile, library) }
    public var printer: Printer { (try? library.printer(scene.profile.printer)) ?? library.fallbackPrinter }

    nonisolated static func setup(_ p: Profile, _ library: Library) -> Library.Setup {
        // a printer or material that was deleted since doesn't leave anything broken behind
        var p = p
        if (try? library.printer(p.printer)) == nil { p.printer = library.fallbackPrinter.name }
        if (try? library.material(p.material)) == nil { p.material = ((try? library.material("PLA")) ?? library.materials[0]).name; p.materialChanges = nil }
        p.materialChanges = p.materialChanges?.filter { key, _ in Material.settings.contains { $0.id == key } }
        return try! library.setup(for: p)
    }

    public func value(_ id: String) -> SettingValue? { Self.value(id, scene.profile, library) }
    /// What it was when the profile was picked.
    public func savedValue(_ id: String) -> SettingValue? { (try? library.profile(scene.profile.name)).flatMap { Self.value(id, $0, library) } }
    nonisolated private static func value(_ id: String, _ p: Profile, _ library: Library) -> SettingValue? { p.settings[id] ?? setup(p, library).material[id].map { .number($0) } }

    /// The settings that aren't as the profile has them.
    public var changedSettings: [Setting] {
        guard let saved = try? library.profile(scene.profile.name) else { return [] }
        let a = Self.setup(scene.profile, library), b = Self.setup(saved, library)
        return Self.settings.filter { a.settings[$0.id] != b.settings[$0.id] || a.material[$0.id] != b.material[$0.id] }
    }
    public var profileIsChanged: Bool { !changedSettings.isEmpty || (try? library.profile(scene.profile.name))?.material != scene.profile.material }

    // MARK: changing

    /// Changes settings as one undo step, or none of them if one is wrong.
    public func change(_ values: [String: SettingValue], material name: String? = nil) throws {
        let (p, title) = try changed(values, material: name)
        step(title) { $0.profile = p }
    }
    /// The profile with these changes, and what to call the step. Throws if one is wrong.
    func changed(_ values: [String: SettingValue], material name: String? = nil) throws -> (Profile, String) {
        var p = scene.profile, wrong: [String] = []
        if let name { p = try switched(to: name) }
        let base = try library.material(p.material)
        for (id, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let s = Self.setting(id) else { throw Refusal("There's no setting called \(id).") }
            if let problem = s.problem(with: value) { wrong.append(problem); continue }
            if base[id] != nil, case .number(let v) = value {
                var m = p.materialChanges ?? [:]
                m[id] = v == base[id] ? nil : v
                p.materialChanges = m.isEmpty ? nil : m
            } else { p.settings[id] = value }
        }
        // what doesn't go together, like a layer that's too thick for the nozzle
        if wrong.isEmpty { let before = Set(Self.conflicts(scene.profile, library)); wrong = Self.conflicts(p, library).filter { !before.contains($0) } }
        guard wrong.isEmpty else { throw Refusal(wrong.joined(separator: "\n")) }
        let names = values.keys.compactMap { Self.setting($0)?.label }
        return (p, names.isEmpty ? "Use \(p.material)" : names.count == 1 && name == nil ? "Change \(names[0])" : "Change \(names.count) Settings")
    }
    /// Back to what the profile says.
    public func reset(_ ids: [String]) throws { try change(Dictionary(uniqueKeysWithValues: ids.compactMap { id in savedValue(id).map { (id, $0) } })) }

    nonisolated private static func conflicts(_ p: Profile, _ library: Library) -> [String] {
        let s = setup(p, library)
        let middle = Placement(x: s.printer.width / 2, y: s.printer.depth / 2, z: 0)
        return SliceJob(objects: [PrintObject(name: "Test", mesh: .box(1, 1, 1), placement: middle)], printer: s.printer, material: s.material, settings: s.settings).problems
    }

    /// Profiles never switch the printer.
    public func use(profile name: String) throws {
        var p = try library.profile(name)
        p.printer = scene.profile.printer
        step("Use \(p.name)") { $0.profile = p }
    }
    public func use(material name: String) throws { try change([:], material: name) }
    private func switched(to name: String) throws -> Profile {
        let m = try library.material(name)
        var p = scene.profile
        guard m.name != p.material else { return p }
        p.material = m.name
        // the profile's own changes belong to its material
        p.materialChanges = (try? library.profile(p.name)).flatMap { $0.material == m.name ? $0.materialChanges : nil }
        return p
    }
    public func use(printer name: String) throws {
        let new = try library.printer(name)
        // one printer for all plates
        stepAll("Use \(new.name)") { t in
            for i in t.plates.indices {
                t.plates[i].scene.profile.printer = new.name
                Self.fit(&t.plates[i].scene, heads: new.heads)
            }
        }
    }

    // MARK: saving. This writes files, so undo doesn't take it back.

    /// Keeps the settings as they are now under this name, or in the current profile.
    public func saveProfile(as name: String? = nil) throws {
        var p = scene.profile
        p.name = try Library.cleanName(name ?? p.name)
        if let same = try? library.profile(p.name) { p.name = same.name; p.note = same.note } else { p.note = nil }
        try library.save(p)
        rename(profile: p.name)
    }
    public func deleteProfile(_ name: String) throws {
        let had = try library.profile(name).name
        try library.remove(profile: had)
        if (try? library.profile(had)) == nil { rename(profile: had, to: library.profiles[0].name) }
    }
    public func savePrinter(_ p: Printer) throws {
        var p = p
        p.name = try Library.cleanName(p.name)
        var s = setup
        // Too thick for a smaller nozzle: half its size suits any of them.
        let own = p.name == s.printer.name
        func thinner(_ scene: Scene) -> [String: SettingValue] {
            let settings = Self.setup(scene.profile, library).settings, smallest = Self.headsUsed(scene.models).union([0]).filter { $0 < max(1, p.heads) }.map(p.nozzle(head:)).min() ?? p.nozzle
            return Dictionary(uniqueKeysWithValues: ["layerHeight", "firstLayerHeight"].filter { settings.number($0) > smallest * 0.8 + 1e-9 }.map { ($0, .number((smallest * 50).rounded() / 100)) })
        }
        if own { for (id, v) in thinner(scene) { s.settings[id] = v } }
        let middle = Placement(x: p.width / 2, y: p.depth / 2, z: 0)
        let test = SliceJob(objects: [PrintObject(name: "Test", mesh: .box(1, 1, 1), placement: middle)], printer: p, material: s.material, settings: s.settings)
        guard test.problems.isEmpty else { throw Refusal(test.problems.joined(separator: "\n")) }
        for (name, code) in [("start", p.startGcode), ("end", p.endGcode), ("pause", p.pauseGcode), ("filament change", p.filamentGcode), ("head change", p.headGcode), ("layer", p.layerGcode), ("pressure advance", [p.advanceGcode ?? ""])] {
            if let hot = GCodeCheck.tooHot(code, p) { throw Refusal("The \(name) G-code asks for too much heat: \(hot)") }
        }
        let thin = own ? table.plates.map { thinner($0.scene) } : []
        try library.save(p)
        guard own else { return }
        var fitted = table
        for i in fitted.plates.indices {
            for (id, v) in thin[i] { fitted.plates[i].scene.profile.settings[id] = v }
            Self.fit(&fitted.plates[i].scene, heads: p.heads)
        }
        if fitted != table { stepAll("Fit the Nozzle") { $0 = fitted } }
    }
    public func deletePrinter(_ name: String) throws {
        let had = try library.printer(name).name
        if library.origin(printer: had) == .own && library.printers.count == 1 { throw Refusal("This is the only printer.") }
        try library.remove(printer: had)
        if (try? library.printer(had)) == nil, scene.profile.printer == had { stepAll("Use \(library.fallbackPrinter.name)") { t in for i in t.plates.indices { t.plates[i].scene.profile.printer = library.fallbackPrinter.name } } }
    }

    /// The print as it is now, ready for an engine.
    public func job(on plate: Int? = nil) throws -> SliceJob {
        let scene = plate.flatMap { self.plate($0) }?.scene ?? scene
        guard !scene.models.isEmpty else { throw Refusal(table.plates.count > 1 ? "This plate is empty. Add a model first." : "The bed is empty. Add a model first.") }
        try checkTest(scene)
        let s = Self.setup(scene.profile, library)
        return Self.job(scene.models, scene, s, library, gap)
    }

    nonisolated static func job(_ models: [Model], _ scene: Scene, _ s: Library.Setup, _ library: Library, _ gap: Double) -> SliceJob {
        let objects = models.map { PrintObject(id: $0.objectID, name: $0.name, mesh: $0.mesh, placement: $0.placement, supportBlockers: $0.placed(.blocker),
                                               supportEnforcers: $0.placed(.enforcer), layerRanges: scene.ranges, settings: $0.settings, head: $0.head, paint: $0.paint, seam: $0.seam, supportPaint: $0.supportPaint) }
        var materials = materials(models, scene, library)
        if materials.isEmpty { materials = [s.material] }
        materials[0] = s.material
        materials[0].color = heads(scene, s.printer)[0].color
        var job = SliceJob(objects: objects, printer: s.printer, material: materials[0], more: Array(materials.dropFirst()), settings: s.settings, pauses: scene.pauses)
        if let c = scene.test { apply(c, scene, to: &job) }
        if job.headsUsed.count > 1 { job.tower = tower(models, s.printer, gap: gap) }
        return job
    }
}
