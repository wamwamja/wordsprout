#pragma once

#include <cstdint>
#include <string>
#include <string_view>

namespace ws {

using ProfileId = std::string;
using GroupId = std::string;
using CardId = std::string;
using SessionId = std::string;
using SessionItemId = std::string;
using ReviewEventId = std::string;
using MediaId = std::string;

/// Generates an RFC 9562 UUIDv7 (time ordered, random tail). UUIDs are the only
/// identifiers persisted by the application; AUTOINCREMENT is intentionally not
/// used so that a future LAN sync can merge rows without remapping.
std::string new_uuid_v7();

/// Accepts the canonical 8-4-4-4-12 hexadecimal form. Used by the C ABI to
/// reject malformed ids before they reach SQLite.
bool looks_like_uuid(std::string_view value);

}  // namespace ws
