#pragma once

#include <optional>
#include <string>
#include <utility>

namespace ws {

/// Stable error codes shared by the C++ core, the C ABI and the Flutter client.
/// Values are part of the ABI and must not be renumbered.
enum class ErrorCode : int {
    kOk = 0,
    kInvalidArgument = 1,
    kNotFound = 2,
    kConflict = 3,
    kDuplicate = 4,
    kArchived = 5,
    kPaused = 6,
    kNotDue = 7,
    kDatabase = 8,
    kIo = 9,
    kUnsupported = 10,
    kLimitExceeded = 11,
    kInvalidState = 12,
    kBackupInvalid = 13,
    kRestartRequired = 14,
    kInstanceLocked = 15,
    kInternal = 16,
};

struct Error {
    ErrorCode code = ErrorCode::kInternal;
    std::string message;
    std::string detail;
};

Error make_error(ErrorCode code, std::string message, std::string detail = {});

const char* error_code_name(ErrorCode code);

/// A value-or-error result. The project targets C++20, so this mirrors the
/// small subset of std::expected that the application needs.
template <typename T>
class Result {
public:
    using value_type = T;

    static Result ok(T value) { return Result(std::move(value)); }
    static Result fail(ErrorCode code, std::string message, std::string detail = {}) {
        return Result(make_error(code, std::move(message), std::move(detail)));
    }
    static Result fail(Error error) { return Result(std::move(error)); }

    bool has_value() const noexcept { return value_.has_value(); }
    explicit operator bool() const noexcept { return has_value(); }

    T& value() & { return *value_; }
    const T& value() const& { return *value_; }
    T&& value() && { return std::move(*value_); }

    T& operator*() & { return *value_; }
    const T& operator*() const& { return *value_; }
    T* operator->() { return &*value_; }
    const T* operator->() const { return &*value_; }

    const Error& error() const { return error_.value(); }

    T value_or(T fallback) const {
        return value_.has_value() ? *value_ : std::move(fallback);
    }

private:
    explicit Result(T value) : value_(std::move(value)) {}
    explicit Result(Error error) : error_(std::move(error)) {}

    std::optional<T> value_;
    std::optional<Error> error_;
};

template <>
class Result<void> {
public:
    using value_type = void;

    static Result ok() { return Result(); }
    static Result fail(ErrorCode code, std::string message, std::string detail = {}) {
        return Result(make_error(code, std::move(message), std::move(detail)));
    }
    static Result fail(Error error) { return Result(std::move(error)); }

    bool has_value() const noexcept { return !error_.has_value(); }
    explicit operator bool() const noexcept { return has_value(); }

    const Error& error() const { return error_.value(); }

private:
    Result() = default;
    explicit Result(Error error) : error_(std::move(error)) {}

    std::optional<Error> error_;
};

using Status = Result<void>;

}  // namespace ws
