package main

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// 待播带着文件路径的放本机文件播放器(VOX、Cog、Pine Player、Serato DJ、foobar2000、IINA):预取那一轮按待播那首的文件读
// 同名 .lrc,开播前缓存里就是文件里那份。见 02 章决策 329、333。
func TestUpcomingLocalFilePrefetchRoundReadsFileLyrics(t *testing.T) {
	for _, c := range []struct{ player, bundle string }{
		{playerVox, voxBundleID}, {playerCog, cogBundleID}, {playerPinePlayer, pinePlayerBundleID}, {playerSeratoDJ, seratoDJBundleID},
		{playerFoobar2000, foobar2000BundleID}, {playerIINA, iinaBundleID},
	} {
		t.Run(c.player, func(t *testing.T) {
			env := setupYieldTest(t)
			env.noLyrics.Store(true)
			dir := t.TempDir()
			audio, other := filepath.Join(dir, "SC Up2.flac"), filepath.Join(dir, "SC Up1.flac")
			var lrc strings.Builder
			for k := 1; k <= 9; k++ {
				lrc.WriteString("[00:" + string(rune('0'+(2*k)/10)) + string(rune('0'+(2*k)%10)) + ".00]Up2 第" + string(rune('0'+k)) + "句\n")
			}
			for p, body := range map[string]string{audio: "x", other: "x", filepath.Join(dir, "SC Up2.lrc"): lrc.String()} {
				if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			t.Cleanup(func() { noteLocalFileCurrentTrack("", "", "", ""); setNativeLyricSourcesForPlayer("") })
			enrichMu.Lock()
			enrichCache, enrichInflight = map[string]enrichEntry{}, map[string]bool{}
			enrichMu.Unlock()
			setNativeLyricSourcesForPlayer(c.bundle)
			noteLocalFileCurrentTrack(c.bundle, "Lyrimuse测试 sameclass", "SC Up1", other)
			key := enrichKey("Lyrimuse测试 sameclass", "SC Up2", "Lyrimuse测试 sameclass")
			ctx := withBackgroundOutbound(withPlayerQueueTrack(withLocalFilePath(context.Background(), audio)))
			resolveEnrichAsync(ctx, key, "Lyrimuse测试 sameclass", "SC Up2", "Lyrimuse测试 sameclass", "", 20, false)
			if e, ok := cacheEntry(t, key); !ok || e.LyricsSource != localFileLyricsSource || !strings.Contains(e.Lyrics.String(), "Up2 第1句") {
				t.Errorf("%s 预取那一轮就用上待播文件旁的 .lrc: ok=%v source=%q", c.player, ok, e.LyricsSource)
			}
		})
	}
}

// 名单只放实测过、待播带文件路径的播放器;待播带路径但没实测的(Swinsian、reAMP)、不带路径的(洛雪)和在线播放器不交。
func TestReadsUpcomingLocalFileLyricsList(t *testing.T) {
	for _, p := range []string{playerAnyListen, playerVox, playerCog, playerPinePlayer, playerSeratoDJ, playerFoobar2000, playerIINA, playerSpotube} {
		if !readsUpcomingLocalFileLyrics(p) {
			t.Errorf("%s 待播那一轮读文件歌词", p)
		}
	}
	for _, p := range []string{playerSwinsian, playerReamp, playerLXMusic, playerKaset, playerQQMusic, ""} {
		if readsUpcomingLocalFileLyrics(p) {
			t.Errorf("%q 不在名单里", p)
		}
	}
}

// foobar2000、reAMP、IINA 的待播从 App 交的列表来,每一行的 File 就是完整路径(reAMP 没实测、不在 readsUpcomingLocalFileLyrics 名单里)。
func TestPlaylistQueuesCarryUpcomingFilePath(t *testing.T) {
	tracks := pineTracks("A", "B", "C")
	for i := range tracks {
		tracks[i].File = "/音乐/" + tracks[i].Title + ".flac"
	}
	withFoobarQueue(t, "off", tracks)
	withReampQueue(t, "off", tracks)
	withIINAQueue(t, "off", tracks)
	for name, up := range map[string]func(string, string, int) ([]upcomingTrack, bool){
		playerFoobar2000: foobarUpcoming, playerReamp: reampUpcoming, playerIINA: iinaUpcoming,
	} {
		if res, ok := up("歌手A", "A", 2); !ok || len(res) != 2 || res[0].path != "/音乐/B.flac" || res[1].path != "/音乐/C.flac" {
			t.Errorf("%s 待播带着文件路径: ok=%v %+v", name, ok, res)
		}
	}
}

// 待播那首的文件在卡住的盘上:等满上限算没有,同一个文件再问不另起一个读;读完之后照常。见 02 章决策 333。
func TestLocalFileLyricsWithinGivesUpOnStuckRead(t *testing.T) {
	release := make(chan struct{})
	var started atomic.Int32
	stuck := func(string) (string, bool) {
		started.Add(1)
		<-release
		return "[00:01.00]x", true
	}
	if !containsCode(readSource(t, "localfilelyrics.go"), "lrc, ok = localFileLyricsWithin(upcoming, upcomingLocalFileReadLimit, localFileLyricsAt)") {
		t.Error("待播那首读文件旁的歌词经过时限")
	}
	path := "/Volumes/睡着的盘/a.flac"
	begin := time.Now()
	if _, ok := localFileLyricsWithin(path, 30*time.Millisecond, stuck); ok {
		t.Fatal("卡住的读算没有")
	}
	if waited := time.Since(begin); waited > time.Second {
		t.Fatalf("只等上限那么久: %v", waited)
	}
	if _, ok := localFileLyricsWithin(path, 30*time.Millisecond, stuck); ok || started.Load() != 1 {
		t.Fatalf("同一个文件还卡着时不另起一个读: ok=%v 起了 %d 个", ok, started.Load())
	}
	close(release)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if text, ok := localFileLyricsWithin(path, time.Second, stuck); ok {
			if text != "[00:01.00]x" {
				t.Fatalf("读完之后照常: %q", text)
			}
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("读完之后照常读")
}

// 标签记忆记满时挤掉最久没用的那个,一直在用的(正在放的这首)留着。
func TestLocalFileTagsMemoEvictsLeastRecentlyUsed(t *testing.T) {
	localFileEmbeddedMemoMu.Lock()
	saved := localFileEmbeddedMemoed
	localFileEmbeddedMemoed = map[string]localFileEmbeddedVerdict{}
	localFileEmbeddedMemoMu.Unlock()
	t.Cleanup(func() {
		localFileEmbeddedMemoMu.Lock()
		localFileEmbeddedMemoed = saved
		localFileEmbeddedMemoMu.Unlock()
	})
	dir := t.TempDir()
	file := func(i int) string {
		p := filepath.Join(dir, "f"+strconv.Itoa(i)+".mp3")
		if _, err := os.Stat(p); err != nil {
			if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		return p
	}
	current := file(0)
	localFileTagsMemo(current)
	for i := 1; i <= localFileEmbeddedMemoMax+3; i++ {
		localFileTagsMemo(file(i))
		localFileTagsMemo(current)
	}
	localFileEmbeddedMemoMu.Lock()
	_, kept := localFileEmbeddedMemoed[current]
	_, firstKept := localFileEmbeddedMemoed[file(1)]
	n := len(localFileEmbeddedMemoed)
	localFileEmbeddedMemoMu.Unlock()
	if !kept || firstKept || n != localFileEmbeddedMemoMax {
		t.Errorf("挤掉最久没用的: 正在放的留着=%v 最早那首留着=%v 共 %d 个", kept, firstKept, n)
	}
}
