import SwiftUI

/// A tiny 3D stage for moving pictures: a bed seen from the front and above, and simple solids on it. In mm, with the bed's
/// middle at 0, x to the right, y towards you and z up.
struct Stage {
    typealias P = SIMD3<Double>
    var c: GraphicsContext, size: CGSize
    /// Around the bed, in degrees.
    var turn = -28.0, zoom = 1.0, shift = CGSize.zero

    private var unit: Double { min(size.width / 175, size.height / 128) * zoom }
    func at(_ p: P) -> CGPoint {
        let a = turn * .pi / 180, x = p.x * cos(a) - p.y * sin(a), y = p.x * sin(a) + p.y * cos(a)
        return CGPoint(x: size.width / 2 + shift.width + x * unit, y: size.height * 0.62 + shift.height + (y * 0.5 - p.z * 0.87) * unit)
    }
    private func path(_ ps: [P], closed: Bool = true) -> Path { var q = Path(); q.addLines(ps.map(at)); if closed { q.closeSubpath() }; return q }

    static let gray = Color(.sRGB, red: 0.68, green: 0.69, blue: 0.73)

    func bed() {
        c.fill(path([P(-52, -52, 0), P(52, -52, 0), P(52, 52, 0), P(-52, 52, 0)]), with: .color(.surface))
        for i in stride(from: -50.0, through: 50, by: 10) {
            c.stroke(path([P(i, -50, 0), P(i, 50, 0)], closed: false), with: .color(.line), lineWidth: 0.7)
            c.stroke(path([P(-50, i, 0), P(50, i, 0)], closed: false), with: .color(.line), lineWidth: 0.7)
        }
        c.stroke(path([P(-52, -52, 0), P(52, -52, 0), P(52, 52, 0), P(-52, 52, 0)]), with: .color(.muted.opacity(0.6)), lineWidth: 1.2)
    }

    /// A solid that bulges everywhere: `base` pulled up from `low` to `high`, then moved by `place`.
    func solid(_ base: [SIMD2<Double>], _ low: Double, _ high: Double, _ color: Color = gray, opacity: Double = 1, outline: Bool = false, place: (P) -> P = { $0 }) {
        let bottom = base.map { place(P($0.x, $0.y, low)) }, top = base.map { place(P($0.x, $0.y, high)) }, n = base.count
        let middle = (bottom + top).reduce(P.zero, +) / Double(n * 2)
        var faces = [bottom, top]
        for i in 0..<n { let j = (i + 1) % n; faces.append([bottom[i], bottom[j], top[j], top[i]]) }
        let a = turn * .pi / 180, eye = P(sin(a) * 0.87, cos(a) * 0.87, 0.5), light = P(-0.35, 0.45, 0.82)
        for f in faces {
            let u = f[1] - f[0], v = f[2] - f[0]
            var normal = P(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let long = (normal * normal).sum().squareRoot(); guard long > 1e-9 else { continue }
            normal /= long
            if (normal * (f.reduce(P.zero, +) / Double(f.count) - middle)).sum() < 0 { normal = -normal }
            guard (normal * eye).sum() > 0.001 else { continue }
            let p = path(f), bright = min(1, max(0, (normal * light).sum()) / 0.82)
            c.fill(p, with: .color(color.opacity(opacity)))
            c.fill(p, with: .color(.black.opacity((1 - bright) * 0.42 * opacity)))
            if opacity == 1 { c.stroke(p, with: .color(color.opacity(0.35)), lineWidth: 0.5) }
            if outline { c.stroke(p, with: .color(color), lineWidth: 1.2) }
        }
    }
    static func square(_ w: Double, _ d: Double, _ x: Double = 0, _ y: Double = 0) -> [SIMD2<Double>] { [.init(x - w / 2, y - d / 2), .init(x + w / 2, y - d / 2), .init(x + w / 2, y + d / 2), .init(x - w / 2, y + d / 2)] }
    static func round(_ r: Double, _ x: Double = 0, _ y: Double = 0) -> [SIMD2<Double>] { (0..<28).map { let a = Double($0) / 14 * .pi; return .init(x + r * cos(a), y + r * sin(a)) } }

    /// The same thing as printed layers, up to `share` of its height.
    func layers(_ base: [SIMD2<Double>], _ low: Double, _ high: Double, count: Int, share: Double = 1, _ color: (Int) -> Color = { _ in .accent }) {
        let h = (high - low) / Double(count), done = share * Double(count)
        for i in 0..<count where Double(i) < done {
            solid(base, low + h * Double(i), low + h * (Double(i) + min(1, done - Double(i)) * 0.86), color(i))
        }
    }
    /// The print head, with its tip there.
    func nozzle(_ p: P) {
        let r = Self.round(1.3, p.x, p.y)
        solid(r, p.z, p.z + 3, .init(.sRGB, red: 0.85, green: 0.65, blue: 0.3))
        solid(Self.square(11, 9, p.x, p.y), p.z + 3, p.z + 15, .init(.sRGB, red: 0.5, green: 0.51, blue: 0.56))
    }
    /// A sheet standing on the bed.
    func sheet(_ corners: [P], _ color: Color = .accent) { let p = path(corners); c.fill(p, with: .color(color.opacity(0.22))); c.stroke(p, with: .color(color), lineWidth: 1.5) }

    func pointer(_ p: CGPoint, pressed: Bool = false) {
        var a = Path(); a.addLines([.zero, .init(x: 0, y: 17), .init(x: 4.4, y: 13.2), .init(x: 7.4, y: 19.4), .init(x: 10, y: 18.2), .init(x: 7.1, y: 12.2), .init(x: 12.6, y: 12)]); a.closeSubpath()
        if pressed { c.stroke(Path(ellipseIn: CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)), with: .color(.accent), lineWidth: 2) }
        let q = a.applying(.init(translationX: p.x, y: p.y))
        c.fill(q, with: .color(.white)); c.stroke(q, with: .color(.black), lineWidth: 1)
    }
    func tick(_ p: CGPoint, _ t: Double) {
        let r = 15 * t; guard t > 0 else { return }
        c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(.good))
        var k = Path(); k.move(to: .init(x: p.x - r * 0.42, y: p.y + r * 0.03)); k.addLine(to: .init(x: p.x - r * 0.1, y: p.y + r * 0.36)); k.addLine(to: .init(x: p.x + r * 0.45, y: p.y - r * 0.32))
        c.stroke(k, with: .color(.white), style: .init(lineWidth: 2.6 * t, lineCap: .round, lineJoin: .round))
    }
    func label(_ t: String, _ p: CGPoint, _ color: Color = .fg, size: Double = 13) { c.draw(Text(t).font(.system(size: size, weight: .semibold)).foregroundStyle(color), at: p) }

    /// 0 before `a`, 1 after `b`, and smooth in between.
    static func ease(_ t: Double, _ a: Double = 0, _ b: Double = 1) -> Double { let x = min(max((t - a) / (b - a), 0), 1); return x * x * (3 - 2 * x) }
}

/// A printer at work, as far along as the real one. For printers without a camera.
struct PrintingPicture: View {
    var progress: Double, moving: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving || still)) { t in
            Canvas { c, size in
                let s = Stage(c: c, size: size), base = Stage.square(44, 34), top = max(0.02, progress) * 48
                s.bed()
                s.layers(base, 0, 48, count: 24, share: progress) { $0 % 2 == 0 ? .accent : .accentHover }
                let a = t.date.timeIntervalSinceReferenceDate * 0.9, k = moving ? a - a.rounded(.down) : 0, side = min(3, Int(k * 4)), f = k * 4 - Double(side), b = base[side], e = base[(side + 1) % 4], p = b + (e - b) * f
                s.nozzle(moving ? .init(p.x, p.y, top) : .init(-44, -40, max(top, 56)))
            }
        }
        .accessibilityHidden(true)
    }
}
