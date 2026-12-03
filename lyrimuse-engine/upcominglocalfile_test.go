package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 待播带着文件路径的放本机文件播放器(VOX、Cog、Pine Player、Serato DJ):预取那一轮按待播那首的文件读同名 .lrc,
// 开播前缓存里就是文件里那份。见 02 章决策 329。
func TestUpcomingLocalFilePrefetchRoundReadsFileLyrics(t *testing.T) {
	for _, c := range []struct{ player, bundle string }{
		{playerVox, voxBundleID}, {playerCog, cogBundleID}, {playerPinePlayer, pinePlayerBundleID}, {playerSeratoDJ, seratoDJBundleID},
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

// 名单只放实测过、待播带文件路径的播放器;放本机文件但待播不带路径的(foobar2000、Swinsian、洛雪)和在线播放器不交。
func TestReadsUpcomingLocalFileLyricsList(t *testing.T) {
	for _, p := range []string{playerAnyListen, playerVox, playerCog, playerPinePlayer, playerSeratoDJ} {
		if !readsUpcomingLocalFileLyrics(p) {
			t.Errorf("%s 待播那一轮读文件歌词", p)
		}
	}
	for _, p := range []string{playerFoobar2000, playerSwinsian, playerLXMusic, playerKaset, playerQQMusic, ""} {
		if readsUpcomingLocalFileLyrics(p) {
			t.Errorf("%q 不在名单里", p)
		}
	}
}
