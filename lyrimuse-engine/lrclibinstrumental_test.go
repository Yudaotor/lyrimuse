package main

import (
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"testing"
)

// testdata/lrclib 下是 lrclib.net 的真实应答,去掉了 plainLyrics、lyricsfile 两栏(挑选不读它们)。

func lrclibTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile("testdata/lrclib/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func lrclibTestdataItems(t *testing.T, name string) []lrclibSearchItem {
	t.Helper()
	var items []lrclibSearchItem
	if err := json.Unmarshal([]byte(lrclibTestdata(t, name)), &items); err != nil {
		t.Fatal(err)
	}
	return items
}

func lrclibItemJSON(t *testing.T, it lrclibSearchItem) string {
	t.Helper()
	b, err := json.Marshal(it)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func lrclibPaths(f *lrclibFake) []string {
	var out []string
	for _, u := range f.requests() {
		out = append(out, u.Path)
	}
	return out
}

// get 回的是空上传的占位(instrumental:true、没有正文),同一份 search 结果里有带时间轴、时长对得上的正版:交正版,不交纯音乐。
// 去掉专辑的那一级 get 不再问(它回的是同一条占位)。
func TestLRCLIBInstrumentalPlaceholderSearchesOn(t *testing.T) {
	for _, c := range []struct {
		get, search, artist, title, album string
		dur, wantDur                      float64
	}{
		{"xiaojiuwo-get.json", "xiaojiuwo-search.json", "林俊杰 & 蔡卓妍", "小酒窝", "JJ陆", 218.026, 218.026667},
		{"xiangku-get.json", "xiangku-search.json", "陈奕迅", "想哭", "你的陈奕迅 国语精选", 243.414, 244},
		// 本地时长不知道:拿 get 那条占位的时长(218)去核。
		{"xiaojiuwo-get.json", "xiaojiuwo-search.json", "林俊杰 & 蔡卓妍", "小酒窝", "JJ陆", 0, 218.026667},
	} {
		getBody, searchBody := lrclibTestdata(t, c.get), lrclibTestdata(t, c.search)
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" {
				return http.StatusOK, nil, getBody
			}
			return http.StatusOK, nil, searchBody
		})
		r := lrclibLyric(qqRoundCtx(), c.artist, c.title, c.album, c.dur)
		if r.instrumental || r.lyrics == "" || r.plainOnly || r.durationSecs != c.wantDur {
			t.Errorf("%s(本地 %.3f 秒):应交带时间轴、%.3f 秒那条,实际 instrumental=%v plainOnly=%v dur=%v lyrics=%d 字节",
				c.title, c.dur, c.wantDur, r.instrumental, r.plainOnly, r.durationSecs, len(r.lyrics))
		}
		if got := strings.Join(lrclibPaths(f), " "); got != "/api/get /api/search" {
			t.Errorf("%s:请求应是带专辑的 get + search,实际 %s", c.title, got)
		}
	}
}

// 真纯音乐:search 里同名带词的条目是别的剪辑版(The Swamp Song 本地 44.7 秒,带词那条 39 秒),时长差出 2 秒就不认,照交纯音乐,
// 并带上 get 命中的那一条。The xx《Intro》的 search 结果全是纯音乐,什么也挑不出。
func TestLRCLIBGenuineInstrumentalStays(t *testing.T) {
	for _, c := range []struct {
		search, artist, title, album string
		dur                          float64
		getIndex                     int
	}{
		// get 带 duration=44.67 时服务端交 ±2 秒内的那条:search 结果里 45 秒、标纯音乐的 5107689。
		{"swamp-song-search.json", "Oasis", "The Swamp Song", "(What's The Story) Morning Glory?", 44.669, 0},
		{"thexx-intro-search.json", "The xx", "Intro", "xx", 127.92, 0},
	} {
		items := lrclibTestdataItems(t, c.search)
		got := items[c.getIndex]
		if !got.Instrumental {
			t.Fatalf("%s:testdata 里第 %d 条应是纯音乐", c.title, c.getIndex)
		}
		getBody, searchBody := lrclibItemJSON(t, got), lrclibTestdata(t, c.search)
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" {
				return http.StatusOK, nil, getBody
			}
			return http.StatusOK, nil, searchBody
		})
		r := lrclibLyric(qqRoundCtx(), c.artist, c.title, c.album, c.dur)
		if !r.instrumental || r.lyrics != "" {
			t.Errorf("%s:应照交纯音乐,实际 %+v", c.title, r)
		}
		if r.title != got.TrackName || r.artist != got.ArtistName || r.album != got.AlbumName || r.durationSecs != got.Duration {
			t.Errorf("%s:纯音乐结果应带上 get 命中的那一条,实际 title=%q artist=%q album=%q dur=%v", c.title, r.title, r.artist, r.album, r.durationSecs)
		}
		if got := strings.Join(lrclibPaths(f), " "); got != "/api/get /api/search" {
			t.Errorf("%s:请求应是带专辑的 get + search,实际 %s", c.title, got)
		}
	}
	// 挡住 39 秒那条的是 2 秒窗口,不是挑选本身:按 25% 的容差它照样会被挑中。
	items := lrclibTestdataItems(t, "swamp-song-search.json")
	best, _ := pickLRCLIBSearchResultDetailed(items, "Oasis", "The Swamp Song", "(What's The Story) Morning Glory?", 44.669, false)
	if best == nil || best.Duration != 39 {
		t.Fatalf("前提变了:25%% 容差下应挑中 39 秒那条带词的,实际 %+v", best)
	}
}

// get 说纯音乐、本地时长和那条的时长都不知道:没法核对,不搜,只发那一次 get。
func TestLRCLIBInstrumentalWithoutAnyDurationSkipsSearch(t *testing.T) {
	f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" {
			return http.StatusOK, nil, `{"trackName":"Song","artistName":"Artist","instrumental":true}`
		}
		return http.StatusOK, nil, `[{"trackName":"Song","artistName":"Artist","duration":200,"syncedLyrics":"` + lrclibSyncedFixture + `"}]`
	})
	r := lrclibLyric(qqRoundCtx(), "Artist", "Song", "", 0)
	if !r.instrumental || r.lyrics != "" {
		t.Fatalf("应交纯音乐:%+v", r)
	}
	if got := strings.Join(lrclibPaths(f), " "); got != "/api/get" {
		t.Errorf("只该发 get,实际 %s", got)
	}
}

// 纯音乐结论要靠 search 也问成了:search 被 503 打掉时交纯音乐、不缓存;search 正常答了才缓存。
func TestLRCLIBInstrumentalCachedOnlyWhenSearchAnswered(t *testing.T) {
	withLRCLIBInstantPause(t)
	for _, c := range []struct {
		name       string
		status     int
		wantCached bool
	}{
		{"search 过载", http.StatusServiceUnavailable, false},
		{"search 答空", http.StatusOK, true},
	} {
		withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/search" {
				if c.status != http.StatusOK {
					return c.status, lrclibOverloaded, `{}`
				}
				return http.StatusOK, nil, `[]`
			}
			return http.StatusOK, nil, `{"trackName":"Song","artistName":"Artist","duration":200,"instrumental":true}`
		})
		r := lrclibLyric(qqRoundCtx(), "Artist", "Song", "", 200)
		if !r.instrumental {
			t.Fatalf("%s:应交纯音乐:%+v", c.name, r)
		}
		_, cached := lrclibCache.get(lrclibCacheKey("Artist", "Song", "", 200))
		if cached != c.wantCached {
			t.Errorf("%s:缓存了 = %v,期望 %v", c.name, cached, c.wantCached)
		}
	}
}

// lrclibSameCut 的边界:正好差 2 秒算,多一点不算;不知道的那一边不看;两边都不知道、或自报时长不知道时不算。
func TestLRCLIBSameCut(t *testing.T) {
	for _, c := range []struct {
		d, local, other float64
		want            bool
	}{
		{218.027, 218.026, 218, true},
		{220, 218, 218, true},
		{220.01, 218, 218, false},
		{216, 218, 214, true},
		{216, 218, 213.9, false},
		{39, 44.669, 45, false},
		{200, 0, 199, true},
		{200, 199, 0, true},
		{200, 0, 0, false},
		{0, 200, 200, false},
	} {
		if got := lrclibSameCut(c.d, c.local, c.other); got != c.want {
			t.Errorf("lrclibSameCut(%v, %v, %v) = %v,期望 %v", c.d, c.local, c.other, got, c.want)
		}
	}
}

// 原样写法那一遍只拿到纯音乐时,繁转简改过写法的还要再查一遍:纯音乐不再算收工。
func TestLRCLIBInstrumentalTriesNormalizedForm(t *testing.T) {
	f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		q := r.URL.Query().Get("track_name")
		switch {
		case r.URL.Path == "/api/get" && q == "倔強":
			return http.StatusOK, nil, `{"trackName":"倔強","artistName":"五月天","duration":200,"instrumental":true}`
		case r.URL.Path == "/api/get":
			return http.StatusOK, nil, `{"trackName":"倔强","artistName":"五月天","duration":200,"syncedLyrics":"` + lrclibSyncedFixture + `"}`
		}
		return http.StatusOK, nil, `[]`
	})
	ctx := withSearchQueryOriginal(qqRoundCtx(), "五月天", "倔強", "")
	r := lrclibLyric(ctx, "五月天", "倔强", "", 200)
	if r.instrumental || r.lyrics == "" {
		t.Fatalf("简体写法那一遍有带时间轴的,应交它:%+v", r)
	}
	if n := len(f.requests()); n != 3 {
		t.Errorf("原样写法 get + search,再简体写法 get,应 3 次请求,实际 %d", n)
	}
}

// 纯音乐标记带上说这话的源匹配到的那一条;描述符不读专辑、自报曲长的不带这两样。
func TestInstrumentalMarkerCarriesMatchedTrack(t *testing.T) {
	raw := lyricSourceResult{instrumental: true, matchTitle: "The Swamp Song", matchArtist: "Oasis", matchAlbum: "Morning Glory", srcDur: 45}
	m := instrumentalMarkerFor(lyricProviders().descriptor(lyricSourceLRCLIB), raw)
	if !m.Instrumental || m.Score != -1 || m.Source != lyricSourceLRCLIB || m.Title != "The Swamp Song" || m.Artist != "Oasis" ||
		m.Album != "Morning Glory" || m.SourceReportedDurationSecs != 45 {
		t.Errorf("LRCLIB 的标记应带上歌名、歌手、专辑、时长:%+v", m)
	}
	bare := &ProviderDescriptor{Name: "x", Assembly: &CandidateAssembly{}}
	m = instrumentalMarkerFor(bare, raw)
	if m.Title != "The Swamp Song" || m.Album != "" || m.SourceReportedDurationSecs != 0 {
		t.Errorf("不读专辑、曲长的源只带歌名歌手:%+v", m)
	}
}
