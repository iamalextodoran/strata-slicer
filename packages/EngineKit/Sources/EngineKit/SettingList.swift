extension Setting {
    private static func mm(_ id: String, _ label: String, _ group: Group, _ range: ClosedRange<Double>, _ standard: Double, _ help: String, simple: Bool = false, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .number(range, unit: "mm"), standard: .number(standard), help: help, simple: simple, perLayer: perLayer)
    }
    private static func percent(_ id: String, _ label: String, _ group: Group, _ range: ClosedRange<Double>, _ standard: Double, _ help: String, simple: Bool = false, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .number(range, unit: "%"), standard: .number(standard), help: help, simple: simple, perLayer: perLayer)
    }
    private static func degrees(_ id: String, _ label: String, _ group: Group, _ range: ClosedRange<Double>, _ standard: Double, _ help: String, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .number(range, unit: "°"), standard: .number(standard), help: help, perLayer: perLayer)
    }
    private static func speed(_ id: String, _ label: String, _ standard: Double, _ help: String, perLayer: Bool = true) -> Setting {
        Setting(id: id, label: label, group: .speed, kind: .number(1...1000, unit: "mm/s"), standard: .number(standard), help: help, perLayer: perLayer)
    }
    private static func accel(_ id: String, _ label: String, _ standard: Double, _ help: String, least: Double = 50) -> Setting {
        Setting(id: id, label: label, group: .acceleration, kind: .number(least...30000, unit: "mm/s²"), standard: .number(standard), help: help)
    }
    private static func count(_ id: String, _ label: String, _ group: Group, _ range: ClosedRange<Double>, _ standard: Double, _ help: String, simple: Bool = false, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .whole(range), standard: .number(standard), help: help, simple: simple, perLayer: perLayer)
    }
    private static func toggle(_ id: String, _ label: String, _ group: Group, _ standard: Bool, _ help: String, simple: Bool = false, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .toggle, standard: .toggle(standard), help: help, simple: simple, perLayer: perLayer)
    }
    private static func choice(_ id: String, _ label: String, _ group: Group, _ all: [String], _ standard: String, _ help: String, simple: Bool = false, perLayer: Bool = false) -> Setting {
        Setting(id: id, label: label, group: group, kind: .choice(all), standard: .choice(standard), help: help, simple: simple, perLayer: perLayer)
    }

    public static let all: [Setting] = [
        mm("layerHeight", "Layer height", .layers, 0.04...1.2, 0.2, "Thinner looks smoother and takes longer. At most 80 % of the nozzle size.", simple: true, perLayer: true),
        toggle("adaptiveLayers", "Follow the shape", .layers, false, "Thin layers where the model curves or slopes, thick ones where it's straight. Smoother domes without slowing down the whole print. Takes the place of Layer height."),
        mm("adaptiveThinnest", "Thinnest layer", .layers, 0.04...1.2, 0.08, "What it goes down to on gentle slopes."),
        mm("adaptiveThickest", "Thickest layer", .layers, 0.04...1.2, 0.28, "What it goes up to on straight walls. At most 80 % of the nozzle size."),
        percent("adaptiveDetail", "Smoothness", .layers, 0...100, 75, "More goes thin sooner: smoother and slower."),
        mm("firstLayerHeight", "First layer height", .layers, 0.05...1.2, 0.2, "A thicker first layer forgives an uneven bed."),
        mm("lineWidth", "Line width", .layers, 0...2, 0, "0 picks it from the nozzle size."),
        mm("firstLayerLineWidth", "First layer line width", .layers, 0...2, 0, "0 picks it from the nozzle size."),

        count("walls", "Walls", .walls, 0...50, 3, "Loops around the outside. The main thing that makes a part strong.", simple: true, perLayer: true),
        choice("wallOrder", "Wall order", .walls, ["innerFirst", "outerFirst", "innerOuterInner"], "innerFirst", "innerFirst handles overhangs best. outerFirst gives more exact sizes."),
        toggle("preciseWall", "Exact outer wall", .walls, true, "Spaces the outer wall so the one behind it doesn't push it out: more exact sizes and smoother sides. Only with the inner walls first."),
        toggle("thinWalls", "Varying line width", .walls, false, "Walls get wider or narrower to fill thin parts and small details exactly. Off keeps every wall the same width."),
        choice("seam", "Seam", .walls, ["aligned", "nearest", "back", "random"], "aligned", "Where each wall loop starts and ends."),
        choice("seamScarf", "Scarf seam", .walls, ["none", "outside", "all"], "none",
               "Slopes the start and end of each loop into each other, so the seam nearly disappears. outside does only the outer wall, all does holes too."),
        toggle("wipeOnLoops", "Wipe inward at the seam", .walls, false, "Moves a little inward before leaving a loop, which hides the seam's blob."),

        count("topLayers", "Top layers", .walls, 0...100, 4, "Solid layers on top.", perLayer: true),
        count("bottomLayers", "Bottom layers", .walls, 0...100, 4, "Solid layers at the bottom.", perLayer: true),
        toggle("oneWallTop", "One wall on top", .walls, false, "Top surfaces get a single loop around them, so more of the top is one even pattern."),
        choice("topPattern", "Top pattern", .walls, ["monotonicLines", "monotonic", "lines", "concentric"], "monotonicLines", "How top surfaces are filled."),
        choice("bottomPattern", "Bottom pattern", .walls, ["monotonic", "monotonicLines", "lines", "concentric"], "monotonic", "How bottom surfaces are filled."),

        percent("infill", "Infill", .infill, 0...100, 15, "How full the inside is.", simple: true, perLayer: true),
        choice("infillPattern", "Infill pattern", .infill,
               ["gyroid", "grid", "lines", "triangles", "triHexagon", "cubic", "adaptiveCubic", "honeycomb", "crossHatch", "lightning", "concentric"],
               "gyroid", "gyroid is equally strong in every direction. lightning uses the least plastic and only holds up the top.", simple: true, perLayer: true),
        degrees("infillAngle", "Infill angle", .infill, 0...360, 45, "Turns the infill.", perLayer: true),
        percent("infillOverlap", "Infill overlap", .infill, 0...100, 15, "How far infill reaches into the walls."),

        toggle("supports", "Supports", .supports, false, "Holds up overhangs while printing. You remove it afterwards.", simple: true),
        choice("supportType", "Support type", .supports, ["tree", "normal"], "tree", "tree uses less plastic and comes off easier. normal holds large flat overhangs better."),
        choice("supportTreeStyle", "Tree style", .supports, ["organic", "slim", "strong", "hybrid"], "organic",
               "organic has round branches that grow together, and suits most prints. slim has thin ones: less plastic under low overhangs, much more under tall ones. strong has thick ones and uses the most. hybrid puts straight columns under large flat overhangs."),
        toggle("supportsBuildPlateOnly", "From the build plate only", .supports, false, "Supports never stand on the model itself.", simple: true),
        degrees("supportAngle", "Support angle", .supports, 1...89, 30, "Surfaces flatter than this get supports. 0 is level, 90 is straight up."),
        mm("supportGap", "Gap on top", .supports, 0...2, 0.2, "Space between a support and the model above it. Bigger comes off easier and looks rougher."),
        mm("supportGapBelow", "Gap below", .supports, 0...2, 0.2, "Space between a support and the model it stands on."),
        mm("supportSideGap", "Gap at the sides", .supports, 0...5, 0.35, "Space between supports and walls."),
        count("supportRoofLayers", "Roof layers", .supports, 0...20, 3, "Dense layers on top of supports, for a smoother underside."),
        count("supportFloorLayers", "Floor layers", .supports, 0...20, 0, "Dense layers where supports stand on the model."),
        mm("supportSpacing", "Support spacing", .supports, 0...20, 2.5, "Space between the lines inside supports."),

        choice("adhesion", "Adhesion", .adhesion, ["none", "skirt", "brim", "raft"], "skirt", "A skirt primes the nozzle. A brim holds down corners and narrow parts. A raft is for a bad bed.", simple: true),
        count("skirtLoops", "Skirt loops", .adhesion, 1...20, 2, "Lines around the print that don't touch it."),
        mm("skirtDistance", "Skirt distance", .adhesion, 0...50, 3, "Space between the skirt and the print."),
        mm("brimWidth", "Brim width", .adhesion, 0.4...50, 5, "How far the brim reaches out."),
        toggle("brimEars", "Only at the corners", .adhesion, false, "Round patches at sharp corners instead of a brim all around: they hold down what lifts first, with less to cut off. Round parts have no corners, so they get none."),
        mm("brimGap", "Brim gap", .adhesion, 0...2, 0, "Space between the brim and the model, so it comes off easier."),
        count("raftLayers", "Raft layers", .adhesion, 1...20, 2, "Layers under the print."),

        speed("outerWallSpeed", "Outer walls", 30, "The visible surface. Slower looks better."),
        speed("innerWallSpeed", "Inner walls", 60, "Walls behind the outer one."),
        speed("infillSpeed", "Infill", 60, "The inside."),
        speed("solidInfillSpeed", "Solid infill", 60, "Solid layers inside."),
        speed("topSpeed", "Top surface", 30, "The last visible layer."),
        speed("bridgeSpeed", "Bridges", 25, "Lines across open air."),
        speed("gapFillSpeed", "Gap fill", 30, "Narrow gaps between walls."),
        speed("supportSpeed", "Supports", 60, "Supports.", perLayer: false),
        speed("supportRoofSpeed", "Support roof", 40, "Dense support layers.", perLayer: false),
        speed("firstLayerSpeed", "First layer walls", 20, "Slow helps it stick.", perLayer: false),
        speed("firstLayerInfillSpeed", "First layer infill", 30, "Slow helps it stick.", perLayer: false),
        speed("travelSpeed", "Travel", 150, "Moves without printing.", perLayer: false),
        toggle("slowOverhangs", "Slow down on overhangs", .speed, true, "Prints steep wall parts slower, so they curl less."),

        accel("acceleration", "Printing", 500, "How hard the printer speeds up. Too high shakes the print."),
        accel("outerWallAcceleration", "Outer walls", 500, "Lower leaves fewer ripples."),
        accel("travelAcceleration", "Travel", 1000, "Moves without printing."),
        accel("innerWallAcceleration", "Inner walls", 0, "0 is the same as Printing.", least: 0),
        accel("infillAcceleration", "Infill", 0, "0 is the same as Printing. Infill is hidden, so it can usually go higher.", least: 0),
        accel("topAcceleration", "Top surface", 0, "0 is the same as Printing. Lower makes the top smoother.", least: 0),
        accel("firstLayerAcceleration", "First layer", 300, "Lower helps it stick."),

        mm("zHop", "Lift on travel", .travel, 0...5, 0, "Lifts the nozzle so it doesn't hit the print. Can add strings."),
        toggle("avoidCrossingWalls", "Avoid crossing walls", .travel, true, "Travels inside the part where it can, for fewer strings and marks."),
        mm("maxDetour", "Longest detour", .travel, 0...1000, 0, "How far out of the way it may travel to avoid a wall. 0 is no limit."),
        toggle("wipe", "Wipe", .travel, false, "Drags the nozzle back along the line while pulling filament back."),
        toggle("retractOnLayerChange", "Retract on layer change", .travel, false, "Pulls filament back at every new layer."),

        mm("elephantFoot", "Elephant foot", .fit, 0...2, 0, "Shrinks the first layer to make up for it being squashed wider."),
        mm("holeSize", "Hole size", .fit, -2...2, 0, "Makes holes bigger (above 0) or smaller."),
        mm("outlineSize", "Outline size", .fit, -2...2, 0, "Makes the outside bigger (above 0) or smaller."),

        Setting(id: "printFlow", label: "Extra flow", group: .special, kind: .number(0.5...1.5, unit: "×"), standard: .number(1),
                help: "On top of the filament's own flow, for one model or a few layers. 1.05 pushes out 5 % more. If the whole filament needs it, change Flow under Material.", perLayer: true),
        choice("fuzzySkin", "Fuzzy skin", .special, ["none", "outside", "all"], "none", "Shakes the nozzle on the outer wall for a rough surface that hides layer lines and grips well. outside keeps holes smooth, so things still fit in them.", perLayer: true),
        mm("fuzzyThickness", "Fuzzy depth", .special, 0.05...1, 0.2, "How far the nozzle shakes. Keep it below the line width.", perLayer: true),
        mm("fuzzyDistance", "Fuzzy spacing", .special, 0.1...5, 0.3, "Space between the bumps. Smaller is finer.", perLayer: true),
        choice("ironing", "Ironing", .special, ["none", "topSurfaces", "highestSurface"], "none", "Goes over the top again to smooth it. Adds time."),
        percent("ironingFlow", "Ironing flow", .special, 0...100, 10, "Plastic pushed out while ironing, against a normal line. More fills gaps, too much leaves ridges."),
        mm("ironingSpacing", "Ironing spacing", .special, 0.01...1, 0.1, "Space between ironing lines. Smaller is smoother and slower."),
        Setting(id: "ironingSpeed", label: "Ironing speed", group: .special, kind: .number(1...1000, unit: "mm/s"), standard: .number(20), help: "Slow lets the nozzle melt the top flat."),
        toggle("vase", "Vase mode", .special, false, "One wall that rises in a spiral, with no infill, top or seam."),

        toggle("primeTower", "Prime tower", .heads, true, "With more than one head: a small tower where each head primes after it takes over, so the first line in the new color comes out clean."),
        Setting(id: "primeVolume", label: "Priming", group: .heads, kind: .number(0...500, unit: "mm³"), standard: .number(40), help: "How much a head pushes into the tower after it takes over. More gets the color cleaner."),
        Setting(id: "supportHead", label: "Supports from head", group: .heads, kind: .whole(0...16), standard: .number(0), help: "0 is whichever head is printing that layer. Pick a head with breakaway or soluble filament to print supports with it."),
        Setting(id: "supportRoofHead", label: "Support tops from head", group: .heads, kind: .whole(0...16), standard: .number(0), help: "The layers that touch the model. Soluble filament here alone gets a clean surface for much less of it."),
    ]
}
