package main

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 酷狗概念版(com.kugou.kgyouth,App 按 Mac 版认,引擎拿到的是 Mac 版的 bundle id)的播放队列在它自己容器的
// userCurrentPlayList.plist:结构跟 Mac 版那份一样(userPlayList = [整份队列, 当前这首, 当前下标(字符串), …]),
// 每首另带歌曲 id(mixId)、专辑 id(album_id);时长 musicTime 两种单位混在同一份里:搜歌点进来的是毫秒,
// 「免费听」推荐流换进来的是秒(kugouLiteSeconds)。专辑名(albumName)不取:概念版放歌时不报专辑,预解析要用空专辑名才跟真放到时
// 是同一个 enrich key,带上专辑名的那条真放到时用不上。
// 读它的成败不记进 "kugou" 的访问状态(同 iPad 版,见 kugouLiteLocalLyricDir)。见 02 章决策 361。

// kugouLiteQueueOverride 让单测把那份 plist 指到临时路径。空 = 用真实路径。
var kugouLiteQueueOverride string

func kugouLiteQueuePath() string {
	if kugouLiteQueueOverride != "" {
		return kugouLiteQueueOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.kgyouth/Data/Library/Preferences",
		"userCurrentPlayList.plist"))
}

// kugouLiteConfigPlistPath 是概念版自己的 KugouConfigPlist.plist(playMode 跟 Mac 版那份同义),跟队列 plist 同目录;
// 单测把队列指到临时路径时一起跟过去。
func kugouLiteConfigPlistPath() string {
	queue := kugouLiteQueuePath()
	if queue == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(queue), "KugouConfigPlist.plist")
}

// kugouLiteSong 是队列里一首用得上的那几个字段。seconds 由 musicTime 换算(kugouLiteSeconds)。
type kugouLiteSong struct {
	musicName, singerName string
	mixID, albumID        string
	seconds               float64
}

func kugouLiteSongFrom(v any) kugouLiteSong {
	m, _ := v.(map[string]any)
	s := kugouLiteSong{}
	s.musicName, _ = m["musicName"].(string)
	s.singerName, _ = m["singerName"].(string)
	s.mixID = kugouLiteID(m["mixId"])
	s.albumID = kugouLiteID(m["album_id"])
	switch d := m["musicTime"].(type) {
	case int64:
		s.seconds = kugouLiteSeconds(float64(d))
	case float64:
		s.seconds = kugouLiteSeconds(d)
	}
	return s
}

// kugouLiteMillisFrom:musicTime 不小于它就是毫秒(按秒算要 5.5 小时),小于它就是秒(按毫秒算不到 20 秒)。
const kugouLiteMillisFrom = 20000

func kugouLiteSeconds(musicTime float64) float64 {
	if musicTime >= kugouLiteMillisFrom {
		return musicTime / 1000
	}
	return musicTime
}

// kugouLiteID:数字 id,字符串或整数都认;0 和非数字当没有。
func kugouLiteID(v any) string {
	switch x := v.(type) {
	case string:
		x = strings.TrimSpace(x)
		if n, err := strconv.ParseUint(x, 10, 64); err == nil && n > 0 {
			return x
		}
	case int64:
		if x > 0 {
			return strconv.FormatInt(x, 10)
		}
	}
	return ""
}

// artistAndTitle:署名取歌名里「歌手 - 」那段,跟系统会话按第一个 ` - ` 拆出来的一致(singerName 只记第一位歌手,
// 合唱的、带后缀的署名对不上 enrich key);歌名里没有那段才用 singerName。
func (s kugouLiteSong) artistAndTitle() (artist, title string) {
	prefix, title := kugouUpcomingSplit(s.musicName)
	prefix, title = strings.TrimSpace(prefix), strings.TrimSpace(title)
	if prefix != "" {
		return prefix, title
	}
	return s.singerName, title
}

func (s kugouLiteSong) currentMatch(m queueCurrentMatcher) queueMatch {
	return kugouQueueSong{musicName: s.musicName, singerName: s.singerName}.currentMatch(m)
}

// kugouLiteLoadQueue 读那份 plist:整份队列、记着的当前这首、当前下标(没有为 -1)。读不到、结构不认识 ok 为 false。
func kugouLiteLoadQueue() (list []kugouLiteSong, current kugouLiteSong, hint int, ok bool) {
	path := kugouLiteQueuePath()
	if path == "" {
		return nil, kugouLiteSong{}, -1, false
	}
	if _, err := os.Stat(path); err != nil {
		return nil, kugouLiteSong{}, -1, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	out, err := spawn.CommandContext(ctx, "/usr/bin/plutil", "-convert", "xml1", "-o", "-", path).Output()
	if err != nil || len(out) > kugouQueuePlistMaxBytes {
		return nil, kugouLiteSong{}, -1, false
	}
	root, err := parsePlistXML(out)
	if err != nil {
		noteParserUnrecognized("kugou-lite-play-list", err.Error())
		return nil, kugouLiteSong{}, -1, false
	}
	top, _ := root.(map[string]any)
	parts, _ := top["userPlayList"].([]any)
	if len(parts) == 0 {
		noteParserUnrecognized("kugou-lite-play-list", "userPlayList missing")
		return nil, kugouLiteSong{}, -1, false
	}
	rawList, isList := parts[0].([]any)
	if !isList {
		noteParserUnrecognized("kugou-lite-play-list", "userPlayList[0] is not a list")
		return nil, kugouLiteSong{}, -1, false
	}
	noteParserRecognized("kugou-lite-play-list")
	list = make([]kugouLiteSong, 0, len(rawList))
	for _, v := range rawList {
		list = append(list, kugouLiteSongFrom(v)) // 解不开的占个空位,保住下标跟 userPlayList[2] 对齐
	}
	if len(parts) > 1 {
		current = kugouLiteSongFrom(parts[1])
	}
	hint = -1
	if len(parts) > 2 {
		if idx, found := kugouQueueIndex(parts[2]); found {
			hint = idx
		}
	}
	return list, current, hint, true
}

// kugouUpcomingFromLite:此刻在播的这首在概念版队列里时取之后的几首(挑法同 Mac 版,kugouPickUpcoming;专辑名一律留空,见文件头注);
// 不在、读不到 found 为 false。
func kugouUpcomingFromLite(artist, title string, n int) (res []upcomingTrack, found bool) {
	list, _, hint, ok := kugouLiteLoadQueue()
	if !ok {
		return nil, false
	}
	m := newQueueCurrentMatcher(artist, title)
	pos := queueCurrentIndex(len(list), hint, func(i int) queueMatch { return list[i].currentMatch(m) })
	if pos < 0 {
		return nil, false
	}
	tracks := make([]upcomingTrack, len(list))
	for i, song := range list {
		a, t := song.artistAndTitle()
		if t == "" {
			continue // 解不开的留个空位,保住下标
		}
		tracks[i] = upcomingTrack{artist: a, title: t, duration: song.seconds}
	}
	return kugouPickUpcoming("lite", tracks, pos, n)
}

// kugouLitePlayingSong:概念版记着的当前这首(userPlayList[1])是此刻在播的这首(歌名、署名对得上,两边时长都知道时对得上)
// 时它的歌曲 id 与专辑 id;否则 ok 为 false。
func kugouLitePlayingSong(artist, title string, durationSecs float64) (mixID, albumID string, ok bool) {
	_, current, _, read := kugouLiteLoadQueue()
	if !read || current.mixID == "" {
		return "", "", false
	}
	if current.currentMatch(newQueueCurrentMatcher(artist, title)) == queueNoMatch ||
		(durationSecs > 0 && !sourceDurationFits(durationSecs, current.seconds)) {
		return "", "", false
	}
	return current.mixID, current.albumID, true
}
