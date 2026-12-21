import CryptoKit
import Foundation

// New versions are GitHub releases of `UpdateFeed.repository`, each with the disk image `tools/release.sh` makes
// (Strata-Slicer-<version>.dmg). The app asks GitHub for the latest release once a day. When it's newer, the app downloads
// it, checks it (the SHA-256 GitHub lists for it, the app id, the version, a valid signature), and keeps the new app ready.
// It goes in when you quit, or right away with Restart to update. A small helper swaps it in once Strata has quit.
// Ported from Loadie's Updater.swift, plus the checksum check from the Kiri fork.

/// Where releases come from.
public enum UpdateFeed {
    public static let repository = "iamalextodoran/strata-slicer-releases"
    /// The source, which the AGPL asks to be public. Each release links to its tag here.
    public static let source = "iamalextodoran/strata-slicer"
    public static var latest: URL { URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }
    public static var releases: URL { URL(string: "https://github.com/\(repository)/releases")! }
    public static var issues: URL { URL(string: "https://github.com/\(source)/issues")! }
    public static let appName = "Strata Slicer.app"
    public static func diskImage(_ version: String) -> String { "Strata-Slicer-\(version).dmg" }
}

/// A published version.
public struct Release: Equatable, Sendable {
    /// "0.6.0", the tag without its "v".
    public let version: String
    public let notes: String
    public let dmg: URL
    /// The disk image's size in bytes, as GitHub lists it.
    public let size: Int
    /// Lowercase hex, from GitHub's `digest` of the disk image.
    public let sha256: String
    public let page: URL
    public init(version: String, notes: String, dmg: URL, size: Int, sha256: String, page: URL) {
        self.version = version; self.notes = notes; self.dmg = dmg; self.size = size; self.sha256 = sha256; self.page = page
    }
}

/// The decisions, apart so they can be tested.
public enum UpdateLogic {
    /// Automatic checks: at most once a day.
    public static let checkInterval: TimeInterval = 24 * 3600

    /// GitHub's "latest release" JSON, or nil if it isn't one this app can install: a draft, a prerelease, no disk image, no
    /// checksum, or a download from anywhere but this repository's releases. `local` lets a test serve it from 127.0.0.1.
    public static func parse(_ data: Data, repository: String = UpdateFeed.repository, local: Bool = false) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String,
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true else { return nil }
        let version = normalized(tag)
        guard components(version) != nil else { return nil }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        guard let a = assets.first(where: { $0["name"] as? String == UpdateFeed.diskImage(version) }),
              let link = a["browser_download_url"] as? String, let url = URL(string: link),
              let digest = a["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let sha = String(digest.dropFirst(7)).lowercased()
        guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else { return nil }
        let fromGitHub = link.hasPrefix("https://github.com/\(repository)/releases/download/")
        let fromTest = local && (url.scheme == "http" || url.scheme == "https") && url.host == "127.0.0.1"
        guard fromGitHub || fromTest else { return nil }
        let page = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? UpdateFeed.releases
        return Release(version: version, notes: notes(json["body"] as? String ?? ""), dmg: url, size: a["size"] as? Int ?? 0, sha256: sha, page: page)
    }

    /// What's new, without the "Installing" part that's for people downloading it by hand.
    static func notes(_ body: String) -> String {
        let cut = body.range(of: "\n## Installing")?.lowerBound ?? body.endIndex
        return String(body[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "v0.6.0" → "0.6.0".
    public static func normalized(_ tag: String) -> String {
        let t = tag.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("v") || t.hasPrefix("V") ? String(t.dropFirst()) : t
    }

    /// "0.6.0" → [0, 6, 0]; nil unless it's numbers with dots.
    public static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        let n = parts.compactMap { Int($0) }
        return n.count == parts.count && n.allSatisfy { $0 >= 0 } ? n : nil
    }

    /// Whether `candidate` comes after `current`. "0.6" is "0.6.0". Versions that can't be read are never newer.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard var a = components(candidate), var b = components(current) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        for (x, y) in zip(a, b) where x != y { return x > y }
        return false
    }

    public static func checkDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= checkInterval || now < last      // a clock set back counts as due
    }

    /// How an update can go in for the app at `path`.
    public enum Method: Equatable, Sendable {
        case replace
        /// Open the disk image to drag it over, and why.
        case diskImage(reason: String)
    }

    public static func method(path: String, folderWritable: Bool, appWritable: Bool) -> Method {
        guard path.hasSuffix(".app") else { return .diskImage(reason: "This copy of Strata isn't an app (a development build).") }
        if path.contains("/AppTranslocation/") {
            return .diskImage(reason: "macOS runs this copy of Strata from a hidden place, so it can't replace itself. Drag the new one to Applications.")
        }
        if path.hasPrefix("/Volumes/") { return .diskImage(reason: "Strata is running from the disk image. Drag the new one to Applications.") }
        guard folderWritable && appWritable else { return .diskImage(reason: "Strata can't write to its folder. Drag the new one over the old one.") }
        return .replace
    }

    /// Swaps the new app in once Strata has quit. Paths are arguments, never pasted into the script. Arguments: pid, the
    /// installed app, the new app, a scratch folder, what opens the app afterwards (/usr/bin/open, or /usr/bin/true when it
    /// goes in on quit), and how many seconds to watch for it to start. The engine and strata-mcp run from the app too:
    /// they get 5 s to finish, then they're stopped. If the new app can't go in, the old one goes back.
    public static let swapScript = #"""
    pid="$1"; app="$2"; new="$3"; scratch="$4"; opener="$5"; watch="${6:-0}"
    log() { echo "$(date '+%H:%M:%S') $*"; }
    # The path goes in through the environment: on a command line, awk would find itself.
    fromAppLines() { ps -axww -o pid=,ppid=,command= | IN="$app/Contents/MacOS/" awk 'index($0, ENVIRON["IN"])'; }
    fromApp() { fromAppLines | awk '{ print $1 }'; }
    log "waiting for Strata ($pid) to quit"
    for _ in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -0 "$pid" 2>/dev/null && log "still running after 10 s; going ahead" || log "it has quit"
    [ -n "$(fromApp)" ] && log "still running from the app: $(fromAppLines | cut -c1-200 | tr '\n' ';')"
    until=$(($(date +%s) + 5))
    while [ -n "$(fromApp)" ] && [ "$(date +%s)" -lt "$until" ]; do sleep 0.2; done
    left=$(fromApp)
    if [ -n "$left" ]; then log "stopping what still runs from the app: $(ps -o pid=,command= -p "$(echo $left | tr ' ' ,)" | tr '\n' ';')"; kill -9 $left 2>/dev/null; sleep 0.3; fi
    if mv "$app" "$scratch/previous.app"; then
      if mv "$new" "$app"; then log "new version in place"; rm -rf "$scratch/previous.app"
      else log "couldn't move the new version in; putting the old one back"; mv "$scratch/previous.app" "$app"; fi
    else
      log "couldn't move the old version aside; leaving it"
    fi
    "$opener" "$app"; log "open exited $?"
    i=0
    while [ "$i" -lt "$watch" ]; do
      i=$((i + 1)); sleep 1
      if [ -n "$(fromApp)" ]; then log "running after ${i} s"; break; fi
      if [ "$i" = 20 ]; then "$opener" "$app"; log "not running after 20 s; opened again"; fi
    done
    rm -rf "$scratch"
    log "done"
    """#

    /// The first `limit` characters, cut at a line break where it can.
    public static func shortNotes(_ notes: String, limit: Int = 800) -> String {
        let t = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        let head = String(t.prefix(limit))
        if let cut = head.range(of: "\n", options: .backwards), head.distance(from: head.startIndex, to: cut.lowerBound) > limit / 2 { return String(head[..<cut.lowerBound]) + "\n…" }
        return head + "…"
    }
}

/// Checking and unpacking a downloaded update. Slow parts: call them off the main thread.
public enum UpdateInstall {
    public struct Problem: LocalizedError {
        public let errorDescription: String?
        public init(_ m: String) { errorDescription = m }
    }

    /// Lowercase hex, read in pieces so a big file doesn't fill the memory.
    public static func sha256(of file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hash.update(data: d) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Checks the disk image against the release, takes the app out of it and checks the app. Returns the app, in `scratch`.
    /// `team` is the signer of the running app: a signed copy only takes updates from the same signer.
    public static func unpack(_ dmg: URL, _ r: Release, into scratch: URL, bundleID: String, team: String?) throws -> URL {
        let fm = FileManager.default
        if r.size > 0, let size = (try? fm.attributesOfItem(atPath: dmg.path))?[.size] as? Int, size != r.size {
            throw Problem("The download is incomplete (\(size) of \(r.size) bytes).")
        }
        guard try sha256(of: dmg) == r.sha256 else { throw Problem("The download changed on the way: its checksum isn't the one GitHub lists. Nothing was installed.") }
        let mount = scratch.appending(path: "mount", directoryHint: .isDirectory)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mount.path]).status == 0 else {
            throw Problem("Couldn't open the disk image.")
        }
        defer { if run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"]).status != 0 { run("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"]) } }
        let source = mount.appending(path: UpdateFeed.appName, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: source.path) else { throw Problem("The disk image has no \(UpdateFeed.appName).") }
        let copy = scratch.appending(path: UpdateFeed.appName, directoryHint: .isDirectory)
        // ditto keeps the app exactly as it was signed
        guard run("/usr/bin/ditto", [source.path, copy.path]).status == 0 else { throw Problem("Couldn't copy the new version.") }
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", copy.path])
        let info = NSDictionary(contentsOf: copy.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID else { throw Problem("The downloaded app isn't Strata Slicer.") }
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard v == r.version else { throw Problem("The downloaded app is version \(v), not \(r.version).") }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path]).status == 0 else { throw Problem("The downloaded app's signature isn't valid.") }
        if let team, teamID(of: copy) != team { throw Problem("The downloaded app isn't signed by Strata's developer.") }
        return copy
    }

    /// The signer's team, or nil when signed ad hoc.
    public static func teamID(of app: URL) -> String? {
        for line in run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path]).output.split(whereSeparator: \.isNewline) where line.hasPrefix("TeamIdentifier=") {
            let t = line.dropFirst(15).trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t == "not set" ? nil : t
        }
        return nil
    }

    @discardableResult
    public static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(filePath: tool); p.arguments = args
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
}
