import EngineKit
import Foundation
import simd

/// Colors as you'd write them for the web.
public struct RGBA: Sendable, Equatable {
    public var r, g, b, a: Double
    public init(_ hex: UInt32, _ a: Double = 1) { r = Double(hex >> 16 & 255) / 255; g = Double(hex >> 8 & 255) / 255; b = Double(hex & 255) / 255; self.a = a }
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    /// From something like #F97316. nil if it isn't one.
    public init?(hex: String) {
        guard hex.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil, let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(v)
    }
    public func mixed(with o: RGBA, _ t: Double) -> RGBA { RGBA(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t, a: a + (o.a - a) * t) }
    /// For light calculations, which need even steps of brightness.
    var linear: SIMD4<Float> {
        func l(_ v: Double) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
        return SIMD4(l(r), l(g), l(b), Float(a))
    }
}

public struct Look: Sendable, Equatable {
    public var top, bottom, plate, line, lineStrong, edge, label, model, selected, bad: RGBA
    public var shadow: Double

    public static let light = Look(top: RGBA(0xF4F4F6), bottom: RGBA(0xDFE0E5), plate: RGBA(0xFAFAFB), line: RGBA(0xB9BBC4, 0.55), lineStrong: RGBA(0x8E919D, 0.6), edge: RGBA(0x8E919D), label: RGBA(0x71747F),
                                   model: RGBA(0xA9ADB8), selected: RGBA(0xF97316), bad: RGBA(0xE5484D), shadow: 0.8)
    public static let dark = Look(top: RGBA(0x2A2B30), bottom: RGBA(0x151619), plate: RGBA(0x232428), line: RGBA(0x4A4C55, 0.6), lineStrong: RGBA(0x6A6D78, 0.6), edge: RGBA(0x6A6D78), label: RGBA(0x8B8E99),
                                  model: RGBA(0xA3A7B3), selected: RGBA(0xF97316), bad: RGBA(0xE5484D), shadow: 0.95)
}

/// Everything in the 3D view at one moment.
public struct Picture: Sendable {
    public struct Item: Sendable {
        public var id: Int, mesh: Mesh, placement: Placement, selected: Bool
        /// Lights up the flat side that faces this way.
        public var side: SIMD3<Double>?
        /// Its own color, like its filament's. nil for the look's.
        public var color: RGBA?
        /// A byte for each triangle: 0 for the model's color, otherwise a color of the picture's palette, counting from 1.
        public var paint: [UInt8]?
        public init(id: Int, mesh: Mesh, placement: Placement, selected: Bool = false, side: SIMD3<Double>? = nil, color: RGBA? = nil, paint: [UInt8]? = nil) {
            self.id = id; self.mesh = mesh; self.placement = placement; self.selected = selected; self.side = side; self.color = color
            self.paint = paint?.count == mesh.triangleCount ? paint : nil
        }
    }
    public var bed: SIMD3<Double>
    public var items: [Item]
    public var look: Look
    public var handles: Handles?
    /// The edges of the space the printer can reach.
    public var showsSpace = false
    /// The sliced print, instead of the models. They still cast the shadow.
    public var path: PathView?
    /// Nothing but the models on one color, for the printer's screen.
    public var plain: RGBA?
    /// The colors painted triangles have: the filaments, in head order. 16 at most.
    public var palette: [RGBA] = []
    /// See-through boxes, like support blockers: a 1 mm cube around 0, placed.
    public var boxes: [Box3] = []
    public struct Box3: Sendable {
        public var placement: Placement, lit: Bool
        /// Red for blockers, green for enforcers.
        public var color: UInt32
        public init(placement: Placement, lit: Bool = false, color: UInt32 = 0xE5484D) { self.placement = placement; self.lit = lit; self.color = color }
    }
    public init(bed: SIMD3<Double>, items: [Item], look: Look, handles: Handles? = nil, showsSpace: Bool = false) {
        self.bed = bed; self.items = items; self.look = look; self.handles = handles; self.showsSpace = showsSpace
    }
}
