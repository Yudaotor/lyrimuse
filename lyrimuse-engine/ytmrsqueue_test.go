package main

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"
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

// 只对 MV(music_video)换歌曲版,而且要「显示视频」关着(ytm-rs allows_song_versions);上传的视频照自己的名字放、照常预取。
func TestYtmRsUpcomingSkipsOnlyMusicVideosPlayedAsSongs(t *testing.T) {
	raw := strings.Replace(ytmRsTestRON(ytmRsTestSession, "off", "1"), "\n}", "\n    \"show_video\": \"1\",\n}", 1)
	s, ok := ytmRsParseSettings(raw)
	if !ok || !s.showVideo {
		t.Fatalf("show_video not read: %+v ok=%v", s, ok)
	}
	if got, _ := ytmRsUpcomingFrom(s, "Kenny Loggins", "Footloose (Official Video)", 5); len(got) != 3 || got[1].title != "Take On Me" {
		t.Errorf("show_video on: music videos play as themselves, got %+v", got)
	}
	s.showVideo = false
	s.session.Queue[2].MusicVideo = false
	if got, _ := ytmRsUpcomingFrom(s, "Kenny Loggins", "Footloose (Official Video)", 5); len(got) != 3 || got[1].title != "Take On Me" {
		t.Errorf("an uploaded video (video, not music_video) must be prefetched, got %+v", got)
	}
	s.session.Queue[2].MusicVideo = true
	if got, _ := ytmRsUpcomingFrom(s, "Kenny Loggins", "Footloose (Official Video)", 5); len(got) != 2 {
		t.Errorf("music video played as its song version must be skipped, got %+v", got)
	}
}

// 快照只存当前前 50、后 150 首:被截过时第一格不是真开头、最后一格不是真末尾,列表循环停在末尾不接回。
func TestYtmRsUpcomingRepeatAllOnlyWrapsWholeQueue(t *testing.T) {
	build := func(size int) ytmRsSettings {
		q := make([]ytmRsTrack, size)
		for i := range q {
			q[i] = ytmRsTrack{Title: "Song " + strconv.Itoa(i), Artists: []struct {
				Name string `json:"name"`
			}{{Name: "Band"}}}
		}
		last := size - 1
		return ytmRsSettings{session: ytmRsSession{Queue: q, Index: &last}, repeat: "all"}
	}
	// 当前这首在最后一格:记的序号 49(从真开头存起)接回开头,50 起(前面被截过)停在末尾。
	if got, ok := ytmRsUpcomingFrom(build(50), "Band", "Song 49", 3); !ok || len(got) != 3 || got[0].title != "Song 0" {
		t.Errorf("index 49 at the end: wraps to the real start, got %+v ok=%v", got, ok)
	}
	if got, ok := ytmRsUpcomingFrom(build(51), "Band", "Song 50", 3); !ok || len(got) != 0 {
		t.Errorf("index 50 at the end: the first saved song is not the real start, got %+v ok=%v", got, ok)
	}
	idx := func(i int) *int { return &i }
	for _, c := range []struct {
		size  int
		index *int
		whole bool
	}{
		{size: 199, index: idx(49), whole: true},
		{size: 200, index: idx(49), whole: false},
		{size: 10, index: idx(0), whole: true},
		{size: 10, index: nil, whole: false},
		{size: 10, index: idx(10), whole: false},
	} {
		if got := ytmRsSavedWhole(ytmRsSession{Index: c.index}, c.size); got != c.whole {
			t.Errorf("ytmRsSavedWhole(size %d, index %v) = %v, want %v", c.size, c.index, got, c.whole)
		}
	}
}

// 当前这首的 videoId 只看快照记的序号那一格:真在放的另一版(playing_as)记了按那一版,没记按那一格;对不上、不是 videoId 形状的为空。
func TestYtmRsVideoIDFromSession(t *testing.T) {
	s, ok := ytmRsParseSettings(ytmRsTestRON(ytmRsTestSession, "off", "1"))
	if !ok {
		t.Fatal("session did not parse")
	}
	if got := ytmRsVideoIDFrom(s, "Kenny Loggins", `Footloose (From "Footloose" Soundtrack)`); got != "cZci6M4e0WE" {
		t.Errorf("playing_as wins over the listed slot: %q", got)
	}
	if got := ytmRsVideoIDFrom(s, "Taylor Swift", "Taylor’s Song"); got != "" {
		t.Errorf("a song listed away from the current index must not be used: %q", got)
	}
	s.session.PlayingAs = nil
	if got := ytmRsVideoIDFrom(s, "Kenny Loggins", "Footloose (Official Video)"); got != "ltrMfT4Qz5Y" {
		t.Errorf("listed slot: %q", got)
	}
	if got := ytmRsVideoIDFrom(s, "Daft Punk, Pharrell Williams", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)"); got != "" {
		t.Errorf("index points elsewhere: %q", got)
	}
	one := 1
	s.session.Index = &one
	if got := ytmRsVideoIDFrom(s, "Daft Punk, Pharrell Williams", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)"); got != "aaaaaaaaaaa" {
		t.Errorf("index 1: %q", got)
	}
	s.session.Queue[1].ID = "x1"
	if got := ytmRsVideoIDFrom(s, "Daft Punk, Pharrell Williams", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)"); got != "" {
		t.Errorf("an id that is not a videoId must not be used: %q", got)
	}
	for _, bad := range []int{-1, 4} {
		bad := bad
		s.session.Index = &bad
		if got := ytmRsVideoIDFrom(s, "Kenny Loggins", "Footloose (Official Video)"); got != "" {
			t.Errorf("index %d out of range: %q", bad, got)
		}
	}
	s.session.Index = nil
	if got := ytmRsVideoIDFrom(s, "Kenny Loggins", "Footloose (Official Video)"); got != "" {
		t.Errorf("no index: %q", got)
	}
}

// 只用引擎看到这一首之后才存的快照;认出来记到换歌为止;没认出来的,快照没再存过不重读。
func TestYtmRsVideoIDForNeedsSnapshotSavedAfterTrackSeen(t *testing.T) {
	dir := t.TempDir()
	old := ytmRsDataDirOverride
	ytmRsDataDirOverride = dir
	ytmRsVideoMemo.key = ""
	t.Cleanup(func() { ytmRsDataDirOverride, ytmRsVideoMemo.key = old, "" })
	file := filepath.Join(dir, "app.ron")
	write := func(session string, at time.Time) {
		t.Helper()
		if err := os.WriteFile(file, []byte(ytmRsTestRON(session, "off", "1")), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(file, at, at); err != nil {
			t.Fatal(err)
		}
	}
	const artist, title = "Daft Punk, Pharrell Williams", "Get Lucky (feat. Pharrell Williams and Nile Rodgers)"
	current := strings.Replace(ytmRsTestSession, `"index":0`, `"index":1`, 1)
	current = current[:strings.Index(current, `,"playing_as"`)] + "}"
	base := time.Unix(1_800_000_000, 0)
	if got := ytmRsVideoIDFor(artist, title, base); got != "" {
		t.Errorf("no app.ron: %q", got)
	}
	write(current, base.Add(-time.Second))
	if got := ytmRsVideoIDFor(artist, title, base.Add(time.Second)); got != "" {
		t.Errorf("a snapshot saved before this song was seen must not be used: %q", got)
	}
	// 之后存的那份序号还指着别的歌:不认;同一次存的不重读(内容换了、时刻没变)。
	write(ytmRsTestSession, base.Add(5*time.Second))
	if got := ytmRsVideoIDFor(artist, title, base.Add(6*time.Second)); got != "" {
		t.Errorf("index points at another song: %q", got)
	}
	write(current, base.Add(5*time.Second))
	if got := ytmRsVideoIDFor(artist, title, base.Add(7*time.Second)); got != "" {
		t.Errorf("an unchanged snapshot must not be read again: %q", got)
	}
	write(current, base.Add(30*time.Second))
	if got := ytmRsVideoIDFor(artist, title, base.Add(31*time.Second)); got != "aaaaaaaaaaa" {
		t.Errorf("fresh snapshot: %q", got)
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if got := ytmRsVideoIDFor(artist, title, base.Add(40*time.Second)); got != "aaaaaaaaaaa" {
		t.Errorf("a recognised id stays until the song changes: %q", got)
	}
	// 换歌重新起算:换歌之前存的快照哪怕序号正好对得上也不用。
	write(ytmRsTestSession[:strings.Index(ytmRsTestSession, `,"playing_as"`)]+"}", base.Add(45*time.Second))
	if got := ytmRsVideoIDFor("Kenny Loggins", "Footloose (Official Video)", base.Add(50*time.Second)); got != "" {
		t.Errorf("song changed after the snapshot was saved: %q", got)
	}
	if got := ytmRsVideoIDFor(artist, title, base.Add(51*time.Second)); got != "" {
		t.Errorf("the memo must not outlive a song change: %q", got)
	}
}

// ytm-rs 跟 Kaset、Pear 同走按 videoId 的那几条路;App 没带来 id 时轮询按会话快照认。
func TestYtmRsVideoIDWiring(t *testing.T) {
	if youtubeMusicClient(ytmRsBundleID) || !carriesYouTubeMusicVideoID(ytmRsBundleID) {
		t.Error("ytm-rs brings a videoId but stays out of the paths that fetch by it")
	}
	t.Cleanup(func() { noteKasetCurrentTrack("", "", "", "") })
	noteKasetCurrentTrack(ytmRsBundleID, "a-ha", "Take On Me (Official Video)", "djV11Xbc914")
	if got := notedVideoIDFor(ytmRsBundleID, "a-ha", "Take On Me"); got != "djV11Xbc914" {
		t.Errorf("videoId for the current ytm-rs song: %q", got)
	}
	if got := notedVideoIDFor(ytmRsBundleID, "a-ha", "The Sun Always Shines on T.V."); got != "" {
		t.Errorf("another song must not get the noted videoId: %q", got)
	}
	if got := notedVideoIDFor(ytmRsBundleID, "Weezer", "Take On Me"); got != "" {
		t.Errorf("the same title by another artist must not get the noted videoId: %q", got)
	}
	if got := kasetVideoIDFor(ytmRsBundleID, "a-ha", "Take On Me"); got != "" {
		t.Errorf("album and lyric paths must not see a ytm-rs videoId: %q", got)
	}
	noteKasetCurrentTrack(pearDesktopBundleID, "a-ha", "Take On Me", "djV11Xbc914")
	if got := kasetVideoIDFor(pearDesktopBundleID, "a-ha", "Take On Me"); got != "djV11Xbc914" {
		t.Errorf("Pear keeps the full videoId path: %q", got)
	}
	noteKasetCurrentTrack(spotifyBundleID, "a-ha", "Take On Me", "djV11Xbc914")
	if got := notedVideoIDFor(spotifyBundleID, "a-ha", "Take On Me"); got != "" {
		t.Errorf("players without a videoId must not keep one: %q", got)
	}
	noteKasetCurrentTrack(ytmRsBundleID, "a-ha", "Take On Me (Official Video)", "djV11Xbc914")
	gate, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(gate), "if kasetPodcastEpisodeCached(notedVideoIDFor(bundleID, artist, title)) {\n\t\treturn nil\n\t}") {
		t.Error("the podcast gate must cover every player that brings a videoId")
	}
	if got := youtubeMusicTrackURLFor(ytmRsBundleID, "a-ha", "Take On Me"); got != "https://music.youtube.com/watch?v=djV11Xbc914" {
		t.Errorf("song page: %q", got)
	}
	for _, want := range []string{
		"youtubeMusicURL := youtubeMusicTrackURLFor(bundleID, artist, title)",
		"if applyYouTubeMusicURL(&e, youtubeMusicURL, !youtubeMusicClient(bundleID)) {\n\t\t\tspotifyHintDirty = true",
	} {
		if !containsCode(string(gate), want) {
			t.Errorf("the song page must reach the cache entry: %q", want)
		}
	}
	src, err := os.ReadFile("poller.go")
	if err != nil {
		t.Fatal(err)
	}
	wire := "videoID := t.youtubeMusicVideoID\n\tif videoID == \"\" && p.cur.Bundle == ytmRsBundleID {\n\t\tvideoID = ytmRsVideoIDFor(p.cur.Artist, p.cur.Title, time.Now())\n\t}\n\tnoteKasetCurrentTrack(p.cur.Bundle, p.cur.Artist, p.cur.Title, videoID)"
	if !containsCode(string(src), wire) {
		t.Error("poller must fall back to the saved session only when the app brought no videoId")
	}
}

// ytm-rs 记下的歌曲页只当链接用:不盖 Kaset、Pear Desktop 记的,从存过的歌曲页取 videoId 的那几条路不认它;Kaset、Pear Desktop
// 再放到时照常盖并清掉标记。
func TestYtmRsSongPageIsLinkOnly(t *testing.T) {
	const a, b = "https://music.youtube.com/watch?v=djV11Xbc914", "https://music.youtube.com/watch?v=Qt2mbGP6vFI"
	for _, c := range []struct {
		name         string
		have         enrichEntry
		url          string
		linkOnly     bool
		changed      bool
		wantURL      string
		wantLinkOnly bool
	}{
		{"ytm-rs 写进空条目", enrichEntry{}, a, true, true, a, true},
		{"ytm-rs 没认出 id", enrichEntry{}, "", true, false, "", false},
		{"ytm-rs 同一首再放", enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, a, true, false, a, true},
		{"ytm-rs 换了一版", enrichEntry{YouTubeMusicURL: b, YouTubeMusicLinkOnly: true}, a, true, true, a, true},
		{"ytm-rs 不盖能拿去查的", enrichEntry{YouTubeMusicURL: b}, a, true, false, b, false},
		{"ytm-rs 不给能拿去查的打标记", enrichEntry{YouTubeMusicURL: a}, a, true, false, a, false},
		{"Kaset 写进空条目", enrichEntry{}, a, false, true, a, false},
		{"Kaset 同一首再放", enrichEntry{YouTubeMusicURL: a}, a, false, false, a, false},
		{"Kaset 清掉标记", enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, a, false, true, a, false},
		{"Kaset 盖掉只当链接用的", enrichEntry{YouTubeMusicURL: b, YouTubeMusicLinkOnly: true}, a, false, true, a, false},
		{"Kaset 没认出 id 不动标记", enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, "", false, false, a, true},
	} {
		e := c.have
		if got := applyYouTubeMusicURL(&e, c.url, c.linkOnly); got != c.changed || e.YouTubeMusicURL != c.wantURL || e.YouTubeMusicLinkOnly != c.wantLinkOnly {
			t.Errorf("%s: changed=%v url=%q linkOnly=%v", c.name, got, e.YouTubeMusicURL, e.YouTubeMusicLinkOnly)
		}
	}
	if got := (enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}).youtubeMusicLookupVideoID(); got != "" {
		t.Errorf("a link-only song page must not be looked up: %q", got)
	}
	if got := (enrichEntry{YouTubeMusicURL: a}).youtubeMusicLookupVideoID(); got != "djV11Xbc914" {
		t.Errorf("lookup id of a full song page: %q", got)
	}
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a-ha|Take On Me|":                {YouTubeMusicURL: a, YouTubeMusicLinkOnly: true},
		"菲尔·科林斯|Another Day In Paradise|": {YouTubeMusicURL: b},
	}))
	enrichMu.Lock()
	sweep := kasetAlbumSweepCandidatesLocked("zh-Hans")
	cached := youTubeMusicVideoIDFrom(withCachedYouTubeMusicVideoIDLocked(context.Background(), "a-ha|Take On Me|"))
	full := youTubeMusicVideoIDFrom(withCachedYouTubeMusicVideoIDLocked(context.Background(), "菲尔·科林斯|Another Day In Paradise|"))
	enrichMu.Unlock()
	if !reflect.DeepEqual(sweep, []string{"菲尔·科林斯|Another Day In Paradise|"}) {
		t.Errorf("album sweep must skip link-only song pages: %v", sweep)
	}
	if cached != "" || full != "Qt2mbGP6vFI" {
		t.Errorf("videoId from the cached song page: link-only %q, full %q", cached, full)
	}
	src, err := os.ReadFile("kasetalbum.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), "kasetAlbumVerdictWith(lookups, e.youtubeMusicLookupVideoID(), e.DurationSecs, parts[0], title)") {
		t.Error("the album sweep must read the videoId through youtubeMusicLookupVideoID")
	}
	for _, c := range []struct {
		name          string
		winner, loser enrichEntry
		wantURL       string
		wantLinkOnly  bool
	}{
		{"借来的带着标记", enrichEntry{}, enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, a, true},
		{"借来能拿去查的", enrichEntry{}, enrichEntry{YouTubeMusicURL: a}, a, false},
		{"只当链接用的让给能拿去查的", enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, enrichEntry{YouTubeMusicURL: b}, b, false},
		{"能拿去查的不让", enrichEntry{YouTubeMusicURL: a}, enrichEntry{YouTubeMusicURL: b, YouTubeMusicLinkOnly: true}, a, false},
		{"两边都只当链接用留自己的", enrichEntry{YouTubeMusicURL: a, YouTubeMusicLinkOnly: true}, enrichEntry{YouTubeMusicURL: b, YouTubeMusicLinkOnly: true}, a, true},
	} {
		if got := mergePeripheralInto(c.winner, c.loser); got.YouTubeMusicURL != c.wantURL || got.YouTubeMusicLinkOnly != c.wantLinkOnly {
			t.Errorf("merge %s: url=%q linkOnly=%v", c.name, got.YouTubeMusicURL, got.YouTubeMusicLinkOnly)
		}
	}
}
