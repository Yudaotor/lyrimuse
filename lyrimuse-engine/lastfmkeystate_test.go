package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// useLastfmKeys 给这个用例一份空的 key 状态文件、一把内置 key(builtin 为空 = 构建里没有)和可拨的钟。
// 造出只读被拒结论的用例都要用它:结论在进程内存里,留到后面的用例会让同一把 key 的只读请求歇着(lastfmReadsPausedUntil)。
func useLastfmKeys(t *testing.T, builtin string) *time.Time {
	t.Helper()
	savedPath, savedClock := lastfmKeysPath, lastfmKeysClock
	restore := setLastfmBuiltinForTest(builtin, "builtin-secret")
	now := time.Unix(1_800_000_000, 0)
	lastfmKeysPath = filepath.Join(t.TempDir(), "lastfm-keys.json")
	lastfmKeysClock = func() time.Time { return now }
	reloadLastfmKeyVerdicts()
	t.Cleanup(func() {
		lastfmKeysPath, lastfmKeysClock = savedPath, savedClock
		restore()
		reloadLastfmKeyVerdicts()
	})
	return &now
}

func readKeysFile(t *testing.T) map[string]lastfmKeyHealth {
	t.Helper()
	data, err := os.ReadFile(lastfmKeysPath)
	if err != nil {
		return nil
	}
	var st map[string]lastfmKeyHealth
	if err := json.Unmarshal(data, &st); err != nil {
		t.Fatalf("keys file unreadable: %v", err)
	}
	return st
}

func TestLastfmReadKeyWithoutBuiltinKeepsOwn(t *testing.T) {
	useLastfmKeys(t, "")
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 26, Status: 403})
	if got := lastfmReadKey("own"); got != "own" {
		t.Fatalf("read key = %q, a build without a built-in key only has the user's own", got)
	}
	if got := lastfmReadKey(""); got != "" {
		t.Fatalf("read key = %q, want empty", got)
	}
}

func TestLastfmReadKeyBenchesRejectedOwnKey(t *testing.T) {
	now := useLastfmKeys(t, "bk")
	if got := lastfmReadKey(""); got != "bk" {
		t.Fatalf("no own key: read key = %q, want the built-in one", got)
	}
	if got := lastfmReadKey("own"); got != "own" {
		t.Fatalf("own key not rejected yet: read key = %q", got)
	}
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 26, Status: 403})
	if got := lastfmReadKey("own"); got != "bk" {
		t.Fatalf("own key rejected: read key = %q, want the built-in one without retrying own", got)
	}
	st := readKeysFile(t)
	if h := st[lastfmKeyRoleOwn]; h.State != lastfmKeyStateRejected || h.Error != 26 || h.Status != 403 || h.FP != lastfmKeyFP("own") {
		t.Fatalf("keys file own = %+v", h)
	}

	*now = now.Add(lastfmKeyRecheck)
	if got := lastfmReadKey("own"); got != "own" {
		t.Fatalf("after the recheck window: read key = %q, want own tried again", got)
	}
	noteLastfmKeyVerdict("own", false, nil)
	if h := readKeysFile(t)[lastfmKeyRoleOwn]; h.State != lastfmKeyStateOK {
		t.Fatalf("own accepted again: keys file own = %+v", h)
	}
}

func TestLastfmReadKeyKeepsOwnWhenBuiltinAlsoRejected(t *testing.T) {
	useLastfmKeys(t, "bk")
	noteLastfmKeyVerdict("bk", true, &lastfmAPIError{Code: 26, Status: 403})
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 26, Status: 403})
	if got := lastfmReadKey("own"); got != "own" {
		t.Fatalf("both rejected: read key = %q, want own (switching gains nothing)", got)
	}
	if lastfmKeyHasFallback("own") {
		t.Fatal("built-in benched: own has no fallback")
	}
}

func TestLastfmKeyVerdictIgnoresAnotherOwnKey(t *testing.T) {
	useLastfmKeys(t, "bk")
	noteLastfmKeyVerdict("old-own", true, &lastfmAPIError{Code: 26, Status: 403})
	if lastfmKeyBenched("new-own") {
		t.Fatal("the user switched keys: the old key's verdict must not bench the new one")
	}
	if got := lastfmReadKey("new-own"); got != "new-own" {
		t.Fatalf("read key = %q", got)
	}
}

func TestLastfmKeysPersistThrottledAndReloaded(t *testing.T) {
	now := useLastfmKeys(t, "bk")
	noteLastfmKeyVerdict("bk", false, nil)
	first := readKeysFile(t)[lastfmKeyRoleBuiltin]
	if first.State != lastfmKeyStateOK || first.Checked != now.Unix() {
		t.Fatalf("first verdict = %+v", first)
	}
	*now = now.Add(time.Minute)
	noteLastfmKeyVerdict("bk", false, nil)
	if got := readKeysFile(t)[lastfmKeyRoleBuiltin]; got.Checked != first.Checked {
		t.Fatalf("an unchanged verdict a minute later must not rewrite the file: %+v", got)
	}
	*now = now.Add(lastfmKeysPersistEvery)
	noteLastfmKeyVerdict("bk", false, nil)
	if got := readKeysFile(t)[lastfmKeyRoleBuiltin]; got.Checked != now.Unix() || got.At != first.At {
		t.Fatalf("periodic refresh = %+v, want checked bumped and at kept", got)
	}

	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 10, Status: 403})
	reloadLastfmKeyVerdicts()
	if !lastfmKeyBenched("own") {
		t.Fatal("a restarted engine must read the bench back from the file")
	}
}

func TestLastfmRejectedOwnKeyWithFallbackWritesNoStatus(t *testing.T) {
	useMirrorFiles(t)
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	useLastfmKeys(t, "bk")
	saved := lastfmReadClient
	t.Cleanup(func() { lastfmReadClient = saved })

	var keys []string
	lastfmReadClient = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		k := r.URL.Query().Get("api_key")
		keys = append(keys, k)
		if k == "own" {
			return fakeLastfmClient(403, "application/json", `{"message":"Suspended API key","error":26}`).Transport.RoundTrip(r)
		}
		return fakeLastfmClient(200, "application/json", `{"recenttracks":{"@attr":{"total":"0"},"track":[]}}`).Transport.RoundTrip(r)
	})}

	cfg := &config{LastfmUser: "u", LastfmScrobbleAPIKey: "own"}
	if _, ok := lastfmRecent(context.Background(), "u", cfg.lastfmBridgeAPIKey()); ok {
		t.Fatal("the first request still goes out with the own key and fails")
	}
	if _, ok := readStatusFile(t); ok {
		t.Fatal("own key rejected while the built-in one works: no key-rejected status for the UI")
	}
	if _, ok := lastfmRecent(context.Background(), "u", cfg.lastfmBridgeAPIKey()); !ok {
		t.Fatal("the next request must use the built-in key and succeed")
	}
	if len(keys) != 2 || keys[0] != "own" || keys[1] != "bk" {
		t.Fatalf("api keys sent = %v, want [own bk] (no retry of own in between)", keys)
	}
}

// 内置 key 被只读请求拒了:记进内置那把的结论,不写状态文件(打卡照常);写入器用内置 key 熔断时,状态文件标 key=builtin。
func TestLastfmRejectedBuiltinKeyStatusNamesIt(t *testing.T) {
	useMirrorFiles(t)
	useUnthrottledGuard(t)
	resetLastfmKeyState(t)
	useLastfmKeys(t, "bk")
	saved := lastfmReadClient
	t.Cleanup(func() { lastfmReadClient = saved })
	lastfmReadClient = fakeLastfmClient(403, "application/json", `{"message":"This API key requires a Last.fm Pro subscription","error":26}`)

	cfg := &config{LastfmUser: "u"}
	if _, ok := lastfmRecent(context.Background(), "u", cfg.lastfmBridgeAPIKey()); ok {
		t.Fatal("rejected built-in key must fail")
	}
	if st, ok := readStatusFile(t); ok {
		t.Fatalf("status = %+v, a read rejection of the built-in key must not report scrobbling as paused", st)
	}
	if h := readKeysFile(t)[lastfmKeyRoleBuiltin]; h.State != lastfmKeyStateRejected {
		t.Fatalf("keys file builtin = %+v", h)
	}

	newLastfmScrobbler("bk", "builtin-secret", "sk").disable(&lastfmAPIError{Code: 26, Status: 403, Method: "track.scrobble"})
	st, ok := readStatusFile(t)
	if !ok || st.Reason != lastfmReasonKeyRejected || st.Key != lastfmKeyRoleBuiltin || st.By != lastfmStatusByWriterTag {
		t.Fatalf("status = %+v (exists=%v), want the writer's key_rejected with key=builtin", st, ok)
	}
}

func TestLastfmWriterCredsFollowSessionSource(t *testing.T) {
	useLastfmKeys(t, "bk")
	own := &config{LastfmScrobbleAPIKey: "own", LastfmScrobbleSecret: "os", LastfmScrobbleSessionKey: "sk"}
	if k, s := own.lastfmWriterCreds(); k != "own" || s != "os" {
		t.Fatalf("own-key session signs with %q/%q", k, s)
	}
	b := &config{LastfmScrobbleAPIKey: "own", LastfmScrobbleSecret: "os", LastfmScrobbleSessionKey: "sk", LastfmScrobbleKeySource: lastfmKeyRoleBuiltin}
	if k, s := b.lastfmWriterCreds(); k != "bk" || s != "builtin-secret" {
		t.Fatalf("built-in session signs with %q/%q, want the built-in pair", k, s)
	}
	if got := b.lastfmReadPrimaryKey(); got != "own" {
		t.Fatalf("read primary = %q, the user's own key stays first for reads", got)
	}
	if got := (&config{LastfmScrobbleKeySource: lastfmKeyRoleBuiltin}).lastfmReadPrimaryKey(); got != "bk" {
		t.Fatalf("read primary without own key = %q", got)
	}

	restore := setLastfmBuiltinForTest("", "")
	defer restore()
	if k, s := b.lastfmWriterCreds(); k != "" || s != "" {
		t.Fatalf("built-in session on a build without the key must not sign with the own pair: %q/%q", k, s)
	}
	k, s := b.lastfmWriterCreds()
	if newLastfmScrobbler(k, s, b.LastfmScrobbleSessionKey) != nil {
		t.Fatal("no writer without the key that issued the session")
	}
}

// 两个进程共用结论文件:一个只在开头读过一次,落盘时不能把另一个之后写的别的角色盖回旧值。
func TestLastfmKeysPersistKeepsAnotherProcessesNewerRole(t *testing.T) {
	now := useLastfmKeys(t, "bk")
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 26, Status: 403})
	if !lastfmKeyBenched("own") {
		t.Fatal("setup: own key should be benched")
	}
	*now = now.Add(time.Minute)
	st := readKeysFile(t)
	st[lastfmKeyRoleOwn] = lastfmKeyHealth{State: lastfmKeyStateOK, At: now.Unix(), Checked: now.Unix(), FP: lastfmKeyFP("own")}
	data, _ := json.Marshal(st)
	if err := os.WriteFile(lastfmKeysPath, data, 0o600); err != nil {
		t.Fatal(err)
	}
	*now = now.Add(time.Minute)
	noteLastfmKeyVerdict("bk", false, nil)
	got := readKeysFile(t)
	if got[lastfmKeyRoleOwn].State != lastfmKeyStateOK {
		t.Fatalf("own verdict on disk = %+v, want the other process's newer ok kept", got[lastfmKeyRoleOwn])
	}
	if got[lastfmKeyRoleBuiltin].State != lastfmKeyStateOK {
		t.Fatalf("builtin verdict on disk = %+v", got[lastfmKeyRoleBuiltin])
	}
	if lastfmKeyBenched("own") {
		t.Fatal("the merged newer ok must reach this process's memory too")
	}
	*now = now.Add(time.Minute)
	noteLastfmKeyVerdict("own", true, &lastfmAPIError{Code: 26, Status: 403})
	if got := readKeysFile(t)[lastfmKeyRoleOwn]; got.State != lastfmKeyStateRejected {
		t.Fatalf("this process's own newer verdict must still be written: %+v", got)
	}
}
