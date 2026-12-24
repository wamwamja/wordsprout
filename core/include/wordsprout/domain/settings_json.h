#pragma once

#include <string>

#include "wordsprout/common/result.h"
#include "wordsprout/domain/model.h"

namespace ws {

std::string settings_to_json(const ProfileSettings& settings);
Result<ProfileSettings> settings_from_json(const std::string& json);

/// Serializes a limited, stable subset used by the Flutter client. Keeping this
/// out of domain/model.h preserves the dependency direction of the core.
std::string settings_with_defaults_json(const ProfileSettings& settings);

}  // namespace ws
