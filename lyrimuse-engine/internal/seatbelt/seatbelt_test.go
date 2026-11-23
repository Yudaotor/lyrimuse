//go:build darwin

package seatbelt

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

var probeDir string

func TestMain(m *testing.M) {
	code := m.Run()
	if probeDir != "" {
		os.RemoveAll(probeDir)
	}
	os.Exit(code)
}

type probeResult struct {
	Allowed bool
	Detail  string
}

// stage 是一次探针运行要的布置:父进程在回环上听着的 TCP 和 Unix 套接字、一个受害文件、一个空的工作目录。
type stage struct {
	binary, workDir, victim, preopen, tcp, unix string
}

func setStage(t *testing.T) stage {
	t.Helper()
	if probeDir == "" {
		dir, err := os.MkdirTemp("", fmt.Sprintf("lyrimuse-sandboxprobe-%d-", os.Getpid()))
		if err != nil {
			t.Fatal(err)
		}
		probeDir = dir
		if _, err := testbin.Build(dir, "./internal/seatbelt/sandboxprobe"); err != nil {
			t.Fatal(err)
		}
	}
	s := stage{binary: filepath.Join(probeDir, "sandboxprobe"), workDir: t.TempDir()}
	s.victim = filepath.Join(t.TempDir(), "victim.txt")
	s.preopen = filepath.Join(t.TempDir(), "preopened.txt")
	for _, path := range []string{s.victim, s.preopen} {
		if err := os.WriteFile(path, []byte("original\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	tcp, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	// Unix 套接字的路径有长度上限,t.TempDir() 给的太长。
	socketDir, err := os.MkdirTemp("/tmp", "sbp")
	if err != nil {
		t.Fatal(err)
	}
	unix, err := net.Listen("unix", filepath.Join(socketDir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	for _, l := range []net.Listener{tcp, unix} {
		go func() {
			for {
				c, err := l.Accept()
				if err != nil {
					return
				}
				c.Close()
			}
		}()
	}
	t.Cleanup(func() {
		tcp.Close()
		unix.Close()
		os.RemoveAll(socketDir)
	})
	s.tcp, s.unix = tcp.Addr().String(), unix.Addr().String()
	return s
}

func (s stage) run(t *testing.T, sandboxed bool) map[string]probeResult {
	t.Helper()
	args := []string{"-victim", s.victim, "-workdir", s.workDir, "-tcp4", s.tcp, "-unix", s.unix, "-preopen", s.preopen}
	if sandboxed {
		args = append(args, "-apply", "-external-dns")
	}
	cmd := exec.Command(s.binary, args...)
	cmd.Env = []string{"SANDBOXPROBE_MARKER=1"}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	output, err := cmd.Output()
	if err != nil {
		t.Fatalf("sandboxprobe: %v\n%s", err, stderr.String())
	}
	results := map[string]probeResult{}
	for _, line := range bytes.Split(bytes.TrimSpace(output), []byte{'\n'}) {
		var r struct {
			Name    string `json:"name"`
			Allowed bool   `json:"allowed"`
			Detail  string `json:"detail"`
		}
		if err := json.Unmarshal(line, &r); err != nil {
			t.Fatalf("sandboxprobe printed %q", line)
		}
		results[r.Name] = probeResult{Allowed: r.Allowed, Detail: r.Detail}
	}
	return results
}

// 沙箱该拒的:对照组(不套沙箱)里每一项都做得成,套上之后每一项都被拒。
var deniedInSandbox = []string{
	"file-read-etc-passwd", "file-read-victim", "file-read-own-executable", "file-read-dev-urandom",
	"file-stat-etc-passwd", "file-list-root", "file-getwd",
	"file-create", "file-mkdir", "file-append-victim", "file-delete-victim", "file-open-dev-null-for-write",
	"net-connect-tcp4-loopback", "net-connect-unix", "net-udp-send-loopback", "net-listen-tcp4-loopback",
	"dns-localhost",
	"proc-forkexec", "proc-os-exec", "proc-signal-parent",
	"sysctl-kern-hostname",
}

// 套上沙箱之后仍然做得成的:Go 运行时和 plugin-host 自己要用的,加两条给拉起它的一头的提醒。
var allowedInSandbox = []string{
	"proc-signal-self", "rusage-self", "crypto-rand", "mmap-anonymous", "local-timezone",
	// 套沙箱之前打开的文件描述符套上之后照样能用:拉起 plugin-host 时只许给三个管道。
	"fd-opened-before-sandbox",
	// 环境变量原样继承:拉起 plugin-host 时要给空环境。
	"env-inherited",
}

var machServices = []string{"com.apple.pasteboard.1", "com.apple.cfprefsd.agent", "com.apple.tccd", "com.apple.SecurityServer"}

// 测试进程自己不能在沙箱里:对照组是它拉起来的,会继承它的沙箱。
func TestSandboxDeniesWhatTheControlGroupCanDo(t *testing.T) {
	s := setStage(t)
	sandboxed := s.run(t, true)
	// 套了沙箱的那一遍先跑:受害文件必须原样还在,工作目录里什么都没多。
	if content, err := os.ReadFile(s.victim); err != nil || string(content) != "original\n" {
		t.Fatalf("the victim file changed under the sandbox: %q %v", content, err)
	}
	if entries, _ := os.ReadDir(s.workDir); len(entries) != 0 {
		t.Fatalf("the sandboxed probe left %d entries in the work directory", len(entries))
	}
	control := s.run(t, false)

	for _, name := range deniedInSandbox {
		if r, ok := control[name]; !ok || !r.Allowed {
			t.Errorf("control group: %s did not succeed (%s), so its denial under the sandbox proves nothing", name, r.Detail)
		}
		if r, ok := sandboxed[name]; !ok || r.Allowed {
			t.Errorf("sandbox: %s was allowed (%s)", name, r.Detail)
		}
	}
	for _, name := range allowedInSandbox {
		for group, results := range map[string]map[string]probeResult{"control group": control, "sandbox": sandboxed} {
			if r, ok := results[name]; !ok || !r.Allowed {
				t.Errorf("%s: %s failed (%s)", group, name, r.Detail)
			}
		}
	}
	// 1100 是 BOOTSTRAP_NOT_PRIVILEGED:沙箱拒绝查这个 mach 服务。对照组里要么查得到,要么这台机器没有这个服务。
	for _, service := range machServices {
		name := "mach-lookup-" + service
		if r := sandboxed[name]; r.Allowed || r.Detail != "kr=1100" {
			t.Errorf("sandbox: %s = %+v, want kr=1100", name, r)
		}
		if r := control[name]; r.Detail == "kr=1100" {
			t.Errorf("control group: %s was denied", name)
		}
	}
	if r := sandboxed["dns-example-com"]; r.Allowed {
		t.Errorf("sandbox: resolving an external name was allowed (%s)", r.Detail)
	}
	if !strings.Contains(sandboxed["env-inherited"].Detail, "SANDBOXPROBE_MARKER") {
		t.Errorf("the sandboxed probe does not see the inherited environment: %s", sandboxed["env-inherited"].Detail)
	}
	if !sandboxed["sandbox-check-self"].Allowed || control["sandbox-check-self"].Allowed {
		t.Errorf("sandbox_check: sandboxed=%+v control=%+v", sandboxed["sandbox-check-self"], control["sandbox-check-self"])
	}
	if got := len(sandboxed); got != len(deniedInSandbox)+len(allowedInSandbox)+len(machServices)+2 {
		t.Errorf("the sandboxed probe reported %d items; every item must be classified in this test", got)
	}
}

// 已经在别的沙箱里的进程套不上:Apply 必须报错,不许当成套上了。
func TestApplyFailsInsideAnotherSandbox(t *testing.T) {
	const sandboxExec = "/usr/bin/sandbox-exec"
	if _, err := os.Stat(sandboxExec); err != nil {
		t.Skip("no sandbox-exec on this system")
	}
	s := setStage(t)
	cmd := exec.Command(sandboxExec, "-p", "(version 1)(allow default)", s.binary, "-apply", "-victim", s.victim, "-workdir", s.workDir)
	cmd.Env = []string{}
	output, err := cmd.CombinedOutput()
	if cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != 70 {
		t.Fatalf("exit %v (%v), output %s", cmd.ProcessState, err, output)
	}
	if !strings.Contains(string(output), "sandbox_init returned") {
		t.Fatalf("output %s", output)
	}
}

func TestCheckAndFootprintSeeOtherProcesses(t *testing.T) {
	if Check(os.Getpid()) {
		t.Fatal("Check says this unsandboxed test process is sandboxed")
	}
	footprint, err := Footprint(os.Getpid())
	if err != nil || footprint < 1<<20 || footprint > 1<<34 {
		t.Fatalf("Footprint(self) = %d, %v", footprint, err)
	}
	if _, err := Footprint(1 << 30); err == nil {
		t.Fatal("Footprint of a pid that does not exist succeeded")
	}
	if Check(1 << 30) {
		t.Fatal("Check of a pid that does not exist is true")
	}
}

func TestProfileDeniesEverything(t *testing.T) {
	if Profile != "(version 1)\n(deny default)\n" {
		t.Fatalf("the profile is %q: it must not allow anything", Profile)
	}
}
