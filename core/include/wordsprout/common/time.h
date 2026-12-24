#pragma once

#include <cstdint>
#include <string>

namespace ws {

/// UTC milliseconds since the Unix epoch. Every persisted timestamp uses this
/// representation; local dates are derived at the edge (quota, history).
using Timestamp = std::int64_t;

constexpr Timestamp kSecondMs = 1000;
constexpr Timestamp kMinuteMs = 60 * kSecondMs;
constexpr Timestamp kHourMs = 60 * kMinuteMs;
constexpr Timestamp kDayMs = 24 * kHourMs;

/// The product day starts at 04:00 local time (see product design 8.4).
constexpr int kDayBoundaryHour = 4;

Timestamp system_now_ms();

/// Converts an instant to the product-local `YYYY-MM-DD` day.
class Calendar {
public:
    virtual ~Calendar() = default;
    virtual std::string local_date(Timestamp utc_ms) const = 0;
};

/// Uses the host time zone database. Safe for concurrent use.
class SystemCalendar final : public Calendar {
public:
    std::string local_date(Timestamp utc_ms) const override;
};

/// Deterministic calendar for tests and for hosts where a fixed offset is
/// required. `offset_minutes` is east of UTC (Asia/Shanghai = 480).
class FixedOffsetCalendar final : public Calendar {
public:
    explicit FixedOffsetCalendar(int offset_minutes) : offset_minutes_(offset_minutes) {}
    std::string local_date(Timestamp utc_ms) const override;

private:
    int offset_minutes_;
};

/// Formats UTC milliseconds as an ISO-8601 instant. Used in manifests and logs.
std::string format_utc_iso8601(Timestamp utc_ms);

}  // namespace ws
