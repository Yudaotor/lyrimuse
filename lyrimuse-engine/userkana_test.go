package main

import (
	"strings"
	"testing"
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
