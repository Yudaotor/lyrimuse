package main

import (
	"os"
	"runtime/pprof"
	"strings"
	"testing"
)

func TestWarmDaemonThreadsCreatesThreads(t *testing.T) {
	const n = 24
	before := pprof.Lookup("threadcreate").Count()
	warmDaemonThreads(before + n)
	after := pprof.Lookup("threadcreate").Count()
	if after < before+n {
		t.Fatalf("要求至少 %d 个线程,建完只有 %d 个", before+n, after)
	}
	// 建好的线程留着复用:再要同样多的,不会再建一批。
	warmDaemonThreads(n)
	if again := pprof.Lookup("threadcreate").Count(); again > after+2 {
		t.Fatalf("线程没有留下来复用:%d → %d", after, again)
	}
}

// 线程要赶在加载缓存之前建够:堆长大之后再建,锁页就落进大块堆里,那几块以后还不掉。
func TestMainWarmsThreadsBeforeLoadingEnrichCache(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatalf("读 main.go: %v", err)
	}
	s := string(src)
	lock := strings.Index(s, "acquireSingleInstanceLock(")
	warm, load := strings.Index(s, "\twarmDaemonThreads(daemonWarmThreads)\n"), strings.Index(s, "\tloadEnrichCache(")
	if lock < 0 || warm < lock || load < warm {
		t.Fatalf("warmDaemonThreads 要在拿单实例锁之后、loadEnrichCache 之前(位置 %d / %d / %d)", lock, warm, load)
	}
}
