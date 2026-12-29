package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"
)

// readWritebackStats:测试里状态文件的全部天数。
func readWritebackStats(t *testing.T) map[string]map[string]int {
	t.Helper()
	return loadLyricsWritebackStats(lyricsWritebackStatsPath()).Days
}

func fixWritebackStatsClock(day string) {
	at, _ := time.ParseInLocation("2006-01-02 15:04", day+" 12:00", time.Local)
	lyricsWritebackStatsNow = func() time.Time { return at }
}

// 自动写入的每种结论各记一笔:写成、覆盖、只写文字、各类跳过、各类失败;同一个文件同一份正文同一个结论一天只记一次。
func TestAutoWritebackStats(t *testing.T) {
	const artist = "A"
	setUpAutoWriteback(t, enrichMapOf(map[string]enrichEntry{
		enrichKey(artist, "ok", ""):      {Lyrics: bt(writebackLRC), TS: 1},
		enrichKey(artist, "music", ""):   {Lyrics: bt(writebackLRC), TS: 1},
		enrichKey(artist, "inst", ""):    {Lyrics: bt(writebackLRC), TS: 1, Instrumental: true},
		enrichKey(artist, "foreign", ""): {Lyrics: bt(writebackLRC), TS: 1},
		enrichKey(artist, "broken", ""):  {Lyrics: bt(writebackLRC), TS: 1},
		enrichKey(artist, "pending", ""): {Lyrics: bt(writebackLRC)},
	}))
	fixWritebackStatsClock("2026-12-08")
	try := func(bundle, title, path string) autoWritebackOutcome {
		t.Helper()
		playLocalFile(bundle, artist, title, "", path)
		autoWritebackLastTry = ""
		return autoWritebackLyricsOnce()
	}

	ok := writeTemp(t, "ok.mp3", writebackAudio(3000))
	if got := try(reampBundleID, "ok", ok); got != autoWBWritten {
		t.Fatalf("写入:%s", got)
	}
	for i := 0; i < 3; i++ {
		if got := try(reampBundleID, "ok", ok); got != autoWBUpToDate {
			t.Fatalf("已是这份:%s", got)
		}
	}
	music := writeTemp(t, "m.mp3", writebackAudio(3000))
	if got := try(appleMusicBundleID, "music", music); got != autoWBWritten {
		t.Fatalf("Apple Music:%s", got)
	}
	wma, inst := writeTemp(t, "x.wma", []byte("wma")), writeTemp(t, "inst.mp3", writebackAudio(2000))
	for i := 0; i < 2; i++ {
		try(reampBundleID, "ok", wma)
		try(reampBundleID, "inst", inst)
	}
	if got := try(reampBundleID, "pending", writeTemp(t, "p.mp3", writebackAudio(2000))); got != autoWBSkipped {
		t.Fatalf("还没定下来:%s", got)
	}

	foreignBytes := append(id3TagPadded(4, 64, id3Frame(4, "USLT", usltBody(3, []byte("别人写的歌词")))), writebackAudio(3000)...)
	foreign := writeTemp(t, "f.mp3", foreignBytes)
	if got := try(reampBundleID, "foreign", foreign); got != autoWBForeign {
		t.Fatalf("别人写的:%s", got)
	}
	setFeatures(featureFlags{LyricsAutoWriteback: true, LyricsAutoWritebackOverwrite: true})
	if got := try(reampBundleID, "foreign", foreign); got != autoWBOverwrote {
		t.Fatalf("覆盖:%s", got)
	}

	locked := writeTemp(t, "locked.mp3", writebackAudio(2000))
	if err := os.Chmod(filepath.Dir(locked), 0o555); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(filepath.Dir(locked), 0o755) })
	if got := try(reampBundleID, "ok", locked); got != autoWBSkipped {
		t.Fatalf("没有写权限:%s", got)
	}

	broken := writeTemp(t, "b.mp3", writebackAudio(3000))
	lyricsWritebackAfterWrite = func(clone string) {
		d, _ := os.ReadFile(clone)
		d[len(d)-500] ^= 0xFF
		os.WriteFile(clone, d, 0o644)
	}
	t.Cleanup(func() { lyricsWritebackAfterWrite = nil })
	if got := try(reampBundleID, "broken", broken); got != autoWBWriteFailed {
		t.Fatalf("自校验不过:%s", got)
	}
	lyricsWritebackAfterWrite = nil

	nobackup := writeTemp(t, "n.mp3", foreignBytes)
	lyricsWritebackBackupDir = func() string { return "" }
	if got := try(reampBundleID, "foreign", nobackup); got != autoWBWriteFailed {
		t.Fatalf("备份不成:%s", got)
	}

	want := map[string]map[string]int{"2026-12-08": {
		"written": 2, "plain_text": 1, "overwritten": 1,
		"skipped:up_to_date": 1, "skipped:unsupported_format": 1, "skipped:unsupported_format:wma": 1, "skipped:no_lyrics": 1, "skipped:foreign": 1,
		"skipped:not_writable": 1, "failed:audio_mismatch": 1, "failed:backup_failed": 1,
	}}
	if got := readWritebackStats(t); !reflect.DeepEqual(got, want) {
		t.Errorf("计数:\n得到 %v\n想要 %v", got, want)
	}
}

// 关着开关、同一份已经试过(seen)都不记;换天另起一格,只留最近 7 天。
func TestAutoWritebackStatsDaysAndOff(t *testing.T) {
	const artist, title = "A", "ok"
	setUpAutoWriteback(t, enrichMapOf(map[string]enrichEntry{enrichKey(artist, title, ""): {Lyrics: bt(writebackLRC), TS: 1}}))
	path := writeTemp(t, "ok.mp3", writebackAudio(3000))
	playLocalFile(reampBundleID, artist, title, "", path)

	setFeatures(featureFlags{})
	fixWritebackStatsClock("2026-12-01")
	maybeAutoWritebackLyrics()
	if got := readWritebackStats(t); len(got) != 0 {
		t.Fatalf("开关关着不记:%v", got)
	}
	setFeatures(featureFlags{LyricsAutoWriteback: true})
	maybeAutoWritebackLyrics()
	maybeAutoWritebackLyrics()
	fixWritebackStatsClock("2026-12-02")
	autoWritebackLastTry = ""
	maybeAutoWritebackLyrics()
	autoWritebackLastTry = ""
	maybeAutoWritebackLyrics()
	want := map[string]map[string]int{"2026-12-01": {"written": 1}, "2026-12-02": {"skipped:up_to_date": 1}}
	if got := readWritebackStats(t); !reflect.DeepEqual(got, want) {
		t.Fatalf("同一份已试过不记、同一天同一结论只记一次、换天另记:得到 %v", got)
	}
	fixWritebackStatsClock("2026-12-08")
	noteAutoWritebackStat("/x.wma", "", "skipped:unsupported_format")
	want = map[string]map[string]int{"2026-12-02": {"skipped:up_to_date": 1}, "2026-12-08": {"skipped:unsupported_format": 1, "skipped:unsupported_format:wma": 1}}
	if got := readWritebackStats(t); !reflect.DeepEqual(got, want) {
		t.Errorf("只留最近 7 天:得到 %v", got)
	}
}

// 「格式不支持」「标签写不了」另按后缀记一笔:名单外的记 other、没有后缀的记 none;去重跟结论一致,各后缀之和等于结论的次数;
// 别的原因不分后缀。
func TestAutoWritebackStatsByFormat(t *testing.T) {
	setUpAutoWriteback(t, enrichMap{})
	fixWritebackStatsClock("2026-12-08")
	dir := t.TempDir()
	alias := filepath.Join(dir, "alias.mp3")
	if err := os.WriteFile(filepath.Join(dir, "real.M4P"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, "real.M4P"), alias); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 3; i++ {
		for _, p := range []string{"/a.M4P", "/b.m4p", "/c.movpkg/", "/我的歌.秘密", "/没有后缀", "/点结尾.", alias} {
			noteAutoWritebackStat(p, "", writebackStatKey(wbStatSkipped, wbErrUnsupportedFormat))
		}
		noteAutoWritebackStat("/t.mp3", "s", writebackStatKey(wbStatSkipped, wbErrUnsupportedTag))
		noteAutoWritebackStat("/t.mp3", "s", writebackStatKey(wbStatFailed, wbErrUnsupportedTag))
		noteAutoWritebackStat("/u.mp3", "s", writebackStatKey(wbStatSkipped, wbErrNotWritable))
	}
	want := map[string]map[string]int{"2026-12-08": {
		"skipped:unsupported_format": 7, "skipped:unsupported_format:m4p": 3, "skipped:unsupported_format:movpkg": 1,
		"skipped:unsupported_format:other": 1, "skipped:unsupported_format:none": 2,
		"skipped:unsupported_tag": 1, "skipped:unsupported_tag:mp3": 1, "failed:unsupported_tag": 1, "failed:unsupported_tag:mp3": 1,
		"skipped:not_writable": 1,
	}}
	if got := readWritebackStats(t); !reflect.DeepEqual(got, want) {
		t.Errorf("按后缀:\n得到 %v\n想要 %v", got, want)
	}
	for ext := range lyricsWritebackFormats {
		if !slices.Contains(lyricsWritebackStatFormats, ext) {
			t.Errorf("写回支持的后缀 %s 不在 lyricsWritebackStatFormats 里", ext)
		}
	}
}

// 标签写不了的文件走一遍真的判定,后缀跟着记上。
func TestAutoWritebackStatsUnsupportedTagFormat(t *testing.T) {
	const artist, title = "A", "bad"
	setUpAutoWriteback(t, enrichMapOf(map[string]enrichEntry{enrichKey(artist, title, ""): {Lyrics: bt(writebackLRC), TS: 1}}))
	fixWritebackStatsClock("2026-12-08")
	playLocalFile(reampBundleID, artist, title, "", writeTemp(t, "bad.flac", []byte("not a flac file")))
	if got := autoWritebackLyricsOnce(); got != autoWBSkipped {
		t.Fatalf("标签写不了:%s", got)
	}
	want := map[string]map[string]int{"2026-12-08": {"skipped:unsupported_tag": 1, "skipped:unsupported_tag:flac": 1}}
	if got := readWritebackStats(t); !reflect.DeepEqual(got, want) {
		t.Errorf("得到 %v,想要 %v", got, want)
	}
}

// 状态文件的形状跟 shared/testdata 的样例一致(App 侧 Core TelemetryLyricsWriteback 读同一份样例)。
func TestAutoWritebackStatsFileShape(t *testing.T) {
	setUpAutoWriteback(t, enrichMap{})
	fixWritebackStatsClock("2026-12-07")
	noteAutoWritebackStat("/a.mp3", "s1", writebackStatKey(wbStatWritten, ""), wbStatPlainText)
	noteAutoWritebackStat("/b.flac", "s2", writebackStatKey(wbStatSkipped, wbReasonForeign))
	fixWritebackStatsClock("2026-12-08")
	noteAutoWritebackStat("/c.mp3", "s3", writebackStatKey(wbStatFailed, wbErrIO))
	noteAutoWritebackStat("/d.m4p", "", writebackStatKey(wbStatSkipped, wbErrUnsupportedFormat))
	got, err := os.ReadFile(lyricsWritebackStatsPath())
	if err != nil {
		t.Fatal(err)
	}
	sample, err := os.ReadFile(filepath.Join("..", "shared", "testdata", "lyrics-writeback-stats", "sample.json"))
	if err != nil {
		t.Fatal(err)
	}
	var a, b any
	if json.Unmarshal(got, &a) != nil || json.Unmarshal(sample, &b) != nil || !reflect.DeepEqual(a, b) {
		t.Errorf("跟样例不一致:\n%s\n%s", got, sample)
	}
}

// 手动写入换掉别的软件写的歌词时结果带 replaced_foreign;文件里没有歌词、是自己上次写的不带。
func TestManualWritebackReportsReplacedForeign(t *testing.T) {
	const key = "a|manual|"
	setUpAutoWriteback(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(writebackLRC)}}))
	foreign := writeTemp(t, "f.mp3", append(id3TagPadded(4, 64, id3Frame(4, "USLT", usltBody(3, []byte("别人写的歌词")))), writebackAudio(3000)...))
	res := applyEnrichEdit(enrichEditRequest{Op: "write_file_lyrics", Key: key, FilePath: foreign, Value: true})
	if !res.OK || !res.ReplacedForeign {
		t.Fatalf("换掉别的软件写的:%+v", res)
	}
	blank := writeTemp(t, "b.mp3", writebackAudio(3000))
	res = applyEnrichEdit(enrichEditRequest{Op: "write_file_lyrics", Key: key, FilePath: blank})
	if !res.OK || res.ReplacedForeign {
		t.Fatalf("文件里没有歌词:%+v", res)
	}
	enrichMu.Lock()
	e := enrichCache.at(key)
	e.Lyrics = bt("[00:01.00]改过的歌词")
	enrichCache.set(key, e)
	enrichMu.Unlock()
	res = applyEnrichEdit(enrichEditRequest{Op: "write_file_lyrics", Key: key, FilePath: blank, Value: true})
	if !res.OK || res.ReplacedForeign {
		t.Fatalf("自己上次写的:%+v", res)
	}
	out, _ := json.Marshal(res)
	if bytes.Contains(out, []byte("replaced_foreign")) {
		t.Errorf("没换掉别的软件写的歌词时不带这个键:%s", out)
	}
	if got := readWritebackStats(t); len(got) != 0 {
		t.Errorf("手动写入的计数在 App 一侧,引擎不记:%v", got)
	}
}
