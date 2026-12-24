package main

import (
	"context"
	"encoding/json"
	"net/http"
	neturl "net/url"
	"strings"
	"testing"
	"time"
)

// 测试用的词都是自造的:Unison 的数据许可不许把它的歌词放进公开仓库。
const (
	unisonTestPlain       = "First made-up line\nSecond made-up line\nThird made-up line"
	unisonTestLRC         = "[00:01.00]First made-up line\n[00:04.00]Second made-up line\n[00:07.00]Third made-up line"
	unisonTestEnhanced    = "[00:01.00]<00:01.00>First <00:01.50>line<00:02.00>\n[00:04.00]<00:04.00>Second <00:04.50>line<00:05.00>\n[00:07.00]<00:07.00>Third <00:07.50>line<00:08.00>"
	unisonTestSRT         = "1\n00:00:01,000 --> 00:00:02,000\nFirst made-up line\n\n2\n00:00:04,000 --> 00:00:05,000\nSecond made-up line"
	unisonTestOneLineTTML = `<tt xmlns="http://www.w3.org/ns/ttml"><body dur="9.000"><div><p begin="1.000" end="3.000">Only line</p></div></body></tt>`
	unisonTestReadingTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word" xml:lang="ja"><body dur="9.000"><div begin="1.000" end="9.000"><p begin="1.000" end="3.000"><span begin="1.000" end="3.000">つくったいちぎょうめ</span><span ttm:role="x-bg" begin="1.000" end="3.000"><span begin="1.000" end="3.000">BG1</span></span></p><p begin="4.000" end="6.000"><span begin="4.000" end="6.000">つくったにぎょうめ</span></p><p begin="7.000" end="9.000"><span begin="7.000" end="9.000">つくったさんぎょうめ</span></p></div></body></tt>`
	unisonTestArtist      = "Paper Harbor"
	unisonTestTitle       = "Lantern Tide"
	unisonTestAlbum       = "Low Water"
)

func unisonTestData(edit func(*unisonData)) unisonData {
	d := unisonData{ID: 41, VideoID: "vid_-00001", Song: unisonTestTitle, Artist: unisonTestArtist, Album: unisonTestAlbum,
		Lyrics: unisonTestLRC, Format: "lrc", Confidence: "medium", MatchedBy: "song_artist"}
	d.Submitter.KeyID, d.Submitter.DisplayName = "abc123", "Tester One"
	if edit != nil {
		edit(&d)
	}
	return d
}

func unisonOK(t *testing.T, edit func(*unisonData)) betterLyricsFakeAnswer {
	t.Helper()
	raw, err := json.Marshal(map[string]any{"success": true, "data": unisonTestData(edit)})
	if err != nil {
		t.Fatal(err)
	}
	return betterLyricsFakeAnswer{status: 200, header: map[string]string{"ETag": `W/"e1"`}, body: string(raw)}
}

func unisonStatus(code int) betterLyricsFakeAnswer {
	return betterLyricsFakeAnswer{status: code, body: `{"success":false,"error":"x"}`}
}

func resetUnisonForTest(t *testing.T) {
	t.Helper()
	cache, answers, after := unisonCache, unisonAnswers, unisonAfter
	reset := func() { unisonSetLastFailure("") }
	unisonCache = newLyricResultCache[unisonResult]()
	unisonAnswers = newTTLCache[unisonAnswer](unisonAnswerTTL, unisonAnswerMax)
	reset()
	t.Cleanup(func() { unisonCache, unisonAnswers, unisonAfter = cache, answers, after; reset() })
}

func withUnisonFake(t *testing.T, handle func(r *http.Request) betterLyricsFakeAnswer) *betterLyricsFake {
	t.Helper()
	f := withBetterLyricsFake(t, handle)
	resetUnisonForTest(t)
	return f
}

var unisonTestLookup = unisonLookup{artist: unisonTestArtist, title: unisonTestTitle, album: unisonTestAlbum, durationSecs: 200}

func askUnison(ctx context.Context) unisonResult {
	return unisonLyric(ctx, unisonTestArtist, unisonTestTitle, unisonTestAlbum, 200)
}

// 三种格式各自认成逐字 / 逐行 / 纯文本;字幕文件、零散时间标记、空的不收。
func TestUnisonFormats(t *testing.T) {
	for name, tc := range map[string]struct {
		format, body          string
		empty, words, plain   bool
		lyricsHas, lyricsHide string
	}{
		"ttml 逐字":         {format: "ttml", body: betterLyricsTestWordTTML, words: true, lyricsHas: "Hello there"},
		"ttml 逐行":         {format: "ttml", body: betterLyricsTestLineTTML, lyricsHas: "Hello there"},
		"ttml 没有时间":       {format: "ttml", body: betterLyricsTestUntimedTTML, empty: true},
		"ttml 只有一行有时间":    {format: "ttml", body: unisonTestOneLineTTML, empty: true},
		"ttml 坏的":         {format: "ttml", body: "<tt><body>", empty: true},
		"lrc 逐行":          {format: "lrc", body: unisonTestLRC, lyricsHas: "[00:04.00]Second"},
		"lrc 逐字":          {format: "lrc", body: unisonTestEnhanced, words: true, lyricsHas: "Second line", lyricsHide: "<00:"},
		"plain":           {format: "plain", body: unisonTestPlain, plain: true, lyricsHas: "Second made-up"},
		"plain 里是 LRC":    {format: "plain", body: unisonTestLRC, lyricsHas: "[00:04.00]"},
		"plain 里是字幕":      {format: "plain", body: unisonTestSRT, empty: true},
		"plain 里零散的时间":    {format: "plain", body: "[00:01.00]Only one timed line", empty: true},
		"plain 里是 XML":    {format: "plain", body: "<tt>nope</tt>", empty: true},
		"空的":              {format: "lrc", body: " \n", empty: true},
		"开头有 BOM 的 plain": {format: "plain", body: "\ufeff" + unisonTestPlain, plain: true, lyricsHas: "First made-up"},
	} {
		r := unisonParse(tc.format, tc.body)
		if r.empty() != tc.empty || (r.yrc != "") != tc.words || r.plainOnly != tc.plain {
			t.Errorf("%s: empty=%v yrc=%v plain=%v", name, r.empty(), r.yrc != "", r.plainOnly)
		}
		if !strings.Contains(r.lyrics, tc.lyricsHas) || (tc.lyricsHide != "" && strings.Contains(r.lyrics, tc.lyricsHide)) || strings.HasPrefix(r.lyrics, "\ufeff") {
			t.Errorf("%s: 正文 %q", name, r.lyrics)
		}
	}
}

// 整条解析:请求写法对、不带凭证,出处记全(歌词页、提交者、编号、查询、ETag、核对时刻),同一首不重发。
func TestUnisonResolves(t *testing.T) {
	f := withUnisonFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return unisonOK(t, func(d *unisonData) { d.Format, d.Lyrics, d.Confidence = "ttml", betterLyricsTestWordTTML, "low" })
	})
	before := time.Now().Unix()
	r := askUnison(context.Background())
	if r.yrc == "" || !r.lowConfidence || r.title != unisonTestTitle || r.album != unisonTestAlbum {
		t.Fatalf("结果 %+v", r)
	}
	reqs := f.requests()
	if len(reqs) != 1 {
		t.Fatalf("问了 %d 次", len(reqs))
	}
	q := reqs[0]
	if q.Host != unisonSiteHost || q.URL.Path != "/lyrics" || q.Method != http.MethodGet {
		t.Errorf("请求 %s %s%s", q.Method, q.Host, q.URL)
	}
	if v := q.URL.Query(); v.Get("song") != unisonTestTitle || v.Get("artist") != unisonTestArtist || v.Get("album") != unisonTestAlbum || v.Get("duration") != "200" {
		t.Errorf("查询 %v", v)
	}
	if ua := q.Header.Get("User-Agent"); !strings.HasPrefix(ua, clientName+"/") || !strings.Contains(ua, "https://github.com/Yudaotor/lyrimuse") {
		t.Errorf("User-Agent %q", ua)
	}
	for _, h := range []string{"Authorization", "Cookie", "X-Blyrics-Api-Key", "If-None-Match"} {
		if q.Header.Get(h) != "" {
			t.Errorf("不该带 %s", h)
		}
	}
	c := r.credit
	if c.By != "unison" || c.Page != "https://unison.betterlyrics.org/song/vid_-00001" || c.Submitter != "Tester One" || c.SubmitterID != "abc123" ||
		c.ID != 41 || c.Query != q.URL.RawQuery || c.ETag != `W/"e1"` || c.CheckedAt < before || !c.recheckable() {
		t.Errorf("出处 %+v", c)
	}
	askUnison(context.Background())
	if n := len(f.requests()); n != 1 {
		t.Errorf("同一首又问了一次,共 %d", n)
	}
}

// 答了没有的(404 / 400)算问成了、存着不重问;没问成的不存。
func TestUnisonAnsweredNoneVersusFailed(t *testing.T) {
	for _, code := range []int{404, 400} {
		f := withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(code) })
		ctx, sub := withLyricSubFetch(context.Background())
		if !resolveUnison(ctx, unisonTestLookup).empty() || !sub.complete(ctx) {
			t.Errorf("%d 是答了没有", code)
		}
		n := len(f.requests())
		if askUnison(context.Background()); len(f.requests()) != n {
			t.Errorf("%d 之后又问了", code)
		}
		if unisonLastFailureNow() != "" {
			t.Errorf("%d 不是失败", code)
		}
	}
	for _, code := range []int{500, 502, 429, 503, 403} {
		f := withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(code) })
		ctx, sub := withLyricSubFetch(context.Background())
		if !resolveUnison(ctx, unisonTestLookup).empty() || sub.complete(ctx) {
			t.Errorf("%d 是没问成", code)
		}
		if n := len(f.requests()); n != 1 {
			t.Errorf("%d 没给重试时间,只问一次,问了 %d 次", code, n)
		}
		if _, ok := unisonAnswers.get(f.requests()[0].URL.RawQuery); ok {
			t.Errorf("%d 没问成的不能存", code)
		}
	}
}

// 限流和「正在后台认这首歌」:前台给了短的 Retry-After 等一下重发一次;太长的、后台的不等。
func TestUnisonRetryAfter(t *testing.T) {
	for name, tc := range map[string]struct {
		code       int
		after      string
		background bool
		wantReqs   int
		wantFound  bool
	}{
		"429 等一秒":  {429, "1", false, 2, true},
		"503 等两秒":  {503, "2", false, 2, true},
		"503 等太久":  {503, "30", false, 1, false},
		"后台不等":     {429, "1", true, 1, false},
		"写法不认得的不等": {503, "soon", false, 1, false},
	} {
		n := 0
		f := withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer {
			n++
			if n == 1 {
				return betterLyricsFakeAnswer{status: tc.code, header: map[string]string{"Retry-After": tc.after}, body: `{"success":false,"code":"LOOKUP_PENDING"}`}
			}
			return unisonOK(t, nil)
		})
		var waited time.Duration
		unisonAfter = func(d time.Duration) <-chan time.Time {
			waited = d
			ch := make(chan time.Time, 1)
			ch <- time.Now()
			return ch
		}
		ctx := context.Background()
		if tc.background {
			ctx = withBackgroundOutbound(ctx)
		}
		r := askUnison(ctx)
		if len(f.requests()) != tc.wantReqs || r.empty() == tc.wantFound || (waited > 0) != tc.wantFound {
			t.Errorf("%s: 问了 %d 次、有词 %v、等了 %v", name, len(f.requests()), !r.empty(), waited)
		}
	}
}

// 被拒、网页、空应答报「被拒」;解不开、缺字段报「接口变了」;之后正常答一次就清掉。
func TestUnisonFailureReasons(t *testing.T) {
	for name, tc := range map[string]struct {
		a    betterLyricsFakeAnswer
		want string
	}{
		"401":     {unisonStatus(401), lyricFailureReasonUnisonRejected},
		"403":     {unisonStatus(403), lyricFailureReasonUnisonRejected},
		"451":     {unisonStatus(451), lyricFailureReasonUnisonRejected},
		"网页":      {betterLyricsFakeAnswer{status: 200, body: " <!doctype html><html></html>"}, lyricFailureReasonUnisonRejected},
		"空应答":     {betterLyricsFakeAnswer{status: 200}, lyricFailureReasonUnisonRejected},
		"不是 JSON": {betterLyricsFakeAnswer{status: 200, body: "nope"}, lyricFailureReasonUnisonEndpointChanged},
		"没有 data": {betterLyricsFakeAnswer{status: 200, body: `{"success":true}`}, lyricFailureReasonUnisonEndpointChanged},
		"没有正文":    {betterLyricsFakeAnswer{status: 200, body: `{"success":true,"data":{"id":1,"format":"lrc"}}`}, lyricFailureReasonUnisonEndpointChanged},
		"没有格式":    {betterLyricsFakeAnswer{status: 200, body: `{"success":true,"data":{"id":1,"lyrics":"a"}}`}, lyricFailureReasonUnisonEndpointChanged},
	} {
		answer := tc.a
		withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer { return answer })
		ctx, sub := withLyricSubFetch(context.Background())
		if r := resolveUnison(ctx, unisonTestLookup); !r.empty() || sub.complete(ctx) || unisonLastFailureNow() != tc.want {
			t.Errorf("%s: 失败原因 %q,要 %q", name, unisonLastFailureNow(), tc.want)
		}
		answer = unisonOK(t, nil)
		if r := askUnison(context.Background()); r.empty() || unisonLastFailureNow() != "" {
			t.Errorf("%s: 恢复之后 %q", name, unisonLastFailureNow())
		}
	}
}

func unisonQueryStrings(l unisonLookup) []string {
	var out []string
	for _, q := range l.queries() {
		v, _ := neturl.ParseQuery(q.query)
		s := ""
		for _, k := range []string{"v", "isrc", "song", "artist", "album", "duration"} {
			if v.Has(k) {
				s += k + "=" + v.Get(k) + ";"
			}
		}
		if q.afterReject {
			s += "只在没收时"
		}
		out = append(out, s)
	}
	return out
}

func TestUnisonQueries(t *testing.T) {
	for name, tc := range map[string]struct {
		l    unisonLookup
		want []string
	}{
		"只有歌名": {unisonLookup{artist: "A", title: "T", album: "L", durationSecs: 199.6}, []string{"song=T;artist=A;album=L;duration=200;"}},
		"什么都有": {unisonLookup{artist: "A feat. B", title: "T (feat. B)", durationSecs: 200, isrc: "QZTEST0000001", videoID: "abc"},
			[]string{"v=abc;", "isrc=QZTEST0000001;song=T (feat. B);artist=A feat. B;duration=200;",
				"song=T (feat. B);artist=A feat. B;duration=200;只在没收时", "song=T;artist=A;duration=200;"}},
		"没有时长":         {unisonLookup{artist: "A", title: "T", isrc: "QZTEST0000001"}, []string{"isrc=QZTEST0000001;"}},
		"没有时长也没有 ISRC": {unisonLookup{artist: "A", title: "T"}, nil},
		"现场版不去掉括号":     {unisonLookup{artist: "A", title: "T (Live)", durationSecs: 200}, []string{"song=T (Live);artist=A;duration=200;"}},
		"编号不像编号的不问":    {unisonLookup{artist: "A", title: "T", durationSecs: 200, videoID: "a b"}, []string{"song=T;artist=A;duration=200;"}},
	} {
		if got := unisonQueryStrings(tc.l); strings.Join(got, "\n") != strings.Join(tc.want, "\n") {
			t.Errorf("%s:\n得到 %q\n要   %q", name, got, tc.want)
		}
	}
}

// 按 ISRC 找回来的是别的歌:去掉 ISRC 再问一次;答的是没有就不再问那一次。
func TestUnisonAsksWithoutISRCOnlyAfterReject(t *testing.T) {
	ctx := withRecordingISRC(context.Background(), "QZTEST0000001")
	f := withUnisonFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if r.URL.Query().Has("isrc") {
			return unisonOK(t, func(d *unisonData) { d.MatchedBy, d.Song, d.Artist = "isrc", "Unrelated Words", "Somebody Else" })
		}
		return unisonOK(t, nil)
	})
	if askUnison(ctx).empty() || len(f.requests()) != 2 {
		t.Errorf("挂错的 ISRC 之后按歌名找得到,问了 %d 次", len(f.requests()))
	}
	// 视频编号答的是别的歌,带 ISRC 的那一问答了没有:去掉 ISRC 同样没有。
	f = withUnisonFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if r.URL.Query().Has("v") {
			return unisonOK(t, func(d *unisonData) { d.Song, d.Artist = "Unrelated Words", "Somebody Else" })
		}
		return unisonStatus(404)
	})
	l := unisonTestLookup
	l.isrc, l.videoID = "QZTEST0000001", "abcdefghijk"
	if !resolveUnison(context.Background(), l).empty() || len(f.requests()) != 2 {
		t.Errorf("前一问被拒、这一问答了没有,不该再去掉 ISRC 问,问了 %d 次", len(f.requests()))
	}
	f = withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer { return unisonStatus(404) })
	if !askUnison(ctx).empty() || len(f.requests()) != 1 {
		t.Errorf("答了没有就不再去掉 ISRC 问,问了 %d 次", len(f.requests()))
	}
}

// 缺歌名或歌手的不问。
func TestUnisonNeedsTitleAndArtist(t *testing.T) {
	f := withUnisonFake(t, func(*http.Request) betterLyricsFakeAnswer { return unisonOK(t, nil) })
	for _, tc := range [][2]string{{"", unisonTestTitle}, {unisonTestArtist, " "}} {
		if r := unisonLyric(context.Background(), tc[0], tc[1], unisonTestAlbum, 200); !r.empty() {
			t.Errorf("%q 收了", tc)
		}
	}
	if n := len(f.requests()); n != 0 {
		t.Errorf("问了 %d 次", n)
	}
}

// 播放器报了 YouTube 视频编号的先按编号问。
func TestUnisonAsksByVideoIDFirst(t *testing.T) {
	f := withUnisonFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return unisonOK(t, func(d *unisonData) { d.MatchedBy = "" })
	})
	r := askUnison(withYouTubeMusicVideoID(context.Background(), "vid_-00001"))
	if reqs := f.requests(); r.empty() || len(reqs) != 1 || reqs[0].URL.RawQuery != "v=vid_-00001" {
		t.Errorf("请求 %v", reqs)
	}
}

func TestUnisonIdentity(t *testing.T) {
	l := unisonLookup{artist: unisonTestArtist, title: unisonTestTitle, album: unisonTestAlbum, durationSecs: 9}
	ttml := func(d *unisonData) { d.Format, d.Lyrics = "ttml", betterLyricsTestWordTTML } // body 自报 9 秒
	for name, tc := range map[string]struct {
		edit func(*unisonData)
		want bool
	}{
		"照常":            {nil, true},
		"对方在试的候选":       {func(d *unisonData) { d.Variant = "explore" }, false},
		"只有提交者看得见的":     {func(d *unisonData) { d.Variant = "own" }, false},
		"英文版":           {func(d *unisonData) { d.Song += " (English Version)" }, false},
		"现场版":           {func(d *unisonData) { d.Song += " (Live)" }, false},
		"按歌名找:歌名不对":     {func(d *unisonData) { d.Song = "Unrelated Words" }, false},
		"按歌名找:歌手不对":     {func(d *unisonData) { d.Artist = "Somebody Else" }, false},
		"按 ISRC 找:只对歌名": {func(d *unisonData) { d.MatchedBy, d.Artist = "isrc", "Somebody Else" }, true},
		"按 ISRC 找:只对歌手": {func(d *unisonData) { d.MatchedBy, d.Song = "isrc", "Unrelated Words" }, true},
		"按 ISRC 找:都不对":  {func(d *unisonData) { d.MatchedBy, d.Song, d.Artist = "isrc", "Unrelated Words", "Somebody Else" }, false},
		"按编号找:都不对":      {func(d *unisonData) { d.MatchedBy, d.Song, d.Artist = "", "Unrelated Words", "Somebody Else" }, false},
		"关联视频:时长对":      {func(d *unisonData) { ttml(d); d.MatchedBy = "linked_video" }, true},
		"关联视频:没有自报时长":   {func(d *unisonData) { d.MatchedBy = "linked_video" }, false},
		"没有歌词页":         {func(d *unisonData) { d.VideoID = "" }, false},
		"歌词页编号不像编号":     {func(d *unisonData) { d.VideoID = "../x" }, false},
		"没有提交者名字照样能用":   {func(d *unisonData) { d.Submitter.DisplayName, d.Submitter.KeyID = "", "" }, true},
		"提交者编号不像编号照样能用": {func(d *unisonData) { d.Submitter.KeyID = "a/b" }, true},
	} {
		r := unisonAccept(l, unisonAnswer{found: true, data: unisonTestData(tc.edit), etag: "e", at: 1}, "q")
		if !r.empty() != tc.want {
			t.Errorf("%s: 收 %v,要 %v", name, !r.empty(), tc.want)
		}
		if strings.Contains(r.credit.SubmitterID, "/") {
			t.Errorf("%s: 编号 %q", name, r.credit.SubmitterID)
		}
	}
	l.durationSecs = 0
	if d := unisonTestData(func(d *unisonData) { d.MatchedBy = "linked_video" }); unisonIdentityFits(l, d) {
		t.Error("关联视频两边都没有时长,核对不了,不收")
	}
	l.durationSecs = 13
	if d := unisonTestData(func(d *unisonData) { ttml(d); d.MatchedBy = "linked_video" }); unisonIdentityFits(l, d) {
		t.Error("关联视频的时长差 4 秒,不收")
	}
	l.durationSecs = 12
	if d := unisonTestData(func(d *unisonData) { ttml(d); d.MatchedBy = "linked_video" }); !unisonIdentityFits(l, d) {
		t.Error("关联视频的时长差 3 秒,收")
	}
}

func TestUnisonBackgroundIsReading(t *testing.T) {
	for bg, keep := range map[string]bool{"츠쿳타": false, "ラララ": true} {
		if r := unisonParse("ttml", strings.Replace(unisonTestReadingTTML, "BG1", bg, 1)); r.empty() || (r.bg != "") != keep {
			t.Errorf("背景人声 %q: 留下 %q", bg, r.bg)
		}
	}
	for _, tc := range []struct {
		lyrics, bg string
		want       bool
	}{
		{"あおいそら", "아오이소라", true},
		{"あおいそら", "ああ", false},
		{"파란 하늘", "하늘", false},
		{"blue sky", "하늘", false},
	} {
		if got := unisonBackgroundIsReading(tc.lyrics, tc.bg); got != tc.want {
			t.Errorf("%q / %q = %v", tc.lyrics, tc.bg, got)
		}
	}
}
