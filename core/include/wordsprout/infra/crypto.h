#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

#include "wordsprout/common/result.h"

namespace ws {

class Sha256 {
public:
    Sha256();
    void update(const void* data, std::size_t size);
    void update(const std::string& data);
    std::string hex_digest();

private:
    void transform(const std::uint8_t* block);
    std::uint32_t state_[8];
    std::uint64_t bit_length_ = 0;
    std::uint8_t buffer_[64];
    std::size_t buffer_size_ = 0;
    bool finalized_ = false;
};

std::string sha256_hex(const std::string& data);
Result<std::string> sha256_file(const std::string& path);

std::uint32_t crc32(const void* data, std::size_t size, std::uint32_t seed = 0);

}  // namespace ws
