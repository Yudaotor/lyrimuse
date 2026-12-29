package main

import (
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"
)

// AMLL 的请求:一轮里同一份文件只问一次、断网后不再拨、拒绝码报 amll_rejected 并计接口熔断、索引解不出记解析漂移、
// 补背景人声按来源链接取。见 09 章决策 467。

// resetAMLLFailure:amll_rejected 这份进程内状态换成空的,测完换回。
func resetAMLLFailure(t *testing.T) {
	t.Helper()
	saved := amllLastFailureNow()
	amllSetLastFailure("")
	t.Cleanup(func() { amllSetLastFailure(saved) })
}

// amllHotelCalifornia:索引里 Eagles《Hotel California》录音室版那一条(真实索引条目,四个平台的 ID 都登记了)。
var amllHotelCalifornia = amllIndexEntry{
	Titles:  []string{"Hotel California", "Hotel California (Remastered)", "Hotel California (2013 Remaster)", "Hotel California - 2013 Remaster"},
	Artists: []string{"Eagles"},
	Albums:  []string{"Hotel California", "加州旅馆", "Hotel California (40th Anniversary Expanded Edition)", "Hotel California (2013 Remaster)"},
	ISRCs:   []string{"USEE11300195", "USEE11300353"},
	Apple:   []string{"635770202", "1293903289"}, Spotify: []string{"40riOy7x9W7GXjyGp4pjAv", "21DMNxn3lLWYqaTm3MeGAn"},
	NCM: []string{"17678512", "520521339"}, QQ: []string{"003gRfTV272GzH", "003Y5s9M0K8IeV"},
}

// 四个 ID 登记在索引同一条上、三个镜像加官方接口都没问成时,只按第一个 ID 问一遍(4 个请求),别的 ID 和按 ISRC 找到的
// 同一条都不再问;索引里重复登记的两条(hanji《Burn Me Down》136、172 两条,网易云 ID 相同)按歌名找到第二条时,同一个
// 文件路径这一轮不再问。
func TestAMLLRoundAsksEachFileOnce(t *testing.T) {
	resetAMLLFailure(t)
	f := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		w.WriteHeader(http.StatusBadGateway)
	})
	burn := amllIndexEntry{Titles: []string{"Burn Me Down"}, Artists: []string{"hanji"}, Albums: []string{"Burn Me Down"}, NCM: []string{"2051980983"}}
	amllTestStore(t, append(amllFillerEntries(), amllHotelCalifornia, burn, burn), time.Now(), time.Now)

	q := amllQuery{appleCatalogID: "635770202", spotifyTrackID: "40riOy7x9W7GXjyGp4pjAv", neteaseID: "17678512", qqID: "003gRfTV272GzH",
		isrc: "USEE11300195", artist: "Eagles", title: "Hotel California", album: "Hotel California", durationSecs: 391}
	if r := amllLyric(qqRoundCtx(), q); !r.empty() {
		t.Fatalf("都没问成: %+v", r)
	}
	if n := f.total(); n != len(amllBases)+1 {
		t.Errorf("同一条只按第一个 ID 问一遍(三个镜像加官方接口),实际 %d 个请求", n)
	}

	f2 := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(http.StatusBadGateway) })
	amllLyric(qqRoundCtx(), amllQuery{neteaseID: "2051980983", artist: "hanji", title: "Burn Me Down", album: "Burn Me Down", durationSecs: 151})
	if n := f2.total(); n != len(amllBases)+1 {
		t.Errorf("按歌名找到的重复条目取的是同一个文件,这一轮不再问,实际 %d 个请求", n)
	}

	// 没有索引时只能按路径去重:四个 ID 是四个文件,各问一遍。
	f3 := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(http.StatusBadGateway) })
	setSharedAMLLIndexStore(newAMLLIndexStore("", time.Now))
	amllLyric(qqRoundCtx(), amllQuery{appleCatalogID: "635770202", neteaseID: "17678512", qqID: "003gRfTV272GzH"})
	if n := f3.total(); n != 3*(len(amllBases)+1) {
		t.Errorf("没有索引时三个 ID 各问一遍,实际 %d", n)
	}
}

// 一份文件在三个镜像加官方接口上都是传输层失败(连接被掐断):这一轮剩下的 ID、按索引找到的都不再拨;下一轮重来。只有
// 镜像连不上、官方接口答了 502 不算断网。
func TestAMLLOfflineStopsRound(t *testing.T) {
	resetAMLLFailure(t)
	other := amllIndexEntry{Titles: []string{"Hotel California (Live)"}, Artists: []string{"Eagles"}, Albums: []string{"Hell Freezes Over"}, NCM: []string{"n-live"}}
	f := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { ytmDrop(w) })
	amllTestStore(t, append(amllFillerEntries(), amllHotelCalifornia, other), time.Now(), time.Now)
	q := amllQuery{appleCatalogID: "635770202", neteaseID: "n-live", artist: "Eagles", title: "Hotel California", album: "Hotel California", durationSecs: 391}
	amllLyric(qqRoundCtx(), q)
	if n := f.total(); n != len(amllBases)+1 {
		t.Fatalf("断网后别的条目不再拨,实际 %d 个请求", n)
	}
	amllLyric(qqRoundCtx(), q)
	if n := f.total(); n != 2*(len(amllBases)+1) {
		t.Errorf("下一轮重来,实际 %d", n)
	}

	f2 := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasPrefix(target, amllAPIBase) {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		ytmDrop(w)
	})
	amllLyric(qqRoundCtx(), q)
	if n := f2.total(); n != 2*(len(amllBases)+1) {
		t.Errorf("官方接口答了 502,不算断网,第二条照问,实际 %d", n)
	}
	if r := amllFetch(qqRoundCtx(), "ncm-lyrics", "n-live"); r.offline || r.answered {
		t.Errorf("官方接口答了就不算断网: %+v", r)
	}
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasPrefix(target, amllAPIBase) {
			ytmDrop(w)
			return
		}
		w.WriteHeader(http.StatusBadGateway)
	})
	if r := amllFetch(qqRoundCtx(), "ncm-lyrics", "n-live"); r.offline || r.answered {
		t.Errorf("镜像答了 502、只有官方接口连不上,不算断网: %+v", r)
	}
	if amllLastFailureNow() != "" {
		t.Error("断网、502 都不报 amll_rejected")
	}
}

// 镜像、官方接口回 401 / 403 / 451 报 amll_rejected(补查轮不再问它),之后任何一处正常答了(含 404)清掉;502 不报;
// 同一个地址连着被拒就停发一阵。
func TestAMLLRejectedReportsFailure(t *testing.T) {
	p := amllProvider{}
	for _, status := range []int{http.StatusUnauthorized, http.StatusForbidden, http.StatusUnavailableForLegalReasons} {
		resetAMLLFailure(t)
		withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(status) })
		if r := amllFetch(qqRoundCtx(), "qq-lyrics", "003gRfTV272GzH"); r.answered || r.found {
			t.Fatalf("%d 算没问成: %+v", status, r)
		}
		if p.DiagnosedFailure() != lyricFailureReasonAMLLRejected || p.QueryIndependentFailure() != lyricFailureReasonAMLLRejected {
			t.Errorf("%d:应报 amll_rejected,实际 %q / %q", status, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
	}

	resetAMLLFailure(t)
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasPrefix(target, amllRawBaseForTest) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	})
	if r := amllFetch(qqRoundCtx(), "qq-lyrics", "x"); !r.answered || p.DiagnosedFailure() != "" {
		t.Errorf("原始仓库被拒、jsDelivr 答了 404:问成了、清掉原因: %+v %q", r, p.DiagnosedFailure())
	}

	resetAMLLFailure(t)
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasPrefix(target, amllAPIBase) {
			_, _ = io.WriteString(w, `{"status":200,"data":{"id":1,"lyrics":"<tt/>","format":"ttml"}}`)
			return
		}
		w.WriteHeader(http.StatusForbidden)
	})
	if r := amllFetch(qqRoundCtx(), "ncm-lyrics", "65766"); !r.found || p.DiagnosedFailure() != "" {
		t.Errorf("镜像都被拒、官方接口答了:取到、清掉原因: %+v %q", r, p.DiagnosedFailure())
	}

	resetAMLLFailure(t)
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasPrefix(target, amllAPIBase) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		w.WriteHeader(http.StatusBadGateway)
	})
	amllFetch(qqRoundCtx(), "ncm-lyrics", "65766")
	if p.DiagnosedFailure() != lyricFailureReasonAMLLRejected {
		t.Errorf("镜像都 502、官方接口回 403:报 amll_rejected,实际 %q", p.DiagnosedFailure())
	}

	resetAMLLFailure(t)
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(http.StatusBadGateway) })
	amllFetch(qqRoundCtx(), "ncm-lyrics", "65766")
	withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(http.StatusNotFound) })
	amllFetch(qqRoundCtx(), "ncm-lyrics", "65766")
	if p.DiagnosedFailure() != "" {
		t.Error("5xx、404 都不报拒绝")
	}

	// 同一个地址(按平台目录归一,不分 ID)连着被拒 endpointTripAfter 次之后停发。
	resetAMLLFailure(t)
	f := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) { w.WriteHeader(http.StatusForbidden) })
	ids := []string{"1001", "1002", "1003", "1004", "1005", "1006", "1007"}
	for _, id := range ids {
		amllFetch(qqRoundCtx(), "ncm-lyrics", id)
	}
	sent := 0
	for _, id := range ids {
		sent += f.count(amllRawBaseForTest + "/ncm-lyrics/" + id + ".ttml")
	}
	if sent != endpointTripAfter {
		t.Errorf("原始仓库连着被拒 %d 次后该停发,实际发了 %d 次", endpointTripAfter, sent)
	}
}

// 索引下载:每一处都被拒时报 amll_rejected;答了 200 却解不出够数的条目记解析漂移(这时答了,拒绝清掉),解出来或者 304
// 清零;没问成(502)不记。
func TestAMLLIndexDownloadFailuresAreVisible(t *testing.T) {
	resetAMLLFailure(t)
	withParserDrift(t)
	mode := "403"
	f := withAMLLFake(t, func(w http.ResponseWriter, r *http.Request, target string) {
		switch {
		case mode == "403":
			w.WriteHeader(http.StatusForbidden)
		case strings.HasPrefix(target, amllRawBaseForTest), mode == "502":
			w.WriteHeader(http.StatusBadGateway)
		case r.Header.Get("If-None-Match") == "e2":
			w.WriteHeader(http.StatusNotModified)
		case mode == "garbage":
			_, _ = io.WriteString(w, "not an index")
		default:
			w.Header().Set("ETag", "e2")
			_, _ = io.WriteString(w, amllFillerJSONL(t))
		}
	})
	if _, _, err := fetchAMLLIndex(qqRoundCtx(), nil, time.Now()); err == nil || amllLastFailureNow() != lyricFailureReasonAMLLRejected {
		t.Fatalf("三处都回 403 应报 amll_rejected: %v %q", err, amllLastFailureNow())
	}
	if n := driftStreak(amllIndexParserName); n != 0 {
		t.Errorf("被拒不算解不出: %d", n)
	}
	mode = "garbage"
	if _, _, err := fetchAMLLIndex(qqRoundCtx(), nil, time.Now()); err == nil {
		t.Fatal("解不出的索引不该收")
	}
	if n := driftStreak(amllIndexParserName); n != 2 || amllLastFailureNow() != "" {
		t.Errorf("两个 jsDelivr 镜像都答了解不出的内容:记 2 次、清掉拒绝,实际 %d %q", n, amllLastFailureNow())
	}
	mode = "502"
	fetchAMLLIndex(qqRoundCtx(), nil, time.Now())
	if n := driftStreak(amllIndexParserName); n != 2 {
		t.Errorf("没问成不记,实际 %d", n)
	}
	mode = "ok"
	next, _, err := fetchAMLLIndex(qqRoundCtx(), nil, time.Now())
	if err != nil || len(next.entries) != amllIndexMinEntries || driftStreak(amllIndexParserName) != 0 {
		t.Fatalf("解出来了就清零: %v %d", err, driftStreak(amllIndexParserName))
	}
	noteParserUnrecognized(amllIndexParserName, "x")
	if _, changed, err := fetchAMLLIndex(qqRoundCtx(), next, time.Now()); err != nil || changed || driftStreak(amllIndexParserName) != 0 {
		t.Errorf("304 也清零: %v %v %d", err, changed, driftStreak(amllIndexParserName))
	}
	if f.ifNoneMatch(amllJsDelivrIndexURL) != "e2" {
		t.Error("核对时带上次的 ETag")
	}
}

// healthcheck 的「AMLL 歌词索引」:没开不出;没有索引、一天没核对成功、旧到不再挡请求都提醒,其余报条数和核对时间。
func TestAMLLIndexHealthItem(t *testing.T) {
	now := time.Date(2026, 11, 26, 12, 0, 0, 0, time.Local)
	x := func(age time.Duration) *amllIndex {
		return newAMLLIndex(amllFillerEntries(), "e", amllRawBaseForTest, now.Add(-age))
	}
	if _, ok := amllIndexHealthItem(x(0), false, now); ok {
		t.Error("amll 没开时不出")
	}
	for _, c := range []struct {
		name   string
		idx    *amllIndex
		status healthStatus
		detail string
	}{
		{"没有索引", nil, healthWarn, "还没有下载到"},
		{"刚核对过", x(time.Hour), healthOK, "500 条,上次核对 2026-11-26 11:00"},
		{"7 小时前(错过一次 6 小时的核对)", x(7 * time.Hour), healthOK, "上次核对"},
		{"差一点满一天", x(amllIndexStaleAfter - time.Minute), healthOK, "上次核对"},
		{"一天没核对成功", x(amllIndexStaleAfter), healthWarn, "之后一直没核对成功(引擎日志"},
		{"旧到不再挡请求", x(amllIndexMaxAge), healthWarn, "已不再拿它挡请求"},
	} {
		it, ok := amllIndexHealthItem(c.idx, true, now)
		if !ok || it.Name != "AMLL 歌词索引" || it.Status != c.status || !strings.Contains(it.Detail, c.detail) {
			t.Errorf("%s: %+v", c.name, it)
		}
	}
	src := goFuncSource(t, "healthcheckcli.go", "runHealthcheckCLI")
	if !containsCode(src, `amllIndexHealthItem(idx, slices.Contains(enabled, lyricSourceAMLL), time.Now())`) ||
		!containsCode(src, `readAMLLIndexFile(cacheFilePath(clientName + "-amll-index.json"))`) {
		t.Error("healthcheck 要读落盘的那份索引出这一项")
	}
}

// 来源链接指向仓库里的哪一份:只认 amllRepoFileURL 拼的那种。
func TestAMLLPageTarget(t *testing.T) {
	for _, c := range []struct {
		url, dir, id string
		ok           bool
	}{
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/1824020871.ttml", "ncm-lyrics", "1824020871", true},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/qq-lyrics/001xd0HI0X9GNq.ttml", "qq-lyrics", "001xd0HI0X9GNq", true},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/spotify-lyrics/7KoqEF76fGnDYdxTSHLxcm.ttml", "spotify-lyrics", "7KoqEF76fGnDYdxTSHLxcm", true},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/am-lyrics/536009753.ttml", "am-lyrics", "536009753", true},
		{"https://github.com/amll-dev/amll-ttml-db", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/metadata/raw-lyrics-index.jsonl", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/other-lyrics/1.ttml", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/.ttml", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/a/1.ttml", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/dev/ncm-lyrics/1.ttml", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/%31.ttml", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/185924", "", "", false},
		{"https://github.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/185924.json", "", "", false},
		{"https://example.com/amll-dev/amll-ttml-db/blob/main/ncm-lyrics/1.ttml", "", "", false},
		{"", "", "", false},
	} {
		dir, id, ok := amllPageTarget(c.url)
		if dir != c.dir || id != c.id || ok != c.ok {
			t.Errorf("%q: %q %q %v", c.url, dir, id, ok)
		}
	}
}

// 补背景人声:有来源链接时按它取那一份(按歌名在索引里找到、手上没有对得上的 ID 的也补得上);索引够新、链接那份不在
// 索引里时不发请求;没有链接时照旧按 ID 取。真实 TTML:周杰伦《一路向北》(qq-lyrics/001xd0HI0X9GNq,不带背景人声、
// 带词曲作者以外的元数据),取到了就记下已核对。
func TestBackgroundBackfillUsesSourceURL(t *testing.T) {
	resetAMLLFailure(t)
	raw, err := os.ReadFile("testdata/amll/qq-001xd0HI0X9GNq.ttml")
	if err != nil {
		t.Fatal(err)
	}
	parsed, ok := parseAMLLTTMLFor(string(raw), "")
	if !ok {
		t.Fatal("解不开")
	}
	f := withAMLLFake(t, func(w http.ResponseWriter, _ *http.Request, target string) {
		if strings.HasSuffix(target, "/qq-lyrics/001xd0HI0X9GNq.ttml") {
			_, _ = w.Write(raw)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	})
	listed := amllIndexEntry{Titles: []string{"一路向北"}, Artists: []string{"周杰伦"}, Albums: []string{"11月的萧邦"},
		ISRCs: []string{"TWK970500902"}, Apple: []string{"536009753"}, Spotify: []string{"7KoqEF76fGnDYdxTSHLxcm"},
		NCM: []string{"185924"}, QQ: []string{"001xd0HI0X9GNq"}}
	page := amllRepoFileURL("qq-lyrics", "001xd0HI0X9GNq")
	const key = "周杰伦|一路向北|11月的萧邦"
	entry := enrichEntry{Lyrics: bt(parsed.lrc), LyricsYRC: bt(parsed.yrc), LyricsSource: "amll", LyricsSourceURL: page}
	run := func(e enrichEntry) enrichEntry {
		withEnrichCache(t, enrichMapOf(map[string]enrichEntry{key: e}))
		enrichMu.Lock()
		delete(bgBackfillTried, key)
		enrichInflight[key] = true
		enrichMu.Unlock()
		backfillBackgroundVocals(key, "周杰伦", "一路向北", "11月的萧邦", 261)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}

	amllTestStore(t, append(amllFillerEntries(), listed), time.Now(), time.Now)
	if got := run(entry); got.LyricsBGChecked != lyricsBGParserVersion {
		t.Fatalf("有来源链接、手上没有 ID:按链接取到,记下已核对: %d", got.LyricsBGChecked)
	}
	if n := f.count(amllRawBaseForTest + "/qq-lyrics/001xd0HI0X9GNq.ttml"); n != 1 {
		t.Errorf("按链接取了 %d 次", n)
	}

	amllTestStore(t, amllFillerEntries(), time.Now(), time.Now)
	if got := run(entry); got.LyricsBGChecked != 0 || f.count(amllRawBaseForTest+"/qq-lyrics/001xd0HI0X9GNq.ttml") != 1 {
		t.Errorf("索引够新、链接那份不在索引里:不发请求、不记已核对: %d", got.LyricsBGChecked)
	}

	amllTestStore(t, append(amllFillerEntries(), listed), time.Now(), time.Now)
	noURL := entry
	noURL.LyricsSourceURL, noURL.QQURL = "", "https://y.qq.com/n/ryqq/songDetail/001xd0HI0X9GNq"
	if got := run(noURL); got.LyricsBGChecked != lyricsBGParserVersion {
		t.Errorf("没有链接时照旧按 QQ 的 ID 取: %d", got.LyricsBGChecked)
	}
	noURL.QQURL = ""
	if got := run(noURL); got.LyricsBGChecked != 0 {
		t.Errorf("没有链接也没有 ID:补不上: %d", got.LyricsBGChecked)
	}
	if _, err := url.Parse(page); err != nil || page != "https://github.com/amll-dev/amll-ttml-db/blob/main/qq-lyrics/001xd0HI0X9GNq.ttml" {
		t.Errorf("来源链接: %q", page)
	}
}
