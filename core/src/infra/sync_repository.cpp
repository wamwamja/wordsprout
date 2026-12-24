#include "wordsprout/infra/sync_repository.h"

namespace ws {
namespace {

SyncDevice read_device(Statement& statement) {
    SyncDevice device;
    device.id = statement.text(0);
    device.name = statement.text(1);
    device.token_hash = statement.text(2);
    device.paired_at = statement.int64(3);
    device.last_seen_at = statement.int64(4);
    if (!statement.is_null(5)) {
        device.revoked_at = statement.int64(5);
    }
    return device;
}

SyncLease read_lease(Statement& statement) {
    SyncLease lease;
    lease.id = statement.text(0);
    lease.profile_id = statement.text(1);
    lease.group_id = statement.text(2);
    lease.device_id = statement.text(3);
    lease.created_at = statement.int64(4);
    lease.expires_at = statement.int64(5);
    if (!statement.is_null(6)) {
        lease.ended_at = statement.int64(6);
    }
    if (!statement.is_null(7)) {
        lease.card_count = static_cast<int>(statement.int64(7));
    }
    return lease;
}

constexpr char kDeviceColumns[] =
    "id, name, token_hash, paired_at, last_seen_at, revoked_at";
constexpr char kLeaseColumns[] =
    "id, profile_id, group_id, device_id, created_at, expires_at, ended_at, card_count";

}  // namespace

Result<SyncDevice> SyncRepository::insert_device(const SyncDevice& device) {
    auto statement = db_.prepare(
        "INSERT INTO sync_devices(id, name, token_hash, paired_at, last_seen_at, revoked_at) "
        "VALUES(?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<SyncDevice>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, device.id);
    if (status) status = statement->bind(index++, device.name);
    if (status) status = statement->bind(index++, device.token_hash);
    if (status) status = statement->bind(index++, device.paired_at);
    if (status) status = statement->bind(index++, device.last_seen_at);
    if (status) {
        if (device.revoked_at) {
            status = statement->bind(index++, *device.revoked_at);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (!status) {
        return Result<SyncDevice>::fail(status.error());
    }
    if (auto step = statement->step(); !step) {
        return Result<SyncDevice>::fail(step.error());
    }
    return Result<SyncDevice>::ok(device);
}

Result<std::vector<SyncDevice>> SyncRepository::devices() {
    auto statement = db_.prepare(std::string("SELECT ") + kDeviceColumns +
                                 " FROM sync_devices ORDER BY paired_at ASC, id ASC");
    if (!statement) {
        return Result<std::vector<SyncDevice>>::fail(statement.error());
    }
    std::vector<SyncDevice> result;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<SyncDevice>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        result.push_back(read_device(*statement));
    }
    return Result<std::vector<SyncDevice>>::ok(std::move(result));
}

std::optional<SyncDevice> SyncRepository::device(const std::string& id) {
    auto statement = db_.prepare(std::string("SELECT ") + kDeviceColumns +
                                 " FROM sync_devices WHERE id = ?");
    if (!statement || !statement->bind(1, id)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_device(*statement);
}

std::optional<SyncDevice> SyncRepository::device_by_token_hash(const std::string& token_hash) {
    auto statement = db_.prepare(std::string("SELECT ") + kDeviceColumns +
                                 " FROM sync_devices WHERE token_hash = ?");
    if (!statement || !statement->bind(1, token_hash)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_device(*statement);
}

Status SyncRepository::revoke_device(const std::string& id, Timestamp at) {
    auto statement = db_.prepare(
        "UPDATE sync_devices SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, at);
    if (status) status = statement->bind(2, id);
    if (!status) {
        return status;
    }
    if (auto step = statement->step(); !step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Status SyncRepository::remove_all() {
    auto statement = db_.prepare("DELETE FROM sync_devices");
    if (!statement) {
        return Status::fail(statement.error());
    }
    if (auto step = statement->step(); !step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Status SyncRepository::touch_device(const std::string& id, Timestamp at) {
    auto statement = db_.prepare("UPDATE sync_devices SET last_seen_at = ? WHERE id = ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, at);
    if (status) status = statement->bind(2, id);
    if (!status) {
        return status;
    }
    if (auto step = statement->step(); !step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Result<SyncLease> SyncRepository::insert_lease(const SyncLease& lease,
                                                const std::string& batch_json) {
    auto statement = db_.prepare(
        "INSERT INTO sync_leases(id, profile_id, group_id, device_id, created_at, expires_at, "
        "ended_at, card_count, batch_json) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<SyncLease>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, lease.id);
    if (status) status = statement->bind(index++, lease.profile_id);
    if (status) status = statement->bind(index++, lease.group_id);
    if (status) status = statement->bind(index++, lease.device_id);
    if (status) status = statement->bind(index++, lease.created_at);
    if (status) status = statement->bind(index++, lease.expires_at);
    if (status) {
        if (lease.ended_at) {
            status = statement->bind(index++, *lease.ended_at);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, lease.card_count);
    if (status) status = statement->bind(index++, batch_json);
    if (!status) {
        return Result<SyncLease>::fail(status.error());
    }
    if (auto step = statement->step(); !step) {
        return Result<SyncLease>::fail(step.error());
    }
    return Result<SyncLease>::ok(lease);
}

std::optional<SyncLease> SyncRepository::lease(const std::string& id) {
    auto statement = db_.prepare(std::string("SELECT ") + kLeaseColumns +
                                 " FROM sync_leases WHERE id = ?");
    if (!statement || !statement->bind(1, id)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_lease(*statement);
}

Result<int> SyncRepository::end_active_leases(const ProfileId& profile, Timestamp at) {
    auto statement = db_.prepare(
        "UPDATE sync_leases SET ended_at = ? WHERE profile_id = ? AND ended_at IS NULL");
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    Status status = statement->bind(1, at);
    if (status) status = statement->bind(2, profile);
    if (!status) {
        return Result<int>::fail(status.error());
    }
    if (auto step = statement->step(); !step) {
        return Result<int>::fail(step.error());
    }
    return Result<int>::ok(db_.changes());
}

Status SyncRepository::end_all_leases(Timestamp at) {
    auto statement = db_.prepare(
        "UPDATE sync_leases SET ended_at = ? WHERE ended_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    if (auto status = statement->bind(1, at); !status) {
        return status;
    }
    if (auto step = statement->step(); !step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Status SyncRepository::end_lease(const std::string& id, Timestamp at) {
    auto statement = db_.prepare(
        "UPDATE sync_leases SET ended_at = ? WHERE id = ? AND ended_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, at);
    if (status) status = statement->bind(2, id);
    if (!status) {
        return status;
    }
    if (auto step = statement->step(); !step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

std::optional<SyncLease> SyncRepository::active_lease(const ProfileId& profile, Timestamp at) {
    auto statement = db_.prepare(std::string("SELECT ") + kLeaseColumns +
                                 " FROM sync_leases WHERE profile_id = ? AND ended_at IS NULL "
                                 "AND expires_at > ? ORDER BY created_at DESC LIMIT 1");
    if (!statement) {
        return std::nullopt;
    }
    if (!statement->bind(1, profile)) {
        return std::nullopt;
    }
    if (!statement->bind(2, at)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_lease(*statement);
}

std::optional<SyncLease> SyncRepository::latest_lease(const ProfileId& profile) {
    auto statement = db_.prepare(std::string("SELECT ") + kLeaseColumns +
                                 " FROM sync_leases WHERE profile_id = ? "
                                 "ORDER BY created_at DESC LIMIT 1");
    if (!statement || !statement->bind(1, profile)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_lease(*statement);
}

std::optional<std::string> SyncRepository::lease_batch_json(const std::string& id) {
    auto statement = db_.prepare("SELECT batch_json FROM sync_leases WHERE id = ?");
    if (!statement || !statement->bind(1, id)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return statement->text(0);
}

}  // namespace ws
