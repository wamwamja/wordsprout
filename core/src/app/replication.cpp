#include "wordsprout/app/core.h"

#include <algorithm>
#include <filesystem>
#include <map>
#include <sstream>
#include <string_view>
#include <vector>

#include "nlohmann/json.hpp"
#include "sqlite3.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/infra/crypto.h"

namespace fs = std::filesystem;
namespace ws {
namespace {
using Json = nlohmann::json;
constexpr auto kReplicaMeta = "library_replica_v1";
constexpr std::int64_t kMaxBlobBytes = 10 * 1024 * 1024;

struct Table {
    std::string name;
    std::vector<std::string> key;
    std::vector<std::string> fields;
};

std::vector<std::string> names(const std::string& columns) {
    std::istringstream input(columns);
    std::vector<std::string> result;
    for (std::string column; input >> column;) {
        result.push_back(std::move(column));
    }
    return result;
}

const std::vector<Table>& tables() {
    static const std::vector<Table> value = {
        {"profiles", {"id"}, names("name avatar mode settings_json created_at updated_at archived_at")},
        {"groups", {"id"}, names("profile_id name learning_type created_at updated_at archived_at")},
        {"cards", {"id"}, names("profile_id group_id term term_normalized reading meaning_zh image_path image_emoji audio_path example source note created_at updated_at archived_at")},
        {"inbox_drafts", {"id"}, names("profile_id group_id term term_normalized reading meaning_zh image_path image_emoji image_sha256 image_mime image_bytes audio_path audio_sha256 audio_mime audio_bytes example source note created_at updated_at")},
        {"learning_states", {"card_id"}, names("profile_id group_id state paused_at due_at interval_seconds ease step reps lapses last_reviewed_at scheduler_version updated_at")},
        {"review_logs", {"id"}, names("card_id profile_id group_id session_id session_item_id reviewed_at local_date rating prompt_kind due_after state_before state_after interval_before interval_after ease_before ease_after elapsed_ms scheduler_version applied source device_id reverted_at recall_ms answer_ms")},
        {"review_undos", {"id"}, names("log_id card_id profile_id group_id session_id undone_at")},
        {"daily_new_usage", {"profile_id", "local_date"}, {"used_count"}},
        {"media", {"id"}, names("profile_id group_id card_id relative_path sha256 mime bytes created_at")},
    };
    return value;
}

std::string joined(const std::vector<std::string>& parts, std::string_view separator) {
    std::string result;
    for (const auto& part : parts) {
        if (!result.empty()) result += separator;
        result += part;
    }
    return result;
}

Json parsed_object(const std::string& text) {
    auto value = Json::parse(text, nullptr, false);
    return value.is_object() ? value : Json::object();
}

constexpr std::string_view kSharedSettings[] = {
    "direction", "new_per_day", "session_chunk", "extra_grades", "max_interval_days",
};

Json project_settings(const std::string& raw) {
    const auto original = parsed_object(raw);
    Json shared = Json::object();
    for (const auto name : kSharedSettings) {
        auto it = original.find(name);
        if (it != original.end()) shared[std::string(name)] = *it;
    }
    return shared;
}

Json sql_value(const Statement& stmt, int column) {
    switch (sqlite3_column_type(stmt.raw(), column)) {
        case SQLITE_INTEGER: return stmt.int64(column);
        case SQLITE_FLOAT: return stmt.number(column);
        case SQLITE_TEXT: return stmt.text(column);
        default: return nullptr;
    }
}

Status bind_json(Statement& stmt, int index, const Json& value) {
    if (value.is_null()) return stmt.bind_null(index);
    if (value.is_string()) return stmt.bind(index, value.get<std::string>());
    if (value.is_number_integer()) return stmt.bind(index, value.get<std::int64_t>());
    if (value.is_number_float()) return stmt.bind(index, value.get<double>());
    return Status::fail(ErrorCode::kInvalidArgument, "同步字段格式无效");
}

Result<Json> read_rows(Database& db) {
    Json result = Json::array();
    for (const auto& table : tables()) {
        auto query = db.prepare("SELECT " + joined(table.key, ",") + "," +
                                joined(table.fields, ",") + " FROM " + table.name +
                                " ORDER BY " + joined(table.key, ","));
        if (!query) return Result<Json>::fail(query.error());
        for (;;) {
            auto step = query->step();
            if (!step) return Result<Json>::fail(step.error());
            if (!*step) break;
            Json key = Json::array();
            Json fields = Json::object();
            int column = 0;
            for (const auto& unused : table.key) {
                (void)unused;
                key.push_back(query->text(column++));
            }
            for (const auto& field : table.fields) {
                auto value = sql_value(*query, column++);
                if (field == "settings_json" && table.name == "profiles" && value.is_string()) {
                    value = project_settings(value.get<std::string>()).dump();
                }
                fields[field] = std::move(value);
            }
            result.push_back({{"table", table.name}, {"key", std::move(key)}, {"values", std::move(fields)}});
        }
    }
    return Result<Json>::ok(std::move(result));
}

std::string row_id(const Json& row) {
    return row.value("table", "") + ":" + row.at("key").dump();
}

Status check_row(const Table& table, const Json& row) {
    const auto& key = row.at("key");
    const auto& values = row.at("values");
    if (!key.is_array() || key.size() != table.key.size() || !key[0].is_string() ||
        !looks_like_uuid(key[0].get<std::string>()) || !values.is_object() ||
        values.size() != table.fields.size()) {
        return Status::fail(ErrorCode::kInvalidArgument, "同步记录格式无效");
    }
    if (key.size() == 2 && (!key[1].is_string() || key[1].get<std::string>().size() != 10)) {
        return Status::fail(ErrorCode::kInvalidArgument, "同步日期无效");
    }
    for (const auto& field : table.fields) {
        if (!values.contains(field)) return Status::fail(ErrorCode::kInvalidArgument, "同步记录缺少字段");
    }
    return Status::ok();
}

Status write_row(Database& db, const Table& table, const Json& row, bool remove) {
    const auto& key = row.at("key");
    auto values = row.at("values");
    if (table.name == "profiles" && !remove) {
        auto old = db.prepare("SELECT settings_json FROM profiles WHERE id=?");
        if (!old) return Status::fail(old.error());
        auto status = old->bind(1, key[0].get<std::string>());
        if (!status) return status;
        auto step = old->step();
        if (!step) return Status::fail(step.error());
        auto settings = *step ? parsed_object(old->text(0)) : Json::object();
        const auto projected = parsed_object(values.at("settings_json").get<std::string>());
        for (const auto name : kSharedSettings) {
            const auto label = std::string(name);
            settings.erase(label);
            if (projected.contains(label)) settings[label] = projected.at(label);
        }
        values["settings_json"] = settings.dump();
    }
    std::string sql;
    if (remove) {
        sql = "DELETE FROM " + table.name + " WHERE " + joined(table.key, "=? AND ") + "=?";
    } else {
        std::vector<std::string> markers(table.key.size() + table.fields.size(), "?");
        auto setters = table.fields;
        for (auto& field : setters) field += "=excluded." + field;
        sql = "INSERT INTO " + table.name + "(" + joined(table.key, ",") + "," +
              joined(table.fields, ",") + ") VALUES(" + joined(markers, ",") +
              ") ON CONFLICT(" + joined(table.key, ",") + ") DO UPDATE SET " + joined(setters, ",");
    }
    auto statement = db.prepare(sql);
    if (!statement) return Status::fail(statement.error());
    int index = 1;
    for (const auto& id : key) {
        if (auto status = bind_json(*statement, index++, id); !status) return status;
    }
    if (!remove) {
        for (const auto& field : table.fields) {
            if (auto status = bind_json(*statement, index++, values.at(field)); !status) return status;
        }
    }
    auto step = statement->step();
    return step ? Status::ok() : Status::fail(step.error());
}

bool safe_media(const std::string& path, const std::string& profile) {
    if (!looks_like_uuid(profile) || path.find('\\') != std::string::npos ||
        path.find(':') != std::string::npos) return false;
    const auto prefix = "media/" + profile + "/";
    if (!path.starts_with(prefix)) return false;
    auto rest = path.substr(prefix.size());
    if (rest.starts_with("images/")) rest.erase(0, 7);
    else if (rest.starts_with("audio/")) rest.erase(0, 6);
    else return false;
    return !rest.empty() && rest.front() != '.' && rest.find('/') == std::string::npos &&
           rest.find("..") == std::string::npos;
}

Status materialize(const fs::path& blobs, const fs::path& generation,
                   const std::string& path, const std::string& profile,
                   const std::string& hash, std::int64_t size) {
    if (path.empty()) return Status::ok();
    if (!safe_media(path, profile) || hash.size() != 64 ||
        hash.find_first_not_of("0123456789abcdef") != std::string::npos ||
        size < 1 || size > kMaxBlobBytes) {
        return Status::fail(ErrorCode::kInvalidArgument, "同步媒体路径或摘要无效");
    }
    const auto target = generation / path;
    std::error_code ec;
    if (fs::exists(target, ec)) {
        auto existing = sha256_file(target.string());
        if (existing && *existing == hash) return Status::ok();
        return Status::fail(ErrorCode::kConflict, "本机已存在同路径的不同媒体");
    }
    const auto source = blobs / hash;
    if (fs::file_size(source, ec) != static_cast<std::uintmax_t>(size) || ec) {
        return Status::fail(ErrorCode::kIo, "同步媒体尚未下载完整");
    }
    auto actual = sha256_file(source.string());
    if (!actual || *actual != hash) return Status::fail(ErrorCode::kIo, "同步媒体校验失败");
    fs::create_directories(target.parent_path(), ec);
    if (ec) return Status::fail(ErrorCode::kIo, "无法创建同步媒体目录");
    auto temp = target;
    temp += "." + new_uuid_v7() + ".sync";
    fs::copy_file(source, temp, ec);
    if (!ec) fs::rename(temp, target, ec);
    if (ec) {
        std::error_code ignored;
        fs::remove(temp, ignored);
        return Status::fail(ErrorCode::kIo, "无法保存同步媒体");
    }
    return Status::ok();
}

std::string nullable_string(const Json& values, const std::string& field) {
    auto it = values.find(field);
    return it != values.end() && it->is_string() ? it->get<std::string>() : "";
}

Status install_media(const Json& rows, const fs::path& blobs, const fs::path& generation) {
    for (const auto& row : rows) {
        const auto name = row.value("table", "");
        const auto& values = row.at("values");
        if (name == "media") {
            auto status = materialize(blobs, generation, nullable_string(values, "relative_path"),
                                      nullable_string(values, "profile_id"), nullable_string(values, "sha256"),
                                      values.value("bytes", std::int64_t{0}));
            if (!status) return status;
        } else if (name == "inbox_drafts") {
            for (const std::string type : {"image", "audio"}) {
                auto status = materialize(blobs, generation, nullable_string(values, type + "_path"),
                                          nullable_string(values, "profile_id"), nullable_string(values, type + "_sha256"),
                                          values.value(type + "_bytes", std::int64_t{0}));
                if (!status) return status;
            }
        }
    }
    return Status::ok();
}

bool same_content(Json previous, Json desired) {
    previous.erase("updated_at");
    desired.erase("updated_at");
    return previous == desired;
}
}  // namespace

Result<Json> Core::replica_capture() {
    auto rows = read_rows(*db_);
    if (!rows) return Result<Json>::fail(rows.error());
    auto state = parsed_object(meta_->get_meta(kReplicaMeta).value_or("{}"));
    if (state.value("owner", "") != device_id()) state = Json::object();
    const auto digest = sha256_hex(rows->dump());
    return Result<Json>::ok(Json{
        {"rows", std::move(*rows)}, {"digest", digest}, {"state", std::move(state)},
        {"media_root", paths_.generation_dir(generation_)},
        {"blob_dir", (fs::path(paths_.root()) / "replication-blobs").string()},
    });
}

Status Core::replica_commit(const Json& request) {
    auto current = read_rows(*db_);
    if (!current) return Status::fail(current.error());
    if (sha256_hex(current->dump()) != request.value("expected", "")) {
        return Status::fail(ErrorCode::kConflict, "本机词库刚刚发生变化，请重试同步");
    }
    auto state = request.at("state");
    if (!state.is_object()) return Status::fail(ErrorCode::kInvalidArgument, "同步状态格式无效");
    state["owner"] = device_id();
    const bool apply = request.contains("rows");
    if (!apply) return meta_->set_meta(kReplicaMeta, state.dump());

    const auto& desired = request.at("rows");
    if (!desired.is_array() || desired.size() > 200000) {
        return Status::fail(ErrorCode::kInvalidArgument, "同步词库格式或大小无效");
    }
    std::map<std::string, const Json*> before, after;
    for (const auto& row : *current) before.emplace(row_id(row), &row);
    // Previously stored change pages may contain v3 rows.
    std::deque<Json> upgraded;
    for (const auto& input : desired) {
        const Json* normalized = &input;
        if (input.value("table", "") == "review_logs" && input.at("values").is_object() &&
            !input["values"].contains("recall_ms") && !input["values"].contains("answer_ms")) {
            auto& row = upgraded.emplace_back(input);
            row["values"]["recall_ms"] = nullptr;
            row["values"]["answer_ms"] = nullptr;
            normalized = &row;
        }
        const auto& row = *normalized;
        auto table = std::find_if(tables().begin(), tables().end(), [&](const Table& item) {
            return item.name == row.value("table", "");
        });
        if (table == tables().end()) return Status::fail(ErrorCode::kInvalidArgument, "未知同步表");
        if (auto status = check_row(*table, row); !status) return status;
        if (!after.emplace(row_id(row), &row).second) {
            return Status::fail(ErrorCode::kInvalidArgument, "同步词库有重复记录");
        }
    }
    if (auto status = install_media(desired, fs::path(paths_.root()) / "replication-blobs",
                                    paths_.generation_dir(generation_)); !status) return status;
    auto tx = Transaction::begin(*db_);
    if (!tx) return Status::fail(tx.error());
    if (auto status = db_->exec("PRAGMA defer_foreign_keys=ON"); !status) return status;
    bool changed = false;
    for (auto table = tables().rbegin(); table != tables().rend(); ++table) {
        for (const auto& [key, row] : before) {
            if (row->at("table") != table->name || after.contains(key)) continue;
            if (auto status = write_row(*db_, *table, *row, true); !status) return status;
            changed = true;
        }
    }
    for (const auto& table : tables()) {
        for (const auto& [key, row] : after) {
            if (row->at("table") != table.name) continue;
            auto old = before.find(key);
            if (old != before.end() && same_content(old->second->at("values"), row->at("values"))) continue;
            if (auto status = write_row(*db_, table, *row, false); !status) return status;
            changed = true;
        }
    }
    if (auto status = meta_->set_meta(kReplicaMeta, state.dump()); !status) return status;
    if (auto status = tx->commit(); !status) return status;
    if (changed) {
        sessions_.clear();
        invalidate_media_cache();
    }
    return Status::ok();
}
}  // namespace ws
