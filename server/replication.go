package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

const replicationSchema = `
CREATE TABLE IF NOT EXISTS wsr_revisions (
  row_id TEXT PRIMARY KEY, meta TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS wsr_commits (
  seq INTEGER PRIMARY KEY AUTOINCREMENT, changes TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS wsr_receipts (
  device_id TEXT NOT NULL, op_id TEXT NOT NULL, sha256 TEXT NOT NULL, result TEXT NOT NULL,
  PRIMARY KEY(device_id, op_id)
);
`

type libraryStore struct {
	db  *sql.DB
	dir string
	id  identity
}

type mutation struct {
	rowKey
	Create bool              `json:"create,omitempty"`
	Delete bool              `json:"delete,omitempty"`
	Base   map[string]string `json:"base,omitempty"`
	Values fields            `json:"values,omitempty"`
	Prompt map[string]string `json:"prompt_base,omitempty"`
}

type changeBatch struct {
	LibraryID string           `json:"library_id"`
	Epoch     string           `json:"epoch"`
	ID        string           `json:"op_id"`
	Mode      string           `json:"mode"`
	Changes   []mutation       `json:"changes"`
	Blobs     map[string]int64 `json:"blobs,omitempty"`
}

type libraryConflict struct {
	rowKey
	Unit    string      `json:"unit,omitempty"`
	Reason  string      `json:"reason"`
	Current *libraryRow `json:"current,omitempty"`
}

type batchReply struct {
	Seq         int64    `json:"seq"`
	Duplicate   bool     `json:"duplicate,omitempty"`
	HistoryOnly []string `json:"history_only,omitempty"`
}

type libraryCommit struct {
	Seq  int64        `json:"seq"`
	Rows []libraryRow `json:"rows"`
}

type changePage struct {
	After   int64           `json:"after"`
	Next    int64           `json:"next"`
	Commits []libraryCommit `json:"commits"`
}

var structural = errors.New("library constraint violation")

func openLibrary(dir string, id identity) (*libraryStore, error) {
	if err := os.MkdirAll(filepath.Join(dir, "blobs"), 0700); err != nil {
		return nil, err
	}
	db, err := sqliteFile(filepath.Join(dir, "library.sqlite3"), "rwc")
	if err != nil {
		return nil, err
	}
	var version int
	err = db.QueryRow("PRAGMA user_version").Scan(&version)
	if err == nil && version == 0 {
		err = initializeSchema(db, appSchema)
	}
	if err == nil && version == 3 {
		_, migration, found := strings.Cut(appSchema, "PRAGMA user_version = 3;")
		if found {
			err = initializeSchema(db, migration)
			version = librarySchema
		}
	}
	if err == nil && version != 0 && version != librarySchema {
		err = fmt.Errorf("unsupported service database schema %d", version)
	}
	if err == nil {
		err = initializeSchema(db, replicationSchema)
	}
	if err != nil {
		db.Close()
		return nil, err
	}
	return &libraryStore{db, dir, id}, nil
}

func librarySeq(ctx context.Context, tx *sql.Tx) (int64, error) {
	var seq int64
	err := tx.QueryRowContext(ctx, "SELECT COALESCE(MAX(seq),0) FROM wsr_commits").Scan(&seq)
	return seq, err
}

func libraryRows(ctx context.Context, tx *sql.Tx) ([]libraryRow, error) {
	live, err := collectRows(ctx, tx)
	if err != nil {
		return nil, err
	}
	meta, err := tx.QueryContext(ctx, "SELECT row_id,meta FROM wsr_revisions ORDER BY row_id")
	if err != nil {
		return nil, err
	}
	defer meta.Close()
	mapped := make(map[string]libraryRow, len(live))
	var deleted []libraryRow
	for meta.Next() {
		var key string
		var data []byte
		if err := meta.Scan(&key, &data); err != nil {
			return nil, err
		}
		var row libraryRow
		if err := json.Unmarshal(data, &row); err != nil {
			return nil, err
		}
		if row.Deleted {
			deleted = append(deleted, row)
		} else {
			mapped[key] = row
		}
	}
	if err := meta.Err(); err != nil {
		return nil, err
	}
	for i := range live {
		meta := mapped[live[i].index()]
		live[i].Revision, live[i].Versions = meta.Revision, meta.Versions
	}
	return append(live, deleted...), nil
}

func (lib *libraryStore) snapshot(ctx context.Context) (librarySnapshot, error) {
	tx, err := lib.db.BeginTx(ctx, nil)
	if err != nil {
		return librarySnapshot{}, err
	}
	defer tx.Rollback()
	seq, err := librarySeq(ctx, tx)
	if err != nil {
		return librarySnapshot{}, err
	}
	rows, err := libraryRows(ctx, tx)
	return librarySnapshot{lib.id.ServerID, lib.id.LibraryID, lib.id.Epoch, seq, rows}, err
}

func (lib *libraryStore) pull(ctx context.Context, after int64, limit int) (changePage, error) {
	tx, err := lib.db.BeginTx(ctx, nil)
	page := changePage{After: after, Next: after, Commits: []libraryCommit{}}
	if err != nil {
		return page, err
	}
	defer tx.Rollback()
	seq, err := librarySeq(ctx, tx)
	if err != nil {
		return page, err
	}
	if after > seq {
		return page, errCursor
	}
	rs, err := tx.QueryContext(ctx, "SELECT seq,changes FROM wsr_commits WHERE seq>? ORDER BY seq LIMIT ?", after, limit)
	if err != nil {
		return page, err
	}
	defer rs.Close()
	bytes := 0
	for rs.Next() {
		var commit libraryCommit
		var raw []byte
		if err := rs.Scan(&commit.Seq, &raw); err != nil {
			return page, err
		}
		if bytes+len(raw) > maxLibraryJSON/2 && len(page.Commits) > 0 {
			break
		}
		if err := json.Unmarshal(raw, &commit.Rows); err != nil {
			return page, err
		}
		page.Commits = append(page.Commits, commit)
		page.Next = commit.Seq
		bytes += len(raw)
	}
	return page, rs.Err()
}

var errCursor = errors.New("snapshot required")

func validateBatch(batch changeBatch) error {
	if !uuidPattern.MatchString(batch.ID) || len(batch.Changes) > maxMutations || len(batch.Blobs) > maxMutations ||
		(batch.Mode != "merge" && batch.Mode != "offline" && batch.Mode != "seed") {
		return errors.New("invalid batch header")
	}
	seen := make(map[string]bool, len(batch.Changes))
	for _, m := range batch.Changes {
		if !m.valid() || seen[m.index()] || (m.Delete && (m.Create || len(m.Values) != 0)) || (!m.Delete && len(m.Values) == 0) ||
			(m.Table == "daily_new_usage" && batch.Mode != "seed" && !m.Delete) ||
			(m.Delete && batch.Mode != "offline") {
			return errors.New("invalid or duplicate mutation")
		}
		seen[m.index()] = true
		item := layoutByName[m.Table]
		// Clients predating split timing omit both fields.
		if m.Create && m.Table == "review_logs" && m.Values["recall_ms"] == nil && m.Values["answer_ms"] == nil {
			m.Values.set("recall_ms", nil)
			m.Values.set("answer_ms", nil)
		}
		if m.Create && len(m.Values) != len(item.columns) {
			return errors.New("incomplete created record")
		}
		for column, raw := range m.Values {
			if !containsColumn(item, column) {
				return fmt.Errorf("unknown field %s.%s", m.Table, column)
			}
			if _, err := sqlValue(raw); err != nil {
				return err
			}
		}
	}
	for hash, size := range batch.Blobs {
		if !hashPattern.MatchString(hash) || size <= 0 || size > maxBlobBytes {
			return errors.New("invalid blob descriptor")
		}
	}
	return nil
}

func containsColumn(item layout, column string) bool {
	for _, name := range item.columns {
		if name == column {
			return true
		}
	}
	return false
}

func conflictFor(m mutation, unit, reason string, old libraryRow) libraryConflict {
	result := libraryConflict{rowKey: m.rowKey, Unit: unit, Reason: reason}
	if old.Table != "" {
		result.Current = &old
	}
	return result
}

func planBatch(before map[string]libraryRow, batch changeBatch) ([]mutation, []libraryConflict, []string) {
	work := make([]mutation, 0, len(batch.Changes))
	var disputes []libraryConflict
	activeStates := map[string]bool{}
	staleStates := map[string]bool{}
	reviews := map[string]bool{}
	requestedDeletes := map[string]bool{}
	for _, m := range batch.Changes {
		if m.Delete {
			requestedDeletes[m.index()] = true
		}
		if m.Table == "review_logs" && m.Create {
			cardID := m.Values.stringValue("card_id")
			reviews[cardID] = true
			if card, exists := before[rowKey{"cards", []string{cardID}}.index()]; batch.Mode == "offline" && exists && m.Values.integer("applied") == 1 {
				for _, unit := range promptUnits {
					if first := m.Prompt[unit]; first == "" || first != card.Versions[unit] {
						staleStates[cardID] = true
						break
					}
				}
			}
		}
	}
	remainingOwners := map[string]bool{}
	for _, row := range before {
		if row.Deleted || requestedDeletes[row.index()] {
			continue
		}
		for _, owner := range rowOwners(row) {
			remainingOwners[owner] = true
		}
	}
	for _, m := range batch.Changes {
		old, exists := before[m.index()]
		if old.Deleted {
			if !m.Delete {
				disputes = append(disputes, conflictFor(m, "", "deleted", old))
			}
			continue
		}
		if m.Create {
			if exists {
				equal := true
				for k, v := range m.Values {
					if k != "updated_at" && !bytes.Equal(old.Values[k], v) {
						equal = false
						break
					}
				}
				if !equal {
					disputes = append(disputes, conflictFor(m, "", "already_exists", old))
				}
				continue
			}
			work = append(work, m)
			if m.Table == "learning_states" {
				activeStates[m.Key[0]] = true
			}
			continue
		}
		if !exists {
			disputes = append(disputes, conflictFor(m, "", "missing", old))
			continue
		}
		if m.Delete {
			if m.Base["*"] != old.Revision {
				disputes = append(disputes, conflictFor(m, "*", "delete_stale", old))
				continue
			}
			if remainingOwners[m.index()] {
				disputes = append(disputes, conflictFor(m, "*", "child_changed", old))
			}
			work = append(work, m)
			continue
		}
		if m.Table == "learning_states" && batch.Mode == "offline" && reviews[m.Key[0]] &&
			(staleStates[m.Key[0]] || m.Base["state"] != old.Versions["state"]) {
			staleStates[m.Key[0]] = true
			continue
		}
		checked := map[string]bool{}
		for col, value := range m.Values {
			if bytes.Equal(value, old.Values[col]) {
				continue
			}
			unit := versionUnit(m.Table, col)
			if !checked[unit] && (m.Base[unit] == "" || m.Base[unit] != old.Versions[unit]) {
				disputes = append(disputes, conflictFor(m, unit, "field_changed", old))
			}
			checked[unit] = true
		}
		work = append(work, m)
		if m.Table == "learning_states" {
			activeStates[m.Key[0]] = true
		}
	}
	var historyOnly []string
	for i := range work {
		m := &work[i]
		if m.Table != "review_logs" || !m.Create || m.Values.integer("applied") == 0 {
			continue
		}
		card := m.Values.stringValue("card_id")
		_, previouslyPresent := before[rowKey{"cards", []string{card}}.index()]
		if (batch.Mode == "merge" && previouslyPresent) || (batch.Mode == "offline" &&
			(staleStates[card] || !activeStates[card])) {
			copyOf := make(fields, len(m.Values))
			for k, v := range m.Values {
				copyOf[k] = v
			}
			copyOf.set("applied", 0)
			m.Values = copyOf
			historyOnly = append(historyOnly, m.Key[0])
		}
	}
	return work, disputes, historyOnly
}

var promptUnits = []string{"term", "meaning_zh", "image", "audio_path", "archived_at"}

func promptVersions(card libraryRow) map[string]string {
	if card.Table == "" {
		return nil
	}
	versions := make(map[string]string, len(promptUnits))
	for _, unit := range promptUnits {
		versions[unit] = card.Versions[unit]
	}
	return versions
}

func rowOwners(row libraryRow) []string {
	profile, group, card := row.Values.stringValue("profile_id"), row.Values.stringValue("group_id"), row.Values.stringValue("card_id")
	if row.Table == "daily_new_usage" {
		profile = row.Key[0]
	}
	if row.Table == "learning_states" {
		card = row.Key[0]
	}
	if row.Table == "inbox_drafts" {
		group = ""
	}
	var owners []string
	for table, value := range map[string]string{"profiles": profile, "groups": group, "cards": card, "review_logs": row.Values.stringValue("log_id")} {
		if value != "" {
			owners = append(owners, rowKey{table, []string{value}}.index())
		}
	}
	return owners
}

func applyQuota(ctx context.Context, tx *sql.Tx, previous map[string]libraryRow, work []mutation) error {
	for _, m := range work {
		if m.Table != "review_logs" || m.Delete {
			continue
		}
		old := previous[m.index()]
		values := m.Values
		if !m.Create {
			values = make(fields, len(old.Values))
			for k, v := range old.Values {
				values[k] = v
			}
			for k, v := range m.Values {
				values[k] = v
			}
		}
		if values.stringValue("state_before") != "new" {
			continue
		}
		delta := values.integer("applied") - old.Values.integer("applied")
		if delta == 0 {
			continue
		}
		profile, day := values.stringValue("profile_id"), values.stringValue("local_date")
		if !datePattern.MatchString(day) {
			return structural
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO daily_new_usage(profile_id,local_date,used_count)
VALUES(?,?,max(0,?)) ON CONFLICT(profile_id,local_date) DO UPDATE SET used_count=max(0,used_count+?)`, profile, day, delta, delta)
		if err != nil {
			return err
		}
	}
	return nil
}

func (lib *libraryStore) push(ctx context.Context, device string, batch changeBatch) (batchReply, []libraryConflict, error) {
	var reply batchReply
	if batch.LibraryID != lib.id.LibraryID || batch.Epoch != lib.id.Epoch {
		return reply, nil, errScope
	}
	if err := validateBatch(batch); err != nil {
		return reply, nil, fmt.Errorf("%w: %v", errBatch, err)
	}
	data, err := json.Marshal(batch)
	if err != nil {
		return reply, nil, err
	}
	checksum := digest(string(data))
	tx, err := lib.db.BeginTx(ctx, nil)
	if err != nil {
		return reply, nil, err
	}
	defer tx.Rollback()
	var recorded string
	var stored []byte
	err = tx.QueryRowContext(ctx, "SELECT sha256,result FROM wsr_receipts WHERE device_id=? AND op_id=?", device, batch.ID).Scan(&recorded, &stored)
	if err == nil {
		if recorded != checksum {
			return reply, nil, errReplay
		}
		if err := json.Unmarshal(stored, &reply); err != nil {
			return reply, nil, err
		}
		reply.Duplicate = true
		return reply, nil, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return reply, nil, err
	}
	seq, err := librarySeq(ctx, tx)
	if err != nil {
		return reply, nil, err
	}
	if batch.Mode == "seed" && seq != 0 {
		return reply, nil, errSeed
	}
	beforeRows, err := libraryRows(ctx, tx)
	if err != nil {
		return reply, nil, err
	}
	before := keyOf(beforeRows)
	work, conflicts, historyOnly := planBatch(before, batch)
	if len(conflicts) > 0 {
		return reply, conflicts, nil
	}
	if _, err := tx.ExecContext(ctx, "PRAGMA defer_foreign_keys=ON"); err != nil {
		return reply, nil, err
	}
	// Deleting a parent can cascade. Validate against the pre-transaction rows
	// first, then release unique keys before adding or editing records.
	for _, m := range work {
		if m.Delete {
			if err := deleteRow(ctx, tx, m.rowKey); err != nil {
				return reply, nil, asConstraint(err)
			}
		}
	}
	for _, item := range layouts {
		for _, m := range work {
			if m.Delete || m.Table != item.name {
				continue
			}
			values := m.Values
			old := before[m.index()]
			if !m.Create && containsColumn(item, "updated_at") && differentFields(values, old.Values) {
				values = maps.Clone(values)
				stamp := time.Now().UnixMilli()
				if previous := old.Values.integer("updated_at"); previous >= stamp && previous < 1<<62 {
					stamp = previous + 1
				}
				values.set("updated_at", stamp)
			}
			if err := writeRow(ctx, tx, libraryRow{rowKey: m.rowKey, Values: values}, m.Create); err != nil {
				err = asConstraint(err)
				if errors.Is(err, structural) {
					return reply, []libraryConflict{conflictFor(m, "", err.Error(), before[m.index()])}, nil
				}
				return reply, nil, err
			}
		}
	}
	if batch.Mode == "offline" {
		if err := applyQuota(ctx, tx, before, work); err != nil {
			return reply, nil, asConstraint(err)
		}
	}
	after, err := collectRows(ctx, tx)
	if err != nil {
		return reply, nil, err
	}
	if err := validateLibraryMedia(after, lib.dir); err != nil {
		return reply, nil, err
	}
	profiles := 0
	for _, row := range after {
		if row.Table == "profiles" && string(row.Values["archived_at"]) == "null" {
			profiles++
		}
	}
	if profiles > 6 {
		return reply, nil, fmt.Errorf("%w: active profile limit", structural)
	}
	changes := diffRevisions(before, after, device+":"+batch.ID)
	if len(changes) > 0 {
		data, err := json.Marshal(changes)
		if err != nil {
			return reply, nil, err
		}
		if len(data) > maxLibraryJSON-4096 {
			return reply, nil, errBatch
		}
		for _, r := range changes {
			meta := r
			meta.Values = nil
			encoded, _ := json.Marshal(meta)
			if _, err := tx.ExecContext(ctx, "INSERT INTO wsr_revisions(row_id,meta) VALUES(?,?) ON CONFLICT(row_id) DO UPDATE SET meta=excluded.meta", r.index(), encoded); err != nil {
				return reply, nil, err
			}
		}
		res, err := tx.ExecContext(ctx, "INSERT INTO wsr_commits(changes) VALUES(?)", data)
		if err != nil {
			return reply, nil, err
		}
		seq, err = res.LastInsertId()
		if err != nil {
			return reply, nil, err
		}
	}
	reply = batchReply{Seq: seq, HistoryOnly: historyOnly}
	encoded, _ := json.Marshal(reply)
	if _, err := tx.ExecContext(ctx, "INSERT INTO wsr_receipts VALUES(?,?,?,?)", device, batch.ID, checksum, encoded); err != nil {
		return reply, nil, err
	}
	if err := tx.Commit(); err != nil {
		return reply, nil, asConstraint(err)
	}
	return reply, nil, nil
}

func differentFields(values, old fields) bool {
	for field, value := range values {
		if !bytes.Equal(value, old[field]) {
			return true
		}
	}
	return false
}

func diffRevisions(before map[string]libraryRow, after []libraryRow, revision string) []libraryRow {
	var changes []libraryRow
	for _, row := range after {
		old := before[row.index()]
		delete(before, row.index())
		row.Versions = make(map[string]string, len(row.Values))
		changed := false
		for field, value := range row.Values {
			unit := versionUnit(row.Table, field)
			if !bytes.Equal(value, old.Values[field]) {
				row.Versions[unit] = revision
				changed = true
			} else if row.Versions[unit] == "" {
				row.Versions[unit] = old.Versions[unit]
			}
		}
		if changed {
			row.Revision = revision
			changes = append(changes, row)
		}
	}
	for _, old := range before {
		if !old.Deleted {
			changes = append(changes, libraryRow{rowKey: old.rowKey, Revision: revision, Deleted: true})
		}
	}
	sort.Slice(changes, func(i, j int) bool { return changes[i].index() < changes[j].index() })
	return changes
}

var errBatch = errors.New("invalid batch")
var errReplay = errors.New("operation ID has different contents")
var errSeed = errors.New("library already initialized")
var errScope = errors.New("batch belongs to another library or recovery generation")

func asConstraint(err error) error {
	var code interface{ Code() int }
	if errors.As(err, &code) && code.Code()&255 == 19 {
		return fmt.Errorf("%w: %v", structural, err)
	}
	return err
}

func mediaPath(path, profile string) bool {
	parts := strings.Split(path, "/")
	return len(parts) == 4 && parts[0] == "media" && parts[1] == profile && uuidPattern.MatchString(profile) &&
		(parts[2] == "images" || parts[2] == "audio") && mediaFilename.MatchString(parts[3])
}

var mediaFilename = regexp.MustCompile(`^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+$`)

func validateLibraryMedia(rows []libraryRow, dir string) error {
	refs, err := backupMedia(rows)
	if err != nil {
		return fmt.Errorf("%w: %v", structural, err)
	}
	for _, ref := range refs {
		info, err := os.Stat(filepath.Join(dir, "blobs", ref.Hash))
		if err != nil || !info.Mode().IsRegular() || info.Size() != ref.Bytes {
			return fmt.Errorf("%w: %s", errBlob, ref.Hash)
		}
	}
	return nil
}

type mediaRef struct {
	Path  string
	Hash  string
	Bytes int64
}

var errBlob = errors.New("media blob missing")
