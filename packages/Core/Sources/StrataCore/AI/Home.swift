import Foundation

/// Where Strata keeps its own files.
public enum Home {
    /// Tests use STRATA_HOME to stay away from the real one.
    public static var isTest: Bool { ProcessInfo.processInfo.environment["STRATA_HOME"] != nil }
    public static var folder: URL {
        if let f = ProcessInfo.processInfo.environment["STRATA_HOME"] { return URL(filePath: f) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Strata Slicer")
    }
    /// Programs on this Mac that let an AI in connect here.
    public static var socket: URL { folder.appending(path: "ai.sock") }
}

/// What the user chose in the app. Only the app writes it.
public struct Preferences: Codable, Sendable, Equatable {
    public enum Theme: String, Codable, Sendable, CaseIterable { case light, dark, auto }
    public var theme = Theme.auto
    public var aiControl = false
    /// All settings, not just the ones that change from print to print.
    public var expert = false
    public var showsSettings = true
    public var prices = Prices()
    /// The printer, profile and settings from last time.
    public var setup: Profile?
    /// Ask GitHub once a day for a newer version.
    public var checksUpdates = true
    /// A version you said to skip: it isn't offered again until a newer one.
    public var skippedVersion: String?
    public var lastUpdateCheck: Date?
    /// Tips already shown, so each comes once.
    public var seenTips: [String] = []
    /// The preview's color list is open, not just its title.
    public var colorsOpen = false
    /// A printer was picked in the welcome. Until then the welcome shows when Strata opens. Preferences saved before there
    /// was a welcome come from someone who already set Strata up, so it's true for them.
    public var pickedPrinter = false
    /// Printers that take prints over the network. Their keys are in the Keychain.
    public var servers: [PrintServer] = []
    /// The project file that's open.
    public var project: String?
    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        theme = (try? c.decode(Theme.self, forKey: .theme)) ?? .auto
        aiControl = (try? c.decode(Bool.self, forKey: .aiControl)) ?? false
        expert = (try? c.decode(Bool.self, forKey: .expert)) ?? false
        showsSettings = (try? c.decode(Bool.self, forKey: .showsSettings)) ?? true
        prices = (try? c.decode(Prices.self, forKey: .prices)) ?? Prices()
        setup = try? c.decode(Profile.self, forKey: .setup)
        checksUpdates = (try? c.decode(Bool.self, forKey: .checksUpdates)) ?? true
        skippedVersion = try? c.decode(String.self, forKey: .skippedVersion)
        lastUpdateCheck = try? c.decode(Date.self, forKey: .lastUpdateCheck)
        seenTips = (try? c.decode([String].self, forKey: .seenTips)) ?? []
        colorsOpen = (try? c.decode(Bool.self, forKey: .colorsOpen)) ?? false
        pickedPrinter = (try? c.decode(Bool.self, forKey: .pickedPrinter)) ?? true
        servers = (try? c.decode([PrintServer].self, forKey: .servers)) ?? []
        project = try? c.decode(String.self, forKey: .project)
    }
    private static var file: URL { Home.folder.appending(path: "preferences.json") }
    public static func load() -> Preferences { (try? JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))) ?? Preferences() }
    public func save() throws {
        try FileManager.default.createDirectory(at: Home.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}
