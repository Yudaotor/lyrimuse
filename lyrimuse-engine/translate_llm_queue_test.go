package main

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestLLMLocalQueueKey(t *testing.T) {
	same := []string{
		"http://localhost:11434/v1/chat/completions",
		"http://127.0.0.1:11434/v1/chat/completions",
		"http://LOCALHOST:11434/v1/chat/completions",
		"http://LocalHost:11434/v1",
		"http://[::1]:11434/v1/chat/completions",
		"http://127.0.0.2:11434/v1",
	}
	want, ok := llmLocalQueueKey(same[0])
	if !ok {
		t.Fatalf("%s 该排队", same[0])
	}
	for _, e := range same[1:] {
		if got, ok := llmLocalQueueKey(e); !ok || got != want {
			t.Errorf("%s: key=%q ok=%v,应跟 localhost:11434 同一队(%q)", e, got, ok, want)
		}
	}
	for _, pair := range [][2]string{
		{"http://localhost/v1", "http://127.0.0.1:80/v1"},
		{"https://localhost/v1", "https://[::1]:443/v1"},
	} {
		a, _ := llmLocalQueueKey(pair[0])
		b, _ := llmLocalQueueKey(pair[1])
		if a == "" || a != b {
			t.Errorf("没写端口按协议补默认端口: %s=%q %s=%q", pair[0], a, pair[1], b)
		}
	}
	if a, _ := llmLocalQueueKey("http://localhost:1234/v1"); a == want {
		t.Error("不同端口是不同的服务,不该排一队")
	}
	if a, _ := llmLocalQueueKey("http://localhost/v1"); a == want {
		t.Error("80 端口跟 11434 不该排一队")
	}
	for _, e := range []string{"https://api.openai.com/v1/chat/completions", "https://localhost.example.com/v1", "::bad"} {
		if _, ok := llmLocalQueueKey(e); ok {
			t.Errorf("%s 不是本机地址,不排队", e)
		}
	}
}

// 写法不同的本机地址在进程内也排同一队:一个占着时另一个写法等到时限。
func TestLLMLocalSlotSharedAcrossSpellings(t *testing.T) {
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	release, err := llmLocalSlot(context.Background(), "http://localhost:11434/v1/chat/completions")
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range []string{"http://127.0.0.1:11434/v1/chat/completions", "http://LOCALHOST:11434/v1/chat/completions", "http://[::1]:11434/v1"} {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
		r, err := llmLocalSlot(ctx, e)
		cancel()
		if !errors.Is(err, context.DeadlineExceeded) {
			if r != nil {
				r()
			}
			t.Errorf("%s 没排在 localhost:11434 后面: err=%v", e, err)
		}
	}
	release()
	r, err := llmLocalSlot(context.Background(), "http://127.0.0.1:11434/v1/chat/completions")
	if err != nil {
		t.Fatalf("放开以后该拿得到: %v", err)
	}
	r()
}

const llmLockHelperEnv = "LYRIMUSE_TEST_LLM_LOCK_HELPER_DIR"

// 子进程那一半:拿到本机服务的排队位置后在标准输出写一行 locked,标准输入关掉才放开。
func TestLLMLocalQueueHelperProcess(t *testing.T) {
	dir := os.Getenv(llmLockHelperEnv)
	if dir == "" {
		t.Skip("只在 TestLLMLocalQueueAcrossProcesses 起的子进程里跑")
	}
	t.Setenv("LYRIMUSE_CACHE_DIR", dir)
	release, err := llmLocalSlot(context.Background(), "http://127.0.0.1:11434/v1/chat/completions")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = os.Stdout.WriteString("locked\n")
	_, _ = io.Copy(io.Discard, os.Stdin)
	release()
}

// 「测试」是单独的进程:另一个进程占着同一台本机服务时,这边排在后面(别的写法也算同一台),那边放开才轮到。
func TestLLMLocalQueueAcrossProcesses(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CACHE_DIR", dir)
	cmd := exec.Command(os.Args[0], "-test.run=^TestLLMLocalQueueHelperProcess$", "-test.count=1")
	cmd.Env = append(os.Environ(), llmLockHelperEnv+"="+dir)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stdin.Close(); _ = cmd.Wait() })
	locked := make(chan bool, 1)
	go func() {
		sc := bufio.NewScanner(stdout)
		for sc.Scan() {
			if sc.Text() == "locked" {
				locked <- true
				break
			}
		}
		_, _ = io.Copy(io.Discard, stdout)
	}()
	select {
	case <-locked:
	case <-time.After(30 * time.Second):
		t.Fatal("子进程没拿到排队位置")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	r, err := llmLocalSlot(ctx, "http://LOCALHOST:11434/v1/chat/completions")
	cancel()
	if !errors.Is(err, context.DeadlineExceeded) {
		if r != nil {
			r()
		}
		t.Fatalf("另一个进程占着本机服务,这边该排在后面: err=%v", err)
	}
	_ = stdin.Close()
	ctx, cancel = context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	r, err = llmLocalSlot(ctx, "http://localhost:11434/v1")
	if err != nil {
		t.Fatalf("那边放开以后该轮到这边: %v", err)
	}
	r()
}

// 闸门:等着的那个排在刚放开的那个下一块前面。
func TestLLMLocalFileLockWaiterGoesFirst(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CACHE_DIR", dir)
	const key = "loopback:11434"
	first, err := llmLocalFileLock(context.Background(), key)
	if err != nil {
		t.Fatal(err)
	}
	order := make(chan string, 2)
	releaseB := make(chan struct{})
	go func() {
		r, err := llmLocalFileLock(context.Background(), key)
		if err != nil {
			order <- "b err"
			return
		}
		order <- "b"
		<-releaseB
		r()
	}()
	sum := sha256.Sum256([]byte(key))
	gatePath := filepath.Join(dir, "llm-local-"+hex.EncodeToString(sum[:6])+".gate.lock")
	deadline := time.Now().Add(10 * time.Second)
	for !fileLockedElsewhere(t, gatePath) {
		if time.Now().After(deadline) {
			t.Fatal("等着的那个没占住闸门")
		}
		time.Sleep(5 * time.Millisecond)
	}
	first()
	go func() {
		r, err := llmLocalFileLock(context.Background(), key)
		if err != nil {
			order <- "c err"
			return
		}
		order <- "c"
		r()
	}()
	if got := <-order; got != "b" {
		t.Fatalf("先轮到的是 %s,该是等着的 b", got)
	}
	close(releaseB)
	if got := <-order; got != "c" {
		t.Fatalf("第二个轮到的是 %s", got)
	}
}

func fileLockedElsewhere(t *testing.T, path string) bool {
	t.Helper()
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return true
	}
	_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	return false
}

// 缓存目录建不了时只在进程内排,不让翻译失败。
func TestLLMLocalFileLockWithoutCacheDir(t *testing.T) {
	blocker := filepath.Join(t.TempDir(), "file")
	if err := os.WriteFile(blocker, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("LYRIMUSE_CACHE_DIR", filepath.Join(blocker, "sub"))
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	a, err := llmLocalFileLock(ctx, "loopback:1")
	if err != nil {
		t.Fatal(err)
	}
	b, err := llmLocalFileLock(ctx, "loopback:1")
	if err != nil {
		t.Fatalf("没有锁文件时不该卡住: %v", err)
	}
	a()
	b()
}
