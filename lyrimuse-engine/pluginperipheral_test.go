package main

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/png"
	"net/http"
	"net/url"
	"reflect"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

// 自定义歌词来源顺带交的三栏周边信息(LyricsResult 的 coverURL、pageURL、canonicalArtist):解码时各过各的形状闸,
// 没过的那一栏不要、别的栏照收;进候选之后封面和规范歌手名只在别的办法没给出时才用,来源页随选中的歌词走;引擎取
// 它交的封面走它自己的网络出口。见 09 章决策 493。

// 三栏各自的形状闸:封面和来源页要 https、主机在清单 hosts 里、不带用户名密码、不超长;规范歌手名当纯文本收。
func TestPluginPeripheralFieldsAreGated(t *testing.T) {
	timed := lyricsJSON(pluginTimedLRC)
	with := func(extra string) string { return `{"lines":` + timed + `,` + extra + `}` }
	base := LyricsPayload{Lines: pluginTimedLRC}
	long := "https://lyrics.example/" + strings.Repeat("a", pluginMaxLinkBytes)
	for name, tc := range map[string]struct {
		fields string
		want   LyricsPayload
	}{
		"封面在清单的主机上":            {with(`"coverURL":"https://lyrics.example/cover/7.jpg?s=600"`), LyricsPayload{Lines: pluginTimedLRC, CoverURL: "https://lyrics.example/cover/7.jpg?s=600"}},
		"封面的主机没声明":             {with(`"coverURL":"https://cdn.other.example/7.jpg"`), base},
		"封面的端口没声明":             {with(`"coverURL":"https://lyrics.example:8443/7.jpg"`), base},
		"封面不是 https":           {with(`"coverURL":"http://lyrics.example/7.jpg"`), base},
		"封面在声明的本机主机上也要 https":  {with(`"coverURL":"http://localhost:8080/7.jpg"`), base},
		"封面带用户名密码":             {with(`"coverURL":"https://user:pw@lyrics.example/7.jpg"`), base},
		"封面地址超长":               {with(`"coverURL":` + lyricsJSON(long)), base},
		"封面地址带空白":              {with(`"coverURL":"https://lyrics.example/7 .jpg"`), base},
		"封面是别的协议":              {with(`"coverURL":"file:///etc/hosts"`), base},
		"封面不是字符串":              {with(`"coverURL":{"url":"https://lyrics.example/7.jpg"}`), base},
		"来源页在声明的本机主机上也要 https": {with(`"pageURL":"http://localhost:8080/song/7"`), base},
		"来源页带用户名密码":            {with(`"pageURL":"https://a@lyrics.example/song/7"`), base},
		"来源页超长":                {with(`"pageURL":` + lyricsJSON(long)), base},
		"规范歌手名去掉两头空白":          {with(`"canonicalArtist":"  方大同 "`), LyricsPayload{Lines: pluginTimedLRC, CanonicalArtist: "方大同"}},
		"规范歌手名刚好到上限":           {with(`"canonicalArtist":` + lyricsJSON(strings.Repeat("名", pluginMaxArtistNameRunes))), LyricsPayload{Lines: pluginTimedLRC, CanonicalArtist: strings.Repeat("名", pluginMaxArtistNameRunes)}},
		"规范歌手名超长":              {with(`"canonicalArtist":` + lyricsJSON(strings.Repeat("名", pluginMaxArtistNameRunes+1))), base},
		"规范歌手名带换行":             {with("\"canonicalArtist\":\"A\\nB\""), base},
		"规范歌手名带控制字符":           {with("\"canonicalArtist\":\"A\\u0007B\""), base},
		"规范歌手名带行分隔符":           {with("\"canonicalArtist\":\"A\\u2028B\""), base},
		"规范歌手名只有空白":            {with(`"canonicalArtist":"   "`), base},
		"规范歌手名不是字符串":           {with(`"canonicalArtist":["方大同"]`), base},
		"一栏不合规别的栏照收": {with(`"coverURL":"https://cdn.other.example/7.jpg","pageURL":"https://lyrics.example/song/7","canonicalArtist":"方大同"`),
			LyricsPayload{Lines: pluginTimedLRC, PageURL: "https://lyrics.example/song/7", CanonicalArtist: "方大同"}},
		"三栏都合规": {with(`"coverURL":"https://lyrics.example/c.jpg","pageURL":"https://lyrics.example/song/7","canonicalArtist":"方大同"`),
			LyricsPayload{Lines: pluginTimedLRC, PageURL: "https://lyrics.example/song/7", CoverURL: "https://lyrics.example/c.jpg", CanonicalArtist: "方大同"}},
	} {
		if got := lyricsPayload(t, tc.fields); !reflect.DeepEqual(*got, tc.want) {
			t.Errorf("%s:得到 %+v,期望 %+v", name, *got, tc.want)
		}
	}
}

// 三栏从取回来的歌词一路带进候选:两段式的结果、清单生成的描述符读这三栏;没在描述符里登记读规范歌手名的来源交了也不进候选。
func TestPluginPeripheralFieldsReachTheCandidate(t *testing.T) {
	payload := &LyricsPayload{Lines: snapshotStubLRC, PageURL: "https://lyrics.example/song/7", CoverURL: "https://lyrics.example/c.jpg", CanonicalArtist: "方大同"}
	r := twoStageSourceResult(TrackItem{ID: "7", Title: "Snapshot Song", Artist: "Snapshot Artist", Album: "Snapshot Album"}, payload)
	if r.matchCover != payload.CoverURL || r.sourceURL != payload.PageURL || r.canonicalArtist != "方大同" {
		t.Fatalf("两段式的结果该带着三栏:%+v", r)
	}
	m := rpcTestManifest(t, nil)
	plugin := &stubLyricProvider{desc: m.descriptor()}
	plugin.resolve = func() SourceResult { return r }
	plain := newDynamicStub("dyn:noreads", nil)
	plain.resolve = func() SourceResult { return r }
	useDynamicLyricProviders(t, plugin, plain)
	raw := map[string]lyricSourceResult{}
	for _, p := range []*stubLyricProvider{plugin, plain} {
		raw[p.desc.Name] = sealProviderResult(lyricProviders().descriptor(p.desc.Name), p.resolve())
	}
	scored := rankLyricSourceResults("Snapshot Artist", "Snapshot Song", "Snapshot Album", 70, raw)
	if len(scored) != 2 {
		t.Fatalf("用例前提:两条候选,得到 %d", len(scored))
	}
	for _, c := range scored {
		switch c.Source {
		case m.sourceName():
			if c.CoverURL != payload.CoverURL || c.SourceURL != payload.PageURL || c.CanonicalArtist != "方大同" {
				t.Errorf("清单生成的描述符读这三栏:%+v", c)
			}
		default:
			if c.CoverURL != "" || c.SourceURL != "" || c.CanonicalArtist != "" {
				t.Errorf("描述符没登记读这三栏的来源,交了也不进候选:封面 %q 来源页 %q 规范歌手名 %q", c.CoverURL, c.SourceURL, c.CanonicalArtist)
			}
		}
	}
	// 封面:别处都没给出封面时由 winnerCandidateCover 取胜出候选的那张,来源记成它。
	d := &lyricsDecision{Winner: m.sourceName(), Candidates: []lyricsDecisionCandidate{
		{Source: m.sourceName(), Score: 900, Album: "Snapshot Album", CoverURL: payload.CoverURL}}}
	if cover, source, _ := winnerCandidateCover(d, "Snapshot Album"); cover != payload.CoverURL || source != m.sourceName() {
		t.Errorf("别处没给出封面时用它交的那张:%q %q", cover, source)
	}
	// 封面只在别处都没给出(或给出的明确是另一张专辑的)时才轮到候选自带的:finishTrackEnrichment 里那道闸。
	if !containsCode(readSource(t, "enrich.go"), "if e.CoverURL == \"\" || coverOfAnotherAlbum(e, album) {\n\t\tif cover, source, coverAlbum := winnerCandidateCover(e.LyricsDecision, album); cover != \"\" {") {
		t.Error("候选自带的封面只在别处没给出封面时才用")
	}
	if !containsCode(readSource(t, "enrich.go"), "\t\te.CanonicalArtist = resolveGenericArtistCanonicalName(ctx, artist)\n\t}\n\t// 上面几级都没给出统一歌手名:用歌词候选顺带交的那一个(只有自定义歌词来源交)。\n\tadoptCandidateCanonicalArtist(&e, scored, artist)\n") {
		t.Error("候选交的规范歌手名排在 MusicBrainz 和通用解析之后")
	}
}

// 规范歌手名:别的办法已经给出名字就不用它;本地是合唱串、候选署名对不上、候选被判负分的不收;先看胜出的那条。
func TestCandidateCanonicalArtistIsTheLastResort(t *testing.T) {
	withPriorityOrder(t, "plugin:org.example.a", "plugin:org.example.b")
	featuresRef().LyricsSourceMode = lyricsModeSmart
	cand := func(source string, score int, artist, canonical string) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: source, Score: score, Artist: artist, CanonicalArtist: canonical, Lyrics: snapshotStubLRC}
	}
	a, b := "plugin:org.example.a", "plugin:org.example.b"
	for name, tc := range map[string]struct {
		artist       string
		scored       []scoredLyricCandidateResult
		name, source string
	}{
		"胜出的那条交了":      {"Khalil Fong", []scoredLyricCandidateResult{cand(a, 900, "Khalil Fong", "方大同"), cand(b, 800, "Khalil Fong", "Fong")}, "方大同", a},
		"胜出的没交,用后面交了的": {"Khalil Fong", []scoredLyricCandidateResult{cand(a, 900, "Khalil Fong", ""), cand(b, 800, "khalil fong", "方大同")}, "方大同", b},
		"本地是合唱串":       {"Khalil Fong & Fiona Sit", []scoredLyricCandidateResult{cand(a, 900, "Khalil Fong & Fiona Sit", "方大同")}, "", ""},
		"本地带 feat":     {"Khalil Fong feat. Fiona Sit", []scoredLyricCandidateResult{cand(a, 900, "Khalil Fong feat. Fiona Sit", "方大同")}, "", ""},
		"本地没报歌手":       {"", []scoredLyricCandidateResult{cand(a, 900, "", "方大同")}, "", ""},
		"候选的署名对不上本地":   {"Khalil Fong", []scoredLyricCandidateResult{cand(a, 900, "Someone Else", "方大同")}, "", ""},
		"候选没报署名":       {"Khalil Fong", []scoredLyricCandidateResult{cand(a, 900, "", "方大同")}, "", ""},
		"候选被判负分":       {"Khalil Fong", []scoredLyricCandidateResult{cand(a, -1, "Khalil Fong", "方大同")}, "", ""},
		"候选零分":         {"Khalil Fong", []scoredLyricCandidateResult{cand(a, 0, "Khalil Fong", "方大同")}, "", ""},
		"没有候选":         {"Khalil Fong", nil, "", ""},
	} {
		if got, from := candidateCanonicalArtist(tc.scored, tc.artist); got != tc.name || from != tc.source {
			t.Errorf("%s:得到 %q(%s),期望 %q(%s)", name, got, from, tc.name, tc.source)
		}
	}
	// 胜出的不一定排在最前:顺序优先下排在前面的来源赢,名字先看它交的。
	useDynamicLyricProviders(t, newDynamicStub(a, nil), newDynamicStub(b, nil))
	withPriorityOrder(t, b, a)
	if got, from := candidateCanonicalArtist([]scoredLyricCandidateResult{cand(a, 900, "Khalil Fong", "Fong"), cand(b, 800, "Khalil Fong", "方大同")}, "Khalil Fong"); got != "方大同" || from != b {
		t.Errorf("先看胜出的那条(顺序优先下是 %s):得到 %q(%s)", b, got, from)
	}
	scored := []scoredLyricCandidateResult{cand(a, 900, "Khalil Fong", "方大同")}
	e := enrichEntry{CanonicalArtist: "Khalil Fong 方大同"}
	if adoptCandidateCanonicalArtist(&e, scored, "Khalil Fong"); e.CanonicalArtist != "Khalil Fong 方大同" || e.CanonicalArtistSource != "" {
		t.Errorf("别的办法已经给出名字就不用候选交的:%q(%s)", e.CanonicalArtist, e.CanonicalArtistSource)
	}
	e = enrichEntry{}
	if adoptCandidateCanonicalArtist(&e, scored, "Khalil Fong"); e.CanonicalArtist != "方大同" || e.CanonicalArtistSource != a {
		t.Errorf("别的办法都没给出时用候选交的、记下是谁交的:%q(%s)", e.CanonicalArtist, e.CanonicalArtistSource)
	}
	e = enrichEntry{}
	if adoptCandidateCanonicalArtist(&e, nil, "Khalil Fong"); e.CanonicalArtist != "" || e.CanonicalArtistSource != "" {
		t.Errorf("没有候选交就两栏都空着:%q(%s)", e.CanonicalArtist, e.CanonicalArtistSource)
	}
}

// 移除来源时它交的规范歌手名一并去掉(连歌词一起清和只忘掉署名两条路),别的来源交的、别的办法给出的不动。
func TestCanonicalArtistFromRemovedSourceIsDropped(t *testing.T) {
	const gone, kept = "plugin:org.example.gone", "plugin:org.example.kept"
	for name, clear := range map[string]func(e *enrichEntry) bool{
		"连歌词一起清": func(e *enrichEntry) bool { changed, _ := pluginSourceScrub(gone).entry(e); return changed },
		"只忘掉署名":  func(e *enrichEntry) bool { return forgetEntryWinnerCredit(e, gone) },
	} {
		e := enrichEntry{CanonicalArtist: "方大同", CanonicalArtistSource: gone}
		if !clear(&e) || e.CanonicalArtist != "" || e.CanonicalArtistSource != "" {
			t.Errorf("%s:它交的名字该去掉,得到 %q(%s)", name, e.CanonicalArtist, e.CanonicalArtistSource)
		}
		for _, other := range []enrichEntry{{CanonicalArtist: "方大同", CanonicalArtistSource: kept}, {CanonicalArtist: "方大同"}} {
			e := other
			if clear(&e) || e.CanonicalArtist != other.CanonicalArtist || e.CanonicalArtistSource != other.CanonicalArtistSource {
				t.Errorf("%s:别的来源交的、别的办法给出的不动,得到 %q(%s)", name, e.CanonicalArtist, e.CanonicalArtistSource)
			}
		}
	}
	// 名字被别的办法换掉、清掉时,来路跟着清;条目合并、周边补全把名字带过去时来路跟着带。
	for _, code := range []string{
		"e.CanonicalArtist, e.CanonicalArtistSource = v, \"\"",
		"e.CanonicalArtist, e.CanonicalArtistSource = \"\", \"\"",
		"winner.CanonicalArtist, winner.CanonicalArtistSource = loser.CanonicalArtist, loser.CanonicalArtistSource",
		"e.CanonicalArtist, e.CanonicalArtistSource = fresh.CanonicalArtist, fresh.CanonicalArtistSource",
	} {
		found := false
		for _, file := range []string{"artistaliasrecheck.go", "multicreditcanonical.go", "enrichkey.go", "enrich.go"} {
			found = found || containsCode(readSource(t, file), code)
		}
		if !found {
			t.Errorf("规范歌手名和它的来路要同写同清,没找到:%s", code)
		}
	}
}

// 手动采纳候选时带回来的来源页地址再核一遍:清单生成的来源照它的主机名单核,没实现核对的运行时来源不链回。
func TestPluginSourcePageURLIsReverified(t *testing.T) {
	m := rpcTestManifest(t, nil)
	plugin := newTwoStageProvider(m.descriptor(), nil, pluginTwoStageConfig(m))
	useDynamicLyricProviders(t, plugin, newDynamicStub("dyn:nolink", nil))
	for raw, want := range map[string]string{
		"https://lyrics.example/song/7":  "https://lyrics.example/song/7",
		"https://other.example/song/7":   "",
		"http://lyrics.example/song/7":   "",
		"http://localhost:8080/song/7":   "",
		"javascript:alert(1)":            "",
		"":                               "",
		"https://x@lyrics.example/song/": "",
	} {
		if got := verifiedLyricSourcePageURL(m.sourceName(), raw); got != want {
			t.Errorf("%q 核出来 %q,期望 %q", raw, got, want)
		}
	}
	if got := verifiedLyricSourcePageURL("dyn:nolink", "https://lyrics.example/song/7"); got != "" {
		t.Errorf("没实现核对的运行时来源不链回,得到 %q", got)
	}
	if got := verifiedLyricSourcePageURL("plugin:org.example.unregistered", "https://lyrics.example/song/7"); got != "" {
		t.Errorf("没登记的来源不链回,得到 %q", got)
	}
}

// useFreshPluginCovers:封面的来路表换成空的,测完换回。
func useFreshPluginCovers(t *testing.T) {
	t.Helper()
	saved := pluginCovers
	pluginCovers = &pluginCoverRegistry{origins: map[string]string{}}
	t.Cleanup(func() { pluginCovers = saved })
}

func tinyPNG(t *testing.T, edge int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, edge, edge))); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// 引擎取自定义歌词来源交的封面:走它自己的出口(白名单、重定向每一跳、它的令牌),请求记在它名下;交它的来源没登记着
// 时不取;跟自定义歌词来源无关的地址不归这里管。
func TestPluginCoverIsFetchedThroughItsOwnOutlet(t *testing.T) {
	useFreshPluginCovers(t)
	const cover, elsewhere = "https://lyrics.example/cover/7.png", "https://other.example/cover/7.png"
	picture := tinyPNG(t, 24)
	answers := map[string]*pluginHTTPResponse{
		cover:                            {Status: 200, Header: http.Header{}, Body: picture},
		"https://lyrics.example/moved":   fetchRedirect(302, cover),
		"https://lyrics.example/escapes": fetchRedirect(302, elsewhere),
		"https://lyrics.example/missing": {Status: 404, Header: http.Header{}, Body: picture},
		"https://lyrics.example/huge":    {Status: 200, Header: http.Header{}, Body: bytes.Repeat([]byte{1}, 4096)},
		"https://lyrics.example/padded":  {Status: 200, Header: http.Header{}, Body: append(append([]byte{}, picture...), make([]byte, coverHeaderMaxBytes+1)...)},
	}
	fetcher, doer, gate := fetchFixture(t, nil, func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		if resp := answers[req.URL.String()]; resp != nil {
			return resp, nil
		}
		return nil, errors.New("unexpected request " + req.URL.String())
	})
	source := fetcher.source
	sent := func() int { doer.mu.Lock(); defer doer.mu.Unlock(); return len(doer.seen) }

	if data, routed := pluginCoverBytes(context.Background(), cover, 1<<20); routed || data != nil || sent() != 0 {
		t.Fatalf("没记过来路的地址不归这里管:routed=%v 发了 %d 个请求", routed, sent())
	}
	for _, u := range []string{cover, "https://lyrics.example/moved", "https://lyrics.example/escapes", "https://lyrics.example/missing", "https://lyrics.example/huge"} {
		pluginCovers.note(source, u)
	}
	pluginCovers.note("plugin:org.example.late", cover)
	if !pluginCovers.fromPlugin(cover) || pluginCovers.fromPlugin(elsewhere) {
		t.Fatal("来路表:记过的认、没记过的不认")
	}
	if data, routed := pluginCoverBytes(context.Background(), cover, 1<<20); !routed || data != nil || sent() != 0 {
		t.Fatalf("交它的来源没登记着:不取,也不走别的路。routed=%v data=%d 字节 发了 %d 个请求", routed, len(data), sent())
	}

	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fetcher})
	before := gate.tokens
	data, routed := pluginCoverBytes(withBackgroundOutbound(context.Background()), cover, 1<<20)
	if !routed || !bytes.Equal(data, picture) || sent() != 1 {
		t.Fatalf("登记着:经它的出口取到图。routed=%v data=%d 字节 发了 %d 个请求", routed, len(data), sent())
	}
	doer.mu.Lock()
	req := doer.seen[0]
	doer.mu.Unlock()
	if req.Source != source || !req.Background || req.AllowAddr == nil || req.Method != http.MethodGet || req.MaxBodyBytes != fetcher.maxResponseBytes {
		t.Errorf("这一跳该记在它名下、带着后台标记和地址判定:%+v", req)
	}
	if gate.tokens != before-1 {
		t.Errorf("取图占它自己的令牌:原有 %v,现在 %v", before, gate.tokens)
	}
	if data, _ := pluginCoverBytes(context.Background(), "https://lyrics.example/moved", 1<<20); !bytes.Equal(data, picture) {
		t.Error("跳到清单里的主机照跟")
	}
	for name, u := range map[string]string{"跳出清单的主机": "https://lyrics.example/escapes", "对方没答 200": "https://lyrics.example/missing"} {
		if data, routed := pluginCoverBytes(context.Background(), u, 1<<20); !routed || data != nil {
			t.Errorf("%s:不给图,得到 %d 字节", name, len(data))
		}
	}
	if data, routed := pluginCoverBytes(context.Background(), "https://lyrics.example/huge", 1024); !routed || data != nil {
		t.Errorf("图比调用方的上限大:不给,得到 %d 字节", len(data))
	}
	doer.mu.Lock()
	for _, seen := range doer.seen {
		if seen.URL.Host != "lyrics.example" {
			t.Errorf("不该有请求发到清单外的主机:%s", seen.URL)
		}
	}
	doer.mu.Unlock()

	// 冷却着:请求不发。
	gate.Cooldown(time.Now(), time.Minute)
	n := sent()
	if data, routed := pluginCoverBytes(context.Background(), cover, 1<<20); !routed || data != nil || sent() != n {
		t.Errorf("它在冷却:不取、不发请求,得到 %d 字节、多发了 %d 个", len(data), sent()-n)
	}

	// 取主色、量尺寸那两处都先问这里。
	useFreshPluginCovers(t)
	pluginCovers.note(source, cover)
	fresh, doer2, _ := fetchFixture(t, nil, func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return answers[req.URL.String()], nil
	})
	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fresh})
	if img := loadCoverImage(context.Background(), cover); img == nil || img.Bounds().Dx() != 24 {
		t.Errorf("loadCoverImage 该经它的出口取到这张图:%v", img)
	}
	if edge := measureCoverEdge(context.Background(), cover); edge != 24 {
		t.Errorf("measureCoverEdge 该经它的出口量出 24,得到 %d", edge)
	}
	// 整张图比量尺寸要读的那段长:照样取到、只解开头。
	pluginCovers.note(source, "https://lyrics.example/padded")
	if edge := measureCoverEdge(context.Background(), "https://lyrics.example/padded"); edge != 24 {
		t.Errorf("比 coverHeaderMaxBytes 大的封面也该量出 24,得到 %d", edge)
	}
	pluginCovers.setFetchers(nil)
	doer2.mu.Lock()
	n = len(doer2.seen)
	doer2.mu.Unlock()
	if img := loadCoverImage(context.Background(), cover); img != nil {
		t.Error("来源撤掉之后 loadCoverImage 不取这张图")
	}
	if edge := measureCoverEdge(context.Background(), cover); edge != 0 {
		t.Errorf("来源撤掉之后 measureCoverEdge 不量这张图,得到 %d", edge)
	}
	doer2.mu.Lock()
	if len(doer2.seen) != n {
		t.Error("来源撤掉之后不该再有请求")
	}
	doer2.mu.Unlock()
	pluginCovers.forget(source)
	if pluginCovers.fromPlugin(cover) {
		t.Error("清掉这个来源名下的东西之后,它的来路记录也去掉")
	}
}

// 来路从哪记:运行时登记的来源的结果进收集循环时记它交的封面,内置来源的不记;常驻进程启动时把缓存里已经记着的过一遍。
func TestPluginCoverOriginsAreNoted(t *testing.T) {
	useFreshPluginCovers(t)
	dyn := newDynamicStub("plugin:org.example.cover", nil)
	useDynamicLyricProviders(t, dyn)
	reg := lyricProviders()
	sealProviderResult(reg.descriptor(dyn.desc.Name), SourceResult{matchCover: "https://lyrics.example/a.jpg"})
	sealProviderResult(reg.descriptor(lyricSourceQQ), SourceResult{matchCover: "https://y.qq.example/b.jpg"})
	sealProviderResult(reg.descriptor(dyn.desc.Name), SourceResult{})
	if !pluginCovers.fromPlugin("https://lyrics.example/a.jpg") || pluginCovers.fromPlugin("https://y.qq.example/b.jpg") || pluginCovers.fromPlugin("") {
		t.Errorf("只记运行时登记的来源交的封面:%v", pluginCovers.origins)
	}

	useFreshPluginCovers(t)
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|b|c": {CoverURL: "https://lyrics.example/entry.jpg", CoverSource: "plugin:org.example.cover"},
		"d|e|f": {CoverURL: "https://p.music.example/n.jpg", CoverSource: "netease", LyricsDecision: &lyricsDecision{Candidates: []lyricsDecisionCandidate{
			{Source: "plugin:org.example.cover", CoverURL: "https://lyrics.example/cand.jpg"}, {Source: "qq", CoverURL: "https://y.qq.example/c.jpg"}}}},
	}))
	seedPluginCoverOrigins()
	want := map[string]string{"https://lyrics.example/entry.jpg": "plugin:org.example.cover", "https://lyrics.example/cand.jpg": "plugin:org.example.cover"}
	if !reflect.DeepEqual(pluginCovers.origins, want) {
		t.Errorf("从缓存记进来的来路 %v,期望 %v", pluginCovers.origins, want)
	}
}

// 总管把登记着的来源的取图出口交给来路表:出口用的是这个来源自己的网络出口和清单的主机名单;停用之后撤掉。
func TestLyricPluginsPublishCoverOutlets(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		useFreshPluginCovers(t)
		mp := newManagedPlugins(t, sourceScript{})
		const id = "org.example.cover"
		pluginFixture{id: id}.install(t, mp.root, "")
		const cover = "https://lyrics.example/c.jpg"
		pluginCovers.note(pluginSourcePrefix+id, cover)
		mp.switchOn(id)
		mp.manager.reconcile()
		fetcher, fromPlugin := pluginCovers.route(cover)
		if !fromPlugin || fetcher == nil || fetcher.source != pluginSourcePrefix+id {
			t.Fatalf("加载之后该有它的取图出口:%+v", fetcher)
		}
		outbound, ok := fetcher.doer.(*pluginOutbound)
		if !ok || outbound.source != pluginSourcePrefix+id || fetcher.gate != pluginFetchGate(outbound) {
			t.Errorf("取图走的该是这个来源自己的网络出口:%T", fetcher.doer)
		}
		coverAt, err := url.Parse(cover)
		if err != nil {
			t.Fatal(err)
		}
		if _, listed := fetcher.hosts.match(coverAt); !listed || len(fetcher.hosts) != 1 {
			t.Errorf("白名单照它的清单:%v", fetcher.hosts)
		}
		mp.switchOn()
		mp.manager.reconcile()
		if fetcher, fromPlugin := pluginCovers.route(cover); !fromPlugin || fetcher != nil {
			t.Errorf("停用之后出口撤掉、来路还记着:%+v %v", fetcher, fromPlugin)
		}
	})
}

// 连歌词一起清一个来源时,它交过的封面地址的来路记录也去掉,别的来源的留着。
func TestPurgePluginSourceForgetsItsCoverOrigins(t *testing.T) {
	useFreshPluginCovers(t)
	setUpPluginSourcePurge(t, newEnrichMap(0))
	pluginCovers.note(purgeSource, "https://lyrics.example/gone.jpg")
	pluginCovers.note(purgeSibling, "https://lyrics.example/kept.jpg")
	if res := purgeEdit("purge_plugin_source", purgeSource); !res.OK {
		t.Fatalf("清除该成功:%+v", res)
	}
	if pluginCovers.fromPlugin("https://lyrics.example/gone.jpg") || !pluginCovers.fromPlugin("https://lyrics.example/kept.jpg") {
		t.Errorf("只去掉被清的那个来源的来路记录:%v", pluginCovers.origins)
	}
}
