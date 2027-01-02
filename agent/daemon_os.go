package main

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
)

const (
	launchAgentLabel          = "dev.triasbrata.wren-agent"
	launchAgentFilename       = "dev.triasbrata.wren-agent.plist"
	systemdUnitName           = "wren-agent.service"
	serviceManagerLaunchd     = "launchd"
	serviceManagerSystemd     = "systemd"
	serviceManagerDetached    = "detached"
	daemonServiceStopTimeout  = 15 * time.Second
	daemonServiceStartTimeout = 10 * time.Second
)

// daemonServiceEnv holds OS-service configuration and injectable hooks so unit
// tests can exercise macOS LaunchAgent, Linux systemd --user, and detached
// fallback lifecycles without ever touching the host's real service manager.
type daemonServiceEnv struct {
	goos          string
	homeDir       string
	uid           int
	binaryPath    string
	sockPath      string
	lockPath      string
	logDir        string
	runCmd        func(ctx context.Context, name string, args ...string) ([]byte, error)
	lookPath      func(file string) (string, error)
	signalTerm    func(pid int) error
	signalKill    func(pid int) error
	startDetached func(binaryPath, sockPath string) error
	stopTimeout   time.Duration
	startTimeout  time.Duration
}

type daemonStatusTab struct {
	Ws      string `json:"ws"`
	Tab     string `json:"tab"`
	Backend string `json:"backend"`
	Session string `json:"session"`
	State   string `json:"state"`
	Alive   bool   `json:"alive"`
	Cwd     string `json:"cwd,omitempty"`
	Name    string `json:"name,omitempty"`
}

type daemonStatusResult struct {
	Running          bool              `json:"running"`
	PID              int               `json:"pid"`
	Version          string            `json:"version"`
	Socket           string            `json:"socket"`
	ServiceManager   string            `json:"service_manager"`
	ServiceInstalled bool              `json:"service_installed"`
	ServicePath      string            `json:"service_path,omitempty"`
	Tabs             []daemonStatusTab `json:"tabs"`
}

type daemonInstallResult struct {
	Installed      bool   `json:"installed"`
	ServiceManager string `json:"service_manager"`
	ServicePath    string `json:"service_path,omitempty"`
	Socket         string `json:"socket"`
	Fallback       bool   `json:"fallback,omitempty"`
}

type daemonUninstallResult struct {
	Uninstalled    bool   `json:"uninstalled"`
	WasRunning     bool   `json:"was_running"`
	ServiceManager string `json:"service_manager"`
	ServicePath    string `json:"service_path,omitempty"`
	Socket         string `json:"socket"`
}

type daemonStopResult struct {
	Stopped        bool   `json:"stopped"`
	WasRunning     bool   `json:"was_running"`
	ServiceManager string `json:"service_manager"`
	Socket         string `json:"socket"`
}

type daemonRestartResult struct {
	Restarted      bool   `json:"restarted"`
	WasRunning     bool   `json:"was_running"`
	PID            int    `json:"pid"`
	ServiceManager string `json:"service_manager"`
	Socket         string `json:"socket"`
}

func defaultDaemonServiceEnv(sockPath, binaryPath string) (*daemonServiceEnv, error) {
	if sockPath == "" {
		sockPath = daemonSocketPath()
	}
	if binaryPath == "" {
		self, err := os.Executable()
		if err != nil {
			return nil, fmt.Errorf("locate executable: %w", err)
		}
		if resolved, err := filepath.EvalSymlinks(self); err == nil && resolved != "" {
			self = resolved
		}
		binaryPath = self
	}
	dir := filepath.Dir(sockPath)
	return &daemonServiceEnv{
		goos:       runtime.GOOS,
		homeDir:    home(),
		uid:        os.Getuid(),
		binaryPath: binaryPath,
		sockPath:   sockPath,
		lockPath:   filepath.Join(dir, "daemon.lock"),
		logDir:     dir,
		runCmd: func(ctx context.Context, name string, args ...string) ([]byte, error) {
			return exec.CommandContext(ctx, name, args...).CombinedOutput()
		},
		lookPath:      exec.LookPath,
		signalTerm:    signalProcessTerm,
		signalKill:    signalProcessKill,
		startDetached: startDetachedDaemon,
		stopTimeout:   daemonServiceStopTimeout,
		startTimeout:  daemonServiceStartTimeout,
	}, nil
}

func (e *daemonServiceEnv) normalize() {
	if e.goos == "" {
		e.goos = runtime.GOOS
	}
	if e.homeDir == "" {
		e.homeDir = home()
	}
	if e.sockPath == "" {
		e.sockPath = daemonSocketPath()
	}
	if e.lockPath == "" {
		e.lockPath = filepath.Join(filepath.Dir(e.sockPath), "daemon.lock")
	}
	if e.logDir == "" {
		e.logDir = filepath.Dir(e.sockPath)
	}
	if e.runCmd == nil {
		e.runCmd = func(ctx context.Context, name string, args ...string) ([]byte, error) {
			return exec.CommandContext(ctx, name, args...).CombinedOutput()
		}
	}
	if e.lookPath == nil {
		e.lookPath = exec.LookPath
	}
	if e.signalTerm == nil {
		e.signalTerm = signalProcessTerm
	}
	if e.signalKill == nil {
		e.signalKill = signalProcessKill
	}
	if e.startDetached == nil {
		e.startDetached = startDetachedDaemon
	}
	if e.stopTimeout <= 0 {
		e.stopTimeout = daemonServiceStopTimeout
	}
	if e.startTimeout <= 0 {
		e.startTimeout = daemonServiceStartTimeout
	}
}

func signalProcessTerm(pid int) error {
	if pid <= 0 {
		return nil
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return err
	}
	err = p.Signal(syscall.SIGTERM)
	if err != nil && runtime.GOOS == "windows" {
		return p.Kill()
	}
	if errors.Is(err, os.ErrProcessDone) || errors.Is(err, syscall.ESRCH) {
		return nil
	}
	return err
}

func signalProcessKill(pid int) error {
	if pid <= 0 {
		return nil
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return err
	}
	err = p.Kill()
	if errors.Is(err, os.ErrProcessDone) || errors.Is(err, syscall.ESRCH) {
		return nil
	}
	return err
}

// startDetachedDaemon spawns `binaryPath daemon --sock sockPath` detached from
// the caller's session/terminal via daemonAttrs() (setsid on Unix, detached
// process group on Windows).
func startDetachedDaemon(binaryPath, sockPath string) error {
	dir := filepath.Dir(sockPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create daemon dir: %w", err)
	}
	errf, err := os.OpenFile(filepath.Join(dir, "daemon.err"), os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return fmt.Errorf("open daemon.err: %w", err)
	}
	defer errf.Close()

	var cmd *exec.Cmd
	for _, attr := range daemonAttrs() {
		cmd = exec.Command(binaryPath, "daemon", "--sock", sockPath)
		cmd.Dir = dir
		cmd.Stdout, cmd.Stderr = errf, errf
		cmd.SysProcAttr = attr
		if err = cmd.Start(); err == nil {
			break
		}
	}
	if err != nil {
		return fmt.Errorf("start detached daemon: %w", err)
	}
	go func(c *exec.Cmd) { _ = c.Wait() }(cmd)
	return nil
}

// ---- Service file paths & rendering ----------------------------------------

func launchAgentPath(homeDir string) string {
	return filepath.Join(homeDir, "Library", "LaunchAgents", launchAgentFilename)
}

func systemdUnitPath(homeDir string) string {
	return filepath.Join(homeDir, ".config", "systemd", "user", systemdUnitName)
}

func xmlEscapeString(s string) string {
	var buf bytes.Buffer
	_ = xml.EscapeText(&buf, []byte(s))
	return buf.String()
}

// renderLaunchAgentPlist generates a valid macOS user-session LaunchAgent plist
// pinned to the Aqua session type so child claude/agy processes retain macOS
// Keychain and login-shell access.
func renderLaunchAgentPlist(binaryPath, sockPath, logDir string) string {
	outLog := filepath.Join(logDir, "daemon.out.log")
	errLog := filepath.Join(logDir, "daemon.err.log")
	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n")
	b.WriteString(`<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">` + "\n")
	b.WriteString(`<plist version="1.0">` + "\n")
	b.WriteString("<dict>\n")
	b.WriteString("\t<key>Label</key>\n")
	b.WriteString("\t<string>" + xmlEscapeString(launchAgentLabel) + "</string>\n")
	b.WriteString("\t<key>ProgramArguments</key>\n")
	b.WriteString("\t<array>\n")
	b.WriteString("\t\t<string>" + xmlEscapeString(binaryPath) + "</string>\n")
	b.WriteString("\t\t<string>daemon</string>\n")
	b.WriteString("\t\t<string>--sock</string>\n")
	b.WriteString("\t\t<string>" + xmlEscapeString(sockPath) + "</string>\n")
	b.WriteString("\t</array>\n")
	b.WriteString("\t<key>RunAtLoad</key>\n")
	b.WriteString("\t<true/>\n")
	b.WriteString("\t<key>KeepAlive</key>\n")
	b.WriteString("\t<true/>\n")
	b.WriteString("\t<key>LimitLoadToSessionType</key>\n")
	b.WriteString("\t<string>Aqua</string>\n")
	b.WriteString("\t<key>ProcessType</key>\n")
	b.WriteString("\t<string>Interactive</string>\n")
	b.WriteString("\t<key>StandardOutPath</key>\n")
	b.WriteString("\t<string>" + xmlEscapeString(outLog) + "</string>\n")
	b.WriteString("\t<key>StandardErrorPath</key>\n")
	b.WriteString("\t<string>" + xmlEscapeString(errLog) + "</string>\n")
	b.WriteString("</dict>\n")
	b.WriteString("</plist>\n")
	return b.String()
}

func quoteSystemdArg(s string) string {
	// Escape systemd specifier '%' first, then backslash and quotes.
	s = strings.ReplaceAll(s, "%", "%%")
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return `"` + s + `"`
}

// renderSystemdUnit generates a Linux `systemd --user` service unit for the
// persistent jeansh-agent host daemon.
func renderSystemdUnit(binaryPath, sockPath string) string {
	execStart := fmt.Sprintf("%s daemon --sock %s", quoteSystemdArg(binaryPath), quoteSystemdArg(sockPath))
	var b strings.Builder
	b.WriteString("[Unit]\n")
	b.WriteString("Description=Wren Agent Host Daemon\n")
	b.WriteString("After=network.target\n\n")
	b.WriteString("[Service]\n")
	b.WriteString("Type=simple\n")
	b.WriteString("ExecStart=" + execStart + "\n")
	b.WriteString("Restart=on-failure\n")
	b.WriteString("RestartSec=2\n")
	b.WriteString("KillMode=process\n")
	b.WriteString("TimeoutStopSec=20\n\n")
	b.WriteString("[Install]\n")
	b.WriteString("WantedBy=default.target\n")
	return b.String()
}

// ---- Detection & readiness polling -----------------------------------------

func (e *daemonServiceEnv) detectServiceManager(ctx context.Context) string {
	e.normalize()
	switch e.goos {
	case "darwin":
		return serviceManagerLaunchd
	case "linux":
		if _, err := e.lookPath("systemctl"); err == nil {
			probeCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
			_, rerr := e.runCmd(probeCtx, "systemctl", "--user", "show-environment")
			cancel()
			if rerr == nil {
				return serviceManagerSystemd
			}
		}
		return serviceManagerDetached
	default:
		return serviceManagerDetached
	}
}

func daemonLockHeld(lockPath string) bool {
	if lockPath == "" {
		return false
	}
	if _, err := os.Stat(lockPath); err != nil {
		return false
	}
	f, ok, err := lockFile(lockPath, true)
	if err != nil {
		return false
	}
	if ok {
		_ = f.Close()
		return false
	}
	return true
}

func readDaemonLockPID(lockPath string) int {
	if lockPath == "" {
		return 0
	}
	// Read daemon.pid first because Windows LockFileEx places a mandatory lock
	// on daemon.lock that blocks os.ReadFile from other processes/handles.
	pidPath := filepath.Join(filepath.Dir(lockPath), "daemon.pid")
	for _, p := range []string{pidPath, lockPath} {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		if pid, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil && pid > 0 {
			return pid
		}
	}
	return 0
}

func daemonIsRunning(sockPath, lockPath string) bool {
	return probeDaemonSocket(sockPath) || daemonLockHeld(lockPath)
}

func waitDaemonStopped(ctx context.Context, sockPath, lockPath string) error {
	if !daemonIsRunning(sockPath, lockPath) {
		return nil
	}
	tick := time.NewTicker(25 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("daemon did not stop before deadline: %w", ctx.Err())
		case <-tick.C:
			if !daemonIsRunning(sockPath, lockPath) {
				return nil
			}
		}
	}
}

func waitDaemonReady(ctx context.Context, sockPath string) error {
	if probeDaemonSocket(sockPath) {
		return nil
	}
	tick := time.NewTicker(25 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return fmt.Errorf("daemon socket %s did not become ready before deadline: %w", sockPath, ctx.Err())
		case <-tick.C:
			if probeDaemonSocket(sockPath) {
				return nil
			}
		}
	}
}

func fileExists(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

// ---- Service lifecycle operations ------------------------------------------

func (e *daemonServiceEnv) install(ctx context.Context) (*daemonInstallResult, error) {
	e.normalize()
	mgr := e.detectServiceManager(ctx)

	switch mgr {
	case serviceManagerLaunchd:
		plistPath := launchAgentPath(e.homeDir)
		if err := os.MkdirAll(filepath.Dir(plistPath), 0o755); err != nil {
			return nil, fmt.Errorf("create LaunchAgents dir: %w", err)
		}
		if err := os.MkdirAll(e.logDir, 0o700); err != nil {
			return nil, fmt.Errorf("create daemon log dir: %w", err)
		}
		content := renderLaunchAgentPlist(e.binaryPath, e.sockPath, e.logDir)
		if err := writeFileAtomic(plistPath, []byte(content)); err != nil {
			return nil, fmt.Errorf("write LaunchAgent plist: %w", err)
		}
		_ = os.Chmod(plistPath, 0o644)

		domain := fmt.Sprintf("gui/%d", e.uid)
		target := fmt.Sprintf("%s/%s", domain, launchAgentLabel)
		// Unload any prior registration cleanly (ignore error if not loaded).
		_, _ = e.runCmd(ctx, "launchctl", "bootout", target)
		_, _ = e.runCmd(ctx, "launchctl", "enable", target)
		if out, err := e.runCmd(ctx, "launchctl", "bootstrap", domain, plistPath); err != nil {
			return nil, fmt.Errorf("launchctl bootstrap %s: %w (%s)", domain, err, strings.TrimSpace(string(out)))
		}
		return &daemonInstallResult{
			Installed:      true,
			ServiceManager: serviceManagerLaunchd,
			ServicePath:    plistPath,
			Socket:         e.sockPath,
		}, nil

	case serviceManagerSystemd:
		unitPath := systemdUnitPath(e.homeDir)
		if err := os.MkdirAll(filepath.Dir(unitPath), 0o755); err != nil {
			return nil, fmt.Errorf("create systemd user dir: %w", err)
		}
		if err := os.MkdirAll(e.logDir, 0o700); err != nil {
			return nil, fmt.Errorf("create daemon log dir: %w", err)
		}
		content := renderSystemdUnit(e.binaryPath, e.sockPath)
		if err := writeFileAtomic(unitPath, []byte(content)); err != nil {
			return nil, fmt.Errorf("write systemd unit: %w", err)
		}
		_ = os.Chmod(unitPath, 0o644)

		if out, err := e.runCmd(ctx, "systemctl", "--user", "daemon-reload"); err != nil {
			return nil, fmt.Errorf("systemctl --user daemon-reload: %w (%s)", err, strings.TrimSpace(string(out)))
		}
		if out, err := e.runCmd(ctx, "systemctl", "--user", "enable", systemdUnitName); err != nil {
			return nil, fmt.Errorf("systemctl --user enable: %w (%s)", err, strings.TrimSpace(string(out)))
		}
		if out, err := e.runCmd(ctx, "systemctl", "--user", "restart", systemdUnitName); err != nil {
			return nil, fmt.Errorf("systemctl --user restart: %w (%s)", err, strings.TrimSpace(string(out)))
		}
		return &daemonInstallResult{
			Installed:      true,
			ServiceManager: serviceManagerSystemd,
			ServicePath:    unitPath,
			Socket:         e.sockPath,
		}, nil

	default:
		if !probeDaemonSocket(e.sockPath) {
			if err := e.startDetached(e.binaryPath, e.sockPath); err != nil {
				return nil, err
			}
			waitCtx, cancel := context.WithTimeout(ctx, e.startTimeout)
			defer cancel()
			if err := waitDaemonReady(waitCtx, e.sockPath); err != nil {
				return nil, err
			}
		}
		return &daemonInstallResult{
			Installed:      true,
			ServiceManager: serviceManagerDetached,
			Socket:         e.sockPath,
			Fallback:       true,
		}, nil
	}
}

func (e *daemonServiceEnv) status(ctx context.Context) *daemonStatusResult {
	e.normalize()
	mgr := e.detectServiceManager(ctx)
	var servicePath string
	var serviceInstalled bool
	switch mgr {
	case serviceManagerLaunchd:
		servicePath = launchAgentPath(e.homeDir)
		serviceInstalled = fileExists(servicePath)
	case serviceManagerSystemd:
		servicePath = systemdUnitPath(e.homeDir)
		serviceInstalled = fileExists(servicePath)
	}
	res := &daemonStatusResult{
		Running:          false,
		PID:              0,
		Version:          "",
		Socket:           e.sockPath,
		ServiceManager:   mgr,
		ServiceInstalled: serviceInstalled,
		ServicePath:      servicePath,
		Tabs:             []daemonStatusTab{},
	}

	pid := readDaemonLockPID(e.lockPath)
	if probeDaemonSocket(e.sockPath) {
		conn, err := DialUnixGRPC(e.sockPath)
		if err == nil {
			defer conn.Close()
			client := agentpb.NewAgentDaemonClient(conn)
			rpcCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()

			if ver, verr := client.Version(rpcCtx, &agentpb.VersionRequest{}); verr == nil {
				res.Running = true
				res.PID = pid
				res.Version = ver.GetVersion()
				if ver.GetPre() != "" {
					res.Version += "-" + ver.GetPre()
				}
			}
			if list, lerr := client.ListTabs(rpcCtx, &agentpb.ListTabsRequest{}); lerr == nil {
				res.Running = true
				for _, ti := range list.GetTabs() {
					if res.PID == 0 && ti.GetAlive() && ti.GetPid() > 0 {
						res.PID = int(ti.GetPid())
					}
					res.Tabs = append(res.Tabs, daemonStatusTab{
						Ws:      ti.GetWs(),
						Tab:     ti.GetTab(),
						Backend: ti.GetBackend(),
						Session: ti.GetSession(),
						State:   ti.GetState(),
						Alive:   ti.GetAlive(),
						Cwd:     ti.GetCwd(),
						Name:    ti.GetName(),
					})
				}
			}
		}
		if res.Running {
			return res
		}
	}

	if daemonLockHeld(e.lockPath) {
		res.Running = true
		res.PID = pid
	}
	return res
}

func (e *daemonServiceEnv) stop(ctx context.Context) (*daemonStopResult, error) {
	e.normalize()
	mgr := e.detectServiceManager(ctx)
	wasRunning := daemonIsRunning(e.sockPath, e.lockPath)
	if !wasRunning {
		return &daemonStopResult{
			Stopped:        true,
			WasRunning:     false,
			ServiceManager: mgr,
			Socket:         e.sockPath,
		}, nil
	}

	pid := readDaemonLockPID(e.lockPath)

	switch mgr {
	case serviceManagerLaunchd:
		if fileExists(launchAgentPath(e.homeDir)) {
			target := fmt.Sprintf("gui/%d/%s", e.uid, launchAgentLabel)
			_, _ = e.runCmd(ctx, "launchctl", "bootout", target)
		}
	case serviceManagerSystemd:
		if fileExists(systemdUnitPath(e.homeDir)) {
			_, _ = e.runCmd(ctx, "systemctl", "--user", "stop", systemdUnitName)
		}
	}

	// If still running (e.g. detached or started outside the service manager),
	// deliver a clean SIGTERM directly to the daemon PID.
	if daemonIsRunning(e.sockPath, e.lockPath) && pid > 0 {
		_ = e.signalTerm(pid)
	}

	stopCtx, cancel := context.WithTimeout(ctx, e.stopTimeout)
	err := waitDaemonStopped(stopCtx, e.sockPath, e.lockPath)
	cancel()
	if err != nil {
		if pid > 0 {
			_ = e.signalKill(pid)
			killCtx, killCancel := context.WithTimeout(ctx, 2*time.Second)
			err = waitDaemonStopped(killCtx, e.sockPath, e.lockPath)
			killCancel()
		}
		if err != nil {
			return nil, err
		}
	}

	return &daemonStopResult{
		Stopped:        true,
		WasRunning:     true,
		ServiceManager: mgr,
		Socket:         e.sockPath,
	}, nil
}

func (e *daemonServiceEnv) restart(ctx context.Context) (*daemonRestartResult, error) {
	e.normalize()
	mgr := e.detectServiceManager(ctx)

	stopRes, err := e.stop(ctx)
	if err != nil {
		return nil, fmt.Errorf("stop existing daemon: %w", err)
	}

	switch {
	case mgr == serviceManagerLaunchd && fileExists(launchAgentPath(e.homeDir)):
		domain := fmt.Sprintf("gui/%d", e.uid)
		target := fmt.Sprintf("%s/%s", domain, launchAgentLabel)
		plistPath := launchAgentPath(e.homeDir)
		if out, berr := e.runCmd(ctx, "launchctl", "bootstrap", domain, plistPath); berr != nil {
			if kout, kerr := e.runCmd(ctx, "launchctl", "kickstart", "-k", target); kerr != nil {
				return nil, fmt.Errorf("launchctl bootstrap (%v: %s) and kickstart (%v: %s) failed",
					berr, strings.TrimSpace(string(out)), kerr, strings.TrimSpace(string(kout)))
			}
		}

	case mgr == serviceManagerSystemd && fileExists(systemdUnitPath(e.homeDir)):
		if out, rerr := e.runCmd(ctx, "systemctl", "--user", "restart", systemdUnitName); rerr != nil {
			return nil, fmt.Errorf("systemctl --user restart: %w (%s)", rerr, strings.TrimSpace(string(out)))
		}

	default:
		if err := e.startDetached(e.binaryPath, e.sockPath); err != nil {
			return nil, err
		}
	}

	startCtx, cancel := context.WithTimeout(ctx, e.startTimeout)
	defer cancel()
	if err := waitDaemonReady(startCtx, e.sockPath); err != nil {
		return nil, err
	}

	return &daemonRestartResult{
		Restarted:      true,
		WasRunning:     stopRes.WasRunning,
		PID:            readDaemonLockPID(e.lockPath),
		ServiceManager: mgr,
		Socket:         e.sockPath,
	}, nil
}

func (e *daemonServiceEnv) uninstall(ctx context.Context) (*daemonUninstallResult, error) {
	e.normalize()
	mgr := e.detectServiceManager(ctx)
	stopRes, err := e.stop(ctx)
	if err != nil {
		return nil, fmt.Errorf("stop existing daemon: %w", err)
	}

	var servicePath string
	switch mgr {
	case serviceManagerLaunchd:
		servicePath = launchAgentPath(e.homeDir)
		target := fmt.Sprintf("gui/%d/%s", e.uid, launchAgentLabel)
		_, _ = e.runCmd(ctx, "launchctl", "bootout", target)
		_, _ = e.runCmd(ctx, "launchctl", "disable", target)
		if err := os.Remove(servicePath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("remove LaunchAgent plist: %w", err)
		}

	case serviceManagerSystemd:
		servicePath = systemdUnitPath(e.homeDir)
		_, _ = e.runCmd(ctx, "systemctl", "--user", "disable", "--now", systemdUnitName)
		if err := os.Remove(servicePath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("remove systemd unit: %w", err)
		}
		_, _ = e.runCmd(ctx, "systemctl", "--user", "daemon-reload")
	}

	return &daemonUninstallResult{
		Uninstalled:    true,
		WasRunning:     stopRes.WasRunning,
		ServiceManager: mgr,
		ServicePath:    servicePath,
		Socket:         e.sockPath,
	}, nil
}

// ---- CLI subcommand handlers -----------------------------------------------

func cmdDaemonInstall(args []string) int {
	fs := flag.NewFlagSet("daemon install", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket")
	binaryPath := fs.String("binary", "", "path to jeansh-agent binary (defaults to current executable)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon install: unexpected arguments: %v", fs.Args())
	}
	env, err := defaultDaemonServiceEnv(*sockPath, *binaryPath)
	if err != nil {
		return fail(1, "daemon install: %v", err)
	}
	res, err := env.install(context.Background())
	if err != nil {
		return fail(1, "daemon install: %v", err)
	}
	return printJSON(res)
}

func cmdDaemonUninstall(args []string) int {
	fs := flag.NewFlagSet("daemon uninstall", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket")
	timeout := fs.Duration("timeout", daemonServiceStopTimeout, "maximum time to wait for daemon exit")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon uninstall: unexpected arguments: %v", fs.Args())
	}
	env, err := defaultDaemonServiceEnv(*sockPath, "")
	if err != nil {
		return fail(1, "daemon uninstall: %v", err)
	}
	if *timeout > 0 {
		env.stopTimeout = *timeout
	}
	res, err := env.uninstall(context.Background())
	if err != nil {
		return fail(1, "daemon uninstall: %v", err)
	}
	return printJSON(res)
}

func cmdDaemonStatus(args []string) int {
	fs := flag.NewFlagSet("daemon status", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon status: unexpected arguments: %v", fs.Args())
	}
	env, err := defaultDaemonServiceEnv(*sockPath, "")
	if err != nil {
		return fail(1, "daemon status: %v", err)
	}
	return printJSON(env.status(context.Background()))
}

func cmdDaemonStop(args []string) int {
	fs := flag.NewFlagSet("daemon stop", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket")
	timeout := fs.Duration("timeout", daemonServiceStopTimeout, "maximum time to wait for daemon exit")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon stop: unexpected arguments: %v", fs.Args())
	}
	env, err := defaultDaemonServiceEnv(*sockPath, "")
	if err != nil {
		return fail(1, "daemon stop: %v", err)
	}
	if *timeout > 0 {
		env.stopTimeout = *timeout
	}
	res, err := env.stop(context.Background())
	if err != nil {
		return fail(1, "daemon stop: %v", err)
	}
	return printJSON(res)
}

func cmdDaemonRestart(args []string) int {
	fs := flag.NewFlagSet("daemon restart", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	sockPath := fs.String("sock", "", "path to daemon Unix domain socket")
	timeout := fs.Duration("timeout", daemonServiceStopTimeout, "maximum time to wait for daemon stop/start")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		return fail(2, "daemon restart: unexpected arguments: %v", fs.Args())
	}
	env, err := defaultDaemonServiceEnv(*sockPath, "")
	if err != nil {
		return fail(1, "daemon restart: %v", err)
	}
	if *timeout > 0 {
		env.stopTimeout = *timeout
		env.startTimeout = *timeout
	}
	res, err := env.restart(context.Background())
	if err != nil {
		return fail(1, "daemon restart: %v", err)
	}
	return printJSON(res)
}
