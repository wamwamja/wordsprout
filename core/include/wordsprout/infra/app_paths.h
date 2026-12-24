#pragma once

#include <string>
#include <utility>
#include <vector>

#include "wordsprout/common/result.h"

namespace ws {

/// Resolves the on-disk layout described in product design 9.3:
///
///   WordSprout/
///     current                  generation pointer
///     restore.json             restore journal (only while switching)
///     data/{generation_id}/wordsprout.db
///     data/{generation_id}/media/{profile_id}/...
///     backups/
///     logs/
class AppPaths {
public:
    AppPaths() = default;
    static Result<AppPaths> create(const std::string& root);

    const std::string& root() const { return root_; }
    std::string current_pointer_path() const;
    std::string restore_journal_path() const;
    std::string data_root() const;
    std::string generation_dir(const std::string& generation) const;
    std::string database_path(const std::string& generation) const;
    std::string media_root(const std::string& generation) const;
    /// Cached offline speech clips; regenerable, so they stay out of backups.
    std::string speech_root(const std::string& generation) const;
    std::string backups_dir() const;
    std::string snapshots_dir() const;
    std::string migration_snapshots_dir() const;
    std::string logs_dir() const;
    std::string lock_path() const;

    /// Joins a database-relative media path (for example
    /// `media/{profile}/images/{uuid}.png`) with the generation directory.
    std::string absolute_path(const std::string& generation,
                              const std::string& relative_path) const;

    Result<std::string> read_current_generation() const;
    Status write_current_generation(const std::string& generation) const;

    /// Returns the current generation, creating the first one when the data
    /// directory is empty. A pointer to a missing directory is repaired by
    /// selecting the newest valid generation, never by deleting data.
    Result<std::string> ensure_generation() const;

    /// Lists generation directories, newest first.
    std::vector<std::string> list_generations() const;

    Status copy_file(const std::string& from, const std::string& to) const;
    Status move_file(const std::string& from, const std::string& to) const;
    Status remove_tree(const std::string& path) const;
    Status fsync_directory(const std::string& path) const;

private:
    explicit AppPaths(std::string root) : root_(std::move(root)) {}
    std::string root_;
};

}  // namespace ws
