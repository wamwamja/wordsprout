#include "wordsprout/infra/zip.h"

#include <algorithm>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iterator>

#include "wordsprout/infra/crypto.h"

namespace ws {
namespace {

constexpr std::uint32_t kLocalSignature = 0x04034b50;
constexpr std::uint32_t kCentralSignature = 0x02014b50;
constexpr std::uint32_t kEndSignature = 0x06054b50;
constexpr std::uint16_t kUtf8Flag = 0x0800;
constexpr std::uint16_t kStoreMethod = 0;
constexpr std::uint64_t kMaxTotalBytes = 2ULL * 1024 * 1024 * 1024;
constexpr std::size_t kMaxEntries = 20000;

void write16(std::string& out, std::uint16_t value) {
    out.push_back(static_cast<char>(value & 0xFF));
    out.push_back(static_cast<char>((value >> 8) & 0xFF));
}

void write32(std::string& out, std::uint32_t value) {
    out.push_back(static_cast<char>(value & 0xFF));
    out.push_back(static_cast<char>((value >> 8) & 0xFF));
    out.push_back(static_cast<char>((value >> 16) & 0xFF));
    out.push_back(static_cast<char>((value >> 24) & 0xFF));
}

std::uint16_t read16(const std::string& bytes, std::size_t offset) {
    return static_cast<std::uint16_t>(
        (static_cast<unsigned char>(bytes[offset])) |
        (static_cast<unsigned char>(bytes[offset + 1]) << 8));
}

std::uint32_t read32(const std::string& bytes, std::size_t offset) {
    return static_cast<std::uint32_t>(
        (static_cast<unsigned char>(bytes[offset])) |
        (static_cast<unsigned char>(bytes[offset + 1]) << 8) |
        (static_cast<unsigned char>(bytes[offset + 2]) << 16) |
        (static_cast<unsigned char>(bytes[offset + 3]) << 24));
}

void dos_datetime(std::uint16_t& dos_time, std::uint16_t& dos_date) {
    const std::time_t now = std::time(nullptr);
    std::tm local{};
#ifdef _WIN32
    localtime_s(&local, &now);
#else
    localtime_r(&now, &local);
#endif
    dos_time = static_cast<std::uint16_t>((local.tm_hour << 11) | (local.tm_min << 5) |
                                          (local.tm_sec / 2));
    dos_date = static_cast<std::uint16_t>(((local.tm_year - 80) << 9) |
                                          ((local.tm_mon + 1) << 5) | local.tm_mday);
}

Result<std::string> read_whole_file(const std::string& path) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法读取 ZIP 文件", path);
    }
    std::string bytes((std::istreambuf_iterator<char>(stream)),
                      std::istreambuf_iterator<char>());
    if (stream.bad()) {
        return Result<std::string>::fail(ErrorCode::kIo, "读取 ZIP 文件失败", path);
    }
    return Result<std::string>::ok(std::move(bytes));
}

}  // namespace

bool safe_zip_path(const std::string& name) {
    if (name.empty() || name.size() > 512 || name.front() == '/' || name.back() == '/') {
        return false;
    }
    if (name.find('\\') != std::string::npos || name.find(':') != std::string::npos) {
        return false;
    }
#ifdef _WIN32
    if (name.find_first_of(R"(<>"|?*)") != std::string::npos ||
        std::any_of(name.begin(), name.end(), [](unsigned char ch) { return ch < 32; })) {
        return false;
    }
#endif
    std::size_t start = 0;
    while (start <= name.size()) {
        const auto end = name.find('/', start);
        const auto part = name.substr(start, end == std::string::npos ? std::string::npos : end - start);
        if (part.empty() || part == "." || part == "..") {
            return false;
        }
#ifdef _WIN32
        if (part.back() == '.' || part.back() == ' ') return false;
        auto stem = part.substr(0, part.find('.'));
        while (!stem.empty() && stem.back() == ' ') stem.pop_back();
        std::transform(stem.begin(), stem.end(), stem.begin(), [](char ch) {
            return ch >= 'a' && ch <= 'z' ? static_cast<char>(ch - 'a' + 'A') : ch;
        });
        if (stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL" ||
            stem == "CONIN$" || stem == "CONOUT$") return false;
        if (stem.starts_with("COM") || stem.starts_with("LPT")) {
            const auto number = stem.substr(3);
            if ((number.size() == 1 && number[0] >= '1' && number[0] <= '9') ||
                number == "¹" || number == "²" || number == "³") return false;
        }
#endif
        if (end == std::string::npos) {
            break;
        }
        start = end + 1;
    }
    return true;
}

Result<ZipWriter> ZipWriter::create(const std::string& path) {
    ZipWriter writer;
    writer.path_ = path;
    writer.stream_.open(path, std::ios::binary | std::ios::trunc);
    if (!writer.stream_) {
        return Result<ZipWriter>::fail(ErrorCode::kIo, "无法创建 ZIP 文件", path);
    }
    return Result<ZipWriter>::ok(std::move(writer));
}

ZipWriter::~ZipWriter() = default;

ZipWriter::ZipWriter(ZipWriter&& other) noexcept
    : stream_(std::move(other.stream_)),
      path_(std::move(other.path_)),
      offset_(other.offset_),
      entries_(std::move(other.entries_)),
      finished_(other.finished_) {}

ZipWriter& ZipWriter::operator=(ZipWriter&& other) noexcept {
    if (this != &other) {
        stream_ = std::move(other.stream_);
        path_ = std::move(other.path_);
        offset_ = other.offset_;
        entries_ = std::move(other.entries_);
        finished_ = other.finished_;
    }
    return *this;
}

Status ZipWriter::add_file(const std::string& name, const std::string& data) {
    if (finished_) {
        return Status::fail(ErrorCode::kInvalidState, "ZIP 已经结束");
    }
    if (!safe_zip_path(name)) {
        return Status::fail(ErrorCode::kInvalidArgument, "备份文件名无效", name);
    }
    if (entries_.size() >= kMaxEntries) {
        return Status::fail(ErrorCode::kLimitExceeded, "备份文件数量过多");
    }

    std::uint16_t dos_time = 0;
    std::uint16_t dos_date = 0;
    dos_datetime(dos_time, dos_date);
    const std::uint32_t checksum = crc32(data.data(), data.size());

    std::string header;
    header.reserve(30 + name.size());
    write32(header, kLocalSignature);
    write16(header, 20);
    write16(header, kUtf8Flag);
    write16(header, kStoreMethod);
    write16(header, dos_time);
    write16(header, dos_date);
    write32(header, checksum);
    write32(header, static_cast<std::uint32_t>(data.size()));
    write32(header, static_cast<std::uint32_t>(data.size()));
    write16(header, static_cast<std::uint16_t>(name.size()));
    write16(header, 0);
    header += name;

    const std::uint64_t local_offset = offset_;
    stream_.write(header.data(), static_cast<std::streamsize>(header.size()));
    stream_.write(data.data(), static_cast<std::streamsize>(data.size()));
    if (!stream_) {
        return Status::fail(ErrorCode::kIo, "写入 ZIP 失败", path_);
    }
    offset_ += header.size() + data.size();

    ZipEntry entry;
    entry.name = name;
    entry.crc32 = checksum;
    entry.compressed_size = data.size();
    entry.uncompressed_size = data.size();
    entry.local_header_offset = local_offset;
    entry.method = kStoreMethod;
    entries_.push_back(std::move(entry));
    return Status::ok();
}

Status ZipWriter::add_file_from_path(const std::string& name, const std::string& path) {
    auto bytes = read_whole_file(path);
    if (!bytes) {
        return Status::fail(bytes.error());
    }
    return add_file(name, *bytes);
}

Status ZipWriter::write_central_directory() {
    const std::uint64_t central_offset = offset_;
    for (const auto& entry : entries_) {
        std::string record;
        record.reserve(46 + entry.name.size());
        write32(record, kCentralSignature);
        write16(record, 20);  // version made by
        write16(record, 20);  // version needed
        write16(record, kUtf8Flag);
        write16(record, kStoreMethod);
        std::uint16_t dos_time = 0;
        std::uint16_t dos_date = 0;
        dos_datetime(dos_time, dos_date);
        write16(record, dos_time);
        write16(record, dos_date);
        write32(record, entry.crc32);
        write32(record, static_cast<std::uint32_t>(entry.compressed_size));
        write32(record, static_cast<std::uint32_t>(entry.uncompressed_size));
        write16(record, static_cast<std::uint16_t>(entry.name.size()));
        write16(record, 0);
        write16(record, 0);
        write16(record, 0);
        write16(record, 0);
        write32(record, 0);
        write32(record, static_cast<std::uint32_t>(entry.local_header_offset));
        record += entry.name;
        stream_.write(record.data(), static_cast<std::streamsize>(record.size()));
        if (!stream_) {
            return Status::fail(ErrorCode::kIo, "写入 ZIP 目录失败", path_);
        }
        offset_ += record.size();
    }

    std::string end;
    end.reserve(22);
    write32(end, kEndSignature);
    write16(end, 0);
    write16(end, 0);
    write16(end, static_cast<std::uint16_t>(entries_.size()));
    write16(end, static_cast<std::uint16_t>(entries_.size()));
    write32(end, static_cast<std::uint32_t>(offset_ - central_offset));
    write32(end, static_cast<std::uint32_t>(central_offset));
    write16(end, 0);
    stream_.write(end.data(), static_cast<std::streamsize>(end.size()));
    if (!stream_) {
        return Status::fail(ErrorCode::kIo, "写入 ZIP 结束标记失败", path_);
    }
    return Status::ok();
}

Status ZipWriter::finish() {
    if (finished_) {
        return Status::ok();
    }
    if (auto status = write_central_directory(); !status) {
        return status;
    }
    stream_.flush();
    if (!stream_) {
        return Status::fail(ErrorCode::kIo, "写入 ZIP 失败", path_);
    }
    finished_ = true;
    return Status::ok();
}

Result<ZipReader> ZipReader::open(const std::string& path) {
    auto bytes = read_whole_file(path);
    if (!bytes) {
        return Result<ZipReader>::fail(bytes.error());
    }
    if (bytes->size() < 22) {
        return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "备份文件不是有效的 ZIP");
    }
    const std::size_t scan_start = bytes->size() > 65557 ? bytes->size() - 65557 : 0;
    std::size_t eocd = std::string::npos;
    for (std::size_t i = bytes->size() - 22 + 1; i-- > scan_start;) {
        if (read32(*bytes, i) == kEndSignature) {
            eocd = i;
            break;
        }
    }
    if (eocd == std::string::npos) {
        return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "备份文件缺少 ZIP 目录");
    }
    const std::uint16_t count = read16(*bytes, eocd + 10);
    const std::uint32_t central_size = read32(*bytes, eocd + 12);
    const std::uint32_t central_offset = read32(*bytes, eocd + 16);
    if (count == 0 || count > kMaxEntries || central_offset > bytes->size() ||
        central_size > bytes->size() - central_offset) {
        return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "ZIP 目录损坏");
    }

    ZipReader reader;
    reader.path_ = path;
    reader.bytes_ = std::move(*bytes);
    std::size_t cursor = central_offset;
    std::uint64_t total_bytes = 0;
    for (std::uint16_t i = 0; i < count; ++i) {
        if (cursor + 46 > reader.bytes_.size() || read32(reader.bytes_, cursor) != kCentralSignature) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "ZIP 条目损坏");
        }
        const std::uint16_t flags = read16(reader.bytes_, cursor + 8);
        const std::uint16_t method = read16(reader.bytes_, cursor + 10);
        const std::uint32_t checksum = read32(reader.bytes_, cursor + 16);
        const std::uint64_t compressed = read32(reader.bytes_, cursor + 20);
        const std::uint64_t uncompressed = read32(reader.bytes_, cursor + 24);
        const std::uint16_t name_length = read16(reader.bytes_, cursor + 28);
        const std::uint16_t extra_length = read16(reader.bytes_, cursor + 30);
        const std::uint16_t comment_length = read16(reader.bytes_, cursor + 32);
        const std::uint64_t local_offset = read32(reader.bytes_, cursor + 42);
        const std::size_t next = cursor + 46 + name_length + extra_length + comment_length;
        if (next > reader.bytes_.size() || local_offset + 30 > reader.bytes_.size()) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "ZIP 条目越界");
        }
        if (flags & 0x0001) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "不支持加密的 ZIP");
        }
        ZipEntry entry;
        entry.name = reader.bytes_.substr(cursor + 46, name_length);
        entry.crc32 = checksum;
        entry.compressed_size = compressed;
        entry.uncompressed_size = uncompressed;
        entry.local_header_offset = local_offset;
        entry.method = method;
        if (!safe_zip_path(entry.name)) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "备份中包含不安全的路径",
                                           entry.name);
        }
        if (method != kStoreMethod) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "不支持的 ZIP 压缩方式",
                                           entry.name);
        }
        total_bytes += uncompressed;
        if (total_bytes > kMaxTotalBytes) {
            return Result<ZipReader>::fail(ErrorCode::kBackupInvalid, "备份解压后过大");
        }
        reader.entries_.push_back(std::move(entry));
        cursor = next;
    }
    return Result<ZipReader>::ok(std::move(reader));
}

ZipReader::~ZipReader() = default;

ZipReader::ZipReader(ZipReader&& other) noexcept
    : path_(std::move(other.path_)),
      bytes_(std::move(other.bytes_)),
      entries_(std::move(other.entries_)) {}

ZipReader& ZipReader::operator=(ZipReader&& other) noexcept {
    if (this != &other) {
        path_ = std::move(other.path_);
        bytes_ = std::move(other.bytes_);
        entries_ = std::move(other.entries_);
    }
    return *this;
}

const ZipEntry* ZipReader::find(const std::string& name) const {
    for (const auto& entry : entries_) {
        if (entry.name == name) {
            return &entry;
        }
    }
    return nullptr;
}

Result<std::string> ZipReader::read(const std::string& name) {
    const ZipEntry* entry = find(name);
    if (entry == nullptr) {
        return Result<std::string>::fail(ErrorCode::kNotFound, "备份中缺少文件", name);
    }
    return read_at(*entry);
}

Result<std::string> ZipReader::read(const ZipEntry& entry) { return read_at(entry); }

Result<std::string> ZipReader::read_at(const ZipEntry& entry) {
    const std::size_t local = static_cast<std::size_t>(entry.local_header_offset);
    if (local + 30 > bytes_.size() || read32(bytes_, local) != kLocalSignature) {
        return Result<std::string>::fail(ErrorCode::kBackupInvalid, "ZIP 本地头损坏");
    }
    const std::uint16_t name_length = read16(bytes_, local + 26);
    const std::uint16_t extra_length = read16(bytes_, local + 28);
    const std::size_t data_offset = local + 30 + name_length + extra_length;
    if (data_offset > bytes_.size() ||
        entry.compressed_size > bytes_.size() - data_offset) {
        return Result<std::string>::fail(ErrorCode::kBackupInvalid, "ZIP 数据越界");
    }
    std::string data = bytes_.substr(data_offset, static_cast<std::size_t>(entry.compressed_size));
    if (crc32(data.data(), data.size()) != entry.crc32) {
        return Result<std::string>::fail(ErrorCode::kBackupInvalid, "备份文件校验失败",
                                         entry.name);
    }
    return Result<std::string>::ok(std::move(data));
}

}  // namespace ws
