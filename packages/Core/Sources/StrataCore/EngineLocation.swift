import Foundation

/// Where the slicing engine's program is.
public enum EngineLocation {
    public static func find() -> URL {
        if let path = ProcessInfo.processInfo.environment["STRATA_ENGINE"] { return URL(filePath: path) }
        let here = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
        var places = [here.appending(path: "strata-engine")]
        // while developing: the engine's build folder in the same repository
        var folder = here
        while folder.path != "/" { places.append(folder.appending(path: "engine/build/strata-engine")); folder.deleteLastPathComponent() }
        return places.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? places[0]
    }
}
