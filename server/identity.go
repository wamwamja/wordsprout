package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"os"
	"path/filepath"
	"time"
)

type identity struct {
	ServerID  string `json:"server_id"`
	LibraryID string `json:"library_id"`
	Epoch     string `json:"epoch"`
	Key       []byte `json:"tls_private_key"`
	InviteKey []byte `json:"invitation_key"`
}

func newID() string {
	value := randomBytes(16)
	value[6] = value[6]&0x0f | 0x40
	value[8] = value[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", value[:4], value[4:6], value[6:8], value[8:10], value[10:])
}

func randomBytes(n int) []byte {
	value := make([]byte, n)
	// Since Go 1.24 crypto/rand.Read fills the entire buffer or terminates.
	rand.Read(value)
	return value
}

func newToken() string {
	return base64.RawURLEncoding.EncodeToString(randomBytes(32))
}

func digest(value string) string {
	sum := sha256.Sum256([]byte(value))
	return hex.EncodeToString(sum[:])
}

func loadIdentity(dir string, create bool) (identity, error) {
	path := filepath.Join(dir, "identity.json")
	var id identity
	err := readJSON(path, &id)
	if errors.Is(err, os.ErrNotExist) && create {
		key, keyErr := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if keyErr != nil {
			return id, keyErr
		}
		private, keyErr := x509.MarshalECPrivateKey(key)
		if keyErr != nil {
			return id, keyErr
		}
		id = identity{
			ServerID: newID(), LibraryID: newID(), Epoch: newID(),
			Key: private, InviteKey: randomBytes(32),
		}
		err = writeJSON(path, id)
	}
	if err != nil {
		return id, fmt.Errorf("load server identity: %w", err)
	}
	if len(id.ServerID) != 36 || len(id.LibraryID) != 36 || len(id.Epoch) != 36 || len(id.InviteKey) != 32 {
		return id, errors.New("invalid server identity")
	}
	return id, nil
}

func spkiPin(spki []byte) string {
	sum := sha256.Sum256(spki)
	return hex.EncodeToString(sum[:])
}

func (id identity) publicPin() (string, error) {
	key, err := x509.ParseECPrivateKey(id.Key)
	if err != nil {
		return "", err
	}
	encoded, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		return "", err
	}
	return spkiPin(encoded), nil
}

func (id identity) tlsConfig(now time.Time) (*tls.Config, error) {
	key, err := x509.ParseECPrivateKey(id.Key)
	if err != nil {
		return nil, err
	}
	cert := &x509.Certificate{
		SerialNumber: new(big.Int).SetBytes(randomBytes(16)),
		Subject:      pkix.Name{CommonName: "WordSprout Sync"},
		NotBefore:    now.Add(-24 * time.Hour),
		NotAfter:     now.AddDate(10, 0, 0),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	return &tls.Config{
		MinVersion:   tls.VersionTLS13,
		Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}},
	}, nil
}

func readJSON(path string, dst any) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	return decodeJSON(io.LimitReader(file, 1<<20), dst)
}

func decodeJSON(reader io.Reader, dst any) error {
	decoder := json.NewDecoder(reader)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(dst); err != nil {
		return err
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return errors.New("expected exactly one JSON value")
	}
	return nil
}

func writeJSON(path string, value any) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".syncd-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	err = json.NewEncoder(tmp).Encode(value)
	if err == nil {
		err = tmp.Sync()
	}
	closeErr := tmp.Close()
	if err = errors.Join(err, closeErr); err != nil {
		return err
	}
	return replaceFile(tmp.Name(), path)
}
