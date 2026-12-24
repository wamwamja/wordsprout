package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

const defaultPort = 47840

var version = "dev"

func main() {
	log.SetFlags(0)
	if len(os.Args) < 2 {
		log.Fatal("usage: wordsprout-syncd <serve|service|invite|pair-code|pair|info|devices|revoke|library|version> [options]")
	}
	if err := runCommand(os.Args[1], os.Args[2:]); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return
		}
		log.Fatal(err)
	}
}

func runCommand(command string, args []string) error {
	switch command {
	case "serve", "service":
		return serveCommand(command, args)
	case "invite", "pair-code":
		return inviteCommand(command, args)
	case "pair":
		return pairCommand(args)
	case "info":
		return infoCommand(args)
	case "devices", "revoke":
		return devicesCommand(command, args)
	case "library":
		return libraryCommand(args)
	case "version":
		if len(args) != 0 {
			return errors.New("version takes no arguments")
		}
		fmt.Println(version)
		return nil
	default:
		return fmt.Errorf("unknown command %q", command)
	}
}

func defaultDataDir() string {
	if root := os.Getenv("ProgramData"); root != "" {
		return filepath.Join(root, "WordSprout", "Sync")
	}
	return userDataDir()
}

func userDataDir() string {
	root, err := os.UserConfigDir()
	if err != nil {
		return ".wordsprout-sync"
	}
	return filepath.Join(root, "WordSprout", "Sync")
}

func parseFlags(flags *flag.FlagSet, args []string) error {
	if err := flags.Parse(args); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return errors.New("unexpected positional arguments")
	}
	return nil
}

func encodeJSON(w io.Writer, value any) error {
	return json.NewEncoder(w).Encode(value)
}

func usableIPv4(ip netip.Addr) bool {
	return ip.Is4() && (ip.IsGlobalUnicast() || ip.IsLoopback() || ip.IsLinkLocalUnicast())
}

func endpoint(value string) (string, error) {
	if ip, err := netip.ParseAddr(value); err == nil && usableIPv4(ip) {
		return netip.AddrPortFrom(ip, defaultPort).String(), nil
	}
	addr, err := netip.ParseAddrPort(value)
	if err != nil || !usableIPv4(addr.Addr()) || addr.Port() == 0 {
		return "", errors.New("expected an IPv4 address and optional :port")
	}
	return addr.String(), nil
}

type listenerStatus struct {
	Address string `json:"address"`
}

func inviteCommand(command string, args []string) error {
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	dir := flags.String("data", defaultDataDir(), "server data directory")
	address := flags.String("address", "", "override the server's current IPv4 address[:port]")
	out := flags.String("out", "", "write invitation JSON to this file")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	id, err := loadIdentity(*dir, false)
	if err != nil {
		return err
	}
	if *address == "" {
		var status listenerStatus
		if err := readJSON(filepath.Join(*dir, "endpoint.json"), &status); err != nil {
			return fmt.Errorf("no active listener address; start the service or use -address: %w", err)
		}
		*address = status.Address
	}
	normalized, err := endpoint(*address)
	if err != nil {
		return err
	}
	if command == "pair-code" {
		code, err := issuePairCode(*dir, id, normalized, time.Now())
		if err != nil {
			return err
		}
		if *out != "" {
			return writeNewJSON(*out, code)
		}
		return encodeJSON(os.Stdout, code)
	}
	invite, err := id.issueInvitation(normalized, time.Now())
	if err != nil {
		return err
	}
	if *out != "" {
		return writeNewJSON(*out, invite)
	}
	return encodeJSON(os.Stdout, invite)
}

type connection struct {
	Address string `json:"address"`
	Pin     string `json:"spki_sha256"`
	pairResponse
}

func validConnectionInfo(info serverInfo, wantServer, wantLibrary string) bool {
	return info.Protocol == protocol && info.ServerID == wantServer && info.LibraryID == wantLibrary &&
		len(info.Epoch) == 36 && len(info.DeviceID) == 36
}

func pairCommand(args []string) error {
	flags := flag.NewFlagSet("pair", flag.ContinueOnError)
	source := flags.String("invite", "", "invitation JSON file")
	address := flags.String("address", "", "override the address from the invitation with IPv4[:port]")
	name := flags.String("name", "", "a display name for this device")
	out := flags.String("out", "", "save paired credentials to this new file")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if *source == "" || *name == "" || *out == "" {
		return errors.New("-invite, -name and -out are required")
	}
	var invite invitation
	if err := readJSON(*source, &invite); err != nil {
		return err
	}
	if invite.Protocol != protocol || invite.ExpiresAt <= time.Now().UnixMilli() {
		return errors.New("unsupported protocol or expired invitation")
	}
	if *address == "" {
		*address = invite.Address
	}
	normalized, err := endpoint(*address)
	if err != nil {
		return err
	}
	client, err := pinnedClient(invite.Pin)
	if err != nil {
		return err
	}
	defer client.CloseIdleConnections()
	// Reserve the output before consuming the one-time invitation.
	file, err := os.OpenFile(*out, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	saved := false
	defer func() {
		if !saved {
			file.Close()
			os.Remove(*out)
		}
	}()

	body := bytes.NewBuffer(nil)
	if err := encodeJSON(body, pairRequest{
		ServerID: invite.ServerID, LibraryID: invite.LibraryID,
		Code: invite.Code, ExpiresAt: invite.ExpiresAt, Name: *name,
	}); err != nil {
		return err
	}
	req, err := http.NewRequest(http.MethodPost, "https://"+normalized+apiPath+"/pair", body)
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	var reply pairResponse
	if err := callAPI(client, req, http.StatusCreated, &reply); err != nil {
		return err
	}
	if !validConnectionInfo(reply.serverInfo, invite.ServerID, invite.LibraryID) || len(reply.Token) != 43 {
		return errors.New("the pairing response did not match the invitation")
	}
	result := connection{Address: normalized, Pin: invite.Pin, pairResponse: reply}
	if err := saveNewJSON(file, result); err != nil {
		return fmt.Errorf("could not save credentials for device %s: %w", reply.DeviceID, err)
	}
	saved = true
	return encodeJSON(os.Stdout, reply.serverInfo)
}

func infoCommand(args []string) error {
	flags := flag.NewFlagSet("info", flag.ContinueOnError)
	file := flags.String("connection", "", "paired credentials JSON file")
	address := flags.String("address", "", "override the saved address with IPv4[:port]")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if *file == "" {
		return errors.New("-connection is required")
	}
	var session connection
	if err := readJSON(*file, &session); err != nil {
		return err
	}
	if *address == "" {
		*address = session.Address
	}
	normalized, err := endpoint(*address)
	if err != nil {
		return err
	}
	client, err := pinnedClient(session.Pin)
	if err != nil {
		return err
	}
	defer client.CloseIdleConnections()
	req, err := http.NewRequest(http.MethodGet, "https://"+normalized+apiPath+"/info", nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+session.Token)
	var info serverInfo
	if err := callAPI(client, req, http.StatusOK, &info); err != nil {
		return err
	}
	if !validConnectionInfo(info, session.ServerID, session.LibraryID) || info.DeviceID != session.DeviceID {
		return errors.New("the server identity does not match the saved pairing")
	}
	if info.Epoch != session.Epoch {
		return errors.New("the service was restored; pair it again")
	}
	return encodeJSON(os.Stdout, info)
}

func pinnedClient(pin string) (*http.Client, error) {
	decoded, err := hex.DecodeString(pin)
	if err != nil || len(decoded) != 32 {
		return nil, errors.New("expected a SHA-256 public-key fingerprint")
	}
	pin = hex.EncodeToString(decoded)
	dialer := &net.Dialer{Timeout: 5 * time.Second}
	return &http.Client{
		Timeout: 12 * time.Second,
		// A device token or invitation is scoped to one verified service.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Transport: &http.Transport{
			DialContext:         dialer.DialContext,
			TLSHandshakeTimeout: 5 * time.Second,
			TLSClientConfig: &tls.Config{
				MinVersion: tls.VersionTLS13,
				// Trust is anchored in the invitation's public key instead of the OS CA store.
				InsecureSkipVerify: true,
				VerifyConnection: func(state tls.ConnectionState) error {
					if len(state.PeerCertificates) == 0 {
						return errors.New("server did not present a certificate")
					}
					cert := state.PeerCertificates[0]
					if spkiPin(cert.RawSubjectPublicKeyInfo) != pin {
						return errors.New("server public-key fingerprint does not match")
					}
					now := time.Now()
					if now.Before(cert.NotBefore) || now.After(cert.NotAfter) {
						return errors.New("server certificate is outside its validity period")
					}
					return nil
				},
			},
		},
	}, nil
}

func devicesCommand(command string, args []string) error {
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	dir := flags.String("data", defaultDataDir(), "server data directory")
	var id *string
	if command == "revoke" {
		id = flags.String("id", "", "device ID to revoke")
	}
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if id != nil {
		if *id == "" {
			return errors.New("-id is required")
		}
		return revokeDevice(*dir, *id)
	}
	store, err := loadPairingStore(*dir, identity{}, time.Now)
	if err != nil {
		return err
	}
	active := make([]device, 0)
	for _, entry := range store.devices {
		if !store.revoked(entry.ID) {
			active = append(active, entry.device)
		}
	}
	return encodeJSON(os.Stdout, active)
}

func saveNewJSON(file *os.File, value any) error {
	err := encodeJSON(file, value)
	if err == nil {
		err = file.Sync()
	}
	return errors.Join(err, file.Close())
}

func writeNewJSON(path string, value any) error {
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	if err := saveNewJSON(file, value); err != nil {
		os.Remove(path)
		return err
	}
	return nil
}

func serveCommand(command string, args []string) error {
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	dataDir := defaultDataDir()
	if command == "serve" {
		dataDir = userDataDir()
	}
	dir := flags.String("data", dataDir, "server data directory")
	nic := flags.String("interface", "", "network adapter name (defaults to loopback only)")
	port := flags.Int("port", defaultPort, "HTTPS port")
	noMDNS := flags.Bool("no-mdns", false, "disable LAN discovery")
	if err := parseFlags(flags, args); err != nil {
		return err
	}
	if *port < 1 || *port > 65535 {
		return errors.New("-port must be between 1 and 65535")
	}
	service := func(ctx context.Context) error {
		return serve(ctx, *dir, *nic, strconv.Itoa(*port), !*noMDNS)
	}
	if command == "service" {
		return runWindowsService(service)
	}
	return runConsole(service)
}
