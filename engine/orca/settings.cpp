// Everything that knows Orca's setting names is in this file.
#include "settings.hpp"
#include <cmath>
#include <map>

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
        toggle("thinWalls", "wall_generator", "arachne", "classic");
        choice("seam", "seam_position", { { "aligned", "aligned" }, { "nearest", "nearest" }, { "back", "back" }, { "random", "random" } });
        choice("seamScarf", "seam_slope_type", { { "none", "none" }, { "outside", "external" }, { "all", "all" } });
        toggle("wipeOnLoops", "wipe_on_loops");
        number("topLayers", { "top_shell_layers" });
        number("bottomLayers", { "bottom_shell_layers" });
        const std::map<std::string, const char *> surfaces = { { "monotonicLines", "monotonicline" }, { "monotonic", "monotonic" }, { "lines", "zigzag" }, { "concentric", "concentric" } };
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
        toggle("supportsBuildPlateOnly", "support_on_build_plate_only");
        number("supportAngle", { "support_threshold_angle" });
        number("supportGap", { "support_top_z_distance" });
        number("supportGapBelow", { "support_bottom_z_distance" });
        number("supportSideGap", { "support_object_xy_distance" });
        number("supportRoofLayers", { "support_interface_top_layers" });
        number("supportFloorLayers", { "support_interface_bottom_layers" });
        number("supportSpacing", { "support_base_pattern_spacing", "tree_support_branch_distance" });

        auto adhesion = in.find("adhesion");
        auto skirt = in.find("skirtLoops"), brim = in.find("brimWidth"), raft = in.find("raftLayers");
        if (adhesion) {
            const std::string a = *adhesion;
            if (a != "none" && a != "skirt" && a != "brim" && a != "raft") throw Refused("This engine has no adhesion called " + a + ".");
            set("skirt_loops", a == "skirt" && skirt ? skirt->get<double>() : 0);
            set("brim_type", a == "brim" ? "outer_only" : "no_brim");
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

        choice("ironing", "ironing_type", { { "none", "no ironing" }, { "topSurfaces", "top" }, { "highestSurface", "topmost" } });
        number("ironingFlow", { "ironing_flow" }, "%");
        number("ironingSpacing", { "ironing_spacing" });
        number("ironingSpeed", { "ironing_speed" });
        toggle("vase", "spiral_mode");
    }

private:
    Settings &in;
    DynamicPrintConfig &out;
};

/// Joins G-code lines and swaps Strata's placeholders for values or Orca's own. Strata has checked the names already.
std::string code(const json &lines, const json &material, const json &printer) {
    const std::map<std::string, std::string> names = {
        { "{temp}", text(material.at("temp")) },       { "{first_layer_temp}", text(material.at("firstLayerTemp")) },
        { "{bed_temp}", text(material.at("bedTemp")) }, { "{first_layer_bed_temp}", text(material.at("firstLayerBedTemp")) },
        { "{layer}", "{layer_num + 1}" },              { "{layers}", "{total_layer_count}" },
        { "{z}", "{layer_z}" },                          { "{end_z}", "{min(max_layer_z + 10, " + text(printer.at("height")) + ")}" },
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

} // namespace

DynamicPrintConfig translate(const json &job) {
    DynamicPrintConfig out = DynamicPrintConfig::full_print_config();
    const json &p = job.at("printer"), &m = job.at("material");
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

    out.set_key_value("machine_start_gcode", new ConfigOptionString(code(p.at("startGcode"), m, p)));
    out.set_key_value("machine_end_gcode", new ConfigOptionString(code(p.at("endGcode"), m, p)));
    const std::string layer = code(p.at("layerGcode"), m, p);
    out.set_key_value("layer_change_gcode", new ConfigOptionString(layer.empty() ? "G92 E0" : "G92 E0\n" + layer));      // Orca needs the reset with relative E
    out.set_key_value("machine_pause_gcode", new ConfigOptionString(code(p.at("pauseGcode"), m, p)));

    t.set("filament_nozzle_map", "0");      // what Orca works out itself with one nozzle; anything else makes a second slice look different
    t.set("gcode_label_objects", "0");
    t.set("exclude_object", "0");

    // material
    strings("filament_type", m.at("type"));
    strings("filament_start_gcode", "");
    strings("filament_end_gcode", "");
    t.set("nozzle_temperature", m.at("temp").get<double>());
    t.set("nozzle_temperature_initial_layer", m.at("firstLayerTemp").get<double>());
    t.set("nozzle_temperature_range_low", 0);       // Strata checks temperatures against the printer itself
    t.set("nozzle_temperature_range_high", p.at("maxNozzleTemp").get<double>());
    t.set("curr_bed_type", "High Temp Plate");
    t.set("hot_plate_temp", m.at("bedTemp").get<double>());
    t.set("hot_plate_temp_initial_layer", m.at("firstLayerBedTemp").get<double>());
    t.set("fan_min_speed", m.at("fan").get<double>());
    t.set("fan_max_speed", m.at("fan").get<double>());
    t.set("reduce_fan_stop_start_freq", "1");       // otherwise the fan only runs on quick layers
    t.set("overhang_fan_speed", m.at("bridgeFan").get<double>());
    t.set("close_fan_the_first_x_layers", m.at("fanOffLayers").get<double>());
    const double layer_time = m.at("minLayerTime");
    t.set("slow_down_for_layer_cooling", layer_time > 0 ? "1" : "0");
    t.set("slow_down_layer_time", layer_time);
    t.set("fan_cooling_layer_time", layer_time);
    t.set("slow_down_min_speed", m.at("minSpeed").get<double>());
    t.set("filament_flow_ratio", m.at("flow").get<double>());
    t.set("filament_max_volumetric_speed", m.at("maxFlow").get<double>());
    t.set("filament_density", m.at("density").get<double>());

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
    return (message.empty() ? "" : "M117 " + message + "\n") + code(lines, job.at("material"), p);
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

DynamicPrintConfig translate_object(const json &object, const json &job) {
    DynamicPrintConfig out;
    const json &changed = object.at("settings"), &all = job.at("settings");
    const bool enforcers = !object.at("supportEnforcers").empty();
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
