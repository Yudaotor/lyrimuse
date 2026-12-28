package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/klauspost/compress/zstd"
)

const (
	testEpisodeID      = "1AbCdEfGhIjKlMnOpQrStU"
	testOtherEpisodeID = "2ZyXwVuTsRqPoNmLkJiHgF"
)

func parseSpotifyTranscript(raw []byte) (lrc, yrc string, lines int) {
	doc, ok := decodeSpotifyTranscript(raw)
	if !ok {
		return "", "", 0
	}
	return doc.lyrics()
}

func spotifyTranscriptURL(episode string) string {
	return "https://spclient.wg.spotify.com/transcript-read-along/v2/episode/" + episode + "?format=json&maxSentenceLength=100&excludeCC=false"
}

func zstdBytes(t *testing.T, b []byte) []byte {
	t.Helper()
	w, err := zstd.NewWriter(nil)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	return w.EncodeAll(b, nil)
}

// spotifyTranscriptCacheEntry 拼一个缓存条目:文件头 + key + 正文 + 缓存自己的尾部数据。
func spotifyTranscriptCacheEntry(url string, body []byte) []byte {
	key := "1/0/_dk_https://spotify.com https://spotify.com " + url
	head := make([]byte, 24)
	binary.LittleEndian.PutUint64(head, spotifySimpleCacheMagic)
	binary.LittleEndian.PutUint32(head[8:], 5)
	binary.LittleEndian.PutUint32(head[12:], uint32(len(key)))
	out := append(head, key...)
	out = append(out, body...)
	return append(out, 0xd8, 0x41, 0x0d, 0x97, 0x45, 0x6f, 0xfa, 0xf4, 1, 0, 0, 0)
}

// transcriptSentence 拼一段带时间的句子,chunks 是 (起点, 文字)。
func transcriptSentence(chunks ...any) string {
	var text strings.Builder
	var hl []string
	for i := 0; i < len(chunks); i += 2 {
		s := chunks[i+1].(string)
		text.WriteString(s)
		hl = append(hl, fmt.Sprintf(`{"startMs":%d,"numChars":%d}`, chunks[i], len([]rune(s))))
	}
	quoted, _ := json.Marshal(text.String())
	return fmt.Sprintf(`{"startMs":%d,"text":{"sentence":{"startMs":%d,"text":%s,"highlight":[%s]}}}`,
		chunks[0], chunks[0], quoted, strings.Join(hl, ","))
}

func transcriptDoc(sections ...string) []byte {
	return []byte(`{"version":"1.0","timeSyncedStatus":"SYLLABLE_SYNCED","section":[` + strings.Join(sections, ",") + `]}`)
}

func useSpotifyCacheDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	old := spotifyLyricsCacheDirOverride
	spotifyLyricsCacheDirOverride = dir
	t.Cleanup(func() { spotifyLyricsCacheDirOverride = old })
	return dir
}

func writeSpotifyCacheEntry(t *testing.T, dir, name string, entry []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), entry, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestParseSpotifyTranscriptEnglish(t *testing.T) {
	lrc, yrc, lines := parseSpotifyTranscript(transcriptDoc(
		`{"startMs":0,"fallback":{"sentence":{"startMs":0,"text":"Music playing","highlight":[{"startMs":0,"numChars":13}]}},"musicClosedCaption":{"endMs":900,"text":"Music playing"}}`,
		`{"startMs":1000,"title":{"title":"Speaker 3"}}`,
		transcriptSentence(1000, "Hello,", 1300, " ", 1350, "Sam."),
		`{"startMs":2000,"title":{}}`,
		transcriptSentence(2000, "Hi."),
		transcriptSentence(9000, "Bye."),
	))
	wantLRC := "[00:01.00]Hello, Sam.\n[00:02.00]Hi.\n[00:09.00]Bye.\n"
	wantYRC := "[1000,1000](1000,350,0)Hello, (1350,650,0)Sam.\n[2000,800](2000,800,0)Hi.\n[9000,800](9000,800,0)Bye.\n"
	if lines != 3 || lrc != wantLRC || yrc != wantYRC {
		t.Fatalf("lines=%d\nlrc=%q\nyrc=%q", lines, lrc, yrc)
	}
}

func TestParseSpotifyTranscriptDropsSpacesBetweenCJK(t *testing.T) {
	for _, c := range []struct{ name, want, sentence string }{
		{"中文逐字空格", "今天，大家好。", transcriptSentence(0, "今", 100, " ", 100, "天", 200, "，", 200, " ", 200, "大", 300, " ", 300, "家", 400, " ", 400, "好", 500, "。")},
		{"夹着英文", "把它 Patch 起来。", transcriptSentence(0, "把", 100, " ", 100, "它", 200, " ", 200, "Patch", 300, " ", 300, "起", 400, " ", 400, "来。")},
		{"日文", "こんにちは。", transcriptSentence(0, "こ", 1, " ", 1, "ん", 2, " ", 2, "に", 3, " ", 3, "ち", 4, " ", 4, "は。")},
		{"字之间本来没空格", "你好 世界", transcriptSentence(0, "你好", 100, " ", 100, "世界")},
		{"韩文的空格是分词", "오늘 날씨 좋다", transcriptSentence(0, "오늘", 100, " ", 100, "날씨", 200, " ", 200, "좋다")},
	} {
		lrc, yrc, lines := parseSpotifyTranscript(transcriptDoc(c.sentence))
		if lines != 1 || lrc != "[00:00.00]"+c.want+"\n" {
			t.Errorf("%s: lines=%d lrc=%q", c.name, lines, lrc)
		}
		if !strings.HasPrefix(yrc, "[0,") {
			t.Errorf("%s: yrc=%q", c.name, yrc)
		}
	}
}

func TestParseSpotifyTranscriptSplitsLongSentences(t *testing.T) {
	var en, zh []any
	for i := range 24 {
		word := "word"
		if i == 11 {
			word = "stop,"
		}
		en = append(en, i*100, word, i*100+50, " ")
	}
	for i := range 50 {
		zh = append(zh, i*100, "字", i*100+50, " ")
	}
	lrc, yrc, lines := parseSpotifyTranscript(transcriptDoc(transcriptSentence(en...)))
	got := strings.Split(strings.TrimSpace(lrc), "\n")
	if lines != 2 || len(got) != 2 || !strings.HasSuffix(got[0], "stop,") || got[1][:10] != "[00:01.20]" ||
		strings.Count(yrc, "\n") != 2 || !strings.HasPrefix(strings.Split(yrc, "\n")[1], "[1200,") {
		t.Fatalf("英文在标点后面断、第二行带自己的起点: lines=%d lrc=%q", lines, lrc)
	}
	lrc, _, lines = parseSpotifyTranscript(transcriptDoc(transcriptSentence(zh...)))
	if want := strings.Repeat("字", 25); lines != 2 || lrc != "[00:00.00]"+want+"\n[00:02.50]"+want+"\n" {
		t.Fatalf("没有标点的中文从中间断: lines=%d lrc=%q", lines, lrc)
	}
	// 一个断不开的长词:原样留着,不死循环。
	if _, _, lines = parseSpotifyTranscript(transcriptDoc(transcriptSentence(0, strings.Repeat("a", 200)))); lines != 1 {
		t.Fatalf("断不开的长词: lines=%d", lines)
	}
}

func TestParseSpotifyTranscriptCountsUTF16(t *testing.T) {
	doc := `{"startMs":0,"text":{"sentence":{"startMs":0,"text":"🌧️ ok","highlight":[{"startMs":0,"numChars":3},{"startMs":100,"numChars":1},{"startMs":100,"numChars":2}]}}}`
	if lrc, yrc, lines := parseSpotifyTranscript(transcriptDoc(doc)); lines != 1 || lrc != "[00:00.00]🌧️ ok\n" || yrc != "[0,900](0,100,0)🌧️ (100,800,0)ok\n" {
		t.Fatalf("lines=%d lrc=%q yrc=%q", lines, lrc, yrc)
	}
	// 字数对不上:只按整句显示,不给逐词。
	doc = `{"startMs":5,"text":{"sentence":{"startMs":5,"text":"hello there","highlight":[{"startMs":5,"numChars":4}]}}}`
	if lrc, yrc, lines := parseSpotifyTranscript(transcriptDoc(doc)); lines != 1 || lrc != "[00:00.00]hello there\n" || yrc != "" {
		t.Fatalf("字数对不上: lines=%d lrc=%q yrc=%q", lines, lrc, yrc)
	}
}

// 点了「转录」才下载的那种标着静态,多半带时间,跟同步的一样用。
func TestParseSpotifyTranscriptAcceptsTimedStatic(t *testing.T) {
	raw := `{"timeSyncedStatus":"STATIC","section":[` + transcriptSentence(0, "a") + `,` + transcriptSentence(900, "b") + `]}`
	if lrc, _, lines := parseSpotifyTranscript([]byte(raw)); lines != 2 || lrc != "[00:00.00]a\n[00:00.90]b\n" {
		t.Fatalf("lines=%d lrc=%q", lines, lrc)
	}
}

func TestParseSpotifyTranscriptRejectsUntimed(t *testing.T) {
	for name, raw := range map[string]string{
		"不是 JSON":  "nope",
		"断在半路":     string(transcriptDoc(transcriptSentence(0, "a"), transcriptSentence(100, "b")))[:120],
		"没有句子":     string(transcriptDoc(`{"startMs":0,"title":{"title":"Speaker 1"}}`)),
		"明说没有时间轴":  `{"timeSyncedStatus":"UNSYNCED","section":[` + transcriptSentence(100, "a") + `]}`,
		"静态的也没有时间": `{"timeSyncedStatus":"STATIC","section":[` + transcriptSentence(0, "a") + `,` + transcriptSentence(0, "b") + `]}`,
		"都在同一刻":    string(transcriptDoc(transcriptSentence(0, "a"), transcriptSentence(0, "b"))),
		"首页预览那种正文": `{"words":[{"word":"a","offsets":{"start":"1s","end":"2s"}}],"speakers":{},"next":""}`,
	} {
		if lrc, yrc, lines := parseSpotifyTranscript([]byte(raw)); lines != 0 || lrc != "" || yrc != "" {
			t.Errorf("%s: lines=%d lrc=%q", name, lines, lrc)
		}
	}
}

func TestResolveSpotifyTranscript(t *testing.T) {
	dir := useSpotifyCacheDir(t)
	doc := transcriptDoc(transcriptSentence(0, "Hello."), transcriptSentence(1000, "World."))
	writeSpotifyCacheEntry(t, dir, "0000000000000001_0", spotifyTranscriptCacheEntry(
		"https://spclient.wg.spotify.com/timesynced-text-distribution/v0/get-timesynced-text/spotify:episode:"+testEpisodeID+"?start_time_ms=0", zstdBytes(t, doc)))
	writeSpotifyCacheEntry(t, dir, "0000000000000002_0", []byte("not a cache entry, long enough to hold a header"))
	if r := resolvePodcastTranscript(testEpisodeID); r.Found || r.Reason != podcastTranscriptNotCached {
		t.Fatalf("只有首页预览片段: %+v", r)
	}
	writeSpotifyCacheEntry(t, dir, "0000000000000003_0", spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID), zstdBytes(t, doc)))
	r := resolvePodcastTranscript(testEpisodeID)
	if !r.Found || r.Episode != testEpisodeID || r.Lines != 2 || r.Source != "spotify-cache" || r.Reason != "" || r.LRC != "[00:00.00]Hello.\n[00:01.00]World.\n" {
		t.Fatalf("新落下的条目要认出来: %+v", r)
	}
	if r := resolvePodcastTranscript(testOtherEpisodeID); r.Found || r.Reason != podcastTranscriptNotCached || r.LRC != "" {
		t.Fatalf("别的单集不能拿到这一份: %+v", r)
	}
	if err := os.Remove(filepath.Join(dir, "0000000000000003_0")); err != nil {
		t.Fatal(err)
	}
	if r := resolvePodcastTranscript(testEpisodeID); r.Found {
		t.Fatalf("文件没了: %+v", r)
	}
}

// 回复里带上单集原来的长度(本机元数据缓存)和文字稿的末尾:App 拿它们判断插没插广告。
func TestResolveSpotifyTranscriptCarriesOriginalLength(t *testing.T) {
	dir, root := useSpotifyCacheDir(t), useSpotifyUsersDir(t)
	doc := transcriptDoc(transcriptSentence(1000, "Hello", 1500, "."),
		`{"startMs":2000,"musicClosedCaption":{"endMs":9500,"text":"Music playing"}}`)
	writeSpotifyCacheEntry(t, dir, "0000000000000005_0", spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID), zstdBytes(t, doc)))
	if r := resolvePodcastTranscript(testEpisodeID); !r.Found || r.OriginalMs != 0 || r.EndMs != 9500 {
		t.Fatalf("没有元数据: 只给文字稿末尾: %+v", r)
	}
	// 时长是第 7 个字段,sint32 zigzag;类型写着曲目的不能拿来用。
	meta := func(kind string) string {
		return string(pbMsg(pbVarint(1, 10), pbBytes(2, pbMsg(pbStr(1, "type.googleapis.com/spotify.metadata."+kind),
			pbBytes(2, pbMsg(pbStr(2, "Episode"), pbVarint(7, 762383*2)))))))
	}
	ledger := filepath.Join(root, "someone-user", "primary.ldb")
	if err := os.MkdirAll(ledger, 0o700); err != nil {
		t.Fatal(err)
	}
	testWriteTable(t, filepath.Join(ledger, "000001.ldb"), []testLDBEntry{
		{key: string(spotifyXmetaKeyURI(spotifyEpisodeKind, "spotify:episode:"+testEpisodeID)), seq: 1, value: meta("Episode")},
		{key: string(spotifyXmetaKeyURI(spotifyEpisodeKind, "spotify:episode:"+testOtherEpisodeID)), seq: 2, value: meta("Track")},
	}, 2, true)
	if r := resolvePodcastTranscript(testEpisodeID); r.OriginalMs != 762383 || r.EndMs != 9500 {
		t.Fatalf("元数据里的原长: %+v", r)
	}
	if ms := spotifyLocalEpisodeMs(testOtherEpisodeID); ms != 0 {
		t.Fatalf("别的类型不算: %d", ms)
	}
}

// writeEpisodeLength 往一个账号的元数据缓存里写这一集的原长,`at` 是文件的修改时间。
func writeEpisodeLength(t *testing.T, root, user, episode string, ms uint64, at time.Time) {
	t.Helper()
	ledger := filepath.Join(root, user, "primary.ldb")
	if err := os.MkdirAll(ledger, 0o700); err != nil {
		t.Fatal(err)
	}
	table := filepath.Join(ledger, "000001.ldb")
	testWriteTable(t, table, []testLDBEntry{{key: string(spotifyXmetaKeyURI(spotifyEpisodeKind, "spotify:episode:"+episode)), seq: 1,
		value: string(pbMsg(pbVarint(1, 10), pbBytes(2, pbMsg(pbStr(1, "type.googleapis.com/spotify.metadata.Episode"),
			pbBytes(2, pbMsg(pbStr(2, "Episode"), pbVarint(7, ms*2)))))))}}, 2, true)
	if err := os.Chtimes(table, at, at); err != nil {
		t.Fatal(err)
	}
}

func useSpotifyUsersDir(t *testing.T) string {
	t.Helper()
	root, old, pauses := t.TempDir(), spotifyISRCUsersDirOverride, spotifyEpisodeReread
	spotifyISRCUsersDirOverride, spotifyEpisodeReread = root, nil
	t.Cleanup(func() { spotifyISRCUsersDirOverride, spotifyEpisodeReread = old, pauses })
	return root
}

// 登录过几个账号时按客户端最近在写的那一份,不按目录名。
func TestSpotifyLocalEpisodeMsPrefersLiveAccount(t *testing.T) {
	root := useSpotifyUsersDir(t)
	writeEpisodeLength(t, root, "a-user", testEpisodeID, 600000, time.Unix(1_700_000_000, 0))
	writeEpisodeLength(t, root, "b-user", testEpisodeID, 762383, time.Unix(1_700_000_600, 0))
	if ms := spotifyLocalEpisodeMs(testEpisodeID); ms != 762383 {
		t.Fatalf("要在用的那个账号的: %d", ms)
	}
	writeEpisodeLength(t, root, "a-user", testOtherEpisodeID, 5000, time.Unix(1_700_001_200, 0))
	if ms := spotifyLocalEpisodeMs(testEpisodeID); ms != 762383 {
		t.Fatalf("在用的那个账号里没有,别的账号里有: %d", ms)
	}
}

// 第一次没读到(客户端正在合并文件)隔一会儿再读。
func TestSpotifyLocalEpisodeMsReadsAgain(t *testing.T) {
	root := useSpotifyUsersDir(t)
	writeEpisodeLength(t, root, "a-user", testOtherEpisodeID, 5000, time.Unix(1_700_000_000, 0))
	// 读到就停;间隔给得多,后台那份文件什么时候放好都赶得上,不赌它在第几毫秒。
	spotifyEpisodeReread = slices.Repeat([]time.Duration{10 * time.Millisecond}, 1000)
	go func() {
		time.Sleep(20 * time.Millisecond)
		staged := t.TempDir()
		writeEpisodeLength(t, staged, "x", testEpisodeID, 762383, time.Unix(1_700_000_000, 0))
		_ = os.Rename(filepath.Join(staged, "x", "primary.ldb", "000001.ldb"), filepath.Join(root, "a-user", "primary.ldb", "000002.ldb"))
	}()
	if ms := spotifyLocalEpisodeMs(testEpisodeID); ms != 762383 {
		t.Fatalf("后来读得到的要拿到: %d", ms)
	}
}

// 文字稿比元数据里的原长还长:元数据是换音频之前的,不给。
func TestResolveSpotifyTranscriptDropsOutdatedLength(t *testing.T) {
	dir, root := useSpotifyCacheDir(t), useSpotifyUsersDir(t)
	writeSpotifyCacheEntry(t, dir, "0000000000000006_0", spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID),
		zstdBytes(t, transcriptDoc(transcriptSentence(1000, "Hello"), transcriptSentence(90000, "Bye")))))
	for _, c := range []struct{ ms, want int }{{60000, 0}, {89000, 89000}, {95000, 95000}} {
		writeEpisodeLength(t, root, "a-user", testEpisodeID, uint64(c.ms), time.Unix(1_700_000_000, 0))
		if r := resolvePodcastTranscript(testEpisodeID); !r.Found || r.OriginalMs != c.want {
			t.Fatalf("原长 %d: 给出 %d, 要 %d", c.ms, r.OriginalMs, c.want)
		}
	}
}

func TestResolveSpotifyTranscriptIncompleteEntry(t *testing.T) {
	dir := useSpotifyCacheDir(t)
	var sections []string
	for i := range 400 {
		sections = append(sections, transcriptSentence(i*1000, fmt.Sprintf("line %d %x", i, i*7919)))
	}
	body := zstdBytes(t, transcriptDoc(sections...))
	name := "0000000000000004_0"
	entry := spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID), body[:len(body)/2])
	writeSpotifyCacheEntry(t, dir, name, entry)
	if r := resolvePodcastTranscript(testEpisodeID); r.Found || r.Reason != podcastTranscriptUnparsable {
		t.Fatalf("还没写全: %+v", r.Reason)
	}
	garbled := append([]byte{}, body...)
	for i := 12; i < len(garbled); i += 7 {
		garbled[i] ^= 0x5a
	}
	writeSpotifyCacheEntry(t, dir, name, spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID), garbled))
	if r := resolvePodcastTranscript(testEpisodeID); r.Found {
		t.Fatal("坏的 zstd 不该给出文字稿")
	}
	writeSpotifyCacheEntry(t, dir, name, spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID), body))
	if r := resolvePodcastTranscript(testEpisodeID); !r.Found || r.Lines != 400 {
		t.Fatalf("写全之后要认出来: lines=%d reason=%q", r.Lines, r.Reason)
	}
}

func TestResolveSpotifyTranscriptPrefersNewestEntry(t *testing.T) {
	dir := useSpotifyCacheDir(t)
	for i, text := range []string{"old", "new"} {
		name := fmt.Sprintf("000000000000000%d_0", 9-i)
		writeSpotifyCacheEntry(t, dir, name, spotifyTranscriptCacheEntry(spotifyTranscriptURL(testEpisodeID)+fmt.Sprintf("&v=%d", i),
			zstdBytes(t, transcriptDoc(transcriptSentence(0, text)))))
		at := time.Unix(1_700_000_000+int64(i)*60, 0)
		if err := os.Chtimes(filepath.Join(dir, name), at, at); err != nil {
			t.Fatal(err)
		}
	}
	if r := resolvePodcastTranscript(testEpisodeID); r.LRC != "[00:00.00]new\n" {
		t.Fatalf("%+v", r)
	}
}

func TestZstdPrefixLimitsOutput(t *testing.T) {
	packed := zstdBytes(t, make([]byte, 1<<20))
	if len(packed) > 4096 {
		t.Fatalf("样本应当压得很小: %d", len(packed))
	}
	if _, ok := zstdPrefix(packed, 1<<19); ok {
		t.Fatal("解压后超过上限的不要")
	}
	if out, ok := zstdPrefix(append(packed, "trailer"...), 1<<20); !ok || len(out) != 1<<20 {
		t.Fatalf("后面跟着别的数据也要解得开: ok=%v len=%d", ok, len(out))
	}
	if _, ok := zstdPrefix([]byte{0x28, 0xb5, 0x2f, 0xfd}, 1<<20); ok {
		t.Fatal("只有魔数")
	}
}

func TestPodcastTranscriptRequestAcceptsSpotifyEpisodeID(t *testing.T) {
	old := podcastTranscriptRequestPath
	podcastTranscriptRequestPath = filepath.Join(t.TempDir(), "request.json")
	t.Cleanup(func() { podcastTranscriptRequestPath = old })
	for id, want := range map[string]bool{testEpisodeID: true, "1000712345678": true, "../../etc/passwd0000000": false, testEpisodeID + "x": false} {
		if err := os.WriteFile(podcastTranscriptRequestPath, []byte(`{"episode":"`+id+`"}`), 0o600); err != nil {
			t.Fatal(err)
		}
		if req, ok := readPodcastTranscriptRequest(); ok != want || ok && req.Episode != id {
			t.Errorf("%s: ok=%v", id, ok)
		}
	}
}

// Spotify 播客单集:节目名在歌手位、字段齐全得像一首歌。不搜歌词、不宣布正在播放、过线不提交。
func TestSpotifyEpisodeIsNotASong(t *testing.T) {
	at := handleClock()
	tick := func(pos float64, now time.Time) snapshot {
		s := qqSpokenTick("Episode One", pos, now, nil)
		s.Bundle, s.Artist, s.Album, s.Spoken, s.SpokenPending = spotifyBundleID, "Some Show", "", true, false
		return s
	}
	a := tick(0, at(0))
	if enrichPlaying(a, true) != nil || enrichmentFor(a) != nil {
		t.Fatal("单集不搜歌词")
	}
	p := handleTestPoller(t, a)
	for s := 0; s <= 200; s += 10 {
		handleTick(p, at(s), tick(float64(s), at(s)))
	}
	if !p.sess.isSpoken || p.sess.announcing || !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("spoken=%v announcing=%v sent=%v inflight=%d", p.sess.isSpoken, p.sess.announcing, p.sess.listenSent, len(p.submitsInflight))
	}
}

// 没认出是单集、歌手空着报过来的(视频单集曾经这样漏过来):两边的收听、正在播放都不发。
func TestArtistlessTrackIsNeverSubmitted(t *testing.T) {
	at := handleClock()
	tick := func(pos float64, now time.Time) snapshot {
		s := qqSpokenTick("#1 - Someone • Some Show", pos, now, nil)
		s.Bundle, s.Artist, s.Album, s.SpokenPending = spotifyBundleID, "", "Some Show", false
		return s
	}
	p := handleTestPoller(t, tick(0, at(0)))
	for s := 0; s <= 200; s += 10 {
		handleTick(p, at(s), tick(float64(s), at(s)))
	}
	if p.sess.announcing || len(p.submitsInflight) != 0 {
		t.Fatalf("announcing=%v inflight=%d", p.sess.announcing, len(p.submitsInflight))
	}
}

func TestResolveSpotifyTranscriptFromPage(t *testing.T) {
	useSpotifyCacheDir(t)
	old := spotifyPageTranscriptPath
	spotifyPageTranscriptPath = filepath.Join(t.TempDir(), "page.json")
	t.Cleanup(func() { spotifyPageTranscriptPath = old })
	write := func(s string) {
		t.Helper()
		if err := os.WriteFile(spotifyPageTranscriptPath, []byte(s), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if r := resolvePodcastTranscript(testEpisodeID); r.Found || r.Reason != podcastTranscriptNotCached {
		t.Fatalf("没有文件: %+v", r)
	}
	const sections = `,"section":[{"startMs":1000,"text":{"sentence":{"highlight":[{"numChars":6,"startMs":1000},{"numChars":6,"startMs":1500}],"startMs":1000,"text":"Hello there."}}},{"startMs":2500,"text":{"sentence":{"highlight":[],"startMs":2500,"text":"ok"}}}],"timeSyncedStatus":`
	doc := `{"episode":"` + testEpisodeID + `"` + sections
	write(doc + `"SYLLABLE_SYNCED"}`)
	r := resolvePodcastTranscript(testEpisodeID)
	if !r.Found || r.Source != "spotify-page" || r.Episode != testEpisodeID || r.Lines != 2 || r.LRC != "[00:01.00]Hello there.\n[00:02.50]ok\n" ||
		r.YRC != "[1000,1300](1000,500,0)Hello (1500,800,0)there.\n" {
		t.Fatalf("App 写的那份: %+v", r)
	}
	if r := resolvePodcastTranscript(testOtherEpisodeID); r.Found {
		t.Fatalf("别的单集不能拿到这一份: %+v", r)
	}
	for name, bad := range map[string]string{"没有同步": doc + `"UNSYNCED"}`, "没写全": doc[:len(doc)/2]} {
		write(bad)
		if r := resolvePodcastTranscript(testEpisodeID); r.Found {
			t.Fatalf("%s: %+v", name, r)
		}
	}
}
