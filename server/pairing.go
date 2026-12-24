package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	protocol   = 1
	apiPath    = "/replication/v1"
	inviteTTL  = 10 * time.Minute
	maxDevices = 100
)

type invitation struct {
	Protocol  int    `json:"protocol"`
	Address   string `json:"address"`
	ServerID  string `json:"server_id"`
	LibraryID string `json:"library_id"`
	Pin       string `json:"spki_sha256"`
	Code      string `json:"code"`
	ExpiresAt int64  `json:"expires_at"`
}

type pairRequest struct {
	ServerID  string `json:"server_id"`
	LibraryID string `json:"library_id"`
	Code      string `json:"code"`
	ExpiresAt int64  `json:"expires_at"`
	Name      string `json:"device_name"`
}

type device struct {
	ID       string `json:"device_id"`
	Name     string `json:"device_name"`
	PairedAt int64  `json:"paired_at"`
}

type pairedDevice struct {
	device
	TokenHash  string `json:"token_hash"`
	InviteHash string `json:"invitation_hash"`
}

type serverInfo struct {
	Protocol  int    `json:"protocol"`
	ServerID  string `json:"server_id"`
	LibraryID string `json:"library_id"`
	Epoch     string `json:"epoch"`
	DeviceID  string `json:"device_id"`
}

type pairResponse struct {
	serverInfo
	Token string `json:"device_token"`
}

type pairingStore struct {
	dir     string
	id      identity
	now     func() time.Time
	mu      sync.Mutex
	devices []pairedDevice
}

func loadPairingStore(dir string, id identity, now func() time.Time) (*pairingStore, error) {
	store := &pairingStore{dir: dir, id: id, now: now}
	if err := readJSON(filepath.Join(dir, "devices.json"), &store.devices); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("load paired devices: %w", err)
	}
	return store, nil
}

func (id identity) inviteSignature(nonce string, expiresAt int64) []byte {
	mac := hmac.New(sha256.New, id.InviteKey)
	fmt.Fprintf(mac, "wordsprout-pair-v1\n%s\n%s\n%s\n%d", id.ServerID, id.LibraryID, nonce, expiresAt)
	return mac.Sum(nil)
}

func (id identity) issueInvitation(address string, now time.Time) (invitation, error) {
	pin, err := id.publicPin()
	if err != nil {
		return invitation{}, err
	}
	nonce := newToken()
	expiresAt := now.Add(inviteTTL).UnixMilli()
	signature := base64.RawURLEncoding.EncodeToString(id.inviteSignature(nonce, expiresAt))
	return invitation{
		Protocol: protocol, Address: address, ServerID: id.ServerID, LibraryID: id.LibraryID,
		Pin: pin, Code: nonce + "." + signature, ExpiresAt: expiresAt,
	}, nil
}

func (id identity) verifyInvitation(req pairRequest, now time.Time) bool {
	if req.ServerID != id.ServerID || req.LibraryID != id.LibraryID ||
		req.ExpiresAt <= now.UnixMilli() || req.ExpiresAt > now.Add(inviteTTL).UnixMilli() {
		return false
	}
	nonce, signature, found := strings.Cut(req.Code, ".")
	if !found || len(nonce) != 43 || len(signature) != 43 {
		return false
	}
	decoded, err := base64.RawURLEncoding.Strict().DecodeString(signature)
	if err != nil || !hmac.Equal(decoded, id.inviteSignature(nonce, req.ExpiresAt)) {
		return false
	}
	return true
}

func (store *pairingStore) info(deviceID string) serverInfo {
	return serverInfo{
		Protocol: protocol, ServerID: store.id.ServerID, LibraryID: store.id.LibraryID,
		Epoch: store.id.Epoch, DeviceID: deviceID,
	}
}

func (store *pairingStore) revoked(id string) bool {
	_, err := os.Stat(filepath.Join(store.dir, "revoked", id))
	// Fail closed if the revocation directory cannot be read.
	return !errors.Is(err, os.ErrNotExist)
}

func normalizedDeviceName(name string) (string, bool) {
	name = strings.TrimSpace(name)
	return name, name != "" && utf8.RuneCountInString(name) <= 64 && !strings.ContainsFunc(name, unicode.IsControl)
}

func (store *pairingStore) register(req pairRequest) (pairResponse, int, string) {
	name, valid := normalizedDeviceName(req.Name)
	if !valid {
		return pairResponse{}, http.StatusBadRequest, "invalid_device_name"
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	now := store.now()
	if !store.id.verifyInvitation(req, now) {
		return pairResponse{}, http.StatusForbidden, "invalid_or_expired_invitation"
	}
	// The signature has been checked with strict base64 decoding, so this hash
	// has only one valid representation for a particular invitation.
	return store.registerDevice(name, digest(req.Code), now)
}

// Caller holds store.mu across verification and persistence.
func (store *pairingStore) registerDevice(name, inviteHash string, now time.Time) (pairResponse, int, string) {
	active := 0
	next := make([]pairedDevice, 0, len(store.devices)+1)
	for _, entry := range store.devices {
		if entry.InviteHash == inviteHash {
			return pairResponse{}, http.StatusConflict, "invitation_used"
		}
		if !store.revoked(entry.ID) {
			active++
		} else if now.Sub(time.UnixMilli(entry.PairedAt)) > inviteTTL {
			// The revoked credential and its invitation are both permanently unusable.
			continue
		}
		next = append(next, entry)
	}
	if active >= maxDevices {
		return pairResponse{}, http.StatusConflict, "device_limit"
	}
	token := newToken()
	entry := pairedDevice{
		device:    device{ID: newID(), Name: name, PairedAt: now.UnixMilli()},
		TokenHash: digest(token), InviteHash: inviteHash,
	}
	next = append(next, entry)
	if err := writeJSON(filepath.Join(store.dir, "devices.json"), next); err != nil {
		return pairResponse{}, http.StatusInternalServerError, "storage_error"
	}
	store.devices = next
	return pairResponse{serverInfo: store.info(entry.ID), Token: token}, 0, ""
}

func (store *pairingStore) authenticate(auth string) string {
	token, ok := strings.CutPrefix(auth, "Bearer ")
	if !ok || len(token) != 43 {
		return ""
	}
	hash := digest(token)
	store.mu.Lock()
	defer store.mu.Unlock()
	for _, entry := range store.devices {
		if hmac.Equal([]byte(entry.TokenHash), []byte(hash)) && !store.revoked(entry.ID) {
			return entry.ID
		}
	}
	return ""
}

func (store *pairingStore) handler(libraries ...*libraryStore) http.Handler {
	mux := http.NewServeMux()
	pairRoute(mux, "/pair", store.register)
	pairRoute(mux, "/pair-code", store.registerCode)
	mux.HandleFunc("GET "+apiPath+"/info", func(w http.ResponseWriter, r *http.Request) {
		id := store.authenticate(r.Header.Get("Authorization"))
		if id == "" {
			writeResponse(w, http.StatusUnauthorized, apiError{"unauthorized"})
			return
		}
		writeResponse(w, http.StatusOK, store.info(id))
	})
	for _, library := range libraries {
		library.routes(mux, store)
	}
	return mux
}

func pairRoute[T any](mux *http.ServeMux, path string, register func(T) (pairResponse, int, string)) {
	mux.HandleFunc("POST "+apiPath+path, func(w http.ResponseWriter, r *http.Request) {
		var req T
		if err := decodeJSON(http.MaxBytesReader(w, r.Body, 4096), &req); err != nil {
			var limit *http.MaxBytesError
			if errors.As(err, &limit) {
				writeResponse(w, http.StatusRequestEntityTooLarge, apiError{"request_too_large"})
				return
			}
			writeResponse(w, http.StatusBadRequest, apiError{"invalid_request"})
			return
		}
		reply, status, code := register(req)
		if status != 0 {
			writeResponse(w, status, apiError{code})
			return
		}
		writeResponse(w, http.StatusCreated, reply)
	})
}

type apiError struct {
	Code string `json:"error"`
}

func writeResponse(w http.ResponseWriter, status int, response any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	// The response types have no fields whose JSON encoding can fail.
	encodeJSON(w, response)
}

func revokeDevice(dir, id string) error {
	var devices []pairedDevice
	if err := readJSON(filepath.Join(dir, "devices.json"), &devices); err != nil {
		return err
	}
	for _, entry := range devices {
		if entry.ID != id {
			continue
		}
		file, err := os.OpenFile(filepath.Join(dir, "revoked", entry.ID), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if errors.Is(err, os.ErrExist) {
			return nil
		}
		if err != nil {
			return err
		}
		return errors.Join(file.Sync(), file.Close())
	}
	return errors.New("unknown device ID")
}

func callAPI(client *http.Client, req *http.Request, status int, dst any) error {
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body := io.LimitReader(resp.Body, 4096)
	if resp.StatusCode != status {
		var detail apiError
		if decodeJSON(body, &detail) != nil {
			return fmt.Errorf("server returned HTTP %d", resp.StatusCode)
		}
		return fmt.Errorf("server returned HTTP %d (%s)", resp.StatusCode, detail.Code)
	}
	return decodeJSON(body, dst)
}
