#include "wordsprout/infra/database.h"

#include <sqlite3.h>

#include <utility>

namespace ws {

Statement::Statement(sqlite3* db, const std::string& sql) : db_(db) {
    if (sqlite3_prepare_v2(db, sql.c_str(), static_cast<int>(sql.size()), &stmt_, nullptr) !=
        SQLITE_OK) {
        stmt_ = nullptr;
    }
}

Statement::~Statement() {
    if (stmt_ != nullptr) {
        sqlite3_finalize(stmt_);
    }
}

Statement::Statement(Statement&& other) noexcept
    : stmt_(other.stmt_), db_(other.db_) {
    other.stmt_ = nullptr;
    other.db_ = nullptr;
}

Statement& Statement::operator=(Statement&& other) noexcept {
    if (this != &other) {
        if (stmt_ != nullptr) {
            sqlite3_finalize(stmt_);
        }
        stmt_ = other.stmt_;
        db_ = other.db_;
        other.stmt_ = nullptr;
        other.db_ = nullptr;
    }
    return *this;
}

Status Statement::bind_null(int index) {
    return sqlite3_bind_null(stmt_, index) == SQLITE_OK
               ? Status::ok()
               : Status::fail(ErrorCode::kDatabase, "绑定 SQL 参数失败",
                              sqlite3_errmsg(db_));
}

Status Statement::bind(int index, const std::string& value) {
    return sqlite3_bind_text(stmt_, index, value.c_str(), static_cast<int>(value.size()),
                             SQLITE_TRANSIENT) == SQLITE_OK
               ? Status::ok()
               : Status::fail(ErrorCode::kDatabase, "绑定 SQL 参数失败",
                              sqlite3_errmsg(db_));
}

Status Statement::bind(int index, std::int64_t value) {
    return sqlite3_bind_int64(stmt_, index, value) == SQLITE_OK
               ? Status::ok()
               : Status::fail(ErrorCode::kDatabase, "绑定 SQL 参数失败",
                              sqlite3_errmsg(db_));
}

Status Statement::bind(int index, double value) {
    return sqlite3_bind_double(stmt_, index, value) == SQLITE_OK
               ? Status::ok()
               : Status::fail(ErrorCode::kDatabase, "绑定 SQL 参数失败",
                              sqlite3_errmsg(db_));
}

Result<bool> Statement::step() {
    if (stmt_ == nullptr) {
        return Result<bool>::fail(ErrorCode::kDatabase, "SQL 语句未准备成功");
    }
    const int rc = sqlite3_step(stmt_);
    if (rc == SQLITE_ROW) {
        return Result<bool>::ok(true);
    }
    if (rc == SQLITE_DONE) {
        return Result<bool>::ok(false);
    }
    return Result<bool>::fail(ErrorCode::kDatabase, "执行 SQL 失败", sqlite3_errmsg(db_));
}

Status Statement::reset() {
    if (sqlite3_reset(stmt_) != SQLITE_OK) {
        return Status::fail(ErrorCode::kDatabase, "重置 SQL 语句失败", sqlite3_errmsg(db_));
    }
    sqlite3_clear_bindings(stmt_);
    return Status::ok();
}

bool Statement::is_null(int column) const {
    return sqlite3_column_type(stmt_, column) == SQLITE_NULL;
}

std::int64_t Statement::int64(int column) const {
    return sqlite3_column_int64(stmt_, column);
}

double Statement::number(int column) const {
    return sqlite3_column_double(stmt_, column);
}

std::string Statement::text(int column) const {
    const auto* raw = sqlite3_column_text(stmt_, column);
    if (raw == nullptr) {
        return {};
    }
    return std::string(reinterpret_cast<const char*>(raw),
                       static_cast<std::size_t>(sqlite3_column_bytes(stmt_, column)));
}

int Statement::column_count() const { return sqlite3_column_count(stmt_); }

std::string Statement::column_name(int column) const {
    const char* name = sqlite3_column_name(stmt_, column);
    return name == nullptr ? std::string() : std::string(name);
}

Database::~Database() { close(); }

Database::Database(Database&& other) noexcept : db_(other.db_), path_(std::move(other.path_)) {
    other.db_ = nullptr;
}

Database& Database::operator=(Database&& other) noexcept {
    if (this != &other) {
        close();
        db_ = other.db_;
        path_ = std::move(other.path_);
        other.db_ = nullptr;
    }
    return *this;
}

Result<Database> Database::open(const std::string& path) {
    Database db;
    db.path_ = path;
    const int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(path.c_str(), &db.db_, flags, nullptr) != SQLITE_OK) {
        const std::string message =
            db.db_ != nullptr ? sqlite3_errmsg(db.db_) : "无法打开数据库";
        if (db.db_ != nullptr) {
            sqlite3_close_v2(db.db_);
            db.db_ = nullptr;
        }
        return Result<Database>::fail(ErrorCode::kDatabase, "无法打开数据库", message);
    }
    sqlite3_extended_result_codes(db.db_, 1);
    return Result<Database>::ok(std::move(db));
}

Result<Database> Database::open_read_only(const std::string& path) {
    Database db;
    db.path_ = path;
    const int flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(path.c_str(), &db.db_, flags, nullptr) != SQLITE_OK) {
        const std::string message =
            db.db_ != nullptr ? sqlite3_errmsg(db.db_) : "无法打开数据库";
        if (db.db_ != nullptr) {
            sqlite3_close_v2(db.db_);
            db.db_ = nullptr;
        }
        return Result<Database>::fail(ErrorCode::kDatabase, "无法读取数据库", message);
    }
    return Result<Database>::ok(std::move(db));
}

Status Database::configure() {
    return exec(
        "PRAGMA foreign_keys = ON;"
        "PRAGMA busy_timeout = 5000;"
        "PRAGMA journal_mode = WAL;"
        "PRAGMA synchronous = FULL;");
}

Status Database::exec(const std::string& sql) {
    char* error = nullptr;
    if (sqlite3_exec(db_, sql.c_str(), nullptr, nullptr, &error) != SQLITE_OK) {
        std::string detail = error != nullptr ? error : "unknown";
        sqlite3_free(error);
        return Status::fail(ErrorCode::kDatabase, "数据库操作失败", std::move(detail));
    }
    return Status::ok();
}

Result<Statement> Database::prepare(const std::string& sql) {
    Statement statement(db_, sql);
    if (statement.raw() == nullptr) {
        return Result<Statement>::fail(ErrorCode::kDatabase, "SQL 语法错误",
                                       sqlite3_errmsg(db_));
    }
    return Result<Statement>::ok(std::move(statement));
}

Result<Statement> Database::prepare_read_only(const std::string& sql) {
    return prepare(sql);
}

Status Database::begin_immediate() { return exec("BEGIN IMMEDIATE"); }
Status Database::commit() { return exec("COMMIT"); }
Status Database::rollback() { return exec("ROLLBACK"); }

Status Database::checkpoint() {
    return exec("PRAGMA wal_checkpoint(TRUNCATE);");
}

std::int64_t Database::last_insert_rowid() const { return sqlite3_last_insert_rowid(db_); }
int Database::changes() const { return sqlite3_changes(db_); }
std::string Database::error_message() const {
    return db_ != nullptr ? sqlite3_errmsg(db_) : "database is closed";
}

void Database::close() {
    if (db_ != nullptr) {
        sqlite3_close_v2(db_);
        db_ = nullptr;
    }
}

Result<Transaction> Transaction::begin(Database& db) {
    if (auto status = db.begin_immediate(); !status) {
        return Result<Transaction>::fail(status.error());
    }
    Transaction tx(db);
    tx.active_ = true;
    return Result<Transaction>::ok(std::move(tx));
}

Transaction::Transaction(Transaction&& other) noexcept
    : db_(other.db_), active_(other.active_) {
    other.db_ = nullptr;
    other.active_ = false;
}

Transaction& Transaction::operator=(Transaction&& other) noexcept {
    if (this != &other) {
        if (active_ && db_ != nullptr) {
            db_->rollback();
        }
        db_ = other.db_;
        active_ = other.active_;
        other.db_ = nullptr;
        other.active_ = false;
    }
    return *this;
}

Transaction::~Transaction() {
    if (active_ && db_ != nullptr) {
        db_->rollback();
    }
}

Status Transaction::commit() {
    if (!active_ || db_ == nullptr) {
        return Status::fail(ErrorCode::kInvalidState, "事务已经结束");
    }
    auto status = db_->commit();
    active_ = false;
    return status;
}

}  // namespace ws
