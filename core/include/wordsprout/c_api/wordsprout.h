#ifndef WORDSPROUT_C_API_H
#define WORDSPROUT_C_API_H

/*
 * Stable C ABI for the WordSprout core, used by Flutter through dart:ffi.
 *
 * Conventions:
 *   - All strings are UTF-8.
 *   - Every call that can fail reports through WsError (code + owned strings).
 *   - Returned char* strings are owned by the caller and must be released with
 *     ws_string_free; errors with ws_error_free.
 *   - The core owns SQLite and all business rules. The UI must not open the
 *     database directly.
 *   - Calls are serialized by the core; still, call from one Dart isolate.
 */

#include <stdint.h>

#if defined(_WIN32)
#if defined(WORDSROUT_BUILD_SHARED)
#define WS_API __declspec(dllexport)
#else
#define WS_API
#endif
#else
#define WS_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WsCore WsCore;

typedef struct WsError {
    int code;        /* ws::ErrorCode; 0 means success */
    char* message;   /* owned; may be NULL */
    char* detail;    /* owned; may be NULL */
} WsError;

/* Returns the core version string (static storage). */
WS_API const char* ws_core_version(void);

/*
 * Opens the data directory. `app_version` may be NULL (defaults to 1.0.0).
 * On success returns a core handle; on failure returns NULL and fills `error`.
 */
WS_API WsCore* ws_core_open(const char* data_root, const char* app_version, WsError* error);

/*
 * v1.1 open with an explicit read-only ECDICT database. `dictionary_path` may
 * be NULL or empty; the UI then keeps manual entry available. `ws_core_open`
 * remains equivalent to passing an empty dictionary path.
 */
WS_API WsCore* ws_core_open_v2(const char* data_root, const char* app_version,
                               const char* dictionary_path, WsError* error);

/* Releases the core and its database connection. NULL is safe. */
WS_API void ws_core_close(WsCore* core);

/*
 * Dispatches a JSON command. Returns an owned JSON result string on success.
 * On failure returns NULL and fills `error`. Unknown methods are errors.
 */
WS_API char* ws_core_call(WsCore* core, const char* method, const char* request_json,
                          WsError* error);

WS_API void ws_string_free(char* value);
WS_API void ws_error_free(WsError* error);

#ifdef __cplusplus
}  /* extern "C" */
#endif

#endif /* WORDSPROUT_C_API_H */
