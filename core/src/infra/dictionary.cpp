// Read-only ECDICT dictionary connection.
//
// This database is intentionally separate from the per-profile user database:
// it lives in the application resources, is shipped with the app, is opened
// with SQLITE_OPEN_READONLY and is never migrated or repaired by the core.
// Failures degrade to an unavailable dictionary instead of breaking the app.

#include "wordsprout/infra/dictionary.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <system_error>
#include <unordered_set>
#include <utility>

#include "wordsprout/common/strings.h"

namespace ws {
namespace {

constexpr int kMinLimit = 1;
constexpr int kMaxLimit = 10;

const char* const kFallbackHint = "；查词不可用，请手动填写释义";

struct StardictColumns {
    bool word = false;
    bool phonetic = false;
    bool translation = false;
    bool definition = false;
};

std::string trim_whitespace(const std::string& input) {
    const auto is_space = [](unsigned char ch) { return std::isspace(ch) != 0; };
    auto begin = input.begin();
    while (begin != input.end() && is_space(static_cast<unsigned char>(*begin))) {
        ++begin;
    }
    auto end = input.end();
    while (end != begin && is_space(static_cast<unsigned char>(*(end - 1)))) {
        --end;
    }
    return std::string(begin, end);
}

std::string query_prefix(const StardictColumns& columns) {
    return "SELECT word, " + std::string(columns.phonetic ? "phonetic" : "NULL") +
           ", translation, " + std::string(columns.definition ? "definition" : "NULL") +
           " FROM stardict WHERE ";
}

Result<std::vector<DictionaryEntry>> collect_entries(Statement& statement) {
    std::vector<DictionaryEntry> entries;
    while (true) {
        auto row = statement.step();
        if (!row) {
            return Result<std::vector<DictionaryEntry>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        DictionaryEntry entry;
        entry.word = statement.text(0);
        entry.phonetic = statement.text(1);
        entry.translation = statement.text(2);
        entry.definition = statement.text(3);
        entries.push_back(std::move(entry));
    }
    return Result<std::vector<DictionaryEntry>>::ok(std::move(entries));
}

Result<std::vector<DictionaryEntry>> run_query(sqlite3* db, const std::string& sql,
                                               const std::string& word, int limit) {
    Statement statement(db, sql);
    if (statement.raw() == nullptr) {
        return Result<std::vector<DictionaryEntry>>::fail(ErrorCode::kDatabase,
                                                          "ECDICT 查询语句准备失败");
    }
    if (auto status = statement.bind(1, word); !status) {
        return Result<std::vector<DictionaryEntry>>::fail(status.error());
    }
    if (auto status = statement.bind(2, limit); !status) {
        return Result<std::vector<DictionaryEntry>>::fail(status.error());
    }
    return collect_entries(statement);
}

Result<std::vector<DictionaryEntry>> run_terms_query(sqlite3* db, const std::string& sql,
                                                     const std::string& term, int limit,
                                                     bool prefix) {
    Statement statement(db, sql);
    if (statement.raw() == nullptr) {
        return Result<std::vector<DictionaryEntry>>::fail(ErrorCode::kDatabase,
                                                          "ECDICT 反查语句准备失败");
    }
    if (auto status = statement.bind(1, term); !status) {
        return Result<std::vector<DictionaryEntry>>::fail(status.error());
    }
    if (prefix) {
        // Upper bound for the index range: any term that starts with `term`
        // sorts before appending the largest code point.
        const std::string upper = term + "\xF4\x8F\xBF\xBF";
        if (auto status = statement.bind(2, upper); !status) {
            return Result<std::vector<DictionaryEntry>>::fail(status.error());
        }
        if (auto status = statement.bind(3, term); !status) {
            return Result<std::vector<DictionaryEntry>>::fail(status.error());
        }
        if (auto status = statement.bind(4, limit); !status) {
            return Result<std::vector<DictionaryEntry>>::fail(status.error());
        }
    } else if (auto status = statement.bind(2, limit); !status) {
        return Result<std::vector<DictionaryEntry>>::fail(status.error());
    }
    return collect_entries(statement);
}

}  // namespace

Result<Dictionary> Dictionary::open(const std::string& path) {
    Dictionary dictionary;
    dictionary.path_ = path;

    if (path.empty()) {
        dictionary.unavailable_reason_ =
            std::string("未配置 ECDICT 词典文件路径") + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }

    std::error_code error;
    const bool exists = std::filesystem::exists(path, error);
    if (error) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典文件无法访问：" + path + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }
    if (!exists) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典文件不存在：" + path + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }
    error.clear();
    if (!std::filesystem::is_regular_file(path, error)) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典路径不是普通文件：" + path + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }

    auto database = Database::open_read_only(path);
    if (!database) {
        const std::string detail = database.error().detail;
        dictionary.unavailable_reason_ =
            "ECDICT 词典无法以只读方式打开：" + path + "（" + detail + "）" + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }
    dictionary.db_ = std::move(*database);

    auto table = dictionary.db_.prepare(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'stardict' LIMIT 1");
    if (!table) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典无法读取表结构，可能不是有效的 SQLite 文件：" + path +
            kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }
    auto table_row = table->step();
    if (!table_row || !*table_row) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典缺少 stardict 表，不是有效的 ECDICT 数据库：" + path +
            kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }

    StardictColumns columns;
    auto info = dictionary.db_.prepare("PRAGMA table_info(stardict)");
    if (!info) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典无法读取 stardict 表结构：" + path + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }
    while (true) {
        auto column = info->step();
        if (!column) {
            break;
        }
        if (!*column) {
            break;
        }
        const std::string name = info->text(1);
        if (name == "word") {
            columns.word = true;
        } else if (name == "phonetic") {
            columns.phonetic = true;
        } else if (name == "translation") {
            columns.translation = true;
        } else if (name == "definition") {
            columns.definition = true;
        }
    }
    if (!columns.word || !columns.translation) {
        dictionary.unavailable_reason_ =
            "ECDICT 词典 stardict 表缺少 word 或 translation 列：" + path + kFallbackHint;
        return Result<Dictionary>::ok(std::move(dictionary));
    }

    const std::string prefix = query_prefix(columns);
    dictionary.select_sql_ =
        prefix +
        "word = ? COLLATE NOCASE ORDER BY word COLLATE NOCASE, word LIMIT ?";
    // ECDICT stores lowercase headwords. Keep a lower() fallback for copies
    // whose `word` column was not created with NOCASE collation.
    dictionary.fallback_sql_ =
        prefix + "lower(word) = lower(?) ORDER BY word COLLATE NOCASE, word LIMIT ?";

    auto reverse_table = dictionary.db_.prepare(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'stardict_cn' LIMIT 1");
    if (reverse_table) {
        auto reverse_row = reverse_table->step();
        if (reverse_row && *reverse_row) {
            bool term_column = false;
            bool word_column = false;
            bool rank_column = false;
            auto reverse_info = dictionary.db_.prepare("PRAGMA table_info(stardict_cn)");
            if (reverse_info) {
                while (true) {
                    auto column = reverse_info->step();
                    if (!column || !*column) {
                        break;
                    }
                    const std::string name = reverse_info->text(1);
                    if (name == "term") {
                        term_column = true;
                    } else if (name == "word") {
                        word_column = true;
                    } else if (name == "rank") {
                        rank_column = true;
                    }
                }
            }
            if (term_column && word_column && rank_column) {
                dictionary.reverse_exact_sql_ =
                    "SELECT s.word, s.phonetic, s.translation, s.definition "
                    "FROM stardict_cn c CROSS JOIN stardict s "
                    "ON s.word = c.word "
                    "WHERE c.term = ? "
                    "ORDER BY c.rank, length(s.word), s.word LIMIT ?";
                dictionary.reverse_prefix_sql_ =
                    "SELECT s.word, s.phonetic, s.translation, s.definition "
                    "FROM stardict_cn c CROSS JOIN stardict s "
                    "ON s.word = c.word "
                    "WHERE c.term >= ? AND c.term < ? AND c.term <> ? "
                    "ORDER BY length(c.term), c.rank, length(s.word), s.word "
                    "LIMIT ?";
                dictionary.reverse_available_ = true;
            }
        }
    }

    dictionary.available_ = true;
    return Result<Dictionary>::ok(std::move(dictionary));
}

Result<std::vector<DictionaryEntry>> Dictionary::lookup(const std::string& raw_word,
                                                        int limit) const {
    std::vector<DictionaryEntry> empty;
    if (!available_) {
        return Result<std::vector<DictionaryEntry>>::ok(std::move(empty));
    }

    const std::string word = trim_whitespace(raw_word);
    if (word.empty()) {
        return Result<std::vector<DictionaryEntry>>::ok(std::move(empty));
    }
    limit = std::clamp(limit, kMinLimit, kMaxLimit);

    auto primary = run_query(db_.raw(), select_sql_, word, limit);
    if (!primary) {
        return primary;
    }
    if (!primary->empty()) {
        return primary;
    }
    return run_query(db_.raw(), fallback_sql_, word, limit);
}

Result<std::vector<DictionaryEntry>> Dictionary::lookup_reverse(
    const std::string& raw_term, int limit) const {
    std::vector<DictionaryEntry> empty;
    if (!available_ || !reverse_available_) {
        return Result<std::vector<DictionaryEntry>>::ok(std::move(empty));
    }

    const std::string term = trim_whitespace(raw_term);
    if (term.empty()) {
        return Result<std::vector<DictionaryEntry>>::ok(std::move(empty));
    }
    limit = std::clamp(limit, kMinLimit, kMaxLimit);

    // A single Chinese term can map to the same headword through several
    // longer terms (苹果 -> 苹果汁/苹果酒 -> cider). Fetch extra rows so
    // de-duplication still fills the requested limit.
    const int fetch_limit = limit * 3;
    std::vector<DictionaryEntry> entries;
    std::unordered_set<std::string> seen;
    const auto room_left = [&]() {
        return entries.size() < static_cast<std::size_t>(limit);
    };

    auto exact = run_terms_query(db_.raw(), reverse_exact_sql_, term, fetch_limit, false);
    if (!exact) {
        return exact;
    }
    for (auto& entry : *exact) {
        if (!room_left()) {
            break;
        }
        if (seen.insert(ascii_lower(entry.word)).second) {
            entries.push_back(std::move(entry));
        }
    }
    if (!room_left()) {
        return Result<std::vector<DictionaryEntry>>::ok(std::move(entries));
    }

    auto prefix = run_terms_query(db_.raw(), reverse_prefix_sql_, term, fetch_limit, true);
    if (!prefix) {
        return prefix;
    }
    for (auto& entry : *prefix) {
        if (!room_left()) {
            break;
        }
        if (seen.insert(ascii_lower(entry.word)).second) {
            entries.push_back(std::move(entry));
        }
    }
    return Result<std::vector<DictionaryEntry>>::ok(std::move(entries));
}

}  // namespace ws
