import Foundation

public enum SettingValue: Sendable, Hashable, Codable, CustomStringConvertible {
    case number(Double)
    case toggle(Bool)
    case choice(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .toggle(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else { self = .choice(try c.decode(String.self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let v): try c.encode(v)
        case .toggle(let v): try c.encode(v)
        case .choice(let v): try c.encode(v)
        }
    }
    public var description: String {
        switch self {
        case .number(let v): v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(v)
        case .toggle(let v): v ? "true" : "false"
        case .choice(let v): v
        }
    }
}

/// One print setting. This list is what the app, the AI tools and the command line all show, in Strata's names and units.
public struct Setting: Sendable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case number(ClosedRange<Double>, unit: String)
        case whole(ClosedRange<Double>)
        case toggle
        case choice([String])
    }
    public enum Group: String, Sendable, CaseIterable { case layers, walls, infill, supports, adhesion, material, cooling, speed, acceleration, travel, fit, special, heads, printer }

    public let id: String
    public let label: String
    public let group: Group
    public let kind: Kind
    public let standard: SettingValue
    public let help: String
    /// Shown in Simple mode.
    public var simple = false
    /// Can be different in a range of layers.
    public var perLayer = false
    /// Can be different for one model. Not what's done once for the whole print, like travel, the first layer or the skirt.
    public var perModel: Bool { group != .acceleration && group != .travel && group != .heads && !Self.wholePrint.contains(id) }
    static let wholePrint: Set<String> = ["firstLayerHeight", "firstLayerLineWidth", "skirtLoops", "skirtDistance", "firstLayerSpeed", "firstLayerInfillSpeed", "travelSpeed", "vase"]

    /// Says what's wrong with a value, or nil if it's fine.
    public func problem(with value: SettingValue) -> String? {
        switch (kind, value) {
        case (.number(let range, let unit), .number(let v)):
            return range.contains(v) ? nil : "\(label) must be \(Self.text(range))\(unit.isEmpty ? "" : " " + unit), not \(value)."
        case (.whole(let range), .number(let v)):
            return range.contains(v) && v == v.rounded() ? nil : "\(label) must be a whole number, \(Self.text(range)), not \(value)."
        case (.toggle, .toggle): return nil
        case (.choice(let all), .choice(let v)): return all.contains(v) ? nil : "\(label) must be one of \(all.joined(separator: ", ")), not \(v)."
        case (.toggle, _): return "\(label) must be true or false, not \(value)."
        case (.choice(let all), _): return "\(label) must be one of \(all.joined(separator: ", ")), not \(value)."
        default: return "\(label) must be a number, not \(value)."
        }
    }
    private static func text(_ r: ClosedRange<Double>) -> String { "\(SettingValue.number(r.lowerBound)) to \(SettingValue.number(r.upperBound))" }

    /// Reads what someone typed, like `0.2`, `15%`, `on` or `gyroid`.
    public func parse(_ text: String) -> SettingValue? {
        let t = text.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .number, .whole:
            let number = t.hasSuffix("%") ? String(t.dropLast()) : t
            return Double(number).flatMap { $0.isFinite ? .number($0) : nil }
        case .toggle:
            return ["true": true, "on": true, "yes": true, "1": true, "false": false, "off": false, "no": false, "0": false][t.lowercased()].map { .toggle($0) }
        case .choice(let all):
            return all.first { $0.lowercased() == t.lowercased() }.map { .choice($0) }
        }
    }

    public static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}

/// Print settings. Holds only what was changed; everything else has its standard value.
public struct PrintSettings: Sendable, Equatable, Codable {
    public private(set) var changed: [String: SettingValue]

    public init(_ changed: [String: SettingValue] = [:]) { self.changed = changed }

    public init(from decoder: Decoder) throws { changed = try decoder.singleValueContainer().decode([String: SettingValue].self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(changed)
    }

    /// nil for a name that doesn't exist.
    public subscript(id: String) -> SettingValue? {
        get { changed[id] ?? Setting.byID[id]?.standard }
        set { changed[id] = newValue }
    }
    public func number(_ id: String) -> Double { if case .number(let v)? = self[id] { v } else { preconditionFailure("\(id) isn't a number setting") } }
    public func isOn(_ id: String) -> Bool { if case .toggle(let v)? = self[id] { v } else { preconditionFailure("\(id) isn't an on/off setting") } }
    public func choice(_ id: String) -> String { if case .choice(let v)? = self[id] { v } else { preconditionFailure("\(id) isn't a choice setting") } }

    /// These settings with others on top.
    public func merging(_ other: PrintSettings) -> PrintSettings { PrintSettings(changed.merging(other.changed) { $1 }) }

    /// Every setting with its value, for handing to an engine.
    public var complete: [String: SettingValue] {
        Dictionary(uniqueKeysWithValues: Setting.all.map { ($0.id, $0.standard) }).merging(changed) { $1 }
    }

    public var problems: [String] {
        changed.sorted { $0.key < $1.key }.compactMap { id, value in
            guard let setting = Setting.byID[id] else { return "There's no setting called \(id)." }
            return setting.problem(with: value)
        }
    }
}
