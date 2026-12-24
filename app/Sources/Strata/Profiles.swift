import AppKit
import StrataCore

/// Profiles as files, and shapes.
extension AppModel {
    func chooseProfileExport() {
        let name = workspace.profile.name
        guard let saved = try? workspace.library.profile(name) else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = name + "." + ProfileFile.ending
        p.allowedContentTypes = [.init(filenameExtension: ProfileFile.ending) ?? .data]
        p.canCreateDirectories = true
        p.message = "The profile with its printer and filament, for another Mac." + (workspace.profileIsChanged ? " Your unsaved changes aren't in it." : "")
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.export(saved, to: u) } }
    }
    func export(_ p: Profile, to file: URL) {
        attempt { try Export.write(to: file, replace: true) { try $0.write(contentsOf: ProfileFile(p, workspace.library).data()) }; tell("Saved \(file.lastPathComponent)", show: file) }
    }
    func chooseProfileImport() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: ProfileFile.ending) ?? .data, .json]
        p.message = "Pick a profile that was exported from Strata"
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.addProfile(from: u) } }
    }
    func addProfile(from file: URL) {
        do {
            let r = try workspace.add(ProfileFile.open(file)), new = [r.printer, r.material].compactMap(\.self)
            let had = workspace.profileIsChanged
            if !had { try workspace.use(profile: r.profile) }
            tell("Added \(r.profile)" + (new.isEmpty ? "." : ", with \(new.joined(separator: " and "))." ) + (had ? " Pick it when your changes are saved." : ""))
        } catch { fail(error.localizedDescription) }
    }

    func add(_ s: BasicShape) {
        let first = workspace.scene.models.isEmpty
        guard attempt({ try workspace.add(s) }) else { return }
        mode = .prepare
        if first { fit() }
    }
}
