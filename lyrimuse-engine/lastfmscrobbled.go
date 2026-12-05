package main

import (
	"encoding/json"
	"log/slog"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

// ---- 本机已上传到 Last.fm 的收听 ----
//
// track.scrobble 被 Last.fm 收下(accepted=1)就记一条:活路径、退出前补发、重发队列走 scrobble(),补交子命令走
// scrobbleBatch。设置页「最近记录」在只读请求用不了时列这份(App 只读,LastfmLocalRecent)。被忽略、没发出去、
// 结果不明的一律不记。每个账号只留最新 lastfmScrobbledPerUser 条,换账号不清旧账号那份,App 按账号挑。
// 见 12 章决策 121。

// lastfmScrobbledPerUser:每个账号留几条。跟 App 的 `LastfmLocalRecent.perUserLimit` 同一个数。
const lastfmScrobbledPerUser = 200

// lastfmScrobbledItem 是一条已收下的收听。字段名跟 App 的 `LastfmLocalRecent.Entry` 一致。
type lastfmScrobbledItem struct {
	// User:提交用的那把授权的账号(lastfmScrobbler.user,小写)。
	User      string `json:"user"`
	Timestamp int64  `json:"timestamp"`
	// Artist / Title / Album:上送的写法(编目改写之后),Last.fm 上记的就是它。
	Artist string `json:"artist"`
	Title  string `json:"title"`
	Album  string `json:"album,omitempty"`
	// LocalArtist / LocalTitle:改写之前的写法,跟上送写法不同时才写。App 拿它查本机封面。
	LocalArtist string `json:"local_artist,omitempty"`
	LocalTitle  string `json:"local_title,omitempty"`
	// At:Last.fm 收下的时刻,Unix 秒。
	At int64 `json:"at"`
}

var (
	lastfmScrobbledPath string
	lastfmScrobbledMu   sync.Mutex
)

// newLastfmScrobbledItem 按一次提交的参数拼一条;改写前后写法相同时不重复记。
func newLastfmScrobbledItem(user, artist, title, album, localArtist, localTitle string, timestamp int64, at time.Time) lastfmScrobbledItem {
	it := lastfmScrobbledItem{User: user, Timestamp: timestamp, Artist: artist, Title: title, Album: album, At: at.Unix()}
	if localArtist != artist {
		it.LocalArtist = localArtist
	}
	if localTitle != title {
		it.LocalTitle = localTitle
	}
	return it
}

// recordLastfmScrobbled 把这几条并进文件。常驻进程和补交子命令都会写,经 exclusiveFileLock 串行,锁内读全文再写回。
func recordLastfmScrobbled(items ...lastfmScrobbledItem) {
	if lastfmScrobbledPath == "" || len(items) == 0 {
		return
	}
	lastfmScrobbledMu.Lock()
	defer lastfmScrobbledMu.Unlock()
	unlock := exclusiveFileLock(lastfmScrobbledPath)
	defer unlock()
	merged := mergeLastfmScrobbled(loadLastfmScrobbled(), items)
	data, err := json.Marshal(merged)
	if err != nil {
		return
	}
	if err := writeFileAtomic(lastfmScrobbledPath, data); err != nil {
		slog.Error("lastfm scrobbled log: save failed", "err", err)
	}
}

// loadLastfmScrobbled 读整份;不在、读不出、解不开都当空。
func loadLastfmScrobbled() []lastfmScrobbledItem {
	data, err := os.ReadFile(lastfmScrobbledPath)
	if err != nil {
		noteFileErr("read", lastfmScrobbledPath, err)
		return nil
	}
	var items []lastfmScrobbledItem
	if json.Unmarshal(data, &items) != nil {
		slog.Warn("lastfm scrobbled log: file unreadable, starting over", "path", lastfmScrobbledPath)
		return nil
	}
	return items
}

// mergeLastfmScrobbled:同一账号同一时间戳只留一条(新来的盖旧的),按时间戳从新到旧排,每个账号留前
// lastfmScrobbledPerUser 条。账号不分大小写、去空白。
func mergeLastfmScrobbled(cur, add []lastfmScrobbledItem) []lastfmScrobbledItem {
	type key struct {
		user string
		ts   int64
	}
	norm := func(u string) string { return strings.ToLower(strings.TrimSpace(u)) }
	byKey := make(map[key]lastfmScrobbledItem, len(cur)+len(add))
	for _, it := range cur {
		if it.Timestamp > 0 {
			byKey[key{norm(it.User), it.Timestamp}] = it
		}
	}
	for _, it := range add {
		if it.Timestamp > 0 {
			byKey[key{norm(it.User), it.Timestamp}] = it
		}
	}
	all := make([]lastfmScrobbledItem, 0, len(byKey))
	for _, it := range byKey {
		all = append(all, it)
	}
	sort.Slice(all, func(i, j int) bool {
		if all[i].Timestamp != all[j].Timestamp {
			return all[i].Timestamp > all[j].Timestamp
		}
		return norm(all[i].User) < norm(all[j].User)
	})
	kept := all[:0]
	perUser := map[string]int{}
	for _, it := range all {
		u := norm(it.User)
		if perUser[u] >= lastfmScrobbledPerUser {
			continue
		}
		perUser[u]++
		kept = append(kept, it)
	}
	return kept
}

// recordLastfmScrobbledAccepted:一批提交里回执说收下的那几条记进来(按回执里回显的时间戳对,同 scrobbleBatch 的 join 规则)。
func recordLastfmScrobbledAccepted(sent []lastfmScrobbledItem, res *scrobbleBatchResult) {
	if res == nil {
		return
	}
	at := time.Now().Unix()
	var accepted []lastfmScrobbledItem
	for _, it := range sent {
		if res.accepted[it.Timestamp] {
			it.At = at
			accepted = append(accepted, it)
		}
	}
	recordLastfmScrobbled(accepted...)
}
