#include "wordsprout/common/time.h"

#include <array>
#include <chrono>
#include <cstdio>
#include <ctime>

namespace ws {
namespace {

constexpr Timestamp kBoundaryMs = kDayBoundaryHour * kHourMs;

std::string format_civil_date(std::int64_t days_since_epoch) {
    // Howard Hinnant's civil-from-days algorithm (public domain).
    std::int64_t z = days_since_epoch + 719468;
    const std::int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    const unsigned doe = static_cast<unsigned>(z - era * 146097);
    const unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    std::int64_t year = static_cast<std::int64_t>(yoe) + era * 400;
    const unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const unsigned mp = (5 * doy + 2) / 153;
    const unsigned day = doy - (153 * mp + 2) / 5 + 1;
    const unsigned month = mp < 10 ? mp + 3 : mp - 9;
    year += (month <= 2);

    std::array<char, 16> buffer{};
    std::snprintf(buffer.data(), buffer.size(), "%04lld-%02u-%02u",
                  static_cast<long long>(year), month, day);
    return buffer.data();
}

std::int64_t floor_div(std::int64_t value, std::int64_t divisor) {
    std::int64_t quotient = value / divisor;
    if ((value % divisor != 0) && ((value < 0) != (divisor < 0))) {
        --quotient;
    }
    return quotient;
}

}  // namespace

Timestamp system_now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

std::string SystemCalendar::local_date(Timestamp utc_ms) const {
    const std::time_t seconds = static_cast<std::time_t>(floor_div(utc_ms - kBoundaryMs, 1000));
    std::tm local{};
#ifdef _WIN32
    if (localtime_s(&local, &seconds) != 0) {
#else
    if (localtime_r(&seconds, &local) == nullptr) {
#endif
        return {};
    }
    std::array<char, 16> buffer{};
    std::strftime(buffer.data(), buffer.size(), "%Y-%m-%d", &local);
    return buffer.data();
}

std::string FixedOffsetCalendar::local_date(Timestamp utc_ms) const {
    const std::int64_t shifted = utc_ms - kBoundaryMs +
                                 static_cast<std::int64_t>(offset_minutes_) * 60 * 1000;
    return format_civil_date(floor_div(shifted, kDayMs));
}

std::string format_utc_iso8601(Timestamp utc_ms) {
    const std::time_t seconds = static_cast<std::time_t>(floor_div(utc_ms, 1000));
    std::tm utc{};
#ifdef _WIN32
    gmtime_s(&utc, &seconds);
#else
    gmtime_r(&seconds, &utc);
#endif
    std::array<char, 32> buffer{};
    std::strftime(buffer.data(), buffer.size(), "%Y-%m-%dT%H:%M:%S", &utc);
    const int millis = static_cast<int>(((utc_ms % 1000) + 1000) % 1000);
    char suffix[8];
    std::snprintf(suffix, sizeof(suffix), ".%03dZ", millis);
    return std::string(buffer.data()) + suffix;
}

}  // namespace ws
