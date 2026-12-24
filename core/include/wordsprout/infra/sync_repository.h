#pragma once

#include <optional>
#include <string>
#include <vector>

#include "wordsprout/domain/sync.h"
#include "wordsprout/infra/database.h"

namespace ws {

class SyncRepository {
public:
    explicit SyncRepository(Database& db) : db_(db) {}

    Result<SyncDevice> insert_device(const SyncDevice& device);
    Result<std::vector<SyncDevice>> devices();
    std::optional<SyncDevice> device(const std::string& id);
    std::optional<SyncDevice> device_by_token_hash(const std::string& token_hash);
    Status revoke_device(const std::string& id, Timestamp at);
    /// Forgets every paired TV (used when a restored backup is a new copy).
    Status remove_all();
    Status touch_device(const std::string& id, Timestamp at);

    Result<SyncLease> insert_lease(const SyncLease& lease, const std::string& batch_json);
    std::optional<SyncLease> lease(const std::string& id);
    /// Ends every not-yet-ended lease for the profile. Returns how many rows changed.
    Result<int> end_active_leases(const ProfileId& profile, Timestamp at);
    /// Ends every open lease regardless of profile (post-restore cleanup).
    Status end_all_leases(Timestamp at);
    /// Ends one lease if it is still active.
    Status end_lease(const std::string& id, Timestamp at);
    /// The lease that currently blocks another batch: not ended, not expired.
    std::optional<SyncLease> active_lease(const ProfileId& profile, Timestamp at);
    /// Most recent lease for a profile, even when expired (used by admin status).
    std::optional<SyncLease> latest_lease(const ProfileId& profile);
    std::optional<std::string> lease_batch_json(const std::string& id);

private:
    Database& db_;
};

}  // namespace ws
