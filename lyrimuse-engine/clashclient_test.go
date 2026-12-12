package main

import (
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// fakeClashController:unix socket 上起一个假控制口,/configs 报 mixedPort。路径用短临时目录(unix socket 路径有长度上限)。
func fakeClashController(t *testing.T, name string, mixedPort int) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "clash")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	sock := filepath.Join(dir, name)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	srv := &httptest.Server{Listener: ln, Config: &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/configs" {
			http.NotFound(w, r)
			return
		}
		fmt.Fprintf(w, `{"mixed-port":%d,"port":0}`, mixedPort)
	})}}
	srv.Start()
	t.Cleanup(srv.Close)
	return sock
}

func useClashSockets(t *testing.T, socks ...string) {
	t.Helper()
	saved := clashControllerSockets
	t.Cleanup(func() { clashControllerSockets = saved })
	clashControllerSockets = socks
}

// tcpPortListening:本机起一个只接受连接的 TCP 口,当 Clash 的代理端口(readClashProxyURL 只探连得上)。
func tcpPortListening(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			_ = c.Close()
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

// clashClient 每次新建,不能留空闲连接。
func TestClashClientDoesNotKeepIdleConnections(t *testing.T) {
	useClashSockets(t, fakeClashController(t, "mihomo.sock", 1))
	c := clashClient()
	if c == nil {
		t.Fatal("控制口存在时应拿到客户端")
	}
	tr, ok := c.Transport.(*http.Transport)
	if !ok || !tr.DisableKeepAlives {
		t.Errorf("Clash 客户端应关掉连接复用,得到 %#v", c.Transport)
	}
}

// 默认候选:sidecar 的 /tmp/verge 在前,系统服务模式按 uid 拼的那个在后。
func TestDefaultClashControllerSockets(t *testing.T) {
	got := defaultClashControllerSockets(502)
	want := []string{"/tmp/verge/verge-mihomo.sock", "/var/run/clash-verge-service/users/502/verge-mihomo.sock"}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("默认控制口 = %v,应为 %v", got, want)
	}
}

// 前面的候选不存在、或只剩文件没人在听时,用后面那个连得上的;都连不上返回 nil。
func TestClashClientSkipsMissingAndDeadSockets(t *testing.T) {
	port := tcpPortListening(t)
	live := fakeClashController(t, "service.sock", port)
	dead := filepath.Join(filepath.Dir(live), "stale.sock")
	if err := os.WriteFile(dead, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	missing := filepath.Join(filepath.Dir(live), "missing.sock")

	useClashSockets(t, missing, dead, live)
	u := readClashProxyURL()
	if u == nil || u.Host != fmt.Sprintf("127.0.0.1:%d", port) {
		t.Fatalf("应从连得上的控制口读到端口 %d,得到 %v", port, u)
	}

	useClashSockets(t, missing, dead)
	if c := clashClient(); c != nil {
		t.Error("没有连得上的控制口时应返回 nil")
	}
	if u := readClashProxyURL(); u != nil {
		t.Errorf("没有连得上的控制口时不应有代理,得到 %v", u)
	}
}

// 两个都连得上时按顺序用前一个。
func TestClashClientPrefersEarlierSocket(t *testing.T) {
	first, second := tcpPortListening(t), tcpPortListening(t)
	useClashSockets(t, fakeClashController(t, "a.sock", first), fakeClashController(t, "b.sock", second))
	u := readClashProxyURL()
	if u == nil || u.Host != fmt.Sprintf("127.0.0.1:%d", first) {
		t.Fatalf("应用排在前面的控制口(端口 %d),得到 %v", first, u)
	}
}
