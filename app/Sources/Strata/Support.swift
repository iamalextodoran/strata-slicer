import AppKit
import Render
import StrataCore
import UniformTypeIdentifiers

enum FileKinds {
    static let types = ModelFile.kinds.compactMap { UTType(filenameExtension: $0) }
    /// What Open takes: models, and also G-code to look at and profiles.
    static let openable = types + (ReadGCode.kinds + [ProfileFile.ending]).compactMap { UTType(filenameExtension: $0) }
    static func accepts(_ u: URL) -> Bool { let k = u.pathExtension.lowercased(); return ModelFile.kinds.contains(k) || ReadGCode.kinds.contains(k) || k == ProfileFile.ending }
}

enum PNG {
    /// From blue, green, red, alpha, as the renderer gives them.
    static func image(_ pixels: Data, _ width: Int, _ height: Int) -> CGImage? {
        guard let d = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: d, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    static func encode(_ pixels: Data, _ width: Int, _ height: Int) -> Data? { image(pixels, width, height).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } }
}

extension Action.Kind {
    /// Where its button is. A new action doesn't compile until it has one, so an AI never gets something the user can't do.
    enum Place { case panel(Tool), menu(key: String, variants: [(title: String, action: Action)]) }
    var place: Place {
        switch self {
        case .move, .moveBy: .panel(.move)
        case .turn: .panel(.rotate)
        case .scale, .resize: .panel(.scale)
        case .layFlat: .panel(.layFlat)
        case .center: .menu(key: "", variants: [(title, .center)])
        case .dropToBed: .menu(key: "", variants: [(title, .dropToBed)])
        case .arrange: .menu(key: "", variants: [(title, .arrange)])
        case .duplicate: .menu(key: "d", variants: [(title, .duplicate(count: 1))])
        case .mirror: .menu(key: "", variants: Axis.allCases.map { ("Mirror \($0.name.uppercased())", .mirror($0)) })
        case .resetRotation: .menu(key: "", variants: [(title, .resetRotation)])
        case .resetScale: .menu(key: "", variants: [(title, .resetScale)])
        case .remove: .menu(key: "\u{8}", variants: [(title, .remove)])
        }
    }
}

extension Tool {
    var title: String { switch self { case .move: "Move"; case .rotate: "Rotate"; case .scale: "Scale"; case .layFlat: "Lay Flat"; case .block: "Support Boxes"; case .paint: "Paint"; case .cut: "Cut" } }
    var icon: Icon { switch self { case .move: .move; case .rotate: .rotate; case .scale: .scale; case .layFlat: .layFlat; case .block: .block; case .paint: .brush; case .cut: .slice } }
    var key: String { switch self { case .move: "T"; case .rotate: "R"; case .scale: "S"; case .layFlat: "F"; case .block: "B"; case .paint: "P"; case .cut: "C" } }
}
