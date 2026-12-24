package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/eventlog"
)

func lockDataDir(dir string) (func(), error) {
	file, err := os.OpenFile(filepath.Join(dir, "syncd.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	handle := windows.Handle(file.Fd())
	var lock windows.Overlapped
	flags := uint32(windows.LOCKFILE_EXCLUSIVE_LOCK | windows.LOCKFILE_FAIL_IMMEDIATELY)
	if err := windows.LockFileEx(handle, flags, 0, 1, 0, &lock); err != nil {
		file.Close()
		return nil, err
	}
	return func() {
		windows.UnlockFileEx(handle, 0, 1, 0, &lock)
		file.Close()
	}, nil
}

func replaceFile(from, to string) error {
	src, err := windows.UTF16PtrFromString(from)
	if err != nil {
		return err
	}
	dest, err := windows.UTF16PtrFromString(to)
	if err != nil {
		return err
	}
	deadline := time.Now().Add(time.Second)
	for {
		err = windows.MoveFileEx(src, dest, windows.MOVEFILE_REPLACE_EXISTING|windows.MOVEFILE_WRITE_THROUGH)
		// A reader can briefly have the previous file open without delete sharing.
		if !errors.Is(err, windows.ERROR_SHARING_VIOLATION) || time.Now().After(deadline) {
			return err
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func requirePrivateNetwork(ctx context.Context, index int) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	root := os.Getenv("SystemRoot")
	if root == "" {
		return errors.New("Windows SystemRoot is unavailable")
	}
	powershell := filepath.Join(root, "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	script := fmt.Sprintf(
		"Get-NetConnectionProfile -InterfaceIndex %d -ErrorAction Stop | "+
			"Where-Object NetworkCategory -eq 'Private' | Select-Object -ExpandProperty InterfaceIndex", index)
	cmd := exec.CommandContext(ctx, powershell, "-NoProfile", "-NonInteractive", "-Command", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	out, err := cmd.Output()
	if err != nil {
		return fmt.Errorf("query Windows network profile for adapter index %d: %w", index, err)
	}
	if strings.TrimSpace(string(out)) != strconv.Itoa(index) {
		return fmt.Errorf("waiting for a Private network profile on adapter index %d", index)
	}
	return nil
}

type windowsService struct {
	run func(context.Context) error
}

func runWindowsService(run func(context.Context) error) error {
	events, err := eventlog.Open(serviceName)
	if err == nil {
		defer events.Close()
		log.SetOutput(eventWriter{events})
	}
	return svc.Run(serviceName, windowsService{run})
}

type eventWriter struct{ events *eventlog.Log }

func (w eventWriter) Write(msg []byte) (int, error) {
	return len(msg), w.events.Info(1, strings.TrimSpace(string(msg)))
}

func (service windowsService) Execute(_ []string, requests <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	result := make(chan error, 1)
	status <- svc.Status{State: svc.StartPending}
	go func() { result <- service.run(ctx) }()
	current := svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	status <- current
	for {
		select {
		case err := <-result:
			if err != nil {
				log.Print(err)
				return true, 1
			}
			return false, 0
		case request := <-requests:
			switch request.Cmd {
			case svc.Interrogate:
				status <- current
			case svc.Stop, svc.Shutdown:
				current = svc.Status{State: svc.StopPending, WaitHint: 10000}
				status <- current
				cancel()
			}
		}
	}
}
