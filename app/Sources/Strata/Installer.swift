import AppKit
import StrataCore
import SwiftUI

/// The picture behind the icons in the disk image. tools/dmg.sh draws it with the app itself, and tools/dmg-window.py puts the
/// icons on top: the numbers here and there have to match.
struct InstallerPicture: View {
    static let size = CGSize(width: 680, height: 440)
    /// The middles of the two icons.
    static let app = CGPoint(x: 176, y: 214), applications = CGPoint(x: 504, y: 214)
    /// Until Strata is notarized, macOS stops it the first time.
    let signed: Bool

    private let orange = Color(.sRGB, red: 1, green: 0.5, blue: 0.16), deep = Color(.sRGB, red: 0.8, green: 0.3, blue: 0.03)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x1D1A1C), Color(hex: 0x100F11)], startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [orange.opacity(0.36), orange.opacity(0)]).frame(width: 1100, height: 330).position(x: 340, y: 430)
            Canvas { c, _ in bed(c) }
            RadialGradient(colors: [orange.opacity(0.3), orange.opacity(0)], center: .center, startRadius: 20, endRadius: 150).frame(width: 300, height: 300).position(Self.app)
            dropZone
            Canvas { c, _ in arrow(c) }.shadow(color: orange.opacity(0.7), radius: 12)
            plate.position(x: Self.app.x, y: Self.app.y + 74)
            plate.position(x: Self.applications.x, y: Self.applications.y + 74)
            VStack(spacing: 6) {
                Text("Drag Strata into Applications").font(.system(size: 25, weight: .semibold))
                Text("Then open it from there, and eject this disk.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.62))
            }
            .position(x: 340, y: 62)
            if !signed {
                (Text("Blocked the first time?  ").foregroundStyle(.white) + Text("System Settings › Privacy & Security › Open Anyway").foregroundStyle(.white.opacity(0.72)))
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 14).frame(height: 30)
                    .background(Capsule().fill(.black.opacity(0.45))).overlay(Capsule().strokeBorder(.white.opacity(0.14)))
                    .position(x: 340, y: 338)          // Finder's tab and path bars, for those who show them, cover the last 52 points
            }
        }
        .foregroundStyle(.white).frame(width: Self.size.width, height: Self.size.height).clipped()
    }

    /// Finder writes the names in black or in white, as the Mac's appearance has it. Both can be read on this orange.
    private var plate: some View { Capsule().fill(deep).frame(width: 118, height: 23) }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 34, style: .continuous).fill(.white.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(orange.opacity(0.75), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [7, 7])))
            .frame(width: 138, height: 138).position(Self.applications)
    }

    /// The printer's bed, running off to the horizon.
    private func bed(_ c: GraphicsContext) {
        let far = 300.0, near = 440.0, middle = 340.0
        var lines = Path()
        for i in -16...16 { lines.move(to: CGPoint(x: middle + Double(i) * 26, y: far)); lines.addLine(to: CGPoint(x: middle + Double(i) * 92, y: near)) }
        for i in 0...9 { let y = far + (near - far) * pow(Double(i) / 9, 1.8); lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: 680, y: y)) }
        c.stroke(lines, with: .linearGradient(Gradient(colors: [orange.opacity(0), orange.opacity(0.38)]), startPoint: CGPoint(x: 0, y: far), endPoint: CGPoint(x: 0, y: near)), lineWidth: 1)
    }

    /// Three printed lines side by side, going over in an arc.
    private func arrow(_ c: GraphicsContext) {
        let start = CGPoint(x: 258, y: 222), top = CGPoint(x: 340, y: 148), tip = CGPoint(x: 420, y: 216)
        let angle = atan2(tip.y - top.y, tip.x - top.x)
        // the outer two lines stop where the head begins
        for (n, a, short) in [(-1.0, 0.7, 26.0), (1, 0.7, 26), (0, 1, 3)] {
            let side = CGPoint(x: -sin(angle) * n * 8, y: cos(angle) * n * 8), end = CGPoint(x: tip.x - cos(angle) * short + side.x, y: tip.y - sin(angle) * short + side.y)
            var p = Path()
            p.move(to: CGPoint(x: start.x - side.x, y: start.y + side.y))
            p.addQuadCurve(to: end, control: CGPoint(x: top.x, y: top.y + n * 10))
            c.stroke(p, with: .linearGradient(Gradient(colors: [orange.opacity(0.1), orange.opacity(a)]), startPoint: CGPoint(x: 250, y: 0), endPoint: CGPoint(x: 345, y: 0)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        }
        var head = c
        head.translateBy(x: tip.x, y: tip.y); head.rotate(by: .radians(angle))
        var p = Path()
        p.move(to: CGPoint(x: -26, y: -25)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: -26, y: 25))
        head.stroke(p, with: .color(orange), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
    }

    /// One TIFF with a normal and a Retina picture, which is how Finder wants it.
    @MainActor static func write(to file: URL, signed: Bool) throws {
        let reps = try [1.0, 2].map { scale in
            let r = ImageRenderer(content: InstallerPicture(signed: signed).environment(\.colorScheme, .dark))
            r.scale = scale
            guard let i = r.cgImage else { throw Refusal("The installer's picture couldn't be drawn.") }
            let rep = NSBitmapImageRep(cgImage: i)
            rep.size = size
            return rep
        }
        guard let d = NSBitmapImageRep.representationOfImageReps(in: reps, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]) else { throw Refusal("The installer's picture couldn't be saved.") }
        try d.write(to: file)
    }
}
