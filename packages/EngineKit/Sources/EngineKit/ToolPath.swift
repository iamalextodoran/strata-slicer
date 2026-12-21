import Foundation

/// What a line is for. The numbers are part of the engine protocol and the preview's shader: only add, never renumber.
public enum Feature: UInt8, Sendable, Codable, CaseIterable {
    case travel = 0, outerWall, innerWall, infill, solidInfill, topSurface, bottomSurface, bridge, support, supportInterface
    case skirtBrim, overhangWall, ironing, gapFill, other
}

/// One stop of the nozzle, 24 bytes. The preview draws these as they are.
public struct PathPoint: Sendable, Equatable {
    public var x: Float, y: Float, z: Float
    /// Line width and height in thousandths of a millimeter.
    public var width: UInt16, height: UInt16
    public var feature: UInt8
    public var flags: UInt8
    public var tool: UInt8
    /// Fan, 0 to 100 %.
    public var fan: UInt8
    /// Tenths of a mm/s.
    public var speed: UInt16
    /// Hundredths of a mm³/s.
    public var flow: UInt16

    /// Plastic is laid from the previous point to this one.
    public static let extrudes: UInt8 = 1
    /// Filament is pulled back here.
    public static let retracts: UInt8 = 2
    /// A wall loop starts here.
    public static let seam: UInt8 = 4
    /// The print pauses here.
    public static let pause: UInt8 = 8

    public init(x: Float, y: Float, z: Float, width: UInt16 = 0, height: UInt16 = 0, feature: Feature = .travel, flags: UInt8 = 0,
                tool: UInt8 = 0, fan: UInt8 = 0, speed: UInt16 = 0, flow: UInt16 = 0) {
        self.x = x; self.y = y; self.z = z; self.width = width; self.height = height; self.feature = feature.rawValue
        self.flags = flags; self.tool = tool; self.fan = fan; self.speed = speed; self.flow = flow
    }
    public var extrudes: Bool { flags & Self.extrudes != 0 }
}

public struct Layer: Sendable, Equatable, Codable {
    /// Top of the layer.
    public var z: Double
    public var height: Double
    /// This layer's part of the toolpath.
    public var firstPoint: Int
    public var pointCount: Int
    /// Seconds.
    public var time: Double

    public init(z: Double, height: Double, firstPoint: Int, pointCount: Int, time: Double) {
        self.z = z; self.height = height; self.firstPoint = firstPoint; self.pointCount = pointCount; self.time = time
    }
}

/// Every point of a print. Lives in memory shared with the engine, so a 3-million-point print arrives without being copied.
public final class ToolPath: Sendable {
    public let memory: SharedMemory
    public let count: Int

    public init(memory: SharedMemory, count: Int) {
        precondition(memory.byteCount >= count * MemoryLayout<PathPoint>.stride)
        self.memory = memory
        self.count = count
    }

    public func withPoints<T>(_ body: (UnsafeBufferPointer<PathPoint>) throws -> T) rethrows -> T {
        try body(UnsafeBufferPointer(start: memory.pointer.assumingMemoryBound(to: PathPoint.self), count: count))
    }
}

/// A finished G-code file in a temporary folder. It's deleted when nothing uses it anymore, so save a copy to keep it.
public final class GCodeFile: Sendable {
    public let url: URL
    public init(temporary url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }

    public func save(to destination: URL) throws {
        let part = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8))")
        do { try FileManager.default.copyItem(at: url, to: part) }        // a half-written file never carries the real name
        catch {
            let folder = destination.deletingLastPathComponent().path
            throw EngineError.failed(FileManager.default.fileExists(atPath: folder) ? "Couldn't write \(destination.lastPathComponent): \(error.localizedDescription)" : "There's no folder \(folder).")
        }
        if rename(part.path, destination.path) != 0 {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: part)
            throw EngineError.failed("Couldn't write \(destination.lastPathComponent): \(reason)")
        }
    }
}

/// What the preview's colors mean.
public enum PathColor: String, Sendable, Codable, CaseIterable {
    case type, speed, flow, fan, layerTime = "layer_time"
    /// The filament each line is printed with.
    case filament
}

extension Feature {
    public var title: String {
        switch self {
        case .travel: "Travel"; case .outerWall: "Outer walls"; case .innerWall: "Inner walls"; case .infill: "Infill"; case .solidInfill: "Solid infill"
        case .topSurface: "Top surface"; case .bottomSurface: "Bottom surface"; case .bridge: "Bridges"; case .support: "Supports"; case .supportInterface: "Support roof"
        case .skirtBrim: "Skirt and brim"; case .overhangWall: "Overhangs"; case .ironing: "Ironing"; case .gapFill: "Gap fill"; case .other: "Other"
        }
    }
    /// Its color in the preview, and the word for it.
    public var color: (hex: UInt32, name: String) {
        switch self {
        case .travel: (0x94A3B8, "gray"); case .outerWall: (0xF97316, "orange"); case .innerWall: (0xFACC15, "yellow"); case .infill: (0xB83A4B, "dark red"); case .solidInfill: (0x8B5CF6, "purple")
        case .topSurface: (0xEF4444, "red"); case .bottomSurface: (0x3B82F6, "blue"); case .bridge: (0x60A5FA, "light blue"); case .support: (0x22C55E, "green"); case .supportInterface: (0x15803D, "dark green")
        case .skirtBrim: (0x14B8A6, "teal"); case .overhangWall: (0x1D4ED8, "dark blue"); case .ironing: (0xF9A8D4, "pink"); case .gapFill: (0xE5E7EB, "white"); case .other: (0x9CA3AF, "gray")
        }
    }
}
