import AppKit
import MetalKit
import ImageIO
import UniformTypeIdentifiers

// PreviewSpike <file.gcode> [--points 3000000] [--bench | --shot out.png]
let args = CommandLine.arguments
guard args.count > 1 else { print("usage: PreviewSpike file.gcode [--points N] [--bench] [--shot out.png]"); exit(2) }
func option(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let clock = ContinuousClock()
func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

let t0 = clock.now
var path = try loadGcode(URL(fileURLWithPath: args[1]))
let t1 = clock.now
if let n = option("--points").flatMap({ Int($0) }) { path = grow(path, to: n) }
let renderer = try Renderer(path: path)
if args.contains("--no-skin") { renderer.useSkin = false }
let drawn = path.points.reduce(0) { $0 + Int($1.flags & 1) }
print("points \(path.points.count), lines drawn \(drawn), layers \(path.layerStart.count), outside only \(renderer.skin.layerStart.last!), \(path.points.count * 24 / 1_000_000) MB; G-code read in \(Int(ms(t1 - t0))) ms")

func targets(_ w: Int, _ h: Int) -> (MTLRenderPassDescriptor, MTLTexture) {
    func tex(_ f: MTLPixelFormat, _ s: Int, _ mode: MTLStorageMode, _ u: MTLTextureUsage) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.sampleCount = s; d.textureType = s > 1 ? .type2DMultisample : .type2D; d.storageMode = mode; d.usage = u
        return renderer.device.makeTexture(descriptor: d)!
    }
    let out = tex(.bgra8Unorm_srgb, 1, .shared, [.renderTarget, .shaderRead]), p = MTLRenderPassDescriptor()
    p.colorAttachments[0].texture = tex(.bgra8Unorm_srgb, Renderer.samples, .memoryless, .renderTarget)
    p.colorAttachments[0].resolveTexture = out; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
    p.colorAttachments[0].clearColor = MTLClearColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1)
    p.depthAttachment.texture = tex(.depth32Float, Renderer.samples, .memoryless, .renderTarget)
    p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 0; p.depthAttachment.storeAction = .dontCare
    return (p, out)
}

if let file = option("--shot") {
    if let z = option("--zoom").flatMap({ Float($0) }) { renderer.zoom = z }
    if let l = option("--layers").flatMap({ Int($0) }) { renderer.layers = 0..<min(l, path.layerStart.count) }
    let (p, out) = targets(1512, 982), cb = renderer.queue.makeCommandBuffer()!
    renderer.encode(cb, p, aspect: 1512 / 982); cb.commit(); cb.waitUntilCompleted()
    var px = [UInt8](repeating: 0, count: 1512 * 982 * 4)
    out.getBytes(&px, bytesPerRow: 1512 * 4, from: MTLRegionMake2D(0, 0, 1512, 982), mipmapLevel: 0)
    let ctx = CGContext(data: &px, width: 1512, height: 982, bitsPerComponent: 8, bytesPerRow: 1512 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: file) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, nil); CGImageDestinationFinalize(dst); exit(0)
}

if args.contains("--bench") {
    let (w, h) = (3024, 1964), (p, _) = targets(w, h), n = path.layerStart.count
    /// 3 frames in flight, like on screen. Frame time is what reaches the display, GPU time is the work per frame.
    func run(_ name: String, _ setup: (Int) -> Void) {
        let frames = 120, gate = DispatchSemaphore(value: 3), lock = NSLock()
        var gpu: [Double] = [], cpu: [Double] = [], done: [Double] = []
        for i in 0..<frames {
            gate.wait(); setup(i)
            let c0 = clock.now, cb = renderer.queue.makeCommandBuffer()!
            renderer.encode(cb, p, aspect: Float(w) / Float(h))
            cb.addCompletedHandler { b in lock.lock(); gpu.append((b.gpuEndTime - b.gpuStartTime) * 1000); done.append(b.gpuEndTime * 1000); lock.unlock(); gate.signal() }
            cb.commit(); cpu.append(ms(clock.now - c0))
        }
        for _ in 0..<3 { gate.wait() }; for _ in 0..<3 { gate.signal() }
        let gaps = zip(done.dropFirst(31), done.dropFirst(30)).map { $0 - $1 }.sorted(), g = gpu.dropFirst(30).sorted(), c = cpu.sorted()
        func q(_ a: [Double], _ f: Double) -> String { String(format: "%6.2f", a[Int(Double(a.count - 1) * f)]) }
        print("\(name.padding(toLength: 26, withPad: " ", startingAt: 0)) frame \(q(gaps, 0.5)) ms (p95 \(q(gaps, 0.95)))  gpu \(q(Array(g), 0.5)) ms  cpu \(q(c, 0.5)) ms  = \(Int(1000 / gaps[gaps.count / 2])) fps")
    }
    let full = 0..<n
    run("rotate, whole print") { i in renderer.layers = full; renderer.zoom = 1; renderer.yaw = Float(i) * 0.02 }
    run("rotate, half the layers") { i in renderer.layers = 0..<(n / 2); renderer.yaw = Float(i) * 0.02 }
    run("scrub layers") { i in renderer.layers = 0..<(1 + (i * 7) % n) }
    run("zoomed in 6x, rotate") { i in renderer.layers = full; renderer.zoom = 6; renderer.yaw = Float(i) * 0.02 }
    run("from above, whole print") { i in renderer.zoom = 1; renderer.pitch = 1.45; renderer.yaw = Float(i) * 0.02 }
    run("one layer") { i in renderer.layers = (i % n)..<(i % n + 1) }
    exit(0)
}

// ── window: drag to rotate, ⇧drag to pan, scroll or pinch to zoom, ⌥scroll to scrub layers, C for colors ──
final class View: MTKView {
    override var acceptsFirstResponder: Bool { true }
    override func mouseDragged(with e: NSEvent) {
        if e.modifierFlags.contains(.shift) {
            let k = Float(0.25) / renderer.zoom, dx = Float(e.deltaX) * k, dy = Float(e.deltaY) * k
            renderer.pan += SIMD2(-dx * cos(renderer.yaw) - dy * sin(renderer.yaw), -dx * sin(renderer.yaw) + dy * cos(renderer.yaw))
        } else {
            renderer.yaw -= Float(e.deltaX) * 0.008; renderer.pitch = min(1.55, max(-1.5, renderer.pitch + Float(e.deltaY) * 0.008))
        }
        needsDisplay = true
    }
    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.option) {
            let n = path.layerStart.count; renderer.layers = 0..<min(n, max(1, renderer.layers.upperBound + Int(e.scrollingDeltaY.rounded())))
        } else { renderer.zoom = min(60, max(0.3, renderer.zoom * exp(Float(e.scrollingDeltaY) * 0.01))) }
        needsDisplay = true
    }
    override func magnify(with e: NSEvent) { renderer.zoom = min(60, max(0.3, renderer.zoom * Float(1 + e.magnification))); needsDisplay = true }
    override func keyDown(with e: NSEvent) { if e.charactersIgnoringModifiers == "c" { renderer.mode ^= 1; needsDisplay = true } else { super.keyDown(with: e) } }
}
final class Delegate: NSObject, MTKViewDelegate, NSApplicationDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard let p = view.currentRenderPassDescriptor, let d = view.currentDrawable, let cb = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(cb, p, aspect: Float(view.drawableSize.width / view.drawableSize.height)); cb.present(d); cb.commit()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}
let app = NSApplication.shared, delegate = Delegate()
app.setActivationPolicy(.regular); app.delegate = delegate
let view = View(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), device: renderer.device)
view.colorPixelFormat = .bgra8Unorm_srgb; view.depthStencilPixelFormat = .depth32Float; view.sampleCount = Renderer.samples
view.clearDepth = 0; view.clearColor = MTLClearColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1)
view.enableSetNeedsDisplay = true; view.isPaused = true; view.delegate = delegate
let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
window.title = "Strata preview prototype"; window.contentView = view; window.center(); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(view)
app.activate(); app.run()
