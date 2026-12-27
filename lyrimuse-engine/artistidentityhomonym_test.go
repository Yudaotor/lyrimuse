package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// mbSearchDavidTao 是 MusicBrainz 按「David Tao」搜的应答(实测,只留用得到的字段):四位都叫这个名字,分数最高的是德国那位。
const mbSearchDavidTao = `{"artists":[
{"id":"mb-de","name":"David Tao","sort-name":"Tao, David","score":100,"aliases":[]},
{"id":"mb-tao","name":"陶喆","sort-name":"Tao, David","score":93,"aliases":[{"name":"David Tao"},{"name":"陶喆"},{"name":"陶吉吉"}]},
{"id":"mb-taw","name":"陶大偉","sort-name":"Tao, Ta-wei","score":77,"aliases":[{"name":"David Tao"},{"name":"陶大偉"}]},
{"id":"mb-ach","name":"Achim Oppermann","sort-name":"Oppermann, Achim","score":72,"aliases":[{"name":"David Tao"}]},
{"id":"mb-bowie","name":"David Bowie","sort-name":"Bowie, David","score":59,"aliases":[{"name":"David Jones"}]}]}`

func mbSearchFixture(t *testing.T, body string) mbSearchResponse {
	t.Helper()
	var s mbSearchResponse
	if err := json.Unmarshal([]byte(body), &s); err != nil {
		t.Fatal(err)
	}
	return s
}

// 按名字搜到的结果要旁证才收:同名的只有一位(分数够),或同名的好几位里只有一位也登记了本机认得的另一种写法。
func TestMBPickSearchOwner(t *testing.T) {
	tao := mbSearchFixture(t, mbSearchDavidTao)
	cases := []struct {
		name       string
		search     mbSearchResponse
		query      string
		alternates []string
		want       string
	}{
		{"同名四位、没有别的写法:不挑", tao, "David Tao", nil, ""},
		{"同名四位、别的写法认得出陶喆", tao, "David Tao", []string{"陶喆"}, "mb-tao"},
		{"别的写法两位都登记了:不挑", tao, "David Tao", []string{"陶喆", "陶大偉"}, ""},
		{"只有一位叫这个名字", mbSearchFixture(t, `{"artists":[{"id":"mb-u","name":"Unique","score":100},{"id":"mb-v","name":"Other","score":95}]}`), "Unique", nil, "mb-u"},
		{"只有一位叫这个名字、分数不够", tao, "David Jones", nil, ""},
		{"结果里没人叫这个名字:退回首条", mbSearchFixture(t, `{"artists":[{"id":"mb-x","name":"X","score":95}]}`), "Y", nil, "mb-x"},
		{"首条分数不够", mbSearchFixture(t, `{"artists":[{"id":"mb-x","name":"X","score":80}]}`), "Y", nil, ""},
	}
	for _, c := range cases {
		got, ok := mbPickSearchOwner(c.search, c.query, c.alternates)
		if !ok {
			got = ""
		}
		if got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
	if !mbSearchOtherOwner(tao, "David Tao", "mb-de") || mbSearchOtherOwner(tao, "David Bowie", "mb-bowie") {
		t.Error("mbSearchOtherOwner 判错")
	}
}

// davidTaoMB:假 MusicBrainz,按名字搜回 mbSearchDavidTao,按 mbid 取别名回对应的人。
func davidTaoMB(t *testing.T) *[]string {
	t.Helper()
	return withFakeMBFetch(t, func(url string) ([]byte, error) {
		switch {
		case strings.Contains(url, "?query="):
			return []byte(mbSearchDavidTao), nil
		case strings.Contains(url, "/mb-de?"):
			return []byte(`{"name":"David Tao","sort-name":"Tao, David","country":"DE","aliases":[]}`), nil
		case strings.Contains(url, "/mb-tao?"):
			return []byte(`{"name":"陶喆","sort-name":"Tao, David","country":"TW","aliases":[{"name":"David Tao"},{"name":"陶喆","locale":"zh_Hant"}]}`), nil
		}
		return nil, errors.New("unexpected " + url)
	})
}

func countQueries(calls []string) int {
	n := 0
	for _, u := range calls {
		if strings.Contains(u, "?query=") {
			n++
		}
	}
	return n
}

// 同名不同人:没有旁证时不认(记成「认不出」、到期重查),QQ 歌手名认得的另一种写法已有身份时直接用它、不按名字搜。
func TestResolveArtistIdentityHomonym(t *testing.T) {
	t.Run("没有旁证", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{})
		davidTaoMB(t)
		got := resolveArtistIdentityMB(context.Background(), "David Tao", "")
		if got.Mbid != "" || !got.Checked || got.CheckedAt == 0 {
			t.Fatalf("同名四位、没有旁证不该认: %+v", got)
		}
	})
	t.Run("别的写法已有身份", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{"陶喆": {Mbid: "mb-tao", Checked: true, Rev: artistIdentityRev}})
		withCachedQQArtistNames(t, map[string]string{"David Tao": "陶喆"})
		calls := davidTaoMB(t)
		got := resolveArtistIdentityMB(context.Background(), "David Tao", "")
		if got.Mbid != "mb-tao" || got.BySearch || got.Zh != "陶喆" || countQueries(*calls) != 0 {
			t.Fatalf("应经 QQ 歌手名连到陶喆、不按名字搜: %+v calls=%v", got, *calls)
		}
	})
	t.Run("别的写法没身份、按别名挑", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{})
		withCachedQQArtistNames(t, map[string]string{"David Tao": "陶喆"})
		davidTaoMB(t)
		got := resolveArtistIdentityMB(context.Background(), "David Tao", "")
		if got.Mbid != "mb-tao" || !got.BySearch || got.Rev != artistIdentityRev {
			t.Fatalf("同名四位里只有陶喆登记了「陶喆」,应挑他: %+v", got)
		}
	})
}

// Rev 低于现行判据的条目重查:同名的另一位登记了本机认得的另一种写法才改成那位,没有反证的留下并改记版本
// (同名的人很多,只凭有别人叫这个名字不推翻);名字对不上时问 Last.fm,答了错误码(要 Pro)算没给、不卡住。
func TestRecheckStaleHomonymIdentity(t *testing.T) {
	t.Run("没有反证留下", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{"David Tao": {Mbid: "mb-de", Checked: true}})
		davidTaoMB(t)
		if left := recheckArtistIdentities(context.Background(), 10, nil); left != 0 {
			t.Fatalf("还剩 %d", left)
		}
		if got := identityCacheSnapshot()["David Tao"]; got.Mbid != "mb-de" || got.Rev != artistIdentityRev || !got.Checked {
			t.Errorf("同名有别人但没有反证:留下并改记版本: %+v", got)
		}
	})
	t.Run("另一种写法指向别人", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{"David Tao": {Mbid: "mb-de", Checked: true}})
		withCachedQQArtistNames(t, map[string]string{"David Tao": "陶喆"})
		davidTaoMB(t)
		recheckArtistIdentities(context.Background(), 10, nil)
		if got := identityCacheSnapshot()["David Tao"]; got.Mbid != "mb-tao" || !got.BySearch || got.Rev != artistIdentityRev || got.Zh != "陶喆" {
			t.Errorf("QQ 歌手名认得陶喆、陶喆也叫 David Tao:改成陶喆: %+v", got)
		}
	})
	t.Run("另一种写法已有身份", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{
			"David Tao": {Mbid: "mb-de", Checked: true},
			"陶喆":        {Mbid: "mb-tao", Checked: true, Rev: artistIdentityRev},
		})
		withCachedQQArtistNames(t, map[string]string{"David Tao": "陶喆"})
		calls := davidTaoMB(t)
		recheckArtistIdentities(context.Background(), 10, nil)
		if got := identityCacheSnapshot()["David Tao"]; got.Mbid != "mb-tao" || got.Rev != artistIdentityRev || countQueries(*calls) != 0 {
			t.Errorf("经 QQ 歌手名桥接到陶喆、不按名字搜: %+v calls=%v", got, *calls)
		}
	})
	t.Run("对不上且 Last.fm 要 Pro", func(t *testing.T) {
		withArtistIdentityCache(t, map[string]mbArtistIdentity{"David Tao": {Mbid: "mb-bowie", Checked: true}})
		withFakeMBFetch(t, func(url string) ([]byte, error) {
			if strings.Contains(url, "?query=") {
				return []byte(mbSearchDavidTao), nil
			}
			return []byte(`{"name":"David Bowie","sort-name":"Bowie, David","country":"GB","aliases":[]}`), nil
		})
		proRequired := func(context.Context, string) (string, error) {
			return "", &lastfmAPIError{Code: 17, Status: http.StatusForbidden, Message: "Pro required"}
		}
		if left := recheckArtistIdentities(context.Background(), 10, proRequired); left != 0 {
			t.Fatalf("Last.fm 被拒不该卡住补核, 还剩 %d", left)
		}
		if got := identityCacheSnapshot()["David Tao"]; got.Mbid != "" || !got.Checked || got.Rev != artistIdentityRev {
			t.Errorf("名字对不上、同名四位又没有旁证:记成认不出: %+v", got)
		}
	})
}

// 预热:榜单里没带 mbid 的写法从同一份榜单里别的写法找身份(不是按名字搜来的);版本过时、跟榜单给的一样的 mbid 不联网改记版本,
// 榜单没给 mbid 的留给补核;按名字搜来的、榜单给了别的 mbid 时以榜单为准。
func TestWarmArtistIdentityUsesChartPool(t *testing.T) {
	withArtistIdentityCache(t, map[string]mbArtistIdentity{
		"Prince":   {Mbid: "mb-prince", Checked: true},
		"Adele":    {Mbid: "mb-adele", Checked: true},
		"Searched": {Mbid: "mb-wrong", Checked: true, Rev: artistIdentityRev, BySearch: true},
	})
	withCachedQQArtistNames(t, map[string]string{"David Tao": "陶喆"})
	calls := withFakeMBFetch(t, func(url string) ([]byte, error) {
		if strings.Contains(url, "?query=") {
			return []byte(mbSearchDavidTao), nil
		}
		return []byte(`{"name":"X","aliases":[]}`), nil
	})
	warmArtistIdentityCache([]lastfmChartEntry{
		{Name: "陶喆", PlayCount: 700, Mbid: "mb-tao"},
		{Name: "Prince", PlayCount: 600, Mbid: "mb-prince"},
		{Name: "Searched", PlayCount: 50, Mbid: "mb-right"},
		{Name: "David Tao", PlayCount: 15},
		{Name: "Prince & The Revolution", PlayCount: 10},
		{Name: "Adele", PlayCount: 5},
	}, 30)
	got := identityCacheSnapshot()
	if got["David Tao"].Mbid != "mb-tao" || got["David Tao"].BySearch {
		t.Errorf("David Tao 应从同一份榜单里的陶喆拿身份: %+v", got["David Tao"])
	}
	if got["Prince"] != (mbArtistIdentity{Mbid: "mb-prince", Checked: true, Rev: artistIdentityRev}) {
		t.Errorf("Prince 应只改记版本: %+v", got["Prince"])
	}
	if got["Searched"].Mbid != "mb-right" || got["Searched"].BySearch {
		t.Errorf("按名字搜来的跟榜单给的不同:以榜单为准: %+v", got["Searched"])
	}
	if got["Adele"] != (mbArtistIdentity{Mbid: "mb-adele", Checked: true}) {
		t.Errorf("版本过时、榜单没给 mbid:留给补核,预热不动: %+v", got["Adele"])
	}
	for _, u := range *calls {
		if strings.Contains(u, "mb-prince") || strings.Contains(u, "mb-adele") {
			t.Errorf("Prince 只改记版本、Adele 不动,都不该联网: %s", u)
		}
	}
}

// 另一种写法指向两个不同的身份时不桥接。
func TestArtistIdentityBridgeConflict(t *testing.T) {
	withArtistIdentityCache(t, map[string]mbArtistIdentity{
		"陶喆":        {Mbid: "mb-tao", Checked: true, Rev: artistIdentityRev},
		"David Tao": {Mbid: "mb-de", Checked: true, Rev: artistIdentityRev},
	})
	if got := artistIdentityBridgeMbid("陶喆 (David Tao)"); got != "" {
		t.Errorf("两半各指一位,不该桥接: %q", got)
	}
	withArtistIdentityCache(t, map[string]mbArtistIdentity{"陶喆": {Mbid: "mb-tao", Checked: true, Rev: artistIdentityRev}})
	if got := artistIdentityBridgeMbid("陶喆 (David Tao)"); got != "mb-tao" {
		t.Errorf("只有一半有身份,应桥接到它: %q", got)
	}
}

func TestChartPoolMbidsConflict(t *testing.T) {
	pool := newChartPoolMbids([]lastfmChartEntry{
		{Name: "A", Mbid: "mb-1"}, {Name: "a", Mbid: "mb-2"}, {Name: "B", Mbid: "mb-b"}, {Name: "B & C", Mbid: "mb-bc"},
	})
	if pool.lookup("A") != "" || pool.lookup("B") != "mb-b" || pool.lookup("C") != "" {
		t.Errorf("同名两个 mbid 不认、合唱串的 mbid 不归第一位: %+v", pool)
	}
}

// 网页中继的历史 Top10 跟 ListenBrainz 页「全部」档同一份:读 App 写的榜单缓存;账号、版本、新旧对不上或没有这一档时退回服务端 all_time。
// 新旧:收听历史在时看缓存跟上历史没有(两份一起旧照用),历史不在时按 48 小时。
func TestTopArtistsRelayPrefersAppLocalChart(t *testing.T) {
	now := time.Now()
	sample, err := os.ReadFile(filepath.Join("..", "shared", "testdata", "listenbrainz-charts-cache.json"))
	if err != nil {
		t.Fatal(err)
	}
	setup := func(t *testing.T, body string, mtime, histMtime time.Time, histBody string) (*poller, digestEnv, *relaySink) {
		useTopArtistSeams(t)
		histPath := filepath.Join(t.TempDir(), "history.json")
		if !histMtime.IsZero() {
			if histBody == "" {
				histBody = `{}`
			}
			if err := os.WriteFile(histPath, []byte(histBody), 0o644); err != nil {
				t.Fatal(err)
			}
			if err := os.Chtimes(histPath, histMtime, histMtime); err != nil {
				t.Fatal(err)
			}
		}
		savedHist := lbHistoryPath
		lbHistoryPath = func() string { return histPath }
		t.Cleanup(func() { lbHistoryPath = savedHist })
		path := filepath.Join(t.TempDir(), "charts.json")
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, mtime, mtime); err != nil {
			t.Fatal(err)
		}
		saved := lbChartsCachePath
		lbChartsCachePath = func() string { return path }
		t.Cleanup(func() { lbChartsCachePath = saved })
		srv, _ := newFakeLBArtistStats(t, lbWarmRows)
		relay, sink := newRelaySink(t, http.StatusOK)
		env := lbWarmEnv(srv.URL, false)
		env.cfg.StateRelayURL, env.cfg.StateRelayToken = relay.URL, "relay-token"
		return &poller{topArtistsState: topArtistsState{path: filepath.Join(t.TempDir(), "top.json")}}, env, sink
	}
	local := "Prince:1853,方大同:1528,迈克尔·杰克逊:1525,周杰伦:973,陶喆:760,王力宏:469,丁世光:375,卢广仲:261,宇多田ヒカル:251,陈绮贞:231"
	server := "Jay Chou:120,khalil fong:2"
	cases := []struct {
		name      string
		body      string
		mtime     time.Time
		histMtime time.Time // 零值 = 没有收听历史文件
		want      string
		histBody  string
	}{
		{"App 缓存可用", string(sample), now, time.Time{}, local, ""},
		{"账号对不上", strings.Replace(string(sample), `"alice"`, `"bob"`, 1), now, time.Time{}, server, ""},
		{"版本不认得", strings.Replace(string(sample), `"chartsVersion": 5`, `"chartsVersion": 4`, 1), now, time.Time{}, server, ""},
		{"没有历史、文件太旧", string(sample), now.Add(-lbChartsCacheMaxAge - time.Hour), time.Time{}, server, ""},
		{"跟历史一起旧三天", string(sample), now.Add(-72 * time.Hour), now.Add(-72*time.Hour - time.Minute), local, ""},
		{"比历史旧半小时以内", string(sample), now.Add(-10 * time.Minute), now, local, ""},
		{"没跟上历史", string(sample), now.Add(-2 * time.Hour), now, server, ""},
		{"历史只为盖到哪重写、内容两小时前换版", string(sample), now.Add(-2 * time.Hour), now, local,
			fmt.Sprintf(`{"changedAt": %d}`, now.Add(-2*time.Hour-time.Minute).Unix())},
		{"历史内容换版后缓存没跟上", string(sample), now.Add(-2 * time.Hour), now.Add(-3 * time.Hour), server,
			fmt.Sprintf(`{"changedAt": %d}`, now.Add(-time.Hour).Unix())},
		{"没有全部档", strings.Replace(string(sample), `"artists|overall"`, `"artists|12month"`, 1), now, time.Time{}, server, ""},
		{"读不了", `{`, now, time.Time{}, server, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			p, env, sink := setup(t, c.body, c.mtime, c.histMtime, c.histBody)
			p.topArtistsDigest(now, env)
			if got := strings.Join(lbRelayPushed(t, sink), ","); got != c.want {
				t.Fatalf("推送 = %q, want %q", got, c.want)
			}
		})
	}
}
