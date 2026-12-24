package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func testIdentity(t *testing.T) (string, identity) {
	t.Helper()
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "revoked"), 0700); err != nil {
		t.Fatal(err)
	}
	id, err := loadIdentity(dir, true)
	if err != nil {
		t.Fatal(err)
	}
	return dir, id
}

func testStore(t *testing.T, dir string, id identity, now func() time.Time) *pairingStore {
	t.Helper()
	store, err := loadPairingStore(dir, id, now)
	if err != nil {
		t.Fatal(err)
	}
	return store
}

func testPairRequest(t *testing.T, id identity, address string, at time.Time) (invitation, pairRequest) {
	t.Helper()
	invite, err := id.issueInvitation(address, at)
	if err != nil {
		t.Fatal(err)
	}
	return invite, pairRequest{
		ServerID: invite.ServerID, LibraryID: invite.LibraryID,
		Code: invite.Code, ExpiresAt: invite.ExpiresAt, Name: "test device",
	}
}

func testListener(t *testing.T, dir string, store *pairingStore) *runningListener {
	t.Helper()
	lan, err := adapter(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	config, err := store.id.tlsConfig(time.Now())
	if err != nil {
		t.Fatal(err)
	}
	listener, err := listen(dir, "0", lan, config, store.handler())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(listener.close)
	return listener
}

func requestPair(t *testing.T, client *http.Client, address string, request pairRequest) (*http.Response, error) {
	t.Helper()
	var body bytes.Buffer
	if err := encodeJSON(&body, request); err != nil {
		t.Fatal(err)
	}
	return client.Post("https://"+address+apiPath+"/pair", "application/json", &body)
}

func requestInfo(t *testing.T, client *http.Client, address, token string, status int) serverInfo {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, "https://"+address+apiPath+"/info", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != status {
		t.Fatalf("GET /info status = %d, want %d", resp.StatusCode, status)
	}
	var info serverInfo
	if status == http.StatusOK {
		if err := decodeJSON(resp.Body, &info); err != nil {
			t.Fatal(err)
		}
	}
	return info
}

func TestHTTPSPairingLifecycle(t *testing.T) {
	dir, id := testIdentity(t)
	store := testStore(t, dir, id, time.Now)
	listener := testListener(t, dir, store)
	invite, request := testPairRequest(t, id, listener.address, time.Now())

	wrongClient, err := pinnedClient(strings.Repeat("a", 64))
	if err != nil {
		t.Fatal(err)
	}
	resp, err := requestPair(t, wrongClient, listener.address, request)
	if err == nil || !strings.Contains(err.Error(), "fingerprint does not match") {
		if resp != nil {
			resp.Body.Close()
		}
		t.Fatalf("wrong fingerprint: got %v", err)
	}
	client, err := pinnedClient(invite.Pin)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(client.CloseIdleConnections)
	requestInfo(t, client, listener.address, newToken(), http.StatusUnauthorized)
	resp, err = requestPair(t, client, listener.address, request)
	if err != nil {
		t.Fatal(err)
	}
	var pair pairResponse
	err = decodeJSON(resp.Body, &pair)
	resp.Body.Close()
	if err != nil || resp.StatusCode != http.StatusCreated || resp.TLS.Version != tls.VersionTLS13 {
		t.Fatalf("pair: HTTP %d, TLS %x, decode error %v", resp.StatusCode, resp.TLS.Version, err)
	}
	if !validConnectionInfo(pair.serverInfo, id.ServerID, id.LibraryID) {
		t.Fatal("unexpected server or device identity")
	}
	resp, err = requestPair(t, client, listener.address, request)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("invite replay returned %d", resp.StatusCode)
	}
	listener.close()

	// A new certificate using the same key and a different IP:port can use
	// the old pin. The device credential and invitation ledger were on disk.
	reloaded, err := loadIdentity(dir, false)
	if err != nil {
		t.Fatal(err)
	}
	next := testListener(t, dir, testStore(t, dir, reloaded, time.Now))
	if info := requestInfo(t, client, next.address, pair.Token, http.StatusOK); info != pair.serverInfo {
		t.Fatal("device identity changed across restart")
	}
	resp, err = requestPair(t, client, next.address, request)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("invite replay after restart returned %d", resp.StatusCode)
	}
	persisted, err := os.ReadFile(filepath.Join(dir, "devices.json"))
	if err != nil || bytes.Contains(persisted, []byte(pair.Token)) || bytes.Contains(persisted, []byte(invite.Code)) {
		t.Fatal("plaintext device token or invitation in persistent state")
	}
	if err := revokeDevice(dir, pair.DeviceID); err != nil {
		t.Fatal(err)
	}
	requestInfo(t, client, next.address, pair.Token, http.StatusUnauthorized)
}

func TestInvitationValidationAndConcurrency(t *testing.T) {
	dir, id := testIdentity(t)
	now := time.Now()
	store := testStore(t, dir, id, func() time.Time { return now })
	_, expired := testPairRequest(t, id, "", now.Add(-inviteTTL))
	if _, status, _ := store.register(expired); status != http.StatusForbidden {
		t.Errorf("expired invitation returned %d", status)
	}
	_, request := testPairRequest(t, id, "", now)
	tampered := request
	tampered.ExpiresAt--
	if _, status, _ := store.register(tampered); status != http.StatusForbidden {
		t.Errorf("tampered invitation returned %d", status)
	}
	tampered = request
	tampered.LibraryID = newID()
	if _, status, _ := store.register(tampered); status != http.StatusForbidden {
		t.Errorf("invitation for a different library returned %d", status)
	}

	// A failed disk write must not consume the invitation.
	path := filepath.Join(dir, "devices.json")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if _, status, _ := store.register(request); status != http.StatusInternalServerError {
		t.Errorf("storage failure returned %d", status)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}

	const clients = 12
	var wait sync.WaitGroup
	results := make(chan int, clients)
	for range clients {
		wait.Go(func() {
			_, status, _ := store.register(request)
			results <- status
		})
	}
	wait.Wait()
	close(results)
	accepted := 0
	for status := range results {
		switch status {
		case 0:
			accepted++
		case http.StatusConflict:
		default:
			t.Errorf("concurrent registration returned %d", status)
		}
	}
	if accepted != 1 {
		t.Fatalf("successful registrations = %d, want 1", accepted)
	}
}

func TestManualIPv4Address(t *testing.T) {
	for input, want := range map[string]string{
		"192.168.0.15":       "192.168.0.15:47840",
		"192.168.0.15:47841": "192.168.0.15:47841",
		"127.0.0.1":          "127.0.0.1:47840",
	} {
		if got, err := endpoint(input); err != nil || got != want {
			t.Errorf("endpoint(%s) = %q, %v, want %q", input, got, err, want)
		}
	}
	for _, input := range []string{"0.0.0.0:47840", "224.0.0.251:5353", "example.com", "https://192.168.0.15", "192.168.0.15:0"} {
		if _, err := endpoint(input); err == nil {
			t.Errorf("accepted invalid endpoint %q", input)
		}
	}
}

func TestSubnetUsesPeerAddress(t *testing.T) {
	_, subnet, err := net.ParseCIDR("192.168.0.0/24")
	if err != nil {
		t.Fatal(err)
	}
	handler := onlySubnet(subnet, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	for peer, want := range map[string]int{
		"192.168.0.15:12345": http.StatusNoContent,
		"192.168.1.15:12345": http.StatusForbidden,
	} {
		r := httptest.NewRequest(http.MethodGet, "/", nil)
		r.Header.Set("X-Forwarded-For", "192.168.0.15")
		r.RemoteAddr = peer
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != want {
			t.Errorf("peer %s returned %d, want %d", peer, w.Code, want)
		}
	}
}

func TestPairCodeExpiryRetryAndSingleUse(t *testing.T) {
	dir, id := testIdentity(t)
	now := time.Now()
	store := testStore(t, dir, id, func() time.Time { return now })
	display, err := issuePairCode(dir, id, "192.168.1.10:47840", now)
	if err != nil {
		t.Fatal(err)
	}
	code := strings.ReplaceAll(display.Code, "-", "")
	if len(code) != 16 {
		t.Fatalf("expected four groups of four characters, got %q", display.Code)
	}
	pin, err := id.publicPin()
	if err != nil {
		t.Fatal(err)
	}
	prefix, err := pairPinPrefix(pin)
	if err != nil || !strings.HasPrefix(code, prefix) {
		t.Fatal("the displayed code must bind to the server's TLS key")
	}
	proof, err := os.ReadFile(filepath.Join(dir, "pair-code.json"))
	if err != nil || bytes.Contains(proof, []byte(display.Code)) {
		t.Fatal("read or persistence error with pairing state")
	}
	wrong := "0000"
	if code[12:] == wrong {
		wrong = "0001"
	}
	for attempt := 0; attempt < pairCodeTries; attempt++ {
		_, status, result := store.registerCode(pairCodeRequest{wrong, "Mac"})
		want := "invalid_pair_code"
		if attempt == pairCodeTries-1 {
			want = "pair_code_locked"
		}
		if status != http.StatusForbidden || result != want {
			t.Fatalf("attempt %d: HTTP %d %s, want %s", attempt, status, result, want)
		}
	}
	store = testStore(t, dir, id, func() time.Time { return now })
	if _, status, result := store.registerCode(pairCodeRequest{code[12:], "Mac"}); status != http.StatusForbidden || result != "pair_code_locked" {
		t.Fatalf("refusing a locked code after restart: HTTP %d, %s", status, result)
	}
	display, err = issuePairCode(dir, id, display.Address, now)
	if err != nil {
		t.Fatal(err)
	}
	code = strings.ReplaceAll(display.Code, "-", "")[12:]
	paired, status, result := store.registerCode(pairCodeRequest{code, "Mac"})
	if status != 0 || paired.Token == "" {
		t.Fatalf("correct code after refresh: HTTP %d, %s", status, result)
	}
	store = testStore(t, dir, id, func() time.Time { return now })
	if _, status, result := store.registerCode(pairCodeRequest{code, "Mac"}); status != http.StatusConflict || result != "invitation_used" {
		t.Fatalf("code replay after restart: HTTP %d, %s", status, result)
	}
	if _, err := issuePairCode(dir, id, display.Address, now); err != nil {
		t.Fatal(err)
	}
	now = now.Add(pairCodeTTL)
	if _, status, result := store.registerCode(pairCodeRequest{code, "Mac"}); status != http.StatusForbidden || result != "pair_code_expired" {
		t.Fatalf("expired code: HTTP %d, %s", status, result)
	}
}
