package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const podcastTranscriptFixture = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:podcasts="http://podcasts.apple.com/transcript-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xml:lang="en"><head><metadata /></head><body dur="963.318" podcasts:spaceBetweenWords="false"><div begin="2.420" end="16:01.680">` +
	`<p begin="2.420" end="8.960" ttm:agent="SPEAKER_1"><span begin="2.420" end="5.100" podcasts:unit="sentence" xml:lang="en"><span begin="2.420" end="2.900" podcasts:unit="word">President</span><span begin="2.900" end="3.300" podcasts:unit="word"> Trump</span><span begin="3.300" end="5.100" podcasts:unit="word"> spoke.</span></span>` +
	`<span begin="5.200" end="8.960" podcasts:unit="sentence"><span begin="5.200" end="5.600" podcasts:unit="word">It</span><span begin="5.600" end="8.960" podcasts:unit="word"> rained.</span></span></p>` +
	`<p begin="16:00.000" end="16:01.680" ttm:agent="SPEAKER_2"><span begin="16:00.000" end="16:01.680" podcasts:unit="sentence"><span begin="16:00.000" end="16:01.680" podcasts:unit="word">Bye.</span></span></p>` +
	`<p begin="9.000" end="10.000">Plain paragraph text</p>` +
	`</div></body></tt>`

func TestParsePodcastTranscriptTTML(t *testing.T) {
	lrc, yrc, lines := parsePodcastTranscriptTTML([]byte(podcastTranscriptFixture))
	if lines != 4 {
		t.Fatalf("行数 = %d,期望 4(一句一行,没分句的段落整段一行)\n%s", lines, lrc)
	}
	wantLRC := "[00:02.42]President Trump spoke.\n[00:05.20]It rained.\n[00:09.00]Plain paragraph text\n[16:00.00]Bye.\n"
	if lrc != wantLRC {
		t.Errorf("LRC:\n%q\n期望\n%q", lrc, wantLRC)
	}
	wantYRC := "[2420,2680](2420,480,0)President(2900,400,0) Trump(3300,1800,0) spoke.\n" +
		"[5200,3760](5200,400,0)It(5600,3360,0) rained.\n" +
		"[960000,1680](960000,1680,0)Bye.\n"
	if yrc != wantYRC {
		t.Errorf("逐字:\n%q\n期望\n%q", yrc, wantYRC)
	}
}

func TestParsePodcastTranscriptTTMLRejectsGarbage(t *testing.T) {
	for _, raw := range []string{"", "not xml", `<tt><body><div></div></body></tt>`} {
		if _, _, n := parsePodcastTranscriptTTML([]byte(raw)); n != 0 {
			t.Errorf("%q 解析出 %d 行,期望 0", raw, n)
		}
	}
}

func withPodcastTranscriptDirs(t *testing.T, assets, urlCache string) {
	t.Helper()
	oldA, oldU := applePodcastsTranscriptDirOverride, applePodcastsURLCacheDirOverride
	applePodcastsTranscriptDirOverride, applePodcastsURLCacheDirOverride = assets, urlCache
	t.Cleanup(func() { applePodcastsTranscriptDirOverride, applePodcastsURLCacheDirOverride = oldA, oldU })
}

func TestResolvePodcastTranscriptFromAssets(t *testing.T) {
	assets := t.TempDir()
	dir := filepath.Join(assets, "PodcastContent211/v4/96/39/1b/96391b23-882e-4257-317e-ea77e06cb4a6")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "transcript_1000806361556.ttml"), []byte(podcastTranscriptFixture), 0o644); err != nil {
		t.Fatal(err)
	}
	withPodcastTranscriptDirs(t, assets, filepath.Join(t.TempDir(), "no-cache"))
	r := resolvePodcastTranscript("1000806361556")
	if !r.Found || r.Source != "assets" || r.Lines != 4 || !strings.HasPrefix(r.LRC, "[00:02.42]President") {
		t.Fatalf("资源目录那份没找到: %+v", r)
	}
	if r := resolvePodcastTranscript("1000806361557"); r.Found || r.Reason != podcastTranscriptNotCached {
		t.Fatalf("别的单集不该找到: %+v", r)
	}
}

// 资源目录里的文件名有两种写法,都要认;别的单集、半截文件名不认。
func TestPodcastTranscriptAssetName(t *testing.T) {
	for name, want := range map[string]bool{
		"transcript_1000805336962.ttml":                      true,
		"transcript_1000805336962.ttml-1000805336962.ttml":   true,
		"transcript_1000805336962.ttml-1000805336963.ttml":   false,
		"transcript_10008053369621.ttml":                     false,
		"transcript_1000805336962.ttml.download":             false,
		"transcript_1000805336962.ttml-1000805336962.ttml.x": false,
	} {
		if got := isPodcastTranscriptAssetName(name, "1000805336962"); got != want {
			t.Errorf("%s: 得到 %v,应为 %v", name, got, want)
		}
	}
	assets := t.TempDir()
	if err := os.WriteFile(filepath.Join(assets, "transcript_1000805336962.ttml-1000805336962.ttml"), []byte(podcastTranscriptFixture), 0o644); err != nil {
		t.Fatal(err)
	}
	withPodcastTranscriptDirs(t, assets, filepath.Join(t.TempDir(), "no-cache"))
	if r := resolvePodcastTranscript("1000805336962"); !r.Found || r.Source != "assets" || r.Lines != 4 {
		t.Fatalf("后面多一截的文件名没找到: %+v", r)
	}
}

func TestResolvePodcastTranscriptFromURLCache(t *testing.T) {
	cache := t.TempDir()
	if err := os.MkdirAll(filepath.Join(cache, "fsCachedData"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cache, "fsCachedData", "D7B7312C-8EFC-4FD0-98C2-B8B502908B06"), []byte(podcastTranscriptFixture), 0o644); err != nil {
		t.Fatal(err)
	}
	inline := strings.ReplaceAll(podcastTranscriptFixture, "President", "Senator")
	script := sqliteBatch(`CREATE TABLE cfurl_cache_response(entry_ID INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE, version INTEGER, hash_value INTEGER, storage_policy INTEGER, request_key TEXT UNIQUE, time_stamp NOT NULL DEFAULT CURRENT_TIMESTAMP, partition TEXT);
CREATE TABLE cfurl_cache_receiver_data(entry_ID INTEGER PRIMARY KEY, isDataOnFS INTEGER, receiver_data BLOB);
INSERT INTO cfurl_cache_response(entry_ID, request_key) VALUES (52, 'https://podcasts.itunes.apple.com/itunes-assets/PodcastContent211/v4/96/39/1b/x/transcript_1000806361556.ttml?accessKey=k');
INSERT INTO cfurl_cache_receiver_data VALUES (52, 1, CAST('D7B7312C-8EFC-4FD0-98C2-B8B502908B06' AS BLOB));
INSERT INTO cfurl_cache_response(entry_ID, request_key) VALUES (53, 'https://podcasts.itunes.apple.com/itunes-assets/PodcastContent211/v4/aa/transcript_2000.ttml?accessKey=k');
INSERT INTO cfurl_cache_receiver_data VALUES (53, 0, CAST('` + strings.ReplaceAll(inline, "'", "''") + `' AS BLOB));
INSERT INTO cfurl_cache_response(entry_ID, request_key) VALUES (54, 'https://podcasts.itunes.apple.com/itunes-assets/x/transcript_3000.ttml?accessKey=k');
INSERT INTO cfurl_cache_receiver_data VALUES (54, 1, CAST('../escape' AS BLOB));
`)
	cmd := exec.Command("/usr/bin/sqlite3", filepath.Join(cache, "Cache.db"))
	cmd.Stdin = strings.NewReader(script)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("建库: %v %s", err, out)
	}
	before, _ := os.ReadDir(cache)
	withPodcastTranscriptDirs(t, filepath.Join(t.TempDir(), "no-assets"), cache)

	if r := resolvePodcastTranscript("1000806361556"); !r.Found || r.Source != "urlcache" || !strings.Contains(r.LRC, "President Trump") {
		t.Fatalf("落在 fsCachedData 的那份没找到: %+v", r)
	}
	if r := resolvePodcastTranscript("2000"); !r.Found || !strings.Contains(r.LRC, "Senator Trump") {
		t.Fatalf("存在库里的那份没找到: %+v", r)
	}
	if r := resolvePodcastTranscript("3000"); r.Found {
		t.Fatalf("文件名带路径的条目不该读: %+v", r)
	}
	after, _ := os.ReadDir(cache)
	if len(after) != len(before) {
		t.Fatalf("在 URL 缓存目录里留下了文件: %d → %d", len(before), len(after))
	}

	// 没找到的那一集记下库的样子:库没变就不再复制、不再查;库一变(「播客」刚把文字稿存进来)照常查到。
	if r := resolvePodcastTranscript("4000"); r.Found {
		t.Fatalf("还没存进来的单集不该找到: %+v", r)
	}
	if !podcastURLCacheMiss.same(podcastURLCacheMissKey(cache, "4000")) {
		t.Fatalf("没找到时该记下库的样子")
	}
	if podcastURLCacheMiss.same(podcastURLCacheMissKey(cache, "4001")) {
		t.Fatalf("别的单集不该算记过")
	}
	add := exec.Command("/usr/bin/sqlite3", filepath.Join(cache, "Cache.db"))
	add.Stdin = strings.NewReader(sqliteBatch(`INSERT INTO cfurl_cache_response(entry_ID, request_key) VALUES (55, 'https://podcasts.itunes.apple.com/itunes-assets/x/transcript_4000.ttml?accessKey=k');
INSERT INTO cfurl_cache_receiver_data VALUES (55, 1, CAST('D7B7312C-8EFC-4FD0-98C2-B8B502908B06' AS BLOB));
`))
	if out, err := add.CombinedOutput(); err != nil {
		t.Fatalf("补一条: %v %s", err, out)
	}
	if r := resolvePodcastTranscript("4000"); !r.Found {
		t.Fatalf("库变了之后该查到: %+v", r)
	}
}

func TestResolvePodcastTranscriptNeedsFullDiskAccess(t *testing.T) {
	withPodcastTranscriptDirs(t, "", "")
	withFullDiskAccess(t, false)
	if r := resolvePodcastTranscript("1000806361556"); r.Found || r.Reason != podcastTranscriptNoAccess {
		t.Fatalf("没授权时应当不读: %+v", r)
	}
	withFullDiskAccess(t, true)
	if r := resolvePodcastTranscript("1000806361556"); r.Reason != podcastTranscriptNotCached {
		t.Fatalf("有授权、沙盒 HOME 里没有缓存: %+v", r)
	}
}

func TestReadPodcastTranscriptRequest(t *testing.T) {
	old := podcastTranscriptRequestPath
	podcastTranscriptRequestPath = filepath.Join(t.TempDir(), "req.json")
	t.Cleanup(func() { podcastTranscriptRequestPath = old })
	for raw, ok := range map[string]bool{
		`{"episode":"1000806361556"}`: true,
		`{"episode":"../x"}`:          false,
		`{"episode":"1 OR 1"}`:        false,
		`{"episode":""}`:              false,
		`nope`:                        false,
	} {
		if err := os.WriteFile(podcastTranscriptRequestPath, []byte(raw), 0o644); err != nil {
			t.Fatal(err)
		}
		if _, got := readPodcastTranscriptRequest(); got != ok {
			t.Errorf("%s: 收下 = %v,期望 %v", raw, got, ok)
		}
		if _, err := os.Stat(podcastTranscriptRequestPath); !os.IsNotExist(err) {
			t.Errorf("%s: 请求文件没被消费", raw)
		}
	}
	reply := podcastTranscriptReply{Schema: 1, Episode: "1", Found: true, LRC: "x"}
	b, _ := json.Marshal(reply)
	if !strings.Contains(string(b), `"lrc":"x"`) || !strings.Contains(string(b), `"found":true`) {
		t.Fatalf("回复字段名变了: %s", b)
	}
}
