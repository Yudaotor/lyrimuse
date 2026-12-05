package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestLocalFileLyricsFollowSwaps(t *testing.T) {
	const a = "[00:01.00]A份第一句\n[00:05.00]A份第二句"
	cur := enrichEntry{Lyrics: bt(a), LyricsSource: localFileLyricsSource}
	pick := func(src, lyr string) *scoredLyricCandidateResult {
		return &scoredLyricCandidateResult{Source: src, Lyrics: lyr, Score: 600}
	}
	if !localFileLyricsFollowSwaps(cur, pick(localFileLyricsSource, "[00:01.00]B份第一句\n[00:05.00]B份第二句")) {
		t.Error("新文件旁的歌词不一样,该换")
	}
	if localFileLyricsFollowSwaps(cur, pick(localFileLyricsSource, a)) {
		t.Error("两个文件的歌词一样,不换")
	}
	if localFileLyricsFollowSwaps(cur, pick(localFileLyricsSource, "[ti:别的标题]\n[00:01.000]A份第一句\n[00:05.0]A份第二句\n")) {
		t.Error("只差元信息行和时间写法,上屏一样,不换")
	}
	if localFileLyricsFollowSwaps(cur, pick("netease", "[00:01.00]网上那份")) {
		t.Error("冠军不是本地文件那份,不换")
	}
	if localFileLyricsFollowSwaps(cur, nil) {
		t.Error("新文件没有歌词,留着现在这份")
	}
	for name, e := range map[string]enrichEntry{
		"用户手改或采纳": {Lyrics: bt(a), LyricsSource: localFileLyricsSource, ManualLyrics: true},
		"取自在线源":   {Lyrics: bt(a), LyricsSource: "qq"},
		"标了纯音乐":   {Lyrics: bt(a), LyricsSource: localFileLyricsSource, Instrumental: true},
	} {
		if localFileLyricsFollowSwaps(e, pick(localFileLyricsSource, "[00:01.00]B份")) {
			t.Errorf("%s:不跟着文件换", name)
		}
	}
}

func withEmptyLocalFileFollowed(t *testing.T) {
	t.Helper()
	enrichMu.Lock()
	saved := localFileLyricsFollowed
	localFileLyricsFollowed = map[string]string{}
	enrichMu.Unlock()
	t.Cleanup(func() { enrichMu.Lock(); localFileLyricsFollowed = saved; enrichMu.Unlock() })
}

func TestLocalFileLyricsFollowDueLocked(t *testing.T) {
	withEmptyLocalFileFollowed(t)
	e := enrichEntry{Lyrics: bt("[00:01.00]A"), LyricsSource: localFileLyricsSource}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if localFileLyricsFollowDueLocked("k", e, "", false) {
		t.Error("没有正在放的文件,不核")
	}
	if !localFileLyricsFollowDueLocked("k", e, "/m/A/x.flac", false) {
		t.Error("这个文件还没核过,该核")
	}
	localFileLyricsFollowed["k"] = "/m/A/x.flac"
	if localFileLyricsFollowDueLocked("k", e, "/m/A/x.flac", false) {
		t.Error("同一个文件核过一次就不再核")
	}
	if localFileLyricsFollowDueLocked("k", e, "/m/B/x.flac", true) {
		t.Error("校准过时间轴的不换")
	}
	if localFileLyricsFollowed["k"] != "/m/B/x.flac" {
		t.Error("校准过的记成这个文件核过,别每拍再问")
	}
	if localFileLyricsFollowDueLocked("k2", enrichEntry{Lyrics: bt("[00:01.00]A"), LyricsSource: "qq"}, "/m/A/x.flac", false) {
		t.Error("歌词取自在线源的不核")
	}
}

// writeLocalCopy 在 dir 下造一份音频文件和同名 .lrc,返回音频路径。
func writeLocalCopy(t *testing.T, dir, lrc string) string {
	t.Helper()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	audio := filepath.Join(dir, "Copies Song.flac")
	if err := os.WriteFile(audio, []byte{0}, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "Copies Song.lrc"), []byte(lrc), 0o644); err != nil {
		t.Fatal(err)
	}
	return audio
}

// 走真实的 trackEnrichment → retryLyricsUpgradeWith:同一首的两份拷贝前后接着放,歌词跟着正在放的那份走;一样的不动、
// 不问联网的源、不记重试;用户采纳过的不换。
func TestLocalFileLyricsFollowAcrossCopies(t *testing.T) {
	env := setupYieldTest(t)
	withEmptyLocalFileFollowed(t)
	t.Cleanup(func() { noteLocalFileCurrentTrack("", "", "", ""); setNativeLyricSourcesForPlayer("") })
	root := t.TempDir()
	const lrcA = "[00:01.00]Copy A line one\n[00:05.00]Copy A line two\n[00:09.00]Copy A line three\n"
	const lrcB = "[00:01.00]Copy B line one\n[00:05.00]Copy B line two\n[00:09.00]Copy B line three\n"
	pathA := writeLocalCopy(t, filepath.Join(root, "A"), lrcA)
	pathB := writeLocalCopy(t, filepath.Join(root, "B"), lrcB)
	pathC := writeLocalCopy(t, filepath.Join(root, "C"), lrcA)
	pathD := writeLocalCopy(t, filepath.Join(root, "D"), "")
	if err := os.Remove(filepath.Join(root, "D", "Copies Song.lrc")); err != nil {
		t.Fatal(err)
	}
	const title = "Copies Song"
	key := yieldSeed(t, title, enrichEntry{
		Lyrics: bt(strings.TrimSpace(lrcA)), LyricsSource: localFileLyricsSource, LyricsScore: 600, ResolvedDurationSecs: 180,
		DurationSecs: 180, LyricsScoringVersion: lyricsScoringVersion, LyricsScoringRevision: lyricsScoringRevision,
		TS: time.Now().Unix(), CoverSource: "player", CoverURL: "https://example.com/c.jpg", PeripheralRetryCount: peripheralBackfillMaxAttempts,
		LyricsSourcesSeen: []string{localFileLyricsSource}, LyricsSourcesResponded: []string{localFileLyricsSource},
	})
	play := func(path string) enrichEntry {
		t.Helper()
		noteLocalFileCurrentTrack(iinaBundleID, yieldTestArtist, title, path)
		if !localFileLyricsFollowPending() {
			t.Fatalf("换到 %s 还没核过,poller 该调一次", path)
		}
		trackEnrichment(yieldTestArtist, title, yieldTestAlbum, iinaBundleID, 180, false, false)
		waitFor(t, "按新文件核歌词那一轮跑完", func() bool { return !yieldInflight(key) })
		if localFileLyricsFollowPending() {
			t.Fatalf("%s 核过了,不该再问", path)
		}
		e, _ := cacheEntry(t, key)
		return e
	}

	if e := play(pathA); !e.Lyrics.EqualString(strings.TrimSpace(lrcA)) || e.LyricsRetryTS != 0 {
		t.Errorf("正在放的就是条目这份,不动: lyrics=%q retry_ts=%d", e.Lyrics.String(), e.LyricsRetryTS)
	}
	e := play(pathB)
	if !strings.Contains(e.Lyrics.String(), "Copy B line one") || e.LyricsSource != localFileLyricsSource {
		t.Errorf("换到 B 份要换上 B 份旁边的歌词: source=%q lyrics=%q", e.LyricsSource, e.Lyrics.String())
	}
	if e.LyricsRetryCount != 0 || e.LyricsRetryTS != 0 {
		t.Errorf("跟着文件换不算一次升级重试: count=%d ts=%d", e.LyricsRetryCount, e.LyricsRetryTS)
	}
	if e = play(pathA); !strings.Contains(e.Lyrics.String(), "Copy A line one") {
		t.Errorf("换回 A 份换回 A 份的歌词: %q", e.Lyrics.String())
	}
	before := env.logs.count("its lyrics show the same")
	if e = play(pathC); !strings.Contains(e.Lyrics.String(), "Copy A line one") || env.logs.count("its lyrics show the same") != before+1 {
		t.Errorf("C 份歌词跟 A 份一样,不换: %q", e.Lyrics.String())
	}
	if e = play(pathD); !strings.Contains(e.Lyrics.String(), "Copy A line one") {
		t.Errorf("D 份旁边没有歌词,留着现在这份: %q", e.Lyrics.String())
	}
	if n := env.fetches.Load(); n != 0 {
		t.Errorf("只读本地文件,联网的源一次都不该问,问了 %d 次", n)
	}
	if n := env.logs.count("api call:") + env.logs.count("title-reverse") + env.logs.count("not asked for"); n != 0 {
		t.Errorf("没有候选时也不跑换身份的补查轮(要联网),日志里有 %d 行", n)
	}

	enrichMu.Lock()
	e = enrichCache[key]
	e.ManualLyrics = true
	enrichCache[key] = e
	enrichMu.Unlock()
	noteLocalFileCurrentTrack(iinaBundleID, yieldTestArtist, title, pathB)
	if localFileLyricsFollowPending() {
		t.Error("用户采纳过的,换文件也不核")
	}
	trackEnrichment(yieldTestArtist, title, yieldTestAlbum, iinaBundleID, 180, false, false)
	waitFor(t, "后台没有任务", func() bool { return !yieldInflight(key) })
	if e, _ = cacheEntry(t, key); !strings.Contains(e.Lyrics.String(), "Copy A line one") {
		t.Errorf("用户采纳过的不跟着文件换: %q", e.Lyrics.String())
	}
}

// 接线:同一首换文件不算换歌,poller 在同一首那段每拍问一次,是就调 trackEnrichment(不挑挂起的首条那几拍,那时每拍已经在调)。
func TestPollerAsksLocalFileLyricsFollowOnTheSameTrack(t *testing.T) {
	src, err := os.ReadFile("poller.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), "if !p.sess.pnPending && localFileLyricsFollowPending() {\n"+
		"trackEnrichment(p.cur.Artist, p.cur.Title, p.cur.Album, p.cur.Bundle, p.cur.lyricsDurationSecs(), false, p.cur.Radio)") {
		t.Error("poller 同一首那段要问 localFileLyricsFollowPending,是就调一次 trackEnrichment")
	}
}

// 自动写回:歌词取自本地文件、正在放的这个文件还没核过时不写(条目里可能还是上一个文件的歌词),核过之后照常写。
func TestAutoWritebackWaitsForLocalFileFollow(t *testing.T) {
	const artist, title = "A", "copies"
	key := enrichKey(artist, title, "")
	setUpAutoWriteback(t, map[string]enrichEntry{key: {Lyrics: bt(writebackLRC), LyricsSource: localFileLyricsSource, TS: 1}})
	withEmptyLocalFileFollowed(t)
	path := writeTemp(t, "copy-b.mp3", writebackAudio(2000))
	playLocalFile(reampBundleID, artist, title, "", path)
	if got := autoWritebackLyricsOnce(); got != autoWBSkipped || readLocalFileTags(path).hasLyrics {
		t.Fatalf("这个文件还没核过,不写: %s", got)
	}
	enrichMu.Lock()
	localFileLyricsFollowed[key] = path
	enrichMu.Unlock()
	if got := autoWritebackLyricsOnce(); got != autoWBWritten {
		t.Errorf("核过之后照常写: %s", got)
	}
}
