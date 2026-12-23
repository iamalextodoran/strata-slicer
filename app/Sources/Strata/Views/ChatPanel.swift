import StrataCore
import SwiftUI

/// Claude in Strata's own window, on the user's own API key. It uses the same tools as AI apps, under the same rules.
struct ChatPanel: View {
    let model: AppModel
    static let width: CGFloat = 340
    @State private var draft = ""
    @State private var keyDraft = ""
    @State private var changingKey = false
    @State private var keyProblem: String?
    @FocusState private var typing: Bool

    private var chat: Chat { model.chat }

    var body: some View {
        VStack(spacing: 0) {
            header
            Color.line.frame(height: 1)
            if !chat.hasKey || changingKey { keySetup } else {
                if !model.ai.isOn { offNote }
                conversation
                Color.line.frame(height: 1)
                input
            }
        }
        .frame(width: Self.width).frame(maxHeight: .infinity)
        .background(Color.surface)
        .overlay(alignment: .leading) { Color.line.frame(width: 1) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            IconView(.chat, size: 16).foregroundStyle(Color.accent)
            Text("Claude").font(.system(size: 13, weight: .semibold))
            if chat.hasKey && !changingKey {
                Dropdown(label: "Model", height: 24, items: { Chat.Model.allCases.enumerated().map { i, m in .init(id: i, title: m.title, icon: nil, picked: chat.model == m) { chat.model = m } } }) {
                    Text(chat.model.short).fontWeight(.medium)
                }
                .help("Opus is the most capable. Sonnet and Haiku cost less.")
            }
            Spacer()
            if chat.hasKey && !changingKey {
                StrataButton(icon: .more, kind: .ghost, help: "Change the API key") { changingKey = true; keyDraft = ""; keyProblem = nil }
                StrataButton(icon: .trash, kind: .ghost, help: "Start over: Claude forgets this conversation") { chat.clear() }.disabled(chat.lines.isEmpty)
            }
            StrataButton(icon: .close, kind: .ghost, help: "Close  ⌘J") { model.showsChat = false }
        }
        .padding(.leading, 14).padding(.trailing, 6).frame(height: 44)
    }

    private var offNote: some View {
        HStack(spacing: 10) {
            Text("Claude can talk now, and can change things once AI control is on.").font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            StrataSwitch(label: "Let AI apps use Strata", isOn: model.ai.isOn) { model.setAI($0) }
        }
        .padding(12).background(Color.surface2)
    }

    private var keySetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Anthropic API key").fontWeight(.semibold)
            Text(LocalizedStringKey("Make one at **platform.claude.com** under API keys. It stays in this Mac's Keychain and only goes to Anthropic, who bill the account it belongs to.\n\nWhat you write goes to Anthropic too, with the names and sizes of your models, where files are saved, and pictures of the bed when Claude looks."))
                .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            SecureField("sk-ant-…", text: $keyDraft)
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).padding(.horizontal, 8).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.surface2))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line))
                .accessibilityLabel("API key").onSubmit(saveKey)
            if let p = keyProblem { Text(p).font(.system(size: 12)).foregroundStyle(Color.danger) }
            HStack(spacing: 8) {
                StrataButton("Save", icon: .check, kind: .primary) { saveKey() }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if changingKey {
                    StrataButton("Cancel", kind: .ghost) { changingKey = false; keyDraft = "" }
                    Spacer()
                    StrataButton("Remove Key", icon: .trash, kind: .ghost) { try? chat.setKey(nil); changingKey = false; keyDraft = "" }
                }
            }
            Spacer()
        }
        .padding(14)
    }

    private func saveKey() {
        do { try chat.setKey(keyDraft); keyDraft = ""; changingKey = false; keyProblem = nil } catch { keyProblem = error.localizedDescription }
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if chat.lines.isEmpty {
                        Text("Ask for what you want printed, like \"make this as strong as you can, in under 3 hours\". Claude sets it up, and you see every change.")
                            .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                    }
                    ForEach(chat.lines) { ChatLineView(line: $0) }
                    if chat.busy { Text("Working…").font(.system(size: 12)).foregroundStyle(Color.muted) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(14).textSelection(.enabled)
            }
            .onChange(of: chat.lines.count) { withAnimation(.snappy) { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: chat.busy) { scroll.scrollTo("end", anchor: .bottom) }
        }
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask Claude", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).focused($typing).padding(.horizontal, 8).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.surface2))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(typing ? Color.accent : Color.line))
                .onSubmit(send).accessibilityLabel("Message to Claude")
            if chat.busy {
                StrataButton(icon: .stop, kind: .secondary, help: "Stop") { chat.stop() }
            } else {
                StrataButton(icon: .send, kind: .primary, help: "Send  ↩") { send() }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .onAppear { typing = true }
    }

    private func send() {
        guard !chat.busy else { return }
        chat.send(draft); draft = ""; typing = true
    }
}

struct ChatLineView: View {
    let line: Chat.Line
    var body: some View {
        switch line.kind {
        case .you:
            HStack { Spacer(minLength: 40); Text(line.text).padding(.horizontal, 10).padding(.vertical, 7).background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accent.opacity(0.14))) }
        case .claude:
            Text(LocalizedStringKey(line.text)).fixedSize(horizontal: false, vertical: true)
        case .tool(let failed):
            HStack(alignment: .top, spacing: 6) {
                IconView(failed ? .warning : .check, size: 12).foregroundStyle(failed ? Color.danger : Color.muted).padding(.top, 2)
                Text(line.text).font(.system(size: 12)).foregroundStyle(failed ? Color.danger : Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        case .problem:
            Text(line.text).font(.system(size: 12)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
    }
}
