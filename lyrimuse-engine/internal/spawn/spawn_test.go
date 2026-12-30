package spawn

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestOutputMatchesOSExec(t *testing.T) {
	for _, tc := range [][]string{
		{"/bin/echo", "-n", "a b", "", "中文"},
		{"/bin/sh", "-c", "echo out; echo err >&2; exit 7"},
		{"/bin/sh", "-c", "kill -TERM $$"},
		{"pwd"},
		{"/usr/bin/env"},
	} {
		want, wantErr := exec.Command(tc[0], tc[1:]...).Output()
		got, err := Command(tc[0], tc[1:]...).Output()
		if !bytes.Equal(got, want) {
			t.Errorf("%q 输出 = %q, 要 %q", tc, got, want)
		}
		var a, b *exec.ExitError
		if errors.As(err, &a) != errors.As(wantErr, &b) {
			t.Errorf("%q 错误 = %v, 要 %v", tc, err, wantErr)
		} else if a != nil && (a.ExitCode() != b.ExitCode() || a.String() != b.String() || !bytes.Equal(a.Stderr, b.Stderr)) {
			t.Errorf("%q 退出 = %v / %q, 要 %v / %q", tc, a, a.Stderr, b, b.Stderr)
		}
	}
}

func TestStartErrorsMatchOSExec(t *testing.T) {
	if err := Command("no-such-tool-here").Run(); !errors.Is(err, exec.ErrNotFound) {
		t.Errorf("找不到的命令: %v", err)
	}
	if err := Command("/no/such/file").Run(); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("不存在的路径: %v", err)
	}
	if err := (&Cmd{Path: "/no/such/file", Args: []string{"x"}}).Run(); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("直接给路径: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := CommandContext(ctx, "/usr/bin/true").Run(); !errors.Is(err, context.Canceled) {
		t.Errorf("已经取消的 ctx: %v", err)
	}
}

func TestStdinLargerThanPipe(t *testing.T) {
	in := bytes.Repeat([]byte("0123456789abcdef"), 1<<16)
	cmd := Command("/bin/cat")
	cmd.Stdin = bytes.NewReader(in)
	if out, err := cmd.Output(); err != nil || !bytes.Equal(out, in) {
		t.Fatalf("err %v, %d 字节, 要 %d", err, len(out), len(in))
	}
	cmd = Command("/usr/bin/true")
	cmd.Stdin = bytes.NewReader(in)
	if err := cmd.Run(); err != nil {
		t.Fatalf("子进程不读 stdin 就退出不算错: %v", err)
	}
}

func TestCombinedOutput(t *testing.T) {
	out, err := Command("/bin/sh", "-c", "echo a; echo b >&2; echo c").CombinedOutput()
	if err != nil || string(out) != "a\nb\nc\n" {
		t.Fatalf("%q, %v", out, err)
	}
}

func TestEmptyEnvStaysEmpty(t *testing.T) {
	cmd := &Cmd{Path: "/usr/bin/env", Args: []string{"env"}, Env: []string{}}
	if out, err := cmd.Output(); err != nil || len(out) != 0 {
		t.Fatalf("%q, %v", out, err)
	}
}

func TestContextKills(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	start := time.Now()
	err := CommandContext(ctx, "/bin/sleep", "30").Run()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.Sys().(syscall.WaitStatus).Signal() != syscall.SIGKILL {
		t.Fatalf("err = %v", err)
	}
	if time.Since(start) > 10*time.Second {
		t.Fatal("到期没有杀掉")
	}
}

// 子进程自己退出了、它留下的进程还占着输出管道。
func TestWaitDelayClosesHeldPipes(t *testing.T) {
	cmd := Command("/bin/sh", "-c", "sleep 5 & echo hi")
	cmd.WaitDelay = 50 * time.Millisecond
	start := time.Now()
	out, err := cmd.Output()
	if !errors.Is(err, exec.ErrWaitDelay) || string(out) != "hi\n" {
		t.Fatalf("%q, %v", out, err)
	}
	if time.Since(start) > 4*time.Second {
		t.Fatal("没有按 WaitDelay 放手")
	}
}

func TestOnlyStandardFilesInherited(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	defer w.Close()
	if _, _, e := syscall.Syscall(syscall.SYS_FCNTL, w.Fd(), syscall.F_SETFD, 0); e != 0 {
		t.Fatal(e)
	}
	out, err := Command("/bin/sh", "-c", "for i in 3 4 5 6 7 8 9; do { : >&$i; } 2>/dev/null && echo $i; done; true").Output()
	if err != nil || strings.TrimSpace(string(out)) != "" {
		t.Fatalf("多继承了描述符 %q, %v", out, err)
	}
}

// 两路输出给同一个缓冲时共用一根管道:先后照子进程写的来。
func TestCombinedOutputKeepsOrder(t *testing.T) {
	out, err := Command("/bin/sh", "-c", "i=0; while [ $i -lt 300 ]; do echo o$i; echo e$i >&2; i=$((i+1)); done").CombinedOutput()
	var want strings.Builder
	for i := range 300 {
		fmt.Fprintf(&want, "o%d\ne%d\n", i, i)
	}
	if err != nil || string(out) != want.String() {
		t.Fatalf("先后乱了(%d 字节): %v", len(out), err)
	}
}

func TestExitErrorKeepsOnlyHeadOfStderr(t *testing.T) {
	_, err := Command("/bin/sh", "-c", "head -c 200000 /dev/zero >&2; exit 3").Output()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || len(exit.Stderr) != headWriterMaxBytes {
		t.Fatalf("错误输出该只留开头 %d 字节: %v", headWriterMaxBytes, err)
	}
}
