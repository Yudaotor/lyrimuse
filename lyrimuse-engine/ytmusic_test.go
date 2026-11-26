package main

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// 加:歌词第七个候选来源。这些测试的 JSON 片段字段名/嵌套结构全部来自
// 对真实 InnerTube 端点发裸 HTTP 请求实测抓到的响应(不是照抄文档/库源码
// 假设的形状)——手写成最小片段而不是整段塞真实响应,是为了让每条测试一眼看出在验
// 哪一层结构,跟 amllttml_test.go 手写 TTML 样本同一个理由。

func TestYtmusicParseDurationText(t *testing.T) {
	cases := map[string]float64{
		"3:21":    201,
		"0:45":    45,
		"1:02:03": 3723,
		"":        0,
		"abc":     0,
		"3":       0,
		"-1:00":   0,
	}
	for in, want := range cases {
		if got := ytmusicParseDurationText(in); got != want {
			t.Errorf("ytmusicParseDurationText(%q) = %v, want %v", in, got, want)
		}
	}
}

// 真实 search 响应一条 item 的最小结构(对 "Taylor Swift Anti-Hero" 实测
// 核实过这几段字段路径:flexColumns[0]=歌名、flexColumns[1]="歌手 • 专辑 • 时长"
// 用 U+2022 连接、overlay 里的 watchEndpoint 带 videoId + musicVideoType)。
func ytmusicSearchItemJSON(title, meta, videoID, musicVideoType string) string {
	return `{"musicResponsiveListItemRenderer":{` +
		`"flexColumns":[` +
		`{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"` + title + `"}]}}},` +
		`{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"` + meta + `"}]}}}` +
		`],` +
		`"thumbnail":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[` +
		`{"url":"https://example.com/60.jpg","width":60},` +
		`{"url":"https://example.com/120.jpg","width":120}` +
		`]}}},` +
		`"overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{` +
		`"playNavigationEndpoint":{"watchEndpoint":{` +
		`"videoId":"` + videoID + `",` +
		`"watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"` + musicVideoType + `"}}` +
		`}}}}}}` +
		`}}`
}

func TestYtmusicParseSearchItem(t *testing.T) {
	raw := ytmusicSearchItemJSON("Anti-Hero", "Taylor Swift • Midnights • 3:21", "3YgtjHZyCIQ", "MUSIC_VIDEO_TYPE_ATV")
	var item ytmusicSearchItem
	if err := json.Unmarshal([]byte(raw), &item); err != nil {
		t.Fatalf("解析测试用例本身失败: %v", err)
	}
	p, ok := ytmusicParseSearchItem(item)
	if !ok {
		t.Fatal("应该解析成功")
	}
	if p.videoID != "3YgtjHZyCIQ" || p.title != "Anti-Hero" || p.artist != "Taylor Swift" ||
		p.album != "Midnights" || p.durationSecs != 201 || !p.isATV {
		t.Errorf("字段解析不对: %+v", p)
	}
	if p.cover == "" {
		t.Error("应该拿到封面 URL")
	}

	// 专辑名本身含 " • "(实测真实存在,见 ytmusic.go 头注引用的多段元数据)——
	// 中间段全部拼回专辑名,不能只取第一段。
	raw2 := ytmusicSearchItemJSON("彩虹+軌跡", "周杰倫 • 魔天倫世界巡迴演唱會 • 3:18", "x", "MUSIC_VIDEO_TYPE_ATV")
	var item2 ytmusicSearchItem
	if err := json.Unmarshal([]byte(raw2), &item2); err != nil {
		t.Fatalf("解析测试用例本身失败: %v", err)
	}
	p2, ok := ytmusicParseSearchItem(item2)
	if !ok || p2.album != "魔天倫世界巡迴演唱會" || p2.artist != "周杰倫" {
		t.Errorf("中日文/长专辑名解析不对: %+v ok=%v", p2, ok)
	}

	// videoId 缺失(没有可播放的曲目)→ 不接受这条。
	raw3 := ytmusicSearchItemJSON("Foo", "Bar • Baz • 3:00", "", "MUSIC_VIDEO_TYPE_ATV")
	var item3 ytmusicSearchItem
	_ = json.Unmarshal([]byte(raw3), &item3)
	if _, ok := ytmusicParseSearchItem(item3); ok {
		t.Error("缺 videoId 的条目不该被接受")
	}
}

// 不带 songs 过滤器的默认搜索"Top result"经常命中演唱会直拍/
// 翻唱视频而不是录音室曲目(例如 Taylor Swift "Anti-Hero" 命中过 Eras Tour 现场版)。
// 这组测试钉住挑选逻辑本身:曲名/歌手门 + 版本限定词门 + ATV 优先 + 时长最接近。
func TestYtmusicPickSearchItem(t *testing.T) {
	atv := func(title, artist, album string, dur float64) ytmusicParsedSearchItem {
		return ytmusicParsedSearchItem{videoID: "v", title: title, artist: artist, album: album, durationSecs: dur, isATV: true}
	}

	// 曲名/歌手对不上的候选必须挡掉。
	items := []ytmusicParsedSearchItem{
		atv("Anti-Hero", "Someone Else", "Midnights", 201),
		atv("A Completely Different Song", "Taylor Swift", "Midnights", 201),
	}
	if _, ok := ytmusicPickSearchItem(items, "Taylor Swift", "Anti-Hero", "Midnights", 201); ok {
		t.Error("曲名/歌手都对不上,不该选出任何候选")
	}

	// 版本限定词相反(本地是 Live,候选不是)必须挡掉——同一套 versionTagsMismatch 判定。
	items = []ytmusicParsedSearchItem{atv("Anti-Hero", "Taylor Swift", "Midnights", 201)}
	if _, ok := ytmusicPickSearchItem(items, "Taylor Swift", "Anti-Hero (Live)", "", 201); ok {
		t.Error("版本限定词相反的候选不该被采纳")
	}

	// isATV 优先于时长吻合度:非 ATV 那条时长完全吻合,但 ATV 的那条即使差一点也该赢。
	nonATV := atv("Anti-Hero", "Taylor Swift", "Midnights", 201)
	nonATV.isATV = false
	realATV := ytmusicParsedSearchItem{videoID: "v2", title: "Anti-Hero", artist: "Taylor Swift", album: "Midnights", durationSecs: 205, isATV: true}
	got, ok := ytmusicPickSearchItem([]ytmusicParsedSearchItem{nonATV, realATV}, "Taylor Swift", "Anti-Hero", "", 201)
	if !ok || got.videoID != "v2" {
		t.Errorf("应该优先选 ATV(真录音室曲目),实际 %+v", got)
	}

	// 都是 ATV 时按时长挑最接近的(跟 pickLRCLIBSearchResult 同一个判据)。
	multi := []ytmusicParsedSearchItem{
		atv("Anti-Hero", "Taylor Swift", "", 270),
		atv("Anti-Hero", "Taylor Swift", "", 202),
		atv("Anti-Hero", "Taylor Swift", "", 150),
	}
	got, ok = ytmusicPickSearchItem(multi, "Taylor Swift", "Anti-Hero", "", 201)
	if !ok || got.durationSecs != 202 {
		t.Errorf("应该挑最接近 201s 的 202s,实际 %+v", got)
	}

	// 本地时长未知(<=0)时退回"第一个过门的"。
	got, ok = ytmusicPickSearchItem(multi, "Taylor Swift", "Anti-Hero", "", 0)
	if !ok || got.durationSecs != 270 {
		t.Errorf("时长未知时应退回第一个过门的候选,实际 %+v", got)
	}

	// ATV 顶掉非 ATV 之后,后面的 ATV 跟顶上来的那条比时长,不跟被顶掉的非 ATV 比。
	plain := atv("Anti-Hero", "Taylor Swift", "", 200)
	plain.isATV = false
	got, ok = ytmusicPickSearchItem([]ytmusicParsedSearchItem{plain, atv("Anti-Hero", "Taylor Swift", "", 240), atv("Anti-Hero", "Taylor Swift", "", 205)}, "Taylor Swift", "Anti-Hero", "", 200)
	if !ok || got.durationSecs != 205 || !got.isATV {
		t.Errorf("两条 ATV 里应挑时长更近的 205s,实际 %+v", got)
	}

	// 时长差出容差的 ATV 不能顶掉时长对得上的非 ATV。
	got, ok = ytmusicPickSearchItem([]ytmusicParsedSearchItem{plain, atv("Anti-Hero", "Taylor Swift", "", 400)}, "Taylor Swift", "Anti-Hero", "", 200)
	if !ok || got.isATV {
		t.Errorf("400s 的 ATV 超出时长容差,不该顶掉 200s 那条,实际 %+v", got)
	}
}

func TestYtmusicExtractSearchItems(t *testing.T) {
	// 真实响应把候选包在 tabbedSearchResultsRenderer 深处的 musicShelfRenderer.contents
	// 数组里(实测核实的路径,见 ytmusic.go 头注)。ytmusicExtractSearchItems
	// 故意不按这条精确路径导航、而是通用递归找 key——这条测试把它包在一个*不同*的外壳
	// 里(用一个虚构的容器名),确认这个函数真的是按 key 名找,不依赖外层路径。
	raw := `{"someWeirdContainer":{"nested":[` +
		ytmusicSearchItemJSON("Song A", "Artist A • Album A • 3:00", "vidA", "MUSIC_VIDEO_TYPE_ATV") + `,` +
		ytmusicSearchItemJSON("Song B", "Artist B • Album B • 4:00", "vidB", "MUSIC_VIDEO_TYPE_ATV") +
		`]}}`
	items := ytmusicExtractSearchItems([]byte(raw))
	if len(items) != 2 {
		t.Fatalf("应该找到 2 条候选,实际 %d", len(items))
	}
}

func TestYtmusicLyricsBrowseID(t *testing.T) {
	// 真实 "next" 响应里 tabs 数组混着好几个 tab(Up next/Lyrics/Comments/Related),
	// 只有 pageType 是 MUSIC_PAGE_TYPE_TRACK_LYRICS 的那个才是歌词 —— 实测
	// 核实过这个数组的真实位置和其它三个 tab 的存在,这条测试确认判定不会误认别的 tab。
	raw := `{
		"contents": {"singleColumnMusicWatchNextResultsRenderer": {"tabbedRenderer": {
			"watchNextTabbedResultsRenderer": {"tabs": [
				{"tabRenderer": {"title": "Up next"}},
				{"tabRenderer": {"endpoint": {"browseEndpoint": {
					"browseId": "MPLYt_MOJF3UvLsif-3",
					"browseEndpointContextSupportedConfigs": {"browseEndpointContextMusicConfig": {
						"pageType": "MUSIC_PAGE_TYPE_TRACK_LYRICS"
					}}
				}}}},
				{"tabRenderer": {"title": "Comments"}},
				{"tabRenderer": {"endpoint": {"browseEndpoint": {
					"browseId": "MPTRt_MOJF3UvLsif-3",
					"browseEndpointContextSupportedConfigs": {"browseEndpointContextMusicConfig": {
						"pageType": "MUSIC_PAGE_TYPE_TRACK_RELATED"
					}}
				}}}}
			]}
		}}}
	}`
	if got := ytmusicLyricsBrowseID([]byte(raw)); got != "MPLYt_MOJF3UvLsif-3" {
		t.Errorf("应该挑中歌词 tab 的 browseId,实际 %q", got)
	}

	// 没有歌词 tab(纯音乐/太冷门)时返回空串。
	noLyrics := `{"contents": {"singleColumnMusicWatchNextResultsRenderer": {"tabbedRenderer": {
		"watchNextTabbedResultsRenderer": {"tabs": [{"tabRenderer": {"title": "Up next"}}]}
	}}}}`
	if got := ytmusicLyricsBrowseID([]byte(noLyrics)); got != "" {
		t.Errorf("没有歌词 tab 应该返回空串,实际 %q", got)
	}
}

// 只在真是 LyricFind 时才接受候选,别家供应商的一律当"这一源没查到"——理由见 ytmusicLyric 文件头注。
// 这条钉住判定本身。
func TestYtmusicIsLyricFindSource(t *testing.T) {
	cases := map[string]bool{
		"Source: LyricFind":   true,
		"Source: Other":       false,
		"":                    false,
		"source: lyricfind":   true, // 大小写不敏感只是防御性写法,见函数注释
		"LyricFind":           true,
		"Some Other Provider": false,
	}
	for in, want := range cases {
		if got := ytmusicIsLyricFindSource(in); got != want {
			t.Errorf("ytmusicIsLyricFindSource(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestYtmusicParseTimedLyrics(t *testing.T) {
	// 真实结构(对 "Anti-Hero" 实测核实):timedLyricsData 和 sourceMessage
	// 是同一个 lyricsData 对象的兄弟字段,startTimeMilliseconds/endTimeMilliseconds
	// 在原始 JSON 里是**字符串**、不是数字。
	raw := `{"contents": {"elementRenderer": {"newElement": {"type": {"componentType": {"model": {
		"timedLyricsModel": {"lyricsData": {
			"sourceMessage": "Source: LyricFind",
			"timedLyricsData": [
				{"lyricLine": "♪", "cueRange": {"startTimeMilliseconds": "0", "endTimeMilliseconds": "5370", "metadata": {"id": "0"}}},
				{"lyricLine": "I have this thing", "cueRange": {"startTimeMilliseconds": "5370", "endTimeMilliseconds": "10310", "metadata": {"id": "1"}}}
			]
		}}
	}}}}}}}`
	lines, source := ytmusicParseTimedLyrics([]byte(raw))
	if source != "Source: LyricFind" {
		t.Errorf("来源标注不对: %q", source)
	}
	if len(lines) != 2 || lines[0].text != "♪" || lines[0].startMs != 0 || lines[0].endMs != 5370 ||
		lines[1].text != "I have this thing" || lines[1].startMs != 5370 {
		t.Errorf("逐行歌词解析不对: %+v", lines)
	}

	// "歌词不可用" 的响应(见 ytmusic.go 头注:同一个 browseId 换 WEB_REMIX 身份、
	// 或者这首歌真的没有带时间戳的歌词时都会是这个形状)——没有 timedLyricsData,
	// 必须返回空,不能 panic 或者拼出一份假歌词。
	notAvailable := `{"contents": {"messageRenderer": {"text": {"runs": [{"text": "Lyrics not available"}]}}}}`
	lines, source = ytmusicParseTimedLyrics([]byte(notAvailable))
	if len(lines) != 0 || source != "" {
		t.Errorf("歌词不可用时应该返回空,实际 lines=%v source=%q", lines, source)
	}

	// 脏数据:endTimeMilliseconds < startTimeMilliseconds 的行要被跳过,不能产出
	// 一个负时长的词条(下游 formatLRCTime/isTimedLRC 对这种数据没有防御)。
	dirty := `{"timedLyricsData": [
		{"lyricLine": "bad", "cueRange": {"startTimeMilliseconds": "100", "endTimeMilliseconds": "50", "metadata": {"id": "0"}}},
		{"lyricLine": "good", "cueRange": {"startTimeMilliseconds": "100", "endTimeMilliseconds": "200", "metadata": {"id": "1"}}}
	], "sourceMessage": "Source: Other"}`
	lines, _ = ytmusicParseTimedLyrics([]byte(dirty))
	if len(lines) != 1 || lines[0].text != "good" {
		t.Errorf("时间戳倒退的行应该被跳过,实际 %+v", lines)
	}
}

func TestYtmusicBuildLRC(t *testing.T) {
	lines := []ytmusicLyricLine{
		{text: "♪", startMs: 0, endMs: 5370},
		{text: "I have this thing", startMs: 5370, endMs: 10310},
	}
	lrc := ytmusicBuildLRC(lines)
	want := "[00:00.00]♪\n[00:05.37]I have this thing\n"
	if lrc != want {
		t.Errorf("拼出的 LRC 不对:\n实际 %q\n期望 %q", lrc, want)
	}

	// 拼出来的结果必须真的能通过这个项目的 isTimedLRC 判定(至少 3 行、过半带
	// [mm:ss.xx] 时间戳),不然这一路即使查到候选也会在下游被判"不算逐行歌词"、
	// 白接——这条断言直接复用生产代码走的同一道闸,用一份够长(真实歌曲不会只有
	// 两行)的样本测,别让上面那条 2 行的最小样本掩盖这个要求。
	longer := ytmusicBuildLRC([]ytmusicLyricLine{
		{text: "♪", startMs: 0, endMs: 5370},
		{text: "I have this thing", startMs: 5370, endMs: 10310},
		{text: "where I get older", startMs: 10310, endMs: 15120},
	})
	if !isTimedLRC(longer) {
		t.Error("拼出的 LRC 应该能通过 isTimedLRC")
	}
}

func TestYtmusicExtractVisitorID(t *testing.T) {
	// 真实首页 HTML 里内联的 ytcfg.set({...}),VISITOR_DATA 就在这个 JSON 里
	// (实测核实过这个形状能从真实响应里抠出来)。
	html := `<html><script>ytcfg.set({"VISITOR_DATA":"abc123==","INNERTUBE_CONTEXT":{}});</script></html>`
	if got := ytmusicExtractVisitorID(html); got != "abc123==" {
		t.Errorf("应该抠出 abc123==,实际 %q", got)
	}
	if got := ytmusicExtractVisitorID("<html>没有 ytcfg</html>"); got != "" {
		t.Errorf("没有 ytcfg.set 时应该返回空串,实际 %q", got)
	}
	if got := ytmusicExtractVisitorID(`ytcfg.set({"OTHER_FIELD":1});`); got != "" {
		t.Errorf("有 ytcfg.set 但没有 VISITOR_DATA 字段时应该返回空串,实际 %q", got)
	}
}

// resetYtmusicRegionState 清掉 visitor id、地区检查的结论和失败原因,测试结束时还原。
func resetYtmusicRegionState(t *testing.T) {
	t.Helper()
	ytmusicVisitorMu.Lock()
	savedVisitor, savedAt, savedBlocked := ytmusicVisitorID, ytmusicRegionCheckedAt, ytmusicRegionBlocked
	ytmusicVisitorID, ytmusicRegionCheckedAt, ytmusicRegionBlocked = "", time.Time{}, false
	ytmusicVisitorMu.Unlock()
	ytmusicLastFailureMu.Lock()
	savedReason, savedShapes := ytmusicLastFailureReason, ytmusicShapeBroken
	ytmusicLastFailureReason, ytmusicShapeBroken = "", map[string]bool{}
	ytmusicLastFailureMu.Unlock()
	savedFetch := ytmusicDoFetchVisitorID
	// 查无结论一并清:各用例的假应答里歌词页 browseId 相同、给的东西不同。
	ytmusicNoneCache.reset()
	ytmusicPageNoneCache.reset()
	t.Cleanup(func() {
		ytmusicVisitorMu.Lock()
		ytmusicVisitorID, ytmusicRegionCheckedAt, ytmusicRegionBlocked = savedVisitor, savedAt, savedBlocked
		ytmusicVisitorMu.Unlock()
		ytmusicLastFailureMu.Lock()
		ytmusicLastFailureReason, ytmusicShapeBroken = savedReason, savedShapes
		ytmusicLastFailureMu.Unlock()
		ytmusicDoFetchVisitorID = savedFetch
		ytmusicNoneCache.reset()
		ytmusicPageNoneCache.reset()
	})
}

// 查首页是单飞的:批量解析时同时搜不到的那几首只查一次。
func TestYtmusicCheckRegionSingleFlight(t *testing.T) {
	resetYtmusicRegionState(t)
	var calls int32
	ytmusicDoFetchVisitorID = func(ctx context.Context) string {
		atomic.AddInt32(&calls, 1)
		time.Sleep(30 * time.Millisecond)
		return "visitor-A"
	}
	const n = 16
	var wg sync.WaitGroup
	wg.Add(n)
	for i := 0; i < n; i++ {
		go func() {
			defer wg.Done()
			ytmusicCheckRegion(context.Background())
		}()
	}
	wg.Wait()
	if got := atomic.LoadInt32(&calls); got != 1 {
		t.Fatalf("单飞失效: %d 个并发调用查了 %d 次首页(应为 1)", n, got)
	}
	if got := ytmusicCachedVisitorID(); got != "visitor-A" {
		t.Errorf("首页里的 visitor id 该存下: %q", got)
	}
}

// 查过之后 ytmusicRegionRecheck 之内不再查(首页慢、常超时,没问成也算查过);过了窗口再查。
func TestYtmusicCheckRegionRecheckWindow(t *testing.T) {
	resetYtmusicRegionState(t)
	var calls int32
	ytmusicDoFetchVisitorID = func(ctx context.Context) string {
		atomic.AddInt32(&calls, 1)
		return ""
	}
	ytmusicCheckRegion(context.Background())
	ytmusicCheckRegion(context.Background())
	if got := atomic.LoadInt32(&calls); got != 1 {
		t.Fatalf("窗口之内只该查一次,实际 %d", got)
	}
	if ytmusicRegionBlockedNow(time.Now()) {
		t.Error("没问成、也没认出提示页,不该判成地区受限")
	}
	ytmusicVisitorMu.Lock()
	ytmusicRegionCheckedAt = time.Now().Add(-ytmusicRegionRecheck - time.Second)
	ytmusicVisitorMu.Unlock()
	ytmusicCheckRegion(context.Background())
	if got := atomic.LoadInt32(&calls); got != 2 {
		t.Fatalf("过了窗口该再查一次,实际 %d", got)
	}
}

// 调用方自己取消(一轮检索截止 / 用户停止搜索)不算查过,下一首照常查。
func TestYtmusicCheckRegionCancelDoesNotCount(t *testing.T) {
	resetYtmusicRegionState(t)
	var calls int32
	ytmusicDoFetchVisitorID = func(ctx context.Context) string {
		atomic.AddInt32(&calls, 1)
		if ctx.Err() != nil {
			return ""
		}
		return "visitor-C"
	}
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	ytmusicCheckRegion(cancelled)
	ytmusicCheckRegion(context.Background())
	if got := atomic.LoadInt32(&calls); got != 2 || ytmusicCachedVisitorID() != "visitor-C" {
		t.Fatalf("取消不该挡住下一次: 查了 %d 次, visitor %q", got, ytmusicCachedVisitorID())
	}
}

// 首页是地区限制提示页:记成受限(这段时间整源不发请求)、失败原因记 lyricfind_region_restricted;之后再查拿得到
// visitor id 就撤掉。窗口过了不再算受限。
func TestYtmusicCheckRegionBlocked(t *testing.T) {
	resetYtmusicRegionState(t)
	page := "<html>YouTube Music is not available in your area</html>"
	ytmusicDoFetchVisitorID = func(ctx context.Context) string { return ytmusicVisitorFromHome(page) }
	ytmusicCheckRegion(context.Background())
	if !ytmusicRegionBlockedNow(time.Now()) || ytmusicLastFailureReasonNow() != lyricFailureReasonLyricFindRegionRestricted {
		t.Fatalf("提示页该记成受限: blocked=%v reason=%q", ytmusicRegionBlockedNow(time.Now()), ytmusicLastFailureReasonNow())
	}
	if ytmusicRegionBlockedNow(time.Now().Add(ytmusicRegionRecheck + time.Minute)) {
		t.Error("过了窗口不该再算受限")
	}
	page = `<script>ytcfg.set({"VISITOR_DATA":"abc123=="});</script>`
	ytmusicVisitorMu.Lock()
	ytmusicRegionCheckedAt = time.Time{}
	ytmusicVisitorMu.Unlock()
	ytmusicCheckRegion(context.Background())
	if ytmusicRegionBlockedNow(time.Now()) || ytmusicLastFailureReasonNow() != "" || ytmusicCachedVisitorID() != "abc123==" {
		t.Errorf("拿到 visitor id 该撤掉受限: blocked=%v reason=%q visitor=%q", ytmusicRegionBlockedNow(time.Now()), ytmusicLastFailureReasonNow(), ytmusicCachedVisitorID())
	}
}

// 应答里的 responseContext.visitorData:还没有 visitor id 时存下第一处,有了不换。
func TestYtmusicNoteVisitorData(t *testing.T) {
	resetYtmusicRegionState(t)
	ytmusicNoteVisitorData([]byte(`{"responseContext":{"visitorData":"Cgt2aXNpdG9y","serviceTrackingParams":[]},"x":{"visitorData":"second"}}`))
	if got := ytmusicCachedVisitorID(); got != "Cgt2aXNpdG9y" {
		t.Fatalf("该存下第一处: %q", got)
	}
	ytmusicNoteVisitorData([]byte(`{"responseContext":{"visitorData":"other"}}`))
	if got := ytmusicCachedVisitorID(); got != "Cgt2aXNpdG9y" {
		t.Errorf("有了不该换: %q", got)
	}
	resetYtmusicRegionState(t)
	ytmusicNoteVisitorData([]byte("{\n  \"responseContext\": {\n    \"visitorData\": \"pretty==\"\n  }\n}"))
	if got := ytmusicCachedVisitorID(); got != "pretty==" {
		t.Errorf("缩进排版的应答(冒号后有空格)也要认: %q", got)
	}
	resetYtmusicRegionState(t)
	ytmusicNoteVisitorData([]byte(`{"responseContext":{}}`))
	if got := ytmusicCachedVisitorID(); got != "" {
		t.Errorf("应答里没有就不存: %q", got)
	}
}

func TestYtmusicWebClientVersionFormat(t *testing.T) {
	v := ytmusicWebClientVersion()
	// 形如 "1.20260825.01.00" —— 跟 WEB_REMIX 客户端约定的日期版本号格式一致
	// (ytmusicapi 的做法:日期串永远"看起来最新",不需要手动跟着网页版更新)。
	if !strings.HasPrefix(v, "1.") || !strings.HasSuffix(v, ".01.00") || len(v) != len("1.20260825.01.00") {
		t.Errorf("客户端版本号格式不对: %q", v)
	}
}

// 搜索挑中了歌:撤掉早先的地区限制结论(换了网络之后搜索一直有结果、不再查首页)。别的失败原因不动。
func TestYtmusicNoteSearchWorksClearsRegion(t *testing.T) {
	resetYtmusicRegionState(t)
	ytmusicSetLastFailureReason(lyricFailureReasonLyricFindRegionRestricted)
	ytmusicVisitorMu.Lock()
	ytmusicRegionBlocked, ytmusicRegionCheckedAt = true, time.Now().Add(-2*ytmusicRegionRecheck)
	ytmusicVisitorMu.Unlock()
	ytmusicNoteSearchWorks()
	if ytmusicLastFailureReasonNow() != "" || ytmusicRegionBlockedNow(time.Now()) {
		t.Fatalf("地区限制结论应撤掉: reason=%q", ytmusicLastFailureReasonNow())
	}
	ytmusicSetLastFailureReason("other_reason")
	ytmusicNoteSearchWorks()
	if got := ytmusicLastFailureReasonNow(); got != "other_reason" {
		t.Fatalf("别的原因不该被抹掉: %q", got)
	}
}
