package main

import (
	"bytes"
	"context"
	"log"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 决策认不认得出在播那首:按条目的 key 比,发给各源的查询词怎么改写(繁转简、去括号、去宣传尾段)都不影响。首次解析、
// 补空、重评三条路都跑,补空那一轮进不进各源的计数也看它。
func TestLyricsDecisionKnowsPlayingTrack(t *testing.T) {
	setupRescoreTest(t, []string{"deezer", lyricSourceLRCLIB}, nil)
	withTempDecisionCache(t)
	savedPlaying := enrichPlayingKey.Load()
	prev := log.Writer()
	t.Cleanup(func() {
		enrichPlayingKey.Store(savedPlaying)
		lyricSourceStatsShared.Store(nil)
		log.SetOutput(prev)
	})
	for _, c := range []struct {
		name string
		// key 是条目的 key;artist / title / album 是播放器这一次报的(歌名已按流水线剥过括号)。
		key, artist, title, album string
		playing                   string // 在播那首的 key,空 = 就是 key
		want                      bool
	}{
		{name: "繁体,带专辑", key: "楊宗緯|其實都沒有|初 . 愛", artist: "楊宗緯", title: "其實都沒有", album: "初 . 愛", want: true},
		{name: "繁体,没有专辑", key: "趙傳|我是一隻小小鳥|", artist: "趙傳", title: "我是一隻小小鳥", want: true},
		{name: "简体,带专辑", key: "杨宗纬|其实都没有|初.爱", artist: "杨宗纬", title: "其实都没有", album: "初.爱", want: true},
		{name: "简体,没有专辑", key: "杨宗纬|其实都没有|", artist: "杨宗纬", title: "其实都没有", want: true},
		{name: "多位歌手的署名", key: "楊宗緯/張碧晨|涼涼|", artist: "楊宗緯/張碧晨", title: "涼涼", want: true},
		{name: "歌名带译名括号", key: "范瑋琪|最初的夢想（The Dream）|", artist: "范瑋琪", title: "最初的夢想", want: true},
		{name: "歌名带宣传尾段", key: "韋禮安|如果可以 - 電影《月老》主題曲|", artist: "韋禮安", title: "如果可以 - 電影《月老》主題曲", want: true},
		{name: "时长变体", key: "楊宗緯|其實都沒有~dur2|", artist: "楊宗緯", title: "其實都沒有", want: true},
		{name: "条目是繁体,播放器报简体", key: "楊宗緯|其實都沒有|", artist: "杨宗纬", title: "其实都没有", want: true},
		{name: "在播的是别的歌", key: "楊宗緯|其實都沒有|", artist: "楊宗緯", title: "其實都沒有", playing: "楊宗緯|洋蔥|"},
		{name: "在播的是同名的另一段录音", key: "楊宗緯|其實都沒有|", artist: "楊宗緯", title: "其實都沒有", playing: "楊宗緯|其實都沒有~dur2|"},
		{name: "在播的只有括号里不同", key: "Daisuke|Theme (#6)|", artist: "Daisuke", title: "Theme", playing: "Daisuke|Theme (#11)|"},
		{name: "在播的是另一张专辑", key: "楊宗緯|其實都沒有|初 . 愛", artist: "楊宗緯", title: "其實都沒有", album: "初 . 愛", playing: "楊宗緯|其實都沒有|"},
	} {
		playing := c.playing
		if playing == "" {
			playing = c.key
		}
		enrichPlayingKey.Store(&playing)
		withLRCLIBFake(t, func(*http.Request) (int, http.Header, string) { return http.StatusOK, nil, `[]` })
		stats := loadLyricSourceStats(filepath.Join(t.TempDir(), "stats.json"), time.Now)
		run := func(path string, fn func()) {
			resetSourceCachesForTest(t)
			lyricSourceStatsShared.Store(stats)
			var buf bytes.Buffer
			log.SetOutput(&buf)
			fn()
			log.SetOutput(prev)
			want := "path=" + path + " playing=false"
			if c.want {
				want = "path=" + path + " playing=true"
			}
			if !strings.Contains(buf.String(), want) {
				t.Errorf("%s: 日志里没有 %q:\n%s", c.name, want, buf.String())
			}
		}
		run(lyricsDecisionPathFirstResolve, func() {
			resolveTrackEnrichment(context.Background(), c.key, c.artist, c.title, c.album, 180, "", nil, lyricsDecisionPathFirstResolve)
		})
		first := stats.today().Rounds
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{c.key: {TS: 1}})
		enrichMu.Unlock()
		run(lyricsDecisionPathRefill, func() {
			retryLyricsUpgrade(context.Background(), c.key, c.artist, c.title, c.album, 180, true)
		})
		counted := stats.today().Rounds - first
		if c.want { // 没在播的重评落 Debug,日志里没有这一行。
			enrichMu.Lock()
			enrichCache = enrichMapOf(map[string]enrichEntry{c.key: {Lyrics: bt("[00:05.00]Line one\n[00:15.00]Line two\n[00:25.00]Line three"), LyricsSource: "deezer",
				LyricsScoringVersion: lyricsScoringVersion - 1}})
			enrichMu.Unlock()
			run(lyricsDecisionPathRescore, func() {
				rescoreLyrics(context.Background(), c.key, c.artist, c.title, c.album, 180)
			})
		}
		if first != 1 || (counted == 1) != c.want {
			t.Errorf("%s: 首次解析计 %d 轮(要 1)、补空计 %d 轮(在播才计,在播 = %v)", c.name, first, counted, c.want)
		}
	}
}
