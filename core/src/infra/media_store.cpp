#include "wordsprout/infra/media_store.h"

#include <filesystem>
#include <fstream>
#include <iterator>
#include <system_error>
#include <utility>

#include "wordsprout/common/ids.h"
#include "wordsprout/infra/crypto.h"
#include "wordsprout/infra/zip.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

constexpr std::int64_t kMaxImageBytes = 10 * 1024 * 1024;
constexpr std::int64_t kMaxAudioBytes = 10 * 1024 * 1024;

const char* detect_image_extension(const std::string& bytes, bool allow_gif) {
    if (bytes.size() >= 8 && static_cast<unsigned char>(bytes[0]) == 0x89 &&
        bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G') {
        return "png";
    }
    if (bytes.size() >= 3 && static_cast<unsigned char>(bytes[0]) == 0xFF &&
        static_cast<unsigned char>(bytes[1]) == 0xD8 &&
        static_cast<unsigned char>(bytes[2]) == 0xFF) {
        return "jpg";
    }
    if (bytes.size() >= 12 && bytes.compare(0, 4, "RIFF") == 0 &&
        bytes.compare(8, 4, "WEBP") == 0) {
        return "webp";
    }
    if (allow_gif && bytes.size() >= 13 &&
        (bytes.compare(0, 6, "GIF87a") == 0 || bytes.compare(0, 6, "GIF89a") == 0)) {
        return "gif";
    }
    return nullptr;
}

const char* detect_audio_extension(const std::string& bytes) {
    if (bytes.size() >= 12 && bytes.compare(0, 4, "RIFF") == 0 &&
        bytes.compare(8, 4, "WAVE") == 0) {
        return "wav";
    }
    if (bytes.size() >= 12 && bytes.compare(4, 4, "ftyp") == 0) {
        return "m4a";
    }
    return nullptr;
}

bool safe_relative(const std::string& path) {
    return path.starts_with("media/") && safe_zip_path(path);
}

Result<std::string> read_file(const std::string& path, std::int64_t max_bytes) {
    std::error_code error;
    const auto status = fs::status(path, error);
    if (error || !fs::is_regular_file(status)) {
        return Result<std::string>::fail(ErrorCode::kIo, "选择的文件无法读取", path);
    }
    const auto size = fs::file_size(path, error);
    if (error) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法读取文件大小", path);
    }
    if (size == 0) {
        return Result<std::string>::fail(ErrorCode::kInvalidArgument, "选择的文件是空的");
    }
    if (static_cast<std::int64_t>(size) > max_bytes) {
        return Result<std::string>::fail(
            ErrorCode::kLimitExceeded, "文件超过 10 MB，请换一个更小的文件",
            "size=" + std::to_string(size));
    }
    std::ifstream stream(path, std::ios::binary);
    if (!stream) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法读取文件", path);
    }
    std::string bytes((std::istreambuf_iterator<char>(stream)),
                      std::istreambuf_iterator<char>());
    if (!stream.eof() && stream.fail()) {
        return Result<std::string>::fail(ErrorCode::kIo, "读取文件失败", path);
    }
    return Result<std::string>::ok(std::move(bytes));
}

}  // namespace

MediaStore::MediaStore(const AppPaths& paths, std::string generation)
    : paths_(paths), generation_(std::move(generation)) {
    media_root_ = paths_.media_root(generation_);
}

Result<MediaStore::ImportedFile> MediaStore::import_image(const ProfileId& profile,
                                                          const std::string& source_path) {
    return import(profile, source_path, "images", kMaxImageBytes, false);
}

Result<MediaStore::ImportedFile> MediaStore::import_audio(const ProfileId& profile,
                                                          const std::string& source_path) {
    return import(profile, source_path, "audio", kMaxAudioBytes, true);
}

Result<MediaStore::ImportedFile> MediaStore::import_image_thumbnail(
    const ProfileId& profile, const std::string& source_path,
    const std::string& image_relative_path) {
    if (!looks_like_uuid(profile)) {
        return Result<ImportedFile>::fail(ErrorCode::kInvalidArgument, "档案标识无效");
    }
    if (!safe_relative(image_relative_path)) {
        return Result<ImportedFile>::fail(ErrorCode::kInvalidArgument, "图片路径无效");
    }
    auto bytes = read_file(source_path, kMaxImageBytes);
    if (!bytes) {
        return Result<ImportedFile>::fail(bytes.error());
    }
    const auto extension = detect_image_extension(*bytes, /*allow_gif=*/false);
    if (!extension) {
        return Result<ImportedFile>::fail(ErrorCode::kUnsupported,
                                          "缩略图仅支持 PNG、JPEG 或 WebP");
    }
    return write_imported(image_relative_path + ".thumb." + extension, *bytes);
}

Result<MediaStore::ImportedFile> MediaStore::import(const std::string& profile,
                                                    const std::string& source_path,
                                                    const std::string& kind,
                                                    std::int64_t max_bytes, bool audio) {
    if (!looks_like_uuid(profile)) {
        return Result<ImportedFile>::fail(ErrorCode::kInvalidArgument, "档案标识无效");
    }
    auto bytes = read_file(source_path, max_bytes);
    if (!bytes) {
        return Result<ImportedFile>::fail(bytes.error());
    }
    const auto extension = audio ? detect_audio_extension(*bytes)
                                 : detect_image_extension(*bytes, /*allow_gif=*/true);
    if (!extension) {
        return Result<ImportedFile>::fail(
            ErrorCode::kUnsupported,
            audio ? "录音需要是 M4A 或 WAV 格式" : "图片仅支持 PNG、JPEG、WebP 或 GIF");
    }

    const std::string file_name = new_uuid_v7() + "." + extension;
    const std::string relative = "media/" + profile + "/" + kind + "/" + file_name;
    return write_imported(relative, *bytes);
}

Result<MediaStore::ImportedFile> MediaStore::write_imported(const std::string& relative,
                                                            const std::string& bytes) {
    const std::string absolute = paths_.absolute_path(generation_, relative);
    std::error_code error;
    fs::create_directories(fs::path(absolute).parent_path(), error);
    if (error) {
        return Result<ImportedFile>::fail(ErrorCode::kIo, "无法创建媒体目录", error.message());
    }

    const std::string temporary = absolute + ".tmp";
    {
        std::ofstream stream(temporary, std::ios::binary | std::ios::trunc);
        if (!stream) {
            return Result<ImportedFile>::fail(ErrorCode::kIo, "无法写入媒体文件", absolute);
        }
        stream.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
        stream.flush();
        if (!stream) {
            return Result<ImportedFile>::fail(ErrorCode::kIo, "写入媒体文件失败", absolute);
        }
    }
    fs::rename(temporary, absolute, error);
    if (error) {
        fs::remove(temporary);
        return Result<ImportedFile>::fail(ErrorCode::kIo, "保存媒体文件失败", error.message());
    }

    ImportedFile imported;
    imported.relative_path = relative;
    imported.absolute_path = absolute;
    imported.sha256 = sha256_hex(bytes);
    imported.mime = mime_for_path(relative);
    imported.bytes = static_cast<std::int64_t>(bytes.size());
    return Result<ImportedFile>::ok(std::move(imported));
}

std::string MediaStore::mime_for_path(const std::string& relative_path) {
    const auto extension = fs::path(relative_path).extension().string();
    if (extension == ".png") return "image/png";
    if (extension == ".jpg" || extension == ".jpeg") return "image/jpeg";
    if (extension == ".webp") return "image/webp";
    if (extension == ".gif") return "image/gif";
    if (extension == ".m4a") return "audio/mp4";
    if (extension == ".wav") return "audio/wav";
    return "application/octet-stream";
}

std::string MediaStore::absolute_path(const std::string& relative_path) const {
    return paths_.absolute_path(generation_, relative_path);
}

bool MediaStore::exists(const std::string& relative_path) const {
    if (!safe_relative(relative_path)) {
        return false;
    }
    std::error_code error;
    return fs::is_regular_file(absolute_path(relative_path), error);
}

Status MediaStore::remove(const std::string& relative_path) const {
    if (!safe_relative(relative_path)) {
        return Status::fail(ErrorCode::kInvalidArgument, "媒体路径无效");
    }
    std::error_code error;
    fs::remove(absolute_path(relative_path), error);
    if (error) {
        return Status::fail(ErrorCode::kIo, "无法删除媒体文件", error.message());
    }
    return Status::ok();
}

Result<std::string> MediaStore::file_sha256(const std::string& relative_path) const {
    if (!safe_relative(relative_path)) {
        return Result<std::string>::fail(ErrorCode::kInvalidArgument, "媒体路径无效");
    }
    return sha256_file(absolute_path(relative_path));
}

}  // namespace ws
