import AppKit
import StrataCore

/// Saving all plates as one file, and opening it again.
extension AppModel {
    /// The file ⌘S writes to, until there's nothing left on the plates or another one is opened.
    var project: URL? {
        get { preferences.project.map { URL(filePath: $0) } }
        set { if preferences.project != newValue?.path { preferences.project = newValue?.path } }
    }
    var projectTitle: String? { project?.deletingPathExtension().lastPathComponent }

    func saveProject() {
        guard !workspace.isEmpty else { return }
        // its folder can be gone, like a disk that isn't in
        guard let p = project, FileManager.default.fileExists(atPath: p.deletingLastPathComponent().path) else { return saveProjectAs() }
        write(project: p)
    }
    func saveProjectAs() {
        guard !workspace.isEmpty else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = project?.lastPathComponent ?? Export.projectName(workspace.plates.flatMap(\.scene.models))
        p.allowedContentTypes = [.init(filenameExtension: "3mf") ?? .data]
        p.canCreateDirectories = true
        p.message = "All plates with their settings. Other slicers can open the models in it."
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.write(project: u) } }
    }
    func write(project file: URL) {
        let now = workspace.snapshot
        Task {
            do {
                try await Export.save(project: now, to: file, replace: true)
                project = file
                tell("Saved \(file.lastPathComponent)", show: file)
                // so it's under Recent too
                let kept = tools.kept
                Task.detached(priority: .utility) { if let o = try? ModelFile.open(file) { kept.remember(file, o) } }
            } catch { fail(error.localizedDescription) }
        }
    }

    func newProject() {
        guard !workspace.isEmpty || workspace.plates.count > 1 else { return }
        workspace.startOver()
        project = nil
        mode = .prepare
        tell("Started over. ⌘Z brings back what was there.")
    }
    /// Instead of everything that's here. Undo brings that back.
    func open(_ p: Project, from file: URL) {
        let had = !workspace.isEmpty, notes = workspace.open(p, name: file.lastPathComponent)
        project = file
        mode = .prepare
        fit()
        if !notes.isEmpty { fail((["Opened \(file.lastPathComponent)."] + notes).joined(separator: "\n")) }
        else { tell("Opened \(file.lastPathComponent)." + (had ? " ⌘Z brings back what was there." : "")) }
    }
}
