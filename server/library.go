package main

import (
	"context"
	"database/sql"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	_ "modernc.org/sqlite"
)

//go:embed library_schema.sql
var appSchema string

const (
	librarySchema  = 4
	maxLibraryJSON = 64 << 20
	maxBlobBytes   = 10 << 20
	maxMutations   = 100000
)

type layout struct {
	name    string
	keys    []string
	columns []string
}

func table(name, keys, columns string) layout {
	return layout{name, strings.Fields(keys), strings.Fields(columns)}
}

// This is an allowlist for the replication boundary, rather than SQLite table
// discovery. Device settings, current group, television secrets and leases stay local.
var layouts = []layout{
	table("profiles", "id", "name avatar mode settings_json created_at updated_at archived_at"),
	table("groups", "id", "profile_id name learning_type created_at updated_at archived_at"),
	table("cards", "id", "profile_id group_id term term_normalized reading meaning_zh image_path image_emoji audio_path example source note created_at updated_at archived_at"),
	table("inbox_drafts", "id", "profile_id group_id term term_normalized reading meaning_zh image_path image_emoji image_sha256 image_mime image_bytes audio_path audio_sha256 audio_mime audio_bytes example source note created_at updated_at"),
	table("learning_states", "card_id", "profile_id group_id state paused_at due_at interval_seconds ease step reps lapses last_reviewed_at scheduler_version updated_at"),
	table("review_logs", "id", "card_id profile_id group_id session_id session_item_id reviewed_at local_date rating prompt_kind due_after state_before state_after interval_before interval_after ease_before ease_after elapsed_ms scheduler_version applied source device_id reverted_at recall_ms answer_ms"),
	table("review_undos", "id", "log_id card_id profile_id group_id session_id undone_at"),
	table("daily_new_usage", "profile_id local_date", "used_count"),
	table("media", "id", "profile_id group_id card_id relative_path sha256 mime bytes created_at"),
}

var layoutByName = func() map[string]layout {
	result := make(map[string]layout, len(layouts))
	for _, item := range layouts {
		result[item.name] = item
	}
	return result
}()

type rowKey struct {
	Table string   `json:"table"`
	Key   []string `json:"key"`
}

func (key rowKey) index() string { return key.Table + "|" + strings.Join(key.Key, "|") }

type fields map[string]json.RawMessage

func (values fields) stringValue(field string) string {
	var result string
	json.Unmarshal(values[field], &result)
	return result
}

func (values fields) integer(field string) int64 {
	var result int64
	json.Unmarshal(values[field], &result)
	return result
}

func (values fields) set(field string, value any) { values[field], _ = json.Marshal(value) }

type libraryRow struct {
	rowKey
	Values   fields            `json:"values,omitempty"`
	Revision string            `json:"revision,omitempty"`
	Versions map[string]string `json:"versions,omitempty"`
	Deleted  bool              `json:"deleted,omitempty"`
}

type librarySnapshot struct {
	ServerID  string       `json:"server_id"`
	LibraryID string       `json:"library_id"`
	Epoch     string       `json:"epoch"`
	Seq       int64        `json:"seq"`
	Rows      []libraryRow `json:"rows"`
}

func keyOf(rows []libraryRow) map[string]libraryRow {
	index := make(map[string]libraryRow, len(rows))
	for _, row := range rows {
		index[row.index()] = row
	}
	return index
}

var uuidPattern = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
var datePattern = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
var hashPattern = regexp.MustCompile(`^[a-f0-9]{64}$`)

func (key rowKey) valid() bool {
	item, found := layoutByName[key.Table]
	if !found || len(key.Key) != len(item.keys) || !uuidPattern.MatchString(key.Key[0]) {
		return false
	}
	return len(key.Key) == 1 || datePattern.MatchString(key.Key[1])
}

// Coupled fields get one version, so merging never combines an old image
// path with a replacement emoji or splits a scheduler transition.
func versionUnit(table, column string) string {
	switch {
	case table == "learning_states":
		return "state"
	case table == "review_logs" && (column == "applied" || column == "reverted_at"):
		return "application"
	case (table == "cards" || table == "inbox_drafts") && strings.HasPrefix(column, "image_"):
		return "image"
	case table == "inbox_drafts" && strings.HasPrefix(column, "audio_"):
		return "audio"
	case (table == "cards" || table == "inbox_drafts") && (column == "term" || column == "term_normalized"):
		return "term"
	default:
		return column
	}
}

func sqliteFile(path, mode string) (*sql.DB, error) {
	abs, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	path = filepath.ToSlash(abs)
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	uri := url.URL{Scheme: "file", Path: path, RawQuery: "mode=" + mode}
	db, err := sql.Open("sqlite", uri.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA busy_timeout=5000;"); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}

func initializeSchema(db *sql.DB, schema string) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(schema); err != nil {
		return err
	}
	return tx.Commit()
}

type rowQuery interface {
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
}

func collectRows(ctx context.Context, db rowQuery) ([]libraryRow, error) {
	var result []libraryRow
	for _, item := range layouts {
		rows, err := selectRows(ctx, db, item)
		if err != nil {
			return nil, err
		}
		result = append(result, rows...)
	}
	return result, nil
}

func selectRows(ctx context.Context, db rowQuery, item layout) ([]libraryRow, error) {
	all := append(slices.Clone(item.keys), item.columns...)
	rs, err := db.QueryContext(ctx, "SELECT "+strings.Join(all, ",")+" FROM "+item.name+" ORDER BY "+strings.Join(item.keys, ","))
	if err != nil {
		return nil, err
	}
	defer rs.Close()
	var result []libraryRow
	for rs.Next() {
		data := make([]any, len(all))
		refs := make([]any, len(all))
		for i := range data {
			refs[i] = &data[i]
		}
		if err := rs.Scan(refs...); err != nil {
			return nil, err
		}
		row := libraryRow{rowKey: rowKey{Table: item.name}, Values: make(fields, len(item.columns))}
		for i := range item.keys {
			value, ok := data[i].(string)
			if !ok {
				return nil, fmt.Errorf("%s has an invalid primary key", item.name)
			}
			row.Key = append(row.Key, value)
		}
		if !row.rowKey.valid() {
			return nil, fmt.Errorf("%s has an invalid record ID", item.name)
		}
		for i, column := range item.columns {
			row.Values.set(column, data[i+len(item.keys)])
		}
		result = append(result, row)
	}
	return result, rs.Err()
}

func sqlValue(raw json.RawMessage) (any, error) {
	var value any
	decoder := json.NewDecoder(strings.NewReader(string(raw)))
	decoder.UseNumber()
	if err := decoder.Decode(&value); err != nil {
		return nil, err
	}
	switch v := value.(type) {
	case nil, string:
		return v, nil
	case json.Number:
		if n, err := v.Int64(); err == nil {
			return n, nil
		}
		return v.Float64()
	default:
		return nil, errors.New("expected text, number or null")
	}
}

func writeRow(ctx context.Context, tx *sql.Tx, row libraryRow, insert bool) error {
	item := layoutByName[row.Table]
	clauses := make([]string, 0, len(item.columns))
	args := make([]any, 0, len(item.columns)+len(item.keys))
	for _, col := range item.columns {
		raw, found := row.Values[col]
		if !found {
			continue
		}
		value, err := sqlValue(raw)
		if err != nil {
			return fmt.Errorf("%s.%s: %w", row.Table, col, err)
		}
		args = append(args, value)
		if insert {
			clauses = append(clauses, col)
		} else {
			clauses = append(clauses, col+"=?")
		}
	}
	if len(clauses) == 0 {
		return nil
	}
	for _, key := range row.Key {
		args = append(args, key)
	}
	if insert {
		columns := append(clauses, item.keys...)
		placeholders := strings.Repeat("?,", len(columns)-1) + "?"
		_, err := tx.ExecContext(ctx, "INSERT INTO "+item.name+"("+strings.Join(columns, ",")+") VALUES("+placeholders+")", args...)
		return err
	}
	_, err := tx.ExecContext(ctx, "UPDATE "+item.name+" SET "+strings.Join(clauses, ",")+" WHERE "+whereKey(item), args...)
	return err
}

func whereKey(item layout) string {
	return strings.Join(item.keys, "=? AND ") + "=?"
}

func deleteRow(ctx context.Context, tx *sql.Tx, key rowKey) error {
	item := layoutByName[key.Table]
	args := make([]any, len(key.Key))
	for i, value := range key.Key {
		args[i] = value
	}
	_, err := tx.ExecContext(ctx, "DELETE FROM "+item.name+" WHERE "+whereKey(item), args...)
	return err
}

func loadLocalJSON(path string, dst any) error {
	source, err := os.Open(path)
	if err != nil {
		return err
	}
	defer source.Close()
	return decodeLibraryJSON(source, dst)
}
