#include "slicer.hpp"
#include "settings.hpp"
#include "libslic3r/CustomGCode.hpp"
#include "libslic3r/GCode/GCodeProcessor.hpp"
#include "libslic3r/TriangleMesh.hpp"
#include "libslic3r/TriangleSelector.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/SlicingAdaptive.hpp"
#include <functional>
#include <string_view>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

using nlohmann::json;
using namespace Slic3r;

namespace {

struct Memory {
    void  *data = MAP_FAILED;
    size_t bytes;
    Memory(const std::string &name, size_t bytes, bool create) : bytes(bytes) {
        const int file = create ? shm_open(name.c_str(), O_CREAT | O_EXCL | O_RDWR, 0600) : shm_open(name.c_str(), O_RDWR, 0600);
        struct stat info;
        if (file >= 0 && (create ? ftruncate(file, off_t(bytes)) == 0 : fstat(file, &info) == 0 && size_t(info.st_size) >= bytes))
            data = mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
        const int error = errno;
        if (file >= 0) close(file);
        if (data == MAP_FAILED) throw std::runtime_error(std::string("Couldn't open shared memory: ") + strerror(error));
    }
    ~Memory() { munmap(data, bytes); }
    Memory(const Memory &) = delete;
};

TriangleMesh read_mesh(const json &ref) {
    const size_t vertices = ref.at("vertices"), triangles = ref.at("triangles");
    Memory memory(ref.at("memory"), vertices * 12 + triangles * 12, false);
    static_assert(sizeof(stl_vertex) == 12 && sizeof(stl_triangle_vertex_indices) == 12);
    auto v = static_cast<const stl_vertex *>(memory.data);
    auto t = reinterpret_cast<const stl_triangle_vertex_indices *>(v + vertices);
    indexed_triangle_set mesh;
    mesh.vertices.assign(v, v + vertices);
    mesh.indices.assign(t, t + triangles);
    return TriangleMesh(std::move(mesh));
}

/// A byte for each triangle. `paint`: 0 for the object's own head, otherwise the head counting from 1. `seam` and `supportPaint`: 1 here, 2 not here.
std::vector<uint8_t> read_paint(const json &object, const char *kind, size_t triangles) {
    if (!object.contains(kind) || !object.at(kind).is_string()) return {};
    Memory memory(object.at(kind), triangles, false);
    auto bytes = static_cast<const uint8_t *>(memory.data);
    return std::vector<uint8_t>(bytes, bytes + triangles);
}

Transform3d read_placement(const json &rows) {
    Transform3d out = Transform3d::Identity();
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 4; c++) out(r, c) = rows.at(r * 4 + c);
    return out;
}

// the 24 bytes of Strata's PathPoint
struct PathPoint { float x, y, z; uint16_t width, height; uint8_t feature, flags, tool, fan; uint16_t speed, flow; };
static_assert(sizeof(PathPoint) == 24);
enum Flag : uint8_t { extrudes = 1, retracts = 2, seam_start = 4, pauses = 8 };
enum Feature : uint8_t { travel, outerWall, innerWall, infill, solidInfill, topSurface, bottomSurface, bridge, support, supportInterface, skirtBrim, overhangWall, ironing, gapFill, other };

Feature feature(ExtrusionRole role) {
    switch (role) {
    case erExternalPerimeter: return outerWall;
    case erPerimeter: return innerWall;
    case erOverhangPerimeter: return overhangWall;
    case erInternalInfill: return infill;
    case erSolidInfill: return solidInfill;
    case erTopSolidInfill: return topSurface;
    case erBottomSurface: return bottomSurface;
    case erIroning: return ironing;
    case erBridgeInfill:
    case erInternalBridgeInfill: return bridge;
    case erGapFill: return gapFill;
    case erSkirt:
    case erBrim: return skirtBrim;
    case erSupportMaterial:
    case erSupportTransition: return support;
    case erSupportMaterialInterface: return supportInterface;
    default: return other;
    }
}

uint16_t whole(double v) { return uint16_t(std::clamp(v, 0., 65535.) + 0.5); }

} // namespace

/// Orca's reasons, each with its object's name.
static std::string explain(const SlicingErrors &errors, const Print &print) {
    std::string out;
    for (const SlicingError &e : errors.errors_) {
        const auto objects = print.objects();
        const auto found = std::find_if(objects.begin(), objects.end(), [&](const PrintObject *o) { return o->id().id == e.objectId(); });
        const std::string name = found == objects.end() ? "A model" : (*found)->model_object()->name, why = e.what();
        if (!out.empty()) out += "\n";
        // Orca also says to turn supports on, but they don't reach under a tip that isn't steep
        if (why.find("empty first layer") != std::string::npos)
            out += name + " touches the bed with so little that its first layer is empty, so it can't be printed like this. Stand it on a flatter side (Suggest finds one), or cut a little off its bottom.";
        else out += name + ": " + why;
    }
    return out.empty() ? "The engine couldn't slice this, and didn't say why." : out;
}

Slicer::Slicer() : m_print(std::make_unique<Print>()) {
    m_print->is_BBL_printer() = false;
    m_print->set_status_callback([this](const PrintBase::SlicingStatus &s) {
        if (s.warning_step != -1) {
            // The callback repeats a step's warnings whenever one is added.
            if (!s.text.empty()) {
                json warning = { { "message", s.text } };
                for (auto *o : m_print->objects())
                    if (o->id() == s.warning_object_id) warning["object"] = o->model_object()->module_name;
                if (std::find(m_warnings.begin(), m_warnings.end(), warning) == m_warnings.end()) m_warnings.push_back(warning);
            }
        } else if (s.percent >= 0 && m_progress)
            // 0–80 is slicing, the rest writing G-code
            m_progress(s.percent < 80 ? "slicing" : "writing", std::min(s.percent, 99) / 100.);
    });
}

/// Puts the job's objects in the model. Objects that only moved or got other layer ranges stay, so Orca can tell what changed.
void Slicer::load(const json &job) {
    std::string shape;
    std::map<std::string, const json *> refs;
    for (auto &ref : job.at("meshes")) refs[ref.at("id")] = &ref;
    static const std::array kinds { "paint", "seam", "supportPaint" };
    std::vector<std::array<std::vector<uint8_t>, 3>> paints;
    for (auto &o : job.at("objects")) {
        shape += o.at("id").get<std::string>() + o.at("mesh").get<std::string>();
        // painting changes what Orca slices, so a different one means loading again; the memory's name is new every time
        paints.emplace_back();
        for (size_t k = 0; k < kinds.size(); k++) {
            auto &paint = paints.back()[k];
            paint = read_paint(o, kinds[k], refs.at(o.at("mesh"))->at("triangles"));
            if (!paint.empty()) shape += "#" + std::to_string(k) + ":" + std::to_string(std::hash<std::string_view>()(std::string_view(reinterpret_cast<const char *>(paint.data()), paint.size())));
        }
        shape += "@" + std::to_string(o.value("head", 0));
        for (auto &b : o.at("supportBlockers")) shape += "|" + b.dump();
        // blockers are placed on the bed but stored relative to the object, so they change when it moves
        for (auto &e : o.at("supportEnforcers")) shape += "+" + e.dump();
        // Orca doesn't redo everything a changed object config needs when the object stays, so it's loaded again
        shape += "=" + o.at("settings").dump();
        if (!o.at("supportBlockers").empty() || !o.at("supportEnforcers").empty()) shape += o.at("placement").dump();
        shape += ";";
    }
    if (shape != m_loaded) {
        m_loaded.clear();
        m_model.clear_objects();
        size_t n = 0;
        for (auto &o : job.at("objects")) {
            check_canceled();
            ModelObject *object = m_model.add_object();
            object->name = o.at("name");
            object->module_name = o.at("id");
            ModelVolume *volume = object->add_volume(read_mesh(*refs.at(o.at("mesh"))));
            volume->name = object->name;
            const std::array facets { &volume->mmu_segmentation_facets, &volume->seam_facets, &volume->supported_facets };
            for (size_t k = 0; k < kinds.size(); k++) {
                const auto &paint = paints[n][k];
                if (paint.empty()) continue;
                const int most = int(k == 0 ? EnforcerBlockerType::ExtruderMax : EnforcerBlockerType::BLOCKER);
                TriangleSelector selector(volume->mesh());
                for (size_t f = 0; f < paint.size(); f++)
                    if (paint[f]) selector.set_facet(int(f), EnforcerBlockerType(std::min<int>(paint[f], most)));
                facets[k]->set(selector);
            }
            n++;
            const Transform3d to_object = read_placement(o.at("placement")).inverse();
            for (auto [list, type] : { std::pair { "supportBlockers", ModelVolumeType::SUPPORT_BLOCKER }, std::pair { "supportEnforcers", ModelVolumeType::SUPPORT_ENFORCER } })
                for (auto &b : o.at(list)) {
                    ModelVolume *box = object->add_volume(read_mesh(*refs.at(b.at("mesh"))), type);
                    // add_volume moves the mesh to its own center and keeps the way back as the volume's offset
                    box->set_transformation(Geometry::Transformation(Transform3d(to_object * read_placement(b.at("placement")) * box->get_matrix())));
                }
            object->add_instance();
        }
        m_loaded = shape;
    }

    size_t i = 0;
    for (auto &o : job.at("objects")) {
        ModelObject *object = m_model.objects[i++];
        object->name = o.at("name");
        object->instances.front()->set_transformation(Geometry::Transformation(read_placement(o.at("placement"))));
        object->invalidate_bounding_box();
        t_layer_config_ranges ranges;
        for (auto &r : o.at("layerRanges"))
            ranges[{ r.at("from"), r.at("to") }].assign_config(translate_range(r.at("settings"), job));
        object->layer_config_ranges = std::move(ranges);
        object->config.assign_config(translate_object(o, job, std::count(paints[i - 1][2].begin(), paints[i - 1][2].end(), 1) > 0));
        object->config.set("extruder", o.value("head", 0) + 1);
    }

    CustomGCode::Info stops;
    stops.mode = CustomGCode::SingleExtruder;
    for (auto &p : job.at("pauses")) {
        stops.gcodes.push_back({ p.at("z"), CustomGCode::Custom, 1, "", pause_code(p, job) });
    }
    std::sort(stops.gcodes.begin(), stops.gcodes.end());
    m_model.curr_plate_index = 0;
    m_model.plates_custom_gcodes[0] = stops;
}

/// Layers that follow the shape: thin on gentle slopes, thick on straight walls.
static void adapt_layers(ModelObject &object, const json &o, const json &job, const DynamicPrintConfig &config) {
    json s = job.at("settings");
    for (auto &[name, value] : o.at("settings").items()) s[name] = value;
    if (!s.value("adaptiveLayers", false)) { object.layer_height_profile.clear(); return; }
    SlicingParameters limits = PrintObject::slicing_parameters(config, object, 0.f, Vec3d::Ones());
    const json &p = job.at("printer");
    double smallest = p.at("nozzle");
    if (p.contains("moreNozzles")) for (auto &n : p.at("moreNozzles")) smallest = std::min(smallest, n.get<double>());
    const double thickest = smallest * 0.8;
    limits.max_layer_height = std::min(s.at("adaptiveThickest").get<double>(), thickest);
    limits.min_layer_height = std::min(s.at("adaptiveThinnest").get<double>(), limits.max_layer_height);
    limits.layer_height = (limits.min_layer_height + limits.max_layer_height) / 2;
    // Every range has a layer height by now. Only the ones that were asked for count.
    std::vector<std::array<double, 3>> fixed;
    for (auto &r : o.at("layerRanges")) if (r.at("settings").contains("layerHeight")) fixed.push_back({ r.at("from"), r.at("to"), r.at("settings").at("layerHeight") });
    // Orca's own smoothing starts too late below a slope and keeps straight walls too thin, so only its measure of the shape is used:
    // what's best at each height, then never more than a sixth of a mm thicker or thinner for each mm up.
    SlicingAdaptive shape;
    shape.set_slicing_parameters(limits);
    shape.prepare(object);
    const double first = limits.first_object_layer_height, top = limits.object_print_z_uncompensated_height(), apart = 0.05, most = apart / 6;
    if (top <= first + 1e-3) { object.layer_height_profile.clear(); return; }
    const size_t count = size_t(std::ceil((top - first) / apart)) + 1;
    std::vector<double> best(count);
    const float rough = float(1 - s.at("adaptiveDetail").get<double>() / 100);
    size_t facet = 0;
    for (size_t i = 0; i < count; i++) best[i] = std::clamp<double>(shape.next_layer_height(float(std::min(first + apart * i, top - 1e-3)), rough, facet), limits.min_layer_height, limits.max_layer_height);
    for (size_t i = 1; i < count; i++) best[i] = std::min(best[i], best[i - 1] + most);
    for (size_t i = count - 1; i > 0; i--) best[i - 1] = std::min(best[i - 1], best[i] + most);
    std::vector<double> profile { 0., first, first, first };
    for (size_t i = 0; i < count; i++) profile.insert(profile.end(), { std::min(first + apart * i, top), best[i] });
    for (auto &[from, to, height] : fixed) {
        // a step at both ends, and the asked height in between
        std::vector<double> out;
        double before = profile[1], after = profile.back();
        for (size_t i = 0; i < profile.size(); i += 2) {
            if (profile[i] <= from) before = profile[i + 1];
            if (profile[i] >= to) { after = profile[i + 1]; break; }
        }
        const double a = std::max(from, first), b = std::min(to, top);
        if (b <= a) continue;
        for (size_t i = 0; i < profile.size() && profile[i] < a; i += 2) out.insert(out.end(), { profile[i], profile[i + 1] });
        if (a <= first) out = { 0., first, a, first };
        else out.insert(out.end(), { a, before });
        out.insert(out.end(), { a, height, b, height });
        if (b < top) {
            out.insert(out.end(), { b, after });
            for (size_t i = 0; i < profile.size(); i += 2) if (profile[i] > b) out.insert(out.end(), { profile[i], profile[i + 1] });
        }
        profile = out;
    }
    object.layer_height_profile.set(profile);
}

json Slicer::prepare(const json &job) {
    m_warnings = json::array();
    const DynamicPrintConfig config = translate(job);
    load(job);
    check_canceled();
    for (size_t i = 0; i < m_model.objects.size(); i++) adapt_layers(*m_model.objects[i], job.at("objects").at(i), job, config);
    for (ModelObject *object : m_model.objects) m_print->auto_assign_extruders(object);
    m_print->apply(m_model, config);
    Calib_Params test;          // Orca's own retraction test: start, and a step more for each mm
    if (job.contains("retractionRamp") && job.at("retractionRamp").is_object()) {
        test.mode = CalibMode::Calib_Retraction_tower;
        test.start = job.at("retractionRamp").at("start");
        test.step = job.at("retractionRamp").at("perMM");
    }
    m_print->set_calib_params(test);
    check_canceled();
    std::vector<StringObjectException> warnings;
    const StringObjectException problem = m_print->validate(&warnings);
    if (!problem.string.empty() && !problem.is_warning) throw Refused(problem.string);
    if (problem.is_warning) warnings.push_back(problem);
    for (auto &w : warnings) {
        json out = { { "message", w.string } };
        if (auto *object = dynamic_cast<const ModelObject *>(w.object)) out["object"] = object->module_name;
        if (!w.string.empty()) m_warnings.push_back(out);
    }
    return m_warnings;
}

json Slicer::validate(const json &job) {
    m_progress = nullptr;
    return { { "warnings", prepare(job) } };
}

json Slicer::slice(const json &job, const Progress &progress) {
    m_progress = progress;
    progress("preparing", 0);
    prepare(job);
    GCodeProcessorResult result;
    try {
        m_print->process();
        check_canceled();
        m_print->export_gcode(job.at("gcode"), &result, nullptr);
    } catch (const SlicingErrors &e) {      // what() only says "Errors"
        throw Refused(explain(e, *m_print));
    }
    check_canceled();

    const auto &moves = result.moves;
    if (moves.empty()) throw Refused("There's nothing to print at these settings.");
    Memory memory(job.at("path"), moves.size() * sizeof(PathPoint), true);
    auto *points = static_cast<PathPoint *>(memory.data);
    size_t count = 0;
    json layers = json::array();
    double time = 0, last_z = 0;
    size_t first = 0;
    double z = 0;      // of the layer being read, 0 until it prints something
    unsigned layer = moves.front().layer_id;
    auto end_layer = [&] {
        // Start G-code runs before the first layer; it goes with it.
        if (z <= 0) return;
        // Not from the lines' own height: a bridge line is as thick as the nozzle.
        layers.push_back({ { "z", z }, { "height", std::round((z - last_z) * 1e4) / 1e4 }, { "firstPoint", first }, { "pointCount", count - first }, { "time", time } });
        first = count;
        last_z = z;
        z = time = 0;
    };
    for (const auto &m : moves) {
        if (m.layer_id != layer) { end_layer(); layer = m.layer_id; }
        time += m.time[0];
        uint8_t mark = 0;
        switch (m.type) {
        case EMoveType::Retract: mark = retracts; break;
        case EMoveType::Seam: mark = seam_start; break;
        case EMoveType::Pause_Print:
        case EMoveType::Custom_GCode: mark = pauses; break;      // pauses and filament changes come in as custom G-code
        case EMoveType::Extrude:
        case EMoveType::Travel:
        case EMoveType::Wipe: break;
        default: continue;
        }
        if (mark) { if (count) points[count - 1].flags |= mark; continue; }        // these happen in place, at the previous point
        const bool on = m.type == EMoveType::Extrude;
        const Feature what = on ? feature(m.extrusion_role) : travel;
        points[count++] = { m.position.x(), m.position.y(), m.position.z(), whole(m.width * 1000), whole(m.height * 1000), what, uint8_t(on ? extrudes : 0),
                            m.extruder_id, uint8_t(std::clamp(m.fan_speed, 0.f, 100.f)), whole(m.feedrate * 10), whole(on ? m.volumetric_rate() * 100 : 0) };
        if (on && what != other) z = std::max(z, std::round(m.position.z() * 1e4) / 1e4);
    }
    end_layer();
    if (layers.empty()) throw Refused("There's nothing to print at these settings.");
    layers.back()["pointCount"] = count - layers.back()["firstPoint"].get<size_t>();     // what comes after the last layer

    const double diameter = job.at("printer").at("filamentDiameter"), area = M_PI * diameter * diameter / 4;
    double volume = 0;
    const size_t heads = job.contains("materials") && job.at("materials").is_array() ? std::max<size_t>(1, job.at("materials").size()) : 1;
    json each = json::array();
    for (size_t h = 0; h < heads; h++) each.push_back(0.);
    for (auto &[tool, v] : result.print_statistics.total_volumes_per_extruder) {
        volume += v;
        if (tool < heads) each[tool] = each[tool].get<double>() + v / area;
    }
    json out = { { "points", count }, { "layers", layers }, { "warnings", m_warnings },
                 { "printTime", result.print_statistics.modes[0].time }, { "filamentLength", volume / area } };
    if (heads > 1) out["filamentLengths"] = each;
    return out;
}
