package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const ytmRsTestVideoID = "dQw4w9WgXcQ"

// ytmRsTestLine:一行。parts 的每一项是 {start, dur, text, bg}。
func ytmRsTestLine(start, dur int, text string, parts ...ytmRsLyricPart) ytmRsLyricLine {
	return ytmRsLyricLine{Start: start, Dur: dur, Text: text, Parts: parts}
}

func ytmRsTestSource(t *testing.T, provider, sync string, lines ...ytmRsLyricLine) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(map[string]any{"provider": provider, "sync": sync, "lines": ytmRsTestLinesJSON(lines),
		"language": nil, "songwriters": []string{}})
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

// ytmRsTestLinesJSON:按 ytm-rs `Line` 的 serde 形状写(translations 是 [语言, 译文] 对)。
func ytmRsTestLinesJSON(lines []ytmRsLyricLine) []map[string]any {
	var out []map[string]any
	for _, l := range lines {
		parts := []map[string]any{}
		for _, p := range l.Parts {
			parts = append(parts, map[string]any{"start": p.Start, "dur": p.Dur, "text": p.Text, "bg": p.BG})
		}
		tr := [][]string{}
		tr = append(tr, l.Translations...)
		out = append(out, map[string]any{"start": l.Start, "dur": l.Dur, "text": l.Text, "parts": parts, "agent": nil,
			"instrumental": l.Instrumental, "translations": tr, "romanization": l.Romanization, "timed_roman": []any{}})
	}
	return out
}

func ytmRsTestSet(sources ...json.RawMessage) ytmRsLyricsSet { return ytmRsLyricsSet{Sources: sources} }

func ytmRsTestProviderOf(l ytmRsLyrics) string { return l.Provider }

func TestYtmRsLyricOrderFollowsItsSettings(t *testing.T) {
	keys := func(order []ytmRsOrderItem) string {
		var out []string
		for _, it := range order {
			k := it.key
			if !it.on {
				k = "d_" + k
			}
			out = append(out, k)
		}
		return strings.Join(out, ",")
	}
	def := keys(ytmRsLyricOrder(""))
	if !strings.HasPrefix(def, "bLyrics-richsynced,unison-richsynced,") || !strings.Contains(def, "d_netease-wordsynced") ||
		!strings.Contains(def, "d_netease-plain") || !strings.HasSuffix(def, "yt-lyrics") || strings.Contains(def, "musixmatch") {
		t.Errorf("没有设置时按它的默认先后,网易云默认关: %s", def)
	}
	got := keys(ytmRsLyricOrder("lrclib-synced, d_bLyrics-richsynced,nope,lrclib-synced"))
	if !strings.HasPrefix(got, "lrclib-synced,d_bLyrics-richsynced,unison-richsynced,") || strings.Contains(got, "nope") ||
		strings.Count(got, "lrclib-synced") != 1 {
		t.Errorf("列出的按列的先后、d_ 是关着的,认不出的、重复的跳过,没列的按默认接在后面: %s", got)
	}
}

func TestYtmRsChooseLyricsMatchesItsChoice(t *testing.T) {
	word := ytmRsTestLine(1000, 900, "hello", ytmRsLyricPart{Start: 1000, Dur: 900, Text: "hello"})
	src := func(p string) json.RawMessage { return ytmRsTestSource(t, p, "Word", word) }
	empty := ytmRsTestSource(t, "BLyricsRich", "Word", ytmRsLyricLine{Start: 0, Dur: 5000, Instrumental: true})
	order := ytmRsLyricOrder("")
	for name, c := range map[string]struct {
		set   ytmRsLyricsSet
		order []ytmRsOrderItem
		pin   string
		want  string
		key   string
	}{
		"按先后取第一份":         {ytmRsTestSet(src("LrclibSynced"), src("UnisonRich")), order, "", "UnisonRich", "unison-richsynced"},
		"钉过的有词就用它":        {ytmRsTestSet(src("LrclibSynced"), src("UnisonRich")), order, "lrclib-synced", "LrclibSynced", "lrclib-synced"},
		"钉的那份没存就按先后":      {ytmRsTestSet(src("LrclibSynced"), src("UnisonRich")), order, "bLyrics-synced", "UnisonRich", "unison-richsynced"},
		"关着的不用":           {ytmRsTestSet(src("NeteaseWord"), src("LrclibSynced")), order, "", "LrclibSynced", "lrclib-synced"},
		"钉了关着的也不用":        {ytmRsTestSet(src("NeteaseWord"), src("LrclibSynced")), order, "netease-wordsynced", "LrclibSynced", "lrclib-synced"},
		"没有能用的字跳过":        {ytmRsTestSet(empty, src("LrclibSynced")), order, "", "LrclibSynced", "lrclib-synced"},
		"Musixmatch 垫底":   {ytmRsTestSet(src("MusixmatchSaved"), src("YoutubePlain")), order, "", "YoutubePlain", "yt-lyrics"},
		"钉 Musixmatch 旧键": {ytmRsTestSet(src("MusixmatchRich"), src("YoutubePlain")), order, "musixmatch-richsync", "MusixmatchRich", ytmRsSavedKey},
		"认不出的来源跳过":        {ytmRsTestSet(src("SomethingNew"), src("YoutubePlain")), order, "", "YoutubePlain", "yt-lyrics"},
		"用户改过先后":          {ytmRsTestSet(src("LrclibSynced"), src("UnisonRich")), ytmRsLyricOrder("lrclib-synced"), "", "LrclibSynced", "lrclib-synced"},
	} {
		l, key, ok := ytmRsChooseLyrics(c.set, c.order, c.pin)
		if !ok || ytmRsTestProviderOf(l) != c.want || key != c.key {
			t.Errorf("%s: 挑了 %q(%q) ok=%v,want %q(%q)", name, l.Provider, key, ok, c.want, c.key)
		}
	}
	// 同一来源存了两份:只看第一份,第一份没词就算这个来源没词(它 LyricsSet::get 同样)。
	if l, _, ok := ytmRsChooseLyrics(ytmRsTestSet(empty, src("BLyricsRich"), src("LrclibSynced")), order, ""); !ok || l.Provider != "LrclibSynced" {
		t.Errorf("同一来源只看第一份: %q ok=%v", l.Provider, ok)
	}
	for name, set := range map[string]ytmRsLyricsSet{
		"一份都没有": {}, "只有间奏": ytmRsTestSet(empty), "只有关着的": ytmRsTestSet(src("NeteasePlain")),
		"解不开": {Sources: []json.RawMessage{json.RawMessage(`{"provider":1}`)}},
	} {
		if _, _, ok := ytmRsChooseLyrics(set, order, ""); ok {
			t.Errorf("%s: 不该挑出一份", name)
		}
	}
}

func TestYtmRsLyricsResultWordTiming(t *testing.T) {
	roma := "an nyeong"
	line1 := ytmRsTestLine(1000, 2000, "Hello world (ooh)",
		ytmRsLyricPart{Start: 1000, Dur: 500, Text: "Hello"},
		ytmRsLyricPart{Start: 1500, Dur: 0, Text: " "},
		ytmRsLyricPart{Start: 1500, Dur: 600, Text: "world"},
		ytmRsLyricPart{Start: 2100, Dur: 0, Text: " "},
		ytmRsLyricPart{Start: 2200, Dur: 700, Text: "ooh", BG: true},
	)
	line1.Translations = [][]string{{"ja", "こんにちは世界"}, {"zh-Hans", "你好世界"}}
	line1.Romanization = &roma
	gap := ytmRsLyricLine{Start: 3000, Dur: 6000, Instrumental: true}
	line2 := ytmRsTestLine(9000, 1000, "again", ytmRsLyricPart{Start: 9000, Dur: 1000, Text: "again"})
	l := ytmRsLyrics{Provider: "UnisonRich", Sync: "Word", Lines: []ytmRsLyricLine{line1, gap, line2}}
	r, ok := ytmRsLyricsResult(l, "zh-Hans")
	if !ok {
		t.Fatal("逐字的一份该交出来")
	}
	if want := "[00:01.00]Hello world\n[00:03.00]\n[00:09.00]again\n[00:10.00]\n"; r.lyr != want {
		t.Errorf("LRC 只有主唱,间奏、最后一句之后各一条空行:\n%q\nwant\n%q", r.lyr, want)
	}
	if want := "[1000,2000](1000,500,0)Hello (1500,600,0)world\n[9000,1000](9000,1000,0)again"; r.yrc != want {
		t.Errorf("YRC 空白并进前一个词、行尾不带空白:\n%q\nwant\n%q", r.yrc, want)
	}
	if want := "[1000,2000](2200,700,0)ooh\n"; r.bg != want {
		t.Errorf("背景人声轨行头同主句: %q", r.bg)
	}
	if !strings.Contains(r.tr, "[00:01.00]你好世界") || r.trLang != amllTrLangTag("zh-Hans") {
		t.Errorf("译文挑跟目标语言最贴的: %q lang=%q", r.tr, r.trLang)
	}
	if r.roma != "[00:01.00]an nyeong\n" {
		t.Errorf("音译逐行: %q", r.roma)
	}
	if r.source != ytmRsLocalLyricsSource || !r.identityFromLocalClient || r.plainOnly {
		t.Errorf("本机身份、带时间: %+v", r)
	}
	if !isTimedLRC(r.lyr) {
		t.Error("交出来的 LRC 要过 isTimedLRC")
	}
}

func TestYtmRsLyricsResultLineAndPlain(t *testing.T) {
	lines := []ytmRsLyricLine{ytmRsTestLine(1000, 0, "one"), ytmRsTestLine(2500, 0, "two"), ytmRsTestLine(4000, 0, "three")}
	r, ok := ytmRsLyricsResult(ytmRsLyrics{Provider: "LrclibSynced", Sync: "Line", Lines: lines}, "en")
	if !ok || r.lyr != "[00:01.00]one\n[00:02.50]two\n[00:04.00]three\n" || r.yrc != "" || r.bg != "" || r.plainOnly {
		t.Errorf("逐行的只出 LRC: %+v ok=%v", r, ok)
	}
	plain := []ytmRsLyricLine{ytmRsTestLine(0, 0, "one"), ytmRsTestLine(0, 0, " "), ytmRsTestLine(0, 0, "two")}
	r, ok = ytmRsLyricsResult(ytmRsLyrics{Provider: "YoutubePlain", Sync: "None", Lines: plain}, "en")
	if !ok || r.lyr != "one\ntwo" || !r.plainOnly {
		t.Errorf("不带时间的出纯文本: %+v ok=%v", r, ok)
	}
	if _, ok := ytmRsLyricsResult(ytmRsLyrics{Sync: "Word", Lines: []ytmRsLyricLine{
		ytmRsTestLine(1000, 500, "(ooh)", ytmRsLyricPart{Start: 1000, Dur: 500, Text: "ooh", BG: true})}}, "en"); ok {
		t.Error("只有背景人声、没有主唱的一份交不出")
	}
	if r, _ := ytmRsLyricsResult(ytmRsLyrics{Sync: "Line", Lines: lines}, "en"); r.tr != "" || r.trLang != "" {
		t.Errorf("没有译文不带语言: %q %q", r.tr, r.trLang)
	}
}

func TestYtmRsLyricPrefsAndSongOffset(t *testing.T) {
	m := map[string]string{
		"lyric_providers":    "d_bLyrics-richsynced",
		"lyric_pins":         `{"` + ytmRsTestVideoID + `":"lrclib-synced","other":"unison-plain"}`,
		"lyric_song_offsets": `{"` + ytmRsTestVideoID + `|lrclib-synced":0.5,"` + ytmRsTestVideoID + `|musixmatch-synced":-2}`,
	}
	p := ytmRsParseLyricPrefs(m, ytmRsTestVideoID)
	if p.pin != "lrclib-synced" || p.order[0].key != "bLyrics-richsynced" || p.order[0].on {
		t.Errorf("钉选、先后: %+v", p)
	}
	if got := p.shiftMs(ytmRsTestVideoID, "lrclib-synced"); got != 500 {
		t.Errorf("单曲偏移按这首这个来源: %d", got)
	}
	if got := p.shiftMs(ytmRsTestVideoID, ytmRsSavedKey); got != -2000 {
		t.Errorf("Musixmatch 的旧键并成存下那份: %d", got)
	}
	if got := p.shiftMs(ytmRsTestVideoID, "unison-richsynced"); got != 0 {
		t.Errorf("别的来源不偏: %d", got)
	}
	if p := ytmRsParseLyricPrefs(map[string]string{"lyric_pins": "{bad", "lyric_song_offsets": "[]"}, ytmRsTestVideoID); p.pin != "" ||
		p.shiftMs(ytmRsTestVideoID, "lrclib-synced") != 0 || len(p.order) != len(ytmRsProviderKeys) {
		t.Errorf("解不开的设置当没设: %+v", p)
	}

	l := ytmRsLyrics{Sync: "Word", Lines: []ytmRsLyricLine{
		ytmRsTestLine(1000, 500, "a", ytmRsLyricPart{Start: 1000, Dur: 500, Text: "a"}),
	}}
	if s := ytmRsShifted(l, 500); s.Lines[0].Start != 1500 || s.Lines[0].Parts[0].Start != 1500 || l.Lines[0].Start != 1000 ||
		l.Lines[0].Parts[0].Start != 1000 {
		t.Errorf("往后挪,原份不动: %+v / %+v", s.Lines[0], l.Lines[0])
	}
	if s := ytmRsShifted(l, -3000); s.Lines[0].Start != 0 || s.Lines[0].Parts[0].Start != 0 {
		t.Errorf("往前挪到 0 为止: %+v", s.Lines[0])
	}
}

// ytmRsTestDataDir:临时数据目录,downloads.json 里有 videoId 那首(track 为 nil 时不写 track)。
func ytmRsTestDataDir(t *testing.T, track *ytmRsTrack, appRON string) string {
	t.Helper()
	dir := t.TempDir()
	old := ytmRsDataDirOverride
	ytmRsDataDirOverride = dir
	t.Cleanup(func() { ytmRsDataDirOverride = old })
	entry := map[string]any{"path": "/tmp/x.m4a", "duration_ms": 213000, "loudness_db": nil}
	if track != nil {
		entry["track"] = track
	}
	raw, _ := json.Marshal(map[string]any{ytmRsTestVideoID: entry})
	if err := os.WriteFile(filepath.Join(dir, "downloads.json"), raw, 0o644); err != nil {
		t.Fatal(err)
	}
	if appRON != "" {
		if err := os.WriteFile(filepath.Join(dir, "app.ron"), []byte(appRON), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.MkdirAll(filepath.Join(dir, "lyrics"), 0o755); err != nil {
		t.Fatal(err)
	}
	return dir
}

func ytmRsTestTrack(artist, title string) *ytmRsTrack {
	tr := &ytmRsTrack{ID: ytmRsTestVideoID, Title: title}
	tr.Artists = append(tr.Artists, struct {
		Name string `json:"name"`
	}{artist})
	return tr
}

func writeYtmRsTestLyrics(t *testing.T, dir string, body []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "lyrics", ytmRsTestVideoID+".json"), body, 0o644); err != nil {
		t.Fatal(err)
	}
}

func ytmRsTestLyricsFile(t *testing.T) []byte {
	t.Helper()
	word := []ytmRsLyricLine{
		ytmRsTestLine(1000, 900, "first", ytmRsLyricPart{Start: 1000, Dur: 900, Text: "first"}),
		ytmRsTestLine(2000, 900, "second", ytmRsLyricPart{Start: 2000, Dur: 900, Text: "second"}),
		ytmRsTestLine(3000, 900, "third", ytmRsLyricPart{Start: 3000, Dur: 900, Text: "third"}),
	}
	raw, _ := json.Marshal(map[string]any{"sources": []json.RawMessage{
		ytmRsTestSource(t, "LrclibSynced", "Line", ytmRsTestLine(1000, 0, "lrclib one"), ytmRsTestLine(2000, 0, "lrclib two")),
		ytmRsTestSource(t, "UnisonRich", "Word", word...),
	}})
	return raw
}

// 正在用 ytm-rs 放、认得出 videoId、下载索引里记的就是这首:读它存下的那份;哪一道不成立都交空,照常靠别的源。
func TestYtmRsLocalLyricsGates(t *testing.T) {
	dir := ytmRsTestDataDir(t, ytmRsTestTrack("Rick Astley", "Never Gonna Give You Up"), "")
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	setNativeLyricSourcesForPlayer(ytmRsBundleID)
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer(""); noteKasetCurrentTrack("", "", "", "") })

	r, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up")
	if !ok || !strings.HasPrefix(r.yrc, "[1000,900](1000,900,0)first") || !strings.HasPrefix(r.lyr, "[00:01.00]first") ||
		r.srcDur != 213 || r.matchTitle != "Never Gonna Give You Up" || r.matchArtist != "Rick Astley" || !r.identityFromLocalClient {
		t.Fatalf("读到存下的逐字那份: %+v ok=%v", r, ok)
	}
	if want := (lyricsCreditRecord{By: lyricsCreditUnison, Page: unisonSongPage(ytmRsTestVideoID)}); want.Page == "" || r.credit != want || r.sourceURL != want.Page {
		t.Errorf("出自 Unison 的那份注明出处: %+v %q", r.credit, r.sourceURL)
	}

	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Together Forever"); ok {
		t.Error("报的不是记下 videoId 的那首,不读")
	}
	noteKasetCurrentTrack(kasetBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("videoId 是 Kaset 报的,不拿去找 ytm-rs 的文件")
	}
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", "")
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("认不出 videoId 不读")
	}
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", "../../etc/x")
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("不是 videoId 形状的不拼路径")
	}
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	setNativeLyricSourcesForPlayer(kasetBundleID)
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("不是在用 ytm-rs 放,不读")
	}
	setNativeLyricSourcesForPlayer(ytmRsBundleID)

	for name, body := range map[string][]byte{
		"坏 JSON": []byte(`{"sources": [`), "空文件": {}, "没有来源": []byte(`{"sources": []}`),
		"只有间奏": func() []byte {
			raw, _ := json.Marshal(map[string]any{"sources": []json.RawMessage{
				ytmRsTestSource(t, "UnisonRich", "Word", ytmRsLyricLine{Start: 0, Dur: 9000, Instrumental: true})}})
			return raw
		}(),
	} {
		writeYtmRsTestLyrics(t, dir, body)
		if r, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok || r.lyr != "" {
			t.Errorf("%s: 交空结果,退回正常检索: %+v", name, r)
		}
	}
	if err := os.Remove(filepath.Join(dir, "lyrics", ytmRsTestVideoID+".json")); err != nil {
		t.Fatal(err)
	}
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("没存歌词的不交")
	}
}

func TestYtmRsLocalLyricsNeedsTheDownload(t *testing.T) {
	setNativeLyricSourcesForPlayer(ytmRsBundleID)
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer(""); noteKasetCurrentTrack("", "", "", "") })

	dir := ytmRsTestDataDir(t, ytmRsTestTrack("Someone Else", "Another Song"), "")
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("下载索引里这个 videoId 记的是别的歌,不读")
	}

	dir = ytmRsTestDataDir(t, nil, "")
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); !ok {
		t.Error("老下载没记歌名的,只凭 videoId 认")
	}
	if err := os.WriteFile(filepath.Join(dir, "downloads.json"), []byte(`{}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("下载索引里没有这首(删了下载),不读")
	}
	if err := os.Remove(filepath.Join(dir, "downloads.json")); err != nil {
		t.Fatal(err)
	}
	if _, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up"); ok {
		t.Error("没有下载索引,不读")
	}
}

// app.ron 里钉了来源、调过单曲偏移:交的是它屏上那份、按它的偏移挪过的。
func TestYtmRsLocalLyricsFollowsItsPickAndOffset(t *testing.T) {
	ron := `{ "lyric_pins": "{\"` + ytmRsTestVideoID + `\":\"lrclib-synced\"}", "lyric_song_offsets": "{\"` + ytmRsTestVideoID +
		`|lrclib-synced\":0.25}", }`
	dir := ytmRsTestDataDir(t, ytmRsTestTrack("Rick Astley", "Never Gonna Give You Up"), ron)
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	setNativeLyricSourcesForPlayer(ytmRsBundleID)
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer(""); noteKasetCurrentTrack("", "", "", "") })
	r, ok := ytmRsLocalLyricsFor("Rick Astley", "Never Gonna Give You Up")
	if !ok || r.lyr != "[00:01.25]lrclib one\n[00:02.25]lrclib two\n" || r.yrc != "" {
		t.Errorf("钉的 LRCLIB 那份、往后 0.25 秒: %+v ok=%v", r, ok)
	}
	if !r.credit.IsZero() || r.sourceURL != "" {
		t.Errorf("不是出自 Unison 的不注明: %+v %q", r.credit, r.sourceURL)
	}
}

// 同源加权:用 ytm-rs 放时它存下的那份按本机身份进候选,跟别家同样带逐字时多 250 分。
func TestYtmRsLocalLyricsGetsNativeBonus(t *testing.T) {
	dir := ytmRsTestDataDir(t, ytmRsTestTrack("Rick Astley", "Never Gonna Give You Up"), "")
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	setNativeLyricSourcesForPlayer(ytmRsBundleID)
	t.Cleanup(func() { setNativeLyricSourcesForPlayer(""); noteKasetCurrentTrack("", "", "", "") })
	res := lyricProviderNamed(t, ytmRsLocalLyricsSource).Resolve(context.Background(), ProviderQuery{},
		RoundEnv{ForPlayingTrack: true, identityArtist: "Rick Astley", identityTitle: "Never Gonna Give You Up", granted: privLocalClientIdentity})
	r := res
	if r.yrc == "" {
		t.Fatalf("Resolve 交逐字那份: %#v", res)
	}
	d := lyricProviders().descriptor(ytmRsLocalLyricsSource)
	a := assembleSourceCandidate(d, r, assemblyRound{target: "zh"})
	if !a.ok || !a.candidate.hasWordTiming || !a.candidate.identityFromLocalClient || !a.candidate.onDevice {
		t.Fatalf("装成带逐字、本机身份的候选: %+v", a.candidate)
	}
	other := a.candidate
	other.source = lyricSourceLRCLIB
	other.identityFromLocalClient = false
	mine := scoreLyricCandidate("Rick Astley", "Never Gonna Give You Up", "", 213, a.candidate, false, 0)
	theirs := scoreLyricCandidate("Rick Astley", "Never Gonna Give You Up", "", 213, other, false, 0)
	if mine != theirs+250 {
		t.Errorf("同源加权 250: ytmrs=%d lrclib=%d", mine, theirs)
	}
	setNativeLyricSourcesForPlayer(kasetBundleID)
	if got := scoreLyricCandidate("Rick Astley", "Never Gonna Give You Up", "", 213, a.candidate, false, 0); got != theirs {
		t.Errorf("不用 ytm-rs 放时不加: %d vs %d", got, theirs)
	}
}

func TestYtmRsLyricsAvailableAndRecheck(t *testing.T) {
	dir := ytmRsTestDataDir(t, ytmRsTestTrack("Rick Astley", "Never Gonna Give You Up"), "")
	noteKasetCurrentTrack(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up", ytmRsTestVideoID)
	t.Cleanup(func() { noteKasetCurrentTrack("", "", "", "") })
	resetMemo := func() {
		ytmRsLyricsAvailMu.Lock()
		ytmRsLyricsAvailMemo.key, ytmRsLyricsAvailMemo.ok = "", false
		ytmRsLyricsAvailMu.Unlock()
	}
	resetMemo()
	t.Cleanup(resetMemo)
	if ytmRsLyricsAvailable(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up") {
		t.Fatal("还没存歌词")
	}
	writeYtmRsTestLyrics(t, dir, ytmRsTestLyricsFile(t))
	if !ytmRsLyricsAvailable(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up") {
		t.Fatal("存下了就有")
	}
	if ytmRsLyricsAvailable(kasetBundleID, "Rick Astley", "Never Gonna Give You Up") {
		t.Error("不是它在放,不算")
	}
	if ytmRsLyricsAvailable(ytmRsBundleID, "Rick Astley", "Together Forever") {
		t.Error("认不出 videoId 不算")
	}
	writeYtmRsTestLyrics(t, dir, []byte(`{"sources": []}`))
	if ytmRsLyricsAvailable(ytmRsBundleID, "Rick Astley", "Never Gonna Give You Up") {
		t.Error("文件变了(这回没词)不拿上一次的结论")
	}

	e := enrichEntry{Lyrics: bt("[00:01.00]x"), LyricsSource: "qq", LyricsSourcesSeen: []string{"qq"}, LyricsSourcesResponded: []string{"qq"}}
	for name, c := range map[string]struct {
		e                                   enrichEntry
		bundle                              string
		pinned, auto, available, wantWorthy bool
	}{
		"当初没见过、现在有了": {e, ytmRsBundleID, false, true, true, true},
		"别的播放器":      {e, kasetBundleID, false, true, true, false},
		"关了自动升级":     {e, ytmRsBundleID, false, false, true, false},
		"用户选定了源":     {e, ytmRsBundleID, true, true, true, false},
		"它没存":        {e, ytmRsBundleID, false, true, false, false},
		"已经见过它那份":    {enrichEntry{LyricsSourcesSeen: []string{ytmRsLocalLyricsSource}}, ytmRsBundleID, false, true, true, false},
		"它那份回过话":     {enrichEntry{LyricsSourcesResponded: []string{ytmRsLocalLyricsSource}}, ytmRsBundleID, false, true, true, false},
		"决策里它回过话": {enrichEntry{LyricsDecision: &lyricsDecision{SourcesResponded: []string{ytmRsLocalLyricsSource}}},
			ytmRsBundleID, false, true, true, false},
		"手改过":         {enrichEntry{ManualLyrics: true}, ytmRsBundleID, false, true, true, false},
		"纯音乐":         {enrichEntry{Instrumental: true}, ytmRsBundleID, false, true, true, false},
		"重试次数用完照样来一次": {enrichEntry{LyricsRetryCount: lyricsRetryMaxAttempts}, ytmRsBundleID, false, true, true, true},
	} {
		if got := ytmRsLyricsWorthRecheck(c.e, c.bundle, c.pinned, c.auto, c.available); got != c.wantWorthy {
			t.Errorf("%s: got %v", name, got)
		}
	}

	saved, savedRechecked := features(), ytmRsLyricsRechecked
	ytmRsLyricsRechecked = map[string]bool{}
	t.Cleanup(func() { setFeatures(saved); ytmRsLyricsRechecked = savedRechecked })
	featuresRef().LyricsAutoUpgrade = true
	featuresRef().LyricsSources = map[string]bool{"qq": true}
	const key = "rick astley|never gonna give you up|"
	scene := lyricsRecheckScene{bundleID: ytmRsBundleID, ytmRsLyrics: true}
	r := lyricsRecheckForLocked(key, e, scene)
	if !r.due() || r.String() != "ytmrs" {
		t.Fatalf("开播后认出 videoId、存下的能用,该起一轮: %+v (%q)", r, r.String())
	}
	r.consumeLocked(key)
	if ytmRsLyricsRecheckOnce(key) {
		t.Error("同一条重来过就不再来")
	}
	if again := lyricsRecheckForLocked(key, e, scene); again.ytmRs {
		t.Errorf("只来一次: %+v", again)
	}
	if r := lyricsRecheckForLocked("other|song|", e, lyricsRecheckScene{bundleID: ytmRsBundleID}); r.ytmRs {
		t.Errorf("没存不起: %+v", r)
	}
	src, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), "ytmRsLyricsAvail := ytmRsLyricsAvailable(bundleID, artist, title)") ||
		!containsCode(string(src), "ytmRsLyrics: ytmRsLyricsAvail,") {
		t.Error("trackEnrichment 锁外查 ytm-rs 存下的歌词、交给补查")
	}
}

func TestYtmRsLyricsFileOnlyForVideoIDs(t *testing.T) {
	dir := ytmRsTestDataDir(t, nil, "")
	if got := ytmRsLyricsFile(ytmRsTestVideoID); got != filepath.Join(dir, "lyrics", ytmRsTestVideoID+".json") {
		t.Errorf("videoId 那首的文件: %q", got)
	}
	for _, id := range []string{"", "../downloads", "dQw4w9WgXc/", "dQw4w9WgXcQQ"} {
		if got := ytmRsLyricsFile(id); got != "" {
			t.Errorf("%q 不是 videoId 的形状,不拼路径: %q", id, got)
		}
	}
	ytmRsDataDirOverride = ""
	if got := ytmRsLyricsFile(ytmRsTestVideoID); got != "" && !strings.HasSuffix(got, filepath.Join("ytm-rs", "lyrics", ytmRsTestVideoID+".json")) {
		t.Errorf("默认在 ytm-rs 的数据目录下: %q", got)
	}
}

func TestYtmRsNotedVideoIDOnlyFromYtmRs(t *testing.T) {
	t.Cleanup(func() { noteKasetCurrentTrack("", "", "", "") })
	noteKasetCurrentTrack(ytmRsBundleID, "A", "Song (Official Video)", ytmRsTestVideoID)
	if got := ytmRsNotedVideoID("A", "Song"); got != ytmRsTestVideoID {
		t.Errorf("歌名归一了再比: %q", got)
	}
	if got := ytmRsNotedVideoID("B", "Song"); got != "" {
		t.Errorf("歌手不同不认: %q", got)
	}
	noteKasetCurrentTrack(pearDesktopBundleID, "A", "Song", ytmRsTestVideoID)
	if got := ytmRsNotedVideoID("A", "Song"); got != "" {
		t.Errorf("Pear 报的不算: %q", got)
	}
	if got := notedVideoIDFor(pearDesktopBundleID, "A", "Song"); got != ytmRsTestVideoID {
		t.Errorf("别处照旧读得到: %q", got)
	}
	noteKasetCurrentTrack(spotifyBundleID, "A", "Song", ytmRsTestVideoID)
	if got := ytmRsNotedVideoID("A", "Song"); got != "" {
		t.Errorf("不带 videoId 的播放器清空: %q", got)
	}
}
