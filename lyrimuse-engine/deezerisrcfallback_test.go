package main

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"testing"
)

// 真实应答(testdata/deezer/,见 09 章决策 456):Tears for Fears《Everybody Wants To Rule The World (Single Version)》,
// ISRC GBF088590110 直取到 20495481(取词 lyrics: null),同一个号挂在 88845911 上有 29 行逐行 + 29 行逐字;
// Rick Astley《Whenever You Need Somebody (Remastered 2022)》,ISRC GB5KW2103370 直取到 3750996092,逐行 null、逐字 40 行。
// 两条 ISRC 直取的应答是照 /track/isrc: 的形状拼的(审查只存了取词和搜索)。
const (
	dzTffISRC  = "GBF088590110"
	dzRickISRC = "GB5KW2103370"
	// dzNotFound:取词「这首没有歌词」的应答。
	dzNotFound = `{"errors":[{"type":"LyricsNotFoundError","message":"Lyrics does not exists"}],"data":{"track":{"lyrics":null}}}`
)

func dzISRCTrack(id int64, title, artist, album, isrc string, duration int) string {
	return fmt.Sprintf(`{"id":%d,"readable":true,"title":%q,"isrc":%q,"duration":%d,"artist":{"id":1,"name":%q},"album":{"id":1,"title":%q,"cover_xl":"https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg"},"type":"track"}`,
		id, title, isrc, duration, artist, album)
}

// dzFetchedIDs:按发出的顺序列出取过词的曲目 id。
func dzFetchedIDs(f *dzFake) []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	var ids []string
	for _, c := range f.calls {
		if c.op == "SynchronizedTrackLyrics" {
			ids = append(ids, fmt.Sprint(c.vars["trackId"]))
		}
	}
	return ids
}

func lrcLineCount(lrc string) int {
	n := 0
	for _, l := range strings.Split(lrc, "\n") {
		if strings.TrimSpace(l) != "" {
			n++
		}
	}
	return n
}

// ISRC 直取到的那一条没词时接着按名字搜,同一个 ISRC 的别的上架条目排最前(歌名少了「(Single Version)」也认),拿到逐行加逐字。
func TestResolveDeezerISRCFallsBackToSameRecording(t *testing.T) {
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		switch {
		case c.target == deezerTrackAPI+"/isrc:"+dzTffISRC:
			return http.StatusOK, dzISRCTrack(20495481, "Everybody Wants To Rule The World", "Tears For Fears", "Songs From The Big Chair", dzTffISRC, 251)
		case c.op == "SearchTracks":
			return http.StatusOK, readTestdata(t, "testdata/deezer/graphql-search-tff.json")
		case c.op == "SynchronizedTrackLyrics" && fmt.Sprint(c.vars["trackId"]) == "20495481":
			return http.StatusOK, readTestdata(t, "testdata/deezer/lyrics-tff-isrc-20495481-null.json")
		case c.op == "SynchronizedTrackLyrics" && fmt.Sprint(c.vars["trackId"]) == "88845911":
			return http.StatusOK, readTestdata(t, "testdata/deezer/lyrics-tff-88845911.json")
		case c.op == "SynchronizedTrackLyrics":
			return http.StatusOK, dzNotFound
		}
		return 0, ""
	})
	r := resolveDeezerLyric(context.Background(), "Tears For Fears", "Everybody Wants To Rule The World (Single Version)",
		"Songs From The Big Chair (Super Deluxe)", 252.6, dzTffISRC)
	if r.plainOnly || lrcLineCount(r.lyrics) != 29 || lrcLineCount(r.yrc) != 29 || !strings.Contains(r.tr, "欢迎来到你的人生") {
		t.Fatalf("应取到同一录音那条的 29 行逐行、29 行逐字和译文:%+v", r)
	}
	if r.isrc != dzTffISRC || r.album != "Songs From The Big Chair (Deluxe)" || r.durationSecs != 251 {
		t.Errorf("身份应是 88845911 那条:%+v", r)
	}
	if got := strings.Join(dzFetchedIDs(f), ","); got != "20495481,88845911" {
		t.Errorf("取词顺序 %s,期望先 ISRC 直取那条、再同 ISRC 的那条", got)
	}
	if n := f.count(func(c dzCall) bool { return c.op == "SearchTracks" }); n != 1 {
		t.Errorf("名字检索应发 1 次,发了 %d 次", n)
	}
}

// ISRC 回退的几种走向。
func TestResolveDeezerISRCFallbackOrder(t *testing.T) {
	const isrc = "USXX12345678"
	isrcTrack := dzISRCTrack(500, "Song", "Singer", "Album", isrc, 200)
	timed := dzLyricsResponse(dzSixLines...)
	plainOf := func(s string) string {
		return `{"data":{"track":{"lyrics":{"text":"` + s + ` one\n` + s + ` two\n` + s + ` three","synchronizedLines":null}}}}`
	}
	searchWithISRC := func(hits ...dzHit) string {
		// dzSearchResponse 不带 ISRC;给 id 以 7 开头的条目挂上这次的 ISRC。
		body := dzSearchResponse(hits...)
		for _, h := range hits {
			if strings.HasPrefix(h.id, "7") {
				body = strings.Replace(body, `"id":"`+h.id+`"`, `"id":"`+h.id+`","isrc":"`+isrc+`"`, 1)
			}
		}
		return body
	}
	cases := []struct {
		name        string
		isrcReply   func() (int, string)
		search      string
		lyrics      map[string]string
		wantPlain   bool
		wantLyric   string
		wantFetched string
		wantSearch  int
		wantCached  bool
	}{
		{
			name:      "ISRC 那条有带时间轴的词:不搜",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			lyrics:    map[string]string{"500": timed}, wantLyric: "line one", wantFetched: "500", wantSearch: 0, wantCached: true,
		},
		{
			name:      "ISRC 那条只有纯文本、名字检索有带时间轴的:用名字检索的",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search:    searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics:    map[string]string{"500": plainOf("isrc"), "1": timed}, wantLyric: "line one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "ISRC 那条和名字检索都只有纯文本:交 ISRC 那条的",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search:    searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics:    map[string]string{"500": plainOf("isrc"), "1": plainOf("name")}, wantPlain: true, wantLyric: "isrc one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "ISRC 那条没词、名字检索只有纯文本:交名字检索的纯文本",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search:    searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics:    map[string]string{"500": dzNotFound, "1": plainOf("name")}, wantPlain: true, wantLyric: "name one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "同 ISRC 的条目歌名本地化了也认、排在别的前面",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search: searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true},
				dzHit{"7", "ソング", "シンガー", "アルバム", 201, true}),
			lyrics: map[string]string{"500": dzNotFound, "1": plainOf("name"), "7": timed}, wantLyric: "line one", wantFetched: "500,7", wantSearch: 1, wantCached: true,
		},
		{
			name:      "同 ISRC 的条目时长对不上:不越过名称闸",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search: searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true},
				dzHit{"7", "ソング", "シンガー", "アルバム", 400, true}),
			lyrics: map[string]string{"500": dzNotFound, "1": timed, "7": timed}, wantLyric: "line one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "同 ISRC 的条目没有曲目 id:不收",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search: searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true},
				dzHit{"7x", "ソング", "シンガー", "アルバム", 200, true}),
			lyrics: map[string]string{"500": dzNotFound, "1": timed, "0": timed}, wantLyric: "line one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "名字检索搜回 ISRC 直取过的那条:不再取一次",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search:    searchWithISRC(dzHit{"500", "Song", "Singer", "Album", 200, true}, dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics:    map[string]string{"500": dzNotFound, "1": timed}, wantLyric: "line one", wantFetched: "500,1", wantSearch: 1, wantCached: true,
		},
		{
			name:      "ISRC 那条取词没问成:照样按名字搜,这一份不进缓存",
			isrcReply: func() (int, string) { return http.StatusOK, isrcTrack },
			search:    searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics:    map[string]string{"1": timed}, wantLyric: "line one", wantFetched: "500,1", wantSearch: 1, wantCached: false,
		},
		{
			name: "查不到这个 ISRC:按名字搜",
			isrcReply: func() (int, string) {
				return http.StatusOK, `{"error":{"type":"DataException","message":"no data","code":800}}`
			},
			search: searchWithISRC(dzHit{"1", "Song", "Singer", "Album", 200, true}),
			lyrics: map[string]string{"1": timed}, wantLyric: "line one", wantFetched: "1", wantSearch: 1, wantCached: true,
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			f := withDeezerFake(t, func(call dzCall) (int, string) {
				switch {
				case strings.HasPrefix(call.target, deezerTrackAPI+"/isrc:"):
					return c.isrcReply()
				case call.op == "SearchTracks":
					return http.StatusOK, c.search
				case call.op == "SynchronizedTrackLyrics":
					if body, ok := c.lyrics[fmt.Sprint(call.vars["trackId"])]; ok {
						return http.StatusOK, body
					}
					return http.StatusBadGateway, ""
				}
				return 0, ""
			})
			r := deezerLyric(withRecordingISRC(context.Background(), isrc), "Singer", "Song", "Album", 200, isrc)
			if r.plainOnly != c.wantPlain || !strings.Contains(r.lyrics, c.wantLyric) {
				t.Errorf("结果 %+v,期望纯文本=%v、含 %q", r, c.wantPlain, c.wantLyric)
			}
			if got := strings.Join(dzFetchedIDs(f), ","); got != c.wantFetched {
				t.Errorf("取词 %s,期望 %s", got, c.wantFetched)
			}
			if n := f.count(func(call dzCall) bool { return call.op == "SearchTracks" }); n != c.wantSearch {
				t.Errorf("名字检索 %d 次,期望 %d", n, c.wantSearch)
			}
			deezerMu.Lock()
			cached := len(deezerCache.snapshot()) == 1
			deezerMu.Unlock()
			if cached != c.wantCached {
				t.Errorf("进缓存=%v,期望 %v", cached, c.wantCached)
			}
		})
	}
}

// 只有逐字、逐行为空的条目:整行从逐字压出来,逐字照交(Rick Astley 那条,40 行,5.58 秒起到 196.77 秒)。
func TestDeezerFetchLyricsWordTrackOnly(t *testing.T) {
	withDeezerFake(t, func(c dzCall) (int, string) {
		if c.op == "SynchronizedTrackLyrics" {
			return http.StatusOK, readTestdata(t, "testdata/deezer/lyrics-rick-3750996092-wordonly.json")
		}
		return 0, ""
	})
	p, err := deezerFetchLyrics(context.Background(), "3750996092")
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(p.lrc, "\n")
	if len(lines) != 40 || lines[0] != "[00:05.58]I'll bring my love to you" || lines[39] != "[03:16.77]I just want to be with you" {
		t.Fatalf("整行应有 40 行、首尾对上:%d 行 %q … %q", len(lines), lines[0], lines[len(lines)-1])
	}
	if !isTimedLRC(p.lrc) || lrcLineCount(p.yrc) != 40 || p.tr != "" || !strings.HasPrefix(p.plain, "I'll bring my love to you") {
		t.Errorf("应交带时间轴的整行、40 行逐字、没有译文、纯文本照带:%+v", p)
	}
}

// 播放器给了 ISRC、直取到的就是只有逐字的那条:交带时间轴的候选(不再是 -1 的纯文本),一共 3 个请求。
func TestResolveDeezerWordTrackOnlyViaISRC(t *testing.T) {
	f := withDeezerFake(t, func(c dzCall) (int, string) {
		switch {
		case c.target == deezerTrackAPI+"/isrc:"+dzRickISRC:
			return http.StatusOK, dzISRCTrack(3750996092, "Whenever You Need Somebody (Remastered 2022)", "Rick Astley",
				"Whenever You Need Somebody (Deluxe Edition / Remastered 2022)", dzRickISRC, 232)
		case c.op == "SynchronizedTrackLyrics":
			return http.StatusOK, readTestdata(t, "testdata/deezer/lyrics-rick-3750996092-wordonly.json")
		}
		return 0, ""
	})
	r := resolveDeezerLyric(context.Background(), "Rick Astley", "Whenever You Need Somebody (Remastered 2022)", "", 232.3, dzRickISRC)
	if r.plainOnly || lrcLineCount(r.lyrics) != 40 || lrcLineCount(r.yrc) != 40 {
		t.Fatalf("应交 40 行带时间轴的整行和逐字:%+v", r)
	}
	if n := f.count(func(dzCall) bool { return true }); n != 3 {
		t.Errorf("换票、ISRC 直取、取词共 3 个请求,发了 %d 个", n)
	}
}

func TestDeezerWordTrackStandsAlone(t *testing.T) {
	text := "first line here\nsecond line here\nthird line here\nfourth line here"
	words := []deezerWordLine{
		deezerWordLineForTest(1000, "first line here"), deezerWordLineForTest(5000, "second line here"),
		deezerWordLineForTest(9000, "third line here"), deezerWordLineForTest(13000, "fourth line here"),
	}
	if !deezerWordTrackStandsAlone(words, text) {
		t.Error("四行、时刻递增、都在纯文本里,该能用")
	}
	if deezerWordTrackStandsAlone(words[:2], text) {
		t.Error("不到三行不用")
	}
	if deezerWordTrackStandsAlone(words, "") {
		t.Error("没有纯文本可对时不用")
	}
	swapped := append([]deezerWordLine{}, words...)
	swapped[1], swapped[2] = swapped[2], swapped[1]
	if deezerWordTrackStandsAlone(swapped, text) {
		t.Error("行始时刻倒退的不用")
	}
	other := append([]deezerWordLine{}, words...)
	other[0], other[1] = deezerWordLineForTest(1000, "something else"), deezerWordLineForTest(5000, "entirely different")
	if deezerWordTrackStandsAlone(other, text) {
		t.Error("一半的行在纯文本里找不到,不用")
	}
	other = append([]deezerWordLine{}, words...)
	other[0] = deezerWordLineForTest(1000, "something else")
	if !deezerWordTrackStandsAlone(append(other, deezerWordLineForTest(17000, "first line here")), text) {
		t.Error("五行里四行对得上(八成),该能用")
	}
	merged := []deezerWordLine{
		deezerWordLineForTest(1000, "first line here second line here"), deezerWordLineForTest(9000, "third line here fourth line here"),
		deezerWordLineForTest(17000, "first line here second line here"),
	}
	if !deezerWordTrackStandsAlone(merged, text) {
		t.Error("逐字把纯文本的两行并成一行的,也算对得上")
	}
	split := []deezerWordLine{
		deezerWordLineForTest(1000, "first line"), deezerWordLineForTest(3000, "here second line here"),
		deezerWordLineForTest(9000, "third line"), deezerWordLineForTest(11000, "fourth line"),
	}
	if !deezerWordTrackStandsAlone(split, text) {
		t.Error("逐字把纯文本的一行拆开的,也算对得上")
	}
}

// 逐行在、逐字对不上:照旧丢逐字、用逐行(只有逐行为空时逐字才单独用)。
func TestDeezerFetchLyricsKeepsLineTrackWhenWordsDisagree(t *testing.T) {
	withDeezerFake(t, func(c dzCall) (int, string) {
		if c.op != "SynchronizedTrackLyrics" {
			return 0, ""
		}
		return http.StatusOK, `{"data":{"track":{"lyrics":{"text":"one two\nthree four\nfive six",` +
			`"synchronizedLines":[{"lrcTimestamp":"[00:01.00]","milliseconds":1000,"line":"one two"},{"lrcTimestamp":"[00:05.00]","milliseconds":5000,"line":"three four"},{"lrcTimestamp":"[00:09.00]","milliseconds":9000,"line":"five six"}],` +
			`"synchronizedWordByWordLines":[{"start":30000,"end":31000,"words":[{"start":30000,"end":31000,"word":"one two"}]},{"start":40000,"end":41000,"words":[{"start":40000,"end":41000,"word":"three four"}]},{"start":50000,"end":51000,"words":[{"start":50000,"end":51000,"word":"five six"}]}]}}}}`
	})
	p, err := deezerFetchLyrics(context.Background(), "1")
	if err != nil || !strings.HasPrefix(p.lrc, "[00:01.00]one two") || p.yrc != "" {
		t.Fatalf("应用逐行、丢掉对不上的逐字:err=%v %+v", err, p)
	}
}
