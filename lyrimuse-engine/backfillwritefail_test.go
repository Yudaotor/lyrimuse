package main

import (
	"context"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

// 补交途中收听日志写不进(磁盘满、权限):每个出口都停手,把放行了却没记下结论的那几条交给 backfillGate.unsent,
// 「仍然补交」那边据此写回隔离;没记下结论的不能悄悄变成普通待补。

// listenLogReadOnly 把收听日志改成只读(读得出、追加不进),测完改回。
func listenLogReadOnly(t *testing.T) {
	t.Helper()
	if os.Geteuid() == 0 {
		t.Skip("root ignores file permissions")
	}
	if err := os.Chmod(listenLogPath, 0o400); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(listenLogPath, 0o600) })
}

func listenLogWritable(t *testing.T) {
	t.Helper()
	if err := os.Chmod(listenLogPath, 0o600); err != nil {
		t.Fatal(err)
	}
}

// 放行这一批、记下 unsent 收到了哪几条的 gate。
func recordingGate(got *[]int64) backfillGate {
	return backfillGate{
		ready: func(batch []listenLogLine) ([]listenLogLine, error) { return batch, nil },
		unsent: func(batch []listenLogLine) {
			for _, l := range batch {
				*got = append(*got, l.UTS)
			}
		},
	}
}

// 发出去之后才写不进:结果不明(要写 "q")、收下(要写 "s")、被忽略(要写 "s")三支都停手,从那一条起交给 unsent。
func TestSubmitBackfillHandsBackWhatItCouldNotRecord(t *testing.T) {
	for name, body := range map[string]func(ts []string) string{
		"unknown result": func([]string) string { return `{"error":16,"message":"temporarily unavailable"}` },
		"accepted": func(ts []string) string {
			s, _ := acceptAll(ts)
			return s
		},
		"ignored": func(ts []string) string {
			var entries []string
			for _, x := range ts {
				entries = append(entries, receipt(x, "1"))
			}
			return scrobblesBody(entries...)
		},
	} {
		t.Run(name, func(t *testing.T) {
			e := setUpBackfillRun(t, func(ts []string) (string, error) {
				listenLogReadOnly(t)
				return body(ts), nil
			})
			uts := seedListens(2)
			pending, _ := pendingBackfillListens(time.Now(), "")

			var unsent []int64
			out := submitBackfill(context.Background(), e.s, pending, backfillOutcome{Eligible: 2}, recordingGate(&unsent))
			if !strings.HasPrefix(out.AbortedReason, "listen log write failed") || out.Accepted+out.Ignored+out.Quarantined != 0 {
				t.Fatalf("outcome %+v, want a write-failure abort with nothing counted", out)
			}
			if fmt.Sprint(unsent) != fmt.Sprint(uts) {
				t.Fatalf("unsent got %v, want the whole batch %v", unsent, uts)
			}
		})
	}
}

// 「仍然补交」解除隔离那一下就写不进:一个请求都不发,两条照旧隔离、照旧算核对不了。
func TestRunBackfillUnverifiableReleaseWriteFailureSendsNothing(t *testing.T) {
	e := setUpUnverifiable(t)
	unverifiableSeed(2)
	listenLogReadOnly(t)

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if !strings.HasPrefix(out.AbortedReason, "listen log write failed") || len(e.requests()) != 0 {
		t.Fatalf("outcome %+v requests=%d, want an abort before sending", out, len(e.requests()))
	}
	listenLogWritable(t)
	if len(releasedLines()) != 0 {
		t.Fatalf("nothing released: %v", releasedLines())
	}
	if dry := runBackfill(context.Background(), e.s, true); dry.Unverifiable != 2 || dry.Eligible != 0 {
		t.Fatalf("still unverifiable, not pending: %+v", dry)
	}
}

// 「仍然补交」这一批结果不明、隔离行又写不进:报写盘失败,不报「已隔离 N 条」。
func TestRunBackfillUnverifiableUnknownResultReportsTheWriteFailure(t *testing.T) {
	e := setUpUnverifiableReply(t, func([]string) (string, error) {
		listenLogReadOnly(t)
		return `{"error":11,"message":"Service Offline"}`, nil
	})
	unverifiableSeed(2)

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if !strings.HasPrefix(out.AbortedReason, "listen log write failed") || out.Quarantined != 0 || len(e.requests()) != 1 {
		t.Fatalf("outcome %+v requests=%d", out, len(e.requests()))
	}
}
