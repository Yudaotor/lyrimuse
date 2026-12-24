package main

import (
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// withQueueMissFile 换成空记录和临时落盘文件,测完还原。
func withQueueMissFile(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "queue-reads.json")
	queueMissMu.Lock()
	oldPath, oldMap, oldNow := queueMissPath, queueMisses, queueMissNow
	queueMissPath, queueMisses = path, map[string]*queueMissEntry{}
	queueMissMu.Unlock()
	t.Cleanup(func() {
		queueMissMu.Lock()
		queueMissPath, queueMisses, queueMissNow = oldPath, oldMap, oldNow
		queueMissMu.Unlock()
	})
	return path
}

func queueMissWarns(path string) bool {
	return queueMissHealthItem(loadQueueMissFile(path)).Status == healthWarn
}

// playAlbumUnread 按顺序放一张专辑的前 n 首,每首都读不到。
func playAlbumUnread(bundleID, album string, n int) {
	for i := 1; i <= n; i++ {
		noteQueueRead(bundleID, "歌手", fmt.Sprintf("%s 第 %d 首", album, i), album, false)
	}
}

func TestQueueMissWarnsAfterAlbumsStayUnread(t *testing.T) {
	path := withQueueMissFile(t)
	noteQueueRead(qqMusicBundleID, "歌手", "读到的", "旧专辑", true)
	playAlbumUnread(qqMusicBundleID, "甲", 6) // 第 3～6 首算数,共 4 首
	if queueMissWarns(path) {
		t.Fatal("一张专辑 4 首不该报")
	}
	playAlbumUnread(qqMusicBundleID, "乙", 5) // 再加 3 首,共 7 首
	if queueMissWarns(path) {
		t.Fatal("差一首不该报")
	}
	// 重启后接着数;连放计数从头来,所以要再放满三首才多算一首。
	queueMisses = map[string]*queueMissEntry{}
	setQueueMissPath(path)
	playAlbumUnread(qqMusicBundleID, "丙", 3)
	it := queueMissHealthItem(loadQueueMissFile(path))
	if it.Status != healthWarn || !strings.Contains(it.Detail, mediaPlayerLabel(qqMusicBundleID)) || !strings.Contains(it.Detail, "8 首") {
		t.Fatalf("攒满 8 首、两张以上专辑该报: %+v", it)
	}
	noteQueueRead(qqMusicBundleID, "歌手", "又读到了", "丁", true)
	if queueMissWarns(path) {
		t.Fatal("读到一次就该清零")
	}
	playAlbumUnread(qqMusicBundleID, "甲", 6)
	if queueMissWarns(path) {
		t.Fatal("清零之后要重新攒")
	}
}

// 这些情形本来就读不到,放再多首也不该报。
func TestQueueMissStaysQuietWhenNothingToRead(t *testing.T) {
	cases := map[string]func(){
		"电台:每首换一张专辑": func() {
			for i := range 200 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(i), fmt.Sprint("专辑", i), false)
			}
		},
		"歌手电台:偶尔连着两首同专辑": func() {
			for i := range 200 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(i), fmt.Sprint("专辑", i/2), false)
			}
		},
		"没有专辑名": func() {
			for i := range 200 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(i), "", false)
			}
		},
		"没有专辑名的散曲夹着一张对不上的专辑": func() {
			for i := range 20 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(i), "", false)
			}
			playAlbumUnread(qqMusicBundleID, "甲", 20)
		},
		"只有一首的列表反复放": func() {
			for range 200 {
				noteQueueRead(qqMusicBundleID, "歌手", "同一首", "专辑", false)
			}
		},
		"两首来回放": func() {
			for i := range 200 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(i%2), "专辑", false)
			}
		},
		"同一张专辑的名字一直对不上": func() { playAlbumUnread(qqMusicBundleID, "甲", 40) },
		"正常听专辑,每张最后一首没有下一首": func() {
			for a := range 40 {
				for i := range 10 {
					noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(a, "-", i), fmt.Sprint("专辑", a), i < 9)
				}
			}
		},
		"别的播放器读不到": func() {
			playAlbumUnread(kugouMusicBundleID, "甲", 20)
			playAlbumUnread(kugouMusicBundleID, "乙", 20)
		},
	}
	for name, play := range cases {
		path := withQueueMissFile(t)
		noteQueueRead(qqMusicBundleID, "歌手", "读到的", "旧专辑", true)
		play()
		if queueMissWarns(path) {
			t.Errorf("%s: 不该报", name)
		}
	}
	for _, bundleID := range []string{appleMusicBundleID, reampBundleID, "org.mozilla.firefox"} {
		path := withQueueMissFile(t)
		noteQueueRead(bundleID, "歌手", "读到的", "旧专辑", true)
		playAlbumUnread(bundleID, "甲", 20)
		playAlbumUnread(bundleID, "乙", 20)
		if queueMissWarns(path) {
			t.Errorf("%s 放整张专辑也可能读不到,不该报", bundleID)
		}
	}
}

// 队列放到一半被改写时同一首会重读好几次,只算一首,也不把后面的歌往「连着放」里推。
func TestQueueMissIgnoresRereads(t *testing.T) {
	path := withQueueMissFile(t)
	noteQueueRead(qqMusicBundleID, "歌手", "读到的", "旧专辑", true)
	for _, album := range []string{"甲", "乙", "丙", "丁"} {
		for i := range 2 {
			for range 5 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(album, i), album, false)
			}
		}
	}
	if n := len(queueMisses[qqMusicBundleID].Songs); n != 0 {
		t.Fatalf("每张只放了两首, 算了 %d 首", n)
	}
	for _, album := range []string{"甲", "乙"} {
		for i := range 5 {
			for range 5 {
				noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(album, i), album, false)
			}
		}
	}
	// 来回放最后两首:算数的还是那几首。
	for i := range 20 {
		noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint("乙", 3+i%2), "乙", false)
	}
	if n := len(queueMisses[qqMusicBundleID].Songs); n != 6 || queueMissWarns(path) {
		t.Fatalf("算数的歌 = %d, want 两张各 3 首、不报", n)
	}
}

// 从没读到过的(多半没给权限)、不看的播放器都不攒、不落盘;落盘文件里留着的旧记录也不报。
func TestQueueMissSkipsNeverReadAndUnwatched(t *testing.T) {
	path := withQueueMissFile(t)
	for _, album := range []string{"甲", "乙"} {
		playAlbumUnread(kugouMusicBundleID, album, 10)
		noteQueueRead(spotifyBundleID, "歌手", "读到的", album, true)
		playAlbumUnread(spotifyBundleID, album, 10)
	}
	noteQueueRead(qqMusicBundleID, "歌手", "读到的", "旧专辑", true)
	if n := len(queueMisses[kugouMusicBundleID].Songs); n != 0 {
		t.Errorf("没读到过的攒了 %d 首", n)
	}
	if queueMisses[spotifyBundleID] != nil {
		t.Errorf("不看的播放器也记了: %+v", queueMisses[spotifyBundleID])
	}
	saved := loadQueueMissFile(path)
	if len(saved) != 1 || saved[qqMusicBundleID] == nil {
		t.Errorf("落盘的 = %v, want 只有 QQ 音乐", saved)
	}
	stale := &queueMissEntry{LastOK: 1, FirstAt: 1, Songs: make([]string, queueMissSongs), Albums: []string{"甲", "乙"}}
	if it := queueMissHealthItem(map[string]*queueMissEntry{spotifyBundleID: stale}); it.Status != healthOK {
		t.Errorf("不看的播放器留下的旧记录不该报: %+v", it)
	}
}

// 播放器之间互不影响:别家读到了不清掉这一家的,夹着放别家也不打断这一家的连放。
func TestQueueMissCountsPerPlayer(t *testing.T) {
	path := withQueueMissFile(t)
	noteQueueRead(qqMusicBundleID, "歌手", "读到的", "旧专辑", true)
	for _, album := range []string{"甲", "乙"} {
		for i := range 6 {
			noteQueueRead(qqMusicBundleID, "歌手", fmt.Sprint(album, i), album, false)
			noteQueueRead(neteaseMusicBundleID, "歌手", fmt.Sprint(album, i), "别的", true)
		}
	}
	it := queueMissHealthItem(loadQueueMissFile(path))
	if it.Status != healthWarn || strings.Contains(it.Detail, mediaPlayerLabel(neteaseMusicBundleID)) {
		t.Fatalf("只该报 QQ 音乐: %+v", it)
	}
}

// 一直读得到时最多一天写一次盘。
func TestQueueMissRewritesOKOncePerDay(t *testing.T) {
	path := withQueueMissFile(t)
	at := time.Unix(1_700_000_000, 0)
	queueMissNow = func() time.Time { return at }
	lastOK := func() int64 { return loadQueueMissFile(path)[qqMusicBundleID].LastOK }
	noteQueueRead(qqMusicBundleID, "歌手", "一", "专辑", true)
	first := lastOK()
	at = at.Add(23 * time.Hour)
	noteQueueRead(qqMusicBundleID, "歌手", "二", "专辑", true)
	if lastOK() != first {
		t.Fatal("一天之内不该重写")
	}
	at = at.Add(2 * time.Hour)
	noteQueueRead(qqMusicBundleID, "歌手", "三", "专辑", true)
	if lastOK() != at.Unix() {
		t.Fatal("过了一天该更新")
	}
}

// 每个内置播放器都要表态:放整张专辑读不到算不算坏。
func TestQueueMissCoversEveryBuiltinPlayer(t *testing.T) {
	for id, bundle := range playerBundleIDs {
		_, unwatched := queueMissUnwatched[bundle]
		if queueMissWatched[bundle] == unwatched {
			t.Errorf("%s(%s)要恰好在 queueMissWatched / queueMissUnwatched 其中一份里", id, bundle)
		}
	}
}

// prefetchUpcoming 把读没读到记下来;读的这会儿又换了歌、放的是电台流时不算读不到。
func TestPrefetchUpcomingNotesQueueReads(t *testing.T) {
	oldAsk, oldFoobar := swinsianQueueAsk, foobarQueueAsk
	upcomingMu.Lock()
	oldKey := lastUpcomingKey
	upcomingMu.Unlock()
	prefetchMu.Lock()
	oldAlbum := lastPrefetched
	prefetchMu.Unlock()
	t.Cleanup(func() {
		swinsianQueueAsk, foobarQueueAsk = oldAsk, oldFoobar
		upcomingMu.Lock()
		lastUpcomingKey = oldKey
		upcomingMu.Unlock()
		prefetchMu.Lock()
		lastPrefetched = oldAlbum
		prefetchMu.Unlock()
	})
	foobarQueueAsk = func() (string, bool) { return "", false }
	play := func(bundleID string, durationSecs float64) {
		for _, album := range []string{"测试甲", "测试乙"} {
			// 同专辑预取要联网,当它已经取过这张。
			prefetchMu.Lock()
			lastPrefetched = album
			prefetchMu.Unlock()
			for i := range 6 {
				prefetchUpcoming("歌手", fmt.Sprint(album, i), album, bundleID, durationSecs)
				upcomingQueueReads.Wait()
			}
		}
	}
	for _, c := range []struct {
		name, bundleID string
		durationSecs   float64
		ask            func() (string, bool)
		warns          bool
	}{
		{"读不到", swinsianBundleID, 200, func() (string, bool) { return "", false }, true},
		{"读的这会儿换了歌", swinsianBundleID, 200, func() (string, bool) { upcomingGen.Add(1); return "", false }, false},
		{"放文件读不到", foobar2000BundleID, 200, nil, true},
		{"电台流", foobar2000BundleID, 0, nil, false},
	} {
		path := withQueueMissFile(t)
		if c.ask != nil {
			swinsianQueueAsk = c.ask
		}
		noteQueueRead(c.bundleID, "歌手", "读到的", "旧专辑", true)
		play(c.bundleID, c.durationSecs)
		if got := queueMissWarns(path); got != c.warns {
			t.Errorf("%s: 报了没有 = %v,该是 %v", c.name, got, c.warns)
		}
	}
}
