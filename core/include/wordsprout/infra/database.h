#pragma once

#include <cstdint>
#include <string>

#include "wordsprout/common/result.h"

struct sqlite3;
struct sqlite3_stmt;

namespace ws {

/// Thin RAII wrapper around sqlite3_stmt. All values cross the boundary as
/// UTF-8 text, integers, doubles or NULL; no STL types reach SQLite.
class Statement {
public:
    Statement() = default;
    Statement(sqlite3* db, const std::string& sql);
    ~Statement();

    Statement(const Statement&) = delete;
    Statement& operator=(const Statement&) = delete;
    Statement(Statement&& other) noexcept;
    Statement& operator=(Statement&& other) noexcept;

    Status bind_null(int index);
    Status bind(int index, const std::string& value);
    Status bind(int index, std::int64_t value);
    Status bind(int index, int value) {
        return bind(index, static_cast<std::int64_t>(value));
    }
    Status bind(int index, double value);

    /// true when a row is available, false when execution finished.
    Result<bool> step();
    Status reset();

    bool is_null(int column) const;
    std::int64_t int64(int column) const;
    double number(int column) const;
    std::string text(int column) const;
    int column_count() const;
    std::string column_name(int column) const;

    sqlite3_stmt* raw() const { return stmt_; }

private:
    sqlite3_stmt* stmt_ = nullptr;
    sqlite3* db_ = nullptr;
};

class Database {
public:
    Database() = default;
    ~Database();

    Database(const Database&) = delete;
    Database& operator=(const Database&) = delete;
    Database(Database&& other) noexcept;
    Database& operator=(Database&& other) noexcept;

    static Result<Database> open(const std::string& path);
    static Result<Database> open_read_only(const std::string& path);

    /// Applies the project PRAGMAs: foreign_keys, busy_timeout, WAL,
    /// synchronous=FULL.
    Status configure();

    Status exec(const std::string& sql);
    Result<Statement> prepare(const std::string& sql);
    Result<Statement> prepare_read_only(const std::string& sql);
    Status begin_immediate();
    Status commit();
    Status rollback();
    Status checkpoint();

    std::int64_t last_insert_rowid() const;
    int changes() const;
    std::string error_message() const;
    bool is_open() const { return db_ != nullptr; }
    const std::string& path() const { return path_; }
    sqlite3* raw() const { return db_; }

    void close();

private:
    sqlite3* db_ = nullptr;
    std::string path_;
};

/// BEGIN IMMEDIATE ... COMMIT, rolling back on destruction when not committed.
class Transaction {
public:
    static Result<Transaction> begin(Database& db);

    Transaction(const Transaction&) = delete;
    Transaction& operator=(const Transaction&) = delete;
    Transaction(Transaction&& other) noexcept;
    Transaction& operator=(Transaction&& other) noexcept;
    ~Transaction();

    Status commit();

private:
    explicit Transaction(Database& db) : db_(&db) {}
    Database* db_ = nullptr;
    bool active_ = false;
};

}  // namespace ws
