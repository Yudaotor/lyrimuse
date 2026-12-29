package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 写 LyricsSource 的地方都同时写 LyricsCredit(出处跟来源同进同出)。
func TestLyricsCreditWrittenWithSource(t *testing.T) {
	assertWrittenWithLyricsSource(t, "LyricsCredit")
}

func TestUnisonPageURL(t *testing.T) {
	const good = "https://unison.betterlyrics.org/song/abc_-9"
	for raw, want := range map[string]string{
		good:       good,
		" " + good: good,
		"https://UNISON.betterlyrics.org:443/song/abc_-9":   good,
		"http://unison.betterlyrics.org/song/abc":           "",
		"https://unison.betterlyrics.org.evil.com/song/a":   "",
		"https://user@unison.betterlyrics.org/song/abc":     "",
		"https://unison.betterlyrics.org:8443/song/abc":     "",
		"https://unison.betterlyrics.org/song/abc?x=1":      "",
		"https://unison.betterlyrics.org/song/abc#x":        "",
		"https://unison.betterlyrics.org/song/abc/def":      "",
		"https://unison.betterlyrics.org/curator/abc":       "",
		"https://unison.betterlyrics.org/song/":             "",
		"javascript:alert(1)//unison.betterlyrics.org/song": "",
	} {
		if got := unisonPageURL(raw); got != want {
			t.Errorf("%s → %q,要 %q", raw, got, want)
		}
	}
}

func TestLyricsCreditName(t *testing.T) {
	for raw, want := range map[string]string{
		"  Tester\n\tOne ": "Tester One",
		"\u202eevil\u0000": "evil",
		"小明":               "小明",
		"":                 "",
		strings.Repeat("字", lyricsCreditNameMax+5): strings.Repeat("字", lyricsCreditNameMax),
	} {
		if got := lyricsCreditName(raw); got != want {
			t.Errorf("%q → %q", raw, got)
		}
	}
}

func TestLyricsCreditVerified(t *testing.T) {
	good := lyricsCreditRecord{By: "unison", Page: "https://unison.betterlyrics.org/song/a", Submitter: "T", SubmitterID: "k1", ID: 3, Query: "v=a", ETag: "e", CheckedAt: 9}
	if good.verified() != good {
		t.Errorf("好的原样留着: %+v", good.verified())
	}
	for name, edit := range map[string]func(*lyricsCreditRecord){
		"认不出的库": func(c *lyricsCreditRecord) { c.By = "other" },
		"别处的地址": func(c *lyricsCreditRecord) { c.Page = "https://example.com/song/a" },
		"没有地址":  func(c *lyricsCreditRecord) { c.Page = "" },
	} {
		c := good
		edit(&c)
		if !c.verified().IsZero() {
			t.Errorf("%s 整份不要: %+v", name, c.verified())
		}
	}
	bad := good
	bad.SubmitterID = "../x"
	if v := bad.verified(); v.SubmitterID != "" || v.Submitter != "T" {
		t.Errorf("编号不像编号只去掉编号: %+v", v)
	}
	if !good.fits("unison") || !good.fits(ytmRsLocalLyricsSource) || !good.fits("") || !good.fits(localFileLyricsSource) || !good.fits(importLyricsSource) || good.fits("qq") || !(lyricsCreditRecord{}).fits("qq") {
		t.Error("出处只跟 unison / ytm-rs 的歌词走")
	}
}

// 没有出处的条目不多写字段;有的原样存回来。
func TestLyricsCreditJSON(t *testing.T) {
	raw, _ := json.Marshal(enrichEntry{Lyrics: bt(unisonTestLRC), LyricsSource: "qq"})
	if strings.Contains(string(raw), "credit") {
		t.Errorf("别家的条目多了字段: %s", raw)
	}
	c := lyricsCreditRecord{By: "unison", Page: "https://unison.betterlyrics.org/song/a", Submitter: "T", SubmitterID: "k1", ID: 3, Query: "v=a", ETag: `W/"e"`, CheckedAt: 9}
	raw, _ = json.Marshal(enrichEntry{Lyrics: bt(unisonTestLRC), LyricsSource: "unison", LyricsCredit: c, PlainLyricsCredit: c})
	var back enrichEntry
	if err := json.Unmarshal(raw, &back); err != nil || back.LyricsCredit != c || back.PlainLyricsCredit != c {
		t.Errorf("存回来 %+v %v", back.LyricsCredit, err)
	}
	for _, k := range []string{`"lyrics_credit"`, `"plain_lyrics_credit"`, `"submitter_id"`, `"checked_at"`} {
		if !strings.Contains(string(raw), k) {
			t.Errorf("缺 %s", k)
		}
	}
}

// 要注明出处的歌词不随「正在播放」公开出去;别家的照送。
func TestCreditedLyricsStayPrivate(t *testing.T) {
	s := snapshot{Title: unisonTestTitle, Artist: unisonTestArtist, Playing: true}
	for name, c := range map[string]struct {
		credit lyricsCreditRecord
		sent   bool
	}{
		"别家的":    {lyricsCreditRecord{}, true},
		"Unison": {lyricsCreditRecord{By: lyricsCreditUnison, Page: unisonSongPage("vid1")}, false},
	} {
		e := enrichEntry{Lyrics: bt(unisonTestLRC), LyricsTr: bt("[00:01.00]t"), LyricsRoma: bt("[00:01.00]r"), LyricsYRC: bt("[1000,900](1000,900,0)x"),
			LyricsSource: "lrclib", LyricsCredit: c.credit, KuwoURL: "https://example.com/k"}
		enr := e.fields()
		info, st := lbMetaWith(s, enr).AdditionalInfo, relayStateWith(s, enr, true, "mac", 0, true)
		for _, k := range []string{"lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc", "lyrics_source"} {
			if _, ok := info[k]; ok != c.sent {
				t.Errorf("%s:ListenBrainz 载荷有 %s=%v", name, k, ok)
			}
		}
		for _, k := range []string{"lyrics", "lyricsTr", "lyricsRoma", "lyricsYRC", "lyricsSource"} {
			if v, _ := st[k].(string); (v != "") != c.sent {
				t.Errorf("%s:中继 %s=%q", name, k, v)
			}
		}
		if _, ok := info[fieldLyricsCreditBy]; ok || info["kuwo_url"] == nil {
			t.Errorf("%s:载荷 %v", name, info)
		}
	}
}

var testLyricsCredit = lyricsCreditRecord{By: "unison", Page: "https://unison.betterlyrics.org/song/vid1", Submitter: "Tester [One] A&B", SubmitterID: "k1",
	ID: 3, Query: "v=vid1", ETag: "e", CheckedAt: 9}

// 采纳候选把候选的出处写进条目;来源没变的手改留着;采纳时没给、换了来源、核不过的清掉。纯文本那一栏自己跟着自己的来源走。
func TestSaveEditCarriesCredit(t *testing.T) {
	setUpEnrichEditTest(t, newEnrichMap(0))
	save := func(req enrichEditRequest) enrichEntry {
		req.Key = editKey
		if res := applyEnrichEdit(req); !res.OK {
			t.Fatalf("%+v → %+v", req, res)
		}
		e, _ := cacheEntry(t, editKey)
		return e
	}
	pick := enrichEditRequest{Op: "save_edit", Lyrics: unisonTestLRC, Source: "unison", FromManualPick: true, Credit: testLyricsCredit}
	if e := save(pick); e.LyricsCredit != testLyricsCredit {
		t.Errorf("采纳:%+v", e.LyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_edit", Lyrics: unisonTestLRC + "\n[00:09.00]more", Source: "unison", MarkManual: true}); e.LyricsCredit != testLyricsCredit {
		t.Errorf("来源没变的手改留着:%+v", e.LyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_edit", Lyrics: unisonTestLRC, Source: "qq", MarkManual: true}); !e.LyricsCredit.IsZero() {
		t.Errorf("换了来源清掉:%+v", e.LyricsCredit)
	}
	save(pick)
	if e := save(enrichEditRequest{Op: "save_edit", Lyrics: unisonTestLRC + "\n[00:09.00]more", MarkManual: true}); e.LyricsCredit != testLyricsCredit || e.LyricsSource != "" {
		t.Errorf("手改几个字仍是那份歌词:%+v", e.LyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_plain_text", PlainLyrics: unisonTestPlain}); e.PlainLyricsCredit != testLyricsCredit {
		t.Errorf("手改成纯文本:%+v", e.PlainLyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_edit", Lyrics: "[00:01.00]entirely\n[00:03.00]different", MarkManual: true}); !e.LyricsCredit.IsZero() {
		t.Errorf("整份换掉:%+v", e.LyricsCredit)
	}
	save(pick)
	bare := pick
	bare.Credit = lyricsCreditRecord{}
	if e := save(bare); !e.LyricsCredit.IsZero() {
		t.Errorf("采纳时没给清掉:%+v", e.LyricsCredit)
	}
	bad := pick
	bad.Credit.Page = "https://example.com/song/vid1"
	if e := save(bad); !e.LyricsCredit.IsZero() {
		t.Errorf("核不过的不写:%+v", e.LyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_plain_text", PlainLyrics: unisonTestPlain, PlainLyricsSource: "unison", Credit: testLyricsCredit}); e.PlainLyricsCredit != testLyricsCredit {
		t.Errorf("纯文本的出处:%+v", e.PlainLyricsCredit)
	}
	if e := save(enrichEditRequest{Op: "save_plain_text", PlainLyrics: unisonTestPlain, PlainLyricsSource: "genius"}); !e.PlainLyricsCredit.IsZero() {
		t.Errorf("换成别家的纯文本:%+v", e.PlainLyricsCredit)
	}
}

// 导出的文件头写明出处和提交者,缓存丢了拿文件补回来时出处跟着回来;条目里有的(还带着复查用的东西)不被文件盖掉。
func TestLyricsFileCarriesCredit(t *testing.T) {
	inFile := testLyricsCredit
	inFile.ID, inFile.Query, inFile.ETag, inFile.CheckedAt = 0, "", "", 0
	key := enrichKey("A", "T", "X")
	dir := withExportFixture(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(unisonTestLRC), LyricsSource: "unison", LyricsCredit: testLyricsCredit}}))
	exportLyricsFiles()
	path := filepath.Join(dir, sanitizeLyricsFilename(key)+".lrc")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range []string{"[lyricsfrom:Unison https://unison.betterlyrics.org/song/vid1]\n",
		"[submittedby:Tester [One] A&B https://unison.betterlyrics.org/curator/k1]\n"} {
		if !strings.Contains(string(raw), line) {
			t.Errorf("文件头缺 %q:%q", line, raw)
		}
	}
	if p := parseLyricsBytes(raw); !p.ok || p.credit != inFile || p.body != unisonTestLRC {
		t.Errorf("读回来 %+v", p)
	}

	importLyricsFrom(dir, false)
	if e := enrichEntryNow(key); e.LyricsCredit != testLyricsCredit {
		t.Errorf("条目里有的不动:%+v", e.LyricsCredit)
	}
	setEntry := func(e *enrichEntry) {
		enrichMu.Lock()
		defer enrichMu.Unlock()
		enrichCache.del(key)
		if e != nil {
			enrichCache.set(key, *e)
		}
	}
	setEntry(nil)
	importLyricsFrom(dir, false)
	if e := enrichEntryNow(key); e.LyricsSource != "unison" || e.LyricsCredit != inFile {
		t.Errorf("从文件补回来:%q %+v", e.LyricsSource, e.LyricsCredit)
	}

	// 用户把文件换成别家的:原来的出处不跟着新来源走。
	other := lyricsFileHeader("A", "T", "X", "qq", false, lyricsCreditRecord{}) + "[00:01.00]other"
	if err := os.WriteFile(path, []byte(other), 0o644); err != nil {
		t.Fatal(err)
	}
	importLyricsFrom(dir, false)
	if e := enrichEntryNow(key); e.LyricsSource != "qq" || !e.LyricsCredit.IsZero() {
		t.Errorf("换了来源:%q %+v", e.LyricsSource, e.LyricsCredit)
	}
}

// 头部里的出处:没有提交者、没有编号也读得回来;别处的地址不认,但那几行照样算头部;没有出处的文件跟原来逐字节一样。
func TestLyricsFileHeaderCreditForms(t *testing.T) {
	page := testLyricsCredit.Page
	for name, c := range map[string]lyricsCreditRecord{
		"没有提交者": {By: "unison", Page: page},
		"没有编号":  {By: "unison", Page: page, Submitter: "T"},
		"都有":    {By: "unison", Page: page, Submitter: "T", SubmitterID: "k-1"},
	} {
		if p := parseLyricsBytes([]byte(lyricsFileHeader("A", "T", "X", "unison", true, c) + unisonTestLRC)); !p.ok || !p.manual || p.credit != c || p.body != unisonTestLRC {
			t.Errorf("%s:%+v", name, p)
		}
	}
	forged := "[ar:A]\n[ti:T]\n[al:X]\n[source:unison]\n[lyricsfrom:Unison https://example.com/song/a]\n\n[00:01.00]x"
	if p := parseLyricsBytes([]byte(forged)); !p.ok || !p.credit.IsZero() || p.body != "[00:01.00]x" {
		t.Errorf("别处的地址:%+v", p)
	}
	if got := lyricsFileHeader("A", "T", "X", "qq", false, lyricsCreditRecord{}); got != "[ar:A]\n[ti:T]\n[al:X]\n[source:qq]\n\n" {
		t.Errorf("没有出处:%q", got)
	}
}

// 逐字文件(TTML / QRC / KRC / YRC)同样带出处。
func TestLyricsWordFileCarriesCredit(t *testing.T) {
	in := lyricsWordSampleInput()
	in.credit = testLyricsCredit
	for _, f := range []lyricsWordFormat{lyricsWordTTML, lyricsWordKRC, lyricsWordYRC} {
		plain := encodeLyricsWordText(f, in)
		for _, want := range []string{testLyricsCredit.Page, "k1"} {
			if !strings.Contains(plain, want) {
				t.Errorf("%s 缺 %s:%s", f, want, plain[:min(len(plain), 400)])
			}
		}
		if p := decodeLyricsWordText(f, plain); !p.ok || p.body == "" {
			t.Errorf("%s 带出处之后读不回来:%+v", f, p)
		}
	}
	if plain := encodeLyricsWordText(lyricsWordTTML, lyricsWordSampleInput()); strings.Contains(plain, "lyricsfrom") {
		t.Error("没有出处的 TTML 多了属性")
	}
}

// 要注明出处的那份,译文、读音、原词都不借给别的来源的候选。
func TestCreditedLyricsAreNotLent(t *testing.T) {
	withTranslationTarget(t, "zh-CN")
	body, tr := borrowJaLyrics(10, 10000, true)
	for name, credit := range map[string]lyricsCreditRecord{"有出处": testLyricsCredit, "没有出处": {}} {
		in := []scoredLyricCandidateResult{
			{Source: "lrclib", Score: 700, Lyrics: body},
			{Source: "unison", Score: 600, Lyrics: body, LyricsTr: tr, LyricsTrLang: "zh", LyricsRoma: "[00:01.00]r", Credit: credit},
		}
		lent := credit.IsZero()
		if got := borrowHokkienRoma("[00:01.00]别的正文", in); (got != "") && !lent {
			t.Errorf("%s:读音借出去了 %q", name, got)
		}
		if got := unmaskDonors(in, 0, func(r *scoredLyricCandidateResult) string { return r.Lyrics }); (len(got) > 0) != lent {
			t.Errorf("%s:原词 %d 行", name, len(got))
		}
		applyBorrowedTranslations(in)
		if (in[0].LyricsTrFrom == "unison") != lent {
			t.Errorf("%s:译文 from=%q", name, in[0].LyricsTrFrom)
		}
	}
}

// 写进歌曲文件:逐行歌词的出处写在头部,Apple Music 只写文字的写在末尾;没有出处的一个字节都不多。读回来认得出是同一份出处。
func TestSongFileCarriesCredit(t *testing.T) {
	const key = "a|credit|"
	inFile := testLyricsCredit
	inFile.ID, inFile.Query, inFile.ETag, inFile.CheckedAt = 0, "", "", 0
	write := func(player string, e enrichEntry) string {
		setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{key: e}))
		path := writeTemp(t, "m.mp3", writebackAudio(3000))
		if res := applyEnrichEdit(enrichEditRequest{Op: "write_file_lyrics", Key: key, FilePath: path, Player: player}); !res.OK {
			t.Fatalf("%+v", res)
		}
		return readLocalFileTags(path).lyrics
	}
	timed := write(reampBundleID, enrichEntry{Lyrics: bt(unisonTestLRC), LyricsCredit: testLyricsCredit})
	if want := testLyricsCredit.fileHeader() + normalizeWritebackLyrics(unisonTestLRC); timed != want {
		t.Errorf("逐行:%q", timed)
	}
	if got := lyricsCreditInFile(timed); got != inFile {
		t.Errorf("逐行读回来:%+v", got)
	}
	const tail = "\n\nLyrics from Unison: https://unison.betterlyrics.org/song/vid1\nSubmitted by Tester [One] A&B: https://unison.betterlyrics.org/curator/k1"
	if got, want := write(appleMusicBundleID, enrichEntry{Lyrics: bt(unisonTestLRC), LyricsCredit: testLyricsCredit}), lrcToPlainText(unisonTestLRC)+tail; got != want {
		t.Errorf("只写文字:%q", got)
	}
	if got := write(reampBundleID, enrichEntry{PlainLyrics: bt(unisonTestPlain), PlainLyricsCredit: testLyricsCredit}); !strings.HasSuffix(got, tail) {
		t.Errorf("纯文本:%q", got)
	}
	if got := write(reampBundleID, enrichEntry{Lyrics: bt(unisonTestLRC)}); got != normalizeWritebackLyrics(unisonTestLRC) {
		t.Errorf("没有出处:%q", got)
	}
}

// 文件里写着出处的歌词,由本地文件、手动导入两条路进来时出处都跟着。
func TestCreditReadFromFile(t *testing.T) {
	inFile := testLyricsCredit
	inFile.ID, inFile.Query, inFile.ETag, inFile.CheckedAt = 0, "", "", 0
	word := lyricsWordSampleInput()
	word.credit = testLyricsCredit
	ttml := encodeLyricsWordText(lyricsWordTTML, word)
	exported := lyricsFileHeader("A", "T", "X", "unison", false, testLyricsCredit) + unisonTestLRC
	for name, c := range map[string]struct {
		text string
		want lyricsCreditRecord
	}{
		"导出的 LRC":    {exported, inFile},
		"CRLF":       {strings.ReplaceAll(exported, "\n", "\r\n"), inFile},
		"TTML":       {ttml, inFile},
		"没有提交者":      {"[lyricsfrom:Unison " + testLyricsCredit.Page + "]\n" + unisonTestLRC, lyricsCreditRecord{By: "unison", Page: testLyricsCredit.Page}},
		"别处的地址":      {"[lyricsfrom:Unison https://example.com/song/a]\n" + unisonTestLRC, lyricsCreditRecord{}},
		"只有提交者":      {"[submittedby:T]\n" + unisonTestLRC, lyricsCreditRecord{}},
		"写在歌词后面的":    {strings.Repeat("[00:01.00]la\n", lyricsCreditFileLines) + exported, lyricsCreditRecord{}},
		"没有出处":       {unisonTestLRC, lyricsCreditRecord{}},
		"没有出处的 TTML": {encodeLyricsWordText(lyricsWordTTML, lyricsWordSampleInput()), lyricsCreditRecord{}},
	} {
		if got := lyricsCreditInFile(c.text); got != c.want {
			t.Errorf("%s:%+v", name, got)
		}
	}
	for file, text := range map[string]string{"a.lrc": exported, "a.ttml": ttml} {
		res := parseImportedLyrics([]importLyricsFile{{Name: file, Data: []byte(text)}}, "")
		if res.Candidate == nil || res.Candidate.Credit != inFile {
			t.Errorf("导入 %s:%+v", file, res)
		}
	}
	if r, ok := playEmbedded(t, mp3WithUSLT(t, "[lyricsfrom:Unison "+testLyricsCredit.Page+"]\n"+embeddedLRC)); !ok || r.credit.Page != testLyricsCredit.Page {
		t.Errorf("本地文件:%+v ok=%v", r.credit, ok)
	}
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	if err := saveImportedLyrics(importedLyricsRecord{Key: enrichKey("A", "Stored", ""), Lyrics: unisonTestLRC, ImportedAt: 1, Credit: inFile}); err != nil {
		t.Fatal(err)
	}
	if r, ok := importedLyricsFor("A", "Stored", "", 0); !ok || r.credit != inFile {
		t.Errorf("导入库:%+v ok=%v", r.credit, ok)
	}
}
