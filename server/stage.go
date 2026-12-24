package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
)

type backupMapping map[string]map[string]string

func remapBackup(rows []libraryRow, current map[string]libraryRow, mapping backupMapping) error {
	original := keyOf(rows)
	for table, ids := range mapping {
		if table != "profiles" && table != "groups" && table != "cards" {
			return fmt.Errorf("unsupported mapping for %s", table)
		}
		for source, target := range ids {
			from := original[rowKey{table, []string{source}}.index()]
			to := current[rowKey{table, []string{target}}.index()]
			if from.Table == "" || to.Table == "" || to.Deleted {
				return fmt.Errorf("cannot map %s %s to %s", table, source, target)
			}
		}
	}
	keys := map[string]bool{}
	references := map[string]string{"profile_id": "profiles", "group_id": "groups", "card_id": "cards"}
	for i := range rows {
		row := &rows[i]
		profile := row.Values.stringValue("profile_id")
		for col, table := range references {
			if target := mapping[table][row.Values.stringValue(col)]; target != "" {
				row.Values.set(col, target)
			}
		}
		if target := mapping["profiles"][profile]; target != "" {
			from, to := "media/"+profile+"/", "media/"+target+"/"
			for _, column := range []string{"image_path", "audio_path", "relative_path"} {
				if value := row.Values.stringValue(column); strings.HasPrefix(value, from) {
					row.Values.set(column, to+strings.TrimPrefix(value, from))
				}
			}
		}
		keyTable := row.Table
		switch keyTable {
		case "daily_new_usage":
			keyTable = "profiles"
		case "learning_states":
			keyTable = "cards"
		}
		if target := mapping[keyTable][row.Key[0]]; target != "" {
			row.Key = append([]string(nil), row.Key...)
			row.Key[0] = target
		}
		if keys[row.index()] {
			return fmt.Errorf("mapping combines two source rows into %s", row.index())
		}
		keys[row.index()] = true
	}
	return nil
}

func stageBackup(base librarySnapshot, rows []libraryRow, mode, prefer string, removeMissing bool) (changeBatch, []libraryConflict, error) {
	batch := changeBatch{ID: newID(), Mode: mode, LibraryID: base.LibraryID, Epoch: base.Epoch, Blobs: map[string]int64{}}
	if (mode != "seed" && mode != "merge" && mode != "offline") ||
		(prefer != "" && (mode != "merge" || (prefer != "server" && prefer != "backup"))) ||
		(removeMissing && mode != "offline") || (mode == "seed" && base.Seq != 0) {
		return batch, nil, errors.New("invalid staging mode or preference")
	}
	before := keyOf(base.Rows)
	incoming := keyOf(rows)
	natural := map[string]libraryRow{}
	for _, row := range base.Rows {
		if key := naturalKey(row); key != "" {
			natural[key] = row
		}
	}
	var conflicts []libraryConflict
	for _, row := range rows {
		if row.Table == "daily_new_usage" && mode != "seed" {
			continue
		}
		old, exists := before[row.index()]
		m := mutation{rowKey: row.rowKey}
		if old.Deleted {
			if !(mode == "merge" && prefer == "server") {
				conflicts = append(conflicts, conflictFor(m, "", "deleted", old))
			}
			continue
		}
		if !exists {
			if key := naturalKey(row); mode == "merge" && key != "" {
				if existing, found := natural[key]; found && existing.index() != row.index() {
					conflicts = append(conflicts, conflictFor(m, "", "different_id_same_name_or_term", existing))
					continue
				}
			}
			m.Create, m.Values = true, row.Values
			if row.Table == "review_logs" && mode == "offline" {
				m.Prompt = promptVersions(before[rowKey{"cards", []string{row.Values.stringValue("card_id")}}.index()])
			}
			batch.Changes = append(batch.Changes, m)
			continue
		}
		m.Values, m.Base = fields{}, map[string]string{}
		units := map[string]bool{}
		for field, value := range row.Values {
			if field == "updated_at" || bytes.Equal(value, old.Values[field]) {
				continue
			}
			if mode == "merge" && row.Table == "review_logs" && (field == "applied" || field == "reverted_at") {
				continue
			}
			units[versionUnit(row.Table, field)] = true
		}
		if mode == "merge" && (prefer == "" || row.Table == "review_logs" || row.Table == "review_undos") {
			for unit := range units {
				conflicts = append(conflicts, conflictFor(m, unit, "existing_value_differs", old))
			}
			continue
		}
		if mode == "merge" && prefer == "server" {
			continue
		}
		for field, value := range row.Values {
			unit := versionUnit(row.Table, field)
			if !units[unit] {
				continue
			}
			m.Values[field] = value
			m.Base[unit] = old.Versions[unit]
		}
		if len(m.Values) != 0 {
			batch.Changes = append(batch.Changes, m)
		}
	}
	if removeMissing {
		for _, old := range base.Rows {
			if _, exists := incoming[old.index()]; old.Deleted || exists {
				continue
			}
			if old.Table == "daily_new_usage" && incoming[rowKey{"profiles", []string{old.Key[0]}}.index()].Table != "" {
				continue
			}
			batch.Changes = append(batch.Changes, mutation{rowKey: old.rowKey, Delete: true, Base: map[string]string{"*": old.Revision}})
		}
	}
	// Transport only media necessary for new or changed references.
	for _, m := range batch.Changes {
		row := incoming[m.index()]
		switch row.Table {
		case "media":
			batch.Blobs[row.Values.stringValue("sha256")] = row.Values.integer("bytes")
		case "inbox_drafts":
			for _, kind := range []string{"image", "audio"} {
				if hash := row.Values.stringValue(kind + "_sha256"); hash != "" {
					batch.Blobs[hash] = row.Values.integer(kind + "_bytes")
				}
			}
		}
	}
	if len(conflicts) > 0 {
		return batch, conflicts, nil
	}
	return batch, nil, validateBatch(batch)
}

func naturalKey(row libraryRow) string {
	if row.Deleted || (row.Table != "inbox_drafts" && string(row.Values["archived_at"]) != "null") {
		return ""
	}
	switch row.Table {
	case "groups":
		return fmt.Sprintf("groups:%s:%s", row.Values.stringValue("profile_id"), row.Values.stringValue("name"))
	case "cards":
		return fmt.Sprintf("cards:%s:%s", row.Values.stringValue("group_id"), row.Values.stringValue("term_normalized"))
	case "inbox_drafts":
		return fmt.Sprintf("inbox:%s:%s", row.Values.stringValue("profile_id"), row.Values.stringValue("term_normalized"))
	default:
		return ""
	}
}

func resolveBatch(batch changeBatch, failure pushFailure, take string) (changeBatch, error) {
	if failure.Code != "merge_conflict" || len(failure.Conflicts) == 0 {
		return batch, errors.New("the report does not contain field conflicts")
	}
	if take != "server" && take != "local" {
		return batch, errors.New("select -take server or local")
	}
	conflicted := map[string][]libraryConflict{}
	for _, conflict := range failure.Conflicts {
		if conflict.Reason != "field_changed" || conflict.Current == nil {
			return batch, errors.New("structural and delete conflicts require editing or remapping the source")
		}
		if conflict.Table == "learning_states" {
			for _, change := range batch.Changes {
				if change.Table == "review_logs" || change.Table == "review_undos" {
					return batch, errors.New("review or undo batches cannot rebase a conflicting learning state; keep the original backup and review the history before restaging")
				}
			}
		}
		conflicted[conflict.index()] = append(conflicted[conflict.index()], conflict)
	}
	var changes []mutation
	for _, m := range batch.Changes {
		for _, conflict := range conflicted[m.index()] {
			if take == "local" {
				m.Base[conflict.Unit] = conflict.Current.Versions[conflict.Unit]
			} else {
				for field := range m.Values {
					if versionUnit(m.Table, field) == conflict.Unit {
						delete(m.Values, field)
					}
				}
				delete(m.Base, conflict.Unit)
			}
		}
		if m.Delete || len(m.Values) != 0 {
			changes = append(changes, m)
		}
	}
	batch.ID, batch.Changes = newID(), changes
	return batch, validateBatch(batch)
}

func writeConflict(path string, conflicts []libraryConflict) error {
	data := pushFailure{"merge_conflict", conflicts}
	if path == "" {
		return json.NewEncoder(os.Stderr).Encode(data)
	}
	return writeJSON(path, data)
}
