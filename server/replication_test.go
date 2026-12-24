package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

func rowFixture(name, id string, data map[string]any) libraryRow {
	values := make(fields, len(data))
	for k, v := range data {
		values.set(k, v)
	}
	return libraryRow{rowKey: rowKey{name, []string{id}}, Values: values}
}

func sampleLibrary() ([]libraryRow, string, string, string) {
	profile, group, card := newID(), newID(), newID()
	const stamp int64 = 1000
	return []libraryRow{
		rowFixture("profiles", profile, map[string]any{"name": "家", "avatar": "🌱", "mode": "child", "settings_json": "{}", "created_at": stamp, "updated_at": stamp, "archived_at": nil}),
		rowFixture("groups", group, map[string]any{"profile_id": profile, "name": "家庭", "learning_type": "en_word", "created_at": stamp, "updated_at": stamp, "archived_at": nil}),
		rowFixture("cards", card, map[string]any{"profile_id": profile, "group_id": group, "term": "Fig", "term_normalized": "fig", "meaning_zh": "无花果", "reading": "", "image_path": nil, "image_emoji": nil, "audio_path": nil, "example": "", "note": "", "source": "", "created_at": stamp, "updated_at": stamp, "archived_at": nil}),
		rowFixture("learning_states", card, map[string]any{"profile_id": profile, "group_id": group, "state": "new", "paused_at": nil, "due_at": nil, "interval_seconds": 0, "ease": 2.5, "step": 0, "reps": 0, "lapses": 0, "last_reviewed_at": nil, "scheduler_version": "sprout-srs-1", "updated_at": stamp}),
	}, profile, group, card
}

func testLibrary(t *testing.T) (*libraryStore, librarySnapshot, string, string, string) {
	t.Helper()
	dir, id := testIdentity(t)
	lib, err := openLibrary(dir, id)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { lib.db.Close() })
	base, err := lib.snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	rows, profile, group, card := sampleLibrary()
	batch, conflicts, err := stageBackup(base, rows, "seed", "", false)
	if err != nil || len(conflicts) > 0 {
		t.Fatalf("seed stage: %v %v", err, conflicts)
	}
	reply, conflicts, err := lib.push(context.Background(), "admin", batch)
	if err != nil || len(conflicts) > 0 || reply.Seq != 1 {
		t.Fatalf("seed push: %+v %v %v", reply, err, conflicts)
	}
	base, err = lib.snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return lib, base, profile, group, card
}

func editBatch(base librarySnapshot, old libraryRow, field, value string) changeBatch {
	values := fields{}
	values.set(field, value)
	return changeBatch{ID: newID(), LibraryID: base.LibraryID, Epoch: base.Epoch, Mode: "offline", Changes: []mutation{
		{rowKey: old.rowKey, Base: map[string]string{field: old.Versions[field]}, Values: values},
	}}
}

func TestReplicationConvergenceAndConflicts(t *testing.T) {
	ctx := context.Background()
	lib, base, _, group, id := testLibrary(t)
	card := keyOf(base.Rows)[rowKey{"cards", []string{id}}.index()]
	first := editBatch(base, card, "meaning_zh", "鲜无花果")
	second := editBatch(base, card, "note", "周五买")
	conflicting := editBatch(base, card, "meaning_zh", "无花果树")
	for _, batch := range []changeBatch{first, second} {
		if _, clashes, err := lib.push(ctx, "A", batch); err != nil || len(clashes) > 0 {
			t.Fatalf("push: %v %v", err, clashes)
		}
	}
	retry, _, err := lib.push(ctx, "A", first)
	if err != nil || !retry.Duplicate || retry.Seq != 2 {
		t.Fatalf("replay: %+v %v", retry, err)
	}
	if _, conflicts, err := lib.push(ctx, "B", conflicting); err != nil || len(conflicts) != 1 || conflicts[0].Unit != "meaning_zh" {
		t.Fatalf("overlapping field: %v %v", err, conflicts)
	} else {
		resolved, err := resolveBatch(conflicting, pushFailure{"merge_conflict", conflicts}, "local")
		if err != nil {
			t.Fatal(err)
		}
		if _, conflicts, err := lib.push(ctx, "B", resolved); err != nil || len(conflicts) > 0 {
			t.Fatalf("resolved: %v %v", err, conflicts)
		}
	}
	page, err := lib.pull(ctx, base.Seq, 32)
	if err != nil || len(page.Commits) != 3 || page.Next != 4 {
		t.Fatalf("pull: %+v %v", page, err)
	}
	snapshot, err := lib.snapshot(ctx)
	if err != nil {
		t.Fatal(err)
	}
	latest := keyOf(snapshot.Rows)[card.index()]
	if latest.Values.stringValue("note") != "周五买" || latest.Values.stringValue("meaning_zh") != "无花果树" {
		t.Fatal("field merge lost data")
	}

	// A delete built without its children must not cascade over unreviewed data.
	owner := keyOf(snapshot.Rows)[rowKey{"groups", []string{group}}.index()]
	batch := changeBatch{ID: newID(), LibraryID: base.LibraryID, Epoch: base.Epoch, Mode: "offline", Changes: []mutation{
		{rowKey: owner.rowKey, Delete: true, Base: map[string]string{"*": owner.Revision}},
	}}
	if _, conflicts, err := lib.push(ctx, "A", batch); err != nil || len(conflicts) != 1 || conflicts[0].Reason != "child_changed" {
		t.Fatalf("cascade guard: %+v %v", conflicts, err)
	}
}

func reviewFor(base librarySnapshot, profile, group, card string, stamp int64) changeBatch {
	active := keyOf(base.Rows)[rowKey{"learning_states", []string{card}}.index()]
	e := rowFixture("review_logs", newID(), map[string]any{
		"card_id": card, "profile_id": profile, "group_id": group, "session_id": newID(), "session_item_id": newID(),
		"reviewed_at": stamp, "local_date": "2026-12-13", "rating": "good", "prompt_kind": "word_to_meaning",
		"due_after": stamp + 60000, "state_before": "new", "state_after": "learning", "interval_before": 0, "interval_after": 60,
		"ease_before": 2.5, "ease_after": 2.5, "elapsed_ms": nil, "scheduler_version": "sprout-srs-1", "applied": 1,
		"source": "desktop", "device_id": nil, "reverted_at": nil,
	})
	values := fields{}
	values.set("state", "learning")
	values.set("due_at", stamp+60000)
	values.set("last_reviewed_at", stamp)
	values.set("reps", 1)
	return changeBatch{ID: newID(), Mode: "offline", LibraryID: base.LibraryID, Epoch: base.Epoch, Changes: []mutation{
		{rowKey: active.rowKey, Base: map[string]string{"state": active.Versions["state"]}, Values: values},
		{rowKey: e.rowKey, Create: true, Values: e.Values, Prompt: promptVersions(keyOf(base.Rows)[rowKey{"cards", []string{card}}.index()])},
	}}
}

func TestConcurrentReviewKeepsHistoryWithoutDoubleQuota(t *testing.T) {
	ctx := context.Background()
	lib, base, profile, group, card := testLibrary(t)
	first, second := reviewFor(base, profile, group, card, 2000), reviewFor(base, profile, group, card, 3000)
	first.Changes[1].Values.set("recall_ms", 8000)
	first.Changes[1].Values.set("answer_ms", 2000)
	if _, conflicts, err := lib.push(ctx, "A", first); err != nil || len(conflicts) > 0 {
		t.Fatalf("first: %v %v", err, conflicts)
	}
	reply, conflicts, err := lib.push(ctx, "B", second)
	if err != nil || len(conflicts) > 0 || len(reply.HistoryOnly) != 1 {
		t.Fatalf("second: %+v %v %v", reply, err, conflicts)
	}
	replayed, _, err := lib.push(ctx, "B", second)
	if err != nil || !replayed.Duplicate || len(replayed.HistoryOnly) != 1 {
		t.Fatalf("review receipt replay: %+v %v", replayed, err)
	}
	snapshot, err := lib.snapshot(ctx)
	if err != nil {
		t.Fatal(err)
	}
	rows := keyOf(snapshot.Rows)
	if rows[first.Changes[1].index()].Values.integer("recall_ms") != 8000 ||
		rows[first.Changes[1].index()].Values.integer("answer_ms") != 2000 ||
		string(rows[second.Changes[1].index()].Values["recall_ms"]) != "null" {
		t.Fatal("split time must survive sync and remain null for legacy reviews")
	}
	if rows[rowKey{"learning_states", []string{card}}.index()].Values.integer("last_reviewed_at") != 2000 ||
		rows[(second.Changes[1].rowKey).index()].Values.integer("applied") != 0 ||
		rows[rowKey{"daily_new_usage", []string{profile, "2026-12-13"}}.index()].Values.integer("used_count") != 1 {
		t.Fatal("stale review should remain history without moving its due date or using quota")
	}
}

func TestReviewOfOldPromptAndTombstones(t *testing.T) {
	ctx := context.Background()
	lib, base, profile, group, card := testLibrary(t)
	original := keyOf(base.Rows)[rowKey{"cards", []string{card}}.index()]
	if _, conflicts, err := lib.push(ctx, "B", editBatch(base, original, "meaning_zh", "更新的题面")); err != nil || len(conflicts) > 0 {
		t.Fatalf("edit prompt: %v %v", err, conflicts)
	}
	grade := reviewFor(base, profile, group, card, 2000)
	if reply, conflicts, err := lib.push(ctx, "A", grade); err != nil || len(conflicts) > 0 || len(reply.HistoryOnly) != 1 {
		t.Fatalf("old prompt grade: %+v %v %v", reply, err, conflicts)
	}
	current, err := lib.snapshot(ctx)
	if err != nil {
		t.Fatal(err)
	}
	rows := keyOf(current.Rows)
	if rows[rowKey{"learning_states", []string{card}}.index()].Values.stringValue("state") != "new" {
		t.Fatal("old prompt grade moved the schedule")
	}
	remove, conflicts, err := stageBackup(current, []libraryRow{rows[rowKey{"profiles", []string{profile}}.index()]}, "offline", "", true)
	if err != nil || len(conflicts) > 0 {
		t.Fatalf("stage delete: %v %v", err, conflicts)
	}
	if _, conflicts, err := lib.push(ctx, "A", remove); err != nil || len(conflicts) > 0 {
		t.Fatalf("push delete: %v %v", err, conflicts)
	}
	if _, conflicts, err := lib.push(ctx, "B", editBatch(base, original, "note", "old edit")); err != nil || len(conflicts) != 1 || conflicts[0].Reason != "deleted" {
		t.Fatalf("stale edit revived deletion: %v %v", err, conflicts)
	}
}

func TestStudyTimingMigration(t *testing.T) {
	dir, id := testIdentity(t)
	db, err := sqliteFile(filepath.Join(dir, "library.sqlite3"), "rwc")
	if err != nil {
		t.Fatal(err)
	}
	old, _, _ := strings.Cut(appSchema, "ALTER TABLE review_logs ADD COLUMN recall_ms")
	if err := initializeSchema(db, old); err != nil {
		t.Fatal(err)
	}
	db.Close()
	lib, err := openLibrary(dir, id)
	if err != nil {
		t.Fatal(err)
	}
	defer lib.db.Close()
	var version int
	if err := lib.db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != librarySchema {
		t.Fatalf("migration: %d %v", version, err)
	}
	if _, err := lib.snapshot(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func TestBackupRoundTripAndSchema(t *testing.T) {
	raw, err := os.ReadFile("../core/src/infra/migrations.cpp")
	if err != nil {
		t.Fatal(err)
	}
	pattern := regexp.MustCompile(`(?s)constexpr char kSchemaV[0-9]+\[\] = R"sql\((.*?)\)sql";`)
	want := ""
	for _, match := range pattern.FindAllSubmatch(raw, -1) {
		want += string(match[1])
	}
	uncomment := regexp.MustCompile(`^--[^\n]*\n`).ReplaceAllString(appSchema, "")
	if want != uncomment {
		t.Fatal("embedded backup schema is out of step with the C++ migrations")
	}
	_, snapshot, _, _, card := testLibrary(t)
	path := filepath.Join(t.TempDir(), "export.zip")
	if err := exportBackup(snapshot, path, nil); err != nil {
		t.Fatal(err)
	}
	rows, err := inspectBackup(path, "")
	if err != nil {
		t.Fatal(err)
	}
	if keyOf(rows)[rowKey{"cards", []string{card}}.index()].Values.stringValue("term_normalized") != "fig" {
		t.Fatal("backup round trip lost a card")
	}
}

func TestInvalidMediaPreventsCommit(t *testing.T) {
	lib, base, profile, group, card := testLibrary(t)
	hash := digest("fake picture")
	path := "media/" + profile + "/images/" + newID() + ".png"
	old := keyOf(base.Rows)[rowKey{"cards", []string{card}}.index()]
	change := editBatch(base, old, "image_path", path)
	change.Changes[0].Base = map[string]string{"image": old.Versions["image"]}
	media := rowFixture("media", newID(), map[string]any{"profile_id": profile, "group_id": group, "card_id": card, "relative_path": path, "sha256": hash, "mime": "image/png", "bytes": 12, "created_at": 2000})
	change.Changes = append(change.Changes, mutation{rowKey: media.rowKey, Create: true, Values: media.Values})
	if _, _, err := lib.push(context.Background(), "A", change); !errors.Is(err, errBlob) {
		t.Fatalf("push with missing blob: %v", err)
	}
	stored, err := lib.snapshot(context.Background())
	if err != nil || stored.Seq != base.Seq {
		t.Fatalf("failed batch advanced the cursor: %+v %v", stored, err)
	}
}
