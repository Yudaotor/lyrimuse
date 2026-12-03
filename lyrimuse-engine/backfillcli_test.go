package main

import (
	"bufio"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"
	"time"
)

// 补交子命令的父进程(App)走了:stderr 的读端关掉后写日志不能把子命令杀掉,SIGTERM 转成取消、子命令自己收尾退出 0。
func TestBackfillCLIContextSurvivesAClosedStderrAndCancelsOnTERM(t *testing.T) {
	child := exec.Command(os.Args[0], "-test.run=^TestBackfillCLIContextHelperProcess$")
	child.Env = append(os.Environ(), "LYRIMUSE_TEST_BACKFILL_SIGNALS=1")
	stdin, err := child.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := child.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	stderr, err := child.StderrPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = child.Process.Kill() })
	out := bufio.NewScanner(stdout)
	expect := func(want string) {
		t.Helper()
		for out.Scan() {
			if out.Text() == want {
				return
			}
		}
		_ = child.Wait()
		t.Fatalf("child never printed %q (state %v)", want, child.ProcessState)
	}

	expect("ready")
	_ = stderr.Close()
	fmt.Fprintln(stdin, "go")
	expect("wrote")
	if err := child.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	expect("cancelled")
	for out.Scan() {
	}
	if err := child.Wait(); err != nil {
		t.Fatalf("child exited with %v, want a clean exit", err)
	}
}

func TestBackfillCLIContextHelperProcess(t *testing.T) {
	if os.Getenv("LYRIMUSE_TEST_BACKFILL_SIGNALS") == "" {
		t.Skip("只在被另一条用例拉起时运行")
	}
	ctx, cancel := backfillCLIContext(time.Minute)
	defer cancel()
	fmt.Println("ready")
	in := bufio.NewScanner(os.Stdin)
	if !in.Scan() || strings.TrimSpace(in.Text()) != "go" {
		t.Fatal("no go from the parent")
	}
	for range 3 {
		fmt.Fprintln(os.Stderr, "backfill: log line after the reader went away")
	}
	fmt.Println("wrote")
	<-ctx.Done()
	fmt.Println("cancelled")
}
