package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

func withPodcastStream(t *testing.T, settle, keep time.Duration) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "StreamedMedia")
	oldStream, oldDir := podcastStream, applePodcastsStreamDirOverride
	podcastStream = &podcastStreamCatch{settle: settle, keep: keep}
	applePodcastsStreamDirOverride = dir
	select {
	case <-podcastStreamRetry:
	default:
	}
	t.Cleanup(func() {
		podcastStream.drop()
		podcastStream, applePodcastsStreamDirOverride = oldStream, oldDir
	})
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	return dir
}

func streamFile(t *testing.T, dir, name string) *os.File {
	t.Helper()
	f, err := os.Create(filepath.Join(dir, name))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	return f
}

func writeAt(t *testing.T, f *os.File, size int, at int64) {
	t.Helper()
	if _, err := f.WriteAt([]byte(strings.Repeat("a", size)), at); err != nil {
		t.Fatal(err)
	}
}

func (c *podcastStreamCatch) holding() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.file != nil
}

// 正在下的音频一建好就被删:照样拿得到,没下全、还在写的先不给,给的是整份;目录里别的单集的那份不拿来猜。
func TestPodcastStreamDeletedAtLaunch(t *testing.T) {
	f := newPodcastMaterialsFixture(t)
	dir := withPodcastStream(t, time.Minute, time.Minute)
	f.write(t, podcastSignaturePath, "sig")
	f.write(t, streamedMediaPath("https://example.com/other.mp3"), "other")
	audio := streamFile(t, dir, "AAAA.MP3")
	podcastStream.look(dir)
	podcastStream.claim("1001")
	finder := podcastMaterialsFinder{episode: "1001"}
	if got := finder.find(podcastMaterials{}, true); got.audio != "1001.mp3" || got.audioExact {
		t.Fatalf("还在目录里的不从手里拿: %+v", got)
	}
	if err := os.Remove(filepath.Join(f.out, "1001.mp3")); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(audio.Name()); err != nil {
		t.Fatal(err)
	}
	const half = 1 << 20
	writeAt(t, audio, half, half)
	if got := finder.find(podcastMaterials{}, true); got.audio != "" || got.signature == "" {
		t.Fatalf("前半段还没下,不给,也不拿别的单集顶: %+v", got)
	}
	writeAt(t, audio, half, 0)
	podcastStream.quiet = time.Minute
	if got := finder.find(podcastMaterials{}, true); got.audio != "" {
		t.Fatalf("刚写过,可能还在下: %+v", got)
	}
	podcastStream.quiet = 0
	got := finder.find(podcastMaterials{}, true)
	if got.audio != "1001.mp3" || got.audioBytes != 2*half || !got.audioExact {
		t.Fatalf("下全了从手里拿: %+v", got)
	}
	if body := readFile(t, filepath.Join(f.out, "1001.mp3")); body != strings.Repeat("a", 2*half) {
		t.Fatalf("克隆出来 %d 字节,应为整份", len(body))
	}
	other := podcastMaterialsFinder{episode: "1002"}
	if got := other.find(podcastMaterials{}, true); got.audioExact {
		t.Fatalf("不是这一集的: %+v", got)
	}
	// 按媒体地址找得到时用那一份。
	const url = "https://example.com/a.mp3"
	f.libraryRows(t, "INSERT INTO ZMTEPISODE VALUES (1, 1001, 11);\nINSERT INTO ZMTMEDIAENCLOSURE VALUES (11, 1, '"+url+"', NULL);\n")
	f.write(t, streamedMediaPath(url), "finished")
	finder = podcastMaterialsFinder{episode: "1001"}
	if err := os.Remove(filepath.Join(f.out, "1001.mp3")); err != nil {
		t.Fatal(err)
	}
	if got := finder.find(podcastMaterials{}, true); got.audioBytes != 8 || !got.audioExact {
		t.Fatalf("成品目录里有就用它: %+v", got)
	}
}

// 「播客」先按整份占好磁盘,没写到的读出来是零。
func TestPodcastFileComplete(t *testing.T) {
	const page = 4096
	complete := func(f *os.File) bool {
		t.Helper()
		st, ok := podcastStreamStat(f)
		if !ok {
			t.Fatal("读不到文件信息")
		}
		return podcastFileComplete(f, st)
	}
	dir := t.TempDir()
	f := streamFile(t, dir, "a.mp3")
	if complete(f) {
		t.Fatal("空的不算")
	}
	const size = 3 << 20
	store := syscall.Fstore_t{Flags: syscall.F_ALLOCATEALL, Posmode: syscall.F_PEOFPOSMODE, Length: size}
	if _, _, errno := syscall.Syscall(syscall.SYS_FCNTL, f.Fd(), syscall.F_PREALLOCATE, uintptr(unsafe.Pointer(&store))); errno != 0 {
		t.Skipf("这个卷占不了磁盘: %v", errno)
	}
	writeAt(t, f, size/2, 0)
	if complete(f) {
		t.Fatal("占好的磁盘还没写满:结尾没到")
	}
	writeAt(t, f, size/2-2*page, size/2+2*page)
	if complete(f) {
		t.Fatal("结尾到了,中间一段还是零")
	}
	writeAt(t, f, 2*page, size/2)
	if !complete(f) {
		t.Fatal("都写到了")
	}
	// 标签长 3*page,后面垫的零不算没下全;标签之后的零算。
	tagged := streamFile(t, dir, "b.mp3")
	writeAt(t, tagged, 5*page, 0)
	head := make([]byte, 3*page)
	copy(head, "ID3\x03\x00\x00\x00\x00\x5f\x76")
	if _, err := tagged.WriteAt(head, 0); err != nil {
		t.Fatal(err)
	}
	if !complete(tagged) {
		t.Fatal("标签里垫的零不算")
	}
	if _, err := tagged.WriteAt(make([]byte, page), 3*page); err != nil {
		t.Fatal(err)
	}
	if complete(tagged) {
		t.Fatal("标签之后的零是没下全")
	}
}

func TestClonePodcastDescriptor(t *testing.T) {
	f := streamFile(t, t.TempDir(), "a.mp3")
	writeAt(t, f, 5, 0)
	if err := os.Remove(f.Name()); err != nil {
		t.Fatal(err)
	}
	cloned := filepath.Join(t.TempDir(), "a.mp3")
	if err := cloneDescriptor(f, cloned); err != nil || readFile(t, cloned) != "aaaaa" {
		t.Fatalf("删掉的文件克隆得出来: %v %q", err, readFile(t, cloned))
	}
	dst := filepath.Join(t.TempDir(), "b.mp3")
	if err := os.WriteFile(dst, []byte("leftover"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := clonePodcastDescriptor(f, dst); err != nil || readFile(t, dst) != "aaaaa" {
		t.Fatalf("目标已有旧文件时换掉: %v %q", err, readFile(t, dst))
	}
	if err := clonePodcastDescriptor(f, filepath.Join(t.TempDir(), "none", "b.mp3")); err == nil {
		t.Fatal("写不进去要报错")
	}
}

func TestPodcastStreamOwner(t *testing.T) {
	dir := withPodcastStream(t, time.Minute, time.Minute)
	take := func(name string) {
		t.Helper()
		f := streamFile(t, dir, name)
		writeAt(t, f, 5, 0)
		podcastStream.look(dir)
		if err := os.Remove(f.Name()); err != nil {
			t.Fatal(err)
		}
	}
	held := func(episode string) bool {
		_, _, held := podcastStream.audio(episode)
		return held
	}
	podcastAlignDirForTest(t)
	podcastStream.claim("1001")
	take("a.mp3")
	if !held("1001") || held("1002") {
		t.Fatal("App 先来要、文件后建:归刚来要的那一集")
	}
	podcastStream.claim("1002")
	if !held("1001") || held("1002") {
		t.Fatal("有主的不改主")
	}
	podcastStream.askedAt = time.Now().Add(-time.Hour)
	take("b.mp3")
	if held("1001") || held("1002") {
		t.Fatal("新的一份换掉旧的,早先来要的不算")
	}
	podcastTranscriptJob{}.next(podcastTranscriptRequest{Episode: "7gozmLqbcbr6PScMjc0Zl4"})
	podcastTranscriptJob{}.next(podcastTranscriptRequest{Episode: "1003"})
	if !held("1003") {
		t.Fatal("文件先建、App 后来要:归它")
	}
	podcastStream.askedAt = time.Now().Add(-time.Hour)
	take("c.mp3")
	podcastStream.born = time.Now().Add(-podcastStream.settle)
	podcastStream.claim("1004")
	if held("1004") {
		t.Fatal("文件建好太久才来要的不归它")
	}
}

// settle 到了:被删的那份归了某一集才接着拿着,没主的放开。
func TestPodcastStreamSettled(t *testing.T) {
	for _, owned := range []bool{true, false} {
		dir := withPodcastStream(t, time.Minute, time.Minute)
		f := streamFile(t, dir, "a.mp3")
		podcastStream.look(dir)
		if err := os.Remove(f.Name()); err != nil {
			t.Fatal(err)
		}
		if owned {
			podcastStream.claim("1001")
		}
		podcastStream.mu.Lock()
		podcastStream.settled()
		podcastStream.mu.Unlock()
		if podcastStream.holding() != owned {
			t.Fatalf("归了某一集=%v,却 holding=%v", owned, !owned)
		}
	}
}

func podcastAlignDirForTest(t *testing.T) {
	t.Helper()
	old := podcastAlignDir
	podcastAlignDir = t.TempDir()
	t.Cleanup(func() { podcastAlignDir = old })
}

func TestPodcastStreamLetsGo(t *testing.T) {
	dir := withPodcastStream(t, 40*time.Millisecond, time.Minute)
	kept := streamFile(t, dir, "kept.mp3")
	podcastStream.look(dir)
	if !podcastStream.holding() {
		t.Fatal("刚建的要打开")
	}
	waitUntil(t, "没被删的放开", func() bool { return !podcastStream.holding() })
	podcastStream.settle = time.Minute
	podcastStream.look(dir)
	if podcastStream.holding() {
		t.Fatal("看过的不再打开")
	}
	podcastStream.born, podcastStream.settle = time.Time{}, time.Nanosecond
	podcastStream.look(dir)
	if podcastStream.holding() {
		t.Fatal("早就建好的不打开")
	}
	if err := os.Remove(kept.Name()); err != nil {
		t.Fatal(err)
	}
	podcastStream.settle, podcastStream.keep = 40*time.Millisecond, 40*time.Millisecond
	gone := streamFile(t, dir, "gone.mp3")
	podcastStream.claim("1001")
	podcastStream.look(dir)
	if err := os.Remove(gone.Name()); err != nil {
		t.Fatal(err)
	}
	began := time.Now()
	waitUntil(t, "被删的到时放开", func() bool { return !podcastStream.holding() })
	if took := time.Since(began); took < 60*time.Millisecond {
		t.Fatalf("被删的要多留一段,只留了 %v", took)
	}
}

// 目录还不存在时盯不上,App 来要一次再试;盯上之后新建的文件马上打开。
func TestPodcastStreamWatcher(t *testing.T) {
	dir := withPodcastStream(t, time.Minute, time.Minute)
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	stopped := make(chan struct{})
	podcastStreamRetry <- struct{}{}
	go func() {
		startPodcastStreamWatcher(ctx)
		close(stopped)
	}()
	waitUntil(t, "试过一次", func() bool { return len(podcastStreamRetry) == 0 })
	time.Sleep(20 * time.Millisecond)
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	streamFile(t, dir, "a.mp3")
	podcastStream.claim("1001")
	waitUntil(t, "盯上时目录里已经有的也打开", podcastStream.holding)
	podcastStream.drop()
	time.Sleep(5 * time.Millisecond)
	streamFile(t, dir, "b.mp3")
	waitUntil(t, "之后新建的马上打开", podcastStream.holding)
	cancel()
	<-stopped
	if podcastStream.holding() {
		t.Fatal("退出时放开")
	}
}

func TestPodcastStreamNeedsFullDiskAccess(t *testing.T) {
	withFullDiskAccess(t, false)
	if got := applePodcastsStreamDir(); got != "" {
		t.Fatalf("没授权不碰: %s", got)
	}
}
