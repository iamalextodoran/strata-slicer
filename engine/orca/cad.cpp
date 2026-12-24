#include "cad.hpp"
#include "libslic3r/Format/STEP.hpp"
#include "libslic3r/Model.hpp"
#include <Standard_Failure.hxx>
#include <filesystem>
#include <fstream>
#include <nlohmann/json.hpp>

using namespace Slic3r;

// The format of the mesh files, see PROTOCOL.md
static void write_mesh(const std::filesystem::path &file, const indexed_triangle_set &mesh) {
    std::ofstream out(file, std::ios::binary);
    const uint32_t counts[] = { uint32_t(mesh.vertices.size() * 3), uint32_t(mesh.indices.size() * 3) };
    out.write("STRM", 4);
    out.write(reinterpret_cast<const char *>(counts), sizeof counts);
    out.write(reinterpret_cast<const char *>(mesh.vertices.data()), std::streamsize(mesh.vertices.size() * 12));
    out.write(reinterpret_cast<const char *>(mesh.indices.data()), std::streamsize(mesh.indices.size() * 12));
    if (!out.flush()) throw std::runtime_error("Couldn't write " + file.string());
}

int read_cad(const char *from, const char *folder) {
    try {
        Step step { std::string(from) };
        if (step.load() != Step::Step_Status::LOAD_SUCCESS) return 3;
        Model model;
        bool canceled = false;
        // up to 0.003 mm off the real curve, and at most half a radian from one side to the next
        if (step.mesh(&model, canceled, false, 0.003, 0.5) != Step::Step_Status::MESH_SUCCESS) return 4;
        nlohmann::json names = nlohmann::json::array();
        for (const ModelObject *object : model.objects)
            for (const ModelVolume *volume : object->volumes) {
                // add_volume moves a mesh to its own center and keeps the way back
                indexed_triangle_set mesh = volume->mesh().its;
                its_transform(mesh, volume->get_matrix());
                if (mesh.indices.empty()) continue;
                write_mesh(std::filesystem::path(folder) / (std::to_string(names.size()) + ".mesh"), mesh);
                names.push_back(volume->name);
            }
        if (names.empty()) return 4;
        std::ofstream list(std::filesystem::path(folder) / "names.json");
        list << names.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
        return list.flush() ? 0 : 5;
    } catch (const Standard_Failure &e) {
        fprintf(stderr, "%s\n", e.what());
        return 3;
    } catch (const std::exception &e) {
        fprintf(stderr, "%s\n", e.what());
        return 5;
    }
}
