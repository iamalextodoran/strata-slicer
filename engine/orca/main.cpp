// strata-engine: Orca's slicing engine behind Strata's protocol (packages/EngineKit/PROTOCOL.md).
// This folder is the only place in Strata that knows Orca.
#include "cad.hpp"
#include "settings.hpp"
#include "slicer.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r/libslic3r.h"
#include "libslic3r_version.h"
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <iostream>
#include <mach-o/dyld.h>
#include <mutex>
#include <thread>
#include <unistd.h>

using nlohmann::json;

static int s_output;

static void reply(const json &message) {
    static std::mutex mutex;
    const std::string line = message.dump(-1, ' ', false, json::error_handler_t::replace) + "\n";
    std::lock_guard lock(mutex);
    for (size_t sent = 0; sent < line.size();) {
        const ssize_t n = write(s_output, line.data() + sent, line.size() - sent);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) _exit(0);      // Strata is gone
        sent += size_t(n);
    }
}

static std::filesystem::path resources() {
    char path[4096];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) != 0) return {};
    return std::filesystem::canonical(path).parent_path() / "strata-engine-resources";
}

int main(int argc, char **argv) {
    // Orca prints to stdout here and there. Only our messages may go there.
    s_output = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO);

    Slic3r::set_logging_level(1);
    Slic3r::set_resources_dir(resources().string());
    Slic3r::set_temporary_dir(std::filesystem::temp_directory_path().string());

    if (argc == 4 && std::string(argv[1]) == "read-cad") return read_cad(argv[2], argv[3]);

    Slicer slicer;
    std::mutex mutex;
    std::condition_variable wake;
    std::deque<json> jobs;
    std::string current;

    reply({ { "type", "ready" }, { "protocol", 1 },
            { "capabilities", { { "name", "OrcaSlicer" }, { "version", SoftFever_VERSION }, { "settings", known_settings() },
                                { "features", { "supports", "supportBlockers", "supportEnforcers", "layerRanges", "modelSettings", "pauses", "heads", "painting", "seamPainting", "supportPainting" } } } } });

    std::thread([&] {
        for (std::string line; std::getline(std::cin, line);) {
            json message = json::parse(line, nullptr, false);
            if (message.is_discarded()) { fprintf(stderr, "unreadable message\n"); _exit(2); }
            std::lock_guard lock(mutex);
            if (message.value("type", "") == "cancel") {
                const std::string id = message.value("id", "");
                if (id == current) slicer.cancel();
                for (auto &job : jobs) if (job["job"]["id"] == id) job["canceled"] = true;
            } else { jobs.push_back(std::move(message)); wake.notify_one(); }
        }
        _exit(0);      // Strata let go of us
    }).detach();

    while (true) {
        json message;
        {
            std::unique_lock lock(mutex);
            current.clear();
            wake.wait(lock, [&] { return !jobs.empty(); });
            message = std::move(jobs.front());
            jobs.pop_front();
            slicer.begin();
            current = message["job"].value("id", "");      // from here on, a cancel goes to the slicer
        }
        const json &job = message["job"];
        const std::string id = job.value("id", "");
        auto stopped = [&](const char *reason, const std::string &why = "") { reply({ { "type", "stopped" }, { "id", id }, { "reason", reason }, { "message", why } }); };
        if (message.contains("canceled")) { stopped("canceled"); continue; }
        try {
            json out;
            const bool only_check = message.value("type", "") == "validate";
            if (only_check) out = slicer.validate(job);
            else out = slicer.slice(job, [&](const char *stage, double fraction) { reply({ { "type", "progress" }, { "id", id }, { "stage", stage }, { "fraction", fraction } }); });
            out["type"] = only_check ? "validated" : "done";
            out["id"] = id;
            reply(out);
        } catch (const Slic3r::CanceledException &) { stopped("canceled");
        } catch (const Refused &e) { stopped("refused", e.what());
        } catch (const std::exception &e) { stopped("failed", e.what());
        } catch (...) { stopped("failed", "Something went wrong in the engine."); }
    }
}
