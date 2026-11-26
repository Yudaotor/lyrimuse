package main

import (
	"io"
	"net/http"
	"os"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// 网易云 / QQ 递给 AMLL 的曲目 ID:挑中那条是另一次录音(时长差超 12%,或者重录标记对不上)时 AMLL 不按它取词。见 09 章决策 466。

// qqHandoffResult:QQ 这一轮递出来的曲目 ID,以及整行接口收到第一个请求时 ID 递出来没有。
type qqHandoffResult struct {
	id, published, beforeLyric bool
	value                      string
}

// qqHandoffRound:按 hit 那一条搜、挑中它,跑一轮 QQ,看递给 AMLL 的是什么。
func qqHandoffRound(t *testing.T, hit qqParityHit, q ProviderQuery, env RoundEnv) qqHandoffResult {
	t.Helper()
	resetQQParityState(t)
	slot := &roundTrackID{done: make(chan struct{})}
	env.granted |= privTrackIDPublish
	env.ownTrackID = slot
	var seen, early atomic.Bool
	sf := qqSiblingFake{
		search: qqSiblingSearch(hit),
		line:   map[string]string{hit.mid: qqSiblingLine(qqTestLRC)},
		onLyric: func() {
			if !seen.Swap(true) {
				_, done := publishedTrackID(slot)
				early.Store(done)
			}
		},
	}
	sf.install(t)
	qqProvider{}.Resolve(qqRoundCtx(), q, env)
	v, done := publishedTrackID(slot)
	return qqHandoffResult{published: done, beforeLyric: early.Load(), value: v}
}

// QQ 挑中那条的时长过不了 qqLyricDurationFits 时递空串;挑中那条自带时长的,取词之前就递;没带时长的等单曲详情读到时长再递。
// 真实数据:惠威T200A试音碟版《Hotel California》本地 258 秒,QQ 挑中录音室版 391 秒那条(003gRfTV272GzH,索引里有);
// hanji《Burn Me Down》两份本地(151 秒、236.7 秒),QQ 挑中 151 秒那条。
func TestQQHandsAMLLOnlyFittingRecordings(t *testing.T) {
	hotel := qqParityHit{"003gRfTV272GzH", "Hotel California", "Eagles", "Hotel California", 391}
	burn := qqParityHit{"0010H7HS0Hn5eE", "Burn Me Down", "hanji", "Burn Me Down", 151}
	hotelQ := ProviderQuery{Artist: "Eagles", Title: "Hotel California", SourceTitle: "Hotel California", Album: "惠威T200A试音碟"}
	burnQ := ProviderQuery{Artist: "hanji", Title: "Burn Me Down", SourceTitle: "Burn Me Down", Album: "Burn Me Down"}
	for _, c := range []struct {
		name  string
		hit   qqParityHit
		q     ProviderQuery
		local float64
		want  string
	}{
		{"惠威版 258 秒对录音室版 391 秒", hotel, hotelQ, 258.026, ""},
		{"不知道本地时长", hotel, hotelQ, 0, hotel.mid},
		{"Burn Me Down 151 秒", burn, burnQ, 151, burn.mid},
		{"Burn Me Down~dur2 236.7 秒", burn, burnQ, 236.712005, ""},
		{"本地长 11.9%", burn, burnQ, 151 / (1 - 0.119), burn.mid},
		{"本地长 12.1%", burn, burnQ, 151 / (1 - 0.121), ""},
	} {
		c.q.DurationSecs = c.local
		got := qqHandoffRound(t, c.hit, c.q, RoundEnv{})
		if !got.published || got.value != c.want {
			t.Errorf("%s:递 %q(递了=%v),期望 %q", c.name, got.value, got.published, c.want)
		}
		if !got.beforeLyric {
			t.Errorf("%s:挑中那条自带时长,该在取词之前递", c.name)
		}
	}

	// 搜索结果没带时长(smartbox 那一路):单曲详情报 200 秒,取词时读到之后才递。
	noDur := qqParityHit{"chosen", "Song", "Band", "A", 0}
	for _, c := range []struct {
		name  string
		local float64
		want  string
	}{
		{"详情 200 秒对本地 200 秒", 200, "chosen"},
		{"详情 200 秒对本地 258 秒", 258, ""},
	} {
		got := qqHandoffRound(t, noDur, ProviderQuery{Artist: "Band", Title: "Song", SourceTitle: "Song", Album: "A", DurationSecs: c.local}, RoundEnv{})
		if !got.published || got.value != c.want {
			t.Errorf("%s:递 %q(递了=%v),期望 %q", c.name, got.value, got.published, c.want)
		}
		if got.beforeLyric {
			t.Errorf("%s:挑中那条没带时长,不该在读到详情之前递", c.name)
		}
	}

	// QQ 音乐在放、本地是 60 秒试听:跟 QQ 自己交词同一个口径,放过。
	playingFor(t, playerQQMusic)
	q := hotelQ
	q.DurationSecs = 60
	got := qqHandoffRound(t, qqParityHit{hotel.mid, hotel.name, hotel.singer, hotel.album, 391}, q,
		RoundEnv{ForPlayingTrack: true, granted: privLocalClientIdentity})
	if got.value != hotel.mid {
		t.Errorf("QQ 音乐试听该照递:%q", got.value)
	}
	if qqAMLLTrackID("", 200, 200, RoundEnv{}) != "" {
		t.Error("没挑中时递空串")
	}
}

// 网易云挑中那条的时长跟本地对不上 sourceDurationFits 时递空串,Resolve 递的就是它。真实数据:邓紫棋《于是》本地 270 秒、
// 网易云 36198060 报 229.88 秒(差 14.9%);同一首《新的心跳》那份本地 229.88 秒;hanji《Burn Me Down》~dur2 236.7 秒对
// 网易云 2051980983 的 151.4 秒。
func TestNeteaseHandsAMLLOnlyFittingRecordings(t *testing.T) {
	yushi := neteaseInfo{SongID: 36198060, DurationSecs: 229.88}
	burn := neteaseInfo{SongID: 2051980983, DurationSecs: 151.384}
	for _, c := range []struct {
		name  string
		info  neteaseInfo
		local float64
		want  string
	}{
		{"于是 270 秒", yushi, 270, ""},
		{"于是《新的心跳》229.88 秒", yushi, 229.8800048828125, "36198060"},
		{"Burn Me Down~dur2", burn, 236.712005, ""},
		{"Burn Me Down 151 秒", burn, 151, "2051980983"},
		{"本地长 11.9%", burn, 151.384 / (1 - 0.119), "2051980983"},
		{"本地长 12.1%", burn, 151.384 / (1 - 0.121), ""},
		{"本地短 12.1%", burn, 151.384 * (1 - 0.121), ""},
		{"不知道本地时长", yushi, 0, "36198060"},
		{"网易云没报时长", neteaseInfo{SongID: 36198060}, 270, "36198060"},
		{"没搜到", neteaseInfo{DurationSecs: 229.88}, 229.88, ""},
	} {
		if got := neteaseAMLLTrackID(c.info, c.local); got != c.want {
			t.Errorf("%s:递 %q,期望 %q", c.name, got, c.want)
		}
	}
	src := goFuncSource(t, "netease.go", "(p neteaseProvider) Resolve")
	if !containsCode(src, "env.PublishTrackID(neteaseAMLLTrackID(info, q.DurationSecs))") || strings.Count(src, "PublishTrackID(") != 1 {
		t.Error("网易云递给 AMLL 的 ID 要过 neteaseAMLLTrackID,而且只递这一处")
	}
}

// amllNamedTTML:head 登记 titles / albums 的一份 TTML,正文同 amllTestTTML。
func amllNamedTTML(titles, albums []string) string {
	var b strings.Builder
	b.WriteString(`<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:amll="http://www.example.com/ns/amll"><head><metadata>`)
	for _, v := range titles {
		b.WriteString(`<amll:meta key="musicName" value="` + v + `"/>`)
	}
	for _, v := range albums {
		b.WriteString(`<amll:meta key="album" value="` + v + `"/>`)
	}
	b.WriteString(`</metadata></head><body><div><p begin="00:10.000" end="00:12.000"><span begin="00:10.000" end="00:12.000">第一句</span></p>` +
		`<p begin="03:00.000" end="03:02.000"><span begin="03:00.000" end="03:02.000">最后一句</span></p></div></body></tt>`)
	return b.String()
}

// 按网易云 / QQ 递来的 ID 取到的,head 登记的歌名专辑跟本地一边带重录标记、一边不带时不要;Apple / Spotify 的播放 ID 不比。
// 真实索引条目:Taylor Swift《We Are Never Ever Getting Back Together》原版(qq 0035Wt4C2XxdF9、ncm 2320159),
// 《Out Of The Woods (Taylor's Version)》(qq 002oPThR0izI52、spotify 045ZeOHPIzhxxsm8bq5kyE)。
func TestAMLLIDPathChecksRerecording(t *testing.T) {
	original := amllIndexEntry{Titles: []string{"We Are Never Ever Getting Back Together"}, Artists: []string{"Taylor Swift"},
		Albums: []string{"We Are Never Ever Getting Back Together", "Red", "Red (Deluxe Edition)"},
		NCM:    []string{"2320159"}, QQ: []string{"0035Wt4C2XxdF9"}}
	tv := amllIndexEntry{Titles: []string{"Out Of The Woods (Taylor's Version)"}, Artists: []string{"Taylor Swift"},
		Albums: []string{"1989 (Taylor's Version)", "1989 (Taylor's Version) (Deluxe)"}, ISRCs: []string{"USUG12306675"},
		Spotify: []string{"045ZeOHPIzhxxsm8bq5kyE", "1OcSfkeCg9hRC2sFKB4IMJ"}, NCM: []string{"2094488215", "2092285038"},
		QQ: []string{"002oPThR0izI52"}}
	files := map[string]string{
		"/qq-lyrics/0035Wt4C2XxdF9.ttml":              amllNamedTTML(original.Titles, original.Albums),
		"/ncm-lyrics/2320159.ttml":                    amllNamedTTML(original.Titles, original.Albums),
		"/qq-lyrics/002oPThR0izI52.ttml":              amllNamedTTML(tv.Titles, tv.Albums),
		"/spotify-lyrics/045ZeOHPIzhxxsm8bq5kyE.ttml": amllNamedTTML(tv.Titles, tv.Albums),
	}
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		for path, body := range files {
			if strings.HasSuffix(target, path) {
				_, _ = io.WriteString(w, body)
				return
			}
		}
		w.WriteHeader(http.StatusNotFound)
	})
	amllTestStore(t, append(amllFillerEntries(), original, tv), time.Now(), time.Now)
	for _, c := range []struct {
		name string
		q    amllQuery
		want string // 取到时的平台目录,空 = 没取到
	}{
		{"重录版本地、QQ 递原版", amllQuery{qqID: "0035Wt4C2XxdF9", artist: "Taylor Swift",
			title: "We Are Never Ever Getting Back Together (Taylor's Version)", album: "Red (Taylor's Version)"}, ""},
		{"重录版本地、网易云递原版", amllQuery{neteaseID: "2320159", title: "We Are Never Ever Getting Back Together (Taylor’s Version)"}, ""},
		{"原版本地、QQ 递原版", amllQuery{qqID: "0035Wt4C2XxdF9", title: "We Are Never Ever Getting Back Together", album: "Red"}, "qq-lyrics"},
		{"原版本地、QQ 递重录版", amllQuery{qqID: "002oPThR0izI52", title: "Out Of The Woods", album: "1989"}, ""},
		{"重录版本地、QQ 递重录版", amllQuery{qqID: "002oPThR0izI52", title: "Out Of The Woods (Taylor's Version)", album: "1989 (Taylor's Version)"}, "qq-lyrics"},
		{"原版本地、Spotify 播放 ID 不比", amllQuery{spotifyTrackID: "045ZeOHPIzhxxsm8bq5kyE", qqID: "002oPThR0izI52", title: "Out Of The Woods", album: "1989"}, "spotify-lyrics"},
		{"不知道本地歌名(补背景人声)不比", amllQuery{qqID: "002oPThR0izI52"}, "qq-lyrics"},
	} {
		r := amllLyric(qqRoundCtx(), c.q)
		if r.platform != c.want || (c.want == "") != r.empty() {
			t.Errorf("%s:取到 %q(空=%v),期望 %q", c.name, r.platform, r.empty(), c.want)
		}
	}
}

// head 登记的歌名、专辑原样取出(真实 TTML:周杰伦《一路向北》,qq-lyrics/001xd0HI0X9GNq)。
func TestAMLLHeadNames(t *testing.T) {
	raw, err := os.ReadFile("testdata/amll/qq-001xd0HI0X9GNq.ttml")
	if err != nil {
		t.Fatal(err)
	}
	r, ok := parseAMLLTTMLFor(string(raw), "")
	if !ok || !slices.Equal(r.headTitles, []string{"一路向北"}) || !slices.Equal(r.headAlbums, []string{"11月的萧邦"}) {
		t.Fatalf("head 的歌名专辑:%v %v %v", ok, r.headTitles, r.headAlbums)
	}
	if r.rerecordingMismatch("一路向北", "11月的萧邦") || !r.rerecordingMismatch("一路向北 (Taylor's Version)", "") {
		t.Error("重录标记按 head 的歌名专辑比")
	}
	// 只有专辑带标记(真实索引条目:《Love Story》,专辑《Fearless (Taylor's Version)》);本地歌名跟 head 的歌名对不上
	// (跨语言写法)时拿 head 登记的全部歌名比。
	loveStory := amllResult{headTitles: []string{"Love Story"}, headAlbums: []string{"Fearless (Taylor's Version)"}}
	if !loveStory.rerecordingMismatch("Love Story", "Fearless") || loveStory.rerecordingMismatch("Love Story (Taylor's Version)", "Fearless (Taylor's Version)") {
		t.Error("专辑带重录标记的那份,本地原版专辑要挡、重录版专辑放过")
	}
	woods := amllResult{headTitles: []string{"Out Of The Woods (Taylor's Version)"}}
	if !woods.rerecordingMismatch("走出森林", "") {
		t.Error("本地歌名对不上 head 的任何一个时,按 head 登记的全部歌名找重录标记")
	}
	titles, albums := amllHeadNames([]ttmlMeta{{"musicName", " A "}, {"album", ""}, {"musicName", "B"}, {"artists", "X"}, {"album", "C"}})
	if !slices.Equal(titles, []string{"A", "B"}) || !slices.Equal(albums, []string{"C"}) {
		t.Errorf("去掉空白和空值、保留顺序:%v %v", titles, albums)
	}
}
