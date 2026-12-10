package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// ytmRsTestRON 拼一份 eframe 存法的 app.ron:session 是 JSON 文本按 Rust 规则转义后的字符串。
func ytmRsTestRON(session, repeat, playSongs string) string {
	esc := strings.NewReplacer(`\`, `\\`, `"`, `\"`, "’", `\u{2019}`).Replace(session)
	return "{\n    \"volume\": \"0\",\n    \"session\": \"" + esc + "\",\n    \"repeat\": \"" + repeat +
		"\",\n    \"play_songs\": \"" + playSongs + "\",\n}"
}

const ytmRsTestSession = `{"queue":[` +
	`{"id":"ltrMfT4Qz5Y","title":"Footloose (Official Video)","artists":[{"name":"Kenny Loggins","id":"x"}],"album":null,"duration":176,"music_video":true,"video":true},` +
	`{"id":"aaaaaaaaaaa","title":"Get Lucky (feat. Pharrell Williams and Nile Rodgers)","artists":[{"name":"Daft Punk"},{"name":"Pharrell Williams"}],"album":{"name":"Random Access Memories"},"duration":369},` +
	`{"id":"bbbbbbbbbbb","title":"Take On Me","artists":[{"name":"a-ha"}],"album":null,"duration":244,"music_video":true,"video":true},` +
	`{"id":"ccccccccccc","title":"Taylor’s Song","artists":[{"name":"Taylor Swift"}],"album":{"name":"Fearless (Taylor’s Version)"},"duration":232}` +
	`],"index":0,"position_ms":56444,"playing_as":{"id":"cZci6M4e0WE","title":"Footloose (From \"Footloose\" Soundtrack)","artists":[{"name":"Kenny Loggins"}],"album":{"name":"Footloose"},"duration":226}}`

func TestRonStringMapDecodesRustEscapes(t *testing.T) {
	m, ok := ronStringMap(`{ "a": "x\"y\\z\u{2019}\n", "b": "", }`)
	if !ok || m["a"] != "x\"y\\z’\n" || m["b"] != "" {
		t.Fatalf("got %q ok=%v", m, ok)
	}
	for _, bad := range []string{``, `[]`, `{"a": 1}`, `{"a": "x"`, `{"a": "\q"}`, `{"a": "\u{zz}"}`} {
		if _, ok := ronStringMap(bad); ok {
			t.Errorf("%q should not parse", bad)
		}
	}
}

func TestYtmRsUpcomingFromSession(t *testing.T) {
	s, ok := ytmRsParseSettings(ytmRsTestRON(ytmRsTestSession, "off", "1"))
	if !ok {
		t.Fatal("session did not parse")
	}
	// 系统会话报的是它真在放的歌曲版(playing_as),当前序号那一格是 MV,两样都认。
	got, ok := ytmRsUpcomingFrom(s, "Kenny Loggins", `Footloose (From "Footloose" Soundtrack)`, 5)
	if !ok || len(got) != 2 {
		t.Fatalf("got %+v ok=%v", got, ok)
	}
	if got[0].artist != "Daft Punk, Pharrell Williams" || got[0].album != "Random Access Memories" || got[0].duration != 369 ||
		got[0].videoID != "" {
		t.Errorf("first upcoming %+v", got[0])
	}
	if got[1].title != "Taylor’s Song" || got[1].album != "Fearless (Taylor’s Version)" {
		t.Errorf("escaped quote not decoded: %+v", got[1])
	}
	// 放的是 MV 本身时(play_songs 关),MV 那一格照常预取。
	s.playSongs = false
	if got, _ := ytmRsUpcomingFrom(s, "Kenny Loggins", "Footloose (Official Video)", 5); len(got) != 3 || got[1].title != "Take On Me" {
		t.Errorf("play_songs off: %+v", got)
	}
}

// 当前序号那一格是 MV、系统会话报的是它真在放的歌曲版(两者歌名归一后不同),靠 playing_as 认出当前这首;
// 不在当前序号上的歌在队列里出现两次时认不准,退回。
func TestYtmRsUpcomingPlayingAsAndDuplicates(t *testing.T) {
	session := `{"queue":[` +
		`{"id":"ZK4_G4ZhvbA","title":"The Doobie Brothers - What a Fool Believes (Official Audio)","artists":[{"name":"The Doobie Brothers"}],"duration":227,"music_video":true,"video":true},` +
		`{"id":"x1","title":"Take On Me","artists":[{"name":"a-ha"}],"album":{"name":"Hunting High and Low"},"duration":225},` +
		`{"id":"x2","title":"Take On Me","artists":[{"name":"a-ha"}],"album":{"name":"Hunting High and Low"},"duration":225},` +
		`{"id":"x3","title":"Africa","artists":[{"name":"TOTO"}],"album":{"name":"Toto IV"},"duration":295}` +
		`],"index":0,"playing_as":{"id":"o1BqHjNafRk","title":"What a Fool Believes","artists":[{"name":"The Doobie Brothers"}],"album":{"name":"Minute by Minute"},"duration":224}}`
	s, ok := ytmRsParseSettings(ytmRsTestRON(session, "off", "1"))
	if !ok {
		t.Fatal("session did not parse")
	}
	if got, ok := ytmRsUpcomingFrom(s, "The Doobie Brothers", "What a Fool Believes", 5); !ok || len(got) != 3 || got[0].title != "Take On Me" {
		t.Errorf("playing_as: %+v ok=%v", got, ok)
	}
	if _, ok := ytmRsUpcomingFrom(s, "a-ha", "Take On Me", 5); ok {
		t.Error("a song listed twice away from the current index must fall back")
	}
	// 后面只剩 MV(放的是配对的歌曲版、歌名事先不知道):一首都预取不了,退回同专辑预取。
	s.session.Queue = s.session.Queue[:1]
	s.session.Queue = append(s.session.Queue, ytmRsTrack{Title: "Take On Me", MusicVideo: true, Video: true})
	if got, ok := ytmRsUpcomingFrom(s, "The Doobie Brothers", "What a Fool Believes", 5); ok || len(got) != 0 {
		t.Errorf("only music videos ahead must fall back: %+v ok=%v", got, ok)
	}
}

func TestYtmRsUpcomingRepeatAndMismatch(t *testing.T) {
	s, _ := ytmRsParseSettings(ytmRsTestRON(ytmRsTestSession, "one", "1"))
	if got, ok := ytmRsUpcomingFrom(s, "Kenny Loggins", "Footloose (Official Video)", 5); !ok || len(got) != 0 {
		t.Errorf("repeat one: %+v ok=%v", got, ok)
	}
	// 当前这首在最后一格:不循环到此为止,列表循环接回开头(跳过 MV)。
	s.repeat = "off"
	if got, ok := ytmRsUpcomingFrom(s, "Taylor Swift", "Taylor’s Song", 5); !ok || len(got) != 0 {
		t.Errorf("end without repeat: %+v ok=%v", got, ok)
	}
	s.repeat = "all"
	if got, ok := ytmRsUpcomingFrom(s, "Taylor Swift", "Taylor’s Song", 5); !ok || len(got) != 1 || got[0].title != "Get Lucky (feat. Pharrell Williams and Nile Rodgers)" {
		t.Errorf("repeat all wrap: %+v ok=%v", got, ok)
	}
	// 快照停在别的歌上(刚换列表、还没存盘):认不出就退回同专辑预取。
	if _, ok := ytmRsUpcomingFrom(s, "Someone", "Not In Queue", 5); ok {
		t.Error("a song missing from the snapshot must fall back")
	}
}

func TestYtmRsUpcomingReadsDataDir(t *testing.T) {
	dir := t.TempDir()
	old := ytmRsDataDirOverride
	ytmRsDataDirOverride = dir
	t.Cleanup(func() { ytmRsDataDirOverride = old })
	if _, ok := ytmRsUpcoming("Kenny Loggins", "Footloose (Official Video)", 5); ok {
		t.Error("no app.ron must fall back")
	}
	if err := os.WriteFile(filepath.Join(dir, "app.ron"), []byte(ytmRsTestRON(ytmRsTestSession, "off", "1")), 0o644); err != nil {
		t.Fatal(err)
	}
	if got, ok := upcomingFromQueue("Kenny Loggins", "Footloose (Official Video)", "", ytmRsBundleID, 176, 5); !ok || len(got) != 2 {
		t.Errorf("dispatch: %+v ok=%v", got, ok)
	}
	if err := os.WriteFile(filepath.Join(dir, "app.ron"), []byte(`{ "volume": "0", }`), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, ok := ytmRsUpcoming("Kenny Loggins", "Footloose (Official Video)", 5); ok {
		t.Error("app.ron without a session must fall back")
	}
}
