package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 只有歌名、占位、署名的纯文本里没有歌词;一两句的真歌词照样算。正文取自真实条目(LRCLIB 给李荣浩《贝贝》的纯文本、Deezer 给
// Greta Van Fleet《Into the Beginning》的、咪咕给 Max Richter《Sensorium》的,和几首只有一两句的真歌词)。
func TestPlainTextWithoutLyrics(t *testing.T) {
	for _, c := range []struct {
		name, raw, title string
		want             bool
	}{
		{"只有歌名", "贝贝", "贝贝", true},
		{"只有歌名、大小写不同", "Into the beginning", "Into the Beginning", true},
		{"歌名带「 - 歌手」", "贝贝 - 李荣浩\n\n贝贝", "贝贝", true},
		{"歌名去括号后相同", "Starbucks", "Starbucks (Radio Edit)", true},
		{"只有署名", "作曲 : Max Richter", "Sensorium", true},
		{"纯音乐占位", "纯音乐，请欣赏", "Sensorium", true},
		{"暂无歌词", "[00:00.00]暂无歌词", "Sonny T.", true},
		{"只有元数据标签", "[ti:贝贝]\n[ar:李荣浩]", "贝贝", true},
		{"两句经文", "Gate gate paragate\nParasamgate bodhi svaha", "The Heart Sutra", false},
		{"一长句念白", `"...de nem, nem hagynám itt a földet. olyan gyönyörű tavasszal..."`, "SZÉP AZ ÉLET (feat. SOMODY)", false},
		{"歌名加一句歌词", "Who dares to believe in me\nI believe in me", "Who Dares to Believe in Me", false},
		{"TTML 源码", embeddedTTML, "Song", true},
		{"JSON 源码", `{"lines": ["a", "b", "c"]}`, "Song", true},
		{"三行都是歌名", "Cookie\nCookie\nCookie", "Cookie", false},
		{"不知道歌名", "贝贝", "", false},
		{"不知道歌名、正文只剩标点", "...", "", false},
	} {
		if got := plainTextWithoutLyrics(c.raw, c.title); got != c.want {
			t.Errorf("%s:plainTextWithoutLyrics(%q, %q) = %v,期望 %v", c.name, c.raw, c.title, got, c.want)
		}
	}
}

// 纯文本兜底不收里面没有歌词的那条:李荣浩《贝贝》那一轮带时间轴的全是署名,只剩 LRCLIB 一行「贝贝」,应落成没有歌词;同一轮
// 别家有真纯文本时用别家的,本地文件那一档也一样跳过。
func TestPlainTextFallbackSkipsTextWithoutLyrics(t *testing.T) {
	beibei := scoredLyricCandidateResult{Source: lyricSourceLRCLIB, Score: -1, PlainTextOnly: true, Lyrics: "贝贝", Title: "贝贝"}
	credits := scoredLyricCandidateResult{Source: lyricSourceNetease, Score: -1, Lyrics: "[00:00.00]贝贝 - 李荣浩\n[00:01.00]词：李荣浩\n[00:02.00]曲：李荣浩", Title: "贝贝"}
	if lyrics, source := plainTextFallbackFor([]scoredLyricCandidateResult{credits, beibei}, plainTextQuery{}); lyrics != "" || source != "" {
		t.Fatalf("只有一行歌名的纯文本不该收:%q from %q", lyrics, source)
	}
	if lyrics, source := autoPlainTextFallback([]scoredLyricCandidateResult{credits, beibei}, "", plainTextQuery{}); lyrics != "" || source != "" {
		t.Fatalf("自动兜底同样不该收:%q from %q", lyrics, source)
	}
	real := scoredLyricCandidateResult{Source: lyricSourceQQ, Score: -1, PlainTextOnly: true, Lyrics: "第一句\n第二句\n第三句", Title: "贝贝"}
	if lyrics, source := plainTextFallbackFor([]scoredLyricCandidateResult{beibei, real}, plainTextQuery{}); source != lyricSourceQQ || lyrics != real.Lyrics {
		t.Fatalf("别家有真纯文本时用别家的,得到 %q from %q", lyrics, source)
	}
	local := scoredLyricCandidateResult{Source: "localfile", Score: -1, PlainTextOnly: true, Lyrics: "贝贝", Title: "贝贝"}
	if lyrics, source := plainTextFallbackFor([]scoredLyricCandidateResult{local, real}, plainTextQuery{}); source != lyricSourceQQ || lyrics != real.Lyrics {
		t.Fatalf("本地文件那一档里没有歌词的同样跳过,得到 %q from %q", lyrics, source)
	}
	short := scoredLyricCandidateResult{Source: lyricSourceLRCLIB, Score: -1, PlainTextOnly: true, Lyrics: "Gate gate paragate\nParasamgate bodhi svaha", Title: "The Heart Sutra"}
	if lyrics, _ := plainTextFallbackFor([]scoredLyricCandidateResult{short}, plainTextQuery{}); lyrics != short.Lyrics {
		t.Fatalf("两句的真歌词照收,得到 %q", lyrics)
	}
}

// 存量:自动收下的纯文本里没有歌词的清掉(连同来源),带时间轴的歌词、别的字段不动;真纯文本、用户导入的、选定来源的、锁定的、
// 校准过的不动;变空的正文小文件删掉;记了水位不再跑;接线在 demoteLowConfidenceLyrics 之后、exportLyricsFiles 之前。
func TestClearPlainTextWithoutLyrics(t *testing.T) {
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(dir, "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	const pinnedKey = "李荣浩|校准过|耳朵"
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+pinnedKey+`":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	plain := func(text, source string) enrichEntry {
		return enrichEntry{PlainLyrics: bt(text), PlainLyricsSource: source, CoverURL: "https://example.com/c.jpg", LyricsFillTS: 1795617735, LyricsFillCount: 1}
	}
	const beibeiKey = "李荣浩|贝贝|耳朵"
	timed := plain("贝贝", lyricSourceLRCLIB)
	timed.Lyrics, timed.LyricsSource = bt("[00:01.00]a\n[00:02.00]b\n[00:03.00]c"), lyricSourceQQ
	chosen := plain("选定来源", lyricSourceLRCLIB)
	chosen.LyricsSourceChoice = lyricSourceLRCLIB
	manual := plain("手改", lyricSourceLRCLIB)
	manual.ManualLyrics = true
	entries := enrichMapOf(map[string]enrichEntry{
		beibeiKey: plain("贝贝", lyricSourceLRCLIB),
		"Greta Van Fleet|Into the Beginning|Palace for the People":  plain("Into the beginning", lyricSourceDeezer),
		"马克思・李希特 & Tenebrae Choir|Sensorium|While The Flood Rages":  plain("作曲 : Max Richter", lyricSourceMigu),
		"李荣浩|贝贝~dur2|耳朵":                                            plain("贝贝", lyricSourceLRCLIB),
		"李荣浩|贝贝|有带时间轴的歌词":                                           timed,
		"Tallulah Rendall|The Heart Sutra|The Heart Sutra - Single": plain("Gate gate paragate\nParasamgate bodhi svaha", lyricSourceLRCLIB),
		"李荣浩|用户导入|贝贝":                                               plain("用户导入", importLyricsSource),
		"李荣浩|选定来源|贝贝":                                               chosen,
		"李荣浩|手改|贝贝":                                                 manual,
		pinnedKey:                                                   plain("校准过", lyricSourceLRCLIB),
	})
	const markupKey = "A|Song|标签里是 TTML"
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichCache.set(markupKey, plain(embeddedTTML, localFileLyricsSource))
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), beibeiKey)); err != nil {
		t.Fatalf("用例前提:《贝贝》有正文小文件:%v", err)
	}

	clearPlainTextWithoutLyrics()

	wantCleared := map[string]bool{beibeiKey: true, "Greta Van Fleet|Into the Beginning|Palace for the People": true,
		"马克思・李希特 & Tenebrae Choir|Sensorium|While The Flood Rages": true, "李荣浩|贝贝~dur2|耳朵": true, "李荣浩|贝贝|有带时间轴的歌词": true}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantCleared[k] {
			if !e.PlainLyrics.IsZero() || e.PlainLyricsSource != "" {
				t.Errorf("%s 的纯文本应清掉,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
			}
			if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource || e.CoverURL != before.CoverURL ||
				e.LyricsFillTS != before.LyricsFillTS || e.LyricsFillCount != before.LyricsFillCount {
				t.Errorf("%s 别的字段不该动", k)
			}
			continue
		}
		if !e.PlainLyrics.EqualString(before.PlainLyrics.String()) || e.PlainLyricsSource != before.PlainLyricsSource {
			t.Errorf("%s 不该动,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
		}
	}
	enrichMu.Unlock()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), beibeiKey)); !os.IsNotExist(err) {
		t.Errorf("清空后的正文小文件应删掉:%v", err)
	}
	var saved map[string]map[string]any
	if err := json.Unmarshal(mustRead(t, enrichPath), &saved); err != nil || saved[beibeiKey] == nil || saved[beibeiKey]["plain_lyrics_source"] != nil {
		t.Errorf("清掉之后应落盘:%v %v", err, saved[beibeiKey])
	}
	if !migrationDone(migrationPlainTextWithoutLyrics, migrationPlainTextWithoutLyricsVersion) {
		t.Error("跑完应记上水位")
	}
	enrichMu.Lock()
	if e := enrichCache.at(markupKey); !e.PlainLyrics.IsZero() || e.PlainLyricsSource != "" || e.LyricsFillTS != 0 || e.LyricsFillCount != 0 {
		t.Errorf("文件标签里的 TTML 源码应清掉、退避归零,得到 %.40q from %q fill=%d/%d", e.PlainLyrics.String(), e.PlainLyricsSource, e.LyricsFillTS, e.LyricsFillCount)
	}
	enrichMu.Unlock()
	main := readTestdata(t, "main.go")
	step := strings.Index(main, `startupStep("clearPlainTextWithoutLyrics", clearPlainTextWithoutLyrics)`)
	prev := strings.Index(main, `startupStep("demoteLowConfidenceLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 demoteLowConfidenceLyrics 之后、exportLyricsFiles 之前跑 clearPlainTextWithoutLyrics")
	}

	enrichMu.Lock()
	enrichCache.set("李荣浩|新来的|耳朵", plain("新来的", lyricSourceLRCLIB))
	enrichMu.Unlock()
	clearPlainTextWithoutLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("李荣浩|新来的|耳朵").PlainLyrics.IsZero() {
		t.Error("记了水位之后不该再清")
	}
}
