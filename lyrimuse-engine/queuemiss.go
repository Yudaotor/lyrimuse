package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

// ---- 播放队列「以前读得到、现在一直读不到」的通用告警 ----
//
// 各家的待播读取失败时都安静地退回同专辑预取。文件没了、解不开由各自的读取登记进解析漂移(parserdrift.go);文件照样在、照样
// 解得开、只是再也认不出当前这首的,那边看不出来,由这里兜底。
//
// 光数连续读不到的次数分不清:电台、推荐、搜索点播、只有一首的列表本来就读不到,一放就是几十首。这里只数连着放同一张
// 专辑、从第三首起仍然读不到的歌 —— 这样放的一定是一份列表。攒满 queueMissSongs 首、不少于 queueMissAlbums 张专辑才报,
// 读到一次就清零;从没读到过的播放器不报(多半没给权限)。见 09 章决策 549。

const (
	queueMissAlbumRun = 3 // 同一张专辑连着放到第几首起才算数
	queueMissSongs    = 8 // 攒到几首不同的歌才报
	queueMissAlbums   = 2 // 这些歌至少来自几张专辑:单独一张可能只是名字写法对不上
)

// queueMissWatched:放整张专辑时队列一定读得到的播放器,只看这些。其余的见 queueMissUnwatched。
var queueMissWatched = map[string]bool{
	qqMusicBundleID:      true,
	kugouMusicBundleID:   true,
	neteaseMusicBundleID: true,
	kuwoMusicBundleID:    true,
	bodianMusicBundleID:  true,
	amazonMusicBundleID:  true,
	kasetBundleID:        true,
	pearDesktopBundleID:  true,
	lxMusicBundleID:      true,
	anyListenBundleID:    true,
	voxBundleID:          true,
	pinePlayerBundleID:   true,
	swinsianBundleID:     true,
	foobar2000BundleID:   true,
	myGoMusicBundleID:    true,
	cogBundleID:          true,
	iinaBundleID:         true,
	spotubeBundleID:      true,
}

// queueMissUnwatched:放整张专辑也可能读不到、或者根本没有队列可读的内置播放器,值是原因。浏览器不是内置播放器,也不看
// (同一个浏览器里放别的网站本来就读不到)。
var queueMissUnwatched = map[string]string{
	appleMusicBundleID:    "目录里的专辑脚本接口看不见",
	spotifyBundleID:       "开着随机时顺序不落盘;文件换写法由 spotifyqueue.go 单独登记",
	kkboxBundleID:         "「我的音乐库」里的列表不读",
	sodaMusicBundleID:     "点播的队列不落盘,只看得到预载的几首",
	reampBundleID:         "列表退出时才存",
	seratoDJBundleID:      "Prepare 面板平时是空的",
	vlcBundleID:           "主窗口关着、侧栏停在媒体库或播客页就读不到",
	ytmRsBundleID:         "窗口在后台时会话快照几小时不更新",
	plexampBundleID:       "不读队列",
	audirvanaBundleID:     "不读队列",
	streetVoiceCNBundleID: "不读队列",
	weReadBundleID:        "不预取",
	applePodcastsBundleID: "不预取",
}

// queueMissEntry 是一个播放器的记录。落盘的只有读到过的播放器。
type queueMissEntry struct {
	LastOK  int64    `json:"last_ok"`            // 最近一次记下「读到了」的时刻,最多一天记一次
	FirstAt int64    `json:"first_at,omitempty"` // 这一轮读不到的第一首的时刻
	Songs   []string `json:"songs,omitempty"`    // 这一轮算数的歌(enrich key),攒满 queueMissSongs 就不再加
	Albums  []string `json:"albums,omitempty"`

	lastKey, lastAlbum string
	run                int // 连着放同一张专辑到第几首
}

var (
	queueMissMu   sync.Mutex
	queueMisses   = map[string]*queueMissEntry{}
	queueMissPath string
	queueMissNow  = time.Now
)

// queueMissOKEvery:一直读得到时,多久才把「读到了」重写一次盘。
const queueMissOKEvery = 24 * time.Hour

// setQueueMissPath 设定落盘位置并读回上次的记录。只有常驻实例调。
func setQueueMissPath(path string) {
	loaded := loadQueueMissFile(path)
	queueMissMu.Lock()
	defer queueMissMu.Unlock()
	queueMissPath = path
	queueMisses = loaded
}

// loadQueueMissFile 读落盘的记录;文件不在或解不开返回空。
func loadQueueMissFile(path string) map[string]*queueMissEntry {
	empty := map[string]*queueMissEntry{}
	if path == "" {
		return empty
	}
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return empty
	}
	out := map[string]*queueMissEntry{}
	if err := json.Unmarshal(data, &out); err != nil {
		noteFileErr("decode", path, err)
		return empty
	}
	for k, e := range out {
		if e == nil {
			delete(out, k)
		}
	}
	return out
}

// noteQueueRead 记这一首的待播读没读到。同一首歌重读(队列放到一半被改写)不重复算。
func noteQueueRead(bundleID, artist, title, album string, ok bool) {
	if !queueMissWatched[bundleID] {
		return
	}
	queueMissMu.Lock()
	defer queueMissMu.Unlock()
	e := queueMisses[bundleID]
	if e == nil {
		e = &queueMissEntry{}
		queueMisses[bundleID] = e
	}
	key := enrichKey(artist, title, album)
	if key != e.lastKey {
		if album == e.lastAlbum {
			e.run++
		} else {
			e.run = 1
		}
		e.lastKey, e.lastAlbum = key, album
	}
	now := queueMissNow()
	if ok {
		if len(e.Songs) == 0 && now.Sub(time.Unix(e.LastOK, 0)) < queueMissOKEvery {
			return
		}
		if e.missing() {
			log.Printf("upcoming queue: %s is readable again", bundleID)
		}
		e.LastOK, e.FirstAt, e.Songs, e.Albums = now.Unix(), 0, nil, nil
		saveQueueMissLocked()
		return
	}
	if e.LastOK == 0 || album == "" || e.run < queueMissAlbumRun || e.missing() || slices.Contains(e.Songs, key) {
		return
	}
	if len(e.Songs) == 0 {
		e.FirstAt = now.Unix()
	}
	e.Songs = append(e.Songs, key)
	if !slices.Contains(e.Albums, album) {
		e.Albums = append(e.Albums, album)
	}
	if e.missing() {
		log.Printf("upcoming queue: %s has not been readable for %d tracks played in album order (%d albums) since %s, last read %s; falling back to album prefetch",
			bundleID, len(e.Songs), len(e.Albums), time.Unix(e.FirstAt, 0).Format(time.RFC3339), time.Unix(e.LastOK, 0).Format(time.RFC3339))
	}
	saveQueueMissLocked()
}

// missing:攒够了,该报。没读到过的播放器不会攒(noteQueueRead)。
func (e *queueMissEntry) missing() bool {
	return len(e.Songs) >= queueMissSongs && len(e.Albums) >= queueMissAlbums
}

// saveQueueMissLocked 落读到过的播放器。调用方持有 queueMissMu。
func saveQueueMissLocked() {
	if queueMissPath == "" {
		return
	}
	out := map[string]*queueMissEntry{}
	for k, e := range queueMisses {
		if e.LastOK != 0 {
			out[k] = e
		}
	}
	data, err := json.Marshal(out)
	if err != nil {
		return
	}
	if err := writeFileAtomic(queueMissPath, data); err != nil {
		log.Printf("upcoming queue: save %s: %v", queueMissPath, err)
	}
}

// queueMissHealthItem 是体检里那一行。
func queueMissHealthItem(entries map[string]*queueMissEntry) healthCheckItem {
	var parts []string
	for bundleID, e := range entries {
		if !queueMissWatched[bundleID] || !e.missing() {
			continue
		}
		parts = append(parts, fmt.Sprintf("%s(自 %s 起,按专辑顺序放的 %d 首都读不到,上次读到 %s)", mediaPlayerLabel(bundleID),
			time.Unix(e.FirstAt, 0).Format("2006-01-02 15:04"), len(e.Songs), time.Unix(e.LastOK, 0).Format("2006-01-02")))
	}
	if len(parts) == 0 {
		return healthCheckItem{Name: "播放队列读取", Status: healthOK, Detail: "没有以前读得到、现在一直读不到的播放器"}
	}
	sort.Strings(parts)
	return healthCheckItem{Name: "播放队列读取", Status: healthWarn,
		Detail: "以前读得到待播、现在一直读不到,可能是播放器更新后换了写法,或者权限被关了:" + strings.Join(parts, ";")}
}
