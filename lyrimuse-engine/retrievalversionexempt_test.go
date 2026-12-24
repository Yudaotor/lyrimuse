package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// Michael Jackson《Beat It (Single Version)》(Apple Music,《Number Ones》,258.196 秒)。Deezer 搜出来 7 条同一 ISRC
// USSM19902990、都是 258 秒;《Number Ones》那条(13129200)歌名不带后缀,打分层的豁免认它,检索层也要放它进打分。
const (
	beatItArtist = "Michael Jackson"
	beatItTitle  = "Beat It (Single Version)"
	beatItAlbum  = "Number Ones"
	beatItSecs   = 258.196
)

func TestDeezerBeatItSingleVersionPassesRetrieval(t *testing.T) {
	track := func(id int64, title, album string, secs int) deezerTrack {
		var tr deezerTrack
		tr.ID, tr.Title, tr.Duration, tr.ISRC = id, title, secs, "USSM19902990"
		tr.Artist.Name, tr.Album.Title = beatItArtist, album
		return tr
	}
	if s := deezerCandidateScore(track(13129200, "Beat It", "Number Ones", 258), beatItArtist, beatItTitle, beatItAlbum, beatItSecs); s < 0 {
		t.Errorf("《Number Ones》同一录音(258 秒,差 0.08%%)应进打分,得分 %d", s)
	}
	// 时长差 3%:同专辑也可能是另一个剪辑,不豁免。
	if s := deezerCandidateScore(track(13129200, "Beat It", "Number Ones", 250), beatItArtist, beatItTitle, beatItAlbum, beatItSecs); s >= 0 {
		t.Errorf("同专辑但时长差 3%% 不该豁免,得分 %d", s)
	}
	// 同一 ISRC、同样 258 秒,专辑对不上(《Thriller》):豁免的专辑那道门不过,照旧扔掉。
	if s := deezerCandidateScore(track(1, "Beat It", "Thriller", 258), beatItArtist, beatItTitle, beatItAlbum, beatItSecs); s >= 0 {
		t.Errorf("《Thriller》专辑对不上不该豁免,得分 %d", s)
	}
	// 本地时长未知:豁免第①门查不了,照旧扔掉。
	if s := deezerCandidateScore(track(13129200, "Beat It", "Number Ones", 258), beatItArtist, beatItTitle, beatItAlbum, 0); s >= 0 {
		t.Errorf("本地时长未知不该豁免,得分 %d", s)
	}

	// Billie Jean 单曲版对《Vision》里的视频版:差 2.9%,是另一个剪辑。歌名不带后缀的本地照收,说明扔掉它的只是版本闸。
	bj := track(2, "Billie Jean", "Michael Jackson's Vision", 303)
	bjAlbum := "Michael Jackson's This Is It (The Music That Inspired the Movie)"
	if s := deezerCandidateScore(bj, beatItArtist, "Billie Jean (Single Version)", bjAlbum, 294.251); s >= 0 {
		t.Errorf("Billie Jean 视频版(差 2.9%%)不该豁免,得分 %d", s)
	}
	if s := deezerCandidateScore(bj, beatItArtist, "Billie Jean", bjAlbum, 294.251); s < 0 {
		t.Errorf("对照:本地不带后缀时这条该过闸,得分 %d", s)
	}

	// Tears for Fears《Everybody Wants To Rule The World (Single Version)》对 88845911(《Songs From The Big Chair (Deluxe)》,
	// 251 秒,差 0.6%)。
	var tff deezerTrack
	tff.ID, tff.Title, tff.Duration = 88845911, "Everybody Wants To Rule The World", 251
	tff.Artist.Name, tff.Album.Title = "Tears For Fears", "Songs From The Big Chair (Deluxe)"
	if s := deezerCandidateScore(tff, "Tears For Fears", "Everybody Wants To Rule The World (Single Version)",
		"Songs From The Big Chair (Super Deluxe)", 252.6356); s < 0 {
		t.Errorf("Tears for Fears 同一录音应进打分,得分 %d", s)
	}

	// 豁免只认「single version」这类纯命名差异:(Edit) 同专辑、时长差 0.03% 照旧扔掉(ABBA,QQ 留痕里的真实一对)。
	var edit deezerTrack
	edit.ID, edit.Title, edit.Duration = 3, "The Name Of The Game (Edit)", 238
	edit.Artist.Name, edit.Album.Title = "ABBA", "Thank You For The Music"
	if s := deezerCandidateScore(edit, "ABBA", "The Name Of The Game", "Thank You For The Music", 238.067); s >= 0 {
		t.Errorf("(Edit) 不在豁免里,得分 %d", s)
	}
}

// 每一道拿得到候选时长的检索版本闸都带同一次录音的豁免:同专辑、时长差 ≤1% 的放行;同专辑差 3%、专辑对不上的照旧扔掉。
func TestRetrievalVersionGatesExemptSameRecording(t *testing.T) {
	type cand struct {
		title, album string
		secs         float64
	}
	same := cand{"Beat It", "Number Ones", 258}
	cases := []struct {
		name string
		c    cand
		want bool
	}{
		{"同专辑 0.08%", same, true},
		{"同专辑 3%", cand{"Beat It", "Number Ones", 250.5}, false},
		{"专辑对不上", cand{"Beat It", "Thriller", 258}, false},
	}
	a, title, album, local := beatItArtist, beatItTitle, beatItAlbum, beatItSecs
	sources := map[string]func(c cand) bool{
		"deezer": func(c cand) bool {
			var tr deezerTrack
			tr.ID, tr.Title, tr.Duration = 1, c.title, int(c.secs)
			tr.Artist.Name, tr.Album.Title = a, c.album
			return deezerCandidateScore(tr, a, title, album, local) >= 0
		},
		"zing": func(c cand) bool {
			it := zingSearchItem{EncodeID: "Z1", Title: c.title, ArtistsNames: a, Duration: c.secs, HasLyric: true}
			it.Album.Title = c.album
			return zingCandidateScore(it, a, title, album, local) >= 0
		},
		"kuwo": func(c cand) bool {
			it := kuwoSearchItem{MusicRID: "MUSIC_1", SongName: c.title, Artist: a, Album: c.album, Duration: formatSecs(c.secs)}
			return kuwoCandidateScore(it, a, title, album, local) >= 0
		},
		"genie": func(c cand) bool {
			it := genieSearchItem{SongID: 1, Name: genieText{c.title}, Artist: genieText{a}, Album: genieText{c.album}}
			it.Duration.Time, it.Service.Lyrics = c.secs, "Y"
			return genieCandidateScore(it, a, title, album, local) >= 0
		},
		"applemusic": func(c cand) bool {
			s := applemusicSong{ID: "1"}
			s.Attributes.Name, s.Attributes.ArtistName, s.Attributes.AlbumName = c.title, a, c.album
			s.Attributes.DurationInMillis, s.Attributes.HasLyrics = int(c.secs*1000), true
			return applemusicCandidateScore(s, a, title, album, local) >= 0
		},
		"twostage": func(c cand) bool {
			ok, _ := twoStageGate(twoStageTrack{Title: title, Artist: a, Album: album, DurationSecs: local},
				TrackItem{ID: "1", Title: c.title, Artist: a, Album: c.album, DurationSecs: c.secs})
			return ok
		},
		"migu": func(c cand) bool {
			return miguCandidateScore(miguItem(c.title, a, c.album, c.secs), a, title, album, local) >= 0
		},
		"migu-alias": func(c cand) bool {
			// 登记名过不了歌名闸、别名跟本地歌名同名的那一档;版本闸按登记名判。
			it := miguItem(c.title, a, c.album, c.secs)
			it.SongAliasName = title
			return miguAliasCandidate(it, a, title, album, local)
		},
		"vibe": func(c cand) bool {
			it := vibeSearchItem{TrackID: 1, Title: c.title, Artists: []vibeArtist{{a}}, PlayTime: mmss(c.secs), HasLyric: true}
			it.Album.Title = c.album
			return vibeCandidateScore(it, a, title, album, local) >= 0
		},
		"soda": func(c cand) bool {
			return sodaCandidateScore(sodaSearchItem{ID: "1", Name: c.title, Artist: a, Album: c.album, Duration: c.secs}, a, title, album, local) >= 0
		},
		"petitlyrics": func(c cand) bool {
			s := petitSong{LyricsID: "1", LyricsType: "3", Title: c.title, Artist: a, Album: c.album, Duration: formatMillis(c.secs)}
			return petitCandidateScore(s, a, title, album, local, false) >= 0
		},
		"ytmusic": func(c cand) bool {
			_, ok := ytmusicPickSearchItem([]ytmusicParsedSearchItem{{videoID: "v", title: c.title, artist: a, album: c.album, durationSecs: c.secs}},
				a, title, album, local)
			return ok
		},
		"kugou-fallback": func(c cand) bool {
			return kugouFallbackSong([]kugouSong{{Hash: "H", SongName: c.title, SingerName: a, AlbumName: c.album, Duration: c.secs}},
				a, title, album, local) != nil
		},
		"kugou-album-duration": func(c cand) bool {
			// 「对不上的歌名」那一档:专辑对得上、时长差 1 秒内。时长差 3% 那一例时长那道门先拦下,结论一样。
			return kugouAlbumDurationSong([]kugouSong{{Hash: "H", SongName: c.title, SingerName: a, AlbumName: c.album, Duration: c.secs}},
				a, title, album, local) != nil
		},
		"qq-dash-tail": func(c cand) bool {
			items := []qqSearchItem{{Mid: "m", Name: c.title, Singer: a, Album: c.album, Interval: c.secs}}
			return len(qqDashTailCandidates(items, "", "Beat It - Single Version", album, local, func(string) bool { return true }, false)) > 0
		},
		"qq-album-duration": func(c cand) bool {
			items := []qqSearchItem{{Mid: "m", Name: c.title, Singer: a, Album: c.album, Interval: c.secs}}
			return len(qqAlbumDurationCandidates(items, a, title, album, local)) > 0
		},
		"qq-sibling": func(c cand) bool {
			items := []qqSearchItem{{Mid: "chosen", Name: "Beat It", Singer: a, Album: "Number Ones", Interval: 258},
				{Mid: "sib", Name: c.title, Singer: a, Album: c.album, Interval: c.secs}}
			return len(qqLyricSiblings(items, "chosen", "Beat It", c.secs, a, title, album, local)) > 0
		},
		"netease-lyric-only": func(c cand) bool {
			return neteaseLyricOnlyPick([]neSearchSong{neSong(1, c.title, a, c.album, c.secs)}, a, title, album, local) != nil
		},
		"netease-sibling": func(c cand) bool {
			chosen := neSong(1, "Beat It", a, "Number Ones", c.secs)
			return len(neteaseLyricSiblings([]neSearchSong{chosen, neSong(2, c.title, a, c.album, c.secs)}, &chosen, a, title, album, local)) > 0
		},
		"lrclib": func(c cand) bool {
			it := lrclibSearchItem{TrackName: c.title, ArtistName: a, AlbumName: c.album, Duration: c.secs, SyncedLyrics: "[00:01.00]They told him\n[00:05.00]Do not you ever come around here\n[00:09.00]Do not want to see your face\n[00:13.00]You better disappear"}
			best, _ := pickLRCLIBSearchResultDetailed([]lrclibSearchItem{it}, a, title, album, local, false)
			return best != nil
		},
	}
	names := make([]string, 0, len(sources))
	for n := range sources {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		for _, c := range cases {
			if got := sources[n](c.c); got != c.want {
				t.Errorf("%s / %s:过闸 = %v,想要 %v", n, c.name, got, c.want)
			}
		}
	}
}

func formatSecs(secs float64) string { return strconv.FormatFloat(secs, 'f', -1, 64) }

func formatMillis(secs float64) string { return strconv.FormatFloat(secs*1000, 'f', 0, 64) }

func mmss(secs float64) string {
	s := int(secs + 0.5)
	return fmt.Sprintf("%02d:%02d", s/60, s%60)
}

func miguItem(name, artist, album string, secs float64) miguSearchItem {
	it := miguSearchItem{Name: name, LyricURL: "https://example.invalid/x.lrc", duration: secs}
	it.Singers = append(it.Singers, struct {
		Name string `json:"name"`
	}{artist})
	it.Albums = append(it.Albums, struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	}{"1", album})
	return it
}

func neSong(id int64, name, artist, album string, secs float64) neSearchSong {
	s := neSearchSong{ID: id, Name: name, Duration: secs * 1000}
	s.Artists = append(s.Artists, struct {
		Name string `json:"name"`
	}{artist})
	s.Album.Name = album
	return s
}

// 检索层的版本闸要么走 versionTagsRejected(带同一次录音的豁免,跟打分层一致),要么列在这里、写明为什么不能带:
// 新接的源直接调 versionTagsMismatch 会在这里红。见 09 章决策 458。
var retrievalVersionGateExemptionWaivers = map[string]string{
	"match.go:versionTagsRejected":                            "就是带豁免的那道闸本身",
	"match.go:lyricRecordingTriangleMatches":                  "歌手对不上时的三角认亲,第④门有意不跨版本",
	"megalobiz.go:megalobizCandidate":                         "Megalobiz 没有专辑,豁免的专辑那道门过不了",
	"unison.go:unisonIdentityFits":                            "TTML 自报的时长多是最后一句唱完的时刻,不是曲长,证明不了同一次录音;LRC、纯文本没有时长",
	"kugou.go:kugouKeywordCandidate":                          "不带 hash 查回的歌词候选没有专辑",
	"sodasuggest.go:sodaSuggestFound":                         "只决定要不要再换联想词,不是闸;本地专辑不传",
	"sodapreview.go:noteSodaSearchFullLengths":                "记整首时长用,没有本地时长",
	"sodapreview.go:sodaPickPreview":                          "播放器报的是试听段长度,不能跟整首比",
	"inferredidentity.go:pickInferredIdentity":                "推断身份,本地专辑不传",
	"netease.go:sameVersionAlbumTracks":                       "按专辑名反查歌名,专辑曲目没有专辑名",
	"neteaselinkcheck.go:neteaseLinkMismatch":                 "链接核对,不是歌词检索;已经要求时长对不上",
	"apple.go:appleOtherVersion":                              "Apple 链接,版本词对不上时长再近也不认(03 章决策 64)",
	"apple.go:appleCreditAlternative":                         "Apple 链接的署名替代,同上",
	"applestorefrontpick.go:appleStorefrontPickContradiction": "原产地商店认版本,不是歌词检索",
	"recordingisrc.go:recordingISRCsFromScored":               "ISRC 记成哪一级,不是检索闸",
	"recordingisrc.go:appleSweepISRCLevel":                    "ISRC 记成哪一级,不是检索闸",
	"amllindex.go:lookup":                                     "AMLL 索引条目没有时长",
	"kugoulocal.go:kugouLocalTitleMatches":                    "本机酷狗缓存按歌名认,没有时长和专辑",
	"verifiedtitleversion.go:applyVerifiedTitleVersion":       "打分前的批级标记,不是检索闸",
}

func TestRetrievalVersionGatesUseSameRecordingExemption(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	found := map[string]bool{}
	fset := token.NewFileSet()
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		src, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(src), "versionTagsMismatch(") {
			continue
		}
		file, err := parser.ParseFile(fset, f, src, 0)
		if err != nil {
			t.Fatal(err)
		}
		for _, d := range file.Decls {
			fn, ok := d.(*ast.FuncDecl)
			if !ok || fn.Body == nil {
				continue
			}
			ast.Inspect(fn.Body, func(n ast.Node) bool {
				call, ok := n.(*ast.CallExpr)
				if !ok {
					return true
				}
				if id, ok := call.Fun.(*ast.Ident); ok && id.Name == "versionTagsMismatch" {
					key := f + ":" + fn.Name.Name
					found[key] = true
					if _, ok := retrievalVersionGateExemptionWaivers[key]; !ok {
						t.Errorf("%s 直接调 versionTagsMismatch:拿得到候选时长的检索闸改用 versionTagsRejected;确实不能带豁免的登记进 retrievalVersionGateExemptionWaivers 并写明理由", key)
					}
				}
				return true
			})
		}
	}
	for key := range retrievalVersionGateExemptionWaivers {
		if !found[key] {
			t.Errorf("retrievalVersionGateExemptionWaivers 里的 %s 已经不直接调 versionTagsMismatch,删掉这一条", key)
		}
	}
}
