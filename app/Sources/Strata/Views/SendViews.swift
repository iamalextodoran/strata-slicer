import StrataCore
import SwiftUI

/// In the export window: the cards that are in and the connected printers, each with its button.
struct Destinations: View {
    let model: AppModel, blocked: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.cards) { c in
                row(.save, c.name, c.free.map { "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free" } ?? "Card") {
                    StrataButton("Save", kind: .primary, help: "Save to \(c.name)") { model.save(to: c) }.disabled(model.savingToCard)
                }
            }
            ForEach(model.preferences.servers) { s in
                row(.printer, s.title, s.printer.map { "\(s.kind.title) · \($0)" } ?? s.kind.title) {
                    if let now = model.sending, now.server == s.id {
                        Text("\(Int(now.fraction * 100)) %").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.muted)
                        StrataButton("Stop", icon: .stop) { model.stopSending() }
                    } else {
                        StrataButton(icon: .edit, kind: .ghost, help: "Change this connection") { model.editServer(s) }
                        StrataButton("Send", help: "Only sends the file. Replaces one with the same name there.") { model.send(to: s, print: false) }.disabled(model.sending != nil)
                        StrataButton("Send and print", help: blocked ? "Fix what blocks the print first" : "Sends it and starts printing") { model.send(to: s, print: true) }.disabled(model.sending != nil || blocked)
                    }
                }
            }
            Button { model.editServer(nil) } label: { Text("Connect a printer: OctoPrint, Klipper or PrusaLink").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentText).contentShape(Rectangle()) }.buttonStyle(Reach()).buttonStyle(.plain)
        }
    }
    private func row(_ icon: Icon, _ title: String, _ detail: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: 8) {
            IconView(icon, size: 15).foregroundStyle(Color.muted)
            VStack(alignment: .leading, spacing: 1) { Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1); Text(detail).font(.system(size: 11)).foregroundStyle(Color.muted) }
            Spacer()
            buttons()
        }
        .padding(.horizontal, 10).frame(height: 44).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.surface2))
    }
}

/// Where a printer is and its key.
struct ServerDialog: View {
    let model: AppModel
    @State var draft: PrintServer
    @State private var secret = ""
    @State private var hasSecret = false
    @State private var test = ConnectView.Test.none
    var body: some View {
        let known = model.preferences.servers.contains { $0.id == draft.id }
        DialogFrame(icon: .printer, title: known ? draft.title : "Connect a printer", width: 460, close: { model.closeDialog() }, confirm: save, isChanged: { draft != model.editedServer || !secret.isEmpty }) {
            VStack(alignment: .leading, spacing: 10) {
                Segments(all: PrintServer.Kind.allCases.map { ($0, $0.title) }, picked: draft.kind, wide: true) { draft.kind = $0; test = .none }
                field("Address") { TextBox(label: "Address", text: draft.address, hint: "192.168.1.20 or octopi.local", live: { draft.address = $0; test = .none }, takesFocus: true) }
                field("Name") { TextBox(label: "Name", text: draft.name, hint: "If you like", live: { draft.name = $0 }) }
                field("Printer") {
                    Dropdown(label: "Printer", height: 30, items: { model.workspace.library.printers.enumerated().map { i, p in .init(id: i, title: p.name, icon: nil, picked: p.name == draft.printer) { draft.printer = p.name } } }) { Text(draft.printer ?? "Pick the one it is") }
                }
                if draft.kind == .prusaLink { field("User name") { TextBox(label: "User name", text: draft.user, live: { draft.user = $0; test = .none }) } }
                field(draft.kind.secret) {
                    SecureField(hasSecret ? "Saved. Type to change it" : draft.kind == .moonraker ? "If it asks for one" : "", text: $secret).textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 9).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.surface2)).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.line))
                        .accessibilityLabel(draft.kind.secret).onChange(of: secret) { test = .none }.onSubmit(save)
                }
                Text("\(draft.kind.hint) It stays in this Mac's Keychain.").font(.system(size: 11)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                switch test {
                case .none: EmptyView()
                case .running: Text("Testing…").font(.system(size: 12)).foregroundStyle(Color.muted)
                case .ok(let t): Text(t).font(.system(size: 12)).foregroundStyle(Color.good)
                case .failed(let t): Text(t).font(.system(size: 12)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        } footer: {
            if known { StrataButton("Remove", icon: .trash, kind: .ghost, height: 32) { model.removeServer(draft) } }
            StrataButton("Test", icon: .play, height: 32) { run() }.disabled(draft.base == nil || test == .running)
            Spacer()
            StrataButton("Cancel", height: 32) { model.closeDialog() }
            StrataButton("Save", kind: .primary, height: 32, action: save).disabled(draft.base == nil)
        }
        .onAppear { hasSecret = model.secret(of: draft) != nil }
    }
    private func field(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack { Text(title).font(.system(size: 12)).foregroundStyle(Color.muted).frame(width: 84, alignment: .leading); content() }
    }
    private func save() { if draft.base != nil { model.saveServer(draft, secret: secret.isEmpty ? nil : secret) } }
    private func run() {
        test = .running
        let tried = draft, sender = PrintSender(draft, secret: secret.isEmpty ? model.secret(of: draft) : secret)
        Task {
            let r: ConnectView.Test
            do { r = .ok(try await sender.test()) } catch { r = .failed(error.localizedDescription) }
            if draft == tried { test = r }
        }
    }
}
