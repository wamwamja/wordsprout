#pragma once

#include <string>
#include <vector>

#include "wordsprout/common/result.h"
#include "wordsprout/infra/database.h"

namespace ws {

/// One headword returned by Dictionary::lookup. `translation` keeps ECDICT's
/// original multi-line Chinese text; `definition` may be empty because the
/// English gloss is optional in the source data.
struct DictionaryEntry {
    std::string word;
    std::string phonetic;
    std::string translation;
    std::string definition;
};

/// Read-only connection to the bundled ECDICT dictionary.
///
/// The dictionary lives next to the application resources and is completely
/// separate from the user database: it is never written, migrated or created
/// by the core. Missing, empty, corrupt or non-ECDICT files are not fatal;
/// open() still succeeds with available() == false and a Chinese reason so the
/// UI can fall back to manual entry.
///
/// v1.5.1 adds an optional Chinese -> English reverse index (`stardict_cn`).
/// A dictionary built before that table existed still works for headword
/// lookup; reverse lookup simply returns no rows.
class Dictionary {
public:
    Dictionary() = default;

    /// Opens `path` read-only and probes the `stardict` table plus the optional
    /// `stardict_cn` reverse index.
    static Result<Dictionary> open(const std::string& path);

    /// Exact, case-insensitive headword lookup. `raw_word` is trimmed and an
    /// empty word yields no rows. Results are ordered by word and capped at
    /// `limit`, which is clamped to 1..10. An unavailable dictionary always
    /// returns an empty list.
    Result<std::vector<DictionaryEntry>> lookup(const std::string& raw_word,
                                                int limit = 5) const;

    /// Reverse lookup by Chinese term. Exact term matches come first, then
    /// prefix matches; results are ordered by popularity and capped at `limit`
    /// (clamped to 1..10). Returns no rows when the reverse index is missing,
    /// when the dictionary is unavailable, or when `raw_term` is empty.
    Result<std::vector<DictionaryEntry>> lookup_reverse(
        const std::string& raw_term, int limit = 5) const;

    bool available() const { return available_; }
    bool supports_reverse() const { return reverse_available_; }
    const std::string& path() const { return path_; }
    const std::string& unavailable_reason() const { return unavailable_reason_; }

private:
    Database db_;
    std::string path_;
    std::string unavailable_reason_;
    std::string select_sql_;
    std::string fallback_sql_;
    std::string reverse_exact_sql_;
    std::string reverse_prefix_sql_;
    bool available_ = false;
    bool reverse_available_ = false;
};

}  // namespace ws
