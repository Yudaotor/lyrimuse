package main

import (
	"fmt"
	"net/http"
	"strings"
	"testing"
)

// 许志安《从没这么爱恋过》:精选集那条(536937121)没挂歌词,原专辑那条(28785916)同长、有词;
// 28732325 差 267ms;2011 重录版差 30 秒。字段截自网易云 search/get 的真实返回。
func neHsuSong(id int64, name, album string, durationMs float64) string {
	return fmt.Sprintf(`{"id":%d,"name":%q,"artists":[{"name":"许志安"}],"album":{"id":%d,"name":%q},"duration":%v}`, id, name, id+1, album, durationMs)
}

const neHsuTitle, neHsuAlbum = "从没这么爱恋过", "Come On, Enjoy the Best"

var neHsuSearch = `{"code":200,"result":{"songs":[` +
	neHsuSong(28785916, neHsuTitle, "惊喜交集17首", 281933) + `,` +
	neHsuSong(28773367, neHsuTitle+" (2011 Rerecorded)", "ON AND ON", 251766) + `,` +
	neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `,` +
	neHsuSong(28732325, neHsuTitle, "自导/自传 新曲+精选", 281666) + `]}}`

const neUncollected = `{"uncollected":true,"sgc":true,"sfy":false,"qfy":false,"lrc":{"version":1,"lyric":""},"code":200}`

const neSiblingLRC = "[00:10.00]第一句\n[00:15.00]第二句\n[00:20.00]第三句\n[00:25.00]第四句"

const neSiblingYRC = "[10000,2000](10000,1000,0)第一(11000,1000,0)句"

func neSiblingLyric() string {
	return `{"code":200,"lrc":{"lyric":` + jsonQuoteForTest(neSiblingLRC) + `},"yrc":{"lyric":` + jsonQuoteForTest(neSiblingYRC) + `}}`
}

// neLyricFake:搜索答 search,歌词按 id 查 lyrics(没列的 id 答没挂歌词),记下按顺序取了哪几首的词。
func neLyricFake(t *testing.T, search string, lyrics map[string]string) (*neFake, *[]string) {
	t.Helper()
	var fetched []string
	f := withNeteaseFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/search/get"):
			return http.StatusOK, search
		case target == "music.163.com/api/song/lyric/v1":
			id := r.URL.Query().Get("id")
			fetched = append(fetched, id)
			if body, ok := lyrics[id]; ok {
				return http.StatusOK, body
			}
			return http.StatusOK, neUncollected
		}
		return http.StatusNotFound, ""
	})
	return f, &fetched
}

// 挑中的那条答 uncollected、没词:换同一批结果里同名同歌手同长的那条取词;身份、链接、SongID 照旧是挑中那条。
func TestResolveNeteaseInfoTakesLyricsFromSiblingWhenChosenHasNone(t *testing.T) {
	_, fetched := neLyricFake(t, neHsuSearch, map[string]string{"28785916": neSiblingLyric()})
	info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
	if info.Lyrics != neSiblingLRC || info.YRC != neSiblingYRC || info.TrackFoundNoLyrics {
		t.Fatalf("该拿到兄弟条目的词: lyrics=%q yrc=%q noLyrics=%v", info.Lyrics, info.YRC, info.TrackFoundNoLyrics)
	}
	if info.SongID != 536937121 || !strings.HasSuffix(info.SongURL, "id=536937121") || info.Album != neHsuAlbum {
		t.Errorf("身份该还是挑中那条: id=%d url=%q album=%q", info.SongID, info.SongURL, info.Album)
	}
	if got := strings.Join(*fetched, ","); got != "536937121,28785916" {
		t.Errorf("取词顺序 = %s,该是挑中那条、再时长差最小的那条", got)
	}
}

// 兄弟条目都没词时最多再取 2 条,之后照旧判有曲无词。
func TestResolveNeteaseInfoSiblingFetchesCappedAtTwo(t *testing.T) {
	search := `{"code":200,"result":{"songs":[` +
		neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `,` +
		neHsuSong(1, neHsuTitle, "A", 281933) + `,` +
		neHsuSong(2, neHsuTitle, "B", 281800) + `,` +
		neHsuSong(3, neHsuTitle, "C", 281700) + `]}}`
	_, fetched := neLyricFake(t, search, map[string]string{"3": neSiblingLyric()})
	info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
	if got := strings.Join(*fetched, ","); got != "536937121,1,2" {
		t.Errorf("取词 = %s,该是挑中那条加最多 2 条兄弟条目", got)
	}
	if !info.TrackFoundNoLyrics || info.Lyrics != "" {
		t.Errorf("兄弟条目都没词时照旧判有曲无词: noLyrics=%v lyrics=%q", info.TrackFoundNoLyrics, info.Lyrics)
	}
}

// 时长差超过 0.5 秒、版本闸不过的不算兄弟条目,不为它们取词。
func TestResolveNeteaseInfoSiblingGates(t *testing.T) {
	cases := []struct {
		name    string
		sibling string
	}{
		{"时长差 0.6 秒", neHsuSong(28785916, neHsuTitle, "惊喜交集17首", 281933+600)},
		{"版本闸:现场版专辑", neHsuSong(28785916, neHsuTitle, "许志安演唱会2004", 281933)},
		{"版本闸:伴奏", neHsuSong(28785916, neHsuTitle, "从没这么爱恋过 (Instrumental)", 281933)},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			search := `{"code":200,"result":{"songs":[` + neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `,` + c.sibling + `]}}`
			_, fetched := neLyricFake(t, search, map[string]string{"28785916": neSiblingLyric()})
			info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
			if got := strings.Join(*fetched, ","); got != "536937121" {
				t.Errorf("不该为它取词: %s", got)
			}
			if info.Lyrics != "" || !info.TrackFoundNoLyrics {
				t.Errorf("不该换到它的词: lyrics=%q", info.Lyrics)
			}
		})
	}
}

// 挑中那条有词就不找兄弟条目;只有纯文本、没标 uncollected 的也不找;标了 uncollected 且没有带时间的整行才找。
func TestResolveNeteaseInfoSiblingOnlyWhenChosenLacksLyrics(t *testing.T) {
	const plain = `{"code":200,"lrc":{"lyric":"第一句\n第二句\n第三句"}}`
	const plainUncollected = `{"code":200,"uncollected":true,"lrc":{"lyric":"第一句\n第二句\n第三句"}}`
	cases := []struct {
		name, chosen, want string
	}{
		{"挑中那条有词", neSiblingLyric(), "536937121"},
		{"挑中那条只有纯文本", plain, "536937121"},
		{"纯文本且标了 uncollected", plainUncollected, "536937121,28785916"},
		{"纯音乐", `{"code":200,"pureMusic":true,"lrc":{"lyric":"[00:00.00] 作曲 : X"}}`, "536937121"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, fetched := neLyricFake(t, neHsuSearch, map[string]string{"536937121": c.chosen, "28785916": neSiblingLyric()})
			resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
			if got := strings.Join(*fetched, ","); got != c.want {
				t.Errorf("取词 = %s, want %s", got, c.want)
			}
		})
	}
}

func TestNeteaseLyricSiblings(t *testing.T) {
	song := func(id int64, name, artist, album string, dur float64, mark int64) neSearchSong {
		var s neSearchSong
		s.ID, s.Name, s.Album.Name, s.Duration, s.Mark = id, name, album, dur, mark
		s.Artists = append(s.Artists, struct {
			Name string `json:"name"`
		}{artist})
		return s
	}
	chosen := song(100, "Song", "Artist", "Best Of", 200000, 0)
	songs := []neSearchSong{
		chosen,
		song(1, "Song", "Artist", "Album", 200400, 0),
		song(2, "Song", "Artist", "Album", 200500, 0),
		song(3, "Song", "Artist", "Album", 200501, 0),
		song(4, "Song", "Someone Else", "Album", 200000, 0),
		song(5, "Other Song", "Artist", "Album", 200000, 0),
		song(6, "Song", "Artist", "Album", 200000, neteaseMarkNoVocals),
		song(7, "Song", "Artist", "Album (Live)", 200000, 0),
		song(8, "Song", "Artist", "Album", 199900, 0),
		song(8, "Song", "Artist", "Album", 199900, 0),
		song(9, "Song", "Artist", "Album", 0, 0),
	}
	var ids []int64
	for _, s := range neteaseLyricSiblings(songs, &chosen, "Artist", "Song", "Best Of", 0) {
		ids = append(ids, s.ID)
	}
	if fmt.Sprint(ids) != "[8 1]" {
		t.Errorf("兄弟条目 = %v,该按时长差排、去重、最多两条: [8 1]", ids)
	}
	all := neteaseLyricSiblings(songs[:4], &chosen, "Artist", "Song", "Best Of", 0)
	if len(all) != 2 || all[1].ID != 2 {
		t.Errorf("时长差正好 500ms 算,501ms 不算: %v", all)
	}
	noDur := chosen
	noDur.Duration = 0
	if got := neteaseLyricSiblings(songs, &noDur, "Artist", "Song", "Best Of", 0); got != nil {
		t.Errorf("挑中那条没有时长时不找: %v", got)
	}
	if got := neteaseLyricSiblings(songs, nil, "Artist", "Song", "Best Of", 0); got != nil {
		t.Errorf("没有挑中的不找: %v", got)
	}
}

func TestNeteaseLyricsMissing(t *testing.T) {
	cases := []struct {
		name        string
		lrc         string
		pure, uncol bool
		want        bool
	}{
		{"空", "", false, false, true},
		{"只有署名", "[00:00.00] 作曲 : X\n[00:00.00] 作词 : Y", false, false, true},
		{"有词", neSiblingLRC, false, false, false},
		{"有词但标了 uncollected", neSiblingLRC, false, true, false},
		{"纯文本", "a\nb\nc", false, false, false},
		{"纯文本、标了 uncollected", "a\nb\nc", false, true, true},
		{"纯音乐标记", "", true, true, false},
		{"纯音乐占位", "[00:00.00]纯音乐,请欣赏", false, true, false},
	}
	for _, c := range cases {
		if got := neteaseLyricsMissing(c.lrc, c.pure, c.uncol); got != c.want {
			t.Errorf("%s: neteaseLyricsMissing = %v, want %v", c.name, got, c.want)
		}
	}
	if !neteaseLyricsUsable(neSiblingLRC, false) || neteaseLyricsUsable(neSiblingLRC, true) || neteaseLyricsUsable("a\nb\nc", false) ||
		neteaseLyricsUsable("[00:00.00] 作曲 : X\n[00:01.00] 作词 : Y\n[00:02.00] 编曲 : Z", false) {
		t.Error("neteaseLyricsUsable 只认带时间、不是只有署名、不是纯音乐的正文")
	}
}

// 逐字超过 40 KB 照样交出来。
func TestResolveNeteaseInfoKeepsLongYRC(t *testing.T) {
	var b strings.Builder
	for i := 0; b.Len() < 50000; i++ {
		start := 10000 + i*1000
		fmt.Fprintf(&b, "[%d,900](%d,450,0)word (%d,450,0)line%d\n", start, start, start+450, i)
	}
	yrc := strings.TrimSuffix(b.String(), "\n")
	withNeteaseFake(t, func(target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/search/get"):
			return http.StatusOK, neSearchOne
		case target == "music.163.com/api/song/lyric/v1":
			return http.StatusOK, `{"code":200,"lrc":{"lyric":` + jsonQuoteForTest(neV1Lyric) + `},"yrc":{"lyric":` + jsonQuoteForTest(yrc) + `}}`
		}
		return http.StatusNotFound, ""
	})
	info := resolveNeteaseInfo(qqRoundCtx(), "陈奕迅", "浮夸", "U87", 283.5)
	if len(yrc) <= 40000 || info.YRC != yrc {
		t.Fatalf("%d 字节的逐字该原样交出, got %d 字节", len(yrc), len(info.YRC))
	}
}

// 只给歌词的结果(没有 SongURL)有词就进进程内缓存,同一进程里再问不再发请求。
func TestNeteaseLookupAllCachesLyricOnlyResult(t *testing.T) {
	resetSourceCachesForTest(t)
	f := withNeteaseFake(t, func(target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/search/get"):
			return http.StatusOK, `{"code":200,"result":{"songs":[` +
				`{"id":11,"name":"Leave Me Alone","artists":[{"name":"Michael Jackson"}],"album":{"id":1,"name":"Bad"},"duration":280000},` +
				`{"id":12,"name":"Leave Me Alone","artists":[{"name":"Michael Jackson"}],"album":{"id":2,"name":"The Collection"},"duration":276000}]}}`
		case target == "music.163.com/api/song/lyric/v1":
			return http.StatusOK, `{"code":200,"lrc":{"lyric":` + jsonQuoteForTest(neV1Lyric) + `}}`
		}
		return http.StatusNotFound, ""
	})
	first := neteaseLookupAll(qqRoundCtx(), "Michael Jackson", "Leave Me Alone", "世纪典藏", 281)
	if first.Lyrics == "" || first.SongURL != "" {
		t.Fatalf("该是只给歌词的结果: url=%q lyrics=%q", first.SongURL, first.Lyrics)
	}
	searches, lyrics := f.count(neSearchGet), f.count("music.163.com/api/song/lyric/v1")
	second := neteaseLookupAll(qqRoundCtx(), "Michael Jackson", "Leave Me Alone", "世纪典藏", 281)
	if second.Lyrics != first.Lyrics {
		t.Fatalf("第二次该命中缓存: %q", second.Lyrics)
	}
	if f.count(neSearchGet) != searches || f.count("music.163.com/api/song/lyric/v1") != lyrics {
		t.Errorf("命中缓存不该再发请求: search %d→%d lyric %d→%d", searches, f.count(neSearchGet), lyrics, f.count("music.163.com/api/song/lyric/v1"))
	}
}

// 挑中那条带无人声标记:是伴奏 / 纯音乐录音,不为它找兄弟条目的词。
func TestResolveNeteaseInfoNoSiblingForNoVocalsChosen(t *testing.T) {
	chosen := strings.Replace(neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933), `"duration"`, `"mark":131072,"duration"`, 1)
	search := `{"code":200,"result":{"songs":[` + chosen + `,` + neHsuSong(28785916, neHsuTitle, "惊喜交集17首", 281933) + `]}}`
	_, fetched := neLyricFake(t, search, map[string]string{"28785916": neSiblingLyric()})
	info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
	if got := strings.Join(*fetched, ","); got != "536937121" || !info.NoVocals || info.Lyrics != "" {
		t.Errorf("无人声的不该换词: fetched=%s noVocals=%v lyrics=%q", got, info.NoVocals, info.Lyrics)
	}
}
