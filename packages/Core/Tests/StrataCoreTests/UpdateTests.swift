import Foundation
import Testing
@testable import StrataCore

@Suite("Updates")
struct UpdateTests {
    static let sha = String(repeating: "ab", count: 32)
    static func release(_ o: [String: Any] = [:], asset a: [String: Any] = [:]) -> Data {
        let asset: [String: Any] = ["name": "Strata-Slicer-0.7.0.dmg", "size": 5, "digest": "sha256:\(sha)",
                                    "browser_download_url": "https://github.com/\(UpdateFeed.repository)/releases/download/v0.7.0/Strata-Slicer-0.7.0.dmg"].merging(a) { $1 }
        let r: [String: Any] = ["tag_name": "v0.7.0", "body": "New things.\n\n## Installing\n\nDrag it.", "assets": [asset.filter { !($0.value is NSNull) }]].merging(o) { $1 }
        return try! JSONSerialization.data(withJSONObject: r)
    }

    @Test("A release gives its version, notes without the install part, and the checksum")
    func parse() throws {
        let r = try #require(UpdateLogic.parse(Self.release()))
        #expect(r.version == "0.7.0" && r.notes == "New things." && r.sha256 == Self.sha && r.size == 5)
    }

    @Test("Refused: draft, prerelease, no checksum, another name, a download from elsewhere")
    func refused() {
        #expect(UpdateLogic.parse(Self.release(["draft": true])) == nil)
        #expect(UpdateLogic.parse(Self.release(["prerelease": true])) == nil)
        #expect(UpdateLogic.parse(Self.release(asset: ["digest": NSNull()])) == nil)
        #expect(UpdateLogic.parse(Self.release(asset: ["digest": "sha256:12"])) == nil)
        #expect(UpdateLogic.parse(Self.release(asset: ["name": "Strata.dmg"])) == nil)
        #expect(UpdateLogic.parse(Self.release(asset: ["browser_download_url": "https://example.com/Strata-Slicer-0.7.0.dmg"])) == nil)
        #expect(UpdateLogic.parse(Self.release(asset: ["browser_download_url": "https://github.com/someone/else/releases/download/v0.7.0/Strata-Slicer-0.7.0.dmg"])) == nil)
        let local = Self.release(asset: ["browser_download_url": "http://127.0.0.1:8000/x.dmg"])
        #expect(UpdateLogic.parse(local) == nil && UpdateLogic.parse(local, local: true) != nil)
    }

    @Test("Versions")
    func versions() {
        #expect(UpdateLogic.isNewer("0.7.0", than: "0.6.9") && UpdateLogic.isNewer("1.0", than: "0.10.4") && UpdateLogic.isNewer("0.6.1", than: "0.6"))
        #expect(!UpdateLogic.isNewer("0.6", than: "0.6.0") && !UpdateLogic.isNewer("0.5.9", than: "0.6") && !UpdateLogic.isNewer("1.0", than: "dev") && !UpdateLogic.isNewer("x", than: "0.1"))
        let now = Date()
        #expect(UpdateLogic.checkDue(last: nil, now: now) && UpdateLogic.checkDue(last: now - 90_000, now: now) && !UpdateLogic.checkDue(last: now - 3600, now: now) && UpdateLogic.checkDue(last: now + 60, now: now))
        #expect(UpdateLogic.method(path: "/Applications/Strata Slicer.app", folderWritable: true, appWritable: true) == .replace)
        for p in ["/private/var/folders/x/AppTranslocation/y/Strata Slicer.app", "/Volumes/Strata/Strata Slicer.app", "/usr/local/bin/strata"] {
            #expect(UpdateLogic.method(path: p, folderWritable: true, appWritable: true) != .replace)
        }
        #expect(UpdateLogic.method(path: "/Applications/Strata Slicer.app", folderWritable: false, appWritable: true) != .replace)
    }

    /// An ad-hoc signed app with this id and version.
    static func app(in folder: URL, version: String, id: String = "com.iamalextodoran.strata-slicer") throws -> URL {
        let app = folder.appending(path: UpdateFeed.appName), c = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: c.appending(path: "MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: c.appending(path: "MacOS/Strata"))
        try (["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Strata", "CFBundlePackageType": "APPL"] as NSDictionary).write(to: c.appending(path: "Info.plist"))
        #expect(UpdateInstall.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]).status == 0)
        return app
    }
    static func folder() throws -> URL {
        let f = FileManager.default.temporaryDirectory.appending(path: "strata-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }
    static func diskImage(version: String, id: String = "com.iamalextodoran.strata-slicer", in root: URL) throws -> (URL, Release) {
        let stage = root.appending(path: "stage-\(version)-\(id.count)")
        _ = try app(in: stage, version: version, id: id)
        let dmg = root.appending(path: "u-\(version)-\(id.count).dmg")
        #expect(UpdateInstall.run("/usr/bin/hdiutil", ["create", "-quiet", "-fs", "HFS+", "-volname", "Strata", "-srcfolder", stage.path, "-format", "UDZO", dmg.path]).status == 0)
        let size = try FileManager.default.attributesOfItem(atPath: dmg.path)[.size] as! Int
        return (dmg, Release(version: version, notes: "", dmg: dmg, size: size, sha256: try UpdateInstall.sha256(of: dmg), page: UpdateFeed.releases))
    }

    @Test("Takes the app out of the disk image only when the checksum, id, version and signature are right")
    func unpack() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (dmg, r) = try Self.diskImage(version: "0.7.0", in: root)
        func attempt(_ r: Release, _ dmg: URL) throws -> URL {
            let scratch = root.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            return try UpdateInstall.unpack(dmg, r, into: scratch, bundleID: "com.iamalextodoran.strata-slicer", team: nil)
        }
        let app = try attempt(r, dmg)
        #expect(NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String == "0.7.0")
        let bad = Release(version: r.version, notes: "", dmg: dmg, size: r.size, sha256: Self.sha, page: r.page)
        #expect { try attempt(bad, dmg) } throws: { "\($0.localizedDescription)".contains("changed on the way") }
        let other = Release(version: "0.7.1", notes: "", dmg: dmg, size: r.size, sha256: r.sha256, page: r.page)
        #expect { try attempt(other, dmg) } throws: { "\($0.localizedDescription)".contains("not 0.7.1") }
        let (stranger, sr) = try Self.diskImage(version: "0.7.0", id: "com.example.other", in: root)
        #expect { try attempt(sr, stranger) } throws: { "\($0.localizedDescription)".contains("isn't Strata") }
        let short = Release(version: r.version, notes: "", dmg: dmg, size: r.size + 1, sha256: r.sha256, page: r.page)
        #expect { try attempt(short, dmg) } throws: { "\($0.localizedDescription)".contains("incomplete") }
    }

    @Test("The helper swaps the new app in, and puts the old one back if it can't")
    func swap() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = try Self.app(in: root.appending(path: "Applications"), version: "0.6.0")
        let new = try Self.app(in: root.appending(path: "new"), version: "0.7.0")
        let scratch = root.appending(path: "scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let r = UpdateInstall.run("/bin/sh", ["-c", UpdateLogic.swapScript, "strata-update", "999999", installed.path, new.path, scratch.path, "/usr/bin/true", "0"])
        #expect(r.status == 0 && r.output.contains("new version in place") && r.output.contains("done"), "\(r.output)")
        #expect(NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String == "0.7.0")
        #expect(!FileManager.default.fileExists(atPath: scratch.path) && !FileManager.default.fileExists(atPath: new.path))
        // nothing to move in: the old one stays
        let scratch2 = root.appending(path: "scratch2")
        try FileManager.default.createDirectory(at: scratch2, withIntermediateDirectories: true)
        let r2 = UpdateInstall.run("/bin/sh", ["-c", UpdateLogic.swapScript, "strata-update", "999999", installed.path, root.appending(path: "missing.app").path, scratch2.path, "/usr/bin/true", "0"])
        #expect(r2.output.contains("putting the old one back") && FileManager.default.fileExists(atPath: installed.appending(path: "Contents/Info.plist").path), "\(r2.output)")
    }
}
