package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"
	"time"
)

const (
	serviceName    = "WordSproutSync"
	dnsServiceType = "_wordsprout-sync._tcp.local"
	probeInterval  = 5 * time.Second
)

type adapterAddress struct {
	index  int
	ip     net.IP
	subnet *net.IPNet
}

func runConsole(run func(context.Context) error) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return run(ctx)
}

func adapter(ctx context.Context, name string) (adapterAddress, error) {
	if name == "" {
		return adapterAddress{ip: net.IPv4(127, 0, 0, 1), subnet: &net.IPNet{
			IP: net.IPv4(127, 0, 0, 0).To4(), Mask: net.CIDRMask(8, 32),
		}}, nil
	}
	nic, err := net.InterfaceByName(name)
	if err != nil {
		return adapterAddress{}, err
	}
	if nic.Flags&net.FlagUp == 0 || nic.Flags&net.FlagLoopback != 0 {
		return adapterAddress{}, fmt.Errorf("adapter %q is not an active LAN adapter", name)
	}
	if err := requirePrivateNetwork(ctx, nic.Index); err != nil {
		return adapterAddress{}, err
	}
	addresses, err := nic.Addrs()
	if err != nil {
		return adapterAddress{}, err
	}
	for _, raw := range addresses {
		addr, ok := raw.(*net.IPNet)
		if !ok {
			continue
		}
		ip := addr.IP.To4()
		if ip == nil || !ip.IsGlobalUnicast() {
			continue
		}
		mask := addr.Mask
		return adapterAddress{index: nic.Index, ip: ip, subnet: &net.IPNet{IP: ip.Mask(mask), Mask: mask}}, nil
	}
	return adapterAddress{}, fmt.Errorf("no usable IPv4 address on %q", name)
}

func onlySubnet(subnet *net.IPNet, handler http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		host, _, err := net.SplitHostPort(req.RemoteAddr)
		if err != nil || !subnet.Contains(net.ParseIP(host)) {
			writeResponse(w, http.StatusForbidden, apiError{"outside_local_subnet"})
			return
		}
		handler.ServeHTTP(w, req)
	})
}

type runningListener struct {
	address        string
	network        string
	interfaceIndex int
	server         *http.Server
	exited         chan error
	stopDiscovery  func()
}

func listen(dir, port string, lan adapterAddress, config *tls.Config, handler http.Handler) (*runningListener, error) {
	socket, err := net.Listen("tcp4", net.JoinHostPort(lan.ip.String(), port))
	if err != nil {
		return nil, err
	}
	address := socket.Addr().String()
	if err := writeJSON(filepath.Join(dir, "endpoint.json"), listenerStatus{Address: address}); err != nil {
		socket.Close()
		return nil, err
	}
	server := &http.Server{
		Handler: onlySubnet(lan.subnet, handler), TLSConfig: config,
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second,
		WriteTimeout: 15 * time.Second, IdleTimeout: 30 * time.Second,
		MaxHeaderBytes: 8 << 10,
	}
	active := &runningListener{
		address: address, network: lan.subnet.String(), interfaceIndex: lan.index,
		server: server, exited: make(chan error, 1),
	}
	go func() { active.exited <- server.ServeTLS(socket, "", "") }()
	return active, nil
}

func (running *runningListener) close() {
	if running != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		if running.server.Shutdown(ctx) != nil {
			running.server.Close()
		}
		if running.stopDiscovery != nil {
			running.stopDiscovery()
		}
	}
}

func serve(ctx context.Context, dir, nic, port string, mdns bool) error {
	if err := os.MkdirAll(filepath.Join(dir, "revoked"), 0700); err != nil {
		return err
	}
	release, err := lockDataDir(dir)
	if err != nil {
		return fmt.Errorf("lock server data directory: %w", err)
	}
	defer release()
	statusPath := filepath.Join(dir, "endpoint.json")
	if err := os.Remove(statusPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	defer os.Remove(statusPath)

	id, err := loadIdentity(dir, true)
	if err != nil {
		return err
	}
	config, err := id.tlsConfig(time.Now())
	if err != nil {
		return err
	}
	store, err := loadPairingStore(dir, id, time.Now)
	if err != nil {
		return err
	}
	library, err := openLibrary(dir, id)
	if err != nil {
		return fmt.Errorf("open replication library: %w", err)
	}
	defer library.db.Close()
	handler := store.handler(library)
	var active *runningListener
	defer func() { active.close() }()
	lastIssue := ""
	report := func(issue error) {
		if issue == nil {
			lastIssue = ""
		} else if issue.Error() != lastIssue {
			log.Print(issue)
			lastIssue = issue.Error()
		}
	}

	for {
		lan, probeErr := adapter(ctx, nic)
		address := net.JoinHostPort(lan.ip.String(), port)
		if active != nil && (probeErr != nil || active.address != address ||
			active.interfaceIndex != lan.index || active.network != lan.subnet.String()) {
			active.close()
			active = nil
			os.Remove(statusPath)
		}
		if ctx.Err() != nil {
			return nil
		}
		if probeErr == nil && active == nil {
			active, probeErr = listen(dir, port, lan, config, handler)
			if probeErr == nil {
				log.Printf("WordSprout HTTPS listening on %s", active.address)
			}
		}
		if probeErr == nil && active != nil && lan.index != 0 && mdns && active.stopDiscovery == nil {
			boundPort, _ := strconv.Atoi(port)
			active.stopDiscovery, probeErr = publishDNS(ctx, lan, uint16(boundPort), id.ServerID)
			if probeErr == nil {
				log.Printf("mDNS published %s on %s", dnsServiceType, lan.ip)
			}
		}
		report(probeErr)
		if nic == "" && probeErr != nil {
			return probeErr
		}
		var exited <-chan error
		if active != nil {
			exited = active.exited
		}
		timer := time.NewTimer(probeInterval)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil
		case err := <-exited:
			timer.Stop()
			active.close()
			active = nil
			os.Remove(statusPath)
			return fmt.Errorf("HTTPS listener stopped: %w", err)
		case <-timer.C:
		}
	}
}
