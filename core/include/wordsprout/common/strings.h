#pragma once

#include <string>
#include <string_view>
#include <vector>

namespace ws {

/// Trims ASCII and common Unicode whitespace at both ends. The returned view
/// aliases the input.
std::string_view trim_view(std::string_view text);

std::string trim(std::string_view text);

/// Lowercases ASCII A-Z only. Product terms are English words, so this avoids a
/// full Unicode case-folding dependency while still being deterministic.
std::string ascii_lower(std::string_view text);

bool starts_with(std::string_view text, std::string_view prefix);
bool ends_with(std::string_view text, std::string_view suffix);

/// Replaces a value that is only whitespace with an empty string.
std::string normalized_optional(std::string_view text);

std::vector<std::string> split(std::string_view text, char separator);

/// Escapes a value for use inside a SQLite LIKE pattern with ESCAPE '\'.
std::string escape_like(std::string_view text);

}  // namespace ws
