import AppKit
import EngineKit
import QuartzCore
import Render
import StrataCore
import SwiftUI
import simd

struct SceneRepresentable: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> SceneView { SceneView(model) }
    func updateNSView(_ v: SceneView, context: Context) {}
}

/// The 3D view. Draws only when something changed, so an idle window costs nothing.
final class SceneView: NSView, CALayerDelegate {
    private let model: AppModel
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var needsFrame = true, idleFrames = 0
    private var flight: (from: Camera, to: Camera, start: CFTimeInterval)?
    /// For the speed check.
    private(set) var framesDrawn = 0

    private enum Drag {
        case none, orbit, pan
        /// Pressed on a model, not moved yet.
        case pressed(model: Int, hit: SIMD3<Double>, at: CGPoint)
        case body(hit: SIMD3<Double>, ids: [Int])
        case handle(HandleDrag, ids: [Int])
        /// Pressed on nothing: a click lets go of the selection, a drag turns the view.
        case empty(at: CGPoint)
        /// The brush, on this model.
        case paint(model: Int)
    }
    private var drag = Drag.none { didSet { showPointer() } }
    private var last = CGPoint.zero
    /// Space held down: a drag slides the view, and the pointer is a hand.
    private var spaceDown = false { didSet { if spaceDown != oldValue { showPointer() } } }
    private var panning: Bool { if case .pan = drag { true } else { false } }

    init(_ model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = model.renderer.device; metal.pixelFormat = Renderer.pixelFormat; metal.framebufferOnly = true
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.maximumDrawableCount = 3; metal.presentsWithTransaction = false
        layer = metal
        layerContentsRedrawPolicy = .never
        registerForDraggedTypes([.fileURL])
        setAccessibilityRole(.group); setAccessibilityLabel("3D view of the bed")
        model.fly = { [weak self] c in guard let self else { return }; self.flight = (self.model.camera, c, CACurrentMediaTime()); self.redraw() }
        watch()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// For the checks, which can't drag the window's edge.
    static var pretendLive = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !model.isCovered }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: drawing

    /// Anything the picture is made of asks for a new frame when it changes.
    private func watch() {
        withObservationTracking { _ = model.picture(); _ = model.camera } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watch(); self?.redraw() } }
        }
    }
    func redraw() { needsFrame = true; idleFrames = 0; link?.isPaused = false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
        #if CHECKS
        // macOS stops the display link while the screen is locked or off. The checks go on with a clock of their own.
        Task { [weak self, weak l] in
            while let l, let self, self.link === l {
                if window?.occlusionState.contains(.visible) == false, !l.isPaused { tick() }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        #endif
        resize()
        window?.makeFirstResponder(self)
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); resize() }
    private func resize() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let k = window?.backingScaleFactor ?? 2, first = model.viewSize != bounds.size && framesDrawn == 0
        let pixels = CGSize(width: bounds.width * k, height: bounds.height * k)
        // AppKit sets the frame twice in one layout pass while the window is resized: only a new size is drawn
        guard first || pixels != metal.drawableSize || k != metal.contentsScale else { return }
        metal.contentsScale = k
        metal.drawableSize = pixels
        if model.viewSize != bounds.size { model.viewSize = bounds.size }
        if first { model.show(.home); if let f = flight { model.camera = f.to; flight = nil } }
        redraw()
        if inLiveResize || Self.pretendLive { drawFrame(inStep: true) }          // keeps up with the window's edge
    }

    @objc private func tick() {
        if let f = flight {
            let t = min(1, (CACurrentMediaTime() - f.start) / 0.28), ease = 1 - pow(1 - t, 3)
            model.camera = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || t >= 1 ? f.to : f.from.blend(to: f.to, ease)
            if model.camera == f.to { flight = nil }
            needsFrame = true
        }
        if needsFrame { needsFrame = false; idleFrames = 0; drawFrame(); return }
        idleFrames += 1
        // macOS can hold a single new frame back until the next one comes, so the last one is shown again: right away, and once more for a heavy one that took longer.
        if idleFrames == 2 || idleFrames == 12 { drawFrame() }
        if idleFrames > 30 { link?.isPaused = true }
    }
    private func drawFrame(inStep: Bool = false) {
        metal.presentsWithTransaction = inStep
        guard let d = metal.nextDrawable() else { return }
        model.renderer.draw(model.picture(), model.camera, to: d.texture, scale: metal.contentsScale, present: d, inStep: inStep)
        framesDrawn += 1
    }

    // MARK: the mouse

    /// An open hand when a drag would slide the view, a closed one while it does.
    private(set) var pointer = NSCursor.arrow
    private func showPointer() {
        let new: NSCursor = panning ? .closedHand : spaceDown ? .openHand : .arrow
        guard new != pointer else { return }
        pointer = new
        window?.invalidateCursorRects(for: self)
        // at once, not at the next move, and not while it's over a panel or another window
        if panning || isUnderPointer { new.set() }
    }
    private var isUnderPointer: Bool {
        guard let w = window, let content = w.contentView, NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == w.windowNumber else { return false }
        return content.hitTest(content.superview?.convert(w.mouseLocationOutsideOfEventStream, from: nil) ?? .zero) === self
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: pointer) }
    override func cursorUpdate(with event: NSEvent) { pointer.set() }
    /// Nobody tells us when Space is let go in another app.
    func letGoOfKeys() { spaceDown = false }

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    private var size: CGSize { bounds.size }

    private func model(at p: CGPoint) -> (id: Int, point: SIMD3<Double>, triangle: Int)? {
        let ray = model.camera.ray(p, in: size)
        var best: (Int, Hit)?
        for m in model.workspace.scene.models { if let h = pick(m.mesh, m.placement, ray), h.distance < best?.1.distance ?? .infinity { best = (m.id, h) } }
        return best.map { ($0.0, ray.at($0.1.distance), $0.1.triangle) }
    }
    private var handles: Handles? { model.picture().handles }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)                     // a number that's being typed gets used
        let p = point(e)
        last = p
        flight = nil
        if spaceDown || e.modifierFlags.contains(.control) { drag = .pan; return }
        if model.mode == .preview { drag = e.modifierFlags.contains(.shift) ? .pan : .orbit; return }
        if let h = handles, let part = h.part(at: p, model.camera, in: size) {
            drag = .handle(HandleDrag(h, part, at: p, model.camera, in: size), ids: model.workspace.scene.selection.sorted())
            model.workspace.beginDrag(h.tool == .move ? "Move" : h.tool == .rotate ? "Rotate" : "Scale")
            model.hoverPart = part
            return
        }
        if model.tool == .block {
            // a click on a box takes it away, on a model puts one there
            let ray = model.camera.ray(p, in: size), hit = model(at: p)
            var box: (model: Int, index: Int, distance: Double)?
            for m in model.workspace.scene.models {
                for (i, b) in m.placed(model.boxKind).enumerated() { if let d = pickBox(b.placement, ray), d < box?.distance ?? .infinity { box = (m.id, i, d) } }
            }
            if let box, box.distance <= (hit.map { simd_distance($0.point, ray.origin) } ?? .infinity) + 0.01 {
                model.attempt { try model.workspace.removeBox(model.boxKind, box.index, on: box.model) }
                drag = .none
                return
            }
            if let hit {
                model.attempt { try model.workspace.addBox(model.boxKind, at: hit.point, size: model.blockerSize, on: hit.id) }
                drag = .none
                return
            }
            drag = e.modifierFlags.contains(.shift) ? .pan : .empty(at: p)
            return
        }
        guard let hit = model(at: p) else { drag = e.modifierFlags.contains(.shift) ? .pan : .empty(at: p); return }
        if model.tool == .paint {
            let brush = model.brush, radius = model.brushSize
            if model.attempt({ try model.workspace.beginStroke(on: hit.id, with: brush, radius: radius) }) {
                model.workspace.stroke(on: hit.id, at: hit.point, with: brush, radius: radius)
                drag = .paint(model: hit.id)
            } else { drag = .none }
            return
        }
        if model.tool == .layFlat {
            if let m = model.workspace.scene[hit.id] { model.perform(.layFlat(facing: m.normal(ofTriangle: hit.triangle)), on: [hit.id]); model.workspace.select([hit.id]); model.tool = nil }
            drag = .none
            return
        }
        let now = model.workspace.scene.selection
        if e.modifierFlags.contains(.shift) || e.modifierFlags.contains(.command) { model.workspace.select(now.symmetricDifference([hit.id])); drag = .none; return }
        if e.clickCount == 2 { model.fit([hit.id]); drag = .none; return }
        if !now.contains(hit.id) { model.workspace.select([hit.id]) }
        drag = .pressed(model: hit.id, hit: hit.point, at: p)
    }

    override func mouseDragged(with e: NSEvent) {
        let p = point(e), dx = p.x - last.x, dy = p.y - last.y, w = model.workspace, fine = e.modifierFlags.contains(.shift)
        last = p
        switch drag {
        case .none: break
        case .orbit: model.camera.orbit(dx: dx, dy: dy)
        case .pan: model.camera.pan(dx: dx, dy: dy, in: size)
        case .empty(let start): if hypot(p.x - start.x, p.y - start.y) > 3 { drag = .orbit; model.camera.orbit(dx: p.x - start.x, dy: p.y - start.y) }
        case .paint(let id):
            // only the model the stroke started on, and not through it
            if let hit = model(at: p), hit.id == id { w.stroke(on: id, at: hit.point, with: model.brush, radius: model.brushSize) }
        case .pressed(_, let hit, let start):
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { break }
            if e.modifierFlags.contains(.option) {
                drag = .body(hit: hit, ids: w.beginCopyDrag(w.scene.selection.sorted()))
            } else {
                drag = .body(hit: hit, ids: w.scene.selection.sorted())
                w.beginDrag("Move")
            }
            mouseDragged(with: e)
        case .body(let hit, let ids):
            // slides along the bed, at the height where it was grabbed
            guard let q = model.camera.ray(p, in: size).hit(plane: hit, normal: [0, 0, 1]) else { break }
            let d = simd_clamp(((q - hit) * 10).rounded(.toNearestOrAwayFromZero) / 10, SIMD3<Double>(repeating: -999), SIMD3<Double>(repeating: 999))
            w.drag(.moveBy(x: d.x, y: d.y, z: 0), on: ids)
            let at = w.scene.bounds(of: ids).center
            model.dragLabel = ("x \(short(at.x, digits: 1))  y \(short(at.y, digits: 1))", p)
        case .handle(let h, let ids):
            switch h.handles.tool {
            case .move:
                let step = fine ? 0.1 : 1, d = max(-999, min(999, (h.distance(to: p) / step).rounded() * step)), a = h.part.axis ?? 0
                w.drag(.moveBy(x: a == 0 ? d : 0, y: a == 1 ? d : 0, z: a == 2 ? d : 0), on: ids)
                model.dragLabel = ("\(d > 0 ? "+" : "")\(short(d, digits: 1)) mm", p)
            case .rotate:
                let step = fine ? 1.0 : 15, d = (h.angle(to: p) / step).rounded() * step
                w.drag(.turn(Axis(rawValue: h.part.axis ?? 2)!, degrees: d), on: ids)
                model.dragLabel = ("\(short(d, digits: 0))°", p)
            case .scale:
                let f = max(0.01, (h.factor(to: p) * 100).rounded() / 100)
                var each = SIMD3<Double>(repeating: f)
                if let a = h.part.axis, !model.keepProportions { each = .one; each[a] = f }
                w.dragScale(each, on: ids)
                model.dragLabel = ("\(short(f * 100, digits: 0)) %", p)
            case .layFlat, .block, .paint, .cut: break
            }
        }
    }

    override func mouseUp(with e: NSEvent) {
        switch drag {
        case .empty: if !e.modifierFlags.contains(.shift) { model.workspace.select([]) }
        case .paint: model.workspace.endDrag()
        case .body, .handle: model.workspace.endDrag(); model.dragLabel = nil; hover(point(e)); if case .body = drag { model.hint(.arrows) }
        case .pressed(let id, _, _): model.workspace.select([id]); model.hint(.arrows)
        case .orbit: model.hint(.camera)
        default: break
        }
        drag = .none
    }

    override func rightMouseDown(with e: NSEvent) { last = point(e); flight = nil; drag = .pan }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { drag = .none }
    override func otherMouseDown(with e: NSEvent) { last = point(e); flight = nil; drag = .pan }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }

    override func scrollWheel(with e: NSEvent) {
        flight = nil
        let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.006 : e.scrollingDeltaY * 0.08
        if d != 0 { model.camera.zoom(exp(max(-0.5, min(0.5, d))), at: point(e), in: size) }
    }
    override func magnify(with e: NSEvent) { flight = nil; model.camera.zoom(1 + e.magnification, at: point(e), in: size) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { if pointer != .arrow { pointer.set() }; hover(point(e)) }
    override func mouseExited(with e: NSEvent) { if model.hoverPart != nil { model.hoverPart = nil }; if model.hoverSide != nil { model.hoverSide = nil } }
    private func hover(_ p: CGPoint) {
        guard model.mode == .prepare else { return }
        let part = handles?.part(at: p, model.camera, in: size)
        if part != model.hoverPart { model.hoverPart = part }
        guard model.tool == .layFlat else { return }
        if let h = model(at: p), let m = model.workspace.scene[h.id] {
            let n = m.normal(ofTriangle: h.triangle)
            if model.hoverSide?.model != h.id || model.hoverSide?.normal != n { model.hoverSide = (h.id, n) }
        } else if model.hoverSide != nil { model.hoverSide = nil }
    }

    // MARK: the keyboard

    override func keyDown(with e: NSEvent) { if !handleKeyDown(e) { super.keyDown(with: e) } }
    override func keyUp(with e: NSEvent) { if !handleKeyUp(e) { super.keyUp(with: e) } }

    /// false when it means nothing here. Never passes the key on, because the window calls this too.
    func handleKeyDown(_ e: NSEvent) -> Bool {
        let step = e.modifierFlags.contains(.shift) ? 10.0 : 1
        if e.modifierFlags.contains(.command) { return false }
        // with Keyboard navigation on, Tab goes from button to button, as everywhere on the Mac
        if e.charactersIgnoringModifiers == "\t" || e.charactersIgnoringModifiers == "\u{19}", MainWindow.tabsThrough { return false }
        if let q = model.question {
            switch e.charactersIgnoringModifiers { case "\u{1B}": q.answer(false); case "\r", "\u{3}": if q.weight == .plain, !e.isARepeat { q.answer(true) }; default: break }
            return true
        }
        if model.onboarding != nil, model.dialog == nil, !model.showsConnect { model.onboardingKey(e); return true }     // nothing happens behind the welcome
        if model.showsConnect {                             // nothing happens behind the Connect screen
            if e.charactersIgnoringModifiers == "\u{1B}" { model.showsConnect = false }
            return true
        }
        if DropdownList.shared.items != nil { if e.charactersIgnoringModifiers == "\u{1B}" { DropdownList.shared.close() }; return true }
        if model.dialog == .learn {
            switch e.specialKey { case .leftArrow: model.learn.back(); return true; case .rightArrow: model.learn.next(); return true; case .upArrow: model.learn.go(model.learn.lesson - 1); return true; case .downArrow: model.learn.go(model.learn.lesson + 1); return true; default: break }
        }
        if model.dialog != nil {
            if e.charactersIgnoringModifiers == "\u{1B}" { model.closeDialog() } else if ["\r", "\u{3}"].contains(e.charactersIgnoringModifiers), !e.isARepeat { DialogKeys.shared.confirm?() }
            return true
        }
        if model.mode == .monitor {                         // the bed is out of sight, so no key may change it
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "\t", "\u{1B}": model.mode = .prepare
            case "?": model.dialog = .shortcuts
            case "h": model.dialog = .learn
            default: break
            }
            return true
        }
        if model.mode == .preview {
            let n = e.modifierFlags.contains(.shift) ? 10 : 1
            switch e.specialKey {
            case .upArrow: model.step(layers: n); return true
            case .downArrow: model.step(layers: -n); return true
            case .rightArrow: model.step(points: n); return true
            case .leftArrow: model.step(points: -n); return true
            default: break
            }
            if e.charactersIgnoringModifiers == "\u{1B}" { model.mode = .prepare; return true }
            if e.charactersIgnoringModifiers?.lowercased() == "p" { model.togglePlay(); return true }
        }
        switch e.specialKey {
        case .leftArrow: nudge(-step, 0); return true
        case .rightArrow: nudge(step, 0); return true
        case .upArrow: nudge(0, step); return true
        case .downArrow: nudge(0, -step); return true
        case .delete, .deleteForward, .backspace: model.performOnSelection(.remove); return true
        default: break
        }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "\t": if model.drawing != nil { model.mode = model.mode == .prepare ? .preview : .prepare }
        case "?": model.dialog = .shortcuts
        case "h": model.dialog = .learn
        case "/": model.preferences.showsSettings = true; model.preferences.expert = true; model.searches += 1
        case "\u{1B}":
            if model.workspace.isDragging { model.workspace.cancelDrag(); model.dragLabel = nil; drag = .none } else if model.tool != nil { model.tool = nil } else { model.workspace.select([]) }
        case " ": spaceDown = true
        case "t": model.toggle(.move)
        case "r": model.toggle(.rotate)
        case "s": model.toggle(.scale)
        case "f": model.toggle(.layFlat)
        case "b": model.toggle(.block)
        case "p": model.toggle(.paint)
        case "c": model.toggle(.cut)
        case "m": model.performOnSelection(.mirror(.x))
        case "a": model.performOnSelection(.arrange)
        // 1 to 9: print the picked models with that head
        case let k? where k.count == 1 && ("1"..."9").contains(k) && model.workspace.heads.count > 1:
            if Int(k)! <= model.workspace.heads.count, !model.workspace.scene.selection.isEmpty { model.attempt { try model.workspace.print(with: Int(k)! - 1) } }
        default: return false
        }
        return true
    }
    func handleKeyUp(_ e: NSEvent) -> Bool { if e.charactersIgnoringModifiers == " " { spaceDown = false; return true }; return false }
    override func resignFirstResponder() -> Bool { spaceDown = false; return super.resignFirstResponder() }
    private func nudge(_ dx: Double, _ dy: Double) { model.performOnSelection(.moveBy(x: dx, y: dy, z: 0)) }
    override func selectAll(_ sender: Any?) { if model.isCovered { return }; model.workspace.select(Set(model.workspace.scene.models.map(\.id))) }

    // MARK: files dropped on the window

    private func files(_ i: NSDraggingInfo) -> [URL] { (i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []) }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { let ok = files(i).contains(where: FileKinds.accepts); model.dropping = ok; return ok ? .copy : [] }
    override func draggingExited(_ i: NSDraggingInfo?) { model.dropping = false }
    override func draggingEnded(_ i: NSDraggingInfo) { model.dropping = false }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { model.dropping = false; model.open(files(i)); return true }
}
