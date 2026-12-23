import AppKit
import StrataCore
import SwiftUI

/// Asks a connected printer what it's doing, for as long as the Monitor is open.
@Observable @MainActor final class Monitor {
    /// The printer that's shown. nil: the first one.
    var picked: UUID?
    private(set) var status: PrintStatus?
    private(set) var trouble: String?
    private(set) var camera: NSImage?
    var controlling = false

    func watch(_ sender: PrintSender) async {
        status = nil; trouble = nil; camera = nil; controlling = false
        async let pictures: Void = film(sender)
        while !Task.isCancelled { await ask(sender); try? await Task.sleep(for: .seconds(trouble == nil ? 2 : 5)) }
        await pictures
    }
    func ask(_ sender: PrintSender) async {
        do { let s = try await sender.status(); if !Task.isCancelled { status = s; trouble = nil } }
        catch { if !Task.isCancelled { status = nil; trouble = error.localizedDescription } }
    }
    private func film(_ sender: PrintSender) async {
        while !Task.isCancelled {
            var missed = 0
            if let u = await sender.camera() {
                while !Task.isCancelled, missed < 3 {
                    if let d = try? await sender.picture(from: u), let i = NSImage(data: d) { if !Task.isCancelled { camera = i }; missed = 0 } else { missed += 1 }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            if Task.isCancelled { return }
            camera = nil
            try? await Task.sleep(for: .seconds(30))           // it may be plugged in later
        }
    }
}

extension AppModel {
    var watched: PrintServer? { preferences.servers.first { $0.id == monitor.picked } ?? preferences.servers.first }
    /// Only from the window: AIs have no tool for it.
    func control(_ c: PrintSender.Control) {
        guard let server = watched, !monitor.controlling else { return }
        let sender = PrintSender(server, secret: secret(of: server))
        monitor.controlling = true
        Task {
            defer { monitor.controlling = false }
            if c == .stop { guard await ask("Stop the print on \(server.title)? It can't go on afterwards.", yes: "Stop the print", who: "Strata", .destructive) else { return } }
            do { try await sender.control(c); if watched?.id == server.id { await monitor.ask(sender) } } catch { fail(error.localizedDescription) }
        }
    }
}

struct MonitorView: View {
    let model: AppModel
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.surface2.contentShape(Rectangle()).onTapGesture { NSApp.mainWindow?.makeFirstResponder(nil) }
            if let s = model.watched { Watching(model: model, server: s).task(id: s) { await model.monitor.watch(PrintSender(s, secret: model.secret(of: s))) } } else { empty }
            Toast(model: model).padding(.bottom, Floating.gap)
        }
    }
    private var empty: some View {
        VStack(spacing: 14) {
            PrintingPicture(progress: 0.55, moving: true).frame(width: 340, height: 240)
            Text("Watch your printer from here").font(.system(size: 17, weight: .semibold))
            Text("Works with OctoPrint, Klipper and PrusaLink, on your network.").font(.system(size: 12.5)).foregroundStyle(Color.muted)
            StrataButton("Connect a printer", icon: .printer, kind: .primary, height: 34) { model.editServer(nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Watching: View {
    let model: AppModel, server: PrintServer
    var body: some View {
        let m = model.monitor, s = m.status
        HStack(alignment: .top, spacing: Floating.gap) {
            Card(radius: 14) {
                ZStack {
                    if let i = m.camera { Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).accessibilityLabel("The printer's camera") }
                    else { PrintingPicture(progress: s?.progress ?? 0, moving: s?.state == .printing).padding(20) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topLeading) { if m.camera != nil, s != nil { Badge(text: "Live", color: .danger).padding(12) } }
            }
            VStack(spacing: Floating.gap) {
                Card(radius: 12) { VStack(alignment: .leading, spacing: 12) { head; job(s, m.trouble) }.padding(14) }
                if let s, !s.nozzles.isEmpty || s.bed != nil { Card(radius: 12) { heat(s).padding(14) } }
                Spacer(minLength: 0)
            }
            .frame(width: 290)
        }
        .padding(Floating.gap)
    }
    private var head: some View {
        HStack(spacing: 6) {
            Dropdown(label: "Printer to watch", items: printers) { IconView(.printer, size: 13).foregroundStyle(Color.muted); Text(server.title).lineLimit(1) }
            StrataButton(icon: .edit, kind: .ghost, help: "Change this connection") { model.editServer(server) }
        }
    }
    private func printers() -> [DropdownList.Item] {
        model.preferences.servers.enumerated().map { i, s in .init(id: i, title: s.title, detail: s.kind.title, picked: s.id == server.id) { model.monitor.picked = s.id } }
            + [.init(id: 1000, title: "Connect a printer…", icon: .add, line: true) { model.editServer(nil) }]
    }
    @ViewBuilder private func job(_ s: PrintStatus?, _ trouble: String?) -> some View {
        if let trouble {
            HStack(alignment: .top, spacing: 8) { IconView(.warning, size: 15).foregroundStyle(Color.danger); Text(trouble).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
        } else if let s {
            let (name, color) = words(s.state)
            HStack { Badge(text: name, color: color); Spacer(); if s.isActive, let p = s.progress { Text("\(Int(p * 100)) %").font(.system(size: 20, weight: .semibold)).monospacedDigit() } }
            if let n = s.note { Text(n).font(.system(size: 12)).foregroundStyle(s.state == .failed ? Color.danger : .muted).fixedSize(horizontal: false, vertical: true) }
            if let f = s.file, s.state != .idle { Text(f).font(.system(size: 12, weight: .medium)).lineLimit(2).truncationMode(.middle).textSelection(.enabled) }
            if s.isActive {
                Capsule().fill(Color.surface3).frame(height: 6).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color.accent).frame(width: g.size.width * (s.progress ?? 0)) } }.animation(.easeOut, value: s.progress)
                VStack(spacing: 7) {
                    if let l = s.left { row("Time left", duration(l)); row("Done at", s.state == .printing ? Date(timeIntervalSinceNow: l).formatted(date: l > 72_000 ? .abbreviated : .omitted, time: .shortened) : "–") }
                    if let e = s.elapsed { row("Printing for", duration(e)) }
                    if let l = s.layer { row("Layer", s.layers.map { "\(l) of \($0)" } ?? "\(l)") }
                }
                HStack(spacing: 8) {
                    if s.state == .printing { StrataButton("Pause", icon: .pause, height: 32) { model.control(.pause) } } else { StrataButton("Resume", icon: .play, kind: .primary, height: 32) { model.control(.resume) } }
                    StrataButton("Stop", icon: .stop, kind: .danger, height: 32) { model.control(.stop) }
                    Spacer()
                }
                .disabled(model.monitor.controlling)
            }
        } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Connecting…").font(.system(size: 12)).foregroundStyle(Color.muted) } }
    }
    private func heat(_ s: PrintStatus) -> some View {
        VStack(spacing: 10) {
            ForEach(s.nozzles.indices, id: \.self) { i in bar(s.nozzles.count > 1 ? "Nozzle \(i + 1)" : "Nozzle", s.nozzles[i], most: 300) }
            if let b = s.bed { bar("Bed", b, most: 120) }
            if let c = s.chamber { bar("Chamber", c, most: 80) }
        }
    }
    private func bar(_ name: String, _ h: PrintStatus.Heat, most: Double) -> some View {
        VStack(spacing: 5) {
            HStack { Text(name).foregroundStyle(Color.muted); Spacer(); Text("\(Int(h.now.rounded()))\(h.target > 0 ? " / \(Int(h.target.rounded()))" : "") °C").monospacedDigit() }.font(.system(size: 12))
            Capsule().fill(Color.surface3).frame(height: 4).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(h.target > 0 ? Color.accent : .muted).frame(width: g.size.width * min(1, max(0, h.now / most))) } }
        }
        .accessibilityElement(children: .combine)
    }
    private func row(_ a: String, _ b: String) -> some View { HStack { Text(a).foregroundStyle(Color.muted); Spacer(); Text(b).monospacedDigit() }.font(.system(size: 12)) }
    private func words(_ s: PrintStatus.State) -> (String, Color) {
        switch s { case .offline: ("Offline", .muted); case .idle: ("Ready", .good); case .busy: ("Busy", .accent); case .printing: ("Printing", .accent); case .paused: ("Paused", .muted); case .finished: ("Finished", .good); case .failed: ("Error", .danger) }
    }
}

private struct Badge: View {
    let text: String, color: Color
    var body: some View { HStack(spacing: 6) { Circle().fill(color).frame(width: 7, height: 7); Text(text).font(.system(size: 12, weight: .semibold)) }.padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(Color.surface2)) }
}
