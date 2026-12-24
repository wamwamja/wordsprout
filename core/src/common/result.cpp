#include "wordsprout/common/result.h"

namespace ws {

Error make_error(ErrorCode code, std::string message, std::string detail) {
    return Error{code, std::move(message), std::move(detail)};
}

const char* error_code_name(ErrorCode code) {
    switch (code) {
        case ErrorCode::kOk:
            return "ok";
        case ErrorCode::kInvalidArgument:
            return "invalid_argument";
        case ErrorCode::kNotFound:
            return "not_found";
        case ErrorCode::kConflict:
            return "conflict";
        case ErrorCode::kDuplicate:
            return "duplicate";
        case ErrorCode::kArchived:
            return "archived";
        case ErrorCode::kPaused:
            return "paused";
        case ErrorCode::kNotDue:
            return "not_due";
        case ErrorCode::kDatabase:
            return "database";
        case ErrorCode::kIo:
            return "io";
        case ErrorCode::kUnsupported:
            return "unsupported";
        case ErrorCode::kLimitExceeded:
            return "limit_exceeded";
        case ErrorCode::kInvalidState:
            return "invalid_state";
        case ErrorCode::kBackupInvalid:
            return "backup_invalid";
        case ErrorCode::kRestartRequired:
            return "restart_required";
        case ErrorCode::kInstanceLocked:
            return "instance_locked";
        case ErrorCode::kInternal:
            return "internal";
    }
    return "unknown";
}

}  // namespace ws
