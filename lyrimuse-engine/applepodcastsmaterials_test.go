package main

import (
	"crypto/md5"
	"encoding/hex"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// podcastMaterialsFixture 搭一套「播客」的目录:缓存目录、资料库目录、放材料的目录,都指到临时目录。
type podcastMaterialsFixture struct{ cache, library, out string }

func newPodcastMaterialsFixture(t *testing.T) podcastMaterialsFixture {
	t.Helper()
	root := t.TempDir()
	f := podcastMaterialsFixture{cache: filepath.Join(root, "cache"), library: filepath.Join(root, "library"), out: filepath.Join(root, "out")}
	oldC, oldL, oldD := applePodcastsCacheDirOverride, applePodcastsLibraryDirOverride, podcastAlignDir
	applePodcastsCacheDirOverride, applePodcastsLibraryDirOverride, podcastAlignDir = f.cache, f.library, f.out
	t.Cleanup(func() {
		applePodcastsCacheDirOverride, applePodcastsLibraryDirOverride, podcastAlignDir = oldC, oldL, oldD
	})
	withPodcastTranscriptDirs(t, filepath.Join(f.cache, "Assets", "TTML"), filepath.Join(root, "no-cache"))
	return f
}

func (f podcastMaterialsFixture) write(t *testing.T, rel, body string) string {
	t.Helper()
	p := filepath.Join(f.cache, rel)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func (f podcastMaterialsFixture) libraryRows(t *testing.T, rows string) {
	t.Helper()
	if err := os.MkdirAll(f.library, 0o755); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("/usr/bin/sqlite3", filepath.Join(f.library, "MTLibrary.sqlite"))
	cmd.Stdin = strings.NewReader(sqliteBatch(`CREATE TABLE ZMTEPISODE(Z_PK INTEGER PRIMARY KEY, ZSTORETRACKID INTEGER, ZCURRENTMEDIAENCLOSURE INTEGER);
CREATE TABLE ZMTMEDIAENCLOSURE(Z_PK INTEGER PRIMARY KEY, ZEPISODE INTEGER, ZREMOTEURL TEXT, ZLOCALURL TEXT);
` + rows))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("建库: %v %s", err, out)
	}
}

func streamedMediaPath(url string) string {
	sum := md5.Sum([]byte(url))
	return "Assets/StreamedMedia/" + hex.EncodeToString(sum[:]) + ".mp3"
}

func readFile(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return string(b)
}

const podcastSignaturePath = "Assets/ShazamSignatures/PodcastContent/v4/aa/transcript_1001.ttml-1001.shazamsignature"

func TestPodcastSignatureName(t *testing.T) {
	for name, want := range map[string]bool{
		"transcript_1001.ttml-1001.shazamsignature": true,
		"transcript_1001.ttml.shazamsignature":      true,
		"transcript_1001.shazamsignature":           true,
		"1001.shazamsignature":                      true,
		"transcript_1001.ttml-1002.shazamsignature": false,
		"transcript_10011.shazamsignature":          false,
		"transcript_1001.ttml-1001.ttml":            false,
	} {
		if got := isPodcastSignatureName(name, "1001"); got != want {
			t.Errorf("%s: 得到 %v,应为 %v", name, got, want)
		}
	}
}

func TestPodcastMaterialsFind(t *testing.T) {
	f := newPodcastMaterialsFixture(t)
	const url = "https://example.com/a.mp3?x=1"
	f.libraryRows(t, `INSERT INTO ZMTEPISODE VALUES (1, 1001, 11), (2, 1002, 12);
INSERT INTO ZMTMEDIAENCLOSURE VALUES (10, 1, 'https://example.com/old.mp3', NULL), (11, 1, '`+url+`', NULL), (12, 2, 'https://example.com/b.mp3', NULL);
`)
	before, _ := os.ReadDir(f.library)
	finder := podcastMaterialsFinder{episode: "1001"}

	if got := finder.find(podcastMaterials{}, true); got != (podcastMaterials{}) {
		t.Fatalf("什么都没落下时应为空: %+v", got)
	}
	f.write(t, podcastSignaturePath, "sig")
	f.write(t, streamedMediaPath("https://example.com/old.mp3"), "old")
	f.write(t, streamedMediaPath("https://example.com/b.mp3"), "other episode")
	got := finder.find(podcastMaterials{}, true)
	if got != (podcastMaterials{signature: "1001.shazamsignature"}) {
		t.Fatalf("只有指纹、音频还没下完(只有这一集用过的旧地址和别的单集): %+v", got)
	}
	f.write(t, streamedMediaPath(url), "audio")
	if without := finder.find(got, false); without.audio != "" {
		t.Fatalf("没要对时的不拷音频: %+v", without)
	}
	got = finder.find(got, true)
	if got != (podcastMaterials{signature: "1001.shazamsignature", audio: "1001.mp3", audioBytes: 5, audioExact: true}) {
		t.Fatalf("音频下完就拷: %+v", got)
	}
	if readFile(t, filepath.Join(f.out, "1001.shazamsignature")) != "sig" || readFile(t, filepath.Join(f.out, "1001.mp3")) != "audio" {
		t.Fatal("拷来的内容不对")
	}

	// App 算完删了,再要时重新拷;源文件被系统清掉的那份留空。
	os.Remove(filepath.Join(f.out, "1001.shazamsignature"))
	os.Remove(filepath.Join(f.out, "1001.mp3"))
	os.Remove(filepath.Join(f.cache, podcastSignaturePath))
	if again := finder.find(got, true); again != (podcastMaterials{audio: "1001.mp3", audioBytes: 5, audioExact: true}) {
		t.Fatalf("删掉的应重新拷: %+v", again)
	}
	// 换了进程、源文件已经被清掉:用自己留着的那份指纹。
	f.write(t, podcastSignaturePath, "sig")
	(&podcastMaterialsFinder{episode: "1001"}).find(podcastMaterials{}, false)
	os.Remove(filepath.Join(f.cache, podcastSignaturePath))
	if kept := (&podcastMaterialsFinder{episode: "1001"}).find(podcastMaterials{}, false); kept.signature != "1001.shazamsignature" {
		t.Fatalf("留着的指纹应接着用: %+v", kept)
	}
	os.Remove(filepath.Join(f.out, "1001.shazamsignature"))
	entries, _ := os.ReadDir(f.out)
	after, _ := os.ReadDir(f.library)
	if len(entries) != 1 || len(after) != len(before) {
		t.Fatalf("留下了多余的文件: 材料目录 %d 个,资料库目录 %d → %d", len(entries), len(before), len(after))
	}
}

func TestPodcastMediaFileDownloadedAndUnknown(t *testing.T) {
	f := newPodcastMaterialsFixture(t)
	cache := filepath.Join(filepath.Dir(f.cache), "Library/Group Containers/group.podcasts/Library/Cache")
	downloaded := filepath.Join(cache, "UUID 1.mp3")
	outside := filepath.Join(filepath.Dir(f.cache), "private.mp3")
	for _, p := range []string{downloaded, outside} {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	local := "file://" + strings.ReplaceAll(downloaded, " ", "%20")
	if got, exact := (podcastMediaLocation{local: local}).file(cache); got != downloaded || !exact {
		t.Fatalf("下载过的用本机那份: %q", got)
	}
	if got, _ := (podcastMediaLocation{local: "file://" + outside}).file(cache); got != "" {
		t.Fatalf("容器外面的不读: %q", got)
	}

	// 资料库里没有媒体地址:给最近落下的那份。有地址、没下完的不退回别的单集。
	older := f.write(t, "Assets/StreamedMedia/aa.mp3", "1")
	newer := f.write(t, "Assets/StreamedMedia/bb.mp3", "2")
	past := time.Now().Add(-time.Hour)
	if err := os.Chtimes(older, past, past); err != nil {
		t.Fatal(err)
	}
	if got, exact := (podcastMediaLocation{}).file(f.cache); got != newer || exact {
		t.Fatalf("没有媒体地址时给最近那份,说清楚是猜的: %q", got)
	}
	if got, _ := (podcastMediaLocation{remote: "https://example.com/c.mp3"}).file(f.cache); got != "" {
		t.Fatalf("有媒体地址时只认它: %q", got)
	}
}

func TestPodcastMaterialsNeedFullDiskAccess(t *testing.T) {
	newPodcastMaterialsFixture(t)
	applePodcastsCacheDirOverride, applePodcastsLibraryDirOverride = "", ""
	withFullDiskAccess(t, false)
	if applePodcastsCacheDir() != "" || applePodcastsLibraryDir() != "" {
		t.Fatal("没授权时不该给出「播客」的目录")
	}
}

func TestClearPodcastMaterials(t *testing.T) {
	f := newPodcastMaterialsFixture(t)
	if err := os.MkdirAll(f.out, 0o755); err != nil {
		t.Fatal(err)
	}
	names := func() string {
		entries, _ := os.ReadDir(f.out)
		var out []string
		for _, e := range entries {
			out = append(out, e.Name())
		}
		return strings.Join(out, " ")
	}
	for _, n := range []string{"1001.mp3", "1001.shazamsignature", "1002.mp3", "1002.mp3.part", "keep.txt"} {
		if err := os.WriteFile(filepath.Join(f.out, n), []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	clearPodcastMaterials("1001")
	if got := names(); got != "1001.mp3 1001.shazamsignature keep.txt" {
		t.Fatalf("只留这一集的: %s", got)
	}
	clearPodcastMaterials("")
	if got := names(); got != "1001.shazamsignature keep.txt" {
		t.Fatalf("启动时只清自己写的音频,指纹留着: %s", got)
	}
}

// 同一集先要文字稿、后要对时材料:文字稿原件已经被清掉时沿用找到过的那份,材料齐了才停。
func TestPodcastTranscriptJob(t *testing.T) {
	f := newPodcastMaterialsFixture(t)
	const url = "https://example.com/a.mp3"
	f.libraryRows(t, "INSERT INTO ZMTEPISODE VALUES (1, 1001, 11);\nINSERT INTO ZMTMEDIAENCLOSURE VALUES (11, 1, '"+url+"', NULL);\n")
	ttml := f.write(t, "Assets/TTML/v4/transcript_1001.ttml-1001.ttml", podcastTranscriptFixture)
	f.write(t, podcastSignaturePath, "sig")

	job := podcastTranscriptJob{}.next(podcastTranscriptRequest{Episode: "1001"})
	if done := job.step(); !done || !job.reply.Found || job.reply.DurMs != 963318 || job.reply.Signature == "" || job.reply.Audio != "" {
		t.Fatalf("只要文字稿:文字稿和指纹到了就停,不带音频: done=%v %+v", done, job.reply)
	}
	if err := os.Remove(ttml); err != nil {
		t.Fatal(err)
	}
	job = job.next(podcastTranscriptRequest{Episode: "1001", Align: true})
	if done := job.step(); done || !job.reply.Found {
		t.Fatalf("要材料:音频没到接着等,文字稿沿用: done=%v found=%v", done, job.reply.Found)
	}
	f.write(t, streamedMediaPath(url), "audio")
	if done := job.step(); !done || job.reply.Audio != "1001.mp3" || job.reply.AudioBytes != 5 {
		t.Fatalf("音频到了就停: done=%v %+v", done, job.reply)
	}
	job = job.next(podcastTranscriptRequest{Episode: "1002", Align: true})
	if job.reply.Found || podcastMaterialExists("1001.mp3") {
		t.Fatal("换了单集不带上一集的文字稿,上一集的材料删掉")
	}
	if done := job.step(); done || job.reply.Found {
		t.Fatalf("没有文字稿的单集接着找: done=%v %+v", done, job.reply)
	}
}

func TestPodcastTranscriptDurMs(t *testing.T) {
	for raw, want := range map[string]int{
		podcastTranscriptFixture:                  963318,
		`<tt><body dur="None"><div/></body></tt>`: 0,
		`<tt><body><div/></body></tt>`:            0,
		`<tt><body dur="1:00:01.5"></body></tt>`:  3601500,
	} {
		if got := podcastTranscriptDurMs([]byte(raw)); got != want {
			t.Errorf("得到 %d,应为 %d: %.60s", got, want, raw)
		}
	}
}
