package main

import (
	"encoding/json"
	"os"
	"sort"
	"sync"
	"time"
)

// lbRewritesPath:ListenBrainz 按编目写法(applyLBWriteMode)实际改过歌手或曲名的对应,App 读它把上送写法并进本机这首的写法族
// (ScrobbleRewriteFamilies,跟 Last.fm 编目结论 lyrimuse-lastfm-catalog.json 同一个形状:键「歌手串\n曲名」,
// 值 {verdict:"match", artist, track, ts})。常驻引擎、补交和互相同步子命令都写,各自设路径(子命令空跑、连着假服务器时不设);空 = 不记。
var lbRewritesPath string

const (
	lbRewritesFileName = "-listenbrainz-rewrites.json"
	// lbRewritesMax:最多记多少条,超了按 ts 删最旧的。
	lbRewritesMax = 4000
	// lbRewriteRefresh:同一条对应多久重写一次 ts(让常听的歌不被按旧删掉);没到时间、内容没变不碰盘。
	lbRewriteRefresh = 7 * 24 * time.Hour
)

type lbRewriteEntry struct {
	Verdict string `json:"verdict"`
	Artist  string `json:"artist"`
	Track   string `json:"track"`
	TS      int64  `json:"ts"`
}

var (
	lbRewritesMu   sync.Mutex
	lbRewritesSeen = map[string]lbRewriteEntry{} // 这个进程写过的,省得每次提交都读盘
)

// noteLBRewrite 记一条「播放器写法 → 上送写法」。歌手、曲名都没变的不记。落盘在跨进程锁下读盘、只并这一条。
func noteLBRewrite(orig, sent lbTrackMeta) {
	if orig.ArtistName == sent.ArtistName && orig.TrackName == sent.TrackName {
		return
	}
	lbRewritesMu.Lock()
	defer lbRewritesMu.Unlock()
	path := lbRewritesPath
	if path == "" {
		return
	}
	key := orig.ArtistName + "\n" + orig.TrackName
	now := time.Now()
	e := lbRewriteEntry{Verdict: "match", Artist: sent.ArtistName, Track: sent.TrackName, TS: now.Unix()}
	if cur, ok := lbRewritesSeen[key]; ok && cur.Artist == e.Artist && cur.Track == e.Track && now.Sub(time.Unix(cur.TS, 0)) < lbRewriteRefresh {
		return
	}
	unlock := exclusiveFileLock(path)
	defer unlock()
	all := map[string]lbRewriteEntry{}
	if data, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(data, &all)
		if all == nil {
			all = map[string]lbRewriteEntry{}
		}
	} else {
		noteFileErr("read", path, err)
	}
	all[key] = e
	if len(all) > lbRewritesMax {
		keys := make([]string, 0, len(all))
		for k := range all {
			keys = append(keys, k)
		}
		sort.Slice(keys, func(i, j int) bool {
			if all[keys[i]].TS != all[keys[j]].TS {
				return all[keys[i]].TS < all[keys[j]].TS
			}
			return keys[i] < keys[j]
		})
		for _, k := range keys[:len(all)-lbRewritesMax] {
			delete(all, k)
		}
	}
	data, err := json.Marshal(all)
	if err != nil {
		return
	}
	if writeFileAtomic(path, data) == nil {
		lbRewritesSeen[key] = e
	}
}
