#pragma once

#include <optional>
#include <string>
#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

/// Media referenced by an inbox draft. Unlike card media these rows are stored
/// on the draft itself, but the files still live in the shared media directory
/// so they can be backed up and later adopted by a card.
struct InboxMedia {
    std::string relative_path;
    std::string sha256;
};

class InboxRepository {
public:
    explicit InboxRepository(Database& db) : db_(db) {}

    Result<std::vector<InboxDraft>> list(const ProfileId& profile);
    Result<InboxDraft> get(const ProfileId& profile, const std::string& draft);
    Result<InboxDraft> find_by_term(const ProfileId& profile,
                                    const std::string& normalized_term);
    Result<InboxDraft> create(const InboxDraft& draft);
    Result<InboxDraft> update(const InboxDraft& draft);
    Status remove(const ProfileId& profile, const std::string& draft);
    Result<std::vector<std::string>> media_paths(const ProfileId& profile,
                                                 const std::string& draft);
    /// Every media file referenced by any draft, for backup export.
    Result<std::vector<InboxMedia>> list_media();

private:
    Database& db_;
};

}  // namespace ws
