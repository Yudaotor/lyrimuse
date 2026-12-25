package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Spotube 的播放队列:没有脚本接口,读它存在本机的队列文件 `spotube_audio_player_queue.preferences_pb`
// (Jetpack DataStore:protobuf 的字符串表,`audio_player_queue_state` 一项是 JSON)。队列一变、换歌就整份重写,
// 存的是实际播放顺序(开随机时是打乱后的那一份)。循环档不落盘:单曲循环、列表循环认不出,放到末尾就到此为止。
// 流媒体和本机文件可以混在同一条队列里;本机文件带着绝对路径。

const spotubeQueueKey = "audio_player_queue_state"

// spotubeDataDirOverride:测试用,非空时代替 `~/Library/Application Support/Spotube`。
var spotubeDataDirOverride string

func spotubeQueuePath() string {
	dir := spotubeDataDirOverride
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		dir = filepath.Join(home, "Library/Application Support/Spotube")
	}
	return filepath.Join(dir, "spotube_audio_player_queue.preferences_pb")
}

type spotubeQueue struct {
	Entries      []spotubeEntry `json:"entries"`
	CurrentIndex *int           `json:"currentIndex"`
}

// spotubeEntry:`type` 为 local 时用 Name / Artists / Duration / Album / URL,为 streaming 时用 Track。
type spotubeEntry struct {
	Type     string   `json:"type"`
	Name     string   `json:"name"`
	Artists  []string `json:"artists"`
	Duration float64  `json:"duration"`
	Album    string   `json:"album"`
	URL      string   `json:"url"`
	Track    *struct {
		Title      string  `json:"title"`
		DurationMs float64 `json:"durationMs"`
		Artists    []struct {
			Name string `json:"name"`
		} `json:"artists"`
		Album *struct {
			Title string `json:"title"`
		} `json:"album"`
	} `json:"track"`
}

// spotubeArtistWithoutTopic:YouTube 自动生成的频道名「歌手 - Topic」去掉后缀,跟 App 报来的歌手写法一致
// (`SpotubePlayerInfo.artistWithoutTopic`,两处同步改)。
func spotubeArtistWithoutTopic(name string) string {
	bare, ok := strings.CutSuffix(name, " - Topic")
	if bare = strings.TrimSpace(bare); !ok || bare == "" {
		return name
	}
	return bare
}

// upcoming:多位歌手按它报给系统会话的写法用「, 」连。歌名为空的条目交出来的 title 为空,调用方跳过。
func (e spotubeEntry) upcoming() upcomingTrack {
	if e.Type == "streaming" {
		if e.Track == nil {
			return upcomingTrack{}
		}
		names := make([]string, 0, len(e.Track.Artists))
		for _, a := range e.Track.Artists {
			names = append(names, spotubeArtistWithoutTopic(a.Name))
		}
		u := upcomingTrack{artist: strings.Join(names, ", "), title: e.Track.Title, duration: e.Track.DurationMs / 1000}
		if e.Track.Album != nil {
			u.album = e.Track.Album.Title
		}
		return u
	}
	u := upcomingTrack{artist: strings.Join(e.Artists, ", "), title: e.Name, album: e.Album, duration: e.Duration / 1000}
	if filepath.IsAbs(e.URL) {
		u.path = e.URL
	}
	return u
}

func spotubeSameSong(u upcomingTrack, artist, title string) bool {
	if strings.TrimSpace(u.title) == "" {
		return false
	}
	return loosenEnrichKey(legacyEnrichKey(u.artist, u.title, "")) == loosenEnrichKey(legacyEnrichKey(artist, title, ""))
}

// spotubeCurrentIndex:当前这首在队列里的位置。先看文件记的序号;对不上(换歌后还没重写)再找唯一一条同名同歌手的,
// 有几条或一条都没有时返回 -1。
func spotubeCurrentIndex(tracks []upcomingTrack, saved *int, artist, title string) int {
	if saved != nil && *saved >= 0 && *saved < len(tracks) && spotubeSameSong(tracks[*saved], artist, title) {
		return *saved
	}
	pos := -1
	for i, u := range tracks {
		if !spotubeSameSong(u, artist, title) {
			continue
		}
		if pos >= 0 {
			return -1
		}
		pos = i
	}
	return pos
}

// spotubeUpcomingFrom:队列里当前这首后面的几首;认不出当前这首时 ok=false。纯函数,单测覆盖。
func spotubeUpcomingFrom(q spotubeQueue, artist, title string, n int) ([]upcomingTrack, bool) {
	tracks := make([]upcomingTrack, len(q.Entries))
	for i, e := range q.Entries {
		tracks[i] = e.upcoming()
	}
	pos := spotubeCurrentIndex(tracks, q.CurrentIndex, artist, title)
	if pos < 0 {
		return nil, false
	}
	var out []upcomingTrack
	for _, u := range tracks[pos+1:] {
		if len(out) >= n {
			break
		}
		if strings.TrimSpace(u.title) != "" {
			out = append(out, u)
		}
	}
	return out, true
}

// spotubeParseQueue:从 DataStore 文件里取出队列。表里没有这一项(队列清空了)为空队列、ok=true;形状不对 ok=false。
func spotubeParseQueue(raw []byte) (spotubeQueue, bool) {
	fields, err := pbParse(raw)
	if err != nil {
		return spotubeQueue{}, false
	}
	for _, f := range fields {
		if f.num != 1 || f.wire != 2 {
			continue
		}
		entry, err := pbParse(f.b)
		if err != nil {
			return spotubeQueue{}, false
		}
		if pbText(entry, 1) != spotubeQueueKey {
			continue
		}
		value, err := pbSub(entry, 2)
		if err != nil {
			return spotubeQueue{}, false
		}
		var q spotubeQueue
		if json.Unmarshal([]byte(pbText(value, 5)), &q) != nil {
			return spotubeQueue{}, false
		}
		return q, true
	}
	return spotubeQueue{}, true
}

// spotubeUpcoming:Spotube 队列里当前这首后面的几首,见 spotubeUpcomingFrom。
func spotubeUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	path := spotubeQueuePath()
	if path == "" {
		return nil, false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		if !os.IsNotExist(err) {
			noteFileErr("read", path, err)
		}
		return nil, false
	}
	q, ok := spotubeParseQueue(raw)
	if !ok {
		noteParserUnrecognized("spotube-queue", "queue file is not in the expected shape")
		return nil, false
	}
	return spotubeUpcomingFrom(q, artist, title, n)
}

// spotubeQueueStamp:队列文件的改写标记。放到一半加歌、挪顺序、开关随机,以及放到最后一首时它自动续上的推荐都会重写它。
func spotubeQueueStamp() string {
	st, err := os.Stat(spotubeQueuePath())
	if err != nil {
		return ""
	}
	return fmt.Sprintf("%d/%d", st.ModTime().UnixNano(), st.Size())
}
