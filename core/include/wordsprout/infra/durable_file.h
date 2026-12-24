#pragma once

#include <filesystem>
#include <system_error>

namespace ws {

bool flush_file(const std::filesystem::path& path);
void durable_rename(const std::filesystem::path& from, const std::filesystem::path& to,
                    std::error_code& error);

}  // namespace ws
