#include "wordsprout/common/ids.h"

#include <array>
#include <chrono>
#include <cstdio>
#include <random>

namespace ws {
namespace {

std::mt19937_64& random_engine() {
    thread_local std::mt19937_64 engine([] {
        std::random_device device;
        std::seed_seq seed{device(), device(), device(), device(),
                           device(), device(), device(), device()};
        return std::mt19937_64(seed);
    }());
    return engine;
}

void write_hex(std::string& out, std::uint64_t value, int digits) {
    static constexpr char kHex[] = "0123456789abcdef";
    for (int shift = (digits - 1) * 4; shift >= 0; shift -= 4) {
        out.push_back(kHex[(value >> shift) & 0xFU]);
    }
}

bool is_hex(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

}  // namespace

std::string new_uuid_v7() {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto millis =
        std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    const std::uint64_t timestamp = static_cast<std::uint64_t>(millis) & 0xFFFFFFFFFFFFULL;

    // 12-bit monotonic counter in rand_a keeps ids generated in the same
    // millisecond distinct and ordered.
    static thread_local std::uint16_t counter =
        static_cast<std::uint16_t>(random_engine()() & 0x0FFF);
    counter = static_cast<std::uint16_t>((counter + 1) & 0x0FFF);

    const std::uint64_t rand_b = random_engine()() & 0x3FFFFFFFFFFFFFFFULL;

    std::string out;
    out.reserve(36);
    write_hex(out, timestamp >> 16, 8);
    out.push_back('-');
    write_hex(out, timestamp & 0xFFFFULL, 4);
    out.push_back('-');
    write_hex(out, (0x7ULL << 12) | counter, 4);
    out.push_back('-');
    // variant 0b10 in the two most significant bits of the fourth group.
    write_hex(out, 0x8000ULL | ((rand_b >> 48) & 0x3FFFULL), 4);
    out.push_back('-');
    write_hex(out, rand_b & 0xFFFFFFFFFFFFULL, 12);
    return out;
}

bool looks_like_uuid(std::string_view value) {
    if (value.size() != 36) {
        return false;
    }
    for (std::size_t i = 0; i < value.size(); ++i) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (value[i] != '-') {
                return false;
            }
        } else if (!is_hex(value[i])) {
            return false;
        }
    }
    return true;
}

}  // namespace ws
