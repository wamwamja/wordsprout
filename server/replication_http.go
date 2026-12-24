package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

const libraryHeader = "X-WordSprout-Library"
const epochHeader = "X-WordSprout-Epoch"

func decodeLibraryJSON(r io.Reader, dst any) error {
	bounded := &io.LimitedReader{R: r, N: maxLibraryJSON + 1}
	if err := decodeJSON(bounded, dst); err != nil {
		return err
	}
	if bounded.N == 0 {
		return errors.New("library JSON exceeds size limit")
	}
	return nil
}

type pushFailure struct {
	Code      string            `json:"error"`
	Conflicts []libraryConflict `json:"conflicts,omitempty"`
}

func (lib *libraryStore) routes(mux *http.ServeMux, store *pairingStore) {
	auth := func(pattern string, handle func(http.ResponseWriter, *http.Request, string)) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			device := store.authenticate(r.Header.Get("Authorization"))
			if device == "" {
				writeResponse(w, http.StatusUnauthorized, apiError{"unauthorized"})
				return
			}
			if r.Header.Get(libraryHeader) != lib.id.LibraryID || r.Header.Get(epochHeader) != lib.id.Epoch {
				writeResponse(w, http.StatusConflict, apiError{"library_or_epoch_changed"})
				return
			}
			controller := http.NewResponseController(w)
			controller.SetReadDeadline(time.Now().Add(2 * time.Minute))
			controller.SetWriteDeadline(time.Now().Add(2 * time.Minute))
			handle(w, r, device)
		})
	}
	auth("POST "+apiPath+"/bootstrap", func(w http.ResponseWriter, r *http.Request, _ string) {
		snapshot, err := lib.snapshot(r.Context())
		if err != nil {
			libraryError(w, err)
			return
		}
		writeResponse(w, http.StatusOK, snapshot)
	})
	auth("GET "+apiPath+"/pull", func(w http.ResponseWriter, r *http.Request, _ string) {
		after, err := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
		if err != nil || after < 0 {
			writeResponse(w, http.StatusBadRequest, apiError{"invalid_cursor"})
			return
		}
		page, err := lib.pull(r.Context(), after, 32)
		if err != nil {
			libraryError(w, err)
			return
		}
		writeResponse(w, http.StatusOK, page)
	})
	auth("POST "+apiPath+"/push", func(w http.ResponseWriter, r *http.Request, device string) {
		var batch changeBatch
		err := decodeLibraryJSON(http.MaxBytesReader(w, r.Body, maxLibraryJSON), &batch)
		if err != nil {
			var tooLarge *http.MaxBytesError
			if errors.As(err, &tooLarge) {
				writeResponse(w, http.StatusRequestEntityTooLarge, apiError{"request_too_large"})
				return
			}
			writeResponse(w, http.StatusBadRequest, apiError{"invalid_batch"})
			return
		}
		reply, conflicts, err := lib.push(r.Context(), device, batch)
		if err != nil {
			libraryError(w, err)
			return
		}
		if len(conflicts) > 0 {
			writeResponse(w, http.StatusConflict, pushFailure{"merge_conflict", conflicts})
			return
		}
		writeResponse(w, http.StatusOK, reply)
	})
	auth("GET "+apiPath+"/blobs/{hash}", func(w http.ResponseWriter, r *http.Request, _ string) {
		hash := r.PathValue("hash")
		if !hashPattern.MatchString(hash) {
			writeResponse(w, http.StatusBadRequest, apiError{"invalid_hash"})
			return
		}
		file, err := os.Open(filepath.Join(lib.dir, "blobs", hash))
		if errors.Is(err, os.ErrNotExist) {
			writeResponse(w, http.StatusNotFound, apiError{"blob_missing"})
			return
		}
		if err != nil {
			libraryError(w, err)
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil {
			libraryError(w, err)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		http.ServeContent(w, r, hash, info.ModTime(), file)
	})
	auth("PUT "+apiPath+"/blobs/{hash}", func(w http.ResponseWriter, r *http.Request, _ string) {
		hash := r.PathValue("hash")
		if !hashPattern.MatchString(hash) || r.ContentLength <= 0 || r.ContentLength > maxBlobBytes {
			writeResponse(w, http.StatusBadRequest, apiError{"invalid_blob"})
			return
		}
		dir := filepath.Join(lib.dir, "blobs")
		if err := installBlob(dir, hash, r.ContentLength, r.Body); err != nil {
			if errors.Is(err, errBlobContent) {
				writeResponse(w, http.StatusUnprocessableEntity, apiError{"blob_hash_mismatch"})
				return
			}
			libraryError(w, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
}

var errBlobContent = errors.New("bad media content")

func installBlob(dir, hash string, size int64, src io.Reader) error {
	if !hashPattern.MatchString(hash) || size <= 0 || size > maxBlobBytes {
		return errBlobContent
	}
	f, err := os.CreateTemp(dir, ".blob-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	digest := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, digest), io.LimitReader(src, size+1))
	if err != nil {
		return err
	}
	if n != size || hex.EncodeToString(digest.Sum(nil)) != hash {
		return errBlobContent
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return replaceFile(f.Name(), filepath.Join(dir, hash))
}

func libraryError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errBatch):
		writeResponse(w, http.StatusBadRequest, apiError{"invalid_batch"})
	case errors.Is(err, errCursor):
		writeResponse(w, http.StatusConflict, apiError{"snapshot_required"})
	case errors.Is(err, errReplay):
		writeResponse(w, http.StatusConflict, apiError{"op_id_reused"})
	case errors.Is(err, errScope):
		writeResponse(w, http.StatusConflict, apiError{"library_or_epoch_changed"})
	case errors.Is(err, errSeed):
		writeResponse(w, http.StatusConflict, apiError{"library_already_initialized"})
	case errors.Is(err, errBlob):
		writeResponse(w, http.StatusConflict, apiError{"blob_missing"})
	case errors.Is(err, structural):
		writeResponse(w, http.StatusConflict, apiError{fmt.Sprintf("constraint_violation: %v", err)})
	default:
		log.Printf("library request failed: %v", err)
		writeResponse(w, http.StatusInternalServerError, apiError{"storage_error"})
	}
}
