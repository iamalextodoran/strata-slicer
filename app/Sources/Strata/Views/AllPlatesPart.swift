import AppKit
import StrataCore
import SwiftUI

extension AppModel {
    var canSliceAll: Bool { mode != .monitor && workspace.plates.count > 1 && (!slicing.all.missing.isEmpty || !slicing.all.failed.isEmpty) }
    func sliceAll() {
        guard canSliceAll else { return }
        let started = slicing.startAll()
        Task {
            for p in started { while slicing.isRunning(on: p) { try? await Task.sleep(for: .milliseconds(50)) } }
            let a = slicing.all, failed = a.failed.filter { started.contains($0.plate) }
            // stopped, or changed meanwhile: whoever did that knows
            if !failed.isEmpty { fail("\(a.ready.count) of \(a.count) plates are sliced.\n" + failed.map { "\(workspace.title(of: $0.plate)): \($0.why)" }.joined(separator: "\n")) }
            else if a.isDone { tell("All \(a.count) plates are sliced.") }
        }
    }

    func chooseExportAll() {
        guard !slicing.all.ready.isEmpty, !slicing.isBusy else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Save Here"
        p.message = "Pick a folder. Each plate gets a file, with its number in the name."
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.saveAll(to: u) } }
    }
    /// Only the slices that still fit. Says which plates are left out.
    func saveAll(to folder: URL, card: MemoryCard? = nil) {
        let all = slicing.all, slices = all.ready.map(\.slice), place = card?.name ?? folder.lastPathComponent
        guard !slices.isEmpty, !slicing.isBusy, !savingToCard else { return }
        var left = all.failed.map(\.plate) + all.missing
        left.sort { workspace.number(of: $0) < workspace.number(of: $1) }
        let without = left.map(workspace.title(of:))
        savingToCard = true
        Task {
            defer { savingToCard = false }
            let taken = Export.taken(slices, in: folder)
            if !taken.isEmpty {
                guard await ask("\(taken.count == 1 ? "“\(taken[0])” is" : "\(taken.count) of these files are") in \(place) already. Replace \(taken.count == 1 ? "it" : "them")?", yes: "Replace", who: "Strata", .destructive) else { return }
            }
            let done = await Export.save(slices, pictures: slices.map { screenPicture($0) }, in: folder, replace: !taken.isEmpty)
            let saved = "Saved \(done.saved.count == 1 ? "1 file" : "\(done.saved.count) files") to \(place)"
            if !done.failed.isEmpty { return fail(((done.saved.isEmpty ? [] : [saved + "."]) + done.failed).joined(separator: "\n")) }
            tell(saved + (without.isEmpty ? "" : ", without \(without.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))"), show: done.saved.first, card: card)
        }
    }
}

/// Under the slice of the open plate: how far all of them are, and what they add up to.
struct AllPlatesPart: View {
    let model: AppModel
    var body: some View {
        let a = model.slicing.all, busy = !a.running.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            Color.line.frame(height: 1)
            HStack(spacing: 8) {
                IconView(.layers, size: 14).foregroundStyle(Color.muted)
                Text("All plates").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(a.ready.count) of \(a.count) sliced").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.muted)
            }
            if a.ready.count > 1 {
                HStack(spacing: 0) {
                    Text(duration(a.printTime)); Spacer(minLength: 4); Text("\(short(a.grams, digits: 1)) g"); Spacer(minLength: 4); Text(model.prices.text(a.cost(model.prices)))
                }
                .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .accessibilityElement(children: .combine).help("Time, filament and cost of the sliced plates together")
            }
            ForEach(a.failed.prefix(3), id: \.plate) { f in
                Button { model.workspace.open(plate: f.plate) } label: {
                    HStack(spacing: 6) { IconView(.warning, size: 12).foregroundStyle(Color.danger); Text("\(model.workspace.title(of: f.plate)) couldn't be sliced").font(.system(size: 11)).lineLimit(1).truncationMode(.middle); Spacer(minLength: 0) }.frame(height: 18).contentShape(Rectangle())
                }
                .buttonStyle(Reach()).buttonStyle(.plain).help(f.why)
            }
            HStack(spacing: 6) {
                if busy { StrataButton("Stop all", icon: .stop, height: 30) { model.slicing.cancelAll() }.wide() }
                else {
                    if !a.isDone { StrataButton("Slice all", icon: .slice, height: 30, help: "Slice every plate that needs it  ⇧⌘R") { model.sliceAll() }.wide() }
                    if a.ready.count > 1 { StrataButton("Save all", icon: .save, height: 30, help: "A G-code file for each sliced plate") { model.chooseExportAll() }.wide().disabled(model.savingToCard) }
                }
            }
        }
    }
}
