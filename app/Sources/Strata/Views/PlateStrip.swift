import EngineKit
import Render
import StrataCore
import SwiftUI

/// What a plate's picture was made from, to know when it needs a new one.
struct PlateImage: Equatable {
    struct Item: Equatable { var mesh: UUID, placement: Placement, head: Int, paint: [UInt8]? }
    var items: [Item], colors: [String], bed: SIMD3<Double>, dark: Bool
}

extension AppModel {
    func addPlate() { if attempt({ try workspace.addPlate() }) { showBed() } }
    func openPlate(by n: Int) {
        let all = workspace.plates, i = workspace.number(of: workspace.plate.id) - 1 + n
        if all.indices.contains(i) { workspace.open(plate: all[i].id) }
    }
    func movePlate(by n: Int) { let id = workspace.plate.id; attempt { try workspace.movePlate(id, to: workspace.number(of: id) + n) } }
    /// nil: to a new one. This plate stays open, so the next ones can be picked right away.
    func moveSelection(to plate: Int?) {
        let ids = workspace.scene.selection.sorted()
        var there: Int?
        if attempt({ there = try workspace.moveModels(ids, to: plate) }), let there { tell("Moved to \(workspace.title(of: there)). ⌘Z takes it back.") }
    }
    func spread() {
        var new: [Int] = []
        guard attempt({ new = try workspace.spread() }) else { return }
        tell(new.isEmpty ? "Everything fits on this plate." : "Moved to \(new.count == 1 ? "a new plate" : "\(new.count) new plates"). ⌘Z takes it back.")
    }
    private func showBed() { if mode == .preview { mode = .prepare } }

    /// Slices of deleted plates are freed, and the pictures follow a moment after a change.
    func watchPlates() {
        withObservationTracking { _ = workspace.plates; _ = workspace.isDragging; _ = workspace.library; _ = preferences.theme } onChange: { [weak self] in Task { @MainActor in self?.watchPlates() } }
        guard !workspace.isDragging else { return }
        slicing.followPlates()
        drawPlates()
    }
    func drawPlates() {
        plateDrawing?.cancel()
        guard workspace.plates.count > 1 else { if !plateImages.isEmpty { plateImages = [:]; plateImagesFor = [:] }; plateRenderer = nil; return }
        plateDrawing = Task {
            try? await Task.sleep(for: .milliseconds(200))
            for p in workspace.plates {
                if Task.isCancelled { return }
                draw(p)
                await Task.yield()
            }
            let there = Set(workspace.plates.map(\.id))
            plateImages = plateImages.filter { there.contains($0.key) }; plateImagesFor = plateImagesFor.filter { there.contains($0.key) }
            plateRenderer = nil                               // it holds a copy of the last plate's models
        }
    }
    private func draw(_ p: Plate) {
        let printer = workspace.printer, heads = Workspace.heads(p.scene, printer), bed = SIMD3(printer.width, printer.depth, printer.height), several = heads.count > 1
        let now = PlateImage(items: p.scene.models.map { .init(mesh: $0.mesh.id, placement: $0.placement, head: $0.head, paint: $0.paint) }, colors: heads.map { $0.color ?? "" }, bed: bed, dark: isDark)
        guard plateImagesFor[p.id] != now else { return }
        // its own renderer, so the window's keeps the open plate's models ready
        if plateRenderer == nil { plateRenderer = try? Renderer() }
        guard let r = plateRenderer else { return }
        let colors = heads.enumerated().map { i, h in RGBA(hex: h.color) ?? RGBA(hex: Head.standard(i).color)! }
        var picture = Render.Picture(bed: bed, items: p.scene.models.map { m in
            Render.Picture.Item(id: m.id, mesh: m.mesh, placement: m.placement, selected: !several, color: several ? colors[min(m.head, colors.count - 1)] : nil, paint: several ? m.paint : nil)
        }, look: isDark ? .dark : .light)
        picture.palette = colors
        var c = Camera()
        (c.turn, c.tilt) = Camera.Preset.top.angles
        c.fit(Box(min: .zero, max: SIMD3(bed.x, bed.y, 1)), aspect: PlateStrip.picture.width / PlateStrip.picture.height, margin: 1.02)
        let w = Int(PlateStrip.picture.width * 2), h = Int(PlateStrip.picture.height * 2)
        guard let image = r.image(picture, c, width: w, height: h, scale: 2).flatMap({ PNG.image($0, w, h) }) else { return }
        plateImages[p.id] = image; plateImagesFor[p.id] = now
    }
}

/// The plates, side by side at the top. With one plate it's just a +.
struct PlateStrip: View {
    static let picture = CGSize(width: 64, height: 44), chip: CGFloat = 76
    let model: AppModel
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let w = model.workspace, plates = w.plates
        Card(radius: plates.count > 1 ? 16 : 13) {
            HStack(spacing: 2) {
                if plates.count > 1 {
                    ScrollViewReader { r in
                        ScrollView(.horizontal) { HStack(spacing: 2) { ForEach(plates) { p in Chip(model: model, plate: p).id(p.id) } } }
                            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                            .frame(maxWidth: CGFloat(plates.count) * (Self.chip + 2) - 2).frame(height: 70)
                            .onChange(of: w.plate.id) { _, id in withAnimation(.snappy) { r.scrollTo(id) } }
                            .onAppear { r.scrollTo(w.plate.id) }
                    }
                }
                StrataButton(icon: .add, kind: .ghost, height: 28, help: "Add a plate  ⇧⌘N") { model.addPlate() }.disabled(plates.count >= Workspace.mostPlates)
            }
            .padding(plates.count > 1 ? 4 : 3)
        }
        .onChange(of: scheme) { model.drawPlates() }
    }

    private struct Chip: View {
        let model: AppModel, plate: Plate
        @State private var over = false
        @State private var editing = false
        @State private var frame = CGRect.zero
        var body: some View {
            let w = model.workspace, open = w.plate.id == plate.id, title = w.title(of: plate.id), n = plate.scene.models.count
            VStack(spacing: 3) {
                Button { w.open(plate: plate.id) } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.surface2)
                        if let i = model.plateImages[plate.id] { Image(decorative: i, scale: 2).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)) }
                    }
                    .frame(width: PlateStrip.picture.width, height: PlateStrip.picture.height)
                    .overlay(alignment: .topTrailing) { state.padding(3) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(Reach()).buttonStyle(.plain).help("\(title): \(n == 0 ? "empty" : n == 1 ? "1 model" : "\(n) models")\(words)")
                .accessibilityLabel("\(title), \(n == 1 ? "1 model" : "\(n) models")\(words)").accessibilityAddTraits(open ? .isSelected : [])
                if model.renamingPlate == plate.id {
                    LineInput(label: "Plate name", text: title, alignment: .center,
                              editing: Binding { editing } set: { editing = $0; if !$0, model.renamingPlate == plate.id { model.renamingPlate = nil } },
                              // left as "Plate 2", it still follows its number
                              commit: { name in if name != title { model.attempt { try w.renamePlate(plate.id, to: name) } } }, takesFocus: true)
                        .font(.system(size: 11)).padding(.horizontal, 3).frame(height: 17)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.surface)).overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.accent))
                } else if open {
                    Button { DropdownList.shared.show(items, under: frame) } label: {
                        HStack(spacing: 2) { Text(title).lineLimit(1).truncationMode(.middle); IconView(.down, size: 10) }.font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentText).frame(maxWidth: .infinity).frame(height: 15).contentShape(Rectangle())
                    }
                    .buttonStyle(Reach()).buttonStyle(.plain).help("Rename, duplicate, move or delete").accessibilityLabel("\(title), actions")
                } else {
                    Text(title).font(.system(size: 11)).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle).frame(height: 15).accessibilityHidden(true)
                }
            }
            .padding(.top, 4).padding(.horizontal, 4).frame(width: PlateStrip.chip, height: 70, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(open ? Color.accent.opacity(0.14) : over ? .surface2 : .clear))
            .onHover { over = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        }

        private var bad: Bool { !Workspace.problems(plate.scene, model.workspace.printer).isEmpty }
        private var words: String {
            let s = model.slicing
            return (bad ? ", something needs attention" : "") + (s.isRunning(on: plate.id) ? ", slicing" : s.failure(on: plate.id) != nil ? ", couldn't be sliced" : s.isCurrent(on: plate.id) ? ", sliced" : "")
        }
        /// How far it is, in the picture's corner.
        @ViewBuilder private var state: some View {
            if let p = model.slicing.progress(on: plate.id) {
                Circle().stroke(Color.surface3, lineWidth: 2.5).overlay { Circle().trim(from: 0, to: max(0.04, p.fraction)).stroke(Color.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }.frame(width: 11, height: 11).padding(2).background(Circle().fill(Color.surface))
            } else if bad || model.slicing.failure(on: plate.id) != nil {
                IconView(.warning, size: 11).foregroundStyle(Color.danger).padding(2).background(Circle().fill(Color.surface))
            } else if model.slicing.isCurrent(on: plate.id) {
                IconView(.check, size: 11).foregroundStyle(Color.good).padding(2).background(Circle().fill(Color.surface))
            }
        }
        private var items: [DropdownList.Item] {
            let w = model.workspace, id = plate.id, n = w.number(of: id)
            var i: [DropdownList.Item] = [.init(id: 0, title: "Rename", icon: .edit) { model.renamingPlate = id },
                                          .init(id: 1, title: "Duplicate", icon: .copy) { model.attempt { try w.duplicatePlate(id) } }]
            if n > 1 { i.append(.init(id: 2, title: "Move left", icon: .left) { model.movePlate(by: -1) }) }
            if n < w.plates.count { i.append(.init(id: 3, title: "Move right", icon: .right) { model.movePlate(by: 1) }) }
            i.append(.init(id: 4, title: "Delete", icon: .trash, danger: true, line: true) { model.attempt { try w.removePlate(id) } })
            return i
        }
    }
}

/// Where the picked models could go.
struct MoveToPlate: View {
    let model: AppModel
    @State private var frame = CGRect.zero
    var body: some View {
        StrataButton(icon: .external, kind: .ghost, help: "Move to another plate") {
            let w = model.workspace
            DropdownList.shared.show(w.plates.filter { $0.id != w.plate.id }.map { p in .init(id: p.id, title: w.title(of: p.id), icon: .layers) { model.moveSelection(to: p.id) } }
                + [.init(id: 0, title: "New plate", icon: .add, line: true) { model.moveSelection(to: nil) }], under: frame)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}
