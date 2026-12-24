#include "wordsprout/infra/meta_repository.h"

#include "wordsprout/common/ids.h"

namespace ws {
namespace {

std::optional<std::string> get_value(Database& db, const std::string& table,
                                     const std::string& key) {
    auto statement = db.prepare("SELECT value FROM " + table + " WHERE key = ?");
    if (!statement) {
        return std::nullopt;
    }
    if (!statement->bind(1, key)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return statement->text(0);
}

Status set_value(Database& db, const std::string& table, const std::string& key,
                 const std::string& value) {
    auto statement = db.prepare("INSERT INTO " + table +
                                "(key, value) VALUES(?, ?) "
                                "ON CONFLICT(key) DO UPDATE SET value = excluded.value");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, key);
    if (status) status = statement->bind(2, value);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

}  // namespace

std::optional<std::string> MetaRepository::get_meta(const std::string& key) {
    return get_value(db_, "app_meta", key);
}

Status MetaRepository::set_meta(const std::string& key, const std::string& value) {
    return set_value(db_, "app_meta", key, value);
}

std::optional<std::string> MetaRepository::get_setting(const std::string& key) {
    return get_value(db_, "app_settings", key);
}

Status MetaRepository::set_setting(const std::string& key, const std::string& value) {
    return set_value(db_, "app_settings", key, value);
}

std::string MetaRepository::device_id() {
    if (auto value = get_meta("device_id"); value) {
        return *value;
    }
    const std::string id = new_uuid_v7();
    set_meta("device_id", id);
    return id;
}

std::string MetaRepository::app_version() {
    return get_meta("app_version").value_or("1.0.0");
}

}  // namespace ws
