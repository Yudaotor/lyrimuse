package main

import (
	"io"
	"net/http"
	"os"
	"testing"
)

// ytmTestdata:testdata/ytmusic 下裁过的真实应答(只留 contents 和引擎读的字段)。
func ytmTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile("testdata/ytmusic/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// resetYtmusicCaches:换上空的进程内缓存,用完换回。
func resetYtmusicCaches(t *testing.T) {
	t.Helper()
	ytmusicMu.Lock()
	saved := ytmusicCache
	ytmusicCache = newLyricResultCache[ytmusicResult]()
	ytmusicMu.Unlock()
	t.Cleanup(func() {
		ytmusicMu.Lock()
		ytmusicCache = saved
		ytmusicMu.Unlock()
	})
}

// 真实搜索结果(Kylie Minogue《Love at First Sight》):《Fever》3:59、《Kylie》3:12 两条录音,后两条是翻唱。
func ytmKylieItems(t *testing.T) []ytmusicParsedSearchItem {
	t.Helper()
	var out []ytmusicParsedSearchItem
	for _, it := range ytmusicExtractSearchItems([]byte(ytmTestdata(t, "search-kylie.json"))) {
		if p, ok := ytmusicParseSearchItem(it); ok {
			out = append(out, p)
		}
	}
	if len(out) != 4 || out[0].durationSecs != 239 || out[1].durationSecs != 192 {
		t.Fatalf("样本解析不对: %+v", out)
	}
	return out
}

// 每一条都过自报时长闸(差值 / 较长那个 ≤12%),第一条过了歌名、歌手、版本闸的也不例外;哪边不知道时长都不下结论。
func TestYtmusicPickSearchItemDurationGate(t *testing.T) {
	items := ytmKylieItems(t)
	const artist, title = "Kylie Minogue", "Love at First Sight"
	if got, ok := ytmusicPickSearchItem(items, artist, title, "", 191.6); !ok || got.videoID != "MShcRxo2lNU" {
		t.Errorf("本地 191.6 秒:该挑《Kylie》3:12 那条: %+v", got)
	}
	if got, ok := ytmusicPickSearchItem(items[:1], artist, title, "", 191.6); ok {
		t.Errorf("只有《Fever》3:59(差 19.8%%)那一条时不该挑: %+v", got)
	}
	if got, ok := ytmusicPickSearchItem(items, artist, title, "", 239); !ok || got.videoID != "zv9CG6QL1uM" {
		t.Errorf("本地 239 秒:该挑《Fever》那条: %+v", got)
	}
	if got, ok := ytmusicPickSearchItem(items, artist, title, "", 0); !ok || got.videoID != "zv9CG6QL1uM" {
		t.Errorf("本地时长未知:取第一条过闸的: %+v", got)
	}
	one := func(secs float64) []ytmusicParsedSearchItem {
		return []ytmusicParsedSearchItem{{videoID: "v", title: "Purple Rain", artist: "Prince", durationSecs: secs, isATV: true}}
	}
	for _, c := range []struct {
		local, source float64
		want          bool
	}{
		{87, 522, false}, {200, 250, false}, {200, 228, false}, {200, 226, true}, {226, 200, true}, {200, 0, true}, {0, 522, true},
	} {
		if _, ok := ytmusicPickSearchItem(one(c.source), "Prince", "Purple Rain", "", c.local); ok != c.want {
			t.Errorf("本地 %v 秒、候选 %v 秒: 挑中=%v,该是 %v", c.local, c.source, ok, c.want)
		}
	}
	// 第一条超了、后面那条也超了:一条都不挑(原来留着第一条)。
	two := []ytmusicParsedSearchItem{one(300)[0], one(340)[0]}
	if got, ok := ytmusicPickSearchItem(two, "Prince", "Purple Rain", "", 200); ok {
		t.Errorf("两条都对不上时长,不该挑: %+v", got)
	}
	// 两条都过闸、第一条更近:留第一条,后面那条跟它的时长差比。
	near := []ytmusicParsedSearchItem{one(205)[0], one(215)[0]}
	near[1].videoID = "v2"
	if got, ok := ytmusicPickSearchItem(near, "Prince", "Purple Rain", "", 200); !ok || got.videoID != "v" {
		t.Errorf("该留时长更近的第一条: %+v", got)
	}
	// 第一条超了、第二条对得上:挑第二条,不因为第一条先占位而比它。
	two = []ytmusicParsedSearchItem{one(300)[0], one(205)[0]}
	two[1].videoID = "v2"
	two[1].isATV = false
	if got, ok := ytmusicPickSearchItem(two, "Prince", "Purple Rain", "", 200); !ok || got.videoID != "v2" {
		t.Errorf("该挑时长对得上的那条(哪怕它不是音轨版本): %+v", got)
	}
}

// ytmKylieFake:搜索回真实的 Kylie 结果,next 回真实的歌词页入口,Android 取词回 LyricFind 的逐行。
func ytmKylieFake(t *testing.T) func() []ytmusicFakeReq {
	search, next, timed := ytmTestdata(t, "search-kylie.json"), ytmTestdata(t, "next-kylie-lyricfind.json"), ytmTestdata(t, "browse-android-lyricfind.json")
	return withYtmusicFake(t, func(w http.ResponseWriter, req ytmusicFakeReq) {
		switch {
		case req.target == ytmSearchURL:
			_, _ = io.WriteString(w, search)
		case req.target == ytmNextURL:
			_, _ = io.WriteString(w, next)
		case req.target == ytmBrowseURL && req.clientName == ytmusicMobileClientName:
			_, _ = io.WriteString(w, timed)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	})
}

// 缓存键分本地时长知不知道:不知道时长挑中的那份不给知道时长的那一轮用,反过来也一样;时长读数抖动 2 秒以内命中,再远重挑。
func TestYtmusicCacheKeyDurationKnown(t *testing.T) {
	resetYtmusicRegionState(t)
	resetYtmusicCaches(t)
	resetYtmusicTranslatable(t)
	reqs := ytmKylieFake(t)
	const artist, title, album = "Kylie Minogue", "Love at First Sight", "Fever"
	ask := func(secs float64) ytmusicResult { return ytmusicLyric(qqRoundCtx(), artist, title, album, secs) }
	if r := ask(0); !isTimedLRC(r.lyrics) || r.durationSecs != 239 {
		t.Fatalf("时长未知:取第一条过闸的《Fever》: %+v", r)
	}
	if n := len(reqs()); n != 3 {
		t.Fatalf("三跳各一次: %d", n)
	}
	if r := ask(239); !isTimedLRC(r.lyrics) || len(reqs()) != 6 {
		t.Fatalf("知道时长的这一轮不读不知道时长那一份: %d 个请求", len(reqs()))
	}
	if r := ask(240.5); !isTimedLRC(r.lyrics) || len(reqs()) != 6 {
		t.Errorf("抖动 2 秒以内命中: %d 个请求", len(reqs()))
	}
	if r := ask(0); !isTimedLRC(r.lyrics) || len(reqs()) != 6 {
		t.Errorf("不知道时长的那一份还在: %d 个请求", len(reqs()))
	}
	if r := ask(191.6); r.lyrics != "" && r.durationSecs != 192 {
		t.Errorf("时长差得远:重挑《Kylie》那条: %+v", r)
	}
	if n := len(reqs()); n != 9 {
		t.Errorf("时长差得远要重问: %d 个请求", n)
	}
	if ytmusicCacheKey(artist, title, album, 0) == ytmusicCacheKey(artist, title, album, 239) ||
		ytmusicCacheKey(artist, title, album, 239) != ytmusicCacheKey(artist, title, album, 191.6) {
		t.Error("键只分时长知不知道")
	}
}

// 歌手为空(空白也算)不按名字搜;播放器报了 videoId 的照样按它直取。
func TestYtmusicEmptyArtistSkipsNameSearch(t *testing.T) {
	resetYtmusicRegionState(t)
	resetYtmusicCaches(t)
	withKasetAudioVideoIDs(t)
	reqs := ytmKylieFake(t)
	for _, artist := range []string{"", "  ", "\t"} {
		if r := ytmusicLyric(qqRoundCtx(), artist, "Love at First Sight", "Fever", 239); r.lyrics != "" {
			t.Errorf("%q: 不该取到: %+v", artist, r)
		}
	}
	if n := len(reqs()); n != 0 {
		t.Fatalf("歌手为空不该发请求: %d", n)
	}
	ytmusicLyric(withYouTubeMusicVideoID(qqRoundCtx(), "zv9CG6QL1uM"), "", "Love at First Sight", "Fever", 239)
	got := reqs()
	if len(got) == 0 || got[0].target != ytmNextURL {
		t.Fatalf("有 videoId 时照样按它直取: %+v", got)
	}
	for _, r := range got {
		if r.target == ytmSearchURL {
			t.Errorf("直取没取到也不按名字搜: %+v", got)
		}
	}
}
