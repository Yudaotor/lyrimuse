package main

import (
	"context"
	"net"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

const neHsuAlbumQuery = "许志安 " + neHsuTitle + " " + neHsuAlbum

const neHsuSiblingQuery = "许志安 " + neHsuTitle

// 只有挑中那一条的一批结果:带专辑名那条检索词一次挑中、提前收工时常见的样子。
var neHsuChosenOnly = `{"code":200,"result":{"songs":[` + neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `]}}`

// neSearchFakeRecorder:搜索按查询词 s 查 bySearch(没列的答 fallback),歌词按 id 查 lyrics(没列的答没挂歌词);
// 记下按顺序发了哪些搜索、取了哪几首的词。onLyric 非空时每次取词之后调一次。
type neSearchFakeRecorder struct {
	mu       sync.Mutex
	searches []string
	fetched  []string
}

func (r *neSearchFakeRecorder) joined() (searches, fetched string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return strings.Join(r.searches, " | "), strings.Join(r.fetched, ",")
}

func neSiblingSearchFake(t *testing.T, bySearch map[string]string, fallback string, lyrics map[string]string, onLyric func()) *neSearchFakeRecorder {
	t.Helper()
	rec := &neSearchFakeRecorder{}
	withNeteaseFakeReq(t, func(r *http.Request, target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/api/search/get"):
			s := r.URL.Query().Get("s")
			rec.mu.Lock()
			rec.searches = append(rec.searches, s)
			rec.mu.Unlock()
			if body, ok := bySearch[s]; ok {
				return http.StatusOK, body
			}
			return http.StatusOK, fallback
		case target == "music.163.com/api/song/lyric/v1":
			id := r.URL.Query().Get("id")
			rec.mu.Lock()
			rec.fetched = append(rec.fetched, id)
			rec.mu.Unlock()
			if onLyric != nil {
				defer onLyric()
			}
			if body, ok := lyrics[id]; ok {
				return http.StatusOK, body
			}
			return http.StatusOK, neUncollected
		}
		return http.StatusNotFound, ""
	})
	return rec
}

// 带专辑名那条一次挑中、批里没有兄弟条目:按「歌手 歌名」补搜一次,从补搜结果里换到兄弟条目的词,身份照旧。
func TestResolveNeteaseInfoSearchesForSiblingWhenBatchHasNone(t *testing.T) {
	rec := neSiblingSearchFake(t, map[string]string{neHsuAlbumQuery: neHsuChosenOnly}, neHsuSearch,
		map[string]string{"28785916": neSiblingLyric()}, nil)
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	info := resolveNeteaseInfo(ctx, "许志安", neHsuTitle, neHsuAlbum, 282)
	if info.Lyrics != neSiblingLRC || info.YRC != neSiblingYRC || info.TrackFoundNoLyrics {
		t.Fatalf("该从补搜结果里拿到兄弟条目的词: lyrics=%q yrc=%q noLyrics=%v", info.Lyrics, info.YRC, info.TrackFoundNoLyrics)
	}
	if info.SongID != 536937121 || !strings.HasSuffix(info.SongURL, "id=536937121") || info.Album != neHsuAlbum {
		t.Errorf("身份该还是挑中那条: id=%d url=%q album=%q", info.SongID, info.SongURL, info.Album)
	}
	searches, fetched := rec.joined()
	if searches != neHsuAlbumQuery+" | "+neHsuSiblingQuery {
		t.Errorf("搜索 = %s,该是带专辑名那条、再补搜一次「歌手 歌名」", searches)
	}
	if fetched != "536937121,28785916" {
		t.Errorf("取词 = %s", fetched)
	}
	if !sub.complete(ctx) {
		t.Error("补搜问成了,这份结果该算完整")
	}
}

// 这一轮的结果里已有兄弟条目就不补搜,兄弟条目都没词也不补。
func TestResolveNeteaseInfoNoSiblingSearchWhenBatchHasSibling(t *testing.T) {
	cases := []struct {
		name, wantFetched string
		lyrics            map[string]string
	}{
		{"兄弟条目有词", "536937121,28785916", map[string]string{"28785916": neSiblingLyric()}},
		{"兄弟条目都没词", "536937121,28785916,28732325", nil},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rec := neSiblingSearchFake(t, nil, neHsuSearch, c.lyrics, nil)
			resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
			searches, fetched := rec.joined()
			if searches != neHsuAlbumQuery {
				t.Errorf("搜索 = %s,批里有兄弟条目不该补搜", searches)
			}
			if fetched != c.wantFetched {
				t.Errorf("取词 = %s, want %s", fetched, c.wantFetched)
			}
		})
	}
}

// 一轮最多补搜一次:补搜结果里的兄弟条目都没词时不再搜;「歌手 歌名」这一轮已经问过时不补。
func TestResolveNeteaseInfoSiblingSearchAtMostOnce(t *testing.T) {
	t.Run("补搜结果都没词", func(t *testing.T) {
		siblingsNoLyrics := `{"code":200,"result":{"songs":[` +
			neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `,` +
			neHsuSong(1, neHsuTitle, "A", 281933) + `,` +
			neHsuSong(2, neHsuTitle, "B", 281800) + `,` +
			neHsuSong(3, neHsuTitle, "C", 281700) + `]}}`
		rec := neSiblingSearchFake(t, map[string]string{neHsuAlbumQuery: neHsuChosenOnly}, siblingsNoLyrics, nil, nil)
		info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
		searches, fetched := rec.joined()
		if searches != neHsuAlbumQuery+" | "+neHsuSiblingQuery {
			t.Errorf("搜索 = %s,只补搜一次", searches)
		}
		if fetched != "536937121,1,2" {
			t.Errorf("取词 = %s,补搜结果同样最多再取 2 条", fetched)
		}
		if !info.TrackFoundNoLyrics || info.Lyrics != "" {
			t.Errorf("都没词时照旧判有曲无词: noLyrics=%v lyrics=%q", info.TrackFoundNoLyrics, info.Lyrics)
		}
	})
	t.Run("这条检索词问过了", func(t *testing.T) {
		const album = "Other Album"
		rec := neSiblingSearchFake(t, nil, neHsuChosenOnly, nil, nil)
		resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, album, 282)
		searches, fetched := rec.joined()
		want := "许志安 " + neHsuTitle + " " + album + " | " + neHsuSiblingQuery + " | " + neHsuTitle + " 许志安"
		if searches != want {
			t.Errorf("搜索 = %s, want %s(「歌手 歌名」问过就不补)", searches, want)
		}
		if fetched != "536937121" {
			t.Errorf("取词 = %s", fetched)
		}
	})
}

// 补搜在每个主机上都是传输层失败(断网):不再往下退别的搜索路径、不取词,这份结果记成没问成(不进缓存)。
func TestResolveNeteaseInfoSiblingSearchStopsWhenOffline(t *testing.T) {
	var down atomic.Bool
	rec := neSiblingSearchFake(t, map[string]string{neHsuAlbumQuery: neHsuChosenOnly}, neHsuSearch,
		map[string]string{"28785916": neSiblingLyric()}, func() { down.Store(true) })
	base := sharedLyricSourceTransport()
	var downDials atomic.Int32
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if down.Load() {
				downDials.Add(1)
				return nil, &net.DNSError{Err: "no such host", Name: addr, IsNotFound: true}
			}
			return base.DialContext(ctx, network, addr)
		},
		TLSClientConfig:   base.TLSClientConfig,
		DisableKeepAlives: true,
	})
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	info := resolveNeteaseInfo(ctx, "许志安", neHsuTitle, neHsuAlbum, 282)
	if got := downDials.Load(); got != int32(len(neteaseHosts)) {
		t.Errorf("断网后该只拨补搜第一条路径的各个主机(%d 次), got %d", len(neteaseHosts), got)
	}
	searches, fetched := rec.joined()
	if searches != neHsuAlbumQuery || fetched != "536937121" {
		t.Errorf("断网后不该再搜到、取词: searches=%s fetched=%s", searches, fetched)
	}
	if info.SongID != 536937121 || info.Lyrics != "" {
		t.Errorf("身份照旧、没有词: id=%d lyrics=%q", info.SongID, info.Lyrics)
	}
	if sub.complete(ctx) {
		t.Error("补搜没问成,这份结果不该算完整")
	}
}

// 补搜结果里没有合格的兄弟条目(时长差超 0.5 秒、歌手对不上、现场版):不取词、不换。
func TestResolveNeteaseInfoSiblingSearchWithoutQualifiedSibling(t *testing.T) {
	other := strings.Replace(neHsuSong(5, neHsuTitle, "惊喜交集17首", 281933), "许志安", "别的歌手", 1)
	noQualified := `{"code":200,"result":{"songs":[` +
		neHsuSong(536937121, neHsuTitle, neHsuAlbum, 281933) + `,` +
		neHsuSong(28785916, neHsuTitle, "惊喜交集17首", 281933+600) + `,` +
		neHsuSong(4, neHsuTitle, "许志安演唱会2004", 281933) + `,` +
		other + `]}}`
	rec := neSiblingSearchFake(t, map[string]string{neHsuAlbumQuery: neHsuChosenOnly}, noQualified,
		map[string]string{"28785916": neSiblingLyric(), "4": neSiblingLyric(), "5": neSiblingLyric()}, nil)
	info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
	searches, fetched := rec.joined()
	if searches != neHsuAlbumQuery+" | "+neHsuSiblingQuery || fetched != "536937121" {
		t.Errorf("该补搜一次、不为不合格的条目取词: searches=%s fetched=%s", searches, fetched)
	}
	if info.Lyrics != "" || !info.TrackFoundNoLyrics || info.SongID != 536937121 {
		t.Errorf("不该换词: lyrics=%q noLyrics=%v id=%d", info.Lyrics, info.TrackFoundNoLyrics, info.SongID)
	}
}

// 本机曲库认出的身份本来不搜:挑中那条没词时照样补搜一次,只换歌词,身份、本机来源标记不变。
func TestResolveNeteaseInfoLocalIdentitySearchesForSibling(t *testing.T) {
	resetNeteaseLocalIndex(t, writeTestNeteaseDB(t, []string{neteaseTestTrack("536937121", neHsuTitle, "许志安", neHsuAlbum, 281933)}))
	rec := neSiblingSearchFake(t, nil, neHsuSearch, map[string]string{"28785916": neSiblingLyric()}, nil)
	info := resolveNeteaseInfo(qqRoundCtx(), "许志安", neHsuTitle, neHsuAlbum, 282)
	searches, fetched := rec.joined()
	if searches != neHsuSiblingQuery || fetched != "536937121,28785916" {
		t.Errorf("本机身份该补搜一次、换兄弟条目取词: searches=%s fetched=%s", searches, fetched)
	}
	if !info.FromLocalClient || info.SongID != 536937121 || !strings.HasSuffix(info.SongURL, "id=536937121") || info.Album != neHsuAlbum {
		t.Errorf("身份该还是本机曲库那条: local=%v id=%d url=%q album=%q", info.FromLocalClient, info.SongID, info.SongURL, info.Album)
	}
	if info.Lyrics != neSiblingLRC || info.YRC != neSiblingYRC {
		t.Errorf("该换到兄弟条目的词: lyrics=%q yrc=%q", info.Lyrics, info.YRC)
	}
}
