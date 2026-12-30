package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type mbFakeTransport func(req *http.Request) (*http.Response, error)

func (f mbFakeTransport) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

// withFakeMBServer 让 mbGetBody 走真的请求路径(出站闸、审计都过),应答由 answers 依次给:"200"、"503"、"503/1"(带
// Retry-After: 1)、"timeout"。用完之后一直给最后一个。返回发出去的次数和等过的时长;不真等。
func withFakeMBServer(t *testing.T, answers ...string) (sent *int, waited *[]time.Duration) {
	t.Helper()
	withoutMBThrottle(t)
	useTempSharedCooldown(t)
	savedGuard, savedTransport, savedSleep := sharedHostGuard(), mbTransport, mbOverloadSleep
	t.Cleanup(func() { setSharedHostGuard(savedGuard); mbTransport, mbOverloadSleep = savedTransport, savedSleep })
	g, clock := newTestGuard(hostRate{perSec: 100, burst: 100})
	setSharedHostGuard(g)
	sent, waited = new(int), new([]time.Duration)
	mbTransport = mbFakeTransport(func(req *http.Request) (*http.Response, error) {
		a := answers[min(*sent, len(answers)-1)]
		*sent++
		if a == "timeout" {
			return nil, context.DeadlineExceeded
		}
		code, retryAfter, _ := strings.Cut(a, "/")
		resp := &http.Response{StatusCode: map[string]int{"200": 200, "429": 429, "500": 500, "503": 503}[code], Header: http.Header{},
			Body: io.NopCloser(strings.NewReader(`{"id":"x"}`)), Request: req}
		if retryAfter != "" {
			resp.Header.Set("Retry-After", retryAfter)
		}
		return resp, nil
	})
	// 等的时候把共享窗口清掉,代替时间走过去。
	mbOverloadSleep = func(_ context.Context, d time.Duration) bool {
		*waited = append(*waited, d)
		clock.add(d)
		useTempSharedCooldown(t)
		return true
	}
	return sent, waited
}

const mbFakeURL = "https://musicbrainz.org/ws/2/artist/00000000-0000-0000-0000-000000000001?fmt=json"

// 「等一下再来」等完重问,最多 mbOverloadRetries 次;没说等多久、说得太久、别的失败都不重问。
func TestMBGetBodyRetriesBriefOverload(t *testing.T) {
	for _, c := range []struct {
		answers []string
		sent    int
		ok      bool
		brief   bool
	}{
		{[]string{"503/1", "200"}, 2, true, false},
		{[]string{"429/3", "503/1", "200"}, 3, true, false},
		{[]string{"503/1"}, 1 + mbOverloadRetries, false, true},
		{[]string{"503/1", "500"}, 2, false, false},
		{[]string{"503/4", "200"}, 1, false, false},
		{[]string{"503", "200"}, 1, false, false},
		{[]string{"500/1", "200"}, 1, false, false},
		{[]string{"timeout", "200"}, 1, false, false},
	} {
		sent, waited := withFakeMBServer(t, c.answers...)
		body, err := mbGetBody(context.Background(), mbFakeURL)
		if *sent != c.sent || (err == nil) != c.ok || (body != nil) != c.ok || mbBrieflyOverloaded(err) != c.brief {
			t.Errorf("%v: 发了 %d 次 err=%v, want %d 次 ok=%v", c.answers, *sent, err, c.sent, c.ok)
		}
		if len(*waited) != c.sent-1 {
			t.Errorf("%v: 每次重问前等一次, 等了 %v", c.answers, *waited)
		}
		for _, d := range *waited {
			if d < time.Second || d > 4*time.Second {
				t.Errorf("%v: 等了 %v", c.answers, d)
			}
		}
	}
}

// 没人在等的后台请求被挡下不当场重问;待播队列在后台档里,但有人在等,照旧重问。
func TestMBGetBodyBackgroundDoesNotRetry(t *testing.T) {
	bg := withBackgroundOutbound(context.Background())
	for name, c := range map[string]struct {
		ctx  context.Context
		sent int
	}{"后台": {bg, 1}, "待播": {withPlayerQueueTrack(bg), 2}} {
		sent, _ := withFakeMBServer(t, "503/1", "200")
		if _, err := mbGetBody(c.ctx, mbFakeURL); *sent != c.sent || mbBrieflyOverloaded(err) != (c.sent == 1) {
			t.Errorf("%s: 发了 %d 次 err=%v, want %d 次", name, *sent, err, c.sent)
		}
	}
}

// 请求自己的截止时间在等完之前就不等;重新排队时发现所有进程都被停手的也不再问。
func TestMBGetBodyRetryRespectsDeadlineAndSharedPause(t *testing.T) {
	sent, waited := withFakeMBServer(t, "503/2", "200")
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if _, err := mbGetBody(ctx, mbFakeURL); !mbBrieflyOverloaded(err) || *sent != 1 || len(*waited) != 0 {
		t.Errorf("截止时间不够: err=%v 发了 %d 次、等了 %v", err, *sent, *waited)
	}
	sent, _ = withFakeMBServer(t, "503/1", "200")
	mbOverloadSleep = func(context.Context, time.Duration) bool {
		publishSharedCooldown("musicbrainz.org", sharedCooldownMusicBrainz, time.Now().Add(time.Minute))
		return true
	}
	if _, err := mbGetBody(context.Background(), mbFakeURL); !mbBrieflyOverloaded(err) || *sent != 1 {
		t.Errorf("别的进程被停手: err=%v 发了 %d 次", err, *sent)
	}
}

// 第一次被拒就把停手窗口写进共享文件,别的进程一起等。
func TestMBOverloadPublishesSharedPause(t *testing.T) {
	withFakeMBServer(t, "503/1")
	var until time.Time
	mbOverloadSleep = func(context.Context, time.Duration) bool {
		until = sharedCooldownUntilFresh(sharedCooldownMusicBrainz, time.Now())
		return false
	}
	mbGetBody(context.Background(), mbFakeURL)
	if left := time.Until(until); left <= 0 || left > time.Second {
		t.Errorf("共享窗口还剩 %v, want 约 1 秒", left)
	}
}

// 等的期间别的进程抢先发了一个、把窗口往后推:接着等,不跟它挤在同一刻。
func TestMusicbrainzThrottleRechecksSharedWindow(t *testing.T) {
	withoutMBThrottle(t)
	// 机器忙到第一个窗口都过了才推上去的那次没有结论,拿更宽的窗口重来。新窗口最长 2.5 秒,在 musicbrainzSharedMaxWait 以内。
	for _, window := range []time.Duration{100 * time.Millisecond, 300 * time.Millisecond, time.Second} {
		useTempSharedCooldown(t)
		start := time.Now()
		publishSharedCooldown("musicbrainz.org", sharedCooldownMusicBrainz, start.Add(window))
		pushedAfter := make(chan time.Duration, 1)
		go func() {
			time.Sleep(window / 5)
			publishSharedCooldown("musicbrainz.org", sharedCooldownMusicBrainz, start.Add(window*5/2))
			pushedAfter <- time.Since(start)
		}()
		err := musicbrainzThrottle(context.Background())
		waited := time.Since(start)
		if <-pushedAfter >= window {
			continue
		}
		if err != nil || waited < window*12/5 {
			t.Errorf("err=%v 等了 %v, want 等到新的窗口(%v)", err, waited, window*5/2)
		}
		return
	}
	t.Skip("机器太忙:三次都没赶在第一个窗口到点之前推上去,没有结论")
}

// 带短 Retry-After 的 503 / 429 既不让接口跳闸,也不清掉已经攒下的失败;没带的、更长的、500 照旧跳。
func TestHostGuardEndpointCircuitIgnoresBriefOverload(t *testing.T) {
	req := mustReq(t, context.Background(), http.MethodGet, mbFakeURL)
	key := guardEndpointKey(req.URL)
	for _, c := range []struct {
		status     int
		retryAfter string
		trips      bool
	}{{503, "1", false}, {503, "3", false}, {429, "1", false}, {503, "4", true}, {503, "", true}, {500, "1", true}, {502, "", true}} {
		g, _ := newTestGuard(hostRate{perSec: 100, burst: 100})
		for range endpointTripAfter * 3 {
			g.observe(req, c.status, c.retryAfter)
		}
		if _, open := g.endpointOpenUntil(key); open != c.trips {
			t.Errorf("%d Retry-After=%q: 跳闸=%v, want %v", c.status, c.retryAfter, open, c.trips)
		}
	}
	for _, status := range []int{503, 429} {
		g, _ := newTestGuard(hostRate{perSec: 100, burst: 100})
		for range endpointTripAfter - 1 {
			g.observe(req, 500, "")
		}
		g.observe(req, status, "1")
		g.observe(req, 500, "")
		if _, open := g.endpointOpenUntil(key); !open {
			t.Errorf("%d + Retry-After: 1 不算恢复,前后的 500 照样连成 %d 次", status, endpointTripAfter)
		}
	}
}

// 首次跳闸 Warn,到期试探又失败的续跳 Info,恢复之后再坏重新从 Warn 起。
func TestHostGuardRepeatTripLogsInfo(t *testing.T) {
	buf := captureFileIOLog(t)
	g, c := newTestGuard(hostRate{perSec: 100, burst: 100})
	key := "api.example.org/v1/x"
	levels := func() string {
		var out []string
		for _, line := range strings.Split(buf.String(), "\n") {
			if strings.Contains(line, " tripped (") {
				level, _, _ := strings.Cut(line[strings.Index(line, "level=")+6:], " ")
				out = append(out, level)
			}
		}
		return strings.Join(out, " ")
	}
	trip := func() {
		for range endpointTripAfter {
			g.noteEndpointFailure(key)
		}
	}
	trip()
	for range 2 {
		c.add(time.Hour)
		g.noteEndpointFailure(key)
	}
	g.noteEndpointHealthy(key)
	trip()
	if got := levels(); got != "WARN INFO INFO WARN" {
		t.Errorf("跳闸日志级别 = %q\n%s", got, buf.String())
	}
	if !strings.Contains(buf.String(), "recovered after 3 trips") {
		t.Errorf("恢复行照旧: %s", buf.String())
	}
}

// 重问完仍被「等一下再来」挡下的歌手停得短,别的没查成照旧停 10 分钟。两条别名路径同一口径。
func TestMBOverloadShortensArtistBackoff(t *testing.T) {
	busy := &mbStatusError{status: http.StatusServiceUnavailable, retryAfter: time.Second}
	for _, c := range []struct {
		err  error
		want time.Duration
	}{{busy, mbOverloadBackoff}, {&mbStatusError{status: http.StatusServiceUnavailable}, mbLookupFailureTTL}, {errors.New("timeout"), mbLookupFailureTTL}} {
		const who = "Overload Backoff Artist"
		withFakeMBFetch(t, func(string) ([]byte, error) { return nil, c.err })
		withoutMBThrottle(t)
		mbPrimaryNameMu.Lock()
		delete(mbLookupFailedUntil, who)
		mbPrimaryNameMu.Unlock()
		artistAliasMu.Lock()
		delete(artistAliasFailedUntil, who)
		artistAliasMu.Unlock()
		start := time.Now()
		musicBrainzArtistAliases(context.Background(), who)
		canonicalArtistViaMusicBrainz(context.Background(), who)
		mbPrimaryNameMu.Lock()
		aliases := mbLookupFailedUntil[who].Sub(start)
		delete(mbLookupFailedUntil, who)
		mbPrimaryNameMu.Unlock()
		artistAliasMu.Lock()
		zh := artistAliasFailedUntil[who].Sub(start)
		delete(artistAliasFailedUntil, who)
		artistAliasMu.Unlock()
		for name, got := range map[string]time.Duration{"别名": aliases, "中文名": zh} {
			if got < c.want || got > c.want+time.Minute {
				t.Errorf("%v %s: 停 %v, want %v", c.err, name, got, c.want)
			}
		}
	}
}

// 没查成别名合成一行:窗口没满不写,没有没查成的也不写。
func TestMBAliasSummary(t *testing.T) {
	flushMBAliasSummary(time.Now(), true)
	buf := captureFileIOLog(t)
	busy := &mbStatusError{status: http.StatusServiceUnavailable, retryAfter: time.Second}
	noteMBAliasLookup(nil)
	flushMBAliasSummary(time.Now(), true)
	if buf.Len() != 0 {
		t.Fatalf("都查成了不写: %s", buf.String())
	}
	noteMBAliasLookup(nil)
	noteMBAliasLookup(busy)
	noteMBAliasLookup(errors.New("timeout"))
	noteMBAliasLookup(context.Canceled)
	noteMBAliasSkipped()
	noteMBOverloadRetry(busy)
	noteMBOverloadRetry(nil)
	flushMBAliasSummary(time.Now().Add(mbAliasSummaryWindow-time.Minute), false)
	if buf.Len() != 0 {
		t.Fatalf("窗口没满: %s", buf.String())
	}
	flushMBAliasSummary(time.Now().Add(mbAliasSummaryWindow), false)
	if !strings.Contains(buf.String(), `msg="musicbrainz alias lookups" asked=3 failed=2 overloaded=1 skipped=1 retried=2 recovered=1`) {
		t.Errorf("汇总行: %s", buf.String())
	}
}

// 缓存目录在运行中被删掉:写缓存、拿缓存文件的锁都把它建回来;数据目录不建,两者是同一个目录时也不建。
func TestWriteFileAtomicRecreatesCacheDirOnly(t *testing.T) {
	root := t.TempDir()
	data, caches := filepath.Join(root, "data"), filepath.Join(root, "caches")
	t.Setenv("LYRIMUSE_CONFIG_DIR", data)
	t.Setenv("LYRIMUSE_CACHE_DIR", caches)
	captureFileIOLog(t)
	for _, p := range []string{cacheFilePath("x.json"), cacheFilePath("sub/y.json")} {
		if err := writeFileAtomic(p, []byte("{}")); err != nil {
			t.Errorf("%s: %v", p, err)
		}
		os.RemoveAll(caches)
	}
	exclusiveFileLock(cacheFilePath("z.json"))()
	if _, err := os.Stat(cacheFilePath("z.json.lock")); err != nil {
		t.Errorf("锁文件: %v", err)
	}
	outside := []string{filepath.Join(data, "x.json"), filepath.Join(root, "caches-other", "x.json"), filepath.Join(caches, "..", "up", "x.json")}
	for _, p := range outside {
		if err := writeFileAtomic(p, nil); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s 不在缓存目录下,该照旧失败: %v", p, err)
		}
	}
	t.Setenv("LYRIMUSE_CACHE_DIR", data)
	if err := writeFileAtomic(filepath.Join(data, "x.json"), nil); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("缓存目录就是数据目录时不建: %v", err)
	}
	if _, err := os.Stat(data); err == nil {
		t.Error("数据目录不该被建出来")
	}
}
