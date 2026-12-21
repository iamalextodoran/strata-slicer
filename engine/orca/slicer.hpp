#pragma once
#include <atomic>
#include <functional>
#include <nlohmann/json.hpp>
#include "libslic3r/Model.hpp"
#include "libslic3r/Print.hpp"

/// Slices one job after another and keeps the last one, so that small changes only redo the steps they touch.
class Slicer {
public:
    using Progress = std::function<void(const char *stage, double fraction)>;

    Slicer();
    /// Call before each job, while `cancel` can't be called.
    void begin() { m_canceled = false; m_print->restart(); }
    /// Fields for a `done` message.
    nlohmann::json slice(const nlohmann::json &job, const Progress &progress);
    /// Fields for a `validated` message.
    nlohmann::json validate(const nlohmann::json &job);
    /// From any thread.
    void cancel() { m_canceled = true; m_print->cancel(); }

private:
    void load(const nlohmann::json &job);
    nlohmann::json prepare(const nlohmann::json &job);
    void check_canceled() const { if (m_canceled) throw Slic3r::CanceledException(); }

    Slic3r::Model m_model;
    std::unique_ptr<Slic3r::Print> m_print;
    std::string m_loaded;       // which objects and meshes m_model holds
    std::atomic<bool> m_canceled{ false };
    Progress m_progress;
    nlohmann::json m_warnings;
};
