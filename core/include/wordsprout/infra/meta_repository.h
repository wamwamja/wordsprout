#pragma once

#include <optional>
#include <string>

#include "wordsprout/infra/database.h"

namespace ws {

class MetaRepository {
public:
    explicit MetaRepository(Database& db) : db_(db) {}

    std::optional<std::string> get_meta(const std::string& key);
    Status set_meta(const std::string& key, const std::string& value);
    std::optional<std::string> get_setting(const std::string& key);
    Status set_setting(const std::string& key, const std::string& value);
    std::string device_id();
    std::string app_version();

private:
    Database& db_;
};

}  // namespace ws
