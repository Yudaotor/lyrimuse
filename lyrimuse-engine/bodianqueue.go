package main

import (
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 波点接下来放什么,读它自己的运行日志(~/Library/Caches/cn.wenyu.bodian.bodianPc/bdlog/log_*.log)。播放列表不落盘,日志里有三种行:
//   - `play: name: <列表名>, index: 2, total: 12, name: <歌名>, id: <曲目 id>, fsig: `:每次开始放一首;
//   - `Add recommend list: 6: <曲目 id>-<歌名>-<歌手>-<推荐记号>`:「推荐」列表逐条,推荐记号是一段 base64、常常是空的,放到末尾前几首会接着往后加,重新取时从 0 开始;
//   - `play/getPlayInfo […] <曲目 id>:<歌名> quality=…`:取播放地址;放一首时先取它自己的,再取的另一首是预取的下一首。自己的还没取
//     就先来的,是连着切歌时刚跳过的那几首迟到的,不认;
//   - `…"audition":{…"id":<曲目 id>,…`:只能试听的歌没有上一种行,取到的是这一份,先后同上;
//   - `更新播放模式=<档>`:切进或切出随机之后,切之前预取的那首作废。
//
// 在放「推荐」时按列表往后取;「我喜欢的」和「最近播放」的曲目在本机库里,按库往后取(bodianStoredNext);别的列表只有预取的
// 那一首,歌手从放过的歌或它预先存好的歌词头里找。单曲循环不预取;
// 末尾这一段里没切过模式时请 App 读它播放条上那颗模式键(playerPlaybackMode,App 侧 BodianControls)。
// 日志里有登录令牌:只认上面几种行,原文不留、不打。见 09 章决策 532。

// bodianLogDirOverride 让单测把日志目录指到临时路径。空 = 用真实路径。
var bodianLogDirOverride string

func bodianLogDir() string {
	if bodianLogDirOverride != "" {
		return bodianLogDirOverride
	}
	return homeSubdir("Library/Caches/" + bodianMusicBundleID + "/bdlog")
}

// bodianLogTailBytes:只看日志末尾这么多(一首约 24 KB)。它写满 10 MB 换一份新的,新的不够长时接着看上一份的末尾。
const bodianLogTailBytes = 2 << 20

var (
	bodianPlayLineRe      = regexp.MustCompile(`\] play: name: (.*), index: (\d+), total: (\d+), name: (.*), id: (\d+), fsig:`)
	bodianRecommendLineRe = regexp.MustCompile(`\] Add recommend list: (\d+): (\d+)-(.+)-[A-Za-z0-9+/=]*$`)
	bodianFetchLineRe     = regexp.MustCompile(`\] play/getPlayInfo \[[^\]]*\] (\d+):(.*) quality=`)
	bodianAuditionLineRe  = regexp.MustCompile(`"audition":\{[^{}]*"id":(\d+)`)
	bodianModeLineRe      = regexp.MustCompile(`\] 更新播放模式=(\d+)`)
)

type bodianQueueSong struct {
	id string
	// named:「歌名-歌手」,两样里都可能带连字符。
	named string
	// title:预取那一行和本机库给单独的歌名;artist、duration 只有本机库给。
	title, artist string
	duration      float64
}

// bodianQueue 是从日志里认出来的此刻状态。
type bodianQueue struct {
	list    string
	index   int
	total   int // 列表共几首
	current bodianQueueSong
	next    bodianQueueSong // 预取的下一首;没有时 id 为空
	// fetched:在放这首自己的取地址行来过了。
	fetched bool
	// recommend 是推荐列表里第 recommendFrom 行起连着的那些。
	recommend     []bodianQueueSong
	recommendFrom int
	mode          string // 播放模式的取值,这一段日志里没切过时为空
}

// bodianRecommendList 是推荐页那份列表的名字。
const bodianRecommendList = "推荐"

// 播放模式的取值;0 是列表循环。
const (
	bodianRepeatOneMode = "1"
	bodianShuffleMode   = "2"
)

func parseBodianLog(tail string) (bodianQueue, bool) {
	var q bodianQueue
	ok := false
	for line := range strings.SplitSeq(tail, "\n") {
		line = strings.TrimRight(line, "\r")
		if m := bodianRecommendLineRe.FindStringSubmatch(line); m != nil {
			i, err := strconv.Atoi(m[1])
			if err != nil {
				continue
			}
			at := i - q.recommendFrom
			if at < 0 || at > len(q.recommend) {
				at, q.recommend, q.recommendFrom = 0, nil, i // 跟前面的接不上,从这一行重新起
			}
			q.recommend = append(q.recommend[:at:at], bodianQueueSong{id: m[2], named: m[3]})
			continue
		}
		if m := bodianPlayLineRe.FindStringSubmatch(line); m != nil {
			i, err := strconv.Atoi(m[2])
			total, totalErr := strconv.Atoi(m[3])
			if err != nil || totalErr != nil {
				continue
			}
			q.total = total
			q.list, q.index, q.current, q.next, ok = m[1], i, bodianQueueSong{id: m[5], title: m[4]}, bodianQueueSong{}, true
			q.fetched = false
			continue
		}
		if m := bodianFetchLineRe.FindStringSubmatch(line); m != nil {
			q.noteFetch(bodianQueueSong{id: m[1], title: m[2]})
			continue
		}
		if m := bodianAuditionLineRe.FindStringSubmatch(line); m != nil {
			q.noteFetch(bodianQueueSong{id: m[1]})
			continue
		}
		if m := bodianModeLineRe.FindStringSubmatch(line); m != nil {
			if m[1] != q.mode && (m[1] == bodianShuffleMode || q.mode == bodianShuffleMode) {
				q.next = bodianQueueSong{}
			}
			q.mode = m[1]
		}
	}
	return q, ok
}

// noteFetch 收一行取地址:在放这首自己的记下来过,之后的另一首才是预取的下一首。
func (q *bodianQueue) noteFetch(song bodianQueueSong) {
	if song.id == q.current.id {
		q.fetched = true
	} else if q.fetched {
		q.next = song
	}
}

// upcoming 列出接下来的曲目,最多 n 首。
func (q bodianQueue) upcoming(n int) []bodianQueueSong {
	if at := q.index - q.recommendFrom; q.list == bodianRecommendList && at >= 0 && at < len(q.recommend) && q.recommend[at].id == q.current.id {
		rest := q.recommend[at+1:]
		if len(rest) > 0 {
			return rest[:min(n, len(rest))]
		}
	}
	if q.next.id == "" || n < 1 {
		return nil
	}
	if q.list != bodianRecommendList && q.mode != bodianShuffleMode {
		if rest := bodianStoredNext(q); len(rest) > 0 {
			return rest[:min(n, len(rest))]
		}
	}
	return []bodianQueueSong{q.next}
}

// bodianHistoryList 是「最近播放」那份列表的名字。
const bodianHistoryList = "最近播放"

// bodianStoredNext:列表曲目存在本机库里时,这一首之后的那些;对不上时为 nil。两份都要总数相等、第一首就是它预取的那首才认:
//   - 「我喜欢的」(列表名带昵称,不按名字认):账号库按 ord 排,第 index 行就是在放的;
//   - 「最近播放」:开播那刻的历史库倒排。放过的会挪到最前面,没放到的先后不变,在放的这一首之后仍从第 index+1 行开始。
func bodianStoredNext(q bodianQueue) []bodianQueueSong {
	if q.index < 0 || q.index+1 >= q.total {
		return nil
	}
	history := q.list == bodianHistoryList
	lists := [][]bodianSong{bodianSongs()}
	if !history {
		lists = bodianLikedLists()
	}
	for _, rows := range lists {
		if len(rows) != q.total || !history && rows[q.index].ID != q.current.id || rows[q.index+1].ID != q.next.id {
			continue
		}
		var out []bodianQueueSong
		for _, s := range rows[q.index+1:] {
			out = append(out, bodianQueueSong{id: s.ID, title: s.Title, artist: s.Artist, duration: s.DurationSecs})
		}
		return out
	}
	return nil
}

// track 认出这一首的歌名和歌手:放过的歌、预先存好的歌词头按曲目 id 认,都没有时把「歌名-歌手」从唯一那个连字符处分开;
// 分不清的不要。
func (s bodianQueueSong) track() (upcomingTrack, bool) {
	if s.title != "" && s.artist != "" {
		return upcomingTrack{artist: s.artist, title: s.title, duration: s.duration}, true
	}
	for _, h := range bodianSongs() {
		if h.ID == s.id && h.Title != "" && h.Artist != "" {
			return upcomingTrack{artist: h.Artist, title: h.Title, duration: h.DurationSecs}, true
		}
	}
	if title, artist, ok := strings.Cut(s.named, "-"); ok && !strings.Contains(artist, "-") {
		title, artist = strings.TrimSpace(title), strings.TrimSpace(artist)
		return upcomingTrack{artist: artist, title: title}, title != "" && artist != ""
	}
	if e, ok := bodianLyricHeader(s.id); ok {
		// 歌词头的歌手偶尔是错的:跟日志里那一串对得上才用;只有歌名可核时核歌名。
		loose := loosenEnrichKey(e.title)
		if s.named != "" && loosenEnrichKey(s.named) == loosenEnrichKey(e.title+"-"+e.arts) || s.named == "" && loose == loosenEnrichKey(s.title) {
			return upcomingTrack{artist: e.arts, title: e.title}, true
		}
	}
	return upcomingTrack{}, false
}

var (
	bodianQueueMu   sync.Mutex
	bodianQueuePath string
	bodianQueueMod  time.Time
	bodianQueueSize int64
	bodianQueueSeen bodianQueue
	bodianQueueOK   bool
)

// bodianReadQueue 读最新那份日志的末尾;没变时用上一次认出来的。
func bodianReadQueue() (bodianQueue, bool) {
	paths, _ := filepath.Glob(filepath.Join(bodianLogDir(), "log_*.log"))
	var path, previous string
	var newest, older os.FileInfo
	for _, p := range paths {
		st, err := os.Lstat(p)
		if err != nil || !st.Mode().IsRegular() {
			continue
		}
		switch {
		case newest == nil || st.ModTime().After(newest.ModTime()):
			path, newest, previous, older = p, st, path, newest
		case older == nil || st.ModTime().After(older.ModTime()):
			previous, older = p, st
		}
	}
	if newest == nil {
		return bodianQueue{}, false
	}
	bodianQueueMu.Lock()
	defer bodianQueueMu.Unlock()
	if bodianQueuePath == path && bodianQueueMod.Equal(newest.ModTime()) && bodianQueueSize == newest.Size() {
		return bodianQueueSeen, bodianQueueOK
	}
	tail, err := bodianLogTail(path, bodianLogTailBytes)
	if err != nil {
		noteFileErr("read", path, err)
		return bodianQueue{}, false
	}
	if room := bodianLogTailBytes - int64(len(tail)); room > 0 && previous != "" {
		if before, err := bodianLogTail(previous, room); err == nil {
			tail = before + "\n" + tail
		}
	}
	bodianQueueSeen, bodianQueueOK = parseBodianLog(tail)
	bodianQueuePath, bodianQueueMod, bodianQueueSize = path, newest.ModTime(), newest.Size()
	return bodianQueueSeen, bodianQueueOK
}

func bodianLogTail(path string, limit int64) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return "", err
	}
	if _, err := f.Seek(max(0, size-limit), io.SeekStart); err != nil {
		return "", err
	}
	b, err := io.ReadAll(io.LimitReader(f, limit))
	return string(b), err
}

// bodianUpcoming 取波点接下来会放的几首。日志里最近放的不是在放的这一首、认不出下一首时返回 ok=false,退回同专辑预取。
func bodianUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	q, ok := bodianReadQueue()
	if !ok || loosenEnrichKey(q.current.title) != loosenEnrichKey(title) {
		return nil, false
	}
	if s, ok := bodianPlayingSong(artist, title, 0); ok && s.ID != q.current.id {
		return nil, false
	}
	repeatOne := q.mode == bodianRepeatOneMode
	if q.mode == "" {
		mode, ok := playerPlaybackMode(bodianMusicBundleID)
		repeatOne = ok && mode == playerModeRepeatOne
		if ok && mode == playerModeShuffle {
			q.mode = bodianShuffleMode
		}
	}
	if repeatOne {
		return nil, true
	}
	var out []upcomingTrack
	for _, s := range q.upcoming(n) {
		if t, ok := s.track(); ok {
			out = append(out, t)
		}
	}
	return out, len(out) > 0
}

// bodianQueueStamp:接下来放什么变没变。日志一直在追加,不按文件时间算,只看认出来的那几样。
func bodianQueueStamp() string {
	q, ok := bodianReadQueue()
	if !ok {
		return ""
	}
	return strings.Join([]string{q.current.id, q.next.id, strconv.Itoa(q.recommendFrom + len(q.recommend)), q.mode}, "|")
}
