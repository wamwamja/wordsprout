package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base32"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	pairCodeTTL      = 5 * time.Minute
	pairCodeTries    = 5
	pairPinLength    = 12
	pairSecretLength = 4
)

var pairAlphabet = base32.NewEncoding("0123456789ABCDEFGHJKMNPQRSTVWXYZ").WithPadding(base32.NoPadding)

type issuedPairCode struct {
	ID        string `json:"id"`
	Proof     string `json:"proof"`
	ExpiresAt int64  `json:"expires_at"`
}

type pairCodeDisplay struct {
	Code      string `json:"code"`
	Address   string `json:"address"`
	ExpiresAt int64  `json:"expires_at"`
}

type pairCodeRequest struct {
	Code string `json:"code"`
	Name string `json:"device_name"`
}

type pairCodeAttempts struct {
	ID    string `json:"id"`
	Count int    `json:"count"`
}

func pairPinPrefix(pin string) (string, error) {
	digest, err := hex.DecodeString(pin)
	if err != nil || len(digest) != sha256.Size {
		return "", errors.New("invalid TLS public-key fingerprint")
	}
	return pairAlphabet.EncodeToString(digest)[:pairPinLength], nil
}

func (id identity) pairCodeProof(code, issuance string, expiry int64) []byte {
	mac := hmac.New(sha256.New, id.InviteKey)
	fmt.Fprintf(mac, "wordsprout-pair-code-v1\n%s\n%s\n%d", issuance, code, expiry)
	return mac.Sum(nil)
}

func issuePairCode(dir string, id identity, address string, now time.Time) (pairCodeDisplay, error) {
	pin, err := id.publicPin()
	if err != nil {
		return pairCodeDisplay{}, err
	}
	prefix, err := pairPinPrefix(pin)
	if err != nil {
		return pairCodeDisplay{}, err
	}
	secret := pairAlphabet.EncodeToString(randomBytes(3))[:pairSecretLength]
	expiry := now.Add(pairCodeTTL).UnixMilli()
	issuance := newID()
	saved := issuedPairCode{issuance, hex.EncodeToString(id.pairCodeProof(secret, issuance, expiry)), expiry}
	if err := writeJSON(filepath.Join(dir, "pair-code.json"), saved); err != nil {
		return pairCodeDisplay{}, err
	}
	full := prefix + secret
	display := strings.Join([]string{full[:4], full[4:8], full[8:12], full[12:]}, "-")
	return pairCodeDisplay{display, address, expiry}, nil
}

func (store *pairingStore) registerCode(req pairCodeRequest) (pairResponse, int, string) {
	name, valid := normalizedDeviceName(req.Name)
	if !valid {
		return pairResponse{}, http.StatusBadRequest, "invalid_device_name"
	}
	if len(req.Code) != pairSecretLength ||
		strings.ContainsFunc(req.Code, func(c rune) bool { return !strings.ContainsRune("0123456789ABCDEFGHJKMNPQRSTVWXYZ", c) }) {
		return pairResponse{}, http.StatusBadRequest, "invalid_pair_code"
	}
	store.mu.Lock()
	defer store.mu.Unlock()
	now := store.now()
	var saved issuedPairCode
	err := readJSON(filepath.Join(store.dir, "pair-code.json"), &saved)
	if errors.Is(err, os.ErrNotExist) {
		return pairResponse{}, http.StatusForbidden, "pair_code_expired"
	}
	if err != nil {
		return pairResponse{}, http.StatusInternalServerError, "storage_error"
	}
	if saved.ExpiresAt <= now.UnixMilli() || saved.ExpiresAt > now.Add(pairCodeTTL).UnixMilli() {
		return pairResponse{}, http.StatusForbidden, "pair_code_expired"
	}
	attemptPath := filepath.Join(store.dir, "pair-code-attempts.json")
	var attempts pairCodeAttempts
	if err := readJSON(attemptPath, &attempts); err != nil && !errors.Is(err, os.ErrNotExist) {
		return pairResponse{}, http.StatusInternalServerError, "storage_error"
	}
	if attempts.ID != saved.ID {
		attempts = pairCodeAttempts{ID: saved.ID}
	}
	if attempts.Count >= pairCodeTries {
		return pairResponse{}, http.StatusForbidden, "pair_code_locked"
	}
	proof, err := hex.DecodeString(saved.Proof)
	if err != nil {
		return pairResponse{}, http.StatusInternalServerError, "storage_error"
	}
	if !hmac.Equal(proof, store.id.pairCodeProof(req.Code, saved.ID, saved.ExpiresAt)) {
		attempts.Count++
		if err := writeJSON(attemptPath, attempts); err != nil {
			return pairResponse{}, http.StatusInternalServerError, "storage_error"
		}
		if attempts.Count >= pairCodeTries {
			return pairResponse{}, http.StatusForbidden, "pair_code_locked"
		}
		return pairResponse{}, http.StatusForbidden, "invalid_pair_code"
	}
	return store.registerDevice(name, digest("pair-code:"+saved.ID), now)
}
