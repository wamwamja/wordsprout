#include <catch_amalgamated.hpp>

#include <ctime>

#include "wordsprout/common/time.h"

using namespace ws;

namespace {

Timestamp utc(int year, int month, int day, int hour, int minute = 0) {
    std::tm value{};
    value.tm_year = year - 1900;
    value.tm_mon = month - 1;
    value.tm_mday = day;
    value.tm_hour = hour;
    value.tm_min = minute;
    value.tm_isdst = 0;
#ifdef _WIN32
    return static_cast<Timestamp>(_mkgmtime(&value)) * 1000;
#else
    return static_cast<Timestamp>(timegm(&value)) * 1000;
#endif
}

}  // namespace

TEST_CASE("product day starts at 04:00 local time", "[calendar]") {
    FixedOffsetCalendar shanghai(480);  // UTC+8

    // Local 03:59 on Nov 21 is 19:59 UTC on Nov 20.
    CHECK(shanghai.local_date(utc(2026, 11, 20, 19, 59)) == "2026-11-20");
    // Local 04:00 starts the new product day.
    CHECK(shanghai.local_date(utc(2026, 11, 20, 20, 0)) == "2026-11-21");
    CHECK(shanghai.local_date(utc(2026, 11, 20, 16, 0)) == "2026-11-20");
    CHECK(shanghai.local_date(utc(2026, 11, 20, 15, 59)) == "2026-11-20");
    CHECK(shanghai.local_date(utc(2026, 11, 21, 20, 0)) == "2026-11-22");
}

TEST_CASE("fixed offset handles negative offsets", "[calendar]") {
    FixedOffsetCalendar new_york(-300);
    // Local 03:59 on Nov 21 is 08:59 UTC (UTC-5); it belongs to Nov 20.
    CHECK(new_york.local_date(utc(2026, 11, 21, 8, 59)) == "2026-11-20");
    CHECK(new_york.local_date(utc(2026, 11, 21, 9, 0)) == "2026-11-21");
    CHECK(new_york.local_date(utc(2026, 11, 21, 3, 0)) == "2026-11-20");
}

TEST_CASE("ISO-8601 formatting is UTC", "[calendar]") {
    CHECK(format_utc_iso8601(utc(2026, 11, 21, 12, 34)) == "2026-11-21T12:34:00.000Z");
    CHECK(format_utc_iso8601(utc(2026, 11, 21, 12, 34) + 567) ==
          "2026-11-21T12:34:00.567Z");
}
