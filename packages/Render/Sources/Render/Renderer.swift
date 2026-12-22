import CoreText
import EngineKit
import Foundation
import Metal
import simd

/// Draws a `Picture`. Only used from the main thread.
@MainActor
public final class Renderer {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let back, mesh, bed, label, solid, line, shadow, path: MTLRenderPipelineState
    private let depthOn, depthTest, depthOff: MTLDepthStencilState
    private let labels: [(texture: MTLTexture, aspect: Double)]
    private let blur: MTLComputePipelineState
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb
    private static let samples = 4, shadowSize = 512

    private struct Frame {
        var viewProj = matrix_identity_float4x4
        var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), bed = SIMD4<Float>(), top = SIMD4<Float>(), bottom = SIMD4<Float>()
        var plate = SIMD4<Float>(), line = SIMD4<Float>(), lineStrong = SIMD4<Float>(), edge = SIMD4<Float>(), bad = SIMD4<Float>(), shadow = SIMD4<Float>(), look = SIMD4<Float>()
    }
    private struct Item { var model: simd_float4x4, color: SIMD4<Float>, flags: SIMD4<Float> = .zero }
    private struct Label { var rect: SIMD4<Float>, color: SIMD4<Float> }

    private struct Loaded { var vertices: MTLBuffer, indices: MTLBuffer, count: Int }
    private var loaded: [UUID: Loaded] = [:]
    /// Painting, by model: kept while it stays the same.
    private var painted: [Int: (paint: [UInt8], buffer: MTLBuffer)] = [:]
    private func paintBuffer(_ item: Picture.Item) -> MTLBuffer? {
        guard let p = item.paint, !p.isEmpty else { return nil }
        if let had = painted[item.id], had.paint == p { return had.buffer }
        guard let b = p.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return nil }
        painted[item.id] = (p, b)
        return b
    }
    private struct Shape { var vertices: MTLBuffer, normals: MTLBuffer, count: Int }
    private let arrow, cube, ring: Shape

    private var shade: MTLTexture?, shadeFor: [ShadeKey] = []
    private struct ShadeKey: Equatable { var mesh: UUID, placement: Placement }
    private var depthTexture: MTLTexture?, colorTexture: MTLTexture?

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw EngineError.failed("This Mac has no Metal graphics.") }
        self.device = device; self.queue = queue
        let library = try device.makeLibrary(source: shaderSource + pathSource + blurSource, options: nil)
        func pipeline(_ vertex: String, _ fragment: String, blend: Bool = false, depth: Bool = true, format: MTLPixelFormat = Renderer.pixelFormat, max: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex); d.fragmentFunction = library.makeFunction(name: fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = format
            if blend {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            if max { c.isBlendingEnabled = true; c.rgbBlendOperation = .max; c.alphaBlendOperation = .max }
            if depth { d.depthAttachmentPixelFormat = .depth32Float; d.rasterSampleCount = Self.samples }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        back = try pipeline("back_vertex", "back_fragment")
        mesh = try pipeline("mesh_vertex", "mesh_fragment")
        bed = try pipeline("bed_vertex", "bed_fragment", blend: true)
        label = try pipeline("label_vertex", "label_fragment", blend: true)
        solid = try pipeline("solid_vertex", "solid_fragment", blend: true)
        line = try pipeline("line_vertex", "line_fragment", blend: true)
        path = try pipeline("path_vertex", "path_fragment")
        shadow = try pipeline("shadow_vertex", "shadow_fragment", depth: false, format: .r8Unorm, max: true)
        blur = try device.makeComputePipelineState(function: library.makeFunction(name: "blur")!)
        func depth(_ compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = compare; d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthOn = depth(.greater, write: true); depthTest = depth(.greater, write: false); depthOff = depth(.always, write: false)
        labels = ["FRONT"].map { Self.text($0, device, queue) }
        func shape(_ t: (positions: [SIMD3<Float>], normals: [SIMD3<Float>])) -> Shape {
            func buffer(_ v: [SIMD3<Float>]) -> MTLBuffer { let f = v.flatMap { [$0.x, $0.y, $0.z] }; return device.makeBuffer(bytes: f, length: f.count * 4)! }
            return Shape(vertices: buffer(t.positions), normals: buffer(t.normals), count: t.positions.count)
        }
        arrow = shape(Shapes.arrow()); cube = shape(Shapes.handleCube()); ring = shape(Shapes.ring())
    }

    // MARK: drawing

    /// Draws into a window's texture and shows it.
    /// `inStep`: the drawable's layer presents with Core Animation's transaction (while a window is resized), so the frame
    /// is shown by the drawable itself once the GPU has it, in the same step as the window's new size.
    public func draw(_ picture: Picture, _ camera: Camera, to texture: MTLTexture, scale: Double, present: MTLDrawable? = nil, inStep: Bool = false) {
        guard let commands = queue.makeCommandBuffer() else { return }
        encode(picture, camera, commands, texture, scale: scale)
        if let present, inStep {
            commands.commit(); commands.waitUntilScheduled(); present.present()
            return
        }
        if let present { commands.present(present) }
        commands.commit()
    }

    /// A picture without a window. Rows from the top, 4 bytes per pixel: blue, green, red, alpha.
    public func image(_ picture: Picture, _ camera: Camera, width: Int, height: Int, scale: Double = 1) -> Data? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let commands = queue.makeCommandBuffer() else { return nil }
        encode(picture, camera, commands, t, scale: scale)
        commands.commit(); commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        return data
    }

    private func encode(_ picture: Picture, _ camera: Camera, _ commands: MTLCommandBuffer, _ texture: MTLTexture, scale: Double) {
        let size = CGSize(width: Double(texture.width) / scale, height: Double(texture.height) / scale)
        load(picture.items.map(\.mesh))
        let look = picture.look, aspect = Double(texture.width) / Double(texture.height)
        var f = Frame()
        f.viewProj = (camera.projection(aspect: aspect) * camera.view).float
        f.eye = SIMD4(SIMD3<Float>(camera.eye), 1); f.right = SIMD4(SIMD3<Float>(camera.right), Float(1 / camera.distance)); f.up = SIMD4(SIMD3<Float>(camera.up), 0)
        f.bed = SIMD4(Float(picture.bed.x), Float(picture.bed.y), Float(picture.bed.z), Float(camera.scale(at: camera.target, in: size) / scale))
        f.top = look.top.linear; f.bottom = look.bottom.linear; f.plate = look.plate.linear; f.line = look.line.linear; f.lineStrong = look.lineStrong.linear
        f.edge = look.edge.linear; f.bad = look.bad.linear
        if let plain = picture.plain { f.top = plain.linear; f.bottom = plain.linear }
        f.shadow = SIMD4(-20, -20, 1 / Float(picture.bed.x + 40), 1 / Float(picture.bed.y + 40)); f.look = SIMD4(Float(look.shadow), 0, 0, 0)
        if picture.plain == nil { drawShadow(picture, f, commands) }

        sizeTargets(texture.width, texture.height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTexture; pass.colorAttachments[0].resolveTexture = texture
        pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depthTexture; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .dontCare
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let length = MemoryLayout<Frame>.stride

        e.setRenderPipelineState(back); e.setDepthStencilState(depthOff)
        e.setFragmentBytes(&f, length: length, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        e.setRenderPipelineState(mesh); e.setDepthStencilState(depthOn)
        e.setVertexBytes(&f, length: length, index: 1); e.setFragmentBytes(&f, length: length, index: 1)
        var colors = (0..<17).map { i in i == 16 ? look.selected.linear : i < picture.palette.count ? picture.palette[i].linear : look.model.linear }
        if painted.count > picture.items.count * 2 { painted = painted.filter { id, _ in picture.items.contains { $0.id == id } } }
        for item in picture.path == nil ? picture.items : [] {
            guard let m = loaded[item.mesh.id] else { continue }
            let model = item.placement.matrix
            // a model with its own color keeps a little of it while picked
            let tint: Float = item.color == nil ? 1 : 0.5, own = item.color ?? look.model
            let paint = paintBuffer(item)
            var i = Item(model: model.float, color: (item.selected ? own.mixed(with: look.selected, Double(tint)) : own).linear,
                         flags: SIMD4(1, model.determinant < 0 ? -1 : 1, paint == nil ? 0 : 1, item.selected ? tint : 0))
            e.setFragmentBuffer(paint ?? m.indices, offset: 0, index: 5)
            e.setFragmentBytes(&colors, length: MemoryLayout<SIMD4<Float>>.stride * 17, index: 6)
            var side = item.side.map { SIMD4<Float>(SIMD3<Float>($0), 1) } ?? .zero
            e.setVertexBuffer(m.vertices, offset: 0, index: 0); e.setVertexBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.setFragmentBuffer(m.vertices, offset: 0, index: 0); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.setFragmentBuffer(m.indices, offset: 0, index: 3); e.setFragmentBytes(&side, length: 16, index: 4)
            e.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
        }

        if let p = picture.path { draw(p, e, &f) }
        if picture.plain != nil { e.endEncoding(); return }

        e.setRenderPipelineState(bed)
        e.setVertexBytes(&f, length: length, index: 0); e.setFragmentBytes(&f, length: length, index: 0); e.setFragmentTexture(shade, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        e.setRenderPipelineState(label); e.setDepthStencilState(depthTest)
        let high = 7.0, wide = high * labels[0].aspect
        var l = Label(rect: SIMD4(Float(picture.bed.x / 2 - wide / 2), Float(-6 - high), Float(wide), Float(high)), color: look.label.linear)
        e.setVertexBytes(&l, length: MemoryLayout<Label>.stride, index: 1); e.setFragmentBytes(&l, length: MemoryLayout<Label>.stride, index: 1)
        e.setFragmentTexture(labels[0].texture, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        e.setVertexBytes(&f, length: length, index: 1); e.setFragmentBytes(&f, length: length, index: 1)
        if picture.showsSpace {
            let b = SIMD3<Float>(picture.bed), c = (0..<8).map { SIMD3<Float>($0 & 1 == 0 ? 0 : b.x, $0 & 2 == 0 ? 0 : b.y, $0 & 4 == 0 ? 0 : b.z) }
            let points = [0, 4, 1, 5, 2, 6, 3, 7, 4, 5, 5, 7, 7, 6, 6, 4].flatMap { [c[$0].x, c[$0].y, c[$0].z] }
            var i = Item(model: matrix_identity_float4x4, color: look.edge.linear)
            e.setRenderPipelineState(line)
            e.setVertexBytes(points, length: points.count * 4, index: 0); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: points.count / 3)
        }
        if let p = picture.path, let n = p.points, let at = p.drawing.nozzle(layer: p.layers.upperBound - 1, points: n) {
            // a cone as big as a real nozzle, so it stays the same next to the print
            var i = Item(model: simd_float4x4(rows: [SIMD4(0.6, 0, 0, Float(at.x)), SIMD4(0, 0.6, 0, Float(at.y)), SIMD4(0, 0, -0.6, Float(at.z) + 7.2), SIMD4(0, 0, 0, 1)]), color: RGBA(0xD9B15B).linear)
            e.setRenderPipelineState(solid); e.setDepthStencilState(depthOn)
            e.setVertexBuffer(cone.vertices, offset: 0, index: 0); e.setVertexBuffer(cone.normals, offset: 0, index: 3)
            e.setVertexBytes(&i, length: MemoryLayout<Item>.stride, index: 2); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: cone.count)
        }
        if !picture.boxes.isEmpty && picture.path == nil { draw(picture.boxes, e) }
        if let h = picture.handles { draw(h, e, camera, size, texture) }
        e.endEncoding()
    }

    /// See-through red, with their edges, over the models.
    private func draw(_ boxes: [Picture.Box3], _ e: MTLRenderCommandEncoder) {
        e.setRenderPipelineState(solid); e.setDepthStencilState(depthTest)
        e.setVertexBuffer(unitCube.vertices, offset: 0, index: 0); e.setVertexBuffer(unitCube.normals, offset: 0, index: 3)
        for b in boxes {
            var i = Item(model: b.placement.matrix.float, color: RGBA(b.color, b.lit ? 0.5 : 0.3).linear)
            e.setVertexBytes(&i, length: MemoryLayout<Item>.stride, index: 2); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: unitCube.count)
        }
        e.setRenderPipelineState(line); e.setDepthStencilState(depthOff)
        let c = (0..<8).map { SIMD3<Float>($0 & 1 == 0 ? -0.5 : 0.5, $0 & 2 == 0 ? -0.5 : 0.5, $0 & 4 == 0 ? -0.5 : 0.5) }
        for b in boxes {
            let m = b.placement.matrix.float
            let points = [0, 1, 1, 3, 3, 2, 2, 0, 4, 5, 5, 7, 7, 6, 6, 4, 0, 4, 1, 5, 2, 6, 3, 7].flatMap { k -> [Float] in let p = m * SIMD4(c[k], 1); return [p.x, p.y, p.z] }
            var i = Item(model: matrix_identity_float4x4, color: RGBA(b.color, b.lit ? 1 : 0.75).linear)
            e.setVertexBytes(points, length: points.count * 4, index: 0); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: points.count / 3)
        }
    }
    private lazy var unitCube: Shape = {
        var t: Shapes.Triangles = ([], [])
        for a in 0..<3 { for s: Float in [-1, 1] {
            var n = SIMD3<Float>.zero, u = n, v = n
            n[a] = s; u[(a + 1) % 3] = 0.5; v[(a + 2) % 3] = 0.5
            let c = n * 0.5
            t.positions += [c - u - v, c + u - v, c + u + v, c - u - v, c + u + v, c - u + v]
            t.normals += [SIMD3<Float>](repeating: n, count: 6)
        } }
        func buffer(_ v: [SIMD3<Float>]) -> MTLBuffer { let f = v.flatMap { [$0.x, $0.y, $0.z] }; return device.makeBuffer(bytes: f, length: f.count * 4)! }
        return Shape(vertices: buffer(t.positions), normals: buffer(t.normals), count: t.positions.count)
    }()

    /// Scrubbing through layers only changes which part is drawn, and colors only change a few numbers.
    private func draw(_ v: PathView, _ e: MTLRenderCommandEncoder, _ f: inout Frame) {
        guard !v.layers.isEmpty else { return }
        let d = v.drawing
        var look = PathLook(v)
        let length = MemoryLayout<Frame>.stride, size = MemoryLayout<PathLook>.stride
        e.setRenderPipelineState(path); e.setDepthStencilState(depthOn)
        e.setVertexBytes(&f, length: length, index: 1); e.setFragmentBytes(&f, length: length, index: 1)
        e.setVertexBuffer(d.points, offset: 0, index: 0); e.setVertexBuffer(d.layerStarts, offset: 0, index: 4); e.setVertexBuffer(d.layerTimes, offset: 0, index: 5)
        func draw(_ lines: PathDrawing.Lines, _ r: Range<Int>, points: Int? = nil) {
            let part = d.span(lines, r, points: points)
            guard !part.isEmpty else { return }
            e.setVertexBytes(&look, length: size, index: 3); e.setFragmentBytes(&look, length: size, index: 3)
            e.setVertexBuffer(lines.buffer, offset: part.lowerBound * 4, index: 2)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: part.count)
        }
        // From the top down, so that lines behind others are skipped early.
        let a = v.layers.lowerBound, b = v.layers.upperBound
        if let skin = d.skin, v.hidden.isEmpty {
            let cut = max(a, b - PathDrawing.open), low = a == 0 ? 0 : min(cut, a + 8)      // cut open from below: complete there too
            draw(d.all, cut..<b, points: v.points)
            look.tall = Float(PathDrawing.coarse)
            draw(skin, low..<cut)
            look.tall = 1
            draw(d.all, a..<low)
        } else { draw(d.all, a..<b, points: v.points) }
        if v.travels { look.thin = 1; look.hidden = 0; draw(d.travels, a..<b, points: v.points) }
    }

    private static let axisColors = [RGBA(0xEF4444), RGBA(0x22C55E), RGBA(0x3B82F6)]

    private func draw(_ h: Handles, _ e: MTLRenderCommandEncoder, _ camera: Camera, _ size: CGSize, _ texture: MTLTexture) {
        guard h.tool.hasHandles else { return }
        // In front of everything, but still in front of each other: depth 0.95…1 is theirs.
        e.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(texture.width), height: Double(texture.height), znear: 0.95, zfar: 1))
        e.setRenderPipelineState(solid); e.setDepthStencilState(depthOn)
        let s = camera.scale(at: h.center, in: size)
        func draw(_ shape: Shape, _ m: simd_double4x4, _ color: RGBA) {
            var i = Item(model: m.float, color: color.linear)
            e.setVertexBuffer(shape.vertices, offset: 0, index: 0); e.setVertexBuffer(shape.normals, offset: 0, index: 3)
            e.setVertexBytes(&i, length: MemoryLayout<Item>.stride, index: 2); e.setFragmentBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: shape.count)
        }
        func at(_ p: SIMD3<Double>, _ x: SIMD3<Double>, _ y: SIMD3<Double>, _ z: SIMD3<Double>) -> simd_double4x4 {
            simd_double4x4(columns: (SIMD4(x * s, 0), SIMD4(y * s, 0), SIMD4(z * s, 0), SIMD4(p, 1)))
        }
        for i in 0..<3 {
            let a = Handles.axis(i), (u, v) = Handles.across(i), active = h.active == .axis(i)
            let color = active ? RGBA(0xFDBA3B) : Self.axisColors[i]
            switch h.tool {
            case .rotate: draw(ring, at(h.center, u, v, a), color)
            case .move, .scale:
                if abs(dot(camera.back, a)) > 0.97 { continue }
                draw(arrow, at(h.center, u, v, a), color)
                if h.tool == .scale { draw(cube, at(h.center + a * Handles.reach * s, u, v, a), color) } else { draw(cone, at(h.center + a * Handles.reach * s, u, v, a), color) }
            case .layFlat, .block, .paint, .cut: break
            }
        }
        if h.tool == .scale { draw(cube, at(h.center, SIMD3(1.35, 0, 0), SIMD3(0, 1.35, 0), SIMD3(0, 0, 1.35)), h.active == .all ? RGBA(0xFDBA3B) : RGBA(0xE4E4E9)) }
    }
    private lazy var cone: Shape = {
        let t = Shapes.cone()
        func buffer(_ v: [SIMD3<Float>]) -> MTLBuffer { let f = v.flatMap { [$0.x, $0.y, $0.z] }; return device.makeBuffer(bytes: f, length: f.count * 4)! }
        return Shape(vertices: buffer(t.positions), normals: buffer(t.normals), count: t.positions.count)
    }()

    // MARK: things kept between frames

    private func load(_ meshes: [Mesh]) {
        let wanted = Set(meshes.map(\.id))
        for m in meshes where loaded[m.id] == nil {
            guard let v = m.vertices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
                  let i = m.indices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { continue }
            loaded[m.id] = Loaded(vertices: v, indices: i, count: m.indices.count)
        }
        if loaded.count > wanted.count { loaded = loaded.filter { wanted.contains($0.key) } }
    }

    private func sizeTargets(_ width: Int, _ height: Int) {
        if let c = colorTexture, c.width == width, c.height == height { return }
        func make(_ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = .type2DMultisample; d.sampleCount = Self.samples; d.usage = .renderTarget; d.storageMode = .memoryless
            return device.makeTexture(descriptor: d)
        }
        colorTexture = make(Self.pixelFormat); depthTexture = make(.depth32Float)
    }

    /// Only drawn again when a model moved.
    private func drawShadow(_ picture: Picture, _ frame: Frame, _ commands: MTLCommandBuffer) {
        let key = picture.items.map { ShadeKey(mesh: $0.mesh.id, placement: $0.placement) }
        guard key != shadeFor || shade == nil else { return }
        shadeFor = key
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.shadowSize, height: Self.shadowSize, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]; d.storageMode = .private
        guard let sharp = device.makeTexture(descriptor: d), let between = device.makeTexture(descriptor: d), let soft = device.makeTexture(descriptor: d) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = sharp; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var f = frame
        e.setRenderPipelineState(shadow); e.setVertexBytes(&f, length: MemoryLayout<Frame>.stride, index: 1)
        for item in picture.items {
            guard let m = loaded[item.mesh.id] else { continue }
            var i = Item(model: item.placement.matrix.float, color: .zero)
            e.setVertexBuffer(m.vertices, offset: 0, index: 0); e.setVertexBytes(&i, length: MemoryLayout<Item>.stride, index: 2)
            e.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.indices, indexBufferOffset: 0)
        }
        e.endEncoding()
        guard let c = commands.makeComputeCommandEncoder() else { return }
        c.setComputePipelineState(blur)
        for (from, to, across) in [(sharp, between, SIMD2<Int32>(1, 0)), (between, soft, SIMD2<Int32>(0, 1))] {
            var across = across
            c.setTexture(from, index: 0); c.setTexture(to, index: 1); c.setBytes(&across, length: 8, index: 0)
            c.dispatchThreads(MTLSize(width: Self.shadowSize, height: Self.shadowSize, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        c.endEncoding()
        shade = soft
    }

    /// Letters as a small picture.
    private static func text(_ s: String, _ device: MTLDevice, _ queue: MTLCommandQueue) -> (MTLTexture, Double) {
        let font = CTFontCreateUIFontForLanguage(.system, 72, nil)!, bold = CTFontCreateCopyWithSymbolicTraits(font, 72, nil, .traitBold, .traitBold) ?? font
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): bold, NSAttributedString.Key(kCTKernAttributeName as String): 12,
                                                                                            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
        let r = CTLineGetImageBounds(line, CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let w = Int(r.width) + 16, h = Int(r.height) + 16
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        c.textPosition = CGPoint(x: 8 - r.minX, y: 8 - r.minY)
        CTLineDraw(line, c)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: true)
        let t = device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: c.data!, bytesPerRow: w)
        if let b = queue.makeCommandBuffer(), let e = b.makeBlitCommandEncoder() { e.generateMipmaps(for: t); e.endEncoding(); b.commit() }
        return (t, Double(w) / Double(h))
    }
}

private let blurSource = """

kernel void blur(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], constant int2 &across [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    float sum = 0, total = 0;
    for (int i = -12; i <= 12; i++) {
        int2 p = int2(at) + across * i;
        float w = exp(-float(i * i) / 50);
        if (all(p >= 0) && all(p < int2(from.get_width(), from.get_height()))) sum += from.read(uint2(p)).r * w;
        total += w;
    }
    to.write(float4(sum / total), at);
}
"""

extension Placement {
    var matrix: simd_double4x4 {
        simd_double4x4(rows: [SIMD4(rows[0], rows[1], rows[2], rows[3]), SIMD4(rows[4], rows[5], rows[6], rows[7]), SIMD4(rows[8], rows[9], rows[10], rows[11]), SIMD4(0, 0, 0, 1)])
    }
}
extension simd_double4x4 {
    var float: simd_float4x4 { simd_float4x4(columns: (SIMD4<Float>(columns.0), SIMD4<Float>(columns.1), SIMD4<Float>(columns.2), SIMD4<Float>(columns.3))) }
}
