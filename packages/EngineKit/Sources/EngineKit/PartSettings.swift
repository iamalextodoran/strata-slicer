import Foundation

// A material's and a printer's numbers, described the same way as the print settings, so the app and the AI tools can show and change
// them without knowing each one.

extension Material {
    private static func item(_ id: String, _ label: String, _ group: Setting.Group, _ kind: Setting.Kind, _ standard: Double, _ help: String) -> Setting {
        Setting(id: id, label: label, group: group, kind: kind, standard: .number(standard), help: help)
    }
    public static let settings: [Setting] = [
        item("temp", "Nozzle", .material, .number(0...500, unit: "°C"), 205, "Temperature after the first layer."),
        item("firstLayerTemp", "Nozzle, first layer", .material, .number(0...500, unit: "°C"), 210, "A little hotter helps it stick."),
        item("bedTemp", "Bed", .material, .number(0...200, unit: "°C"), 60, "Temperature after the first layer."),
        item("firstLayerBedTemp", "Bed, first layer", .material, .number(0...200, unit: "°C"), 65, "A little hotter helps it stick."),
        item("flow", "Flow", .material, .number(0.1...3, unit: "×"), 1, "1 is exactly what's calculated. 0.97 pushes out 3 % less."),
        item("maxFlow", "Most the hotend melts", .material, .number(0.1...200, unit: "mm³/s"), 10, "Printing slows down where it would need more than this."),
        item("chamberTemp", "Chamber", .material, .number(0...100, unit: "°C"), 0, "Warm air around the print, for ABS and ASA. Only printers with a chamber heater; 0 is off."),
        item("retraction", "Retraction", .material, .number(0...20, unit: "mm"), 0, "How much of this filament is pulled back before a travel. 0 is what the printer says."),
        item("pressureAdvance", "Pressure advance", .material, .number(0...2, unit: ""), 0, "Sharper corners: less plastic just before one, more after. The printer's firmware has to know it. 0 leaves what the printer has."),
        item("density", "Density", .material, .number(0.1...25, unit: "g/cm³"), 1.24, "For the weight and cost."),
        item("fan", "Fan", .cooling, .number(0...100, unit: "%"), 100, "Cools what was just printed."),
        item("bridgeFan", "Fan for bridges", .cooling, .number(0...100, unit: "%"), 100, "For lines across open air."),
        item("fanOffLayers", "Layers without fan", .cooling, .whole(0...1000), 1, "The first layers stick better without it."),
        item("minLayerTime", "Shortest layer time", .cooling, .number(0...1000, unit: "s"), 10, "Small layers print slower, so they have time to harden."),
        item("minSpeed", "Slowest speed", .cooling, .number(0.1...500, unit: "mm/s"), 10, "Never slows down below this."),
    ]
    private static let paths: [String: WritableKeyPath<Material, Double> & Sendable] = [
        "temp": \.temp, "firstLayerTemp": \.firstLayerTemp, "bedTemp": \.bedTemp, "firstLayerBedTemp": \.firstLayerBedTemp, "flow": \.flow, "maxFlow": \.maxFlow,
        "density": \.density, "chamberTemp": \.chamberNumber, "retraction": \.retractionNumber, "pressureAdvance": \.advanceNumber, "fan": \.fan, "bridgeFan": \.bridgeFan, "fanOffLayers": \.fanOffLayersNumber, "minLayerTime": \.minLayerTime, "minSpeed": \.minSpeed,
    ]
    private var chamberNumber: Double { get { chamberTemp ?? 0 } set { chamberTemp = newValue > 0 ? min(100, newValue) : nil } }
    private var retractionNumber: Double { get { retraction ?? 0 } set { retraction = newValue > 0 ? min(20, newValue) : nil } }
    private var advanceNumber: Double { get { pressureAdvance ?? 0 } set { pressureAdvance = newValue > 0 ? min(2, newValue) : nil } }
    private var fanOffLayersNumber: Double { get { Double(fanOffLayers) } set { fanOffLayers = Int(max(0, min(1000, newValue))) } }

    /// nil for a name that doesn't exist.
    public subscript(id: String) -> Double? {
        get { Self.paths[id].map { self[keyPath: $0] } }
        set { if let path = Self.paths[id], let newValue { self[keyPath: path] = newValue } }
    }
}

extension Printer {
    private static func mm(_ id: String, _ label: String, _ range: ClosedRange<Double>, _ standard: Double, _ help: String, unit: String = "mm") -> Setting {
        Setting(id: id, label: label, group: .printer, kind: .number(range, unit: unit), standard: .number(standard), help: help)
    }
    public static let settings: [Setting] = [
        mm("width", "Bed width", 10...2000, 220, "Left to right."),
        mm("depth", "Bed depth", 10...2000, 220, "Front to back."),
        mm("height", "Print height", 10...2000, 180, "The highest it can print."),
        mm("nozzle", "Nozzle size", 0.1...2, 0.4, "The hole the plastic comes out of."),
        mm("filamentDiameter", "Filament", 1...4, 1.75, "1.75 for nearly every printer."),
        mm("maxNozzleTemp", "Hottest nozzle", 100...500, 260, "Strata never asks for more.", unit: "°C"),
        mm("maxBedTemp", "Hottest bed", 0...200, 100, "Strata never asks for more.", unit: "°C"),
        mm("maxChamberTemp", "Hottest chamber", 0...100, 0, "0 if it has no chamber heater. Strata never asks for more.", unit: "°C"),
        mm("retraction", "Retraction", 0...20, 5, "How much filament is pulled back before a travel."),
        mm("retractionSpeed", "Retraction speed", 1...300, 45, "How fast.", unit: "mm/s"),
        mm("retractionMinTravel", "Shortest travel to retract", 0...100, 2, "Shorter travels don't pull back."),
    ]
    private static let paths: [String: WritableKeyPath<Printer, Double> & Sendable] = [
        "width": \.width, "depth": \.depth, "height": \.height, "nozzle": \.nozzle, "filamentDiameter": \.filamentDiameter, "maxNozzleTemp": \.maxNozzleTemp,
        "maxBedTemp": \.maxBedTemp, "maxChamberTemp": \.maxChamberTemp, "retraction": \.retraction, "retractionSpeed": \.retractionSpeed, "retractionMinTravel": \.retractionMinTravel,
    ]
    public subscript(id: String) -> Double? {
        get { Self.paths[id].map { self[keyPath: $0] } }
        set { if let path = Self.paths[id], let newValue { self[keyPath: path] = newValue } }
    }
}
