import Foundation
import simd

public enum Tool: String, CaseIterable, Sendable {
    case move, rotate, scale, layFlat
    /// Support blockers: clicks put boxes on models instead of picking them.
    case block
    /// The brush: drags paint models to print with another head.
    case paint
    /// A flat cut through one model.
    case cut
    /// Tools without handles.
    public var hasHandles: Bool { self != .layFlat && self != .block && self != .paint && self != .cut }
}

/// The arrows, rings and cubes you drag to change a model. They keep their size on screen.
public struct Handles: Sendable, Equatable {
    public enum Part: Sendable, Equatable, Hashable { case x, y, z, all
        public var axis: Int? { switch self { case .x: 0; case .y: 1; case .z: 2; case .all: nil } }
        static func axis(_ i: Int) -> Part { [.x, .y, .z][i] }
    }
    public var tool: Tool
    public var center: SIMD3<Double>
    /// The one under the pointer, or being dragged.
    public var active: Part?
    public init(tool: Tool, center: SIMD3<Double>, active: Part? = nil) { self.tool = tool; self.center = center; self.active = active }

    /// Points on screen.
    public static let reach = 92.0, ring = 88.0

    static func axis(_ i: Int) -> SIMD3<Double> { var v = SIMD3<Double>.zero; v[i] = 1; return v }
    static func across(_ i: Int) -> (SIMD3<Double>, SIMD3<Double>) { (axis((i + 1) % 3), axis((i + 2) % 3)) }

    /// Which part is at this point of the picture.
    public func part(at p: CGPoint, _ camera: Camera, in size: CGSize) -> Part? {
        let s = camera.scale(at: center, in: size)
        guard tool != .layFlat, let c = camera.project(center, in: size) else { return nil }
        if tool == .scale && hypot(p.x - c.x, p.y - c.y) < 12 { return .all }
        var best: (Part, Double, Double)?                         // part, distance on screen, depth
        for i in 0..<3 {
            var line: [SIMD3<Double>] = []
            if tool == .rotate {
                let (u, v) = Self.across(i)
                line = (0...48).map { let a = Double($0) * .pi / 24; return center + (u * cos(a) + v * sin(a)) * Self.ring * s }
            } else {
                // an arrow that points at you can't be dragged
                if abs(dot(camera.back, Self.axis(i))) > 0.97 { continue }
                line = [center + Self.axis(i) * 14 * s, center + Self.axis(i) * (Self.reach + 8) * s]
            }
            for k in 1..<line.count {
                guard let a = camera.project(line[k - 1], in: size), let b = camera.project(line[k], in: size) else { continue }
                let ab = CGVector(dx: b.x - a.x, dy: b.y - a.y), l = ab.dx * ab.dx + ab.dy * ab.dy
                let t = l > 0 ? max(0, min(1, ((p.x - a.x) * ab.dx + (p.y - a.y) * ab.dy) / l)) : 0
                let away = hypot(a.x + ab.dx * t - p.x, a.y + ab.dy * t - p.y), depth = -dot((line[k - 1] + line[k]) / 2 - camera.eye, camera.back)
                if away < 9, best == nil || away < best!.1 - 3 || (away < best!.1 + 3 && depth < best!.2) { best = (.axis(i), away, depth) }
            }
        }
        return best?.0
    }
}

/// Turns a drag into millimeters, degrees or a factor, always counted from where the drag began.
public struct HandleDrag: Sendable {
    public let handles: Handles, part: Handles.Part
    private let camera: Camera, size: CGSize, start: CGPoint

    public init(_ handles: Handles, _ part: Handles.Part, at p: CGPoint, _ camera: Camera, in size: CGSize) {
        self.handles = handles; self.part = part; self.camera = camera; self.size = size; start = p
    }

    /// mm along the axis of an arrow.
    public func distance(to p: CGPoint) -> Double {
        guard let i = part.axis else { return 0 }
        return along(i, p) - along(i, start)
    }
    /// Where on the axis the pointer is closest to it.
    private func along(_ i: Int, _ p: CGPoint) -> Double {
        let r = camera.ray(p, in: size), a = Handles.axis(i), w = handles.center - r.origin
        let b = dot(a, r.direction), k = 1 - b * b
        guard k > 1e-6 else { return 0 }
        return (dot(r.direction, w) * b - dot(a, w)) / k
    }

    /// How much bigger: 1 is no change.
    public func factor(to p: CGPoint) -> Double {
        if part == .all { return max(0.01, pow(2, ((p.x - start.x) - (p.y - start.y)) / 120)) }
        guard let i = part.axis else { return 1 }
        let a = along(i, start), b = along(i, p)
        return a > 1e-6 ? max(0.01, b / a) : 1
    }

    /// Degrees around the ring's axis.
    public func angle(to p: CGPoint) -> Double {
        guard let i = part.axis else { return 0 }
        let axis = Handles.axis(i), (u, v) = Handles.across(i)
        if abs(dot(camera.back, axis)) > 0.2, let a = on(axis, u, v, start), let b = on(axis, u, v, p) {
            var d = (b - a) * 180 / .pi
            if d > 180 { d -= 360 } else if d < -180 { d += 360 }
            return d
        }
        // Seen from the side the ring is a line: moving along it turns it like a wheel.
        let side = normalize(cross(axis, camera.back))
        guard let c = camera.project(handles.center, in: size), let q = camera.project(handles.center + side * camera.scale(at: handles.center, in: size) * 100, in: size) else { return 0 }
        let d = CGVector(dx: (q.x - c.x) / 100, dy: (q.y - c.y) / 100)
        return ((p.x - start.x) * d.dx + (p.y - start.y) * d.dy) / Handles.ring * 180 / .pi
    }
    private func on(_ axis: SIMD3<Double>, _ u: SIMD3<Double>, _ v: SIMD3<Double>, _ p: CGPoint) -> Double? {
        camera.ray(p, in: size).hit(plane: handles.center, normal: axis).map { let q = $0 - handles.center; return atan2(dot(q, v), dot(q, u)) }
    }
}
