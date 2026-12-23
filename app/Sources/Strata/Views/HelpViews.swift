import AppKit
import StrataCore
import SwiftUI

/// A new version: what's new, and Restart to update.
struct UpdateDialog: View {
    let model: AppModel
    var body: some View {
        let u = model.updater
        if let r = u.release {
            DialogFrame(icon: .export, title: "Strata Slicer \(r.version)", width: 460, close: { model.closeDialog() }, confirm: { u.restart() }) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(text(u.status, r)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    let notes = UpdateLogic.shortNotes(r.notes)
                    if !notes.isEmpty {
                        ScrollView { Text((try? AttributedString(markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(notes)).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10) }
                            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true).background(RoundedRectangle(cornerRadius: 10).fill(Color.surface2))
                    }
                    Button { NSWorkspace.shared.open(r.page) } label: { HStack(spacing: 4) { Text("See it on GitHub").font(.system(size: 11, weight: .medium)); IconView(.external, size: 11) }.foregroundStyle(Color.accentText) }.buttonStyle(Reach()).buttonStyle(.plain).help("Opens in your browser")
                }
                .padding(16)
            } footer: {
                if !u.isBusy { StrataButton("Skip this version", kind: .ghost, height: 32) { u.skip() } }
                Spacer()
                StrataButton("Later", height: 32) { model.dialog = nil }
                switch u.status {
                case .byHand(_, _, let dmg): StrataButton("Open the disk image", kind: .primary, height: 32) { NSWorkspace.shared.open(dmg); model.dialog = nil }
                case .downloading: StrataButton("Downloading…", kind: .primary, height: 32, busy: true) {}.disabled(true)
                default:
                    StrataButton("Restart to update", kind: .primary, height: 32, help: u.canRestart ? "Strata opens again in a few seconds, with the same bed" : "After the slice") { u.restart() }.disabled(!u.canRestart)
                }
            }
        }
    }
    private func text(_ s: Updater.Status, _ r: Release) -> String {
        switch s {
        case .byHand(_, let reason, _): "It's downloaded and checked, in your Downloads folder. \(reason)"
        case .downloading: "Downloading it. You have \(Updater.version)."
        default: "It's downloaded and checked. It goes in when you quit Strata, or now with Restart. You have \(Updater.version)."
        }
    }
}

/// The app itself: a click on its name in the top bar.
struct AboutDialog: View {
    let model: AppModel
    var body: some View {
        let u = model.updater
        DialogFrame(icon: .info, title: "About", width: 360, close: { model.closeDialog() }, confirm: { model.dialog = nil }) {
            VStack(spacing: 6) {
                Logo().frame(width: 84, height: 84).padding(.bottom, 8)
                Text("Strata Slicer").font(.system(size: 20, weight: .semibold))
                Text("Version \(Updater.version) (\(Updater.build))").font(.system(size: 12)).foregroundStyle(Color.muted).textSelection(.enabled)
                Text("© 2026 Alex Todoran. Free software, under the AGPL 3.0.").font(.system(size: 11.5)).foregroundStyle(Color.muted).multilineTextAlignment(.center).padding(.top, 6)
                SafetyNote().padding(.top, 8)
                HStack(spacing: 8) {
                    StrataButton("What's new", height: 30, web: true) { NSWorkspace.shared.open(UpdateFeed.releases) }
                    StrataButton("Source code", height: 30, web: true) { NSWorkspace.shared.open(URL(string: "https://github.com/\(UpdateFeed.source)")!) }
                    StrataButton("Licenses", height: 30) { model.dialog = .licenses }
                }
                .padding(.top, 14)
                // what it finds shows here, and a new version opens the update window instead
                Group {
                    if let r = u.release { StrataButton("Show \(r.version)", icon: .export, height: 30) { model.dialog = .update } }
                    else { StrataButton(u.isBusy ? "Checking…" : "Check for updates", icon: .reset, height: 30, busy: u.isBusy) { u.check(byHand: true) }.disabled(u.isBusy) }
                }
                .padding(.top, 2)
                if let answer = u.answer { Text(answer).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
                StrataCheckbox(title: "Update automatically", isOn: model.preferences.checksUpdates) { model.preferences.checksUpdates = $0 }
                    .help("Looks for a new version once a day, downloads it, and puts it in when you quit").padding(.top, 4)
            }
            .frame(maxWidth: .infinity).padding(20)
        }
    }
}

/// Strata's own license, and everyone's whose work is in it.
struct LicensesDialog: View {
    let model: AppModel
    var body: some View {
        DialogFrame(icon: .info, title: "Licenses and source code", width: 640, close: { model.closeDialog() }, confirm: { model.dialog = nil }) {
            LicenseText().frame(height: 420)
        } footer: {
            StrataButton("Source code of this version", height: 32, web: true) { NSWorkspace.shared.open(URL(string: "https://github.com/\(UpdateFeed.source)/tree/v\(Updater.version)")!) }
            Spacer()
            StrataButton("Close", kind: .primary, height: 32) { model.dialog = nil }
        }
    }
    static var text: String {
        let own = """
        Strata Slicer \(Updater.version) (\(Updater.build))
        © 2026 Alex Todoran

        Strata Slicer is free software: you can share it and change it under the terms of the GNU Affero General Public \
        License, version 3, as published by the Free Software Foundation. It comes with no warranty, not even that it's fit \
        for a particular purpose. The license is below, with the engine's.

        The source code of this version: https://github.com/\(UpdateFeed.source)/tree/v\(Updater.version)
        """
        let theirs = Bundle.main.url(forResource: "Licenses", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The licenses are in the app's Resources folder."
        return own + "\n\n" + theirs
    }
}

/// A plain text view: 7,000 lines are too many for SwiftUI's Text.
private struct LicenseText: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollableTextView(), t = s.documentView as! NSTextView
        t.isEditable = false; t.isSelectable = true; t.drawsBackground = false
        t.textContainerInset = NSSize(width: 14, height: 12)
        t.font = .monospacedSystemFont(ofSize: 11, weight: .regular); t.textColor = .labelColor
        t.string = LicensesDialog.text
        s.drawsBackground = false
        return s
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

/// What happened, plus what Strata knows about itself, as a new GitHub issue or on the clipboard.
struct BugDialog: View {
    let model: AppModel
    @State private var what = ""
    var body: some View {
        let facts = BugReport.facts(model)
        DialogFrame(icon: .warning, title: "Report a bug", width: 560, close: { model.closeDialog() }, isChanged: { !what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            VStack(alignment: .leading, spacing: 8) {
                Text("What happened, and what did you expect?").font(.system(size: 12, weight: .medium))
                TextEditor(text: $what).font(.system(size: 13)).scrollContentBackground(.hidden).padding(6).frame(height: 110)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.surface2)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.line))
                Text("Strata adds this. Nothing else, no files and no paths:").font(.system(size: 12, weight: .medium)).padding(.top, 4)
                ScrollView { Text(facts).font(.system(size: 11).monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(8) }
                    .frame(height: 150).background(RoundedRectangle(cornerRadius: 9).fill(Color.surface2))
                Text("GitHub opens with the report filled in, and it's on your clipboard too. You need a GitHub account to send it there. Without one, paste it into an email.")
                    .font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        } footer: {
            StrataButton("Copy", icon: .clipboard, height: 32) { copy(facts); model.tell("The report is on your clipboard.") }
            Spacer()
            StrataButton("Cancel", height: 32) { model.closeDialog() }
            StrataButton("Open on GitHub", kind: .primary, height: 32, web: true) {
                copy(facts)
                NSWorkspace.shared.open(BugReport.issue(what: what, facts: facts))
                model.dialog = nil
            }
        }
    }
    private func copy(_ facts: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(BugReport.body(what: what, facts: facts), forType: .string)
    }
}

enum BugReport {
    @MainActor static func facts(_ m: AppModel) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = ["Strata Slicer \(Updater.version) (\(Updater.build))", "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(chip()), \(ProcessInfo.processInfo.physicalMemory >> 30) GB"]
        lines += m.tools.describe().split(separator: "\n").map(String.init)
        lines.append("AI control: \(m.ai.isOn ? "on" : "off")\(m.ai.connected.isEmpty ? "" : ", connected: " + m.ai.connected.joined(separator: ", "))")
        if case .failed(let why) = m.updater.status { lines.append("Last update: \(why)") }
        if let t = m.message?.text { lines.append("On screen: \(t)") }
        // a path would show the user's name
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return lines.map { $0.replacingOccurrences(of: home, with: "~") }.joined(separator: "\n")
    }
    static func chip() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var b = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &b, &size, nil, 0)
        return String(decoding: b.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
    }
    static func body(what: String, facts: String) -> String {
        "\(what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(What happened?)" : what)\n\n```\n\(facts)\n```"
    }
    /// A new issue, filled in. Browsers and GitHub take about 8,000 characters, so a long one is cut: the clipboard has it all.
    static func issue(what: String, facts: String) -> URL {
        var body = body(what: what, facts: facts)
        if body.count > 6000 { body = String(body.prefix(6000)) + "\n```\n(Cut short. The whole report is on the clipboard: paste it here.)" }
        let title = what.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) } ?? ""
        var c = URLComponents(url: UpdateFeed.issues.appending(path: "new"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body)]
        return c.url!
    }
}
