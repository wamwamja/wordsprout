package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"time"
)

type replicationClient struct {
	http *http.Client
	link connection
}

func dialLibrary(path, override string) (*replicationClient, error) {
	var link connection
	if path == "" {
		return nil, errors.New("-connection is required")
	}
	if err := readJSON(path, &link); err != nil {
		return nil, err
	}
	if override != "" {
		link.Address = override
	}
	addr, err := endpoint(link.Address)
	if err != nil {
		return nil, err
	}
	link.Address = addr
	client, err := pinnedClient(link.Pin)
	if err != nil {
		return nil, err
	}
	client.Timeout = 2 * time.Minute
	return &replicationClient{client, link}, nil
}

func (client *replicationClient) request(method, path string, data io.Reader, size int64) (*http.Response, error) {
	req, err := http.NewRequest(method, "https://"+client.link.Address+apiPath+path, data)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+client.link.Token)
	req.Header.Set(libraryHeader, client.link.LibraryID)
	req.Header.Set(epochHeader, client.link.Epoch)
	if size >= 0 {
		req.ContentLength = size
	}
	return client.http.Do(req)
}

func (client *replicationClient) matches(snapshot librarySnapshot) bool {
	return snapshot.ServerID == client.link.ServerID && snapshot.LibraryID == client.link.LibraryID && snapshot.Epoch == client.link.Epoch
}

func responseError(resp *http.Response) error {
	var failure pushFailure
	if err := decodeLibraryJSON(resp.Body, &failure); err != nil {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	return fmt.Errorf("HTTP %d: %s", resp.StatusCode, failure.Code)
}

func (client *replicationClient) snapshot() (librarySnapshot, error) {
	var state librarySnapshot
	resp, err := client.request(http.MethodPost, "/bootstrap", nil, 0)
	if err != nil {
		return state, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return state, responseError(resp)
	}
	if err := decodeLibraryJSON(resp.Body, &state); err != nil {
		return state, err
	}
	if !client.matches(state) {
		return state, errScope
	}
	return state, nil
}

func (client *replicationClient) pull(path string) (int64, error) {
	var state librarySnapshot
	if err := loadLocalJSON(path, &state); err != nil {
		return 0, err
	}
	if !client.matches(state) {
		return 0, errScope
	}
	for {
		page, err := client.pullPage(state.Seq)
		if err != nil {
			return state.Seq, err
		}
		if len(page.Commits) == 0 {
			return state.Seq, nil
		}
		index := keyOf(state.Rows)
		cursor := state.Seq
		for _, commit := range page.Commits {
			if commit.Seq <= cursor {
				return state.Seq, errors.New("non-increasing pull cursor")
			}
			for _, row := range commit.Rows {
				if !row.rowKey.valid() {
					return state.Seq, errors.New("invalid pull record")
				}
				index[row.index()] = row
			}
			cursor = commit.Seq
		}
		if page.After != state.Seq || page.Next != cursor {
			return state.Seq, errors.New("invalid pull cursor")
		}
		state.Seq = cursor
		state.Rows = state.Rows[:0]
		for _, row := range index {
			state.Rows = append(state.Rows, row)
		}
		sort.Slice(state.Rows, func(i, j int) bool { return state.Rows[i].index() < state.Rows[j].index() })
		if err := writeJSON(path, state); err != nil {
			return state.Seq, err
		}
	}
}

func (client *replicationClient) pullPage(cursor int64) (changePage, error) {
	var page changePage
	resp, err := client.request(http.MethodGet, "/pull?after="+strconv.FormatInt(cursor, 10), nil, 0)
	if err != nil {
		return page, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return page, responseError(resp)
	}
	err = decodeLibraryJSON(resp.Body, &page)
	return page, err
}

func (client *replicationClient) push(batch changeBatch, blobDir string) (batchReply, pushFailure, error) {
	var reply batchReply
	var failure pushFailure
	if batch.LibraryID != client.link.LibraryID || batch.Epoch != client.link.Epoch {
		return reply, failure, errScope
	}
	if err := validateBatch(batch); err != nil {
		return reply, failure, err
	}
	for hash, size := range batch.Blobs {
		if err := client.putBlob(blobDir, hash, size); err != nil {
			return reply, failure, err
		}
	}
	data, err := json.Marshal(batch)
	if err != nil {
		return reply, failure, err
	}
	if len(data) > maxLibraryJSON {
		return reply, failure, errors.New("batch exceeds size limit")
	}
	resp, err := client.request(http.MethodPost, "/push", bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return reply, failure, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		if err := decodeLibraryJSON(resp.Body, &failure); err != nil {
			return reply, failure, fmt.Errorf("HTTP %d", resp.StatusCode)
		}
		return reply, failure, fmt.Errorf("HTTP %d: %s", resp.StatusCode, failure.Code)
	}
	err = decodeLibraryJSON(resp.Body, &reply)
	return reply, failure, err
}

func (client *replicationClient) putBlob(dir, hash string, size int64) error {
	path := "/blobs/" + hash
	resp, err := client.request(http.MethodHead, path, nil, 0)
	if err != nil {
		return err
	}
	resp.Body.Close()
	if resp.StatusCode == http.StatusOK && resp.ContentLength == size {
		return nil
	}
	if resp.StatusCode != http.StatusNotFound {
		return fmt.Errorf("unexpected media metadata HTTP %d", resp.StatusCode)
	}
	file, err := os.Open(filepath.Join(dir, hash))
	if err != nil {
		return err
	}
	defer file.Close()
	resp, err = client.request(http.MethodPut, path, file, size)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		return responseError(resp)
	}
	return nil
}

func (client *replicationClient) getBlob(ref mediaRef) (io.ReadCloser, error) {
	resp, err := client.request(http.MethodGet, "/blobs/"+ref.Hash, nil, 0)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == http.StatusOK {
		return resp.Body, nil
	}
	defer resp.Body.Close()
	return nil, responseError(resp)
}

func libraryCommand(args []string) error {
	if len(args) == 0 {
		return errors.New("library commands: snapshot, pull, stage, push, resolve, export")
	}
	flags := flag.NewFlagSet("library "+args[0], flag.ContinueOnError)
	switch args[0] {
	case "stage":
		return stageCommand(flags, args[1:])
	case "resolve":
		return resolveCommand(flags, args[1:])
	}
	link := flags.String("connection", "", "paired credentials")
	address := flags.String("address", "", "IPv4[:port] override")
	switch args[0] {
	case "snapshot", "pull", "export":
		state := flags.String("state", "", "local snapshot file")
		var output *string
		if args[0] == "export" {
			output = flags.String("out", "", "new WordSprout backup ZIP")
		}
		if err := parseFlags(flags, args[1:]); err != nil {
			return err
		}
		if *state == "" || (output != nil && *output == "") {
			return errors.New("-state and (for export) -out are required")
		}
		client, err := dialLibrary(*link, *address)
		if err != nil {
			return err
		}
		defer client.http.CloseIdleConnections()
		switch args[0] {
		case "snapshot":
			base, err := client.snapshot()
			if err != nil {
				return err
			}
			if err := writeNewJSON(*state, base); err != nil {
				return err
			}
			return encodeJSON(os.Stdout, map[string]any{"seq": base.Seq, "rows": len(base.Rows)})
		case "pull":
			seq, err := client.pull(*state)
			if err != nil {
				return err
			}
			return encodeJSON(os.Stdout, map[string]int64{"seq": seq})
		default:
			var base librarySnapshot
			if err := loadLocalJSON(*state, &base); err != nil {
				return err
			}
			if !client.matches(base) {
				return errScope
			}
			return exportBackup(base, *output, client.getBlob)
		}
	case "push":
		path := flags.String("batch", "", "staged upload file")
		blobs := flags.String("blobs", "", "media directory override (defaults to batch path + .blobs)")
		if err := parseFlags(flags, args[1:]); err != nil {
			return err
		}
		if *path == "" {
			return errors.New("-batch is required")
		}
		if *blobs == "" {
			*blobs = *path + ".blobs"
		}
		var batch changeBatch
		if err := loadLocalJSON(*path, &batch); err != nil {
			return err
		}
		client, err := dialLibrary(*link, *address)
		if err != nil {
			return err
		}
		defer client.http.CloseIdleConnections()
		reply, failure, err := client.push(batch, *blobs)
		if len(failure.Conflicts) > 0 {
			if saveErr := writeConflict(*path+".conflicts.json", failure.Conflicts); saveErr != nil {
				return errors.Join(err, saveErr)
			}
		}
		if err != nil {
			return err
		}
		return encodeJSON(os.Stdout, reply)
	default:
		return errors.New("unknown library command")
	}
}

func stageCommand(flags *flag.FlagSet, args []string) error {
	state := flags.String("state", "", "snapshot that the edits are based on")
	backup := flags.String("backup", "", "existing WordSprout ZIP backup")
	batch := flags.String("out", "", "new staged file")
	mode := flags.String("mode", "merge", "merge, seed or offline")
	prefer := flags.String("prefer", "", "merge choice for same-ID differences: server or backup")
	mapPath := flags.String("map", "", "JSON profile/group/card ID mappings for an existing independent backup")
	remove := flags.Bool("delete-missing", false, "stage deletions in an offline backup derived from the snapshot")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if *state == "" || *backup == "" || *batch == "" {
		return errors.New("-state, -backup and -out are required")
	}
	if _, err := os.Stat(*batch); err == nil {
		return errors.New("staged file already exists")
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	var base librarySnapshot
	if err := loadLocalJSON(*state, &base); err != nil {
		return err
	}
	blobDir := *batch + ".blobs"
	if err := os.MkdirAll(blobDir, 0700); err != nil {
		return err
	}
	rows, err := inspectBackup(*backup, blobDir)
	if err != nil {
		return err
	}
	if *mapPath != "" {
		if *mode != "merge" {
			return errors.New("-map is available only in merge mode")
		}
		var ids backupMapping
		if err := loadLocalJSON(*mapPath, &ids); err != nil {
			return err
		}
		if err := remapBackup(rows, keyOf(base.Rows), ids); err != nil {
			return err
		}
	}
	staged, conflicts, err := stageBackup(base, rows, *mode, *prefer, *remove)
	if err != nil {
		return err
	}
	if len(conflicts) > 0 {
		if err := writeConflict(*batch+".conflicts.json", conflicts); err != nil {
			return err
		}
		return fmt.Errorf("%d merge differences; see %s.conflicts.json", len(conflicts), *batch)
	}
	if err := writeNewJSON(*batch, staged); err != nil {
		return err
	}
	return encodeJSON(os.Stdout, map[string]any{"op_id": staged.ID, "changes": len(staged.Changes), "blobs": len(staged.Blobs)})
}

func resolveCommand(flags *flag.FlagSet, args []string) error {
	path := flags.String("batch", "", "original staged batch")
	take := flags.String("take", "", "resolve overlapping fields with server or local values")
	out := flags.String("out", "", "new staged file")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if *path == "" || *out == "" {
		return errors.New("-batch and -out are required")
	}
	var batch changeBatch
	var failure pushFailure
	if err := loadLocalJSON(*path, &batch); err != nil {
		return err
	}
	if err := loadLocalJSON(*path+".conflicts.json", &failure); err != nil {
		return err
	}
	resolved, err := resolveBatch(batch, failure, *take)
	if err != nil {
		return err
	}
	dir := *out + ".blobs"
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	for hash, size := range resolved.Blobs {
		src, err := os.Open(filepath.Join(*path+".blobs", hash))
		if err != nil {
			return err
		}
		err = installBlob(dir, hash, size, src)
		src.Close()
		if err != nil {
			return err
		}
	}
	return writeNewJSON(*out, resolved)
}
