package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"
)

// 实验室「自动写入歌曲文件」的效果计数:引擎 → App 的状态文件(lyrimuse-lyrics-writeback-stats.json),按本地自然日记各种结论
// 各几次,App 发心跳时读进当天活动的 writeback.auto(Core TelemetryLyricsWriteback)。只有计数和枚举原因,不记路径、歌名、
// 歌词。形状两边一起改,样例在 shared/testdata/lyrics-writeback-stats/。见 14 章决策 319。
//
// 键:written(写进去了)、overwritten(备份后覆盖了别的软件写的歌词,不再算进 written)、plain_text(前两样里只写了文字的,
// Apple Music 的曲目)、skipped:<原因>、failed:<原因>。原因是 lyricswriteback.go 的错误码,另加 foreign(文件里有别的软件写的
// 歌词、没开覆盖)和 up_to_date(文件里已经是这份)。还没定下来、换歌那一拍、同一份已经试过的不记。
// 同一个文件、同一份正文、同一个结论一天只记一次(只在内存里去重,引擎重启后同一天会再记一次)。

const (
	wbStatWritten     = "written"
	wbStatOverwritten = "overwritten"
	wbStatPlainText   = "plain_text"
	wbStatSkipped     = "skipped"
	wbStatFailed      = "failed"
	wbReasonForeign   = "foreign"
	wbReasonUpToDate  = "up_to_date"
)

// lyricsWritebackStatsKeepDays:文件里留最近几天;App 只取还没随心跳发出的那几天。
const lyricsWritebackStatsKeepDays = 7

// lyricsWritebackStatsMaxCount:每天每项的上限,跟 App TelemetryActivity.maxCount、Worker 收的上限一致。
const lyricsWritebackStatsMaxCount = 10_000

// lyricsWritebackStatsMaxSeen:一天里去重最多记这么多笔,多了的不再计数。
const lyricsWritebackStatsMaxSeen = 5000

type lyricsWritebackStatsFile struct {
	Days map[string]map[string]int `json:"days"`
}

var (
	lyricsWritebackStatsMu sync.Mutex
	// lyricsWritebackStatsSeen:今天已经记过的「文件 + 正文哈希 + 结论」。
	lyricsWritebackStatsSeen = struct {
		day  string
		keys map[string]bool
	}{}
	// lyricsWritebackStatsPath 状态文件的位置;测试换成临时文件。
	lyricsWritebackStatsPath = func() string {
		dir := configDir()
		if dir == "" {
			return ""
		}
		return filepath.Join(dir, clientName+"-lyrics-writeback-stats.json")
	}
	// lyricsWritebackStatsNow:测试换成固定时刻。
	lyricsWritebackStatsNow = time.Now
)

func writebackStatKey(outcome, reason string) string {
	if reason == "" {
		return outcome
	}
	return outcome + ":" + reason
}

// noteAutoWritebackStat 给今天记一笔自动写入的结论(keys 第一项是结论,后面是附带的,如 plain_text)。path + sha + 结论
// 今天记过就不再记。
func noteAutoWritebackStat(path, sha string, keys ...string) {
	if len(keys) == 0 {
		return
	}
	file := lyricsWritebackStatsPath()
	if file == "" {
		return
	}
	now := lyricsWritebackStatsNow()
	day := now.Format("2006-01-02")
	lyricsWritebackStatsMu.Lock()
	defer lyricsWritebackStatsMu.Unlock()
	if lyricsWritebackStatsSeen.day != day {
		lyricsWritebackStatsSeen.day, lyricsWritebackStatsSeen.keys = day, map[string]bool{}
	}
	seen := path + "\x00" + sha + "\x00" + keys[0]
	if lyricsWritebackStatsSeen.keys[seen] || len(lyricsWritebackStatsSeen.keys) >= lyricsWritebackStatsMaxSeen {
		return
	}
	lyricsWritebackStatsSeen.keys[seen] = true
	stats := loadLyricsWritebackStats(file)
	counts := stats.Days[day]
	if counts == nil {
		counts = map[string]int{}
		stats.Days[day] = counts
	}
	for _, k := range keys {
		if counts[k] < lyricsWritebackStatsMaxCount {
			counts[k]++
		}
	}
	oldest := now.AddDate(0, 0, -(lyricsWritebackStatsKeepDays - 1)).Format("2006-01-02")
	days := make([]string, 0, len(stats.Days))
	for d := range stats.Days {
		days = append(days, d)
	}
	sort.Strings(days)
	for _, d := range days {
		if d < oldest || d > day {
			delete(stats.Days, d)
		}
	}
	data, err := json.Marshal(stats)
	if err != nil {
		return
	}
	_ = writeFileAtomic(file, data)
}

func loadLyricsWritebackStats(file string) lyricsWritebackStatsFile {
	stats := lyricsWritebackStatsFile{Days: map[string]map[string]int{}}
	data, err := os.ReadFile(file)
	if err != nil {
		if !os.IsNotExist(err) {
			noteFileErr("read", file, err)
		}
		return stats
	}
	if err := json.Unmarshal(data, &stats); err != nil {
		noteFileErr("decode", file, err)
		return lyricsWritebackStatsFile{Days: map[string]map[string]int{}}
	}
	if stats.Days == nil {
		stats.Days = map[string]map[string]int{}
	}
	return stats
}
