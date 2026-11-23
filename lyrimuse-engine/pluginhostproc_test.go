package main

import (
	"bufio"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

// 拉起 plugin-host 的那条命令:不给参数、环境是空的(不是继承引擎的)、不给多余的文件描述符、不设工作目录和进程属性。
func TestPluginHostCommandGivesNothingButThePath(t *testing.T) {
	t.Setenv("LYRIMUSE_PLUGIN_HOST_CONFIG", `{"maxInFlightCalls":1}`)
	cmd := pluginHostCommand("/opt/x/lyrimuse-plugin-host")
	if cmd.Path != "/opt/x/lyrimuse-plugin-host" || !slices.Equal(cmd.Args, []string{"/opt/x/lyrimuse-plugin-host"}) {
		t.Errorf("只许有可执行文件自己这一个参数:%q %q", cmd.Path, cmd.Args)
	}
	if cmd.Env == nil || len(cmd.Env) != 0 {
		t.Errorf("环境必须是非 nil 的空切片(nil 会继承引擎的环境):%#v", cmd.Env)
	}
	if len(cmd.ExtraFiles) != 0 || cmd.Dir != "" || cmd.SysProcAttr != nil {
		t.Errorf("不给多余的文件描述符、工作目录、进程属性:%+v", cmd)
	}
	// 生产代码里拼这条命令的只有 pluginHostCommand,它之外没有人碰 Env / ExtraFiles / Args。
	src := readSource(t, "pluginhostproc.go")
	if countCode(src, "exec.Cmd{") != 1 || strings.Contains(src, "exec.Command(") || strings.Contains(src, "ExtraFiles") ||
		strings.Contains(src, "os.Environ") || strings.Contains(src, ".Env =") || strings.Contains(src, ".Args =") {
		t.Error("pluginhostproc.go 里拉起进程的命令只许由 pluginHostCommand 拼,不许另加环境、参数、文件描述符")
	}
}

// 真的拉起一个进程看它拿到了什么:拿 /usr/bin/env 当 plugin-host(它把自己的环境打到标准输出),引擎这边环境里有东西,
// 它那边一行都没有。
func TestLaunchedPluginHostGetsAnEmptyEnvironment(t *testing.T) {
	t.Setenv("LYRIMUSE_PLUGIN_HOST_CONFIG", `{"maxInFlightCalls":1}`)
	t.Setenv("LYRIMUSE_TEST_SECRET", "do-not-leak")
	h, err := launchPluginHost("/usr/bin/env", func(string) {})
	if err != nil {
		t.Fatal(err)
	}
	out, err := io.ReadAll(h)
	if err != nil {
		t.Fatal(err)
	}
	<-h.Done()
	if len(out) != 0 || h.Exit() != (pluginHostExit{}) {
		t.Errorf("子进程的环境该是空的:%q,退出 %+v", out, h.Exit())
	}
	_ = h.Close()
}

// 进程的三个标准流:写它的 stdin、读它的 stdout,stderr 一行一行交出来;关掉连接时它读到头自己退出,退出码读得到。
func TestLaunchedPluginHostPipes(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "echo-host")
	// 把 stdin 的第一行原样写回 stdout、往 stderr 写两行,读到头之后以 7 退出。
	if err := os.WriteFile(script, []byte("#!/bin/sh\nread line\necho \"got $line\"\necho first >&2\necho second >&2\ncat >/dev/null\nexit 7\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	var stderr []string
	stderrDone := make(chan struct{})
	h, err := launchPluginHost(script, func(line string) {
		if stderr = append(stderr, line); len(stderr) == 2 {
			close(stderrDone)
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	if h.Pid() <= 0 || syscall.Kill(h.Pid(), 0) != nil {
		t.Fatalf("进程该在跑:pid %d", h.Pid())
	}
	if _, err := h.Write([]byte("hello\n")); err != nil {
		t.Fatal(err)
	}
	line, err := bufio.NewReader(h).ReadString('\n')
	if err != nil || line != "got hello\n" {
		t.Fatalf("读到 %q %v", line, err)
	}
	<-stderrDone
	select {
	case <-h.Done():
		t.Fatal("stdin 还开着,进程不该退出")
	default:
	}
	_ = h.Close()
	_ = h.Close()
	select {
	case <-h.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("关掉连接之后进程没有退出")
	}
	if h.Exit() != (pluginHostExit{Code: 7}) || !slices.Equal(stderr, []string{"first", "second"}) {
		t.Errorf("退出 %+v,stderr %q", h.Exit(), stderr)
	}
	if syscall.Kill(h.Pid(), 0) == nil {
		t.Error("进程该已经回收")
	}
}

// Kill 立刻结束进程,卡在读上的调用随即返回;可以重复调、可以在 Close 之后调。被信号结束的退出码是 -1、带着信号。
func TestLaunchedPluginHostKill(t *testing.T) {
	h, err := launchPluginHost("/bin/cat", func(string) {})
	if err != nil {
		t.Fatal(err)
	}
	read := make(chan error, 1)
	go func() {
		_, err := h.Read(make([]byte, 16))
		read <- err
	}()
	time.Sleep(20 * time.Millisecond)
	start := time.Now()
	_ = h.Kill()
	_ = h.Kill()
	select {
	case err := <-read:
		if err == nil {
			t.Error("进程被杀之后读该返回错误")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Kill 之后卡在读上的调用没有返回")
	}
	<-h.Done()
	if took := time.Since(start); took > 2*time.Second || h.Exit() != (pluginHostExit{Code: -1, Signal: syscall.SIGKILL}) {
		t.Errorf("被杀的进程:%s 之后回收,退出 %+v", took, h.Exit())
	}
	if _, err := h.Write([]byte("x\n")); err == nil {
		t.Error("进程没了之后写该返回错误")
	}
	_ = h.Close()
}

// 连接正常结束之后进程迟迟不退(不理 stdin 读到头):等满回收的时限杀掉(生产是 pluginHostReapWait,这里给短的)。
func TestLaunchedPluginHostIsKilledWhenItLingersAfterClose(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "lingering-host")
	if err := os.WriteFile(script, []byte("#!/bin/sh\nexec sleep 60\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	const reapWait = 150 * time.Millisecond
	h, err := startPluginHost(script, func(string) {}, reapWait)
	if err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	_ = h.Close()
	select {
	case <-h.Done():
	case <-time.After(reapWait + 5*time.Second):
		t.Fatal("赖着不退的进程没有被杀")
	}
	if took := time.Since(start); took < reapWait || h.Exit().Signal != syscall.SIGKILL {
		t.Errorf("该等满 %s 再杀:%s 之后结束,退出 %+v", reapWait, took, h.Exit())
	}
}

// stderr 限行数、限行长:前 40 行各截到 512 字节,之后的只数不留,读到头补一行丢了多少;读不能停。
func TestDrainPluginHostStderrCapsWhatItKeeps(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		defer w.Close()
		long := strings.Repeat("x", 20000)
		w.WriteString("short\r\n\n" + long + "\n")
		for i := range 500 {
			w.WriteString("goroutine " + strings.Repeat("y", i) + "\n")
		}
		w.WriteString("no newline at the end")
	}()
	var lines []string
	drainPluginHostStderr(r, func(line string) { lines = append(lines, line) })
	r.Close()
	if len(lines) != pluginHostStderrMaxLines+1 {
		t.Fatalf("留了 %d 行,期望 %d 行加一行说明", len(lines), pluginHostStderrMaxLines)
	}
	if lines[0] != "short" || lines[1] != strings.Repeat("x", pluginHostStderrMaxLineBytes) || lines[2] != "goroutine " {
		t.Errorf("行尾的回车换行去掉、空行不算、长行截到 %d 字节:%.40q %d %.40q", pluginHostStderrMaxLineBytes, lines[0], len(lines[1]), lines[2])
	}
	// 一共 503 行非空的(short、长行、500 行、最后没有换行的一行),留 40 行。
	if last := lines[len(lines)-1]; last != "... 463 more lines dropped" {
		t.Errorf("最后一行该说丢了多少:%q", last)
	}
	for _, line := range lines {
		if len(line) > pluginHostStderrMaxLineBytes {
			t.Errorf("有一行超过了 %d 字节:%d", pluginHostStderrMaxLineBytes, len(line))
		}
	}
}

// plugin-host 可执行文件只认引擎自己的可执行文件(解析完符号链接)旁边的那一个:不在、是目录、没有执行位都算没有;
// PATH 里有同名的也不用。
func TestPluginHostExecutableIsOnlyTheOneNextToTheEngine(t *testing.T) {
	dir := t.TempDir()
	if _, err := pluginHostExecutableIn(dir); !errors.Is(err, errPluginHostMissing) {
		t.Errorf("不在:%v", err)
	}
	path := filepath.Join(dir, pluginHostBinaryName)
	if err := os.Mkdir(path, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := pluginHostExecutableIn(dir); !errors.Is(err, errPluginHostMissing) {
		t.Errorf("是个目录:%v", err)
	}
	os.Remove(path)
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := pluginHostExecutableIn(dir); !errors.Is(err, errPluginHostMissing) {
		t.Errorf("没有执行位:%v", err)
	}
	if err := os.Chmod(path, 0o755); err != nil {
		t.Fatal(err)
	}
	if got, err := pluginHostExecutableIn(dir); err != nil || got != path {
		t.Errorf("在、可执行:%q %v", got, err)
	}

	// 生产入口从引擎自己的可执行文件出发。测试二进制旁边没有 plugin-host;往 PATH 里放一个同名的,照样找不到。
	onPath := t.TempDir()
	if err := os.WriteFile(filepath.Join(onPath, pluginHostBinaryName), []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", onPath+string(os.PathListSeparator)+os.Getenv("PATH"))
	if found, err := exec.LookPath(pluginHostBinaryName); err != nil || filepath.Dir(found) != onPath {
		t.Fatalf("PATH 里该找得到那个同名的:%q %v", found, err)
	}
	if got, err := pluginHostExecutablePath(); !errors.Is(err, errPluginHostMissing) {
		t.Errorf("PATH 里的同名文件不算:%q %v", got, err)
	}
	// 引擎是经符号链接启动的:按链接指向的真实位置找。
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	real, err := filepath.EvalSymlinks(self)
	if err != nil {
		t.Fatal(err)
	}
	beside := filepath.Join(filepath.Dir(real), pluginHostBinaryName)
	if err := os.WriteFile(beside, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Remove(beside) })
	if got, err := pluginHostExecutablePath(); err != nil || got != beside {
		t.Errorf("引擎旁边有的时候用它:%q %v,期望 %q", got, err, beside)
	}
	src := readSource(t, "pluginhostproc.go")
	if strings.Contains(src, "LookPath") || strings.Contains(src, "Getenv") || !containsCode(src, "filepath.EvalSymlinks(self)") {
		t.Error("找 plugin-host 不许看 PATH 和环境变量,要先解析引擎自己的符号链接")
	}
}
