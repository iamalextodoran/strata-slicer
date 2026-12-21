import EngineKit
import Foundation
import simd

/// A line from the eye through a point in the picture.
public struct Ray: Sendable {
    public var origin: SIMD3<Double>, direction: SIMD3<Double>
    public init(origin: SIMD3<Double>, direction: SIMD3<Double>) { self.origin = origin; self.direction = direction }
    public func at(_ t: Double) -> SIMD3<Double> { origin + direction * t }

    /// Where it goes through a plane. nil if it runs along it or the plane is behind.
    public func hit(plane point: SIMD3<Double>, normal: SIMD3<Double>) -> SIMD3<Double>? {
        let d = dot(direction, normal)
        guard abs(d) > 1e-9 else { return nil }
        let t = dot(point - origin, normal) / d
        return t > 0 ? at(t) : nil
    }
}

/// Looks at a point from a distance. Degrees: `turn` 0 is from the front, 90 from the right. `tilt` 0 is level, 90 from above.
public struct Camera: Sendable, Equatable {
    public var target: SIMD3<Double>
    public var distance: Double
    public var turn: Double
    public var tilt: Double { didSet { tilt = max(-90, min(90, tilt)) } }
    public static let angle = 28.0 * .pi / 180            // narrow, so parts look like they measure

    public enum Preset: String, CaseIterable, Sendable {
        case home, front, back, left, right, top, bottom
        public var angles: (turn: Double, tilt: Double) {
            switch self {
            case .home: (-32, 32)
            case .front: (0, 0)
            case .back: (180, 0)
            case .left: (-90, 0)
            case .right: (90, 0)
            case .top: (0, 90)
            case .bottom: (0, -90)
            }
        }
    }

    public init(target: SIMD3<Double> = .zero, distance: Double = 500, turn: Double = -32, tilt: Double = 32) {
        self.target = target; self.distance = distance; self.turn = turn; self.tilt = max(-90, min(90, tilt))
    }

    /// From the target to the eye.
    public var back: SIMD3<Double> {
        let t = turn * .pi / 180, u = tilt * .pi / 180
        return SIMD3(cos(u) * sin(t), -cos(u) * cos(t), sin(u))
    }
    public var eye: SIMD3<Double> { target + back * distance }
    public var right: SIMD3<Double> { SIMD3(cos(turn * .pi / 180), sin(turn * .pi / 180), 0) }
    public var up: SIMD3<Double> { cross(back, right) }

    public var view: simd_double4x4 {
        let r = right, u = up, b = back, e = eye
        return simd_double4x4(rows: [SIMD4(r, -dot(r, e)), SIMD4(u, -dot(u, e)), SIMD4(b, -dot(b, e)), SIMD4(0, 0, 0, 1)])
    }
    /// Depth runs from 1 at the front to 0 infinitely far away, which keeps it exact at any distance.
    public func projection(aspect: Double) -> simd_double4x4 {
        let s = 1 / tan(Self.angle / 2), near = max(0.1, distance / 1000)
        return simd_double4x4(rows: [SIMD4(s / aspect, 0, 0, 0), SIMD4(0, s, 0, 0), SIMD4(0, 0, 0, near), SIMD4(0, 0, -1, 0)])
    }

    // MARK: between the picture (points, from the top left) and the bed

    public func ray(_ p: CGPoint, in size: CGSize) -> Ray {
        let h = tan(Self.angle / 2), x = (2 * p.x / size.width - 1) * h * size.width / size.height, y = (1 - 2 * p.y / size.height) * h
        return Ray(origin: eye, direction: normalize(right * x + up * y - back))
    }
    /// nil behind the eye.
    public func project(_ p: SIMD3<Double>, in size: CGSize) -> CGPoint? {
        let d = p - eye, depth = -dot(d, back)
        guard depth > 1e-6 else { return nil }
        let s = size.height / 2 / tan(Self.angle / 2) / depth
        return CGPoint(x: size.width / 2 + dot(d, right) * s, y: size.height / 2 - dot(d, up) * s)
    }
    /// How many mm one point of the picture is, at this depth.
    public func scale(at p: SIMD3<Double>, in size: CGSize) -> Double { max(1e-6, -dot(p - eye, back)) * 2 * tan(Self.angle / 2) / size.height }

    // MARK: moving

    public mutating func orbit(dx: Double, dy: Double) {
        turn = (turn - dx * 0.4).truncatingRemainder(dividingBy: 360)
        tilt += dy * 0.4
    }
    /// What's under the pointer stays under it.
    public mutating func pan(dx: Double, dy: Double, in size: CGSize) {
        let s = scale(at: target, in: size)
        target += right * (-dx * s) + up * (dy * s)
    }
    /// Zooms towards a point in the picture. Above 1 goes closer.
    public mutating func zoom(_ factor: Double, at p: CGPoint, in size: CGSize) {
        let new = max(5, min(5000, distance / factor)), f = new / distance
        let r = ray(p, in: size)
        if let point = r.hit(plane: target, normal: back) { target = point + (target - point) * f }
        distance = new
    }

    /// Looks at all of a box, from the same side.
    public mutating func fit(_ box: Box, aspect: Double, margin: Double = 1.15) {
        guard !box.isEmpty else { return }
        target = box.center
        let tanY = tan(Self.angle / 2), tanX = tanY * aspect
        var need = 1.0
        for i in 0..<8 {
            let c = SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y, i & 4 == 0 ? box.min.z : box.max.z) - target
            need = max(need, abs(dot(c, right)) * margin / tanX + dot(c, back), abs(dot(c, up)) * margin / tanY + dot(c, back))
        }
        distance = max(10, min(5000, need))
    }

    /// Part of the way to another camera, the short way round.
    public func blend(to c: Camera, _ t: Double) -> Camera {
        var around = (c.turn - turn).truncatingRemainder(dividingBy: 360)
        if around > 180 { around -= 360 } else if around < -180 { around += 360 }
        return Camera(target: target + (c.target - target) * t, distance: distance * pow(c.distance / distance, t), turn: turn + around * t, tilt: tilt + (c.tilt - tilt) * t)
    }
}
