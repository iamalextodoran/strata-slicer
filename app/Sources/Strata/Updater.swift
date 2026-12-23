import AppKit
import StrataCore

/// Asks GitHub for a newer Strata, downloads and checks it, and puts it in on Restart or when you quit. The rules are in
/// StrataCore's Updates.swift. It never restarts by itself, and Restart waits while a slice runs.
@MainActor @Observable
final class Updater {
    enum Status: Equatable {
        case idle, checking, upToDate
        case downloading(Release)
        /// Checked and unpacked: goes in on Restart, or when Strata quits.
        case ready(Release)
        /// Can't replace itself here: the disk image is in Downloads.
        case byHand(Release, reason: String, dmg: URL)
        case failed(String)
    }
    private(set) var status = Status.idle
    /// What a check from About found, when that isn't a new version. About shows it.
    private(set) var answer: String?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var newApp: URL?
    @ObservationIgnored private var scratch: URL?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var byHand = false

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    static var log: URL { (Home.isTest ? Home.folder : FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Strata Slicer")).appending(path: "update.log") }

    /// The checks point these at a server of their own.
    private var feed: URL {
        #if CHECKS
        if let s = ProcessInfo.processInfo.environment["STRATA_UPDATE_FEED"], let u = URL(string: s) { return u }
        #endif
        return UpdateFeed.latest
    }
    private var local: Bool { feed.host == "127.0.0.1" }
    private var opener: String {
        #if CHECKS
        if let o = ProcessInfo.processInfo.environment["STRATA_UPDATE_OPENER"] { return o }
        #endif
        return "/usr/bin/open"
    }

    var isBusy: Bool { if case .checking = status { true } else if case .downloading = status { true } else { false } }
    var release: Release? {
        switch status { case .downloading(let r), .ready(let r), .byHand(let r, _, _): r; default: nil }
    }

    /// A while after opening, then every few hours, when a check is due and checks are on.
    func start() {
        let t = Timer(timeInterval: 3 * 3600, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkIfDue() } }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
        Task { try? await Task.sleep(for: .seconds(15)); checkIfDue() }
    }
    private func checkIfDue() {
        guard let p = model?.preferences, p.checksUpdates, !isBusy, release == nil, UpdateLogic.checkDue(last: p.lastUpdateCheck, now: Date()) else { return }
        check(byHand: false)
    }

    /// One from the menu says what it found; one by itself stays quiet unless there's something new.
    func check(byHand: Bool) {
        guard !isBusy else { return }
        if case .ready = status { if byHand { model?.dialog = .update }; return }
        self.byHand = byHand; answer = nil
        status = .checking
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("StrataSlicer/\(Self.version)", forHTTPHeaderField: "User-Agent")
        Task {
            let got = try? await URLSession.shared.data(for: request)
            let code = (got?.1 as? HTTPURLResponse)?.statusCode ?? 0
            model?.preferences.lastUpdateCheck = Date()
            guard let data = got?.0, code == 200, let r = UpdateLogic.parse(data, local: local) else {
                status = .idle
                if byHand { say(isProblem: true, code == 404 ? "No version of Strata has been published yet." : code == 0 ? "Couldn't reach GitHub. Are you online?" : "GitHub answered \(code). Try again later.") }
                return
            }
            guard UpdateLogic.isNewer(r.version, than: Self.version) else {
                status = .upToDate
                if byHand { say("You have the newest Strata, \(Self.version).") }
                return
            }
            guard byHand || r.version != model?.preferences.skippedVersion else { status = .idle; return }
            download(r)
            // the update window follows the download, unless something else was opened meanwhile
            if byHand, model?.dialog == nil || model?.dialog == .about { model?.dialog = .update }
        }
    }
    private func say(isProblem: Bool = false, _ text: String) { if model?.dialog == .about { answer = text } else { model?.tell(text, isProblem: isProblem) } }
    func forgetAnswer() { answer = nil }

    private func download(_ r: Release) {
        status = .downloading(r)
        let fm = FileManager.default, app = Bundle.main.bundleURL
        let method = UpdateLogic.method(path: app.path, folderWritable: fm.isWritableFile(atPath: app.deletingLastPathComponent().path), appWritable: fm.isWritableFile(atPath: app.path))
        Task {
            do {
                // on the app's own disk, so putting it in is a rename and not a copy
                let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
                let (tmp, response) = try await URLSession.shared.download(from: r.dmg)
                let dmg = scratch.appending(path: UpdateFeed.diskImage(r.version))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateInstall.Problem("The download failed (\((response as? HTTPURLResponse)?.statusCode ?? 0)).") }
                try fm.moveItem(at: tmp, to: dmg)
                if case .diskImage(let reason) = method {
                    guard try UpdateInstall.sha256(of: dmg) == r.sha256 else { throw UpdateInstall.Problem("The download changed on the way: its checksum isn't the one GitHub lists.") }
                    let kept = (fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? scratch).appending(path: dmg.lastPathComponent)
                    try? fm.removeItem(at: kept)
                    let final = (try? fm.moveItem(at: dmg, to: kept)) != nil ? kept : dmg
                    status = .byHand(r, reason: reason, dmg: final)
                    if !byHand, model?.isCovered == false { model?.dialog = .update }
                    return
                }
                let id = Bundle.main.bundleIdentifier ?? "com.iamalextodoran.strata-slicer", team = UpdateInstall.teamID(of: app)
                let new = try await Task.detached { try UpdateInstall.unpack(dmg, r, into: scratch, bundleID: id, team: team) }.value
                try? fm.removeItem(at: dmg)
                self.newApp = new; self.scratch = scratch
                status = .ready(r)
            } catch {
                status = .failed(error.localizedDescription)
                if model?.dialog == .update { model?.dialog = nil }        // it has nothing to show any more
                if byHand { model?.fail("The update didn't install: \(error.localizedDescription)") }
            }
        }
    }

    /// Not while a slice runs: the slice would be lost.
    var canRestart: Bool { if case .ready = status { !(model?.slicing.isRunning ?? false) } else { false } }

    func restart() {
        guard canRestart else { return }
        swapIn(opener: opener, watch: opener == "/usr/bin/open" ? 60 : 0)
        NSApp.terminate(nil)
    }

    /// When Strata quits with an update ready, it goes in, and opens only when asked to. false when there's nothing to put in.
    @discardableResult func quitting(reopen: Bool = false) -> Bool {
        guard case .ready = status, newApp != nil else { return false }
        swapIn(opener: reopen ? opener : "/usr/bin/true", watch: 0)
        return true
    }

    func skip() {
        guard let r = release else { return }
        model?.preferences.skippedVersion = r.version
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        newApp = nil; scratch = nil; status = .idle
        model?.dialog = nil
    }

    /// The helper swaps the app once Strata has quit. What it does goes to ~/Library/Logs/Strata Slicer/update.log.
    private func swapIn(opener: String, watch: Int) {
        guard let newApp, let scratch, case .ready(let r) = status else { return }
        let log = Self.log
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: Data("Strata Slicer \(Self.version) → \(r.version)\n".utf8))
        let out = (try? FileHandle(forWritingTo: log)).map { h -> FileHandle in h.seekToEndOfFile(); return h } ?? .nullDevice
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", UpdateLogic.swapScript, "strata-update", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path, newApp.path, scratch.path, opener, String(watch)]
        helper.standardOutput = out; helper.standardError = out
        do { try helper.run() } catch { status = .failed("Couldn't start the installer: \(error.localizedDescription)") }
        self.newApp = nil
    }
}
