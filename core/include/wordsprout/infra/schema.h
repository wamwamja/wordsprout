#pragma once

#include "wordsprout/common/result.h"
#include "wordsprout/infra/database.h"

namespace ws {

/// Compiled-in schema. Migrations are append-only: never edit a script after it
/// has shipped. PRAGMA user_version is the single version marker.
const char* schema_v1_sql();

Result<int> read_user_version(Database& db);
Status migrate(Database& db);

}  // namespace ws
