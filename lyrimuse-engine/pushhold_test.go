package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// usePushHold:把推送暂停的租约表指到临时文件,写进给定租约(nil = 不写文件)。
func usePushHold(t *testing.T, holds []scrobbleHoldLease) {
	t.Helper()
	saved := pushHoldPath
	pushHoldPath = filepath.Join(t.TempDir(), "push-hold.json")
	t.Cleanup(func() { pushHoldPath = saved })
	if holds == nil {
		return
	}
	data, err := json.Marshal(scrobbleHoldFile{Holds: holds})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(pushHoldPath, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestPushHoldBlocksAllButTestPushes(t *testing.T) {
	now := time.Now()
	usePushHold(t, []scrobbleHoldLease{{ID: "verify", Since: now.Unix(), Until: now.Add(time.Hour).Unix()}})
	sink, n, _ := pushSink(t)
	a := newAlerter(platformBark, sink.URL, "", "", "")
	for _, event := range []string{notifyEventDaily, notifyEventWeekly, notifyEventMonthly, notifyEventYearly, notifyEventMilestone} {
		if err := a.send(event, "t", "b"); !errors.Is(err, errPushHeld) || errors.Is(err, errNotifyPermanent) {
			t.Fatalf("%s:开着时不推、不算永久失败, err=%v", event, err)
		}
	}
	if *n != 0 {
		t.Fatalf("开着时一条都不该到渠道, got %d", *n)
	}
	if err := a.send(notifyEventTest, "t", "b"); err != nil || *n != 1 {
		t.Fatalf("发送测试不挡: err=%v pushes=%d", err, *n)
	}
}

// 推送暂停不按播放器分:带 bundle 的租约(测试期开关 player= 写的)照样挡推送。
// scrobbleHoldUntil 查认不出的播放器时会跳过带 bundle 的租约,pushHold 走 acceptAllBundles 不跳,两者口径不同。
func TestPushHoldHonorsBundleScopedLeases(t *testing.T) {
	now := time.Now()
	usePushHold(t, []scrobbleHoldLease{{ID: "scoped", Since: now.Unix(),
		Until: now.Add(time.Hour).Unix(), Bundle: "com.coolapk.Muso"}})
	if pushHoldUntil(now).IsZero() {
		t.Fatal("推送暂停应认带 bundle 的租约、挡住推送")
	}
}

func TestPushHoldOffOrExpiredSends(t *testing.T) {
	now := time.Now()
	for name, holds := range map[string][]scrobbleHoldLease{
		"没有文件": nil,
		"已到期":  {{ID: "old", Since: now.Add(-time.Hour).Unix(), Until: now.Add(-time.Minute).Unix()}},
		"超过上限": {{ID: "long", Since: now.Add(-3 * time.Hour).Unix(), Until: now.Add(time.Hour).Unix()}},
	} {
		t.Run(name, func(t *testing.T) {
			usePushHold(t, holds)
			sink, n, _ := pushSink(t)
			if err := newAlerter(platformBark, sink.URL, "", "", "").send(notifyEventDaily, "t", "b"); err != nil || *n != 1 {
				t.Fatalf("没开着照常推: err=%v pushes=%d", err, *n)
			}
		})
	}
}

// 推送暂停开着时日报不推、不记水位;关掉后下一次检查把那一天补推出去。
func TestPushHoldDefersDailyDigest(t *testing.T) {
	flags := pushAtClock(22 * 60)
	flags.DailyDigest = true
	useDigestFeatures(t, flags)
	useFakeLastfmRead(t, chartRoutes())
	useLastfmKeys(t, "bk")
	rejectLastfmRead("read-key")
	rejectLastfmRead("bk")
	night := time.Date(2026, 9, 25, 22, 30, 0, 0, time.Local)
	midnight := time.Date(2026, 9, 25, 0, 0, 0, 0, time.Local).Unix()
	lbSrv := lbDayListensServer(t, midnight+3600, midnight+7200, midnight+10800)
	sink, n, _ := pushSink(t)
	p := &poller{dailyState: dailyDigestState{path: filepath.Join(t.TempDir(), "daily.json")}}
	env := digestEnv{ctx: context.Background(), cfg: bothAccountsConfig(), lbRoot: lbSrv.URL,
		alerter: newAlerter(platformBark, sink.URL, "", "", "")}

	wall := time.Now()
	usePushHold(t, []scrobbleHoldLease{{ID: "verify", Since: wall.Unix(), Until: wall.Add(time.Hour).Unix()}})
	p.dailyDigest(night, env)
	if *n != 0 || p.dailyState.load() != "" || len(p.digestHolds) != 0 {
		t.Fatalf("开着:不推、不记水位、不当永久失败挡着: pushes=%d state=%q holds=%v", *n, p.dailyState.load(), p.digestHolds)
	}
	usePushHold(t, nil)
	p.dailyDigest(night.Add(dailyDigestCheckInterval), env)
	if *n != 1 || p.dailyState.load() != "2026-09-25" {
		t.Fatalf("关掉后补推那一天: pushes=%d state=%q", *n, p.dailyState.load())
	}
}
