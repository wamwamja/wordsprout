#pragma once

#include <string>
#include <vector>

namespace ws {

/// One exact headword from the offline ECDICT dictionary. `translation` keeps
/// ECDICT's original multi-line Chinese text; the UI splits it into candidates.
struct DictionarySense {
    std::string word;
    std::string phonetic;
    std::string translation;
    std::string definition;
};

/// Result of an in-form lookup. An unavailable dictionary is not an error: the
/// UI keeps the form usable and lets the parent type the meaning by hand.
struct DictionaryLookup {
    bool available = false;
    std::string path;
    std::string reason;
    std::string query;  // trimmed input
    /// "en-zh" for a headword lookup, "zh-en" when the query contains CJK.
    std::string direction = "en-zh";
    std::vector<DictionarySense> entries;
};

}  // namespace ws
