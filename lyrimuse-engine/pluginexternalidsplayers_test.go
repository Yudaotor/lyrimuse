package main

import (
	"context"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// 后加的五种播放器曲目编号(amazonMusic / sodaMusic / kugou / kuwo / kkbox)的形状。
func TestPlayerTrackIDShapesOfTheLaterKeys(t *testing.T) {
	for key, shapes := range map[string]struct{ ok, bad []string }{
		"amazonMusic": {[]string{"B0ABCDEFGH", "B07XYZ1234"}, []string{"", "b0abcdefgh", "B0ABCDEFG", "B0ABCDEFGHI", "asin://B0ABCDEFGH", "B0ABCD-FGH"}},
		"sodaMusic":   {[]string{"1", "6732381759981225985"}, []string{"", "live-1", "67 32", strings.Repeat("9", 33), "-5"}},
		"kugou":       {[]string{"7", "65176349"}, []string{"", "0x1f", "65 17", strings.Repeat("9", 21), "A1B2"}},
		"kuwo":        {[]string{"6680", "1"}, []string{"", "MUSIC_6680", "66 80", strings.Repeat("9", 21)}},
		"kkbox":       {[]string{"AH1", "4s7gyziTOGRFhEcFQf", "a-b_c"}, []string{"", "a/b", "a b", "a?b", strings.Repeat("x", 33)}},
	} {
		for _, id := range shapes.ok {
			if !playerTrackIDShapeOK(key, id) {
				t.Errorf("%s:%q 是该认的形状", key, id)
			}
		}
		for _, id := range shapes.bad {
			if playerTrackIDShapeOK(key, id) {
				t.Errorf("%s:%q 不是这种编号的形状", key, id)
			}
		}
	}
}

// laterKeys:后加的五种键全问。
var laterKeys = []string{"amazonMusic", "sodaMusic", "kugou", "kuwo", "kkbox"}

// Amazon Music:App 报的当前曲目就是这一首时给它的 ASIN;不是这一首、报的是播客、换了别的播放器都不给。
func TestPlayerReportedTrackIDsAmazonMusicFromTheCurrentTrack(t *testing.T) {
	t.Cleanup(func() { noteAmazonCurrentTrack("", "", "", "") })
	env := extPlayingEnv()
	noteAmazonCurrentTrack(amazonMusicBundleID, extTestArtist, extTestTitle, "asin://B0ABCDEFGH")
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, laterKeys); !reflect.DeepEqual(got, map[string]string{"amazonMusic": "B0ABCDEFGH"}) {
		t.Errorf("Amazon Music 在放的这首:给了 %v", got)
	}
	other := env
	other.identityTitle = "Another Song"
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, other, laterKeys); got != nil {
		t.Errorf("播放器原样标签不是当前这首:给了 %v", got)
	}
	noteAmazonCurrentTrack(amazonMusicBundleID, extTestArtist, extTestTitle, "podcast://abcdef")
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, laterKeys); got != nil {
		t.Errorf("播客的标识不是 ASIN:给了 %v", got)
	}
	noteAmazonCurrentTrack(spotifyBundleID, extTestArtist, extTestTitle, "asin://B0ABCDEFGH")
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, env, laterKeys); got != nil {
		t.Errorf("别的播放器在放时不给:给了 %v", got)
	}
}

// 汽水音乐:汽水在放时给它本机队列缓存里这一首的曲目 id;别的播放器在放时不读。
func TestPlayerReportedTrackIDsSodaMusicFromItsQueueCache(t *testing.T) {
	track := sodaTestTrack(extTestTitle, extTestArtist, extTestAlbum, 215000, 1, 15000)
	track["id"] = "6732381759981225985"
	resetSodaLocalIndex(t, writeTestSodaQueue(t, []map[string]any{track}))
	withPlayingPlayer(t, sodaMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); !reflect.DeepEqual(got, map[string]string{"sodaMusic": "6732381759981225985"}) {
		t.Errorf("汽水在放的这首:给了 %v", got)
	}
	missing := extTestQuery
	missing.Title, missing.SourceTitle = "Not Cached", "Not Cached"
	if got := playerReportedTrackIDs(context.Background(), missing, extPlayingEnv(), laterKeys); got != nil {
		t.Errorf("队列缓存里没有的歌:给了 %v", got)
	}
	setNativeLyricSourcesForPlayer(neteaseMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); got != nil {
		t.Errorf("别的播放器在放时不读汽水的缓存:给了 %v", got)
	}
}

// 酷狗:酷狗在放时给它队列里这一首的歌曲 id(mixId);别的播放器在放时不读。
func TestPlayerReportedTrackIDsKugouFromItsQueue(t *testing.T) {
	writeTestKugouQueue(t, []testKugouSong{
		{musicName: extTestArtist + " - " + extTestTitle, album: extTestAlbum, singers: []string{extTestArtist}, seconds: 215,
			extra: map[string]any{"mixId": 65176349, "payAlbumID": 2654569}},
	})
	old := kugouNowPlayingOverride
	kugouNowPlayingOverride = filepath.Join(t.TempDir(), "no-userCurrentPlayList.plist")
	t.Cleanup(func() { kugouNowPlayingOverride = old })
	withPlayingPlayer(t, kugouMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); !reflect.DeepEqual(got, map[string]string{"kugou": "65176349"}) {
		t.Errorf("酷狗在放的这首:给了 %v", got)
	}
	setNativeLyricSourcesForPlayer(qqMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); got != nil {
		t.Errorf("别的播放器在放时不读酷狗的队列:给了 %v", got)
	}
}

// 酷我:酷我在放时给它为这一首落盘的歌词文件名里的曲目 id;别的播放器在放时不读。
func TestPlayerReportedTrackIDsKuwoFromItsLyricFile(t *testing.T) {
	dir := t.TempDir()
	resetKuwoLocalIndex(t, dir)
	writeTestKuwoLrcx(t, dir, extTestArtist+" - "+extTestTitle+" - 6680.lrcx", testKuwoLrcxText, time.Time{})
	withPlayingPlayer(t, kuwoMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); !reflect.DeepEqual(got, map[string]string{"kuwo": "6680"}) {
		t.Errorf("酷我在放的这首:给了 %v", got)
	}
	setNativeLyricSourcesForPlayer(kugouMusicBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); got != nil {
		t.Errorf("别的播放器在放时不读酷我的歌词文件:给了 %v", got)
	}
}

// KKBOX:KKBOX 在放时给它缓存的单曲详情是按哪个曲目 id 取的;缓存里没有这首、别的播放器在放时不给。
func TestPlayerReportedTrackIDsKKBOXFromItsTrackDetail(t *testing.T) {
	withTestKKBOX(t, "kkbox:song-list:LIST==:0:0?track=T1", false)
	testChromiumCacheEntry(t, kkboxCacheDirOverride, "su1_0", "https://api-webapps.kkbox.com.tw/v2/tracks/AH1?terr=tw",
		`{"data":{"id":"AH1","name":"`+extTestTitle+`","url":"https://www.kkbox.com/tw/tc/song/AH1","artist_roles":{"main_artists":[{"name":"`+extTestArtist+`"}]},"duration_ms":215000}}`)
	testChromiumCacheEntry(t, kkboxCacheDirOverride, "su2_0", "https://api-webapps.kkbox.com.tw/v2/tracks/?ids=AH1,ZZ9&terr=tw",
		`{"data":[{"id":"ZZ9","name":"`+extTestTitle+`","artist_roles":{"main_artists":[{"name":"`+extTestArtist+`"}]},"duration_ms":215000}]}`)
	c := scanKKBOXCache(kkboxCacheDir())
	if got := c.trackIDFor(extTestArtist, extTestTitle, 215); got != "AH1" {
		t.Errorf("单曲详情的曲目 id:%q", got)
	}
	if got := c.trackIDFor(extTestArtist, "Not Played", 0); got != "" {
		t.Errorf("缓存里没有的歌:%q", got)
	}
	if got := c.trackIDFor(extTestArtist, extTestTitle, 300); got != "" {
		t.Errorf("时长对不上的不认:%q", got)
	}
	withPlayingPlayer(t, kkboxBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); !reflect.DeepEqual(got, map[string]string{"kkbox": "AH1"}) {
		t.Errorf("KKBOX 在放的这首:给了 %v", got)
	}
	setNativeLyricSourcesForPlayer(spotifyBundleID)
	if got := playerReportedTrackIDs(context.Background(), extTestQuery, extPlayingEnv(), laterKeys); got != nil {
		t.Errorf("别的播放器在放时不读 KKBOX 的缓存:给了 %v", got)
	}
}

// 后加的几种键同样只在首轮解析在放的那首和它的待播队列时读:不给的轮次连各家的本机数据都不碰。
func TestLaterPlayerTrackIDsFollowTheSameRoundGate(t *testing.T) {
	t.Cleanup(func() { noteAmazonCurrentTrack("", "", "", "") })
	noteAmazonCurrentTrack(amazonMusicBundleID, extTestArtist, extTestTitle, "asin://B0ABCDEFGH")
	for name, ctx := range map[string]context.Context{
		"别名轮":    withLyricQueryReason(context.Background(), lyricQueryReasonAliasRescue),
		"别的歌那一轮": withOtherTrackRound(context.Background()),
	} {
		if got := playerReportedTrackIDs(ctx, extTestQuery, extPlayingEnv(), laterKeys); got != nil {
			t.Errorf("%s:给了 %v", name, got)
		}
	}
	bg := RoundEnv{identityArtist: extTestArtist, identityTitle: extTestTitle, identityAlbum: extTestAlbum}
	if got := playerReportedTrackIDs(withBackgroundOutbound(context.Background()), extTestQuery, bg, laterKeys); got != nil {
		t.Errorf("后台轮次:给了 %v", got)
	}
}
