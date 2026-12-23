import StrataCore
import SwiftUI

/// Switching AI control on, and what to paste where.
struct ConnectView: View {
    let model: AppModel
    enum Client: CaseIterable { case claudeCode, claude, codex, other
        var title: String { switch self { case .claudeCode: "Claude Code"; case .claude: "Claude app"; case .codex: "Codex"; case .other: "Other" } }
    }
    @State private var client = Client.claudeCode
    @State private var copied = false
    @State private var test = Test.none
    enum Test: Equatable { case none, running, ok(String), failed(String) }

    var body: some View {
        ZStack {
            Button { model.showsConnect = false } label: { Color.black.opacity(0.35).contentShape(Rectangle()) }.buttonStyle(.plain).focusable(false).accessibilityLabel("Close")
            Card(radius: 22) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        IconView(.ai, size: 18).foregroundStyle(Color.accent)
                        Text("Connect an AI").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        StrataButton(icon: .close, kind: .ghost, help: "Close") { model.showsConnect = false }
                    }
                    .padding(.leading, 18).padding(.trailing, 10).frame(height: 50)
                    Color.line.frame(height: 1)
                    VStack(alignment: .leading, spacing: 16) { permission; setup; check }.padding(18)
                }
            }
            .frame(width: 560).accessibilityElement(children: .contain).accessibilityLabel("Connect an AI").accessibilityAddTraits(.isModal).accessibilityAction(.escape) { model.showsConnect = false }.transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
        .transition(.opacity)
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Let AI apps use Strata").fontWeight(.semibold)
                    Text("Only apps on this Mac, and only while Strata is open.").font(.system(size: 12)).foregroundStyle(Color.muted)
                }
                Spacer()
                StrataSwitch(label: "Let AI apps use Strata", isOn: model.ai.isOn) { model.setAI($0); test = .none }
            }
            Text("They can open models, change them and the print settings, slice, look at the bed, and save new files and profiles. Strata asks you before they replace a file or change a saved profile, filament or printer. They can't send anything to a printer. You can stop them at any time. ⌘Z takes back changes to the bed and the settings, not saved files or profiles.")
                .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.surface2))
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Segments(all: Client.allCases.map { ($0, $0.title) }, picked: client) { client = $0; copied = false }
            Text(LocalizedStringKey(instructions)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                Text(snippet).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                StrataButton(copied ? "Copied" : "Copy", icon: copied ? .check : .clipboard, height: 26) {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(snippet, forType: .string); copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
            }
            .padding(10).frame(minHeight: 146, alignment: .top)                  // the tabs stay under the pointer
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.surface2)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.line))
        }
    }

    private var check: some View {
        HStack(alignment: .top, spacing: 10) {
            StrataButton("Test", icon: .play, kind: .primary) { runTest() }.disabled(test == .running)
            Group {
                switch test {
                case .none: Text(model.ai.connected.isEmpty ? "Checks that an AI app can reach Strata." : "Connected now: \(model.ai.connected.joined(separator: ", "))").foregroundStyle(Color.muted)
                case .running: Text("Testing…").foregroundStyle(Color.muted)
                case .ok(let t): Text(t).foregroundStyle(Color.good)
                case .failed(let t): Text(t).foregroundStyle(Color.danger)
                }
            }
            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            Spacer(minLength: 0)
        }
    }

    private var instructions: String {
        switch client {
        case .claudeCode: "Paste this into Terminal, then start Claude Code and ask it to open a model."
        case .claude: "In Claude, open **Settings › Developer › Edit Config**, add this to the file and restart Claude."
        case .codex: "Paste this into Terminal, then start Codex and ask it to open a model."
        case .other: "Any app that can use local MCP servers works. Most take this in their MCP settings:"
        }
    }
    static var program: String { Bundle.main.bundleURL.appending(path: "Contents/MacOS/strata-mcp").path }
    private var snippet: String {
        let p = Self.program, quoted = "'" + p.replacingOccurrences(of: "'", with: "'\\''") + "'"
        switch client {
        case .claudeCode: return "claude mcp add --scope user strata-slicer -- \(quoted)"
        case .codex: return "codex mcp add strata-slicer -- \(quoted)"
        case .claude, .other:
            let escaped = String(decoding: (try? JSONEncoder().encode(JSON.string(p))) ?? Data(), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
            return "{\n  \"mcpServers\": {\n    \"strata-slicer\": {\n      \"command\": \(escaped)\n    }\n  }\n}"
        }
    }

    private func runTest() {
        test = .running
        Task {
            let r = await ConnectionTest.run(Self.program)
            test = switch r { case .success(let t): .ok(t); case .failure(let e): .failed(e.localizedDescription) }
        }
    }
}

/// Does what an AI app does: starts strata-mcp, says hello and asks what's on the bed.
enum ConnectionTest {
    static func run(_ program: String) async -> Result<String, Error> {
        await Task.detached {
            Result {
                let p = Process(), to = Pipe(), from = Pipe()
                p.executableURL = URL(filePath: program); p.standardInput = to; p.standardOutput = from; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { throw Refusal("strata-mcp is missing from the app. Download Strata again.") }
                let timeout = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
                defer { timeout.cancel(); try? to.fileHandleForWriting.close(); p.terminate() }
                for line in [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Connection test","version":"1"}}}"#,
                             #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_workspace","arguments":{}}}"#] {
                    try to.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
                }
                var got = Data()
                while true {
                    let d = from.fileHandleForReading.availableData
                    if d.isEmpty { throw Refusal("strata-mcp didn't answer. Restart Strata and try again.") }
                    got.append(d)
                    for line in got.split(separator: 10) {
                        guard case .object(let o)? = try? JSONDecoder().decode(JSON.self, from: Data(line)), o["id"] == 2, case .object(let r)? = o["result"], case .array(let c)? = r["content"], case .object(let t)? = c.first, case .string(let text)? = t["text"] else { continue }
                        if r["isError"] == true { throw Refusal(text.hasPrefix("AI control is off") ? "It reaches Strata, but AI control is off. Switch it on above." : text) }
                        return "It works. AI apps can reach Strata."
                    }
                }
            }
        }.value
    }
}
