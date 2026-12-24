import Foundation

/// Everything an engine needs to make G-code.
public struct SliceJob: Sendable, Identifiable {
    public var id: UUID
    public var objects: [PrintObject]
    public var printer: Printer
    /// One for each head that's loaded, in head order. The first is the main one.
    public var materials: [Material]
    public var settings: PrintSettings
    public var pauses: [Pause]
    /// Where the prime tower stands, its front-left corner on the bed, when more than one head prints.
    public var tower: SIMD2<Double>?
    /// For a temperature test: the nozzle temperature from one height to the next, lowest first. Empty: the material's.
    public var temps: [TempStep] = []
    /// For a retraction test: it grows with the height. nil: the material's or the printer's.
    public var retractionRamp: RetractionRamp?
    /// For a pressure advance test: the value from one height to the next, lowest first. Empty: the material's.
    public var advanceSteps: [AdvanceStep] = []

    /// The first head's material.
    public var material: Material {
        get { materials[0] }
        set { materials[0] = newValue }
    }

    public init(id: UUID = UUID(), objects: [PrintObject], printer: Printer, material: Material, more: [Material] = [], settings: PrintSettings = .init(),
                pauses: [Pause] = [], tower: SIMD2<Double>? = nil) {
        self.id = id; self.objects = objects; self.printer = printer; self.materials = [material] + more
        self.settings = settings; self.pauses = pauses; self.tower = tower
    }

    /// The heads something prints with, counting from 0.
    public var headsUsed: Set<Int> {
        var used: Set<Int> = []
        for o in objects {
            used.insert(o.head)
            if let paint = o.paint { for v in Set(paint) where v > 0 { used.insert(Int(v) - 1) } }
        }
        let supports = objects.contains { settings.merging($0.settings).isOn("supports") || $0.asksForSupports }
        if supports { for id in ["supportHead", "supportRoofHead"] where settings.number(id) > 0 { used.insert(Int(settings.number(id)) - 1) } }
        return used
    }
}

/// The first head's nozzle temperature for the layers up to this height, from where the step before it ends.
public struct TempStep: Sendable, Equatable, Codable {
    public var upTo: Double
    public var temp: Double
    public init(upTo: Double, temp: Double) { self.upTo = upTo; self.temp = temp }
}

/// The first head's pressure advance for the layers up to this height, from where the step before it ends.
public struct AdvanceStep: Sendable, Equatable, Codable {
    public var upTo: Double
    public var advance: Double
    public init(upTo: Double, advance: Double) { self.upTo = upTo; self.advance = advance }
}

/// `start` at the bed, and `perMM` more after each whole millimeter, counted from 0.4 mm up.
public struct RetractionRamp: Sendable, Equatable, Codable {
    public var start: Double
    public var perMM: Double
    public init(start: Double, perMM: Double) { self.start = start; self.perMM = perMM }
    public func length(at z: Double) -> Double { start + max(0, z - 0.4 + 1e-6).rounded(.down) * perMM }
}

public struct PrintObject: Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var mesh: Mesh
    public var placement: Placement
    /// No supports where these are.
    public var supportBlockers: [PlacedMesh]
    /// Supports where these are, even with supports off: then only there.
    public var supportEnforcers: [PlacedMesh]
    public var layerRanges: [LayerRange]
    /// Only what's different for this model. Its layer ranges go on top.
    public var settings: PrintSettings
    /// The head it prints with, counting from 0.
    public var head: Int
    /// Painted triangles, one byte for each: 0 for the model's own head, otherwise the head counting from 1.
    public var paint: [UInt8]?
    /// Where the seam goes, one byte for each triangle: 1 here, 2 not here, 0 wherever it fits.
    public var seam: [UInt8]?
    /// Where supports grow, one byte for each triangle: 1 here, even with supports off, 2 not here, 0 where they're needed.
    public var supportPaint: [UInt8]?
    /// Whether something asks for supports even if they're off.
    public var asksForSupports: Bool { !supportEnforcers.isEmpty || supportPaint?.contains(1) == true }

    public init(id: UUID = UUID(), name: String, mesh: Mesh, placement: Placement = .init(), supportBlockers: [PlacedMesh] = [], supportEnforcers: [PlacedMesh] = [],
                layerRanges: [LayerRange] = [], settings: PrintSettings = .init(), head: Int = 0, paint: [UInt8]? = nil,
                seam: [UInt8]? = nil, supportPaint: [UInt8]? = nil) {
        self.id = id; self.name = name; self.mesh = mesh; self.placement = placement
        self.supportBlockers = supportBlockers; self.supportEnforcers = supportEnforcers; self.layerRanges = layerRanges; self.settings = settings
        self.head = head; self.paint = paint; self.seam = seam; self.supportPaint = supportPaint
    }
}

public struct PlacedMesh: Sendable {
    public var mesh: Mesh
    /// On the bed, not relative to the object.
    public var placement: Placement
    public init(mesh: Mesh, placement: Placement) { self.mesh = mesh; self.placement = placement }
}

/// Different settings between two heights.
public struct LayerRange: Sendable, Equatable, Codable {
    public var from: Double
    public var to: Double
    public var settings: PrintSettings
    public init(from: Double, to: Double, settings: PrintSettings) { self.from = from; self.to = to; self.settings = settings }
}

/// Stops the print before the first layer that reaches above this height, with the printer's pause or filament G-code.
public struct Pause: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// Waits, to drop in a nut or a magnet.
        case pause
        /// Waits for other filament, for another color.
        case filament
    }
    public var z: Double
    public var kind: Kind
    /// Shown on the printer's screen, with M117.
    public var message: String
    public init(z: Double, kind: Kind = .pause, message: String = "") { self.z = z; self.kind = kind; self.message = message }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        z = try c.decode(Double.self, forKey: .z)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .pause
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

public struct Printer: Sendable, Equatable, Codable {
    public var name: String
    public var width: Double
    public var depth: Double
    public var height: Double
    public var nozzle: Double
    public var filamentDiameter: Double
    public var maxNozzleTemp: Double
    public var maxBedTemp: Double
    public var retraction: Double
    public var retractionSpeed: Double
    /// Travels shorter than this don't retract.
    public var retractionMinTravel: Double
    public var limits: MotionLimits
    /// Blocks of G-code. May use `{temp}`, `{bed_temp}`, `{first_layer_temp}`, `{first_layer_bed_temp}`, and between layers
    /// also `{layer}`, `{layers}` and `{z}`. The end may use `{end_z}`: 10 mm above the print, or as high as the printer goes.
    public var startGcode: [String]
    public var endGcode: [String]
    public var layerGcode: [String]
    public var pauseGcode: [String]
    /// For a filament change.
    public var filamentGcode: [String]
    /// How far past the printable area the nozzle can go, in mm, for purge lines at the edge. 0 for most printers.
    public var beyondBed: Double = 0
    /// Its firmware homes before every print, so its G-code doesn't have to.
    public var homesItself = false
    /// Nobody has told us of a finished print on a real one yet.
    public var untested = false
    /// Separate nozzles, each with its own filament. A tool changer has several; most printers have one.
    public var heads: Int = 1
    /// The nozzle sizes of the heads after the first. Where one is missing, it's the first one's.
    public var moreNozzles: [Double] = []
    /// The nozzle size of a head, from 0.
    public func nozzle(head i: Int) -> Double { i > 0 && i <= moreNozzles.count ? moreNozzles[i - 1] : nozzle }
    public var nozzles: [Double] {
        get { (0..<max(1, heads)).map(nozzle(head:)) }
        set { nozzle = newValue.first ?? nozzle; heads = max(1, newValue.count); moreNozzles = newValue.dropFirst().contains { $0 != nozzle } ? Array(newValue.dropFirst()) : [] }
    }
    /// Runs before switching heads, with `{tool}` (the next head, from 0) and `{previous_tool}`. Empty: just `T` and the head.
    public var headGcode: [String] = []
    /// A head that waits cools down this many °C, and starts heating again `reheatTime` seconds before it's needed.
    public var standbyCooling: Double = 0
    public var reheatTime: Double = 0
    /// The hottest its chamber heater can make the air inside, in °C. 0: it has none.
    public var maxChamberTemp: Double = 0
    /// How its firmware is told the pressure advance, with `{advance}` for the value. Empty: it can't be. nil: nobody said.
    public var advanceGcode: String?
    public var takesAdvance: Bool { advanceGcode?.contains("{advance}") == true }

    /// What the printer's firmware allows. Used to work out the print time.
    public struct MotionLimits: Sendable, Equatable, Codable {
        /// x, y, z, filament
        public var speed: [Double]
        public var acceleration: [Double]
        public var jerk: [Double]
        public init(speed: [Double], acceleration: [Double], jerk: [Double]) { self.speed = speed; self.acceleration = acceleration; self.jerk = jerk }
    }

    /// What the print really gets when a setting asks for more than the printer allows, or nil when it gets what it asks for.
    /// Engines hold every acceleration to the slower of x and y.
    public func limit(on id: String, _ value: SettingValue) -> Double? {
        guard Setting.byID[id]?.group == .acceleration, case .number(let v) = value, let most = limits.acceleration.prefix(2).min(), v > most else { return nil }
        return most
    }

    public init(name: String, width: Double, depth: Double, height: Double, nozzle: Double, filamentDiameter: Double, maxNozzleTemp: Double, maxBedTemp: Double,
                retraction: Double, retractionSpeed: Double, retractionMinTravel: Double, limits: MotionLimits,
                startGcode: [String], endGcode: [String], layerGcode: [String] = [], pauseGcode: [String], filamentGcode: [String] = ["M600"]) {
        self.name = name; self.width = width; self.depth = depth; self.height = height; self.nozzle = nozzle
        self.filamentDiameter = filamentDiameter; self.maxNozzleTemp = maxNozzleTemp; self.maxBedTemp = maxBedTemp
        self.retraction = retraction; self.retractionSpeed = retractionSpeed; self.retractionMinTravel = retractionMinTravel; self.limits = limits
        self.startGcode = startGcode; self.endGcode = endGcode; self.layerGcode = layerGcode; self.pauseGcode = pauseGcode; self.filamentGcode = filamentGcode
    }

    private enum CodingKeys: String, CodingKey {
        case name, width, depth, height, nozzle, filamentDiameter, maxNozzleTemp, maxBedTemp, retraction, retractionSpeed, retractionMinTravel, limits
        case startGcode, endGcode, layerGcode, pauseGcode, filamentGcode, beyondBed, heads, headGcode, standbyCooling, reheatTime, maxChamberTemp, advanceGcode, moreNozzles, homesItself, untested
    }
    /// Printers saved before there was a filament change get M600.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys) throws -> Double { try c.decode(Double.self, forKey: k) }
        self.init(name: try c.decode(String.self, forKey: .name), width: try n(.width), depth: try n(.depth), height: try n(.height), nozzle: try n(.nozzle),
                  filamentDiameter: try n(.filamentDiameter), maxNozzleTemp: try n(.maxNozzleTemp), maxBedTemp: try n(.maxBedTemp), retraction: try n(.retraction),
                  retractionSpeed: try n(.retractionSpeed), retractionMinTravel: try n(.retractionMinTravel), limits: try c.decode(MotionLimits.self, forKey: .limits),
                  startGcode: try c.decode([String].self, forKey: .startGcode), endGcode: try c.decode([String].self, forKey: .endGcode),
                  layerGcode: try c.decodeIfPresent([String].self, forKey: .layerGcode) ?? [], pauseGcode: try c.decode([String].self, forKey: .pauseGcode),
                  filamentGcode: try c.decodeIfPresent([String].self, forKey: .filamentGcode) ?? ["M600"])
        beyondBed = try c.decodeIfPresent(Double.self, forKey: .beyondBed) ?? 0
        homesItself = try c.decodeIfPresent(Bool.self, forKey: .homesItself) ?? false
        untested = try c.decodeIfPresent(Bool.self, forKey: .untested) ?? false
        heads = try c.decodeIfPresent(Int.self, forKey: .heads) ?? 1
        moreNozzles = try c.decodeIfPresent([Double].self, forKey: .moreNozzles) ?? []
        headGcode = try c.decodeIfPresent([String].self, forKey: .headGcode) ?? []
        standbyCooling = try c.decodeIfPresent(Double.self, forKey: .standbyCooling) ?? 0
        reheatTime = try c.decodeIfPresent(Double.self, forKey: .reheatTime) ?? 0
        maxChamberTemp = try c.decodeIfPresent(Double.self, forKey: .maxChamberTemp) ?? 0
        advanceGcode = try c.decodeIfPresent(String.self, forKey: .advanceGcode)
    }
}

public struct Material: Sendable, Equatable, Codable {
    public var name: String
    /// PLA, PETG, TPU …
    public var type: String
    public var temp: Double
    public var firstLayerTemp: Double
    public var bedTemp: Double
    public var firstLayerBedTemp: Double
    /// Percent.
    public var fan: Double
    public var bridgeFan: Double
    /// The fan stays off for this many layers.
    public var fanOffLayers: Int
    /// Slows down so a layer takes at least this many seconds.
    public var minLayerTime: Double
    /// … but never below this speed.
    public var minSpeed: Double
    /// 1 is exactly what the engine calculates.
    public var flow: Double
    /// The most plastic the hotend can melt, mm³/s.
    public var maxFlow: Double
    /// g/cm³
    public var density: Double
    /// Like #F97316. What the preview and the engine show it as.
    public var color: String?
    /// How warm the air in a closed, heated printer should be, in °C, for filaments that warp, like ABS. nil: no heating.
    public var chamberTemp: Double?
    /// How much of this filament is pulled back before a travel, in mm. nil: as much as the printer says.
    public var retraction: Double?
    /// Pushes harder when speeding up and less before slowing down, so corners stay sharp. nil: whatever the printer has.
    public var pressureAdvance: Double?

    public init(name: String, type: String, temp: Double, firstLayerTemp: Double, bedTemp: Double, firstLayerBedTemp: Double, fan: Double = 100, bridgeFan: Double = 100,
                fanOffLayers: Int = 1, minLayerTime: Double = 10, minSpeed: Double = 10, flow: Double = 1, maxFlow: Double = 10, density: Double = 1.24, color: String? = nil) {
        self.name = name; self.type = type; self.temp = temp; self.firstLayerTemp = firstLayerTemp; self.bedTemp = bedTemp
        self.firstLayerBedTemp = firstLayerBedTemp; self.fan = fan; self.bridgeFan = bridgeFan; self.fanOffLayers = fanOffLayers
        self.minLayerTime = minLayerTime; self.minSpeed = minSpeed; self.flow = flow; self.maxFlow = maxFlow; self.density = density; self.color = color
    }

    /// Grams in this much filament.
    public func weight(ofLength mm: Double, diameter: Double) -> Double { mm * .pi * diameter * diameter / 4 / 1000 * density }
}
