package main

import (
	"strings"
	"testing"
)

func TestRomaUserDigestMatchesApp(t *testing.T) {
	// App 的 EnrichCacheReader.romaUserDigest 用同一个值做 selftest,两边对得上才认得出用户写的读音。
	if got := romaUserDigest("[00:01.00]watashi"); got != "ae60948a7111b8dc" {
		t.Fatalf("got %s", got)
	}
}

func TestUserWroteRoma(t *testing.T) {
	manual := enrichEditRequest{MarkManual: true}
	old := "[00:01.00]watakushi no\n[00:03.00]ashita"
	cases := []struct {
		name    string
		req     enrichEditRequest
		oldRoma string
		newRoma string
		oldUser bool
		want    bool
	}{
		{"改了一行", manual, old, "[00:01.00]watashi no\n[00:03.00]ashita", false, true},
		{"原样交回", manual, old, old, false, false},
		{"只挪时间戳、原来不是用户写的", manual, old, "[00:02.00]watakushi no\n[00:03.00]ashita", false, false},
		{"只挪时间戳、原来是用户写的", manual, old, "[00:02.00]watakushi no\n[00:03.00]ashita", true, true},
		{"原样交回、原来是用户写的", manual, old, old, true, true},
		{"采纳候选不算", enrichEditRequest{MarkManual: true, FromManualPick: true}, old, "[00:01.00]x", false, false},
		{"不标手改不算", enrichEditRequest{}, old, "[00:01.00]x", false, false},
		{"读音清空了", manual, old, "", true, false},
	}
	for _, c := range cases {
		if got := userWroteRoma(c.req, c.oldRoma, c.newRoma, c.oldUser); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestApplySaveEditMarksUserRomaAndPinsExport(t *testing.T) {
	e := enrichEntry{Lyrics: bt("[00:01.00]私の\n[00:03.00]明日"), LyricsRoma: bt("[00:01.00]watakushi no\n[00:03.00]ashita")}
	roma := "[00:01.00]watashi no\n[00:03.00]ashita"
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: e.Lyrics.String(), Roma: roma, MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if !romaIsUserWritten(e) || e.LyricsRomaUser != romaUserDigest(roma) {
		t.Fatalf("手改的读音要记指纹: %q", e.LyricsRomaUser)
	}
	if e.LyricsRomaExportRules != exportRomaPinned || e.LyricsRomaExport != nil {
		t.Fatalf("手改的读音照原样导出: rules=%d", e.LyricsRomaExportRules)
	}
	// 只改译文、读音原样交回:还是用户写的。
	if err := applySaveEdit(&e, enrichEditRequest{Key: "k", Lyrics: e.Lyrics.String(), Tr: "[00:01.00]我的", Roma: roma, MarkManual: true}); err != nil {
		t.Fatal(err)
	}
	if !romaIsUserWritten(e) {
		t.Fatal("读音没动,用户写的标记要留着")
	}
	// 别的路径换了读音:指纹对不上,不再算用户写的。
	e.LyricsRoma = bt("[00:01.00]watakushi no")
	if romaIsUserWritten(e) {
		t.Fatal("读音被换掉后不算用户写的")
	}
	// 采纳候选:不记。
	f := enrichEntry{Lyrics: bt("[00:01.00]私")}
	if err := applySaveEdit(&f, enrichEditRequest{Key: "k", Lyrics: "[00:01.00]私", Roma: "[00:01.00]watashi", MarkManual: true, FromManualPick: true}); err != nil {
		t.Fatal(err)
	}
	if f.LyricsRomaUser != "" {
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
