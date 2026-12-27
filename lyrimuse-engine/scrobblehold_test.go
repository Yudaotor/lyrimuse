package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// withScrobbleHold 把开关文件指到临时目录,写进这几条租约;不带租约 = 文件不存在。
func withScrobbleHold(t *testing.T, leases ...scrobbleHoldLease) string {
	t.Helper()
	saved := scrobbleHoldPath
	scrobbleHoldPath = filepath.Join(t.TempDir(), "scrobble-hold.json")
	t.Cleanup(func() { scrobbleHoldPath = saved })
	if len(leases) > 0 {
		writeScrobbleHold(t, leases...)
	}
	return scrobbleHoldPath
}

func writeScrobbleHold(t *testing.T, leases ...scrobbleHoldLease) {
	t.Helper()
	data, err := json.Marshal(scrobbleHoldFile{Holds: leases})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(scrobbleHoldPath, data, 0o644); err != nil {
		t.Fatal(err)
	}
}

func lease(id string, since, until time.Time) scrobbleHoldLease {
	return scrobbleHoldLease{ID: id, Since: since.Unix(), Until: until.Unix()}
}

func scopedLease(id, bundle string, since, until time.Time) scrobbleHoldLease {
	l := lease(id, since, until)
	l.Bundle = bundle
	return l
}

// 开关:没文件、坏文件、到期的都当关着;挡所有的那条从 since 起最长 scrobbleHoldGlobalMax,只挡一个播放器的最长
// scrobbleHoldMax、且只挡那个播放器;几条里取最晚的。
func TestScrobbleHoldUntil(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	saved := scrobbleHoldPath
	scrobbleHoldPath = ""
	if !scrobbleHoldUntil("", now).IsZero() {
		t.Fatal("没登记路径 = 关着")
	}
	scrobbleHoldPath = saved

	withScrobbleHold(t)
	if !scrobbleHoldUntil("", now).IsZero() {
		t.Fatal("文件不存在 = 关着")
	}
	// 挡所有:从 since 起封顶十分钟,写得再远也只到十分钟。
	writeScrobbleHold(t, lease("a", now, now.Add(5*time.Hour)))
	if got := scrobbleHoldUntil("com.apple.Music", now.Add(time.Minute)); !got.Equal(now.Add(scrobbleHoldGlobalMax)) {
		t.Fatalf("挡所有从 since 起封顶十分钟: %v", got)
	}
	if got := scrobbleHoldUntil("com.apple.Music", now.Add(scrobbleHoldGlobalMax)); !got.IsZero() {
		t.Fatalf("封顶到了就关: %v", got)
	}
	// 只挡一个播放器:从 since 起封顶两小时,且只挡那个播放器。
	writeScrobbleHold(t, scopedLease("a", "com.coolapk.Muso", now, now.Add(5*time.Hour)))
	if got := scrobbleHoldUntil("com.coolapk.Muso", now.Add(time.Hour)); !got.Equal(now.Add(scrobbleHoldMax)) {
		t.Fatalf("只挡一个从 since 起封顶两小时: %v", got)
	}
	if got := scrobbleHoldUntil("com.apple.Music", now.Add(time.Hour)); !got.IsZero() {
		t.Fatalf("只挡一个:别的播放器不挡: %v", got)
	}
	writeScrobbleHold(t, scrobbleHoldLease{ID: "no-since", Until: now.Add(time.Hour).Unix()},
		lease("future", now.Add(time.Hour), now.Add(90*time.Minute)))
	if got := scrobbleHoldUntil("", now); !got.IsZero() {
		t.Fatalf("没有 since、since 在将来的不认: %v", got)
	}
	// 几条:挡所有与只挡本机混着,取没到期里最晚的。
	writeScrobbleHold(t, lease("a", now.Add(-time.Hour), now.Add(-time.Minute)), lease("c", now, now.Add(5*time.Minute)),
		scopedLease("b", "com.coolapk.Muso", now, now.Add(20*time.Minute)))
	if got := scrobbleHoldUntil("com.coolapk.Muso", now); !got.Equal(now.Add(20 * time.Minute)) {
		t.Fatalf("几条取没到期里最晚的: %v", got)
	}
	if err := os.WriteFile(scrobbleHoldPath, []byte("{not json"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := scrobbleHoldUntil("", now); !got.IsZero() {
		t.Fatalf("坏文件当关着: %v", got)
	}
}

// 名单:整串或前缀比对、不分大小写;不做子串,真实歌手、近似写法都不算。歌手为空时按没写标签的素材名整串认,有歌手时
// 素材名不算。名单和例句都读 shared/test-tracks.json,App 侧 selftest discord 组跑同一批例句;编进来的名单跟那份 JSON
// 对不上(生成物过期)这里就红。
func TestIsTestTrack(t *testing.T) {
	data, err := os.ReadFile("../shared/test-tracks.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Prefixes      []string `json:"artist_prefixes"`
		Artists       []string `json:"artists"`
		Untagged      []string `json:"untagged_titles"`
		Match         []string `json:"match"`
		Keep          []string `json:"keep"`
		MatchUntagged []string `json:"match_untagged"`
		KeepTracks    []struct {
			Artist string `json:"artist"`
			Title  string `json:"title"`
		} `json:"keep_tracks"`
	}
	if err := json.Unmarshal(data, &spec); err != nil {
		t.Fatal(err)
	}
	if fmt.Sprint(testTrackArtistPrefixes) != fmt.Sprint(spec.Prefixes) || fmt.Sprint(testTrackArtists) != fmt.Sprint(spec.Artists) ||
		fmt.Sprint(testTrackUntaggedTitles) != fmt.Sprint(spec.Untagged) {
		t.Fatal("testtracks_generated.go 跟 shared/test-tracks.json 对不上,跑 python3 scripts/gen-test-tracks.py")
	}
	if len(spec.Match) == 0 || len(spec.Keep) == 0 || len(spec.MatchUntagged) == 0 || len(spec.KeepTracks) == 0 {
		t.Fatal("例句读空了")
	}
	for _, a := range spec.Match {
		if !isTestTrack(a, "") || !isTestTrack(a, "浮夸") {
			t.Errorf("%q 应认成测试曲", a)
		}
	}
	for _, a := range spec.Keep {
		if isTestTrack(a, "浮夸") {
			t.Errorf("%q 不该认成测试曲", a)
		}
	}
	for _, title := range spec.MatchUntagged {
		if !isTestTrack("", title) || !isTestTrack("  ", title) {
			t.Errorf("没有歌手的 %q 应认成测试曲", title)
		}
		if isTestTrack("陈奕迅", title) {
			t.Errorf("有歌手的 %q 不该按素材名认", title)
		}
	}
	for _, tr := range spec.KeepTracks {
		if isTestTrack(tr.Artist, tr.Title) {
			t.Errorf("%q - %q 不该认成测试曲", tr.Artist, tr.Title)
		}
	}
}

// 租约表此刻开到什么时候:跑 shared/testdata/scrobble-hold 的共用样例,App 侧 ScrobbleHold.activeUntil 跑同一批。
func TestScrobbleHoldSharedCases(t *testing.T) {
	data, err := os.ReadFile("../shared/testdata/scrobble-hold/cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		Cases []struct {
			Name  string              `json:"name"`
			Now   int64               `json:"now"`
			Match string              `json:"match"`
			Holds []scrobbleHoldLease `json:"holds"`
			Until int64               `json:"until"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(data, &spec); err != nil || len(spec.Cases) == 0 {
		t.Fatalf("样例读不出来: %v", err)
	}
	withScrobbleHold(t)
	for _, c := range spec.Cases {
		writeScrobbleHold(t, c.Holds...)
		got := scrobbleHoldUntil(c.Match, time.Unix(c.Now, 0))
		var gotUnix int64
		if !got.IsZero() {
			gotUnix = got.Unix()
		}
		if gotUnix != c.Until {
			t.Errorf("%s: until=%d, want %d", c.Name, gotUnix, c.Until)
		}
	}
}

// relayKeyAfterPush:推一次,返回这次推送(或推迟)的去重 key。
func relayKeyAfterPush(t *testing.T, p *poller, now time.Time) string {
	t.Helper()
	p.pushRelayState(now, false)
	if p.relayInflight {
		return (<-p.relayDoneCh).key
	}
	return p.relayDeferKey
}

// 网页中继:测试曲、开关开着时放的歌都不当「Mac 正在放」推,网页停在上一首;真歌照常推。会话认上之后开关收掉,
// 这一首照旧不推。
func TestPushRelayStateSkipsHeldTrack(t *testing.T) {
	t0 := time.Now()
	relayPoller := func(cur snapshot, held string) *poller {
		return &poller{ctx: context.Background(), cfg: &config{StateRelayURL: "http://127.0.0.1:9"},
			relayDoneCh: make(chan relayPushResult, 1), cur: cur,
			sess: &playSession{key: cur.key(), meta: cur, startedAt: t0.Add(-time.Minute), scrobbleHold: held}}
	}
	withScrobbleHold(t)
	// 推送要带这一首的补全信息,没缓存时会在后台起整轮联网解析,用例结束后还在跑。先标成解析在途。
	holdEnrichResolution(t, enrichKey("陈奕迅", "浮夸", "测试专辑"), enrichKey("", "Silence.mp3", "测试专辑"))
	for _, tc := range []struct {
		name, artist, title string
		hold                bool
		wantMac             bool
	}{
		{"真歌照常推", "陈奕迅", "浮夸", false, true},
		{"测试曲不推", "Lyrimuse测试", "浮夸", false, false},
		{"名单里的整串不推", "Test Artist One", "浮夸", false, false},
		{"开关开着真歌也不推", "陈奕迅", "浮夸", true, false},
		{"没写歌手标签的测试素材不推", "", "ToneClick", false, false},
		{"没写歌手标签的素材带扩展名也不推", "", "Click A.wav", false, false},
		{"没有歌手的真歌照常推", "", "Silence.mp3", false, true},
	} {
		if tc.hold {
			writeScrobbleHold(t, lease("t", t0, t0.Add(time.Hour)))
		} else {
			_ = os.Remove(scrobbleHoldPath)
		}
		p := relayPoller(heldSong(tc.artist, tc.title, 20, t0), "")
		key := relayKeyAfterPush(t, p, t0.Add(relayStartupWait))
		if tc.wantMac && !strings.HasPrefix(key, "mac|") || !tc.wantMac && key != "empty" {
			t.Errorf("%s: key=%q", tc.name, key)
		}
	}
	_ = os.Remove(scrobbleHoldPath)
	p := relayPoller(heldSong("陈奕迅", "浮夸", 20, t0), "test mode until 2026-11-18T00:00:00Z")
	if key := relayKeyAfterPush(t, p, t0.Add(relayStartupWait)); key != "empty" {
		t.Errorf("会话认上之后开关收掉,这一首照旧不推: key=%q", key)
	}
	p = relayPoller(heldSong("陈奕迅", "浮夸", 20, t0), "")
	p.sess.key = "上一首"
	p.cur = heldSong("Lyrimuse测试", "封面FLAC", 1, t0)
	if key := relayKeyAfterPush(t, p, t0.Add(relayStartupWait)); key != "empty" || p.sess.scrobbleHold != "" {
		t.Errorf("会话还没跟上的测试曲也不推,且不记到上一首的会话上: key=%q hold=%q", key, p.sess.scrobbleHold)
	}
	p = relayPoller(heldSong("陈奕迅", "浮夸", 20, t0), "")
	p.sess.key = "上一首"
	p.cur = heldSong("", "ToneClick", 1, t0)
	if key := relayKeyAfterPush(t, p, t0.Add(relayStartupWait)); key != "empty" {
		t.Errorf("会话还没跟上的无歌手测试素材也不推: key=%q", key)
	}
}

func heldSong(artist, title string, pos float64, at time.Time) snapshot {
	return snapshot{Title: title, Artist: artist, Album: "测试专辑", Bundle: "org.cogx.cog", Duration: 60,
		Playing: true, Rate: 1, Position: pos, AnchorTS: at}
}

// 测试曲放过门槛:不宣布正在播放、不提交、本地收听日志不写;同样放法的真歌照常宣布和提交。
func TestHandleTestTrackRecordsNothing(t *testing.T) {
	withScrobbleHold(t)
	at := handleClock()
	a := heldSong("Lyrimuse测试", "对时测试", 0, at(0))
	p := handleTestPoller(t, a)
	for s := 0; s <= 40; s += 5 {
		handleTick(p, at(s), heldSong("Lyrimuse测试", "对时测试", float64(s), at(s)))
	}
	if p.sess.scrobbleHold != "test track" || p.sess.announcing || !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("测试曲不记: hold=%q announcing=%v sent=%v inflight=%d",
			p.sess.scrobbleHold, p.sess.announcing, p.sess.listenSent, len(p.submitsInflight))
	}
	if n := len(readListenLog()); n != 0 {
		t.Fatalf("本地收听日志不该有: %d", n)
	}

	b := heldSong("陈奕迅", "浮夸", 0, at(0))
	q := handleTestPoller(t, b)
	for s := 0; s <= 40; s += 5 {
		handleTick(q, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if q.sess.scrobbleHold != "" || !q.sess.announcing || len(q.submitsInflight) != 1 {
		t.Fatalf("真歌照常: hold=%q announcing=%v inflight=%d", q.sess.scrobbleHold, q.sess.announcing, len(q.submitsInflight))
	}
}

// 开关开着:真歌也不记;放到一半关掉开关,这一首照旧不记;到期之后的下一首照常。
func TestHandleScrobbleHoldSwitch(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t, lease("t", at(0), at(0).Add(time.Hour)))
	a, b := heldSong("陈奕迅", "浮夸", 0, at(0)), heldSong("陈奕迅", "十年", 0, at(100))
	p := handleTestPoller(t, a, b)
	for s := 0; s <= 10; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if p.sess.scrobbleHold == "" || p.sess.announcing {
		t.Fatalf("开关开着不宣布: hold=%q announcing=%v", p.sess.scrobbleHold, p.sess.announcing)
	}
	if err := os.Remove(scrobbleHoldPath); err != nil {
		t.Fatal(err)
	}
	for s := 15; s <= 40; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("开关中途关掉,认上的这一首照旧不提交: sent=%v inflight=%d", p.sess.listenSent, len(p.submitsInflight))
	}
	handleTick(p, at(100), b)
	for s := 105; s <= 140; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "十年", float64(s-100), at(s)))
	}
	if p.sess.scrobbleHold != "" || len(p.submitsInflight) != 1 {
		t.Fatalf("开关关了之后的下一首照常: hold=%q inflight=%d", p.sess.scrobbleHold, len(p.submitsInflight))
	}
}

// songOn:heldSong 换成 bundle 这个播放器在放。
func songOn(bundle string, pos float64, at time.Time) snapshot {
	s := heldSong("陈奕迅", "浮夸", pos, at)
	s.Bundle = bundle
	return s
}

// 同一首歌中途换播放器(会话 key 不含 bundle,位置接着走,App 不加 play_seq),两边挡不挡不一样:前后算两次收听。
// 60 秒的歌门槛 30 秒。只喂 handle 真实会收到的那几拍,不改会话字段。
func TestScrobbleHoldSplitsListenOnPlayerSwitch(t *testing.T) {
	const tested, real, other = "com.coolapk.Muso", "com.apple.Music", "com.spotify.client"
	play := func(p *poller, at func(int) time.Time, bundle string, from, to int) {
		for s := from; s <= to; s += 5 {
			handleTick(p, at(s), songOn(bundle, float64(s), at(s)))
		}
	}
	submitted := func(p *poller) (n int, bundles string) {
		for _, r := range p.submitsInflight {
			n++
			bundles += r.meta.Bundle
		}
		return n, bundles
	}
	setup := func(t *testing.T) (*poller, func(int) time.Time) {
		at := handleClock()
		withScrobbleHold(t, scopedLease("s", tested, at(0), at(0).Add(time.Hour)))
		withParkedTestTracks(t)
		return handleTestPoller(t, songOn(tested, 0, at(0))), at
	}

	t.Run("先挡后真:挡着的时长不算进真收听", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, tested, 0, 25)
		if p.sess.scrobbleHold == "" || p.sess.announcing {
			t.Fatalf("被挡的播放器认上: hold=%q announcing=%v", p.sess.scrobbleHold, p.sess.announcing)
		}
		play(p, at, real, 30, 50)
		if n, _ := submitted(p); n != 0 || p.sess.playedSecs != 20 || p.sess.scrobbleHold != "" || !p.sess.announcing {
			t.Fatalf("真收听从零计、照常宣布: n=%d played=%v hold=%q announcing=%v", n, p.sess.playedSecs, p.sess.scrobbleHold, p.sess.announcing)
		}
		play(p, at, real, 55, 60)
		if n, b := submitted(p); n != 1 || b != real {
			t.Fatalf("真收听自己过了门槛照常提交: n=%d bundle=%s", n, b)
		}
	})
	t.Run("先挡后真:开关已经收掉也认得出前半段", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, tested, 0, 20)
		writeScrobbleHold(t)
		play(p, at, real, 25, 45)
		if n, _ := submitted(p); n != 0 || p.sess.playedSecs != 20 {
			t.Fatalf("前半段照旧不算: n=%d played=%v", n, p.sess.playedSecs)
		}
	})
	t.Run("先真后挡:已够格的收听照常提交,后半段不提交", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, real, 0, 30)
		sent, ok := p.submitsInflight[p.sess]
		if !ok {
			t.Fatal("过门槛该提交")
		}
		// 第一次没发成,等着重试的时候换走了。
		sent.err, sent.doneAt = errors.New("503"), at(30)
		p.applySubmitOutcome(sent)
		play(p, at, real, 35, 35)
		if n, _ := submitted(p); n != 0 || p.sess.listenSent {
			t.Fatalf("还在等重试: n=%d sent=%v", n, p.sess.listenSent)
		}
		play(p, at, tested, 40, 60)
		if n, b := submitted(p); n != 1 || b != real {
			t.Fatalf("前一段够格的提交一次: n=%d bundle=%s", n, b)
		}
		if p.sess.scrobbleHold == "" || p.sess.meta.Bundle != tested {
			t.Fatalf("后一段照挡: hold=%q bundle=%s", p.sess.scrobbleHold, p.sess.meta.Bundle)
		}
	})
	t.Run("真收听被测试播放打断一下又回来:接着原来那次计时,只提交一次", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, real, 0, 20)
		mine := p.sess
		play(p, at, tested, 25, 30)
		if p.sess == mine || p.sess.scrobbleHold == "" {
			t.Fatal("测试播放另开会话、照挡")
		}
		play(p, at, real, 35, 60)
		if n, b := submitted(p); p.sess != mine || n != 1 || b != real {
			t.Fatalf("接回原来那次: same=%v n=%d bundle=%s", p.sess == mine, n, b)
		}
	})
	t.Run("没有位置可核时,被打断的那段不算进原来那次", func(t *testing.T) {
		p, at := setup(t)
		blind := func(bundle string, s int) { handleTick(p, at(s), songOn(bundle, 0, time.Time{})) }
		blind(real, 0)
		blind(real, 10)
		mine := p.sess
		blind(tested, 15)
		blind(tested, 25)
		blind(real, 30)
		blind(real, 35)
		blind(real, 40)
		if p.sess != mine || p.sess.playedSecs != 15 {
			t.Fatalf("10 秒加回来之后的 5 秒: same=%v played=%v", p.sess == mine, p.sess.playedSecs)
		}
	})
	t.Run("读空之后换了播放器回来不接上挡着的那次", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, tested, 0, 25)
		handleTick(p, at(28), snapshot{})
		play(p, at, real, 30, 50)
		if n, _ := submitted(p); n != 0 || p.sess.scrobbleHold != "" || p.sess.playedSecs != 20 {
			t.Fatalf("该另开会话: n=%d hold=%q played=%v", n, p.sess.scrobbleHold, p.sess.playedSecs)
		}
	})
	t.Run("都不挡的播放器之间换:照旧一次收听", func(t *testing.T) {
		p, at := setup(t)
		play(p, at, real, 0, 20)
		mine := p.sess
		play(p, at, other, 25, 40)
		if n, _ := submitted(p); p.sess != mine || n != 1 {
			t.Fatalf("不该拆开: same=%v n=%d", p.sess == mine, n)
		}
		// 再换到被挡的:比的是此刻这个播放器,不是开会话那个。
		play(p, at, tested, 45, 50)
		if p.sess == mine || p.sess.scrobbleHold == "" {
			t.Fatalf("换到被挡的照挡: same=%v hold=%q", p.sess == mine, p.sess.scrobbleHold)
		}
	})
}

// 放掉请求写宿主浏览器,报会话的是它的媒体进程:停着的和会话上的都放掉;别的播放器不动。
func TestUnparkRequestMatchesHostBundle(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t, scopedLease("s", "com.apple.Safari", at(0), at(0).Add(time.Hour)))
	withParkedTestTracks(t)
	saved := scrobbleHoldUnparkPath
	scrobbleHoldUnparkPath = filepath.Join(t.TempDir(), "unpark.json")
	t.Cleanup(func() { scrobbleHoldUnparkPath = saved })
	p := handleTestPoller(t, songOn("com.apple.WebKit.GPU", 0, at(0)))
	p.parked.park("com.apple.Music", "陈奕迅", "十年", at(0))
	handleTick(p, at(0), songOn("com.apple.WebKit.GPU", 0, at(0)))
	if p.sess.scrobbleHold == "" || !p.parked.holds("com.apple.WebKit.GPU", "陈奕迅", "浮夸") {
		t.Fatalf("写 Safari 挡得住它的媒体进程: hold=%q", p.sess.scrobbleHold)
	}
	if err := os.WriteFile(scrobbleHoldUnparkPath, []byte(`{"bundles":["com.apple.Safari"]}`), 0o644); err != nil {
		t.Fatal(err)
	}
	p.takeUnparkRequest()
	if p.sess.scrobbleHold != "" || p.parked.holds("com.apple.WebKit.GPU", "陈奕迅", "浮夸") || !p.parked.holds("com.apple.Music", "陈奕迅", "十年") {
		t.Fatalf("按宿主放掉: hold=%q", p.sess.scrobbleHold)
	}
}

// 放到一半才打开开关:已经宣布过的这一首,到门槛也不提交。
func TestHandleScrobbleHoldTurnedOnMidSong(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t)
	a := heldSong("陈奕迅", "浮夸", 0, at(0))
	p := handleTestPoller(t, a)
	for s := 0; s <= 10; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if p.sess.scrobbleHold != "" || !p.sess.announcing {
		t.Fatalf("开关关着照常宣布: hold=%q announcing=%v", p.sess.scrobbleHold, p.sess.announcing)
	}
	writeScrobbleHold(t, lease("t", time.Now(), time.Now().Add(time.Hour)))
	for s := 15; s <= 40; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if p.sess.scrobbleHold == "" || !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("中途打开也挡住提交: hold=%q sent=%v inflight=%d", p.sess.scrobbleHold, p.sess.listenSent, len(p.submitsInflight))
	}
}

// 退出兜底:测试播放不同步提交、不写本地收听日志;真歌照常写(没连 Last.fm 时落本地收听日志)。
func TestExitFlushSkipsHeldListen(t *testing.T) {
	// 写本地收听日志要带这一首的补全信息,没缓存时会在后台起整轮联网解析。先标成解析在途。
	holdEnrichResolution(t, enrichKey("陈奕迅", "浮夸", "测试专辑"), enrichKey("Test Artist One", "浮夸", "测试专辑"))
	for _, tc := range []struct {
		artist string
		hold   bool
		want   int
	}{
		{"陈奕迅", false, 1},
		{"Test Artist One", false, 0},
		{"陈奕迅", true, 0},
	} {
		if tc.hold {
			withScrobbleHold(t, lease("t", time.Now(), time.Now().Add(time.Hour)))
		} else {
			withScrobbleHold(t)
		}
		withTempListenLog(t)
		meta := heldSong(tc.artist, "浮夸", 40, time.Now())
		p := &poller{ctx: context.Background(), cfg: &config{}, lb: &lbClient{}}
		p.sess = &playSession{key: meta.key(), meta: meta, startedAt: time.Now().Add(-time.Minute), playedSecs: 40}
		p.flushSessionOnExit(context.Background())
		if n := len(readListenLog()); n != tc.want {
			t.Errorf("%s hold=%v: 本地收听日志 %d 条, want %d", tc.artist, tc.hold, n, tc.want)
		}
	}
}

// App 写、引擎读:文件名、上限两侧一致;App 写出的样子引擎读得懂。
func TestScrobbleHoldMatchesSwift(t *testing.T) {
	hold, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Integrations/ScrobbleHold.swift")
	if err != nil {
		t.Fatal(err)
	}
	link, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Integrations/LyrimuseDeepLink.swift")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(hold), `public static let fileName = "`+clientName+`-scrobble-hold.json"`) {
		t.Error("ScrobbleHold.fileName 跟引擎的文件名不一致")
	}
	if !containsCode(string(hold), `public static let parkedFileName = "`+clientName+`-scrobble-hold-parked.json"`) ||
		!containsCode(string(hold), `public static let unparkRequestFileName = "`+clientName+`-scrobble-hold-unpark-request.json"`) {
		t.Error("ScrobbleHold.parkedFileName / unparkRequestFileName 跟引擎的文件名(main.go)不一致")
	}
	mainSrc, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(mainSrc), `scrobbleHoldParkedPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-scrobble-hold-parked.json")`) ||
		!containsCode(string(mainSrc), `scrobbleHoldUnparkPath = filepath.Join(filepath.Dir(*cfgPath), clientName+"-scrobble-hold-unpark-request.json")`) {
		t.Error("main.go 里停着的测试曲两份文件名变了,App 的 ScrobbleHold 要一起改")
	}
	wantMax := fmt.Sprintf("public static let maxScrobbleHoldMinutes = %d", int(scrobbleHoldMax/time.Minute))
	if !containsCode(string(link), wantMax) {
		t.Errorf("深链上限跟 scrobbleHoldMax 不一致,要有 %s", wantMax)
	}
	wantGlobalMax := fmt.Sprintf("public static let maxGlobalScrobbleHoldMinutes = %d", int(scrobbleHoldGlobalMax/time.Minute))
	if !containsCode(string(link), wantGlobalMax) {
		t.Errorf("深链挡所有的上限跟 scrobbleHoldGlobalMax 不一致,要有 %s", wantGlobalMax)
	}
	withScrobbleHold(t)
	now := time.Now()
	body := fmt.Sprintf(`{"holds":[{"id":"a","since":%d,"until":%d}]}`, now.Unix(), now.Add(10*time.Minute).Unix())
	if err := os.WriteFile(scrobbleHoldPath, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	if scrobbleHoldUntil("", now).IsZero() {
		t.Fatal("App 写出的租约表引擎要读得懂")
	}
}

// 测试播放过了门槛:不提交,但「本机刚放过」照记,桥接据此认出播放器自己往 Last.fm 打的那条回声。
func TestHeldListenStillRecordsMacListen(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t, lease("t", at(0), at(0).Add(time.Hour)))
	p := handleTestPoller(t, heldSong("陈奕迅", "浮夸", 0, at(0)))
	for s := 0; s <= 40; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("开关开着不提交: sent=%v inflight=%d", p.sess.listenSent, len(p.submitsInflight))
	}
	if !p.recentlyPlayedOnMac("陈奕迅", "浮夸 (Remaster)", p.sess.listenStart().Unix()+300) {
		t.Fatalf("测试播放也要记进本机刚放过: %+v", p.recentMacListens)
	}
}

// bridgeTestPoller:配了 LB 的桥接,LB 那头上没有收听、只数提交。
func bridgeTestPoller(t *testing.T) (*poller, *atomic.Int32) {
	t.Helper()
	var hits atomic.Int32
	srv := httptest.NewServer(bridgeLBHandler(nil, func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(srv.Close)
	dir := t.TempDir()
	return &poller{
		ctx:                 context.Background(),
		cfg:                 &config{LastfmUser: "someone", LastfmAPIKey: "key", User: "lb-user", Token: "lb-token"},
		lb:                  &lbClient{root: srv.URL, token: "lb-token", user: "lb-user", hc: &http.Client{}},
		fwdSeeded:           true,
		forwarded:           map[int64]bool{},
		lfmMirrored:         map[int64]bool{},
		forwardedSet:        persistedTTLSet{path: dir + "/forwarded.json", ttl: forwardedTTL},
		lfmMirroredSet:      persistedTTLSet{path: dir + "/mirrored.json", ttl: lfmMirroredTTL},
		bridgeForwardDoneCh: make(chan []bridgeForwardResult, 1),
	}, &hits
}

// Last.fm 上的测试曲(播放器自己打的卡、报的正在播放)不当 iPhone 的收听转发,也不当 iPhone 在放;真歌照常。
func TestBridgeSkipsTestTracks(t *testing.T) {
	now := time.Now()
	p, _ := bridgeTestPoller(t)
	p.remoteTrack, p.remoteAt = snapshot{Title: "十年", Artist: "陈奕迅", Playing: true, Remote: true}, now.Add(-time.Minute)
	held := lastfmTrack{Artist: "Lyrimuse测试", Title: "对时测试", UTS: now.Unix() - 60}
	untagged := lastfmTrack{Artist: "", Title: "ToneClick", UTS: now.Unix() - 50}
	p.applyBridgeResult(bridgeFetchResult{now: now, ok: true,
		page: lastfmRecentPage{NowPlaying: &held, Done: []lastfmTrack{untagged, held}}})
	if p.bridgeForwarding || !p.forwarded[held.UTS] || !p.forwarded[untagged.UTS] {
		t.Fatalf("测试曲不转发、记成处理过: forwarding=%v forwarded=%v", p.bridgeForwarding, p.forwarded)
	}
	if !p.remoteAt.IsZero() || p.remoteKey != "" {
		t.Fatalf("测试曲的正在播放不当 iPhone 在放,之前那首也撤掉: remoteAt=%v key=%q", p.remoteAt, p.remoteKey)
	}

	q, _ := bridgeTestPoller(t)
	real := lastfmTrack{Artist: "陈奕迅", Title: "浮夸", UTS: now.Add(-bridgeEchoSettle - time.Minute).Unix()}
	q.applyBridgeResult(bridgeFetchResult{now: now, ok: true,
		page: lastfmRecentPage{NowPlaying: &real, Done: []lastfmTrack{real}}})
	if !q.bridgeForwarding || q.remoteAt.IsZero() {
		t.Fatalf("真歌照常转发、照常当 iPhone 在放: forwarding=%v remoteAt=%v", q.bridgeForwarding, q.remoteAt)
	}
	if r := <-q.bridgeForwardDoneCh; len(r) != 1 {
		t.Fatalf("真歌转发一条: %v", r)
	}
}

// withParkedTestTracks 把停着的测试曲那份文件指到临时目录(开始时不存在)。
func withParkedTestTracks(t *testing.T) string {
	t.Helper()
	saved := scrobbleHoldParkedPath
	scrobbleHoldParkedPath = filepath.Join(t.TempDir(), "scrobble-hold-parked.json")
	t.Cleanup(func() { scrobbleHoldParkedPath = saved })
	return scrobbleHoldParkedPath
}

func pausedSong(artist, title string, pos float64, at time.Time) snapshot {
	s := heldSong(artist, title, pos, at)
	s.Playing, s.Rate = false, 0
	return s
}

// relayKeyNow:handle 用的测试 poller 平时不推中继;这里临时接上一个连不上的中继地址推一次,返回去重 key。
func relayKeyNow(t *testing.T, p *poller, now time.Time) string {
	t.Helper()
	cfg := p.cfg
	p.cfg = &config{StateRelayURL: "http://127.0.0.1:9"}
	p.relayDoneCh, p.relayInflight = make(chan relayPushResult, 1), false
	defer func() { p.cfg = cfg }()
	return relayKeyAfterPush(t, p, now)
}

// 开关开着时放过的歌:开关收掉、App 和引擎重启之后,那个播放器还停在这首就照旧不推中继、不宣布正在播放、不提交;
// 那个播放器换成别的歌之后恢复正常,再切回这首也照常。别的播放器换歌不算。从没在开关期间放过的歌照常推。
func TestParkedTestTrackStaysHeldAfterHoldOff(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t, lease("t", at(0), at(0).Add(time.Hour)))
	parkedPath := withParkedTestTracks(t)
	holdEnrichResolution(t, enrichKey("陈奕迅", "浮夸", "测试专辑"), enrichKey("陈奕迅", "十年", "测试专辑"))
	a, b := heldSong("陈奕迅", "浮夸", 0, at(0)), heldSong("陈奕迅", "十年", 0, at(0))
	other := handleSong("好久不见", 0, at(0))

	p := handleTestPoller(t, a, b, other)
	for s := 0; s <= 10; s += 5 {
		handleTick(p, at(s), heldSong("陈奕迅", "浮夸", float64(s), at(s)))
	}
	if p.sess.scrobbleHold == "" {
		t.Fatal("开关开着认上")
	}
	if _, err := os.Stat(parkedPath); err != nil {
		t.Fatalf("开关期认上的这一首落盘: %v", err)
	}
	if err := os.Remove(scrobbleHoldPath); err != nil {
		t.Fatal(err)
	}

	// 重启:新进程、新会话,开关已经收掉,播放器还暂停在这首。
	q := handleTestPoller(t, a, b, other)
	handleTick(q, at(60), pausedSong("陈奕迅", "浮夸", 12, at(60)))
	if key := relayKeyNow(t, q, at(60).Add(relayStartupWait)); key != "empty" {
		t.Fatalf("重启后还停在开关期那一首,不推「Mac 暂停」: key=%q", key)
	}
	if q.sess.scrobbleHold != parkedTestTrackHoldReason {
		t.Fatalf("按停着的测试曲挡: hold=%q", q.sess.scrobbleHold)
	}
	q.announce(at(61), "test")
	if q.sess.announcing {
		t.Fatal("停着的测试曲不宣布正在播放")
	}
	for s := 70; s <= 110; s += 5 {
		handleTick(q, at(s), heldSong("陈奕迅", "浮夸", float64(s-58), at(s)))
	}
	if len(q.submitsInflight) != 0 || !q.sess.listenSent {
		t.Fatalf("接着放这一首也不提交: inflight=%d sent=%v", len(q.submitsInflight), q.sess.listenSent)
	}

	// 会话还没跟上(换歌那一拍)时也认得出停着的测试曲。
	q.cur = pausedSong("陈奕迅", "浮夸", 12, at(111))
	q.sess.key = "上一首"
	if !q.curHeldForTest(at(111)) {
		t.Fatal("会话没跟上时也按停着的测试曲挡")
	}

	// 别的播放器换歌不放掉。
	r := handleTestPoller(t, a, b, other)
	handleTick(r, at(120), other)
	if r.sess.scrobbleHold != "" || !r.parked.holds(a.Bundle, a.Artist, a.Title) {
		t.Fatalf("别的播放器的歌照常、不放掉停着的: hold=%q", r.sess.scrobbleHold)
	}
	handleTick(r, at(130), pausedSong("陈奕迅", "浮夸", 12, at(130)))
	if key := relayKeyNow(t, r, at(130).Add(relayStartupWait)); key != "empty" {
		t.Fatalf("切回那个播放器、还是那首,照旧不推: key=%q", key)
	}

	// 那个播放器换成别的歌:恢复正常,落盘的也放掉;再切回原来那首照常推。
	handleTick(r, at(140), pausedSong("陈奕迅", "十年", 0, at(140)))
	if key := relayKeyNow(t, r, at(140).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|") {
		t.Fatalf("换歌之后恢复推送: key=%q", key)
	}
	if data, err := os.ReadFile(parkedPath); err != nil || strings.Contains(string(data), "浮夸") {
		t.Fatalf("换歌之后落盘的也放掉: %s %v", data, err)
	}
	handleTick(r, at(150), pausedSong("陈奕迅", "浮夸", 12, at(150)))
	if key := relayKeyNow(t, r, at(150).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|浮夸") {
		t.Fatalf("换过歌再切回原来那首照常推: key=%q", key)
	}
	s := handleTestPoller(t, a, b, other)
	handleTick(s, at(160), pausedSong("陈奕迅", "浮夸", 12, at(160)))
	if key := relayKeyNow(t, s, at(160).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|浮夸") {
		t.Fatalf("放掉之后再重启也照常推: key=%q", key)
	}
}

// 名单里的测试曲不记成停着的(名单本身就一直挡);读不了的文件当没有;最多记 parkedTestTracksMax 个播放器,多了丢最早的。
func TestParkedTestTracksBookkeeping(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t)
	path := withParkedTestTracks(t)
	p := handleTestPoller(t, heldSong("Lyrimuse测试", "对时测试", 0, at(0)))
	handleTick(p, at(0), heldSong("Lyrimuse测试", "对时测试", 0, at(0)))
	if !p.curHeldForTest(at(0)) {
		t.Fatal("测试曲照挡")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("名单里的测试曲不落盘: %v", err)
	}

	if err := os.WriteFile(path, []byte("{坏"), 0o644); err != nil {
		t.Fatal(err)
	}
	var bad parkedTestTracks
	if bad.holds("org.cogx.cog", "陈奕迅", "浮夸") || len(bad.byBundle) != 0 {
		t.Fatal("坏文件当没有")
	}

	var pk parkedTestTracks
	for i := 0; i < parkedTestTracksMax; i++ {
		pk.park(fmt.Sprintf("b%02d", i), "歌手", "歌", at(i))
	}
	pk.park("b-new", " 歌手 ", "歌", at(100))
	if len(pk.byBundle) != parkedTestTracksMax || pk.holds("b00", "歌手", "歌") || !pk.holds("b-new", "歌手", "歌") || !pk.holds("b01", "歌手", "歌") {
		t.Fatalf("满了丢最早的: %d", len(pk.byBundle))
	}
	var reread parkedTestTracks
	if !reread.holds("b-new", "  歌手", "歌  ") || reread.holds("b00", "歌手", "歌") {
		t.Fatal("落盘之后重读一致,歌手歌名去空白")
	}
	pk.park("b-en", "Pet Shop Boys", "West End Girls", at(101))
	if !pk.holds("b-en", "pet shop boys", "WEST END GIRLS") {
		t.Fatal("不分大小写")
	}
	pk.moveOn("b-new", "", "")
	if !pk.holds("b-new", "歌手", "歌") {
		t.Fatal("空读数不算换歌")
	}
	pk.moveOn("b-new", "歌手", "别的歌")
	if pk.holds("b-new", "歌手", "歌") {
		t.Fatal("换成别的歌放掉")
	}
}

// 开关打开时播放器已经停在一首真歌上、开关期间一直没放:开关开着那段照挡(不推中继、不宣布),但不记进会话、不记成
// 停着的测试曲;收掉开关之后照常推,用户直接在这首上按播放照常宣布、提交,App 和引擎重启之后也照常。
// 开关期间放过的那一首照旧认上、记下,收掉开关停着照旧挡。
func TestHoldOnWhilePausedDoesNotParkTrack(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t, lease("t", at(0), at(0).Add(time.Hour)))
	parkedPath := withParkedTestTracks(t)
	holdEnrichResolution(t, enrichKey("方大同", "春风吹", "测试专辑"), enrichKey("陈奕迅", "浮夸", "测试专辑"))
	user := heldSong("方大同", "春风吹", 0, at(0))

	p := handleTestPoller(t, user)
	for s := 0; s <= 30; s += 5 {
		handleTick(p, at(s), pausedSong("方大同", "春风吹", 42, at(s)))
	}
	if key := relayKeyNow(t, p, at(30).Add(relayStartupWait)); key != "empty" {
		t.Fatalf("开关开着时停着的歌也不推: key=%q", key)
	}
	p.announce(at(31), "test")
	if p.sess.announcing {
		t.Fatal("开关开着时停着的歌不宣布正在播放")
	}
	if p.sess.scrobbleHold != "" {
		t.Fatalf("停着没放的不记进会话: hold=%q", p.sess.scrobbleHold)
	}
	if _, err := os.Stat(parkedPath); !os.IsNotExist(err) {
		t.Fatalf("停着没放的不记成停着的测试曲: %v", err)
	}

	writeScrobbleHold(t)
	handleTick(p, at(40), pausedSong("方大同", "春风吹", 42, at(40)))
	if key := relayKeyNow(t, p, at(40).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|春风吹") {
		t.Fatalf("收掉开关之后照常推暂停卡: key=%q", key)
	}
	for s := 45; s <= 90; s += 5 {
		handleTick(p, at(s), heldSong("方大同", "春风吹", float64(s-3), at(s)))
	}
	if p.sess.scrobbleHold != "" || len(p.submitsInflight) == 0 {
		t.Fatalf("用户直接在这首上按播放照常提交: hold=%q inflight=%d", p.sess.scrobbleHold, len(p.submitsInflight))
	}
	q := handleTestPoller(t, user)
	handleTick(q, at(100), pausedSong("方大同", "春风吹", 42, at(100)))
	if key := relayKeyNow(t, q, at(100).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|春风吹") || q.sess.scrobbleHold != "" {
		t.Fatalf("重启之后照常推: key=%q hold=%q", key, q.sess.scrobbleHold)
	}

	// 开关开着时先停着、后来放了:放的那一拍认上并记下,收掉开关停着照旧挡,重启之后也挡。
	writeScrobbleHold(t, lease("t2", at(200), at(200).Add(time.Hour)))
	test := heldSong("陈奕迅", "浮夸", 0, at(200))
	r := handleTestPoller(t, test)
	handleTick(r, at(200), pausedSong("陈奕迅", "浮夸", 0, at(200)))
	if relayKeyNow(t, r, at(200).Add(relayStartupWait)) != "empty" || r.sess.scrobbleHold != "" {
		t.Fatalf("放之前只挡这一拍: hold=%q", r.sess.scrobbleHold)
	}
	for s := 205; s <= 215; s += 5 {
		handleTick(r, at(s), heldSong("陈奕迅", "浮夸", float64(s-205), at(s)))
	}
	if key := relayKeyNow(t, r, at(215).Add(relayStartupWait)); key != "empty" || r.sess.scrobbleHold == "" {
		t.Fatalf("开关期间放了就认上: key=%q hold=%q", key, r.sess.scrobbleHold)
	}
	if data, err := os.ReadFile(parkedPath); err != nil || !strings.Contains(string(data), "浮夸") || strings.Contains(string(data), "春风吹") {
		t.Fatalf("只记开关期间放过的那一首: %s %v", data, err)
	}
	writeScrobbleHold(t)
	handleTick(r, at(220), pausedSong("陈奕迅", "浮夸", 10, at(220)))
	if key := relayKeyNow(t, r, at(220).Add(relayStartupWait)); key != "empty" {
		t.Fatalf("收掉开关之后停着照旧不推: key=%q", key)
	}
	s := handleTestPoller(t, test)
	handleTick(s, at(230), pausedSong("陈奕迅", "浮夸", 10, at(230)))
	if key := relayKeyNow(t, s, at(230).Add(relayStartupWait)); key != "empty" || s.sess.scrobbleHold != parkedTestTrackHoldReason {
		t.Fatalf("重启之后停着照旧按停着的测试曲挡: key=%q hold=%q", key, s.sess.scrobbleHold)
	}
}

// App 的 debug/scrobble-hold-parked?drop=<bundle>:引擎下一拍放掉那个播放器停着的测试曲、落盘、删掉请求;此刻的会话正因为
// 它挡着的一起放掉,别的播放器那份不动。读不懂的请求不动任何一份。
func TestUnparkRequestDropsParkedTrack(t *testing.T) {
	at := handleClock()
	withScrobbleHold(t)
	parkedPath := withParkedTestTracks(t)
	saved := scrobbleHoldUnparkPath
	scrobbleHoldUnparkPath = filepath.Join(t.TempDir(), "unpark.json")
	t.Cleanup(func() { scrobbleHoldUnparkPath = saved })
	holdEnrichResolution(t, enrichKey("方大同", "春风吹", "测试专辑"))
	user := heldSong("方大同", "春风吹", 0, at(0))

	p := handleTestPoller(t, user)
	p.parked.park(user.Bundle, "方大同", "春风吹", at(0))
	p.parked.park("io.github.grapedjuice.ytm-rs", "Kenny Loggins", "Footloose", at(0))
	handleTick(p, at(0), pausedSong("方大同", "春风吹", 42, at(0)))
	if key := relayKeyNow(t, p, at(0).Add(relayStartupWait)); key != "empty" || p.sess.scrobbleHold != parkedTestTrackHoldReason {
		t.Fatalf("放掉之前按停着的测试曲挡: key=%q hold=%q", key, p.sess.scrobbleHold)
	}

	if err := os.WriteFile(scrobbleHoldUnparkPath, []byte("{坏"), 0o644); err != nil {
		t.Fatal(err)
	}
	p.takeUnparkRequest()
	if !p.parked.holds(user.Bundle, "方大同", "春风吹") || p.sess.scrobbleHold == "" {
		t.Fatal("读不懂的请求不动")
	}

	body := fmt.Sprintf(`{"bundles":[%q]}`, user.Bundle)
	if err := os.WriteFile(scrobbleHoldUnparkPath, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	handleTick(p, at(5), pausedSong("方大同", "春风吹", 42, at(5)))
	p.takeUnparkRequest()
	if _, err := os.Stat(scrobbleHoldUnparkPath); !os.IsNotExist(err) {
		t.Fatalf("请求读走就删: %v", err)
	}
	if p.parked.holds(user.Bundle, "方大同", "春风吹") || p.sess.scrobbleHold != "" {
		t.Fatalf("放掉那个播放器的、会话一起放掉: hold=%q", p.sess.scrobbleHold)
	}
	if key := relayKeyNow(t, p, at(5).Add(relayStartupWait)); !strings.HasPrefix(key, "macpause|春风吹") {
		t.Fatalf("放掉之后照常推: key=%q", key)
	}
	data, err := os.ReadFile(parkedPath)
	if err != nil || strings.Contains(string(data), "春风吹") || !strings.Contains(string(data), "Footloose") {
		t.Fatalf("落盘只去掉那一个播放器的: %s %v", data, err)
	}
	if p.parked.drop(user.Bundle) {
		t.Fatal("已经放掉的再放返回 false")
	}

	// 开关还开着、挡因是测试期开关(test mode until …)的会话也放得掉:放掉那一拍起照常,收掉开关之后不再认上。
	writeScrobbleHold(t, lease("t", at(100), at(100).Add(time.Hour)))
	q := handleTestPoller(t, user)
	for s := 100; s <= 110; s += 5 {
		handleTick(q, at(s), heldSong("方大同", "春风吹", float64(s-100), at(s)))
	}
	relayKeyNow(t, q, at(110).Add(relayStartupWait))
	held := q.sess.scrobbleHold
	if !strings.HasPrefix(held, testModeHoldReasonPrefix) {
		t.Fatalf("开关期间放的由开关认上: hold=%q", held)
	}
	if err := os.WriteFile(scrobbleHoldUnparkPath, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	q.takeUnparkRequest()
	if q.sess.scrobbleHold != "" || q.parked.holds(user.Bundle, "方大同", "春风吹") {
		t.Fatalf("开关挡的会话也放掉: hold=%q", q.sess.scrobbleHold)
	}

	// 名单挡的(test track)不随放掉请求走。
	n := handleTestPoller(t, heldSong("Lyrimuse测试", "对时测试", 0, at(200)))
	for s := 200; s <= 240; s += 5 {
		handleTick(n, at(s), heldSong("Lyrimuse测试", "对时测试", float64(s-200), at(s)))
	}
	if n.sess.scrobbleHold != testTrackHoldReason {
		t.Fatalf("名单曲按名单挡: hold=%q", n.sess.scrobbleHold)
	}
	nbody := fmt.Sprintf(`{"bundles":[%q]}`, n.sess.meta.Bundle)
	if err := os.WriteFile(scrobbleHoldUnparkPath, []byte(nbody), 0o644); err != nil {
		t.Fatal(err)
	}
	n.takeUnparkRequest()
	if n.sess.scrobbleHold != testTrackHoldReason {
		t.Fatalf("名单挡的不放: hold=%q", n.sess.scrobbleHold)
	}
}
