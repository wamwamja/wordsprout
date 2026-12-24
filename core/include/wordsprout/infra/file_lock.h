#pragma once

#include <cstdint>
#include <string>

#include "wordsprout/common/result.h"

namespace ws {

/// Advisory per-user lock preventing two processes from opening the same data
/// directory. The lock is released automatically when the process exits.
class FileLock {
public:
    FileLock() = default;
    ~FileLock();
    FileLock(const FileLock&) = delete;
    FileLock& operator=(const FileLock&) = delete;
    FileLock(FileLock&& other) noexcept;
    FileLock& operator=(FileLock&& other) noexcept;

    static Result<FileLock> acquire(const std::string& path);
    bool held() const { return handle_ != -1; }

private:
    explicit FileLock(std::intptr_t handle) : handle_(handle) {}
    void release();
    std::intptr_t handle_ = -1;
};

}  // namespace ws
