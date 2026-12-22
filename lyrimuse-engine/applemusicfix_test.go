package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// Apple Music 审查那几条:同一录音优先、缓存键带时长知不知道、查无缓存、歌手为空不按名字搜、断网短路、拒绝与接口变形、
// 歌手只差写法、版本词表补的西葡土德语、按 ISRC 补取先核是不是本地这一录音。真实应答在 testdata/applemusic/。

// amFixFake:按原始 ResponseWriter 答的假服务器(能掐断连接),所有主机都拨到它。hits 记「主机 路径?查询」。
type amFixFake struct {
	mu   sync.Mutex
	hits []string
}

func (f *amFixFake) count(sub string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for _, h := range f.hits {
		if strings.Contains(h, sub) {
			n++
		}
	}
	return n
}

func (f *amFixFake) total() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.hits)
}

func withAMFixFake(t *testing.T, handle func(w http.ResponseWriter, r *http.Request)) *amFixFake {
	t.Helper()
	withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return http.StatusNotFound, nil, "" })
	f := &amFixFake{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		f.hits = append(f.hits, r.Host+" "+r.URL.Path+"?"+r.URL.RawQuery)
		f.mu.Unlock()
		handle(w, r)
	}))
	t.Cleanup(srv.Close)
	addr := srv.Listener.Addr().String()
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		},
		TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
	})
	return f
}

func amFixWrite(w http.ResponseWriter, status int, body string) {
	w.WriteHeader(status)
	_, _ = w.Write([]byte(body))
}

func amFixTestdata(t *testing.T, name string) string {
	t.Helper()
	raw, err := os.ReadFile("testdata/applemusic/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func amFixSongs(t *testing.T, name string) []applemusicSong {
	t.Helper()
	var out struct {
		Results struct {
			Songs struct {
				Data []applemusicSong `json:"data"`
			} `json:"songs"`
		} `json:"results"`
	}
	if err := json.Unmarshal([]byte(amFixTestdata(t, name)), &out); err != nil {
		t.Fatal(err)
	}
	return out.Results.Songs.Data
}

func amFixIDs(ss []applemusicSong) string {
	var out []string
	for _, s := range ss {
		out = append(out, s.ID)
	}
	return strings.Join(out, ",")
}

// withAMFixDevTokenState:developer token 的抓取冷却换成空的,测完换回。
func withAMFixDevTokenState(t *testing.T) {
	applemusicDevTokenFetchMu.Lock()
	saved := applemusicDevTokenFailedAt
	applemusicDevTokenFailedAt = time.Time{}
	applemusicDevTokenFetchMu.Unlock()
	t.Cleanup(func() {
		applemusicDevTokenFetchMu.Lock()
		applemusicDevTokenFailedAt = saved
		applemusicDevTokenFetchMu.Unlock()
	})
}

// 第 1 条,真实搜索结果:Airbag 现场版。结果里有现场专辑那条(专辑对得上、时长 1% 内)时只取它,有时间轴的录音室版不进;
// 本地歌名带不带「(En Vivo)」都一样。只按分数挑、本地版本词又认不出来时(没有专辑),录音室版靠有时间轴排第一。
func TestApplemusicSameRecordingAirbagLive(t *testing.T) {
	songs := amFixSongs(t, "search-airbag-stripped.json")
	const album, dur = "Airbag (En Vivo, Estadio Vélez)", 196.254
	for _, title := range []string{"Intoxicarme (En Vivo)", "Intoxicarme"} {
		got, found := applemusicPickCandidates(songs, "Airbag", title, album, dur, nil)
		if !found || amFixIDs(got) != "1772584768" {
			t.Errorf("%s:应只留现场专辑那条,得到 %q found=%v", title, amFixIDs(got), found)
		}
	}
	// 本地不知道专辑:认不出同一录音,照旧按分数挑,录音室版排第一。
	if got, found := applemusicPickCandidates(songs, "Airbag", "Intoxicarme", "", dur, nil); found || len(got) == 0 || got[0].ID != "1586878475" {
		t.Errorf("没有本地专辑时照旧挑: %q found=%v", amFixIDs(got), found)
	}
	// 本地专辑认不出版本词时(换成不带括号的写法),只靠同一录音这一条也挡住录音室版。
	plainAlbum := append([]applemusicSong(nil), songs...)
	for i := range plainAlbum {
		if plainAlbum[i].ID == "1772584768" {
			plainAlbum[i].Attributes.Name, plainAlbum[i].Attributes.AlbumName = "Intoxicarme", "Airbag Estadio Velez"
		}
	}
	if old := applemusicRankCandidates(plainAlbum, "Airbag", "Intoxicarme", "Airbag Estadio Velez", dur); len(old) == 0 || old[0].ID != "1586878475" {
		t.Errorf("用例前提:只按分数挑时录音室版排第一,得到 %q", amFixIDs(old))
	}
	if got, found := applemusicPickCandidates(plainAlbum, "Airbag", "Intoxicarme", "Airbag Estadio Velez", dur, nil); !found || amFixIDs(got) != "1772584768" {
		t.Errorf("版本词认不出时同一录音照样只留现场那条: %q found=%v", amFixIDs(got), found)
	}
}

// 第 1 条,真实搜索结果:Yiruma《River Flows In You》(《SOLO》,210.56 秒)。cn 区那条就在、没词(钢琴曲):交空、found 为真,
// 不拿演唱版(220.5 秒)顶上,也不再去补搜英文 / jp 区。
func TestApplemusicSameRecordingYirumaPiano(t *testing.T) {
	for _, name := range []string{"search-yiruma.json", "search-yiruma-engb.json"} {
		got, found := applemusicPickCandidates(amFixSongs(t, name), "Yiruma", "River Flows In You", "SOLO", 210.562, nil)
		if !found || len(got) != 0 {
			t.Errorf("%s:同一录音没词应交空,得到 %q found=%v", name, amFixIDs(got), found)
		}
	}
	if old := applemusicRankCandidates(amFixSongs(t, "search-yiruma-engb.json"), "Yiruma", "River Flows In You", "SOLO", 210.562); len(old) == 0 {
		t.Error("用例前提:只按分数挑时演唱版能过闸")
	}
}

// 同一录音的认法:跟同一录音 ISRC 相同的、时长 1% 内的(挂在合辑下)照样留;在播那条目录 id 本身算同一录音,有了它时
// 搜索结果里没有同一录音也只在 ISRC 相同或时长 1% 内的里挑;时长差 1% 以外的不留。
func TestApplemusicPickCandidatesSameRecordingSet(t *testing.T) {
	orig := amTestSong("orig", "Song", "Singer", "Album", 200000, false)
	orig.Attributes.Isrc = "USAAA2600001"
	comp := amTestSong("comp", "Song", "Singer", "Hits 2026", 205000, true)
	comp.Attributes.Isrc = "usaaa2600001"
	near := amTestSong("near", "Song", "Singer", "Chill Mix", 201000, true)
	live := amTestSong("live", "Song", "Singer", "Live at X", 212000, true)
	got, found := applemusicPickCandidates([]applemusicSong{live, comp, near, orig}, "Singer", "Song", "Album", 200, nil)
	if !found || amFixIDs(got) != "near,comp,orig" {
		t.Errorf("同一录音组应是 near,comp,orig(有时间轴、时长近的在前),得到 %q found=%v", amFixIDs(got), found)
	}
	// 专辑对得上但时长差过 1%:不算同一录音,照旧挑。
	if got, found := applemusicPickCandidates([]applemusicSong{amTestSong("x", "Song", "Singer", "Album", 210000, true)}, "Singer", "Song", "Album", 200, nil); found || amFixIDs(got) != "x" {
		t.Errorf("时长差 5%% 不算同一录音: %q found=%v", amFixIDs(got), found)
	}
	// 专辑不同、或者歌名不同的,时长再近也不算认出同一录音(found 为假,照旧按分数挑)。
	if got, found := applemusicPickCandidates([]applemusicSong{amTestSong("o", "Song", "Singer", "Other", 200500, true)}, "Singer", "Song", "Album", 200, nil); found || amFixIDs(got) != "o" {
		t.Errorf("专辑对不上不算同一录音: %q found=%v", amFixIDs(got), found)
	}
	otherTitle := amTestSong("t", "Another Song", "Singer", "Album", 200000, false)
	otherTitle.Attributes.HasLyrics = false
	if got, found := applemusicPickCandidates([]applemusicSong{otherTitle, live}, "Singer", "Song", "Album", 200, nil); found || amFixIDs(got) != "live" {
		t.Errorf("歌名对不上不算同一录音: %q found=%v", amFixIDs(got), found)
	}
	// 在播那条(没词):搜索结果里同一 ISRC 的合辑条目留,别的录音不留。
	playing := amTestSong("p", "Song", "Singer", "Album", 200000, false)
	playing.Attributes.HasLyrics = false
	playing.Attributes.Isrc = "USAAA2600001"
	if got, found := applemusicPickCandidates([]applemusicSong{live, comp}, "Singer", "Song", "", 0, &playing); found || amFixIDs(got) != "comp" {
		t.Errorf("有在播那条时只留同一录音: %q found=%v", amFixIDs(got), found)
	}
	// 搜索结果里就有在播那个 id:found。
	if _, found := applemusicPickCandidates([]applemusicSong{playing, live}, "Singer", "Song", "", 0, &playing); !found {
		t.Error("搜索结果里有在播那个 id 应算认出同一录音")
	}
}

// 第 1 条,整条路:Airbag 现场版只取现场专辑那条(只有纯文本,交 plainOnly),录音室版一次都不取;Yiruma 按目录 id 直取到在播那条
// 没词,名字检索认出同一录音后交空,不取词、不补搜。
func TestApplemusicResolvePrefersSameRecording(t *testing.T) {
	t.Run("Airbag", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 200, amFixTestdata(t, "search-airbag-stripped.json"))
			case strings.HasSuffix(r.URL.Path, "/songs/1772584768/syllable-lyrics"):
				amFixWrite(w, 200, amTestLyricsBody(amTestUntimedTTML))
			case strings.Contains(r.URL.Path, "/songs/1586878475/"):
				amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
			default:
				amFixWrite(w, 404, "")
			}
		})
		r := resolveApplemusicLyric(qqRoundCtx(), "Airbag", "Intoxicarme (En Vivo)", "Airbag (En Vivo, Estadio Vélez)", 196.3, "", "")
		if !r.plainOnly || r.songID != "1772584768" {
			t.Errorf("应交现场版的纯文本: plainOnly=%v id=%q", r.plainOnly, r.songID)
		}
		if n := f.count("/songs/1586878475/"); n != 0 {
			t.Errorf("录音室版不该取词,取了 %d 次", n)
		}
	})
	t.Run("在播那条没词、搜索里没有它", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		playing := amTestSong("p", "Song", "Singer", "Album", 200000, false)
		playing.Attributes.HasLyrics = false
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.URL.Path == "/v1/catalog/cn/songs/p":
				b, _ := json.Marshal(map[string][]applemusicSong{"data": {playing}})
				amFixWrite(w, 200, string(b))
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 200, amTestSearchBody(amTestSong("live", "Song", "Singer", "Live at X", 210000, true)))
			case strings.HasSuffix(r.URL.Path, "lyrics"):
				amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
			default:
				amFixWrite(w, 404, "")
			}
		})
		if r := resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "", 200, "p", ""); !r.empty() || f.count("lyrics") != 0 {
			t.Errorf("在播那条没词时不拿另一次录音: %q 取词 %d 次", r.album, f.count("lyrics"))
		}
	})
	t.Run("Yiruma", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		songs := amFixSongs(t, "search-yiruma.json")
		var solo applemusicSong
		for _, s := range songs {
			if s.ID == "1576663116" {
				solo = s
			}
		}
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.URL.Path == "/v1/catalog/cn/songs/1576663116":
				b, _ := json.Marshal(map[string][]applemusicSong{"data": {solo}})
				amFixWrite(w, 200, string(b))
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 200, amFixTestdata(t, "search-yiruma.json"))
			case strings.HasSuffix(r.URL.Path, "lyrics"):
				amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
			default:
				amFixWrite(w, 404, "")
			}
		})
		r := resolveApplemusicLyric(qqRoundCtx(), "Yiruma", "River Flows In You", "SOLO", 210.6, "1576663116", "")
		if !r.empty() {
			t.Errorf("同一录音没词应交空: %+v", r.title)
		}
		if n := f.count("lyrics"); n != 0 {
			t.Errorf("不该取词,取了 %d 次", n)
		}
		if n := f.count("/search"); n != 1 {
			t.Errorf("认出同一录音后不补搜,搜了 %d 次", n)
		}
	})
}

// 第 2 条:缓存键带「时长知不知道」;不知道时长问到的 250 秒那份,不交给按 200 秒问的那一轮。同一位时长抖动 2 秒内命中。
func TestApplemusicCacheKeyDurationKnown(t *testing.T) {
	withApplemusicCreds(t, "cn")
	withEmptyApplemusicCache(t)
	resetAppleLocalIndex(t, t.TempDir())
	f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
			amFixWrite(w, 200, amTestSearchBody(amTestSong("1", "Song", "Singer", "Album", 250000, true)))
		case strings.HasSuffix(r.URL.Path, "/syllable-lyrics"):
			amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
		default:
			amFixWrite(w, 404, "")
		}
	})
	ctx := qqRoundCtx()
	if r := applemusicLyric(ctx, "Singer", "Song", "Album", 0, "", ""); r.empty() {
		t.Fatal("不知道时长时应收下 250 秒那条")
	}
	if r := applemusicLyric(ctx, "Singer", "Song", "Album", 200, "", ""); !r.empty() {
		t.Error("按 200 秒问不该用不知道时长时的那份(差 20%)")
	}
	if applemusicCacheKey("a", "t", "al", "", "", 0) == applemusicCacheKey("a", "t", "al", "", "", 200) {
		t.Error("缓存键要分时长知不知道")
	}
	searches := f.count("/search")
	if r := applemusicLyric(ctx, "Singer", "Song", "Album", 248.5, "", ""); r.empty() || f.count("/search") != searches+1 {
		t.Errorf("248.5 秒是新的一问(查无缓存记的是 200 秒),应重新搜并取到: empty=%v", r.empty())
	}
	searches = f.count("/search")
	if r := applemusicLyric(ctx, "Singer", "Song", "Album", 250, "", ""); r.empty() || f.count("/search") != searches {
		t.Error("时长抖动 2 秒内该命中缓存")
	}
	if r := applemusicLyric(ctx, "Singer", "Song", "Album", 200, "", ""); !r.empty() {
		t.Error("同一位时长、秒数差得多(248.5 对 200):不该命中那份")
	}
}

// 第 3 条:请求都问成了、没拿到词的结论缓存 30 分钟(同一位时长、抖动内);搜索没问成不缓存;过期重问。
func TestApplemusicNoneCache(t *testing.T) {
	withApplemusicCreds(t, "cn")
	withEmptyApplemusicCache(t)
	resetAppleLocalIndex(t, t.TempDir())
	down := false
	f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case down:
			amFixWrite(w, 503, "")
		case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"), strings.HasSuffix(r.URL.Path, "/v1/catalog/jp/search"):
			amFixWrite(w, 200, amFixTestdata(t, "search-none.json"))
		case strings.HasPrefix(r.URL.Path, "/v1/storefronts/"):
			amFixWrite(w, 200, `{"data":[{"attributes":{"defaultLanguageTag":"zh-Hans-CN","supportedLanguageTags":["zh-Hans-CN","en-GB"]}}]}`)
		default:
			amFixWrite(w, 404, "")
		}
	})
	ask := func(dur float64) applemusicResult {
		return applemusicLyric(qqRoundCtx(), "Lyrimuse测试", "这首歌不存在 zq7x", "", dur, "", "")
	}
	ask(200)
	first := f.total()
	if first == 0 {
		t.Fatal("第一次应发请求")
	}
	ask(200)
	ask(201.5)
	if f.total() != first {
		t.Errorf("30 分钟内同一问、抖动内不该再发,多发了 %d 个", f.total()-first)
	}
	ask(230)
	if f.total() == first {
		t.Error("同一位时长、秒数差得多时应重问")
	}
	first = f.total()
	ask(0)
	if f.total() == first {
		t.Error("不知道时长是另一问,应重问")
	}
	applemusicNoneCache.reset()
	down = true
	before := f.total()
	ask(300)
	down = false
	ask(300)
	if f.total() == before {
		t.Error("搜索没问成那次不该进查无缓存")
	}
	if n := applemusicNoneCache.len(); n == 0 {
		t.Error("问成了的那次应进查无缓存")
	}
}

// 第 4 条:歌手为空(含只有空白)不按名字搜;没有目录 id、ISRC 时一个请求都不发;有 ISRC 照样直取。
func TestApplemusicEmptyArtist(t *testing.T) {
	withApplemusicCreds(t, "cn")
	f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case amTestIsISRCLookup(r, "USAT21206701"):
			amFixWrite(w, 200, amTestISRCBody(amTestSong("i", "Song", "Singer", "Album", 200000, true)))
		case strings.HasSuffix(r.URL.Path, "/syllable-lyrics"):
			amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
		default:
			amFixWrite(w, 200, amTestSearchBody(amTestSong("n", "Song", "Singer", "Album", 200000, true)))
		}
	})
	withAMFixDevTokenState(t)
	applemusicDevTokenMu.Lock()
	applemusicDevToken = ""
	applemusicDevTokenMu.Unlock()
	savedTok, err := os.ReadFile(applemusicDevTokenPath())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(applemusicDevTokenPath()); err != nil {
		t.Fatal(err)
	}
	if r := resolveApplemusicLyric(qqRoundCtx(), "", "Song", "Album", 200, "", ""); !r.empty() || f.total() != 0 {
		t.Errorf("什么都不问时连 developer token 也不去抓,发了 %d 个", f.total())
	}
	if err := os.WriteFile(applemusicDevTokenPath(), savedTok, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, artist := range []string{"", "  "} {
		if r := resolveApplemusicLyric(qqRoundCtx(), artist, "Song", "Album", 200, "", ""); !r.empty() || f.total() != 0 {
			t.Errorf("歌手 %q、没有目录 id 和 ISRC:不该发请求,发了 %d 个", artist, f.total())
		}
	}
	if r := resolveApplemusicLyric(qqRoundCtx(), "", "Song", "Album", 200, "", "USAT21206701"); r.empty() || f.count("/search") != 0 {
		t.Errorf("有 ISRC 照直取、不按名字搜: empty=%v searches=%d", r.empty(), f.count("/search"))
	}
}

// 第 5 条:一轮里某个请求在两台主机上都是传输层失败,剩下的(ISRC、名字检索、补搜)不再拨;下一轮重来;5xx 不算断网。
func TestApplemusicOfflineStopsRound(t *testing.T) {
	withApplemusicCreds(t, "cn")
	f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) { ytmDrop(w) })
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	resolveApplemusicLyric(ctx, "Singer", "Song", "Album", 200, "123", "USAT21206701")
	if n := f.total(); n != len(applemusicSearchBases) {
		t.Errorf("目录 id 那一问两台主机都断开后应停,发了 %d 个: %v", n, f.hits)
	}
	if sub.complete(ctx) {
		t.Error("断网那一轮算没问成")
	}
	resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
	if n := f.total(); n != 2*len(applemusicSearchBases) {
		t.Errorf("下一轮重来,累计应 %d 个,实际 %d", 2*len(applemusicSearchBases), n)
	}

	f2 := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.Host, "amp-api.") {
			ytmDrop(w)
			return
		}
		amFixWrite(w, 502, "")
	})
	resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "123", "")
	if f2.count("/search") == 0 {
		t.Error("一台主机断开、另一台答了 502 不算断网,名字检索照发")
	}
}

// 第 6 条:曲库接口被拒。票核过能用时不重抓网页、直接报 applemusic_rejected;451 不核票;核票被拒才重抓,重抓不到报拿不到票;
// 被拒的结论不缓存;正常答了清掉;连着被拒的地址停发;取词 451 同样报。
func TestApplemusicRejectedReportsFailure(t *testing.T) {
	p := appleMusicProvider{}
	t.Run("搜索 403、票能用", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		withEmptyApplemusicCache(t)
		resetAppleLocalIndex(t, t.TempDir())
		withAMFixDevTokenState(t)
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 403, "")
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/us/search"):
				amFixWrite(w, 200, amTestSearchBody())
			default:
				amFixWrite(w, 404, "")
			}
		})
		r := applemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
		if !r.empty() || applemusicLastFailureReasonNow() != lyricFailureReasonAppleMusicRejected {
			t.Fatalf("应报 applemusic_rejected,实际 %q", applemusicLastFailureReasonNow())
		}
		if p.DiagnosedFailure() != lyricFailureReasonAppleMusicRejected || p.QueryIndependentFailure() != lyricFailureReasonAppleMusicRejected {
			t.Error("手动搜索和补查轮都该看到 applemusic_rejected")
		}
		if n := f.count("/us/browse"); n != 0 {
			t.Errorf("票能用时不该重抓网页,抓了 %d 次", n)
		}
		if applemusicCachedDevToken() == "" && applemusicLoadDevTokenFile() == "" {
			t.Error("票能用时不该清票")
		}
		if applemusicNoneCache.len() != 0 {
			t.Error("被拒的结论不进查无缓存")
		}
	})
	t.Run("搜索 451:不核票", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search") {
				amFixWrite(w, 451, "")
				return
			}
			amFixWrite(w, 404, "")
		})
		resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
		if applemusicLastFailureReasonNow() != lyricFailureReasonAppleMusicRejected || f.count("/us/search") != 0 {
			t.Errorf("451 直接报被拒、不核票: %q 核票 %d 次", applemusicLastFailureReasonNow(), f.count("/us/search"))
		}
	})
	t.Run("搜索 401、票也被拒、重抓不到", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		withAMFixDevTokenState(t)
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.Contains(r.URL.Path, "/search") {
				amFixWrite(w, 401, "")
				return
			}
			amFixWrite(w, 404, "")
		})
		resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
		if applemusicLastFailureReasonNow() != lyricFailureReasonAppleMusicNoDevToken {
			t.Errorf("票被拒、重抓不到应报拿不到票,实际 %q", applemusicLastFailureReasonNow())
		}
		if f.count("/us/browse") != 1 {
			t.Errorf("票被拒才去重抓,抓了 %d 次", f.count("/us/browse"))
		}
	})
	t.Run("正常答了清掉", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		applemusicSetLastFailureReason(lyricFailureReasonAppleMusicRejected)
		withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search") {
				amFixWrite(w, 200, amFixTestdata(t, "search-none.json"))
				return
			}
			amFixWrite(w, 404, "")
		})
		resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
		if r := applemusicLastFailureReasonNow(); r != "" {
			t.Errorf("搜索正常答了应清掉,还剩 %q", r)
		}
	})
	t.Run("连着被拒的地址停发", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search") {
				amFixWrite(w, 451, "")
				return
			}
			amFixWrite(w, 404, "")
		})
		for i := 0; i < endpointTripAfter+2; i++ {
			resolveApplemusicLyric(qqRoundCtx(), "Singer", fmt.Sprintf("Song %d", i), "Album", 200, "", "")
		}
		if n := f.count("amp-api.music.apple.com /v1/catalog/cn/search"); n != endpointTripAfter {
			t.Errorf("连着被拒 %d 次后该停发,发了 %d 次", endpointTripAfter, n)
		}
	})
	t.Run("取词 451 后别的组也不再试", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case amTestIsISRCLookup(r, "USAT21206701"):
				amFixWrite(w, 200, amTestISRCBody(amTestSong("i", "Song", "Singer", "Album", 200000, true)))
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 200, amTestSearchBody(amTestSong("n", "Song", "Singer", "Album", 200500, true)))
			case strings.HasSuffix(r.URL.Path, "lyrics"):
				amFixWrite(w, 451, "")
			default:
				amFixWrite(w, 404, "")
			}
		})
		resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "USAT21206701")
		if n := f.count("/songs/n/"); n != 0 {
			t.Errorf("ISRC 那组取词被拒后名字检索那组不再取词,取了 %d 次", n)
		}
	})
	t.Run("取词正常答了清掉拒绝计数", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		status := 451
		withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "lyrics") {
				amFixWrite(w, status, "")
				return
			}
			amFixWrite(w, 404, "")
		})
		lyricRejects := func() int {
			g := sharedHostGuard()
			g.mu.Lock()
			defer g.mu.Unlock()
			n := 0
			for key, h := range g.health {
				if strings.Contains(key, "syllable-lyrics") {
					n += h.rejects
				}
			}
			return n
		}
		fetch := func() error {
			_, err := applemusicFetchTTML(qqRoundCtx(), "cn", "1", "syllable-lyrics", "test-dev-token", "test-user-token")
			return err
		}
		if err := fetch(); err == nil || lyricRejects() != 1 {
			t.Fatalf("451 记一次拒绝:err=%v 计数 %d", err, lyricRejects())
		}
		status = 404
		if err := fetch(); err != nil {
			t.Fatal(err)
		}
		if n := lyricRejects(); n != 0 || applemusicLastFailureReasonNow() != "" {
			t.Errorf("取词正常答了该清掉拒绝计数和失败原因:计数 %d 原因 %q", n, applemusicLastFailureReasonNow())
		}
	})
	t.Run("取词 451", func(t *testing.T) {
		withApplemusicCreds(t, "cn")
		f := withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
				amFixWrite(w, 200, amTestSearchBody(amTestSong("1", "Song", "Singer", "Album", 200000, true), amTestSong("2", "Song", "Singer", "Album", 200500, true)))
			case strings.HasSuffix(r.URL.Path, "lyrics"):
				amFixWrite(w, 451, "")
			default:
				amFixWrite(w, 404, "")
			}
		})
		resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
		if applemusicLastFailureReasonNow() != lyricFailureReasonAppleMusicRejected {
			t.Errorf("取词 451 应报被拒,实际 %q", applemusicLastFailureReasonNow())
		}
		if f.count("/songs/2/") != 0 {
			t.Error("取词被拒后别的候选不再试")
		}
	})
}

// 第 6 条:搜索答了 200 却没有 results 或解不开,报 applemusic_endpoint_changed(补查轮照问,手动搜索显示);查无的真实形状
// ({"results":{}})不报;之后正常答了清掉。
func TestApplemusicEndpointChanged(t *testing.T) {
	p := appleMusicProvider{}
	for _, body := range []string{`{"meta":{}}`, `<html>`, `{"results":null}`} {
		withApplemusicCreds(t, "cn")
		body := body
		withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "/search") {
				amFixWrite(w, 200, body)
				return
			}
			amFixWrite(w, 404, "")
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveApplemusicLyric(ctx, "Singer", "Song", "Album", 200, "", "")
		if applemusicLastFailureReasonNow() != lyricFailureReasonAppleMusicEndpointChanged || sub.complete(ctx) {
			t.Errorf("%s:应报 endpoint_changed 且算没问成,实际 %q", body, applemusicLastFailureReasonNow())
		}
		if p.QueryIndependentFailure() != "" || p.DiagnosedFailure() != lyricFailureReasonAppleMusicEndpointChanged {
			t.Errorf("%s:补查轮照问、手动搜索显示", body)
		}
	}
	withApplemusicCreds(t, "cn")
	applemusicSetLastFailureReason(lyricFailureReasonAppleMusicEndpointChanged)
	withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/search") {
			amFixWrite(w, 200, amFixTestdata(t, "search-none.json"))
			return
		}
		amFixWrite(w, 404, "")
	})
	resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "", "")
	if r := applemusicLastFailureReasonNow(); r != "" {
		t.Errorf("查无是正常应答,应清掉,还剩 %q", r)
	}
	if (appleMusicProvider{}).DiagnosedFailure() != "" {
		t.Error("没有原因时不报")
	}
	applemusicSetLastFailureReason(lyricFailureReasonAppleMusicNotConnected)
	if (appleMusicProvider{}).DiagnosedFailure() != "" {
		t.Error("没连账号另有提示,DiagnosedFailure 不报")
	}
}

// 第 9 条:歌手只差写法(中英连写、分隔符)的算歌手对得上,分数跟写法一样的相同,不走三角压分。
func TestApplemusicCandidateScoreArtistNameForm(t *testing.T) {
	direct := applemusicCandidateScore(amTestSong("1", "光年之外", "邓紫棋", "光年之外", 235000, true), "邓紫棋", "光年之外", "Other", 235)
	form := applemusicCandidateScore(amTestSong("1", "光年之外", "G.E.M.邓紫棋", "光年之外", 235000, true), "邓紫棋", "光年之外", "Other", 235)
	if direct < 100 || form != direct {
		t.Errorf("只差写法应等同歌手对得上: %d vs %d", form, direct)
	}
	if s := applemusicCandidateScore(amTestSong("1", "光年之外", "Someone Else", "光年之外", 235000, true), "邓紫棋", "光年之外", "Other", 235); s >= 0 {
		t.Errorf("歌手对不上、三角也不过应淘汰,得到 %d", s)
	}
}

// S1:西语 / 葡语的现场、土耳其语 / 德语与西葡语的原声认成版本限定词;组曲、演唱版不收。检索词不再去掉它们,检索闸、打分层照扣。
func TestVersionTagsForeignLiveAndAcoustic(t *testing.T) {
	for in, want := range map[string]string{
		"Intoxicarme (En Vivo)":                      "live",
		"Conselho (Ao Vivo)":                         "live",
		"Tubarões (Ao Vivo Em Uberlândia)":           "live",
		"Yok Başka Hayalim (Bahçeden Akustik)":       "acoustic",
		"Amor (Acústico)":                            "acoustic",
		"Amor (Acustico)":                            "acoustic",
		"Bawo Vula (feat. Reed) [Medley]":            "",
		"在妳身上流动的河(演唱版)":                              "",
		"River Flows In You (Vocal. Ruvin)":          "",
		"Vivo Por Ella":                              "",
		"Vivo (Remastered)":                          "",
		"Envivo (Original)":                          "",
		"Akustikgitarre (Instrumental)":              "instrumental",
		"Greatdayndamornin'/Booty (Medley)":          "",
		"No Se Va (En Vivo)":                         "live",
		"A Galera Do Chapéu (Ao Vivo)":               "live",
		"Quando Estou (Ao Vivo Espaço Das Americas)": "live",
	} {
		got := strings.Join(sortedKeys(titleVersionTags(in)), ",")
		if got != want {
			t.Errorf("%s:限定词 %q,期望 %q", in, got, want)
		}
	}
	if v := searchTitleVariants("Intoxicarme (En Vivo)"); v[0] != "Intoxicarme (En Vivo)" {
		t.Errorf("带现场限定词时原样标题先搜: %v", v)
	}
	// 真实数据:Airbag 现场版对录音室版那条,检索闸拒;对现场专辑那条不拒;「(Live)」跟「(En Vivo)」是同一个版本声明。
	songs := amFixSongs(t, "search-airbag-stripped.json")
	for _, s := range songs {
		rej := versionTagsRejected("", "Intoxicarme (En Vivo)", "Airbag (En Vivo, Estadio Vélez)", 196.3, "", s.Attributes.Name, s.Attributes.AlbumName, float64(s.Attributes.DurationInMillis)/1000)
		if rej != (s.ID == "1586878475") {
			t.Errorf("%s %s:检索闸 %v", s.ID, s.Attributes.Name, rej)
		}
	}
	if versionTagsMismatch("Song (En Vivo)", "", "Song (Live)", "") {
		t.Error("(En Vivo) 和 (Live) 是同一个版本声明")
	}
	if !versionTagsMismatch("Yok Başka Hayalim (Bahçeden Akustik)", "Konuk: Baha (Bahçeden Akustik) - EP", "Yok Başka Hayalim", "Yok Başka Hayalim - Single") {
		t.Error("原声版对录音室单曲应判版本不符")
	}
	if s := applemusicCandidateScore(amTestSong("x", "Yok Başka Hayalim", "Tan Taşçı & Baha", "Yok Başka Hayalim - Single", 311600, true),
		"Tan Taşçı & Baha", "Yok Başka Hayalim (Bahçeden Akustik)", "Konuk: Baha (Bahçeden Akustik) - EP", 290); s >= 0 {
		t.Errorf("Apple 那条录音室单曲应被检索闸拒,得到 %d", s)
	}
}

// S4:按 ISRC 补取只拿本地这一录音的 ISRC:专辑对得上,或两边时长都知道、差 1% 以内。Airbag 现场版配上的录音室版(专辑不同、
// 差 7.3%)不拿;本地时长未知时只看专辑。
func TestISRCRetryPlanNeedsLocalRecording(t *testing.T) {
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsSources = map[string]bool{"applemusic": true, "deezer": true}
	studio := scoredLyricCandidateResult{Source: "applemusic", Score: 331, ISRC: "ARF472100134", SourceReportedDurationSecs: 181.875, Album: "Al Parecer Todo Ha Sido una Trampa", Lyrics: "[00:01.00]a"}
	const liveAlbum = "Airbag (En Vivo, Estadio Vélez)"
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{studio}, liveAlbum, 196.254); isrc != "" {
		t.Errorf("另一次录音的 ISRC 不该拿去问,得到 %q", isrc)
	}
	sameAlbum := studio
	sameAlbum.Album = liveAlbum
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{sameAlbum}, liveAlbum, 196.254); isrc == "" {
		t.Error("专辑对得上、12% 内应拿")
	}
	near := studio
	near.SourceReportedDurationSecs = 195.5
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{near}, liveAlbum, 196.254); isrc == "" {
		t.Error("时长 1% 内应拿")
	}
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{near}, liveAlbum, 0); isrc != "" {
		t.Error("本地时长未知、专辑对不上不拿")
	}
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{sameAlbum}, liveAlbum, 0); isrc == "" {
		t.Error("本地时长未知、专辑对得上应拿")
	}
	if got := trustedRecordingISRC(context.Background(), "nobody", "nothing", liveAlbum, 196.254, []scoredLyricCandidateResult{studio}); got != "" {
		t.Errorf("原产地曲名同样不拿另一次录音的 ISRC: %q", got)
	}
	if got := trustedRecordingISRC(context.Background(), "nobody", "nothing", liveAlbum, 196.254, []scoredLyricCandidateResult{sameAlbum}); got == "" {
		t.Error("原产地曲名:专辑对得上的照拿")
	}
	far := sameAlbum
	far.SourceReportedDurationSecs = 240
	if isrc, _ := isrcRetryPlan(context.Background(), []scoredLyricCandidateResult{far}, liveAlbum, 196.254); isrc != "" {
		t.Error("专辑对得上、时长差过 12% 照样不拿")
	}
}

// 第 3 条的没问成:补搜那次没问成、拿不到 developer token 时都不进查无缓存。
func TestApplemusicNoneCacheSkipsIncompleteRounds(t *testing.T) {
	withApplemusicCreds(t, "cn")
	withEmptyApplemusicCache(t)
	resetAppleLocalIndex(t, t.TempDir())
	withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/v1/catalog/cn/search"):
			amFixWrite(w, 200, amFixTestdata(t, "search-none.json"))
		case strings.HasSuffix(r.URL.Path, "/v1/catalog/jp/search"):
			amFixWrite(w, 503, "")
		default:
			amFixWrite(w, 404, "")
		}
	})
	applemusicLyric(qqRoundCtx(), "某歌手", "某首歌", "", 200, "", "")
	if n := applemusicNoneCache.len(); n != 0 {
		t.Errorf("jp 区补搜没问成,不该进查无缓存: %d", n)
	}
	withAMFixDevTokenState(t)
	applemusicDevTokenMu.Lock()
	applemusicDevToken = ""
	applemusicDevTokenMu.Unlock()
	if err := os.Remove(applemusicDevTokenPath()); err != nil {
		t.Fatal(err)
	}
	applemusicDevTokenFetchMu.Lock()
	applemusicDevTokenFailedAt = time.Now()
	applemusicDevTokenFetchMu.Unlock()
	applemusicLyric(qqRoundCtx(), "某歌手", "另一首", "", 200, "", "")
	if n := applemusicNoneCache.len(); n != 0 {
		t.Errorf("拿不到 developer token,不该进查无缓存: %d", n)
	}
}

// 取词正常答了只清账号、令牌那几种原因,搜索接口变了(applemusic_endpoint_changed)留着:按目录 id 取到词不说明搜索好了。
func TestApplemusicLyricsSuccessKeepsSearchReason(t *testing.T) {
	withApplemusicCreds(t, "cn")
	withAMFixFake(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/v1/catalog/cn/songs/77":
			b, _ := json.Marshal(map[string][]applemusicSong{"data": {amTestSong("77", "Song", "Singer", "Album", 200000, true)}})
			amFixWrite(w, 200, string(b))
		case strings.HasSuffix(r.URL.Path, "/syllable-lyrics"):
			amFixWrite(w, 200, amTestLyricsBody(amTestLineTTML))
		default:
			amFixWrite(w, 404, "")
		}
	})
	applemusicSetLastFailureReason(lyricFailureReasonAppleMusicEndpointChanged)
	if r := resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "77", ""); r.empty() {
		t.Fatal("按目录 id 应取到")
	}
	if got := applemusicLastFailureReasonNow(); got != lyricFailureReasonAppleMusicEndpointChanged {
		t.Errorf("取词正常答了不该清掉搜索的原因,剩 %q", got)
	}
	applemusicSetLastFailureReason(lyricFailureReasonAppleMusicTokenRejected)
	resolveApplemusicLyric(qqRoundCtx(), "Singer", "Song", "Album", 200, "77", "")
	if got := applemusicLastFailureReasonNow(); got != "" {
		t.Errorf("取词正常答了应清掉令牌被拒,剩 %q", got)
	}
}
