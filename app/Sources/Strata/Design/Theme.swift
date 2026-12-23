import AppKit
import SwiftUI

/// The colors, sizes and shapes everything is made of, carried over from the Kiri fork.
///   surface    bars and panels     surface2  under the pointer    surface3  pressed, picked
///   line       hairlines           fg        text                 muted     quieter text
///   accent     what to do next     danger    what can't be undone, or goes wrong
/// Words are at least 4.5 to 1 against what's behind them.
extension Color {
    static let surface = token(light: (0.985, 0, 0), dark: (0.2, 0.004, 286))
    static let surface2 = token(light: (0.955, 0.002, 286), dark: (0.26, 0.005, 286))
    static let surface3 = token(light: (0.92, 0.004, 286), dark: (0.31, 0.006, 286))
    static let line = token(light: (0.885, 0.006, 286), dark: (0.33, 0.006, 286), strong: ((0.6, 0.006, 286), (0.6, 0.006, 286)))
    static let fg = token(light: (0.24, 0.006, 286), dark: (0.95, 0.002, 286), strong: ((0.15, 0.006, 286), (1, 0, 0)))
    static let muted = token(light: (0.5, 0.012, 286), dark: (0.7, 0.01, 286), strong: ((0.38, 0.012, 286), (0.86, 0.01, 286)))
    /// Icons, sliders and rings: 3 to 1 against a surface, not enough for words.
    static let accent = token(light: (0.66, 0.19, 45), dark: (0.68, 0.19, 45), strong: ((0.55, 0.18, 42), (0.78, 0.16, 50)))
    /// Under white words: at least 4.5 to 1.
    static let accentFill = token(light: (0.575, 0.18, 42), dark: (0.575, 0.18, 42), strong: ((0.48, 0.16, 42), (0.48, 0.16, 42)))
    static let accentHover = token(light: (0.54, 0.175, 42), dark: (0.54, 0.175, 42), strong: ((0.44, 0.15, 42), (0.44, 0.15, 42)))
    static let accentPressed = token(light: (0.5, 0.165, 42), dark: (0.5, 0.165, 42), strong: ((0.4, 0.14, 42), (0.4, 0.14, 42)))
    /// For words in the accent color: at least 4.5 to 1, also on a picked button.
    static let accentText = token(light: (0.525, 0.17, 42), dark: (0.74, 0.17, 50), strong: ((0.43, 0.14, 42), (0.84, 0.13, 55)))
    static let danger = token(light: (0.535, 0.2, 25), dark: (0.68, 0.2, 25), strong: ((0.42, 0.17, 25), (0.8, 0.13, 25)))
    static let dangerFill = token(light: (0.54, 0.2, 25), dark: (0.54, 0.2, 25), strong: ((0.45, 0.18, 25), (0.45, 0.18, 25)))
    static let good = token(light: (0.49, 0.14, 150), dark: (0.72, 0.16, 150), strong: ((0.4, 0.11, 150), (0.84, 0.17, 150)))
    /// A switch that's off.
    static let track = token(light: (0.8, 0.006, 286), dark: (0.42, 0.006, 286), strong: ((0.58, 0.006, 286), (0.58, 0.006, 286)))
    static let axes = [Color(.sRGB, red: 0.937, green: 0.267, blue: 0.267), Color(.sRGB, red: 0.133, green: 0.7, blue: 0.369), Color(.sRGB, red: 0.231, green: 0.51, blue: 0.965)]

    /// `strong` is for Increase Contrast in System Settings.
    private static func token(light: (Double, Double, Double), dark: (Double, Double, Double), strong: (light: (Double, Double, Double), dark: (Double, Double, Double))? = nil) -> Color {
        let l = oklch(light), d = oklch(dark), sl = oklch(strong?.light ?? light), sd = oklch(strong?.dark ?? dark)
        return Color(nsColor: NSColor(name: nil) {
            switch $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: pretendContrast ? sd : d
            case .accessibilityHighContrastAqua?: sl
            case .accessibilityHighContrastDarkAqua?: sd
            default: pretendContrast ? sl : l
            }
        })
    }
    #if CHECKS
    /// As if Increase Contrast was on.
    static let pretendContrast = CommandLine.arguments.contains("--contrast")
    #else
    private static let pretendContrast = false
    #endif
    /// Lightness, strength, hue: steps that look even, unlike red, green and blue.
    private static func oklch(_ c: (Double, Double, Double)) -> NSColor {
        let a = c.1 * cos(c.2 * .pi / 180), b = c.1 * sin(c.2 * .pi / 180)
        let l = pow(c.0 + 0.3963377774 * a + 0.2158037573 * b, 3), m = pow(c.0 - 0.1055613458 * a - 0.0638541728 * b, 3), s = pow(c.0 - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gamma(_ v: Double) -> Double { let v = max(0, min(1, v)); return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return NSColor(srgbRed: gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), green: gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s), blue: gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: 1)
    }
}

extension Animation { static let snappy = Animation.timingCurve(0.2, 0.9, 0.3, 1, duration: 0.14) }

/// Draws one of the icons from Icons.swift.
struct IconView: View {
    var icon: Icon, size: CGFloat = 16
    init(_ icon: Icon, size: CGFloat = 16) { self.icon = icon; self.size = size }
    var body: some View {
        IconShape(icon: icon).stroke(style: StrokeStyle(lineWidth: 2 * size / 24, lineCap: .round, lineJoin: .round)).frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct IconShape: Shape {
    var icon: Icon
    nonisolated func path(in r: CGRect) -> Path { Self.parse(icon.rawValue).applying(CGAffineTransform(scaleX: r.width / 24, y: r.height / 24)) }

    /// Only M, L, C and Z, as tools/make-icons.mjs writes them.
    nonisolated static func parse(_ s: String) -> Path {
        var p = Path(), command: Character = "M", text = ""
        func run() {
            let n = text.split(separator: " ").compactMap { Double($0) }
            switch command {
            case "M" where n.count == 2: p.move(to: CGPoint(x: n[0], y: n[1]))
            case "L" where n.count == 2: p.addLine(to: CGPoint(x: n[0], y: n[1]))
            case "C" where n.count == 6: p.addCurve(to: CGPoint(x: n[4], y: n[5]), control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3]))
            case "Z": p.closeSubpath()
            default: break
            }
            text = ""
        }
        for c in s { if c.isLetter { if !text.isEmpty || command == "Z" { run() }; command = c } else { text.append(c) } }
        run()
        return p
    }
}

/// Printed layers, the newest one still going down.
struct Logo: View {
    var body: some View {
        Canvas { c, size in
            let s = size.width / 64
            c.scaleBy(x: s, y: s)
            c.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerRadius: 15, style: .continuous),
                   with: .linearGradient(Gradient(colors: [Color(.sRGB, red: 1, green: 0.56, blue: 0.25), Color(.sRGB, red: 0.89, green: 0.33, blue: 0.04)]), startPoint: .zero, endPoint: CGPoint(x: 64, y: 64)))
            for (x, y, w, a) in [(12.0, 44.5, 40.0, 1.0), (15, 35, 34, 0.92), (18, 25.5, 28, 0.84), (21, 16, 13, 0.76)] {
                c.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: 6.6), cornerRadius: 3.3), with: .color(.white.opacity(a)))
            }
            c.fill(Path(ellipseIn: CGRect(x: 37.5, y: 16, width: 6.6, height: 6.6)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}
