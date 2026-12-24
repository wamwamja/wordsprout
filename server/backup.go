package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type backupManifest struct {
	Format   string       `json:"format"`
	Version  int          `json:"format_version"`
	Schema   int          `json:"schema_version"`
	Exported int64        `json:"exported_at"`
	App      string       `json:"app_version"`
	Device   string       `json:"device_id"`
	Files    []backupFile `json:"files"`
}

type backupFile struct {
	Path  string `json:"path"`
	Bytes int64  `json:"bytes"`
	Hash  string `json:"sha256"`
	Kind  string `json:"kind"`
}

func inspectBackup(path, blobDir string) ([]libraryRow, error) {
	archive, err := zip.OpenReader(path)
	if err != nil {
		return nil, err
	}
	defer archive.Close()
	files := map[string]*zip.File{}
	for _, file := range archive.File {
		if files[file.Name] != nil {
			return nil, errors.New("duplicate ZIP entry")
		}
		files[file.Name] = file
	}
	manifestFile := files["manifest.json"]
	if manifestFile == nil || manifestFile.UncompressedSize64 > maxLibraryJSON {
		return nil, errors.New("missing or oversized manifest")
	}
	src, err := manifestFile.Open()
	if err != nil {
		return nil, err
	}
	var manifest backupManifest
	err = decodeLibraryJSON(src, &manifest)
	src.Close()
	if err != nil || manifest.Format != "wordsprout-backup" || manifest.Version != 1 || manifest.Schema < 1 || manifest.Schema > librarySchema {
		return nil, errors.New("unsupported WordSprout backup manifest")
	}
	tmp, err := os.MkdirTemp("", "wordsprout-backup-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(tmp)
	dbPath := filepath.Join(tmp, "wordsprout.db")
	manifested := map[string]backupFile{}
	for _, item := range manifest.Files {
		file := files[item.Path]
		if !hashPattern.MatchString(item.Hash) || item.Bytes <= 0 || file == nil || file.UncompressedSize64 != uint64(item.Bytes) || manifested[item.Path].Path != "" {
			return nil, fmt.Errorf("invalid manifest entry %q", item.Path)
		}
		manifested[item.Path] = item
		if item.Path == "wordsprout.db" && item.Kind == "database" && item.Bytes <= maxLibraryJSON {
			err = extractDatabase(file, item, dbPath)
		} else if item.Kind == "media" && item.Bytes <= maxBlobBytes {
			part := strings.Split(item.Path, "/")
			if len(part) != 4 || !mediaPath(item.Path, part[1]) {
				return nil, errors.New("unsupported media path")
			}
			data, openErr := file.Open()
			if openErr != nil {
				return nil, openErr
			}
			if blobDir != "" {
				err = installBlob(blobDir, item.Hash, item.Bytes, data)
			} else {
				err = verifyFile(io.Discard, data, item)
			}
			data.Close()
		} else {
			return nil, fmt.Errorf("unsupported backup entry %q", item.Path)
		}
		if err != nil {
			return nil, fmt.Errorf("%s: %w", item.Path, err)
		}
	}
	if len(files) != len(manifested)+1 || manifested["wordsprout.db"].Path == "" {
		return nil, errors.New("ZIP entries and backup manifest differ")
	}
	db, err := sqliteFile(dbPath, "rw")
	if err != nil {
		return nil, err
	}
	defer db.Close()
	var version int
	if err := db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != manifest.Schema {
		return nil, errors.New("database schema does not match the manifest")
	}
	if version < librarySchema {
		mark := fmt.Sprintf("PRAGMA user_version = %d;", version)
		_, suffix, ok := strings.Cut(appSchema, mark)
		if !ok {
			return nil, errors.New("unknown legacy database schema")
		}
		if err := initializeSchema(db, suffix); err != nil {
			return nil, err
		}
	}
	if err := checkBackupDB(db); err != nil {
		return nil, err
	}
	rows, err := collectRows(context.Background(), db)
	if err != nil {
		return nil, err
	}
	for i := range rows {
		if rows[i].Table != "profiles" {
			continue
		}
		var settings fields
		raw := rows[i].Values.stringValue("settings_json")
		if err := json.Unmarshal([]byte(raw), &settings); err != nil {
			return nil, fmt.Errorf("invalid profile settings: %w", err)
		}
		projected := make(fields)
		for _, key := range []string{"direction", "new_per_day", "session_chunk", "extra_grades", "max_interval_days"} {
			if value, found := settings[key]; found {
				projected[key] = value
			}
		}
		encoded, _ := json.Marshal(projected)
		rows[i].Values.set("settings_json", string(encoded))
	}
	refs, err := backupMedia(rows)
	if err != nil {
		return nil, err
	}
	for _, ref := range refs {
		item, ok := manifested[ref.Path]
		if !ok || item.Hash != ref.Hash || item.Bytes != ref.Bytes {
			return nil, fmt.Errorf("media reference does not match manifest: %s", ref.Path)
		}
	}
	return rows, nil
}

func checkBackupDB(db *sql.DB) error {
	var result string
	if err := db.QueryRow("PRAGMA quick_check").Scan(&result); err != nil || result != "ok" {
		return errors.New("backup database integrity check failed")
	}
	rs, err := db.Query("PRAGMA foreign_key_check")
	if err != nil {
		return err
	}
	defer rs.Close()
	if rs.Next() {
		return errors.New("backup contains broken relationships")
	}
	return rs.Err()
}

func extractDatabase(file *zip.File, item backupFile, path string) error {
	src, err := file.Open()
	if err != nil {
		return err
	}
	defer src.Close()
	dst, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	return errors.Join(verifyFile(dst, src, item), dst.Close())
}

func verifyFile(dst io.Writer, src io.Reader, item backupFile) error {
	hash := sha256.New()
	count, err := io.Copy(io.MultiWriter(dst, hash), io.LimitReader(src, item.Bytes+1))
	if err != nil {
		return err
	}
	if count != item.Bytes || hex.EncodeToString(hash.Sum(nil)) != item.Hash {
		return errors.New("size or SHA-256 mismatch")
	}
	return nil
}

func backupMedia(rows []libraryRow) ([]mediaRef, error) {
	refs := map[string]mediaRef{}
	owners := map[string]string{}
	for _, row := range rows {
		if row.Deleted {
			continue
		}
		var candidates []mediaRef
		switch row.Table {
		case "media":
			candidates = append(candidates, mediaRef{row.Values.stringValue("relative_path"), row.Values.stringValue("sha256"), row.Values.integer("bytes")})
			owners[candidates[0].Path] = row.Values.stringValue("card_id")
		case "inbox_drafts":
			for _, kind := range []string{"image", "audio"} {
				if path := row.Values.stringValue(kind + "_path"); path != "" {
					candidates = append(candidates, mediaRef{path, row.Values.stringValue(kind + "_sha256"), row.Values.integer(kind + "_bytes")})
				}
			}
		}
		for _, ref := range candidates {
			if !mediaPath(ref.Path, row.Values.stringValue("profile_id")) || !hashPattern.MatchString(ref.Hash) || ref.Bytes <= 0 || ref.Bytes > maxBlobBytes {
				return nil, fmt.Errorf("invalid media record %q", ref.Path)
			}
			if previous, found := refs[ref.Path]; found && previous != ref {
				return nil, fmt.Errorf("conflicting media path %q", ref.Path)
			}
			refs[ref.Path] = ref
		}
	}
	for _, row := range rows {
		if row.Deleted || row.Table != "cards" {
			continue
		}
		for _, col := range []string{"image_path", "audio_path"} {
			if path := row.Values.stringValue(col); path != "" && (!mediaPath(path, row.Values.stringValue("profile_id")) || owners[path] != row.Key[0]) {
				return nil, fmt.Errorf("card %s references missing media %q", row.Key[0], path)
			}
		}
	}
	result := make([]mediaRef, 0, len(refs))
	for _, ref := range refs {
		result = append(result, ref)
	}
	return result, nil
}

func exportBackup(snapshot librarySnapshot, path string, openBlob func(mediaRef) (io.ReadCloser, error)) error {
	tmp, err := os.MkdirTemp("", "wordsprout-export-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	dbPath := filepath.Join(tmp, "wordsprout.db")
	if err := buildBackupDB(snapshot.Rows, dbPath); err != nil {
		return err
	}
	media, err := backupMedia(snapshot.Rows)
	if err != nil {
		return err
	}
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	saved := false
	defer func() {
		if !saved {
			file.Close()
			os.Remove(path)
		}
	}()
	zipper := zip.NewWriter(file)
	db, err := os.Open(dbPath)
	if err != nil {
		return err
	}
	dbInfo, err := db.Stat()
	if err != nil {
		db.Close()
		return err
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, db); err != nil {
		db.Close()
		return err
	}
	if _, err := db.Seek(0, 0); err != nil {
		db.Close()
		return err
	}
	database := backupFile{"wordsprout.db", dbInfo.Size(), hex.EncodeToString(hash.Sum(nil)), "database"}
	err = writeBackupEntry(zipper, db, database)
	db.Close()
	if err != nil {
		return err
	}
	manifest := backupManifest{"wordsprout-backup", 1, librarySchema, time.Now().UnixMilli(), "syncd", snapshot.ServerID, []backupFile{database}}
	for _, ref := range media {
		src, err := openBlob(ref)
		if err != nil {
			return err
		}
		entry := backupFile{ref.Path, ref.Bytes, ref.Hash, "media"}
		err = writeBackupEntry(zipper, src, entry)
		src.Close()
		if err != nil {
			return err
		}
		manifest.Files = append(manifest.Files, entry)
	}
	entry, err := zipper.CreateHeader(&zip.FileHeader{Name: "manifest.json", Method: zip.Store})
	if err != nil {
		return err
	}
	if err := encodeJSON(entry, manifest); err != nil {
		return err
	}
	if err := zipper.Close(); err != nil {
		return err
	}
	if err := errors.Join(file.Sync(), file.Close()); err != nil {
		return err
	}
	saved = true
	return nil
}

func writeBackupEntry(zipper *zip.Writer, src io.Reader, item backupFile) error {
	file, err := zipper.CreateHeader(&zip.FileHeader{Name: item.Path, Method: zip.Store})
	if err != nil {
		return err
	}
	return verifyFile(file, src, item)
}

func buildBackupDB(rows []libraryRow, path string) error {
	db, err := sqliteFile(path, "rwc")
	if err != nil {
		return err
	}
	defer db.Close()
	if err := initializeSchema(db, appSchema); err != nil {
		return err
	}
	ctx := context.Background()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, item := range layouts {
		for _, row := range rows {
			if row.Deleted || row.Table != item.name {
				continue
			}
			if !row.rowKey.valid() {
				return errors.New("invalid snapshot record")
			}
			if err := writeRow(ctx, tx, row, true); err != nil {
				return err
			}
		}
	}
	return tx.Commit()
}
