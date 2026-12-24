#include "wordsprout/infra/file_lock.h"

#include <utility>
#ifdef _WIN32
#include <filesystem>
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#endif

namespace ws {

FileLock::~FileLock() { release(); }

void FileLock::release() {
    if (!held()) return;
#ifdef _WIN32
    CloseHandle(reinterpret_cast<HANDLE>(handle_));
#else
    const int fd = static_cast<int>(handle_);
    ::flock(fd, LOCK_UN);
    ::close(fd);
#endif
    handle_ = -1;
}

FileLock::FileLock(FileLock&& other) noexcept
    : handle_(std::exchange(other.handle_, -1)) {}

FileLock& FileLock::operator=(FileLock&& other) noexcept {
    if (this != &other) {
        release();
        handle_ = std::exchange(other.handle_, -1);
    }
    return *this;
}

Result<FileLock> FileLock::acquire(const std::string& path) {
#ifdef _WIN32
    const auto filename = std::filesystem::path(std::u8string(path.begin(), path.end()));
    const HANDLE file = CreateFileW(filename.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                                    nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        if (GetLastError() == ERROR_SHARING_VIOLATION) {
            return Result<FileLock>::fail(ErrorCode::kInstanceLocked,
                                          "词芽已经在另一个窗口中打开了");
        }
        return Result<FileLock>::fail(ErrorCode::kIo, "无法创建单实例锁", path);
    }
    return Result<FileLock>::ok(FileLock(reinterpret_cast<std::intptr_t>(file)));
#else
    const int fd = ::open(path.c_str(), O_CREAT | O_RDWR, 0600);
    if (fd < 0) {
        return Result<FileLock>::fail(ErrorCode::kIo, "无法创建单实例锁", path);
    }
    if (::flock(fd, LOCK_EX | LOCK_NB) != 0) {
        ::close(fd);
        return Result<FileLock>::fail(ErrorCode::kInstanceLocked,
                                      "词芽已经在另一个窗口中打开了");
    }
    return Result<FileLock>::ok(FileLock(fd));
#endif
}

}  // namespace ws
