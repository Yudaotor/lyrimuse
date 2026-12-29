package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRomaLineDigestMatchesApp(t *testing.T) {
	// App 的 UserReading.romaLineDigest 用同一个值做 selftest,两边对得上才认得出用户写的那几句。
	if got := romaLineDigest("watashi"); got != "bc04493d" {
		t.Fatalf("got %s", got)
	}
}

func TestUserRomaLines(t *testing.T) {
	old := "[00:01.00]watakushi no\n[00:03.00]ashita\n[00:05.00]kimi"
	d := func(texts ...string) string {
		var out []string
		for _, s := range texts {
			out = append(out, romaLineDigest(s))
		}
		return strings.Join(out, " ")
	}
	cases := []struct{ name, roma, oldUser, want string }{
		{"只记改过的那一句", "[00:01.00]watashi no\n[00:03.00]ashita\n[00:05.00]kimi", "", d("watashi no")},
		{"原样交回", old, "", ""},
		{"只挪时间戳不算", "[00:01.50]watakushi no\n[00:03.00]ashita\n[00:05.00]kimi", "", ""},
		{"改成跟别的句子一样也算", "[00:01.00]ashita\n[00:03.00]ashita\n[00:05.00]kimi", "", d("ashita")},
		{"原来手改过的照留", old, d("ashita"), d("ashita")},
		{"原来手改过、现在没有了的去掉", "[00:01.00]watakushi no\n[00:03.00]asu", d("ashita"), d("asu")},
		{"新加的句子", old + "\n[00:07.00]sora", "", d("sora")},
		{"清空", "", d("ashita"), ""},
	}
	for _, c := range cases {
		if got := userRomaLines(c.roma, c.oldUser, old); got != c.want {
			t.Errorf("%s: got %q want %q", c.name, got, c.want)
		}
	}
	// 歌词文件夹里的文件可能是导出的那份:跟哪一份一样都算没改。
	if got := userRomaLines("[00:01.00]boku\n[00:03.00]asu", "", "[00:01.00]BOKU\n[00:03.00]ashita", "[00:01.00]boku\n[00:03.00]ashita"); got != d("asu") {
		t.Errorf("导出的那份: got %q", got)
	}
}

func TestApplySaveEditMarksUserRomaAndPinsExport(t *testing.T) {
	e := enrichEntry{Lyrics: bt("[00:01.00]私の\n[00:03.00]明日"), LyricsRoma: bt("[00:01.00]watakushi no\n[00:03.00]ashita")}
	roma := "[00:01.00]watashi no\n[00:03.00]ashita"
	want := romaLineDigest("watashi no")
	save := func(req enrichEditRequest) {
		t.Helper()
		req.Key, req.Lyrics = "k", e.Lyrics.String()
		if err := applySaveEdit(&e, req); err != nil {
			t.Fatal(err)
		}
	}
	save(enrichEditRequest{Roma: roma, MarkManual: true})
	if e.LyricsRomaUser != want {
		t.Fatalf("只记改过的那一句: %q", e.LyricsRomaUser)
	}
	if e.LyricsRomaExportRules != exportRomaPinned || e.LyricsRomaExport != nil {
		t.Fatalf("手改的读音照原样导出: rules=%d", e.LyricsRomaExportRules)
	}
	save(enrichEditRequest{Tr: "[00:01.00]我的", Roma: roma, MarkManual: true})
	if e.LyricsRomaUser != want {
		t.Fatal("读音没动,标记要留着")
	}
	save(enrichEditRequest{Roma: "[00:01.00]x", MarkManual: true, FromManualPick: true})
	if e.LyricsRomaUser != "" {
		t.Fatal("采纳候选的读音不算用户写的")
	}
}

func TestApplySaveEditUserKana(t *testing.T) {
	kana := "[kana:2あした]\n[00:00.00]明日へ"
	e := enrichEntry{Lyrics: bt("[00:01.00]明日へ\n[00:03.00]君と")}
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: e.Lyrics.String(), KanaUser: &kana, MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsKanaUser != kana {
		t.Fatalf("交来的假名标注原样存: %q", e.LyricsKanaUser)
	}
	// 没交假名、正文没变:不动。
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: e.Lyrics.String(), MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsKanaUser != kana {
		t.Fatal("没交假名时不动")
	}
	// 正文换了、那一行还在:留着(一行也留)。
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: "[00:01.00]明日へ\n[00:03.00]僕と", MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsKanaUser != kana {
		t.Fatalf("文字还一样的行留着: %q", e.LyricsKanaUser)
	}
	// 那一行改掉了:清空。
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: "[00:01.00]今日へ", MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if e.LyricsKanaUser != "" {
		t.Fatalf("对不上的行去掉: %q", e.LyricsKanaUser)
	}
}

func TestRefitUserKanaKeepsMatchingLines(t *testing.T) {
	kana := "[kana:2あした1きみ]\n[00:00.00]明日へ\n[00:00.00]君と"
	got := refitUserKana(kana, "[00:01.00]君と\n[00:05.00]別の行", "")
	if got != "[kana:1きみ]\n[00:00.00]君と" {
		t.Fatalf("got %q", got)
	}
	if refitUserKana("[kana:3あした]\n[00:00.00]明日", "[00:01.00]明日", "") != "" {
		t.Fatal("条目总数对不上整份不收")
	}
	if !strings.HasPrefix(refitUserKana(kana, "[00:01.00]明日へ", ""), "[kana:2あした]") {
		t.Fatal("一行也留")
	}
}

// 正文换了、罗马音没跟着换:只留用户写的、那一句正文没变的。
func TestUserRomaForNewLyrics(t *testing.T) {
	old, roma := "[00:01.00]私の\n[00:03.00]明日\n[00:05.00]君", "[00:01.00]watashi no\n[00:03.00]asu\n[00:05.00]kimi"
	user := romaLineDigest("watashi no") + " " + romaLineDigest("asu")
	for _, c := range []struct{ name, user, lyrics, want string }{
		{"改掉的那句去掉", user, "[00:01.00]私の\n[00:03.00]今日\n[00:05.00]君", "[00:01.00]watashi no"},
		{"时间戳挪了的去掉", user, "[00:01.50]私の\n[00:03.00]明日", "[00:03.00]asu"},
		{"没有手改过的", "", old, ""},
	} {
		if got := userRomaForNewLyrics(roma, c.user, old, c.lyrics); got != c.want {
			t.Errorf("%s: %q,要 %q", c.name, got, c.want)
		}
	}
}

// 在歌词管理里改正文、读音原样交回:用户写过的那句留着、标记留着;采纳候选照旧全清,假名标注也清。
func TestApplySaveEditKeepsUserRomaOfUnchangedLines(t *testing.T) {
	base := enrichEntry{Lyrics: bt("[00:01.00]私の\n[00:03.00]明日"), LyricsRoma: bt("[00:01.00]watashi no\n[00:03.00]ashita"),
		LyricsRomaUser: romaLineDigest("watashi no"), LyricsKanaUser: "[kana:1わたし]\n[00:00.00]私の"}
	req := enrichEditRequest{Key: "k", Lyrics: "[00:01.00]私の\n[00:03.00]今日", Roma: base.LyricsRoma.String(), MarkManual: true}
	e := base
	if err := applySaveEdit(&e, req); err != nil {
		t.Fatal(err)
	}
	if !e.LyricsRoma.EqualString("[00:01.00]watashi no") || e.LyricsRomaUser != base.LyricsRomaUser {
		t.Errorf("用户写的那句要留: %q %q", e.LyricsRoma, e.LyricsRomaUser)
	}
	req.FromManualPick = true
	e = base
	if err := applySaveEdit(&e, req); err != nil {
		t.Fatal(err)
	}
	if e.LyricsRomaUser != "" || e.LyricsKanaUser != "" || strings.Contains(e.LyricsRoma.String(), "watashi no") {
		t.Errorf("采纳候选回到自动的读音: %q %q %q", e.LyricsRoma, e.LyricsRomaUser, e.LyricsKanaUser)
	}
}

// 有用户写的句子时不按屏上规则重算导出读音,哪怕钉子因为别的输入变了已经作废。
func TestExportRomaSkipsUserRoma(t *testing.T) {
	e := enrichEntry{Lyrics: bt("[00:01.00]私の"), LyricsRoma: bt("[00:01.00]watashi no")}
	if !isExportRomaCandidate(e) {
		t.Fatal("前提:没手改过的要算")
	}
	e.LyricsRomaUser = romaLineDigest("watashi no")
	if isExportRomaCandidate(e) {
		t.Error("手改过的照原样导出")
	}
}

// 手动重新匹配:用户写过的读音、假名标注都清掉,正文一字不差时也换回自动的;自动重评不动它们。
func TestManualRematchDropsUserReadings(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	const artist, album = rescoreTestArtist, "Some Album"
	run := func(title string, manual bool, body string) enrichEntry {
		key := enrichKey(artist, title, album)
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(body), LyricsSource: "deezer", LyricsScore: 900,
			LyricsScoringVersion: lyricsScoringVersion - 1, LyricsRoma: bt("[00:05.00]mine"), LyricsRomaUser: romaLineDigest("mine"),
			LyricsKanaUser: "[kana:1x]\n[00:00.00]x"}})
		enrichMu.Unlock()
		if manual {
			rescoreLyricsWith(withManualLyricSearch(context.Background()), key, artist, title, album, 180, lyricsRescoreOpts{manual: true})
		} else {
			rescoreLyrics(context.Background(), key, artist, title, album, 180)
		}
		e, _ := cacheEntry(t, key)
		return e
	}
	if e := run("Same Auto", false, rescoreTestNewBody); e.LyricsRomaUser == "" || !e.LyricsRoma.EqualString("[00:05.00]mine") {
		t.Errorf("自动重评正文没变,不动用户的读音: %q", e.LyricsRoma)
	}
	for title, body := range map[string]string{"Same Manual": rescoreTestNewBody, "Other Manual": "[00:05.00]something else entirely"} {
		if e := run(title, true, body); e.LyricsRomaUser != "" || e.LyricsKanaUser != "" || strings.Contains(e.LyricsRoma.String(), "mine") {
			t.Errorf("%s:手动重新匹配要回到自动的读音: %q %q %q", title, e.LyricsRoma, e.LyricsRomaUser, e.LyricsKanaUser)
		}
	}
}

// 正文被用户清空过的条目走补空那条路:填上自动选的词之后,旧的手改读音不套到新词上。
func TestManualFillDropsUserReadings(t *testing.T) {
	setupRescoreTest(t, []string{"deezer"}, nil)
	const artist, title = rescoreTestArtist, "Emptied"
	key := enrichKey(artist, title, "")
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: {ManualLyrics: true, LyricsRomaUser: romaLineDigest("mine"), LyricsKanaUser: "[kana:1x]\n[00:00.00]x"}})
	enrichMu.Unlock()
	retryLyricsUpgradeWith(withManualLyricSearch(context.Background()), key, artist, title, "", 180, true, lyricsRescoreOpts{manual: true})
	if e, _ := cacheEntry(t, key); e.Lyrics.IsZero() || e.LyricsRomaUser != "" || e.LyricsKanaUser != "" {
		t.Errorf("手动匹配填上词之后还留着手改读音: 正文 %d 字节 %q %q", len(e.Lyrics.String()), e.LyricsRomaUser, e.LyricsKanaUser)
	}
}

// 导入歌词文件夹里改过的正文:用户写过、正文没变的那句读音留着,照原样导出。
func TestImportEditedLyricsKeepsUserRoma(t *testing.T) {
	const key = "A|k|X"
	fx := withExportRomaFixture(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]私の\n[00:03.00]明日"),
		LyricsRoma: bt("[00:01.00]watashi no\n[00:03.00]ashita"), LyricsRomaUser: romaLineDigest("watashi no")}}))
	path := filepath.Join(fx.dir, sanitizeLyricsFilename(key)+".lrc")
	if err := os.WriteFile(path, []byte(lyricsFileHeader("A", "k", "X", "", false, lyricsCreditRecord{})+"[00:01.00]私の\n[00:03.00]今日\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(path, later, later); err != nil {
		t.Fatal(err)
	}
	importLyricsFromFiles()
	e := exportRomaEntry(key)
	if !strings.Contains(e.Lyrics.String(), "今日") {
		t.Fatalf("前提:正文读进来了: %q", e.Lyrics)
	}
	if !e.LyricsRoma.EqualString("[00:01.00]watashi no") || e.LyricsRomaExportRules != exportRomaPinned {
		t.Errorf("用户写的那句要留、照原样导出: %q rules=%d", e.LyricsRoma, e.LyricsRomaExportRules)
	}
}
