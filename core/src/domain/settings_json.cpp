#include "wordsprout/domain/settings_json.h"

#include "nlohmann/json.hpp"

namespace ws {
namespace {

nlohmann::json to_json_value(const ProfileSettings& settings) {
    nlohmann::json value;
    value["direction"] = to_string(settings.direction);
    value["new_per_day"] = settings.new_per_day;
    value["session_chunk"] = settings.session_chunk;
    value["auto_play_audio"] = settings.auto_play_audio;
    value["extra_grades"] = settings.extra_grades;
    value["max_interval_days"] = settings.max_interval_days;
    value["reduce_motion"] = settings.reduce_motion;
    value["system_tts"] = settings.system_tts;
    return value;
}

}  // namespace

std::string settings_to_json(const ProfileSettings& settings) {
    return to_json_value(settings).dump();
}

Result<ProfileSettings> settings_from_json(const std::string& json) {
    ProfileSettings settings;
    if (json.empty() || json == "{}") {
        return Result<ProfileSettings>::ok(settings);
    }
    const auto value = nlohmann::json::parse(json, nullptr, false);
    if (value.is_discarded() || !value.is_object()) {
        return Result<ProfileSettings>::fail(ErrorCode::kDatabase, "档案设置已损坏");
    }
    if (value.contains("direction") && value["direction"].is_string()) {
        auto direction = prompt_direction_from_string(value["direction"].get<std::string>());
        if (!direction) {
            return Result<ProfileSettings>::fail(ErrorCode::kDatabase, "档案设置中的卡片方向无效");
        }
        settings.direction = *direction;
    }
    if (value.contains("new_per_day") && value["new_per_day"].is_number_integer()) {
        settings.new_per_day = value["new_per_day"].get<int>();
    }
    if (value.contains("session_chunk") && value["session_chunk"].is_number_integer()) {
        settings.session_chunk = value["session_chunk"].get<int>();
    }
    if (value.contains("auto_play_audio") && value["auto_play_audio"].is_boolean()) {
        settings.auto_play_audio = value["auto_play_audio"].get<bool>();
    }
    if (value.contains("extra_grades") && value["extra_grades"].is_boolean()) {
        settings.extra_grades = value["extra_grades"].get<bool>();
    }
    if (value.contains("max_interval_days") && value["max_interval_days"].is_number_integer()) {
        settings.max_interval_days = value["max_interval_days"].get<int>();
    }
    if (value.contains("reduce_motion") && value["reduce_motion"].is_boolean()) {
        settings.reduce_motion = value["reduce_motion"].get<bool>();
    }
    if (value.contains("system_tts") && value["system_tts"].is_boolean()) {
        settings.system_tts = value["system_tts"].get<bool>();
    }
    return Result<ProfileSettings>::ok(settings);
}

std::string settings_with_defaults_json(const ProfileSettings& settings) {
    return to_json_value(settings).dump();
}

}  // namespace ws
