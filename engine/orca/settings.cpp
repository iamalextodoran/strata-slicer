// Everything that knows Orca's setting names is in this file.
#include "settings.hpp"
#include <cmath>
#include <functional>
#include <map>
#include <memory>

using nlohmann::json;
using namespace Slic3r;

namespace {

std::string text(double v) {
    char buffer[32];
    snprintf(buffer, sizeof buffer, "%.6g", v);
    return buffer;
}

/// Hands out settings and remembers which names were asked for, so that nothing Strata sends can be ignored by accident.
class Settings {
public:
    explicit Settings(const json &values) : m_values(values) {}
    const json *find(const char *name) {
        m_asked.insert(name);
        auto it = m_values.find(name);
        return it == m_values.end() ? nullptr : &*it;
    }
    void check_all_used() const {
        for (auto &[name, value] : m_values.items())
            if (!m_asked.count(name)) throw Refused("This engine doesn't know the setting " + name + ".");
    }
    const std::set<std::string> &asked() const { return m_asked; }
private:
    const json &m_values;
    std::set<std::string> m_asked;
};

class Translator {
public:
    Translator(Settings &in, DynamicPrintConfig &out) : in(in), out(out) {}

    void set(const char *orca, const std::string &value) { out.set_deserialize_strict(orca, value); }
    void set(const char *orca, double value) { set(orca, text(value)); }

    void number(const char *name, std::initializer_list<const char *> orca, const char *unit = "") {
        if (auto v = in.find(name)) for (auto key : orca) set(key, text(v->get<double>()) + unit);
    }
    void toggle(const char *name, const char *orca, const char *on = "1", const char *off = "0") {
        if (auto v = in.find(name)) set(orca, v->get<bool>() ? on : off);
    }
    void choice(const char *name, const char *orca, const std::map<std::string, const char *> &names) {
        if (auto v = in.find(name)) {
            auto it = names.find(v->get<std::string>());
            if (it == names.end()) throw Refused("This engine has no " + std::string(name) + " called " + v->get<std::string>() + ".");
            set(orca, it->second);
        }
    }
    /// The printer wouldn't speed up faster anyway, and Orca warns about it in terms nobody using Strata has seen.
    double most_acceleration = INFINITY;

    void acceleration(const char *name, std::initializer_list<const char *> orca) {
        if (auto v = in.find(name)) for (auto key : orca) set(key, std::min(v->get<double>(), most_acceleration));
    }
    void all() {
        number("layerHeight", { "layer_height" });
        number("firstLayerHeight", { "initial_layer_print_height" });
        // 0 means automatic in Orca too
        number("lineWidth", { "line_width", "outer_wall_line_width", "inner_wall_line_width", "sparse_infill_line_width", "internal_solid_infill_line_width",
                              "top_surface_line_width", "support_line_width" });
        number("firstLayerLineWidth", { "initial_layer_line_width" });

        number("walls", { "wall_loops" });
        choice("wallOrder", "wall_sequence", { { "innerFirst", "inner wall/outer wall" }, { "outerFirst", "outer wall/inner wall" }, { "innerOuterInner", "inner-outer-inner wall" } });
        // Orca only does it with the inner walls first, and warns when it's on with another order.
        if (auto v = in.find("preciseWall")) {
            auto order = in.find("wallOrder");
            set("precise_outer_wall", v->get<bool>() && (!order || *order == "innerFirst") ? "1" : "0");
        }
        toggle("thinWalls", "wall_generator", "arachne", "classic");
        choice("seam", "seam_position", { { "aligned", "aligned" }, { "nearest", "nearest" }, { "back", "back" }, { "random", "random" } });
        choice("seamScarf", "seam_slope_type", { { "none", "none" }, { "outside", "external" }, { "all", "all" } });
        toggle("wipeOnLoops", "wipe_on_loops");
        number("topLayers", { "top_shell_layers" });
        number("bottomLayers", { "bottom_shell_layers" });
        const std::map<std::string, const char *> surfaces = { { "monotonicLines", "monotonicline" }, { "monotonic", "monotonic" }, { "lines", "zigzag" }, { "concentric", "concentric" } };
        // slicer.cpp works these out for each model
        for (const char *id : { "adaptiveLayers", "adaptiveThinnest", "adaptiveThickest", "adaptiveDetail" }) in.find(id);
        toggle("oneWallTop", "only_one_wall_top");
        choice("topPattern", "top_surface_pattern", surfaces);
        choice("bottomPattern", "bottom_surface_pattern", surfaces);

        number("infill", { "sparse_infill_density" }, "%");
        choice("infillPattern", "sparse_infill_pattern",
               { { "gyroid", "gyroid" }, { "grid", "grid" }, { "lines", "line" }, { "triangles", "triangles" }, { "triHexagon", "tri-hexagon" }, { "cubic", "cubic" },
                 { "adaptiveCubic", "adaptivecubic" }, { "honeycomb", "honeycomb" }, { "crossHatch", "crosshatch" }, { "lightning", "lightning" }, { "concentric", "concentric" } });
        number("infillAngle", { "infill_direction", "solid_infill_direction" });
        number("infillOverlap", { "infill_wall_overlap" }, "%");

        toggle("supports", "enable_support");
        choice("supportType", "support_type", { { "tree", "tree(auto)" }, { "normal", "normal(auto)" } });
        choice("supportTreeStyle", "support_style", { { "organic", "organic" }, { "slim", "tree_slim" }, { "strong", "tree_strong" }, { "hybrid", "tree_hybrid" } });      // Orca leaves it out with normal supports
        // Orca draws every tree but organic with branches as thick as each other. As close as normal supports' lines they'd grow into one block.
        if (auto v = in.find("supportTreeStyle")) {
            const bool slim = *v == "slim";
            set("tree_support_branch_diameter", slim ? 2. : 5.);
            if (auto space = in.find("supportSpacing")) set("tree_support_branch_distance", 2 * space->get<double>());
        }
        toggle("supportsBuildPlateOnly", "support_on_build_plate_only");
        number("supportAngle", { "support_threshold_angle" });
        number("supportGap", { "support_top_z_distance" });
        number("supportGapBelow", { "support_bottom_z_distance" });
        number("supportSideGap", { "support_object_xy_distance" });
        number("supportRoofLayers", { "support_interface_top_layers" });
        number("supportFloorLayers", { "support_interface_bottom_layers" });
        number("supportSpacing", { "support_base_pattern_spacing" });

        auto adhesion = in.find("adhesion");
        auto skirt = in.find("skirtLoops"), brim = in.find("brimWidth"), raft = in.find("raftLayers"), ears = in.find("brimEars");
        if (adhesion) {
            const std::string a = *adhesion;
            if (a != "none" && a != "skirt" && a != "brim" && a != "raft") throw Refused("This engine has no adhesion called " + a + ".");
            set("skirt_loops", a == "skirt" && skirt ? skirt->get<double>() : 0);
            set("brim_type", a == "brim" ? ears && ears->get<bool>() ? "brim_ears" : "outer_only" : "no_brim");
            set("brim_width", a == "brim" && brim ? brim->get<double>() : 0);
            set("raft_layers", a == "raft" && raft ? raft->get<double>() : 0);
        }
        number("skirtDistance", { "skirt_distance" });
        number("brimGap", { "brim_object_gap" });

        number("outerWallSpeed", { "outer_wall_speed" });
        number("innerWallSpeed", { "inner_wall_speed" });
        number("infillSpeed", { "sparse_infill_speed" });
        number("solidInfillSpeed", { "internal_solid_infill_speed" });
        number("topSpeed", { "top_surface_speed" });
        number("bridgeSpeed", { "bridge_speed", "internal_bridge_speed" });
        number("gapFillSpeed", { "gap_infill_speed" });
        number("supportSpeed", { "support_speed" });
        number("supportRoofSpeed", { "support_interface_speed" });
        number("firstLayerSpeed", { "initial_layer_speed", "skirt_speed" });      // the skirt has a speed of its own in Orca
        number("firstLayerInfillSpeed", { "initial_layer_infill_speed" });
        number("travelSpeed", { "travel_speed" });
        toggle("slowOverhangs", "enable_overhang_speed");
        if (in.find("slowOverhangs")) {
            // mm/s by how much of the line hangs over: up to 1/4 (0 is no change), 1/2, 3/4, all. From Orca's own Ender-3 V2 profile.
            set("overhang_1_4_speed", 0);
            set("overhang_2_4_speed", 20);
            set("overhang_3_4_speed", 15);
            set("overhang_4_4_speed", 10);
        }

        acceleration("acceleration", { "default_acceleration", "inner_wall_acceleration", "top_surface_acceleration" });
        // 0 is the same as Printing, which the line above has set already. Infill acceleration is a share of the default unless set.
        auto unless_zero = [&](const char *name, std::initializer_list<const char *> keys) {
            if (auto v = in.find(name); v && v->get<double>() > 0) for (auto key : keys) set(key, std::min(v->get<double>(), most_acceleration));
        };
        unless_zero("innerWallAcceleration", { "inner_wall_acceleration" });
        unless_zero("topAcceleration", { "top_surface_acceleration" });
        unless_zero("infillAcceleration", { "sparse_infill_acceleration", "internal_solid_infill_acceleration" });
        acceleration("outerWallAcceleration", { "outer_wall_acceleration" });
        acceleration("travelAcceleration", { "travel_acceleration" });
        acceleration("firstLayerAcceleration", { "initial_layer_acceleration" });

        number("zHop", { "z_hop" });
        toggle("avoidCrossingWalls", "reduce_crossing_wall");
        number("maxDetour", { "max_travel_detour_distance" });
        toggle("wipe", "wipe");
        toggle("retractOnLayerChange", "retract_when_changing_layer");

        number("elephantFoot", { "elefant_foot_compensation" });
        number("holeSize", { "xy_hole_compensation" });
        number("outlineSize", { "xy_contour_compensation" });

        number("printFlow", { "print_flow_ratio" });
        choice("fuzzySkin", "fuzzy_skin", { { "none", "disabled_fuzzy" }, { "outside", "external" }, { "all", "all" } });
        number("fuzzyThickness", { "fuzzy_skin_thickness" });
        number("fuzzyDistance", { "fuzzy_skin_point_distance" });
        choice("ironing", "ironing_type", { { "none", "no ironing" }, { "topSurfaces", "top" }, { "highestSurface", "topmost" } });
        number("ironingFlow", { "ironing_flow" }, "%");
        number("ironingSpacing", { "ironing_spacing" });
        number("ironingSpeed", { "ironing_speed" });
        toggle("vase", "spiral_mode");

        toggle("primeTower", "enable_prime_tower");
        number("primeVolume", { "prime_volume" });
        number("supportHead", { "support_filament" });
        number("supportRoofHead", { "support_interface_filament" });
    }

private:
    Settings &in;
    DynamicPrintConfig &out;
};

/// Joins G-code lines and swaps Strata's placeholders for values or Orca's own. Strata has checked the names already.
/// With several heads, `tool` is the Orca name of the head the nozzle temperatures are for.
std::string code(const json &lines, const json &material, const json &printer, const std::string &tool = "") {
    const bool heads = !tool.empty();
    const std::map<std::string, std::string> names = {
        { "{temp}", heads ? "{nozzle_temperature[" + tool + "]}" : text(material.at("temp")) },
        { "{first_layer_temp}", heads ? "{nozzle_temperature_initial_layer[" + tool + "]}" : text(material.at("firstLayerTemp")) },
        { "{first_tool}", "{initial_tool}" },
        { "{chamber_temp}", text(material.value("chamberTemp", 0.)) },
        { "{bed_temp}", text(material.at("bedTemp")) }, { "{first_layer_bed_temp}", text(material.at("firstLayerBedTemp")) },
        { "{layer}", "{layer_num + 1}" },              { "{layers}", "{total_layer_count}" },
        { "{z}", "{layer_z}" },                          { "{end_z}", "{min(max_layer_z + 10, " + text(printer.at("height")) + ")}" },
        { "{tool}", "{next_extruder}" },                 { "{previous_tool}", "{previous_extruder}" },
    };
    std::string out;
    for (const std::string line : lines) {
        for (size_t i = 0; i < line.size();) {
            const size_t end = line[i] == '{' ? line.find('}', i) : std::string::npos;
            const auto it = end == std::string::npos ? names.end() : names.find(line.substr(i, end - i + 1));
            if (it != names.end()) { out += it->second; i = end + 1; } else out += line[i++];
        }
        out += '\n';
    }
    if (!out.empty()) out.pop_back();
    return out;
}

/// The printer's own command for this pressure advance, or nothing if it has none.
std::string advance(const json &printer, double value) {
    std::string c = printer.contains("advanceGcode") && printer.at("advanceGcode").is_string() ? printer.at("advanceGcode").get<std::string>() : "";
    const std::string mark = "{advance}";
    const size_t at = c.find(mark);
    if (at == std::string::npos) return "";
    for (size_t i = at; i != std::string::npos; i = c.find(mark, i)) c.replace(i, mark.size(), text(value));
    return c;
}
double own_advance(const json &material, double otherwise) {
    return material.contains("pressureAdvance") && material.at("pressureAdvance").is_number() ? material.at("pressureAdvance").get<double>() : otherwise;
}

} // namespace

DynamicPrintConfig translate(const json &job) {
    DynamicPrintConfig out = DynamicPrintConfig::full_print_config();
    const json &p = job.at("printer");
    const json materials = job.contains("materials") && job.at("materials").is_array() && !job.at("materials").empty() ? job.at("materials") : json::array({ job.at("material") });
    const size_t heads = materials.size();
    // The bed is shared, so with several filaments it's as hot as the hottest one wants.
    json m = materials[0];
    // The chamber too, as warm as the warmest wants and its heater allows; nothing without one.
    const double chamberMost = p.value("maxChamberTemp", 0.);
    auto chamber = [&](const json &x) { return x.contains("chamberTemp") && x.at("chamberTemp").is_number() ? std::min(x.at("chamberTemp").get<double>(), chamberMost) : 0.; };
    for (auto &x : materials)
        for (const char *key : { "bedTemp", "firstLayerBedTemp" }) m[key] = std::max(m[key].get<double>(), x.at(key).get<double>());
    m["chamberTemp"] = 0.;
    for (auto &x : materials) m["chamberTemp"] = std::max(m["chamberTemp"].get<double>(), chamber(x));
    Settings settings(job.at("settings"));
    Translator t(settings, out);
    auto strings = [&](const char *key, const std::string &value) { out.set_key_value(key, new ConfigOptionStrings({ value })); };

    // printer
    const double w = p.at("width"), d = p.at("depth"), nozzle = p.at("nozzle");
    t.set("gcode_flavor", "marlin2");
    t.set("printable_area", "0x0," + text(w) + "x0," + text(w) + "x" + text(d) + ",0x" + text(d));
    t.set("printable_height", p.at("height").get<double>());
    t.set("nozzle_diameter", nozzle);
    t.set("min_layer_height", 0.04);
    t.set("max_layer_height", nozzle * 0.8);
    t.set("filament_diameter", p.at("filamentDiameter").get<double>());
    t.set("retraction_length", p.at("retraction").get<double>());
    t.set("retraction_speed", p.at("retractionSpeed").get<double>());
    t.set("deretraction_speed", p.at("retractionSpeed").get<double>());
    t.set("retraction_minimum_travel", p.at("retractionMinTravel").get<double>());
    t.set("z_hop_types", "Normal Lift");
    t.set("use_relative_e_distances", "1");
    const json &limits = p.at("limits");
    const char *axes[] = { "x", "y", "z", "e" };
    for (int i = 0; i < 4; i++) {
        auto twice = [&](const char *what, double v) { t.set((std::string("machine_max_") + what + "_" + axes[i]).c_str(), text(v) + "," + text(v)); };   // normal and silent mode
        twice("speed", limits.at("speed").at(i));
        twice("acceleration", limits.at("acceleration").at(i));
        twice("jerk", limits.at("jerk").at(i));
    }
    // These are only for the time estimate: the printer keeps the limits of its own firmware.
    t.set("emit_machine_limits_to_gcode", "0");
    const std::string most = text(std::max(limits.at("acceleration").at(0).get<double>(), 1.));
    t.most_acceleration = std::min(limits.at("acceleration").at(0).get<double>(), limits.at("acceleration").at(1).get<double>());
    for (auto key : { "machine_max_acceleration_extruding", "machine_max_acceleration_retracting", "machine_max_acceleration_travel" }) t.set(key, most + "," + most);

    // With several heads, every one the print uses starts heating with the bed, so none is cold when it takes over.
    std::string preheat;
    if (heads > 1 && job.contains("headsUsed"))
        for (auto &h : job.at("headsUsed")) {
            const size_t i = h.get<size_t>();
            if (i < heads) preheat += "M104 S" + text(materials[i].at("firstLayerTemp").get<double>()) + " T" + std::to_string(i) + " ; heat head " + std::to_string(i + 1) + "\n";
        }
    const std::string first = heads > 1 ? "initial_tool" : "", current = heads > 1 ? "current_extruder" : "";
    out.set_key_value("machine_start_gcode", new ConfigOptionString(preheat + code(p.at("startGcode"), m, p, first)));
    const json steps_up = job.contains("advanceSteps") && job.at("advanceSteps").is_array() ? job.at("advanceSteps") : json::array();
    // The printer keeps the last value until it restarts, and a test ends on its highest: too much for a normal print.
    const std::string calm = steps_up.empty() ? "" : advance(p, own_advance(m, steps_up[0].at("advance").get<double>())) + "\n";
    out.set_key_value("machine_end_gcode", new ConfigOptionString(calm + code(p.at("endGcode"), m, p, current)));
    std::string layer = code(p.at("layerGcode"), m, p, current);
    // A temperature test: said again at every layer, so it also wins over Orca's own change after the first one.
    if (job.contains("temps") && job.at("temps").is_array() && !job.at("temps").empty()) {
        std::string steps;
        for (auto &s : job.at("temps"))
            steps += (steps.empty() ? "{if layer_z <= " : "{elsif layer_z <= ") + text(s.at("upTo").get<double>() + 0.001) + "}M104 S" + text(s.at("temp").get<double>()) + (heads > 1 ? " T0" : "");
        layer += (layer.empty() ? "" : "\n") + steps + "{endif}";
    }
    if (!steps_up.empty()) {
        std::string steps;
        for (auto &s : steps_up)
            steps += (steps.empty() ? "{if layer_z <= " : "{elsif layer_z <= ") + text(s.at("upTo").get<double>() + 0.001) + "}" + advance(p, s.at("advance").get<double>());
        layer += (layer.empty() ? "" : "\n") + steps + "{endif}";
    }
    out.set_key_value("layer_change_gcode", new ConfigOptionString(layer.empty() ? "G92 E0" : "G92 E0\n" + layer));      // Orca needs the reset with relative E
    out.set_key_value("machine_pause_gcode", new ConfigOptionString(code(p.at("pauseGcode"), m, p, current)));

    t.set("gcode_label_objects", "0");
    t.set("exclude_object", "0");

    // the heads: what the first one has, copied to the others, then each one's own filament
    if (heads > 1) {
        std::map<std::string, std::unique_ptr<ConfigOption>> first;
        for (const std::string &key : print_config_def.extruder_option_keys())
            if (auto *o = out.option(key); o && o->is_vector() && static_cast<const ConfigOptionVectorBase *>(o)->size() > 0) first[key].reset(o->clone());
        out.set_num_extruders(unsigned(heads));
        for (auto &[key, was] : first) {
            auto *now = static_cast<ConfigOptionVectorBase *>(out.option(key));
            const size_t n = static_cast<const ConfigOptionVectorBase *>(was.get())->size();
            for (size_t i = n; i < now->size(); i++) now->set_at(was.get(), i, i % n);
        }
        out.set_num_filaments(unsigned(heads));
        // their own nozzle sizes, which also decide how wide each one's lines are
        const json more = p.contains("moreNozzles") && p.at("moreNozzles").is_array() ? p.at("moreNozzles") : json::array();
        std::string sizes, thickest;
        for (size_t i = 0; i < heads; i++) {
            const double n = i > 0 && i <= more.size() ? more[i - 1].get<double>() : nozzle;
            sizes += (i ? "," : "") + text(n); thickest += (i ? "," : "") + text(n * 0.8);
        }
        t.set("nozzle_diameter", sizes);
        t.set("max_layer_height", thickest);
        // Each head has its own nozzle, so the old filament never needs flushing out: priming on the tower is enough.
        const size_t groups = std::max<size_t>(1, out.option<ConfigOptionFloats>("flush_multiplier")->values.size());
        out.option<ConfigOptionFloats>("flush_volumes_matrix", true)->values.assign(heads * heads * groups, 0.);
        // 0 lets each model's own head decide; anything else here would win over it
        for (const char *key : { "sparse_infill_filament_id", "internal_solid_filament_id", "top_surface_filament_id", "bottom_surface_filament_id",
                                 "outer_wall_filament_id", "inner_wall_filament_id" })
            t.set(key, "0");
        // a tool changer: every head has its own nozzle, so no ramming, unloading or loading, only priming the new one
        t.set("single_extruder_multi_material", "0");
        t.set("enable_filament_ramming", "0");
        t.set("wipe_tower_wall_type", "cone");      // what Flashforge uses: steadier on a fast bed
        t.set("wipe_tower_cone_angle", 12.);
        std::string map, nozzles;
        for (size_t i = 0; i < heads; i++) { map += (i ? "," : "") + std::to_string(i + 1); nozzles += (i ? "," : "") + std::to_string(i); }
        // which of the loaded filaments each one is, and the same diameter for all; Orca counts heads by the diameters
        std::string self, diameters;
        for (size_t i = 0; i < heads; i++) { self += (i ? "," : "") + std::to_string(i + 1); diameters += (i ? "," : "") + text(p.at("filamentDiameter").get<double>()); }
        t.set("filament_self_index", self);
        t.set("filament_diameter", diameters);
        t.set("filament_map_mode", "Manual");
        t.set("filament_map", map);
        t.set("filament_nozzle_map", nozzles);
        const double cooling = p.value("standbyCooling", 0.);
        t.set("ooze_prevention", "1");          // also what heats the head that takes over, cooled down or not
        // at least 1 °C: Orca only waits for the head that takes over when the others cool down
        t.set("standby_temperature_delta", -std::max(cooling, 1.));
        t.set("preheat_time", p.value("reheatTime", 0.));
        // Orca's own 10 mm pulls soft filament into the cold part of a direct-drive head. These are from its Creator 5 Pro profile.
        std::string pull, extra;
        for (size_t i = 0; i < heads; i++) { pull += i ? ",3" : "3"; extra += i ? ",-0.8" : "-0.8"; }
        t.set("retract_length_toolchange", pull);
        t.set("retract_restart_extra_toolchange", extra);
        t.set("prime_tower_width", 30.);
        t.set("prime_tower_brim_width", 3.);
        // where Strata put it, or the back-right corner, with room for the tower's brim and depth
        const bool placed = job.contains("tower") && job.at("tower").is_array();
        t.set("wipe_tower_x", placed ? job.at("tower").at(0).get<double>() : std::max(0., w - 45));
        t.set("wipe_tower_y", placed ? job.at("tower").at(1).get<double>() : std::max(0., d - 80));
    } else
        t.set("filament_nozzle_map", "0");      // what Orca works out itself with one nozzle; anything else makes a second slice look different
    // A value for every head: a list for settings that have one per filament.
    auto each = [&](const char *key, const std::function<std::string(const json &)> &value) {
        const ConfigOption *o = out.option(key);
        if (o && o->is_vector()) {
            std::string all;
            for (size_t i = 0; i < heads; i++) all += (i ? "," : "") + value(materials[i]);
            t.set(key, all);
        } else t.set(key, value(materials[0]));
    };
    auto number = [&](const char *key, const char *name) { each(key, [&](const json &x) { return text(x.at(name).get<double>()); }); };
    auto fixed = [&](const char *key, const std::string &v) { each(key, [&](const json &) { return v; }); };
    std::vector<std::string> types, colors, empty(heads, ""), starts;
    for (auto &x : materials) {
        const double a = own_advance(x, -1);
        starts.push_back(a >= 0 ? advance(p, a) : "");
        types.push_back(x.at("type"));
        colors.push_back(x.contains("color") && x.at("color").is_string() ? x.at("color").get<std::string>() : "#F97316");
    }
    out.set_key_value("filament_type", new ConfigOptionStrings(types));
    out.set_key_value("filament_colour", new ConfigOptionStrings(colors));
    out.set_key_value("extruder_colour", new ConfigOptionStrings(colors));
    out.set_key_value("filament_start_gcode", new ConfigOptionStrings(starts));
    out.set_key_value("filament_end_gcode", new ConfigOptionStrings(empty));
    each("retraction_length", [&](const json &x) { return text(x.contains("retraction") && x.at("retraction").is_number() ? x.at("retraction").get<double>() : p.at("retraction").get<double>()); });
    number("nozzle_temperature", "temp");
    number("nozzle_temperature_initial_layer", "firstLayerTemp");
    fixed("nozzle_temperature_range_low", "0");       // Strata checks temperatures against the printer itself
    fixed("nozzle_temperature_range_high", text(p.at("maxNozzleTemp").get<double>()));
    t.set("curr_bed_type", "High Temp Plate");
    fixed("hot_plate_temp", text(m.at("bedTemp").get<double>()));
    fixed("hot_plate_temp_initial_layer", text(m.at("firstLayerBedTemp").get<double>()));
    number("fan_min_speed", "fan");
    number("fan_max_speed", "fan");
    fixed("reduce_fan_stop_start_freq", "1");       // otherwise the fan only runs on quick layers
    number("overhang_fan_speed", "bridgeFan");
    number("close_fan_the_first_x_layers", "fanOffLayers");
    each("slow_down_for_layer_cooling", [](const json &x) { return x.at("minLayerTime").get<double>() > 0 ? "1" : "0"; });
    number("slow_down_layer_time", "minLayerTime");
    number("fan_cooling_layer_time", "minLayerTime");
    number("slow_down_min_speed", "minSpeed");
    number("filament_flow_ratio", "flow");
    number("filament_max_volumetric_speed", "maxFlow");
    number("filament_density", "density");
    // Orca keeps the chamber warm from the start and turns it off at the end; the start G-code may set it itself, with {chamber_temp}
    t.set("support_chamber_temp_control", chamberMost > 0 ? "1" : "0");
    each("chamber_temperature", [&](const json &x) { return text(std::round(chamber(x))); });
    each("activate_chamber_temp_control", [&](const json &x) { return chamber(x) > 0 ? "1" : "0"; });
    if (heads > 1 && p.contains("headGcode") && !p.at("headGcode").empty())
        out.set_key_value("change_filament_gcode", new ConfigOptionString(code(p.at("headGcode"), m, p, "next_extruder")));

    // Orca would otherwise add solid layers until this thickness, whatever number of layers was asked for.
    t.set("top_shell_thickness", 0.);
    t.set("bottom_shell_thickness", 0.);

    t.all();
    settings.check_all_used();
    out.normalize_fdm();
    return out;
}

std::string pause_code(const json &pause, const json &job) {
    const json &p = job.at("printer");
    const bool filament = pause.value("kind", "pause") == "filament";
    const json lines = filament ? (p.contains("filamentGcode") ? p.at("filamentGcode") : json::array({ "M600" })) : p.at("pauseGcode");
    const std::string message = pause.value("message", "");
    const bool heads = job.contains("materials") && job.at("materials").is_array() && job.at("materials").size() > 1;
    return (message.empty() ? "" : "M117 " + message + "\n") + code(lines, job.at("material"), p, heads ? "current_extruder" : "");
}

DynamicPrintConfig translate_range(const json &values, const json &job) {
    DynamicPrintConfig out;
    Settings settings(values);
    Translator t(settings, out);
    t.all();
    settings.check_all_used();
    if (!out.has("layer_height")) t.set("layer_height", job.at("settings").at("layerHeight").get<double>());
    return out;
}

DynamicPrintConfig translate_object(const json &object, const json &job, bool painted_supports) {
    DynamicPrintConfig out;
    const json &changed = object.at("settings"), &all = job.at("settings");
    const bool enforcers = painted_supports || !object.at("supportEnforcers").empty();
    if (changed.empty() && !enforcers) return out;
    json merged = all;
    for (auto &[name, value] : changed.items()) merged[name] = value;
    // Translating everything twice and keeping what differs also gets settings that depend on others right, like a brim's width.
    DynamicPrintConfig base, mine;
    { Settings s(all); Translator(s, base).all(); }
    { Settings s(merged); Translator(s, mine).all(); s.check_all_used(); }
    for (const std::string &key : mine.keys()) {
        if (base.has(key) && base.opt_serialize(key) == mine.opt_serialize(key)) continue;
        if (key == "skirt_loops") continue;          // the skirt goes around everything on the bed
        if (!PrintObjectConfig::defaults().has(key) && !PrintRegionConfig::defaults().has(key))
            throw Refused("This engine can't change " + key + " for one model.");
        out.set_key_value(key, mine.option(key)->clone());
    }
    // With supports off, enforcers mean supports there and nowhere else.
    if (enforcers && !merged.at("supports").get<bool>()) {
        out.set_deserialize_strict("enable_support", "1");
        out.set_deserialize_strict("support_type", merged.at("supportType") == "normal" ? "normal(manual)" : "tree(manual)");
    }
    return out;
}

std::set<std::string> known_settings() {
    const json none = json::object();
    DynamicPrintConfig out;
    Settings settings(none);
    Translator(settings, out).all();
    return settings.asked();
}
