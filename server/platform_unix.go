//go:build darwin || linux

package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"syscall"
)

func lockDataDir(dir string) (func(), error) {
	file, err := os.OpenFile(filepath.Join(dir, "syncd.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		file.Close()
		return nil, err
	}
	return func() { file.Close() }, nil
}

func replaceFile(from, to string) error {
	return os.Rename(from, to)
}

func requirePrivateNetwork(context.Context, int) error { return nil }

func runWindowsService(func(context.Context) error) error {
	return errors.New("service mode is available on Windows")
}

func publishDNS(context.Context, adapterAddress, uint16, string) (func(), error) {
	return nil, errors.New("Windows mDNS publishing is unavailable on this platform")
}
