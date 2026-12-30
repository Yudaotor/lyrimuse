package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	neturl "net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// Spotube 的播放队列:没有脚本接口,读它存在本机的队列文件 `spotube_audio_player_queue.preferences_pb`
// (Jetpack DataStore:protobuf 的字符串表,`audio_player_queue_state` 一项是 JSON)。队列一变、换歌就整份重写,
// 存的是实际播放顺序(开随机时是打乱后的那一份)。循环档不落盘,认不出是哪一档。
// 流媒体和本机文件可以混在同一条队列里;本机文件带着绝对路径。
// 5.x 的队列在另一个目录的 SQLite 库里(spotubeLegacyUpcoming),那边连循环档也有。两份都在时先读最近改过的,
// 认不出当前这首再读另一份。

const spotubeQueueKey = "audio_player_queue_state"

// spotubeDataDirOverride / spotubeLegacyDBOverride:测试用,非空时代替 `~/Library/Application Support/Spotube`、5.x 的库。
var (
	spotubeDataDirOverride  string
	spotubeLegacyDBOverride string
)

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
	return spotubeFollowing(tracks, q.CurrentIndex, artist, title, n, spotubeLoopUnknown)
}

// 5.x 库里 loop_mode 的取值(media_kit 的 PlaylistMode,不循环是 none);6.x 读不到,记成空。
const (
	spotubeLoopUnknown = ""
	spotubeLoopOne     = "single"
	spotubeLoopAll     = "loop"
)

// spotubeFollowing:当前这首之后的至多 n 首,没歌名的跳过。列表循环在末尾接回开头,单曲循环没有要预取的;
// 不知道循环档时放到最后一首也接回开头:列表循环时下一首就是它们,不循环时只是白查几首、多半已经查过。
func spotubeFollowing(tracks []upcomingTrack, saved *int, artist, title string, n int, loop string) ([]upcomingTrack, bool) {
	pos := spotubeCurrentIndex(tracks, saved, artist, title)
	if pos < 0 {
		return nil, false
	}
	if loop == spotubeLoopOne {
		return nil, true
	}
	rest := tracks[pos+1:]
	if loop == spotubeLoopAll || (loop == spotubeLoopUnknown && len(rest) == 0) {
		rest = append(append([]upcomingTrack{}, rest...), tracks[:pos]...)
	}
	var out []upcomingTrack
	for _, u := range rest {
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

// spotubeUpcoming:Spotube 队列里当前这首后面的几首。6.x 和 5.x 各有一份,先读最近改过的那份。
func spotubeUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	readers := []func(string, string, int) ([]upcomingTrack, bool){spotubeFileUpcoming, spotubeLegacyUpcoming}
	if spotubeModTime(spotubeLegacyDBPath()).After(spotubeModTime(spotubeQueuePath())) {
		readers[0], readers[1] = readers[1], readers[0]
	}
	for _, read := range readers {
		if got, ok := read(artist, title, n); ok {
			return got, true
		}
	}
	return nil, false
}

func spotubeFileUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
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

func spotubeLegacyDBPath() string {
	if spotubeLegacyDBOverride != "" {
		return spotubeLegacyDBOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, "Library/Application Support/oss.krtirtho.spotube/db.sqlite")
}

const spotubeLegacyQueryTimeout = 4 * time.Second

// spotubeLegacySQL:5.x 只有 id 为 0 的这一行;队列、序号、循环档一变就写,tracks 是实际播放顺序(开随机时是打乱后的)。
const spotubeLegacySQL = `SELECT loop_mode, current_index, tracks FROM audio_player_state_table WHERE id = 0`

type spotubeLegacyRow struct {
	LoopMode     string `json:"loop_mode"`
	CurrentIndex *int   `json:"current_index"`
	Tracks       string `json:"tracks"`
}

// spotubeLegacyTrack:流媒体的没有 path,本机文件的是绝对路径。
type spotubeLegacyTrack struct {
	Name    string `json:"name"`
	Artists []struct {
		Name string `json:"name"`
	} `json:"artists"`
	Album struct {
		Name string `json:"name"`
	} `json:"album"`
	DurationMs float64 `json:"durationMs"`
	Path       string  `json:"path"`
}

func (t spotubeLegacyTrack) upcoming() upcomingTrack {
	names := make([]string, 0, len(t.Artists))
	for _, a := range t.Artists {
		names = append(names, spotubeArtistWithoutTopic(a.Name))
	}
	u := upcomingTrack{artist: strings.Join(names, ", "), title: t.Name, album: t.Album.Name, duration: t.DurationMs / 1000}
	if filepath.IsAbs(t.Path) {
		u.path = t.Path
	}
	return u
}

func spotubeLegacyUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	path := spotubeLegacyDBPath()
	if spotubeModTime(path).IsZero() {
		return nil, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), spotubeLegacyQueryTimeout)
	defer cancel()
	// mode=ro 的理由同 kugouUpcomingFromSQLite:只读,撞上它写库就直接失败、退回。
	uri := (&neturl.URL{Scheme: "file", Path: path, RawQuery: "mode=ro"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, spotubeLegacySQL).Output()
	if err != nil {
		if sqliteSchemaMismatch(err) {
			noteParserUnrecognized("spotube-legacy-queue", sqliteErrorDetail(err))
		}
		return nil, false
	}
	if len(bytes.TrimSpace(out)) == 0 {
		return nil, false
	}
	var rows []spotubeLegacyRow
	var saved []spotubeLegacyTrack
	if json.Unmarshal(out, &rows) != nil || len(rows) != 1 || json.Unmarshal([]byte(rows[0].Tracks), &saved) != nil {
		noteParserUnrecognized("spotube-legacy-queue", "queue row is not in the expected shape")
		return nil, false
	}
	tracks := make([]upcomingTrack, len(saved))
	for i, t := range saved {
		tracks[i] = t.upcoming()
	}
	return spotubeFollowing(tracks, rows[0].CurrentIndex, artist, title, n, rows[0].LoopMode)
}

func spotubeModTime(path string) time.Time {
	st, err := os.Stat(path)
	if err != nil {
		return time.Time{}
	}
	return st.ModTime()
}

// spotubeQueueStamp:两份队列的改写标记。放到一半加歌、挪顺序、开关随机,以及放到最后一首时它自动续上的推荐都会重写它。
func spotubeQueueStamp() string {
	var stamps []string
	for _, path := range []string{spotubeQueuePath(), spotubeLegacyDBPath()} {
		if st, err := os.Stat(path); err == nil {
			stamps = append(stamps, fmt.Sprintf("%d/%d", st.ModTime().UnixNano(), st.Size()))
		}
	}
	return strings.Join(stamps, " ")
}
