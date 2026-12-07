package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// any-listen 的播放队列和正在放的本机文件,都从它自己的库(anylisten.data.db,只读,见 anyListenSQL)读:
//
//   - `play_list_music_info`:播放队列,按 `position` 排就是它界面里的顺序。`play_later` = 1 的是「稍后播放」,插在队首、
//     先于列表放,放完就从队列里删掉;`is_local` = 1 的是本机文件,`meta.filePath` 是它的绝对路径(它放本机文件就按这个
//     路径开,文件不在就不放);`meta.albumName` 是专辑。
//   - `metadata` 表 `play_info` 那一行(JSON):`index` 是正在放的那一条在队列里的下标(含稍后播放),`lastTrackId` 是最近
//     放的那首列表曲目的 id(稍后播放的不记)。换歌后约 0.5 秒内写盘。
//   - 播放顺序在 `config.json` 的 `setting["player.togglePlayMethod"]`:listLoop(默认)、list、singleLoop、random、none。
//   - 「不喜欢」规则在 `dislike_list` 表,写法同洛雪(歌名@歌手、歌名、@歌手),命中的列表曲目它不放(正在放的那首除外)。
//   - 加本机文件时它不解析标签(`meta.unparsed` = true,歌名是文件名、歌手空),开播那一刻才解析,结果只写回列表
//     `my_list_music_info`(按 `id` + `list_id` 对上队列那一条),不写回队列;系统会话报的是解析后的歌名歌手。
//
// 下一首怎么挑照它的 `getNextPlayMusicInfo`(view-main 的 playerActions.ts):先稍后播放(正在放的就是稍后播放时排它后面的),
// 再按播放顺序从 lastTrackId 那一首往后走列表;单曲循环、none 时列表部分没有下一首;随机时先挑还没放过的。

// anyListenQueueRow 是 play_list_music_info 的一行。
type anyListenQueueRow struct {
	ItemID    string `json:"item_id"`
	Played    int    `json:"played"`
	PlayLater int    `json:"play_later"`
	ID        string `json:"id"`
	Name      string `json:"name"`
	Singer    string `json:"singer"`
	Interval  string `json:"interval"`
	IsLocal   int    `json:"is_local"`
	Meta      string `json:"meta"`
	// List*:列表 `my_list_music_info` 里同一条(id、list_id 对上),没有时为空。队列那条没解析过时按它(withParsedListInfo)。
	ListName     string `json:"list_name"`
	ListSinger   string `json:"list_singer"`
	ListInterval string `json:"list_interval"`
	ListMeta     string `json:"list_meta"`
	// PlayInfo:metadata 里 play_info 那一格,每行都带同一份(一条查询读完)。
	PlayInfo string `json:"play_info"`
}

// anyListenMetaUnparsed:meta 里 `unparsed` 为 true(加进来还没解析过标签)。
func anyListenMetaUnparsed(meta string) bool {
	var m struct {
		Unparsed bool `json:"unparsed"`
	}
	return json.Unmarshal([]byte(meta), &m) == nil && m.Unparsed
}

// withParsedListInfo:队列这一条没解析过、列表里那一条已经解析过时,歌名、歌手、时长、meta 换成列表那一份。列表那条没有、
// 也没解析过时原样返回。
func (r anyListenQueueRow) withParsedListInfo() anyListenQueueRow {
	if !anyListenMetaUnparsed(r.Meta) || r.ListMeta == "" || anyListenMetaUnparsed(r.ListMeta) || strings.TrimSpace(r.ListName) == "" {
		return r
	}
	r.Name, r.Singer, r.Interval, r.Meta = r.ListName, r.ListSinger, r.ListInterval, r.ListMeta
	return r
}

// anyListenPlayInfo 是 play_info 里用得上的两项。读不到时 Index 为 -1。
type anyListenPlayInfo struct {
	Index       int     `json:"index"`
	LastTrackID *string `json:"lastTrackId"`
}

func (r anyListenQueueRow) meta() (filePath, album string) {
	var m struct {
		FilePath  string `json:"filePath"`
		AlbumName string `json:"albumName"`
	}
	if json.Unmarshal([]byte(r.Meta), &m) != nil {
		return "", ""
	}
	return m.FilePath, m.AlbumName
}

// localFilePath:本机文件(is_local = 1)的绝对路径;在线歌曲、相对路径、.strm(里面写的是网络地址,放的不是这个文件)、
// 这台机器上没有的文件(列表从别的设备同步来的,它自己也不放)、不是普通文件的(目录、FIFO、设备文件,打开会阻塞)为 ""。
func (r anyListenQueueRow) localFilePath() string {
	if r.IsLocal != 1 {
		return ""
	}
	p, _ := r.meta()
	if !filepath.IsAbs(p) || strings.EqualFold(filepath.Ext(p), ".strm") {
		return ""
	}
	p = filepath.Clean(p)
	if st, err := os.Stat(p); err != nil || !st.Mode().IsRegular() {
		return ""
	}
	return p
}

// upcoming:待播那一首。本机文件歌手空着时(0.10.1 解析不出单个歌手)按文件标签补,跟 App 补当前这首的同一份
// (AnyListenPlayerInfo.fileArtist,规则见 anyListenTagArtist);还没解析过的(歌名是文件名、没有专辑)换成它开播时解析出的歌名专辑
// (anyListenParsedName)。开唱时预取的那份键才对得上。
func (r anyListenQueueRow) upcoming() upcomingTrack {
	t := r.upcomingWithoutFile()
	t.path = r.localFilePath()
	if t.path != "" && (t.artist == "" || anyListenMetaUnparsed(r.Meta)) {
		t = r.withFileTags(t, anyListenFile(t.path))
	}
	return t
}

// withFileTags:按这个文件读出的那份补 t:歌手空着补歌手,还没解析过、标签解法猜得准的换歌名专辑。
func (r anyListenQueueRow) withFileTags(t upcomingTrack, f anyListenFileVerdict) upcomingTrack {
	if t.artist == "" {
		t.artist = f.artist
	}
	if anyListenMetaUnparsed(r.Meta) && f.parsedKnown {
		t.title, t.album = f.parsedTitle, f.parsedAlbum
	}
	return t
}

// upcomingWithoutFile:upcoming 里不碰文件的那几项(歌名、队列行的歌手、专辑、时长),路径留空。
func (r anyListenQueueRow) upcomingWithoutFile() upcomingTrack {
	_, album := r.meta()
	return upcomingTrack{
		artist: strings.TrimSpace(r.Singer), title: strings.TrimSpace(r.Name), album: strings.TrimSpace(album),
		duration: anyListenIntervalSeconds(r.Interval),
	}
}

// shuffleCandidate:随机播放时 shuffleCandidates 逐首过的那一份。列表上千首时要逐首过很远,不能每首都 stat、读标签:
// 先按不碰文件的字段算键,已经解析过的原样交出去(shuffleCandidates 跳过它,queueUpcomingEnrich 也不起),没解析过的才补文件路径;
// 歌手空着、还没解析过的本机文件要读标签才算得出键,记过的(anyListenFileArtistMemo)直接用,没记过的这一轮最多读 *tagReads 个,
// 读满的这一轮跳过。
func (r anyListenQueueRow) shuffleCandidate(tagReads *int) (upcomingTrack, bool) {
	t := r.upcomingWithoutFile()
	if r.IsLocal == 1 && (t.artist == "" || anyListenMetaUnparsed(r.Meta)) {
		raw, _ := r.meta()
		key := filepath.Clean(raw)
		f, known := anyListenFileMemoed(key)
		if !known && filepath.IsAbs(key) {
			if *tagReads <= 0 {
				return upcomingTrack{}, false
			}
			*tagReads--
			f = anyListenFile(key)
		}
		t = r.withFileTags(t, f)
	}
	if upcomingNeedsResolve(t) {
		t.path = r.localFilePath()
	}
	return t, true
}

// anyListenFileArtistMemo:读过标签的本机文件 → 补出的歌手和它开播时解析出的歌名专辑,连同读标签那一刻文件的修改时间和大小。
// 读不到的(stat 失败、不是普通文件:外置盘没挂、刚拷进来)不记,下次照读。
var (
	anyListenFileArtistMu   sync.Mutex
	anyListenFileArtistMemo = map[string]anyListenFileVerdict{}
	// anyListenFileArtistReads:读过几次标签(单测数次数用)。
	anyListenFileArtistReads int
)

// anyListenFileVerdict:一个本机文件按标签补出的歌手(anyListenTagArtist),和 any-listen 开播时解析出的歌名专辑
// (anyListenParsedName;parsedKnown 为假时猜不准,不用)。
type anyListenFileVerdict struct {
	artist                   string
	parsedTitle, parsedAlbum string
	parsedKnown              bool
	modTime                  time.Time
	size                     int64
}

const anyListenFileArtistMemoMax = 4096

// anyListenFileMemoed:记过的那份,不碰文件(随机播放逐首过时用,见 shuffleCandidate)。
func anyListenFileMemoed(path string) (anyListenFileVerdict, bool) {
	anyListenFileArtistMu.Lock()
	defer anyListenFileArtistMu.Unlock()
	v, ok := anyListenFileArtistMemo[path]
	return v, ok
}

// anyListenFile:path 这个文件读标签补出的那份。记过、文件的修改时间和大小没变就用记下的,变了(改过标签、拷完了)重读;
// 读不到为零值、不记。
func anyListenFile(path string) anyListenFileVerdict {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return anyListenFileVerdict{}
	}
	anyListenFileArtistMu.Lock()
	v, ok := anyListenFileArtistMemo[path]
	anyListenFileArtistMu.Unlock()
	if ok && v.size == info.Size() && v.modTime.Equal(info.ModTime()) {
		return v
	}
	tags := readLocalFileTags(path)
	v = anyListenFileVerdict{artist: anyListenTagArtist(tags), modTime: info.ModTime(), size: info.Size()}
	v.parsedTitle, v.parsedAlbum, v.parsedKnown = anyListenParsedName(path, tags)
	anyListenFileArtistMu.Lock()
	anyListenFileArtistReads++
	if _, had := anyListenFileArtistMemo[path]; !had && len(anyListenFileArtistMemo) >= anyListenFileArtistMemoMax {
		clear(anyListenFileArtistMemo)
	}
	anyListenFileArtistMemo[path] = v
	anyListenFileArtistMu.Unlock()
	return v
}

// anyListenQueueSQL:队列整份按 position 排,每行带上列表里同一条(解析后的歌名歌手)和 play_info。队列空时没有行(也就没有可推的下一首)。
const anyListenQueueSQL = `SELECT q.item_id, q.played, q.play_later, q.id, q.name, q.singer, q.interval, q.is_local, q.meta, ` +
	`l.name AS list_name, l.singer AS list_singer, l.interval AS list_interval, l.meta AS list_meta, ` +
	`(SELECT field_value FROM metadata WHERE field_name = 'play_info') AS play_info ` +
	`FROM play_list_music_info q LEFT JOIN my_list_music_info l ON l.id = q.id AND l.list_id = q.list_id ORDER BY q.position`

// anyListenReadQueue 读队列和 play_info。读不动、队列空为 ok=false。
func anyListenReadQueue(ctx context.Context) ([]anyListenQueueRow, anyListenPlayInfo, bool) {
	info := anyListenPlayInfo{Index: -1}
	var rows []anyListenQueueRow
	if err := anyListenSQL(ctx, anyListenQueueSQL, &rows); err != nil || len(rows) == 0 {
		return nil, info, false
	}
	if rows[0].PlayInfo != "" && json.Unmarshal([]byte(rows[0].PlayInfo), &info) != nil {
		info = anyListenPlayInfo{Index: -1}
	}
	for i := range rows {
		rows[i] = rows[i].withParsedListInfo()
	}
	return rows, info, true
}

// anyListenCurrentIndex 在队列里认出此刻在放的这首:play_info 的 index 当提示,按歌名、歌手比(queueCurrentIndex)。
// 这样认不出、两边有一边歌手空着时只比歌名:它解析不出单个歌手,App 按文件标签补上了会话里的歌手
// (AnyListenPlayerInfo.fileArtist);WebDAV 这类远程来源刚开播、它还没解析时会话报空歌手,列表那条却已解析出歌手。
// 只比歌名时同名的行要唯一,或者就是提示指的那一行(换歌后 play_info 约 0.5 秒才写盘,提示可能还指着上一首,队列里两条
// 同名不同歌手的不能挑前面那条)。规则同 App 的 AnyListenPlayerInfo.currentIndex。认不出为 -1。见 02 章决策 333。
func anyListenCurrentIndex(rows []anyListenQueueRow, info anyListenPlayInfo, artist, title string) int {
	m := newQueueCurrentMatcher(artist, title)
	if i := queueCurrentIndex(len(rows), info.Index, func(i int) queueMatch { return m.match(rows[i].Singer, rows[i].Name) }); i >= 0 {
		return i
	}
	if m.wantTitle == "" {
		return -1
	}
	titleOnly := func(i int) bool {
		blank := strings.TrimSpace(rows[i].Singer) == "" || strings.TrimSpace(artist) == ""
		return blank && loosenEnrichKey(rows[i].Name) == m.wantTitle
	}
	if info.Index >= 0 && info.Index < len(rows) && titleOnly(info.Index) {
		return info.Index
	}
	found := -1
	for i := range rows {
		if !titleOnly(i) {
			continue
		}
		if found >= 0 {
			return -1
		}
		found = i
	}
	return found
}

// anyListenUpcomingFrom 是 pos 那一首之后它会放的几首,规则见文件头注。纯函数。
func anyListenUpcomingFrom(rows []anyListenQueueRow, pos int, lastTrackID string, method string, dislike lxMusicDislike, n int) []upcomingTrack {
	if pos < 0 || pos >= len(rows) || n <= 0 {
		return nil
	}
	ok := func(r anyListenQueueRow) bool { return strings.TrimSpace(r.Name) != "" }
	var res []upcomingTrack
	add := func(r anyListenQueueRow) bool {
		if ok(r) && len(res) < n {
			res = append(res, r.upcoming())
		}
		return len(res) < n
	}
	cur := rows[pos]
	var later, list []anyListenQueueRow
	curInList := -1
	for i, r := range rows {
		switch {
		case r.PlayLater == 1:
			if i != pos {
				later = append(later, r)
			}
		case i == pos || !dislike.matches(lxMusicTrack{Name: r.Name, Singer: r.Singer}):
			if i == pos {
				curInList = len(list)
			}
			list = append(list, r)
		}
	}
	if cur.PlayLater == 1 {
		// 稍后播放的排它后面的先放,再接回它前面的(它放完就删,前面的还在说明是被跳过去的)。
		var after, before []anyListenQueueRow
		for _, r := range later {
			if rowIndex(rows, r.ItemID) > pos {
				after = append(after, r)
			} else {
				before = append(before, r)
			}
		}
		later = append(after, before...)
	}
	for _, r := range later {
		if !add(r) {
			return res
		}
	}
	if len(list) == 0 {
		return res
	}
	// 列表从哪一首往后:正在放的是列表曲目就从它(它记的 lastTrackId 也是它,只是换歌后约 0.5 秒才写盘);在放稍后播放时
	// 从 lastTrackId 那一首。
	from := curInList
	if from < 0 && lastTrackID != "" {
		for i, r := range list {
			if r.ID == lastTrackID {
				from = i
				break
			}
		}
	}
	switch method {
	case "singleLoop", "none":
		return res
	case "random":
		// 它从还没放过的里随机挑,都放过了才从整个列表挑;挑哪首猜不到,按 shuffleCandidates 交一批。
		var pool, unplayed []anyListenQueueRow
		for i, r := range list {
			if i == curInList || !ok(r) {
				continue
			}
			pool = append(pool, r)
			if r.Played == 0 {
				unplayed = append(unplayed, r)
			}
		}
		if len(unplayed) > 0 {
			pool = unplayed
		}
		// 下标 0 占着「正在放的这首」的位置,shuffleCandidates 从它后面数起、不交它。整份交出去时每首都读得起标签,
		// 只挑一批时一轮最多读 queueShuffleBatch 个(见 shuffleCandidate)。
		tagReads := len(pool)
		if len(pool)+1 > queueShuffleWholeListMax {
			tagReads = queueShuffleBatch
		}
		at := func(i int) (upcomingTrack, bool) {
			if i == 0 {
				return upcomingTrack{}, false
			}
			return pool[i-1].shuffleCandidate(&tagReads)
		}
		return append(res, shuffleCandidates(len(pool)+1, 0, at)...)
	}
	for k := 1; k <= len(list); k++ {
		i := from + k
		if i >= len(list) {
			if method == "list" {
				break
			}
			i %= len(list)
		}
		if i == curInList && cur.PlayLater != 1 {
			break
		}
		if !add(list[i]) {
			break
		}
	}
	return res
}

func rowIndex(rows []anyListenQueueRow, itemID string) int {
	for i, r := range rows {
		if r.ItemID == itemID {
			return i
		}
	}
	return -1
}

// anyListenConfigPathOverride 让单测把 config.json 指到临时文件。空 = 数据目录里那份。
var anyListenConfigPathOverride string

func anyListenConfigPath() string {
	if anyListenConfigPathOverride != "" {
		return anyListenConfigPathOverride
	}
	dir := anyListenDataDir()
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, "config.json")
}

// anyListenPlayMethod:播放顺序设置,读不到当列表循环(它的默认值)。
func anyListenPlayMethod() string {
	path := anyListenConfigPath()
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return "listLoop"
	}
	var c struct {
		Setting map[string]any `json:"setting"`
	}
	if json.Unmarshal(raw, &c) == nil {
		if m, ok := c.Setting["player.togglePlayMethod"].(string); ok && m != "" {
			return m
		}
	}
	return "listLoop"
}

// anyListenReadDislike 读「不喜欢」规则;没有这张表、读不动当没有。
func anyListenReadDislike(ctx context.Context) lxMusicDislike {
	var rows []struct {
		Content string `json:"content"`
	}
	if err := anyListenSQL(ctx, `SELECT content FROM dislike_list`, &rows); err != nil {
		return lxMusicParseDislike(nil)
	}
	contents := make([]string, 0, len(rows))
	for _, r := range rows {
		contents = append(contents, r.Content)
	}
	return lxMusicParseDislike(contents)
}

// anyListenUpcoming 是 any-listen 接下来会放的几首。队列读不到、当前这首不在队列里为 ok=false(退回同专辑预取);
// 认出来了、后面没有可放的(单曲循环、none、列表放到底)为 ok=true、零首。
func anyListenUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	rows, info, ok := anyListenReadQueue(ctx)
	if !ok {
		return nil, false
	}
	pos := anyListenCurrentIndex(rows, info, artist, title)
	if pos < 0 {
		log.Printf("any-listen upcoming: %s - %s is not in its queue (%d entries), falling back to album prefetch", artist, title, len(rows))
		return nil, false
	}
	last := ""
	if info.LastTrackID != nil {
		last = *info.LastTrackID
	}
	return anyListenUpcomingFrom(rows, pos, last, anyListenPlayMethod(), anyListenReadDislike(ctx), n), true
}

// anyListenQueueStamp:库的改写标记(WAL 和主文件的修改时间、大小)。用户放到一半往「稍后播放」里加歌、改列表时它变,
// upcoming.go 据此重读一次接下来那几首。
func anyListenQueueStamp() string {
	db := anyListenDBPath()
	if db == "" {
		return ""
	}
	var b strings.Builder
	for _, p := range []string{db, db + "-wal"} {
		if st, err := os.Stat(p); err == nil {
			fmt.Fprintf(&b, "%d/%d;", st.ModTime().UnixNano(), st.Size())
		}
	}
	return b.String()
}

// anyListenLocalFileMemo:上一次查过的那首(歌手 + 歌名 + 整秒时长)、它的文件、队列里认没认出它(found)和那时库的改写标记
// (anyListenQueueStamp),同一首每拍都问,不每拍查库。队列里认出了的(本机文件,或在线曲目、文件为空)只在库改写过(换歌后 play_info 写盘)
// 时再查:同名同歌手同时长的本机版和在线版先后放时,后一首不能沿用前一首的结论;在线曲目放完一整首也不反复查库。
// 没认出的(读库失败、队列里找不到)过 anyListenLocalFileRetry 再查一次:换歌后 play_info 约 0.5 秒才写盘,开播那一拍可能还指着上一首。
// 见 02 章决策 346。
var (
	anyListenLocalFileMu   sync.Mutex
	anyListenLocalFileMemo struct {
		key, path, stamp string
		found            bool
		at               time.Time
	}
)

// anyListenLocalFileReads 真去读队列的次数(不算命中 anyListenLocalFileMemo 的),单测据此核对在线曲目不反复查库。
var anyListenLocalFileReads atomic.Int64

const anyListenLocalFileRetry = 5 * time.Second

// anyListenLocalFilePath:any-listen 正在放的这首是本机文件时它的路径(anyListenQueueRow.localFilePath),否则 ""。
// 它不让系统开着文件(音频经内嵌网页按 file:// 分段读,读完就关),按开着的文件认不出,所以读它队列里这一条。
func anyListenLocalFilePath(artist, title string, durationSecs float64) string {
	key := artist + "\x00" + title + "\x00" + strconv.Itoa(int(math.Round(durationSecs)))
	now := time.Now()
	stamp := anyListenQueueStamp()
	anyListenLocalFileMu.Lock()
	m := anyListenLocalFileMemo
	anyListenLocalFileMu.Unlock()
	if m.key == key && ((m.found && m.stamp == stamp) || (!m.found && now.Sub(m.at) < anyListenLocalFileRetry)) {
		return m.path
	}
	anyListenLocalFileReads.Add(1)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	path, found := "", false
	if rows, info, ok := anyListenReadQueue(ctx); ok {
		if pos := anyListenCurrentIndex(rows, info, artist, title); pos >= 0 {
			path, found = rows[pos].localFilePath(), true
		}
	}
	if path != "" && path != m.path {
		log.Printf("any-listen: %s - %s plays the local file %s", artist, title, filepath.Base(path))
	}
	anyListenLocalFileMu.Lock()
	anyListenLocalFileMemo.key, anyListenLocalFileMemo.path, anyListenLocalFileMemo.stamp = key, path, stamp
	anyListenLocalFileMemo.found, anyListenLocalFileMemo.at = found, now
	anyListenLocalFileMu.Unlock()
	return path
}
