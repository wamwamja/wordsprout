#pragma once

#include <cstdint>
#include <fstream>
#include <string>
#include <vector>

#include "wordsprout/common/result.h"

namespace ws {

struct ZipEntry {
    std::string name;
    std::uint32_t crc32 = 0;
    std::uint64_t compressed_size = 0;
    std::uint64_t uncompressed_size = 0;
    std::uint64_t local_header_offset = 0;
    std::uint16_t method = 0;
};

/// Minimal ZIP writer using the STORE method. It is deliberately small: backups
/// contain SQLite files and already-compressed media, and avoiding a compression
/// dependency keeps the core build self-contained.
class ZipWriter {
public:
    static Result<ZipWriter> create(const std::string& path);
    ~ZipWriter();
    ZipWriter(ZipWriter&& other) noexcept;
    ZipWriter& operator=(ZipWriter&& other) noexcept;
    ZipWriter(const ZipWriter&) = delete;
    ZipWriter& operator=(const ZipWriter&) = delete;

    Status add_file(const std::string& name, const std::string& data);
    Status add_file_from_path(const std::string& name, const std::string& path);
    Status finish();

private:
    ZipWriter() = default;
    Status write_central_directory();

    std::ofstream stream_;
    std::string path_;
    std::uint64_t offset_ = 0;
    std::vector<ZipEntry> entries_;
    bool finished_ = false;
};

class ZipReader {
public:
    static Result<ZipReader> open(const std::string& path);
    ~ZipReader();
    ZipReader(ZipReader&& other) noexcept;
    ZipReader& operator=(ZipReader&& other) noexcept;
    ZipReader(const ZipReader&) = delete;
    ZipReader& operator=(const ZipReader&) = delete;

    const std::vector<ZipEntry>& entries() const { return entries_; }
    Result<std::string> read(const ZipEntry& entry);
    Result<std::string> read(const std::string& name);
    const ZipEntry* find(const std::string& name) const;

private:
    ZipReader() = default;
    Result<std::string> read_at(const ZipEntry& entry);

    std::string path_;
    std::string bytes_;
    std::vector<ZipEntry> entries_;
};

/// Rejects absolute paths, drive letters, backslashes and `..` components.
bool safe_zip_path(const std::string& name);

}  // namespace ws
