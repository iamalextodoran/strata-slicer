#pragma once
#include <nlohmann/json.hpp>
#include <set>
#include <stdexcept>
#include <string>
#include "libslic3r/PrintConfig.hpp"

/// The job is fine as far as Strata can tell, but Orca won't slice it.
struct Refused : std::runtime_error { using std::runtime_error::runtime_error; };

/// Strata's settings, printer and material as Orca settings.
Slic3r::DynamicPrintConfig translate(const nlohmann::json &job);
/// What goes into the G-code for a pause or filament change: its message on the printer's screen, then the printer's own G-code.
/// Orca's own pause can't show a message and its filament change is off for one extruder, so both go in as custom G-code.
std::string pause_code(const nlohmann::json &pause, const nlohmann::json &job);

/// The settings of a layer range: only what's different, plus the layer height, which Orca can't do without.
Slic3r::DynamicPrintConfig translate_range(const nlohmann::json &settings, const nlohmann::json &job);
/// One model's settings: what its own settings change against the job's, and supports where its enforcers or painted supports are.
Slic3r::DynamicPrintConfig translate_object(const nlohmann::json &object, const nlohmann::json &job, bool painted_supports);
/// The names of all settings the translation reads.
std::set<std::string> known_settings();
