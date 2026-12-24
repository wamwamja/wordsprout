package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"math/bits"
	"net"
	"syscall"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/sys/windows"
)

var mdnsGroup = &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}

const (
	ipIFList    = 28
	ipAddIFList = 29
	ipUnicastIF = 31
)

func publishDNS(ctx context.Context, lan adapterAddress, port uint16, serverID string) (func(), error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	nic, err := net.InterfaceByIndex(lan.index)
	if err != nil {
		return nil, fmt.Errorf("mDNS interface: %w", err)
	}
	service := newSyncAnnouncement(lan.ip, port, serverID)
	var listeners []func()
	var failures []error
	conn, err := listenMDNS(nic)
	if err == nil {
		listeners = append(listeners, startDiscovery(conn, service, lan.subnet, mdnsGroup))
	} else {
		failures = append(failures, fmt.Errorf("mDNS: %w", err))
	}
	broadcast, err := listenDiscoveryBroadcast(ctx, lan.index)
	if err == nil {
		listeners = append(listeners, startDiscovery(broadcast, service, lan.subnet, nil))
	} else {
		failures = append(failures, fmt.Errorf("LAN discovery broadcast: %w", err))
	}
	if len(listeners) == 0 {
		return nil, errors.Join(failures...)
	}
	for _, failure := range failures {
		log.Print(failure)
	}
	return func() {
		for _, stop := range listeners {
			stop()
		}
	}, nil
}

func listenMDNS(nic *net.Interface) (*net.UDPConn, error) {
	conn, err := net.ListenMulticastUDP("udp4", nic, mdnsGroup)
	if err != nil {
		return nil, err
	}
	if err := setMDNSTTL(conn); err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

func listenDiscoveryBroadcast(ctx context.Context, index int) (*net.UDPConn, error) {
	config := net.ListenConfig{Control: func(_, _ string, raw syscall.RawConn) error {
		var sockErr error
		err := raw.Control(func(fd uintptr) {
			socket := windows.Handle(fd)
			sockErr = errors.Join(
				windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipIFList, 1),
				windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipAddIFList, index),
				windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipUnicastIF, int(bits.ReverseBytes32(uint32(index)))),
			)
		})
		return errors.Join(err, sockErr)
	}}
	conn, err := config.ListenPacket(ctx, "udp4", fmt.Sprintf(":%d", defaultPort))
	if err != nil {
		return nil, err
	}
	return conn.(*net.UDPConn), nil
}

func startDiscovery(conn *net.UDPConn, service syncAnnouncement, subnet *net.IPNet, group *net.UDPAddr) func() {
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer conn.Close()
		serveDiscovery(conn, service, subnet, group, stop)
	}()
	return func() {
		close(stop)
		conn.SetReadDeadline(time.Now())
		<-done
	}
}

func setMDNSTTL(conn *net.UDPConn) error {
	raw, err := conn.SyscallConn()
	if err != nil {
		return err
	}
	var sockErr error
	if err := raw.Control(func(fd uintptr) {
		socket := windows.Handle(fd)
		sockErr = errors.Join(
			windows.SetsockoptInt(socket, windows.IPPROTO_IP, windows.IP_MULTICAST_TTL, 255),
			windows.SetsockoptInt(socket, windows.IPPROTO_IP, windows.IP_TTL, 255),
		)
	}); err != nil {
		return err
	}
	return sockErr
}

func serveDiscovery(conn *net.UDPConn, service syncAnnouncement, subnet *net.IPNet, group *net.UDPAddr, stop <-chan struct{}) {
	send := func(msg dnsmessage.Message, target *net.UDPAddr) {
		packet, err := msg.Pack()
		if err == nil {
			conn.WriteToUDP(packet, target)
		}
	}
	var repeat time.Time
	if group != nil {
		send(service.announcement(false), group)
		repeat = time.Now().Add(time.Second)
	}
	buffer := make([]byte, 4096)
	for {
		select {
		case <-stop:
			if group != nil {
				send(service.announcement(true), group)
			}
			return
		default:
		}
		if !repeat.IsZero() && !time.Now().Before(repeat) {
			send(service.announcement(false), group)
			repeat = time.Time{}
		}
		conn.SetReadDeadline(time.Now().Add(time.Second))
		n, from, err := conn.ReadFromUDP(buffer)
		if err != nil {
			var timeout net.Error
			if errors.As(err, &timeout) && timeout.Timeout() {
				continue
			}
			log.Printf("LAN discovery %s: %v", conn.LocalAddr(), err)
			return
		}
		if !subnet.Contains(from.IP) {
			continue
		}
		var query dnsmessage.Message
		if query.Unpack(buffer[:n]) != nil {
			continue
		}
		var response dnsmessage.Message
		target := from
		if group == nil {
			response = service.broadcastResponse(query)
		} else {
			var unicast bool
			response, unicast = service.response(query, from.Port != group.Port)
			if !unicast {
				target = group
			}
		}
		if len(response.Answers) == 0 {
			continue
		}
		send(response, target)
	}
}
