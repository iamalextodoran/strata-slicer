// M0: Orca's engine called directly, without Orca's app.
//
//   m0-slice model.stl settings.gcode out.gcode [--points out.bin] [--cancel-after ms] [--twice]
//
// settings.gcode is a file sliced by Orca itself: its settings block is read back, so both use exactly the same ones.
#include "libslic3r/libslic3r.h"
#include "libslic3r/Model.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/Format/STL.hpp"
#include "libslic3r/GCode/GCodeProcessor.hpp"
#include "libslic3r/Utils.hpp"
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <thread>
#include <sys/resource.h>

using namespace Slic3r;
using Clock = std::chrono::steady_clock;
static double ms(Clock::time_point a) { return std::chrono::duration<double, std::milli>(Clock::now() - a).count(); }

// the preview's 24-byte point, see spikes/m0-preview
struct PathPoint { float x, y, z; uint16_t width, height; uint8_t type, flags, tool, fan; uint16_t speed, flow; };
static_assert(sizeof(PathPoint) == 24);

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "m0-slice model.stl settings.gcode out.gcode [--points out.bin] [--cancel-after ms] [--twice]\n"); return 2; }
    const char *points = nullptr; int cancel_after = -1; bool twice = false;
    for (int i = 4; i < argc; i++) {
        if (!strcmp(argv[i], "--points") && i + 1 < argc) points = argv[++i];
        else if (!strcmp(argv[i], "--cancel-after") && i + 1 < argc) cancel_after = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--twice")) twice = true;
    }
    try {
        set_logging_level(1);
        set_resources_dir(ORCA_RESOURCES);
        set_temporary_dir(std::filesystem::temp_directory_path().string());
        auto t = Clock::now();
        DynamicPrintConfig config = DynamicPrintConfig::full_print_config();
        config.load_from_gcode_file(argv[2], ForwardCompatibilitySubstitutionRule::EnableSilent);
        double t_config = ms(t);

        t = Clock::now();
        Model model;
        if (!load_stl(argv[1], &model)) { fprintf(stderr, "can't read %s\n", argv[1]); return 1; }
        for (ModelObject *o : model.objects) { if (o->instances.empty()) o->add_instance(); o->ensure_on_bed(); }
        BoundingBoxf bed(config.option<ConfigOptionPoints>("printable_area")->values);
        model.center_instances_around_point(bed.center());
        double t_load = ms(t);

        Print print;
        int last = -1;
        print.set_status_callback([&](const PrintBase::SlicingStatus &s) { if (s.percent != last) last = s.percent; });
        auto slice = [&](const char *name) {
            auto t0 = Clock::now(); auto t = t0;
            for (ModelObject *o : model.objects) print.auto_assign_extruders(o);
            print.apply(model, config);
            StringObjectException err = print.validate();
            if (!err.string.empty()) throw std::runtime_error("refused: " + err.string);
            double t_apply = ms(t); t = Clock::now();
            print.process();
            double t_process = ms(t); t = Clock::now();
            GCodeProcessorResult result;
            print.export_gcode(argv[3], &result, nullptr);
            double t_export = ms(t); t = Clock::now();

            std::vector<PathPoint> path; path.reserve(result.moves.size());
            for (const auto &m : result.moves) {
                const bool on = m.type == EMoveType::Extrude;
                path.push_back({ m.position.x(), m.position.y(), m.position.z(), uint16_t(m.width * 1000), uint16_t(m.height * 1000), uint8_t(m.extrusion_role),
                    uint8_t(on), m.extruder_id, uint8_t(m.fan_speed), uint16_t(std::min(6000.f, m.feedrate) * 10), uint16_t(std::min(600.f, m.volumetric_rate()) * 100) });
            }
            double t_points = ms(t);
            if (points) { FILE *f = fopen(points, "wb"); fwrite(path.data(), sizeof(PathPoint), path.size(), f); fclose(f); }
            printf("%-8s apply %.0f  slice %.0f  g-code %.0f  preview points %.0f  = %.0f ms, %zu points, %zu layers\n", name, t_apply, t_process, t_export, t_points,
                   t_apply + t_process + t_export + t_points, path.size(), print.objects().empty() ? 0 : print.objects().front()->layer_count());
        };

        printf("settings %.0f ms, model %.0f ms\n", t_config, t_load);
        if (cancel_after >= 0) {
            Clock::time_point asked; std::atomic<bool> done{ false };
            std::thread stop([&] { std::this_thread::sleep_for(std::chrono::milliseconds(cancel_after)); if (!done) { asked = Clock::now(); print.cancel(); } });
            try { slice("slice"); done = true; stop.join(); printf("finished before the cancel\n"); }
            catch (const CanceledException &) { double took = ms(asked); stop.join(); printf("canceled at %d ms, stopped after %.0f ms\n", cancel_after, took); }
            print.restart();
        } else {
            slice("slice");
            if (twice) {      // what changing one setting costs while the engine stays open
                config.set_deserialize_strict("sparse_infill_density", "15%"); slice("infill");
                config.set_deserialize_strict("nozzle_temperature", "215"); slice("temp");
            }
        }
    } catch (const std::exception &e) { fprintf(stderr, "error: %s\n", e.what()); return 1; }
    rusage r; getrusage(RUSAGE_SELF, &r);
    printf("peak memory %ld MB\n", r.ru_maxrss / 1000000);
}
