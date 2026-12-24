#include "wordsprout/infra/app_paths.h"

#ifndef _WIN32
#include <fcntl.h>
#include <unistd.h>
#endif

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <system_error>
#include <vector>

#include "wordsprout/common/ids.h"
#include "wordsprout/common/strings.h"
#include "wordsprout/infra/durable_file.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

Status io_error(const std::string& message, const std::error_code& error) {
    return Status::fail(ErrorCode::kIo, message, error.message());
}

bool is_generation_name(const std::string& name) {
    return looks_like_uuid(name);
}

Result<std::string> read_small_file(const fs::path& path) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法读取文件", path.string());
    }
    std::string content((std::istreambuf_iterator<char>(stream)),
                        std::istreambuf_iterator<char>());
    return Result<std::string>::ok(trim(content));
}

}  // namespace

Result<AppPaths> AppPaths::create(const std::string& root) {
    std::error_code error;
    const fs::path root_path(root);
    fs::create_directories(root_path / "data", error);
    if (error) {
        return Result<AppPaths>::fail(ErrorCode::kIo, "无法创建数据目录", error.message());
    }
    fs::create_directories(root_path / "backups", error);
    if (error) {
        return Result<AppPaths>::fail(ErrorCode::kIo, "无法创建备份目录", error.message());
    }
    fs::create_directories(root_path / "logs", error);
    if (error) {
        return Result<AppPaths>::fail(ErrorCode::kIo, "无法创建日志目录", error.message());
    }
    return Result<AppPaths>::ok(AppPaths(root));
}

std::string AppPaths::current_pointer_path() const { return (fs::path(root_) / "current").string(); }
std::string AppPaths::restore_journal_path() const {
    return (fs::path(root_) / "restore.json").string();
}
std::string AppPaths::data_root() const { return (fs::path(root_) / "data").string(); }
std::string AppPaths::generation_dir(const std::string& generation) const {
    return (fs::path(root_) / "data" / generation).string();
}
std::string AppPaths::database_path(const std::string& generation) const {
    return (fs::path(generation_dir(generation)) / "wordsprout.db").string();
}
std::string AppPaths::media_root(const std::string& generation) const {
    return (fs::path(generation_dir(generation)) / "media").string();
}
std::string AppPaths::speech_root(const std::string& generation) const {
    return (fs::path(generation_dir(generation)) / "speech").string();
}
std::string AppPaths::backups_dir() const { return (fs::path(root_) / "backups").string(); }
std::string AppPaths::snapshots_dir() const {
    return (fs::path(root_) / "backups" / "snapshots").string();
}
std::string AppPaths::migration_snapshots_dir() const {
    return (fs::path(root_) / "backups" / "migrations").string();
}
std::string AppPaths::logs_dir() const { return (fs::path(root_) / "logs").string(); }
std::string AppPaths::lock_path() const { return (fs::path(root_) / ".lock").string(); }

std::string AppPaths::absolute_path(const std::string& generation,
                                    const std::string& relative_path) const {
    return (fs::path(generation_dir(generation)) / relative_path).string();
}

Result<std::string> AppPaths::read_current_generation() const {
    const fs::path pointer(current_pointer_path());
    if (!fs::exists(pointer)) {
        return Result<std::string>::fail(ErrorCode::kNotFound, "还没有数据目录");
    }
    auto content = read_small_file(pointer);
    if (!content) {
        return content;
    }
    if (!is_generation_name(*content)) {
        return Result<std::string>::fail(ErrorCode::kIo, "当前数据指针损坏", *content);
    }
    return content;
}

Status AppPaths::write_current_generation(const std::string& generation) const {
    if (!is_generation_name(generation)) {
        return Status::fail(ErrorCode::kInvalidArgument, "数据目录标识无效");
    }
    const fs::path pointer(current_pointer_path());
    const fs::path temporary = pointer.string() + ".tmp";
    {
        std::ofstream stream(temporary, std::ios::binary | std::ios::trunc);
        if (!stream) {
            return Status::fail(ErrorCode::kIo, "无法写入数据指针", temporary.string());
        }
        stream << generation << "\n";
        stream.flush();
        if (!stream) {
            return Status::fail(ErrorCode::kIo, "无法写入数据指针", temporary.string());
        }
    }
    std::error_code error;
    if (!flush_file(temporary)) {
        return Status::fail(ErrorCode::kIo, "无法同步数据指针", temporary.string());
    }
    durable_rename(temporary, pointer, error);
    if (error) {
        return io_error("切换数据指针失败", error);
    }
    return fsync_directory(root_);
}

std::vector<std::string> AppPaths::list_generations() const {
    std::vector<std::string> generations;
    std::error_code error;
    const fs::path data(data_root());
    if (!fs::exists(data, error)) {
        return generations;
    }
    for (const auto& entry : fs::directory_iterator(data, error)) {
        if (!entry.is_directory()) {
            continue;
        }
        const std::string name = entry.path().filename().string();
        if (is_generation_name(name)) {
            generations.push_back(name);
        }
    }
    std::sort(generations.begin(), generations.end(), [this](const std::string& a,
                                                              const std::string& b) {
        std::error_code ea;
        std::error_code eb;
        const auto ta = fs::last_write_time(generation_dir(a), ea);
        const auto tb = fs::last_write_time(generation_dir(b), eb);
        if (ea || eb) {
            return a > b;
        }
        return ta > tb;
    });
    return generations;
}

Result<std::string> AppPaths::ensure_generation() const {
    auto current = read_current_generation();
    if (current) {
        const fs::path directory = generation_dir(*current);
        if (fs::exists(directory / "wordsprout.db")) {
            return current;
        }
    }

    // Repair: prefer the newest generation that contains a database. The
    // previous pointer is never deleted.
    for (const auto& candidate : list_generations()) {
        if (fs::exists(fs::path(generation_dir(candidate)) / "wordsprout.db")) {
            if (auto status = write_current_generation(candidate); !status) {
                return Result<std::string>::fail(status.error());
            }
            return Result<std::string>::ok(candidate);
        }
    }

    const std::string generation = new_uuid_v7();
    const fs::path directory = generation_dir(generation);
    std::error_code error;
    fs::create_directories(directory / "media", error);
    if (error) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法创建数据目录", error.message());
    }
    if (auto status = write_current_generation(generation); !status) {
        return Result<std::string>::fail(status.error());
    }
    return Result<std::string>::ok(generation);
}

Status AppPaths::copy_file(const std::string& from, const std::string& to) const {
    std::error_code error;
    const fs::path destination(to);
    fs::create_directories(destination.parent_path(), error);
    if (error) {
        return io_error("无法创建目标目录", error);
    }
    fs::copy_file(from, to, fs::copy_options::overwrite_existing, error);
    if (error) {
        return io_error("复制文件失败", error);
    }
    return Status::ok();
}

Status AppPaths::move_file(const std::string& from, const std::string& to) const {
    std::error_code error;
    const fs::path destination(to);
    fs::create_directories(destination.parent_path(), error);
    if (error) {
        return io_error("无法创建目标目录", error);
    }
    fs::rename(from, to, error);
    if (error) {
        // Cross-device fallback.
        fs::copy_file(from, to, fs::copy_options::overwrite_existing, error);
        if (error) {
            return io_error("移动文件失败", error);
        }
        fs::remove(from, error);
        if (error) {
            return io_error("删除源文件失败", error);
        }
    }
    return Status::ok();
}

Status AppPaths::remove_tree(const std::string& path) const {
    std::error_code error;
    fs::remove_all(path, error);
    if (error) {
        return io_error("删除目录失败", error);
    }
    return Status::ok();
}

Status AppPaths::fsync_directory(const std::string& path) const {
#ifdef _WIN32
    // The generation and journal renames use MOVEFILE_WRITE_THROUGH. Windows
    // does not support flushing a directory handle with FlushFileBuffers.
    (void)path;
#else
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        return Status::fail(ErrorCode::kIo, "无法同步目录", path);
    }
    const int rc = ::fsync(fd);
    ::close(fd);
    if (rc != 0) {
        return Status::fail(ErrorCode::kIo, "无法同步目录", path);
    }
#endif
    return Status::ok();
}

}  // namespace ws
