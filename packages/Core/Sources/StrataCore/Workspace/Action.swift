import Foundation

/// Everything that can be done to models. The buttons, the menus and the AI all use these, so none of them can do something the others can't.
public enum Action: Sendable, Equatable {
    /// To this spot: the middle of their box, and the height of the lowest point. nil stays as it is.
    case move(x: Double?, y: Double?, z: Double?)
    case moveBy(x: Double, y: Double, z: Double)
    case turn(Axis, degrees: Double)
    /// Turns the side that faces this way down onto the bed.
    case layFlat(facing: SIMD3<Double>)
    /// 1 is the size in the file. nil stays as it is.
    case scale(x: Double?, y: Double?, z: Double?)
    /// In mm. With `proportional`, the sides that are nil follow along.
    case resize(x: Double?, y: Double?, z: Double?, proportional: Bool)
    case mirror(Axis)
    case resetRotation
    case resetScale
    case center
    case dropToBed
    case arrange
    case duplicate(count: Int)
    case remove

    public enum Kind: String, CaseIterable, Sendable {
        case move, moveBy = "move_by", turn, layFlat = "lay_flat", scale, resize, mirror, resetRotation = "reset_rotation", resetScale = "reset_scale"
        case center, dropToBed = "drop_to_bed", arrange, duplicate, remove

        /// For the menus and "Undo …".
        public var title: String {
            switch self {
            case .move, .moveBy: "Move"
            case .turn: "Rotate"
            case .layFlat: "Lay Flat"
            case .scale: "Scale"
            case .resize: "Resize"
            case .mirror: "Mirror"
            case .resetRotation: "Reset Rotation"
            case .resetScale: "Reset Scale"
            case .center: "Center on Bed"
            case .dropToBed: "Drop to Bed"
            case .arrange: "Arrange"
            case .duplicate: "Duplicate"
            case .remove: "Delete"
            }
        }
    }

    public var kind: Kind {
        switch self {
        case .move: .move
        case .moveBy: .moveBy
        case .turn: .turn
        case .layFlat: .layFlat
        case .scale: .scale
        case .resize: .resize
        case .mirror: .mirror
        case .resetRotation: .resetRotation
        case .resetScale: .resetScale
        case .center: .center
        case .dropToBed: .dropToBed
        case .arrange: .arrange
        case .duplicate: .duplicate
        case .remove: .remove
        }
    }
}

/// Something that can't be done, said so that a person and an AI both know what to do next.
public struct Refusal: Error, LocalizedError, Equatable {
    public var errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}
