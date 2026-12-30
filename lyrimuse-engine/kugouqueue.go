package main

import (
	"bytes"
	"context"
	"encoding/json"
	"hash/fnv"
	"log"
	neturl "net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 酷狗的**当前**播放队列:userCurrentPlayList.plist。
//
// ## 为什么换到这份文件
//
// 酷狗 3.3.2 起队列改存在这份 plist 里、换歌那一刻重写(署名修正那边先查实的,见 kugoulyricartist.go
// 与 docs/features/02 章),播普通歌单时**不再写** currentPlayList.sqlite —— 那份库里只剩升级前的旧歌单
// (实测记录见第 09 章决策 67)。播「首页 → 推荐」这类推荐流时反过来:这份 plist 被清成两个空列表,
// 队列写在那份库里(见 kugouUpcomingPath)。20.x 的客户端不论放什么都把队列写在那份库里,这份 plist 不带
// userPlayList(见 kugouPlistWithoutQueue)。带队列时结构是:
//
//	userPlayList[0]  队列本身,按列表顺序的一组曲目字典
//	userPlayList[1]  当前这首(一个曲目字典)
//	userPlayList[2]  当前这首在队列里的下标,**字符串**(实测 "16")
//
// 也就是说它**自带当前位置**,不用像 sqlite 那份一样靠歌名反查 —— 但仍然要核对那个位置上的
// 歌是不是此刻在播的这首(同 QQ 那条路:文件停在上一次播放是常态),对不上再在队列里找一遍
// (换歌和写文件之间有先后,poller 这一拍可能比酷狗写盘快)。
//
// ## 这份文件缺的两样,从哪补
//
//   - **专辑名**:条目里压根没有。专辑是 enrich key 的一部分、宽松比对也不忽略它,拿空专辑去
//     预解析,真播到时 key 对不上,等于白解析还多一条重复。用条目的 strFileHash 去客户端曲库
//     kugou3.sqlite 的 Allmusic 表查 albumname —— 实测那 50 首 hash 全部查得到,专辑名跟播放器
//     实际上报的 50/50 一致(其中 1 首两边都是空)。查不到的那首**跳过**,不拿空串去猜。
//   - **署名**:用 singerName,不用 musicName 前缀。实测 50 首里 49 首播放器报的(经署名修正后)
//     就是 singerName;多署名的歌播放器会先报完整串(「少司命、新乐尘符」)、修正后落到
//     singerName(「少司命」),key 最终用的是后者。旧 sqlite 那条路拼 singerInfo 全部署名,
//     对这种歌反而对不上。
//
// ## 播放模式
//
// KugouConfigPlist.plist 里有个 playMode,但**不可信**:实测随机播放一份推荐队列时它照样是 0(0 本来
// 是 09-22 按列表顺序播了一整天时看到的值),容器里其它偏好文件也找不到随机开关。所以顺序 / 随机
// 主要看换歌行为(queueorder.go),小队列干脆整份预取,见 kugouPickUpcoming。playMode 读得到且不是 0
// 时仍当作「不是列表顺序」,直接按随机处理。

// 单测把三份文件指到临时路径。空 = 用真实路径。
var (
	kugouQueuePlistOverride  string
	kugouConfigPlistOverride string
	kugouLibraryDBOverride   string
)

// kugouQueuePlistMaxBytes:plutil 输出的大小上限。实测 50 首 177KB,16MB 防的是"队列被塞到上万首 /
// 格式变了"时把内存吃光,同 qqUpcomingMaxBytes。
const kugouQueuePlistMaxBytes = 16 << 20

// kugouListOrderPlayMode 是 playMode 里「按列表顺序」的那个值。随机时它也可能是这个值,见文件头注。
const kugouListOrderPlayMode = 0

func kugouContainerPath(rel string) string {
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.mac.Music/Data", rel))
}

func kugouQueuePlistPath() string {
	if kugouQueuePlistOverride != "" {
		return kugouQueuePlistOverride
	}
	return kugouContainerPath("Library/Preferences/userCurrentPlayList.plist")
}

func kugouConfigPlistPath() string {
	if kugouConfigPlistOverride != "" {
		return kugouConfigPlistOverride
	}
	return kugouContainerPath("Library/Preferences/KugouConfigPlist.plist")
}

// kugouLibraryDBPath 是客户端曲库(Allmusic 表按 musichash 存着专辑名、mixId)。现在的客户端放在
// `Library/Application Support/com.kugou.mac.Music/`,较早的版本放在 `Documents/`(18 章决策 69):两处都看,只有一份在就用它,
// 两份都在用改得晚的那份;都不在(或读不了)时返回新位置,让读的那一步把不存在 / 被拒报出来。
func kugouLibraryDBPath() string {
	if kugouLibraryDBOverride != "" {
		return kugouLibraryDBOverride
	}
	current := kugouContainerPath("Library/Application Support/com.kugou.mac.Music/kugou3.sqlite")
	legacy := kugouContainerPath("Documents/kugou3.sqlite")
	cst, cerr := os.Stat(current)
	lst, lerr := os.Stat(legacy)
	if lerr == nil && (cerr != nil || lst.ModTime().After(cst.ModTime())) {
		return legacy
	}
	return current
}

// kugouQueueSong 是队列里一首歌用得上的那几个字段。
type kugouQueueSong struct {
	musicName  string // "歌手 - 歌名"
	singerName string
	hash       string // strFileHash
	seconds    float64
}

func kugouQueueSongFrom(v any) (kugouQueueSong, bool) {
	m, ok := v.(map[string]any)
	if !ok {
		return kugouQueueSong{}, false
	}
	song := kugouQueueSong{}
	song.musicName, _ = m["musicName"].(string)
	song.singerName, _ = m["singerName"].(string)
	song.hash, _ = m["strFileHash"].(string)
	switch d := m["musicTime"].(type) {
	case float64:
		song.seconds = d // musicTime 本来就是秒(实测 201.0)
	case int64:
		song.seconds = float64(d)
	}
	return song, song.musicName != ""
}

// artistAndTitle:署名优先 singerName,空的时候退回 musicName 前缀那一半(理由见文件头注)。
func (s kugouQueueSong) artistAndTitle() (artist, title string) {
	prefix, title := kugouUpcomingSplit(s.musicName)
	if s.singerName != "" {
		return s.singerName, title
	}
	return prefix, title
}

// currentMatch:这首跟此刻在播的那首对得上几分(见 queueCurrentMatcher)。singerName 和 musicName 前缀两种署名都认 —— 播放器在
// 署名修正生效前后分别报这两种(见文件头注)。
func (s kugouQueueSong) currentMatch(m queueCurrentMatcher) queueMatch {
	prefix, t := kugouUpcomingSplit(s.musicName)
	best := queueNoMatch
	for _, a := range []string{s.singerName, prefix} {
		if a != "" {
			best = max(best, m.match(a, t))
		}
	}
	return best
}

// kugouLoadQueue 读 userCurrentPlayList.plist,返回队列与当前这首的位置(-1 = 当前这首不在队列里)。
//
// handled=false 只表示「这份文件读不到」(没有 / 解不开 / 结构不认识);读到了就一律 handled=true。
func kugouLoadQueue(artist, title string) (list []kugouQueueSong, pos int, handled bool) {
	path := kugouQueuePlistPath()
	if path == "" {
		return nil, -1, false
	}
	if _, err := os.Stat(path); err != nil {
		noteLocalCacheDenied("kugou", path, err)
		return nil, -1, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	// 文件现在就是 XML,但 plist 随时可能被客户端存成二进制;统一过一遍 plutil,同 QQ 那条路。
	out, err := spawn.CommandContext(ctx, "/usr/bin/plutil", "-convert", "xml1", "-o", "-", path).Output()
	if err != nil {
		noteLocalCacheReadFailure("kugou", path)
		return nil, -1, false
	}
	noteLocalCacheReadable("kugou")
	if len(out) > kugouQueuePlistMaxBytes {
		return nil, -1, false
	}
	root, err := parsePlistXML(out)
	if err != nil {
		noteParserUnrecognized("kugou-play-list", err.Error())
		return nil, -1, false
	}
	top, _ := root.(map[string]any)
	parts, _ := top["userPlayList"].([]any)
	if len(parts) == 0 {
		if kugouPlistWithoutQueue(top) {
			noteParserRecognized("kugou-play-list")
			return nil, -1, false
		}
		noteParserUnrecognized("kugou-play-list", "userPlayList missing")
		return nil, -1, false
	}
	rawList, isList := parts[0].([]any)
	if !isList {
		noteParserUnrecognized("kugou-play-list", "userPlayList[0] is not a list")
		return nil, -1, false
	}
	noteParserRecognized("kugou-play-list")
	// 结构认出来了,从这里往下都是 handled=true。
	list = make([]kugouQueueSong, 0, len(rawList))
	for _, v := range rawList {
		song, _ := kugouQueueSongFrom(v) // 解不开的占个空位,保住下标跟 userPlayList[2] 对齐
		list = append(list, song)
	}

	// [2] 是客户端记的当前下标;它没跟上这次切歌、或者格式里没有这一项时,在整份队列里找。
	hint := -1
	if len(parts) > 2 {
		if idx, ok := kugouQueueIndex(parts[2]); ok {
			hint = idx
		}
	}
	m := newQueueCurrentMatcher(artist, title)
	pos = queueCurrentIndex(len(list), hint, func(i int) queueMatch { return list[i].currentMatch(m) })
	return list, pos, true
}

// kugouPlistKeysWithoutQueue:队列不在这份 plist 里时它带的键,3.3.2 放推荐流、20.x 停着和放着歌单时实测到的
// 全部(currentPlayListRandomState 是同结构的 iPad 版那份里见到的)。
var kugouPlistKeysWithoutQueue = map[string]bool{
	"userLastNormalPlayList": true, "userPreNormalPlayList": true, "belongSongsOfUserPlayList": true,
	"recSongsOfUserPlayList": true, "playListSongFromModuleInfo": true, "currentPlayListRandomState": true,
	"kPlayListSaveTime": true, "kPlayListSaveFromPage": true,
}

// kugouPlistWithoutQueue:这份 plist 是「队列写在 currentPlayList.sqlite 里」的已知形态,不是客户端换了写法。要同时满足:
// 「上次的普通歌单」那两个键都在、都是空列表,其余的键都在上面这张表里(userPlayList 不在,带着它就不算)。多出没见过的键时
// 照旧当认不出,队列可能就挪到了那个键下。见 09 章决策 546。
func kugouPlistWithoutQueue(top map[string]any) bool {
	for _, k := range []string{"userLastNormalPlayList", "userPreNormalPlayList"} {
		if list, isList := top[k].([]any); !isList || len(list) > 0 {
			return false
		}
	}
	for k := range top {
		if !kugouPlistKeysWithoutQueue[k] {
			return false
		}
	}
	return true
}

// kugouUpcomingFromPlist 从 userCurrentPlayList.plist 取接下来会播的几首。
//
// handled 的含义同 kugouLoadQueue;读到了文件时 ok 才说明取没取到(理由见 kugouUpcoming)。
func kugouUpcomingFromPlist(artist, title string, n int) (res []upcomingTrack, ok, handled bool) {
	list, pos, handled := kugouLoadQueue(artist, title)
	if !handled {
		return nil, false, false
	}
	if pos < 0 {
		return nil, false, true // 当前这首不在当前队列里
	}
	// 整份一次查完:随机时候选可能是队列里任何一首。一条 IN 查询,几千首也是毫秒级。
	albums := kugouAlbumsByHash(list)
	tracks := make([]upcomingTrack, len(list))
	for i, song := range list {
		a, t := song.artistAndTitle()
		album, found := albums[strings.ToUpper(song.hash)]
		if t == "" || song.hash == "" || !found {
			continue // 专辑名拿不到就不预解析这首(理由见文件头注),留个空位保住下标
		}
		tracks[i] = upcomingTrack{artist: a, title: t, album: album, duration: song.seconds}
	}
	res, ok = kugouPickUpcoming("plist", tracks, pos, n)
	return res, ok, true
}

var (
	kugouPlayOrderMu   sync.Mutex
	kugouPlayOrderLast queueOrder
)

// kugouPickUpcoming 从整份队列里挑要预解析的那几首(两份队列来源共用)。tracks 与队列下标对齐,
// title 为空的是拿不全、要跳过的那首。
//
//   - 队列不超过 queueShuffleWholeListMax 首:不管顺序还是随机,整份交出去(从当前往后、到末尾接回开头,
//     顺序播放下紧接着的那几首排在最前)。实测「酷狗首页 → 推荐」给的就是一份 15 首的固定队列,
//     随机时从第 0 首直接跳到第 14 首,按列表往后取 5 首一首都没播到;整份解析也只花一次(缓存永久保留)。
//   - 更大的队列:从换歌行为推断随机(queueOrder),随机时每换一首补 queueShuffleBatch 首没解析过的,
//     顺序时照旧往后取 n 首。playMode 读得到且不是列表顺序时直接按随机处理。
//
// 队列里除了当前这首再没有能预解析的歌时返回 ok=false,退回同专辑预取;有歌但都解析过了是 ok=true。
func kugouPickUpcoming(source string, tracks []upcomingTrack, pos, n int) ([]upcomingTrack, bool) {
	at := func(i int) (upcomingTrack, bool) { return tracks[i], tracks[i].title != "" }
	others := 0
	for i := range tracks {
		if _, ok := at(i); ok && i != pos {
			others++
		}
	}
	if others == 0 {
		return nil, false
	}

	kugouPlayOrderMu.Lock()
	prevPos := kugouPlayOrderLast.pos
	shuffled, flipped := kugouPlayOrderLast.observe(kugouQueueID(source, tracks), pos)
	kugouPlayOrderMu.Unlock()
	if flipped {
		log.Printf("kugou upcoming: moved from position %d to %d in the queue, treating playback as shuffled", prevPos, pos)
	}
	if mode, known := kugouPlayMode(source); known && mode != kugouListOrderPlayMode {
		shuffled = true
	}

	if shuffled || len(tracks) <= queueShuffleWholeListMax {
		return shuffleCandidates(len(tracks), pos, at), true
	}
	res := make([]upcomingTrack, 0, n)
	for i := pos + 1; i < len(tracks) && len(res) < n; i++ {
		if t, ok := at(i); ok {
			res = append(res, t)
		}
	}
	return res, len(res) > 0
}

// kugouQueueID 是一份队列的身份:来源 + 全部曲目的摘要。不用文件 mtime —— 推荐流那份库每换一首就重写一次,
// 内容不变,按 mtime 算会让顺序 / 随机的证据每首都被清空。
func kugouQueueID(source string, tracks []upcomingTrack) string {
	h := fnv.New64a()
	h.Write([]byte(source))
	for _, t := range tracks {
		h.Write([]byte{0})
		h.Write([]byte(t.artist + "|" + t.title))
	}
	return strconv.FormatUint(h.Sum64(), 16) + "/" + strconv.Itoa(len(tracks))
}

// kugouQueueIndex 解 userPlayList[2]。实测是字符串 "16";整数也认,防客户端哪天改了存法。
func kugouQueueIndex(v any) (int, bool) {
	switch x := v.(type) {
	case string:
		n, err := strconv.Atoi(strings.TrimSpace(x))
		return n, err == nil && n >= 0
	case int64:
		return int(x), x >= 0
	}
	return 0, false
}

// kugouPlayMode 读 KugouConfigPlist.plist 的 playMode:概念版的队列(source "lite")读它自己容器里那份,别的读 Mac 版的。
// known=false 表示读不到。
func kugouPlayMode(source string) (mode int64, known bool) {
	path := kugouConfigPlistPath()
	if source == "lite" {
		path = kugouLiteConfigPlistPath()
	}
	if path == "" {
		return 0, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	out, err := spawn.CommandContext(ctx, "/usr/bin/plutil", "-extract", "playMode", "raw", "-o", "-", path).Output()
	if err != nil {
		return 0, false
	}
	n, err := strconv.ParseInt(strings.TrimSpace(string(out)), 10, 64)
	if err != nil {
		return 0, false
	}
	return n, true
}

// kugouAlbumsByHash 按 strFileHash 去客户端曲库查专辑名,返回 大写 hash → 专辑名。
//
// 查得到但专辑列是 NULL 的,映射成空串 —— 那是"这首歌确实没有专辑",跟"曲库里没这首"(不在
// 返回值里)是两回事,前者照样预解析。库读不到就返回空表,调用方会把这几首全部跳过。
func kugouAlbumsByHash(songs []kugouQueueSong) map[string]string {
	quoted := make([]string, 0, len(songs))
	for _, s := range songs {
		h := strings.ToUpper(s.hash)
		if !isHexString(h) {
			continue // hash 要拼进 SQL,只放行十六进制串
		}
		quoted = append(quoted, "'"+h+"'")
	}
	if len(quoted) == 0 {
		return nil
	}
	var rows []struct {
		Hash  string `json:"h"`
		Album string `json:"a"`
	}
	if !kugouLibraryQuery("SELECT upper(musichash) AS h, ifnull(albumname, '') AS a FROM Allmusic WHERE upper(musichash) IN ("+
		strings.Join(quoted, ",")+")", &rows) {
		return nil
	}
	albums := make(map[string]string, len(rows))
	for _, r := range rows {
		albums[r.Hash] = r.Album
	}
	return albums
}

// kugouLibraryQuery 只读跑一条查客户端曲库(kugou3.sqlite)的 SQL,把 sqlite3 -json 的结果解进 dst;读不了、一行都没有、解不开
// 都返回 false。mode=ro 的理由同 kugouUpcomingFromSQLite:只读快照撞上客户端写锁就直接失败、fail-soft。
func kugouLibraryQuery(query string, dst any) bool {
	path := kugouLibraryDBPath()
	if path == "" {
		return false
	}
	if _, err := os.Stat(path); err != nil {
		noteLocalCacheDenied("kugou", path, err)
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	uri := (&neturl.URL{Scheme: "file", Path: path, RawQuery: "mode=ro"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, query).Output()
	if err != nil {
		noteLocalCacheReadFailure("kugou", path)
		if sqliteSchemaMismatch(err) {
			noteParserUnrecognized("kugou-local-queue", sqliteErrorDetail(err))
		}
		return false
	}
	noteLocalCacheReadable("kugou")
	trimmed := bytes.TrimSpace(out)
	if len(trimmed) == 0 {
		return false // 零行时 sqlite3 -json 输出空串,不是 "[]"
	}
	return json.Unmarshal(trimmed, dst) == nil
}

// kugouLibraryRow:客户端曲库里一首歌的歌曲 id(mixId,文本)、专辑 id(albumId,整数)与时长(秒),id 原样收下再取数字。
type kugouLibraryRow struct {
	Name   string          `json:"n"`
	Singer string          `json:"s"`
	Time   float64         `json:"t"`
	Mix    json.RawMessage `json:"m"`
	Album  json.RawMessage `json:"a"`
}

// kugouPlayingSong:酷狗此刻在放的这首(「此刻在播」那份 plist 里当前曲目的 strFileHash)在客户端曲库里的歌曲 id(mixId)与
// 专辑 id(18 章决策 69)。plist 记的要跟播放器报的是同一首(歌名一致、署名对得上),两边时长都知道时要对得上;认不出、曲库里
// 没有这个 hash 返回空串。曲库的专辑 id 一律是 -1(本机曲库不记专辑),这时按这个文件的 hash 问酷狗它属于哪张专辑
// (kugouPlayingAlbumID:只读已问到的结论,没有就交给后台去问),专辑简介、专辑页用它(05 章决策 93)。要起 plutil、
// sqlite3 子进程,调用方不能持着 enrichMu。
func kugouPlayingSong(artist, title string, durationSecs float64) (mixID, albumID string) {
	mixID, albumID, _ = kugouPlayingSongInfo(artist, title, durationSecs)
	return mixID, albumID
}

// kugouPlayingSongInfo:同 kugouPlayingSong,另带这一首是不是听书里的有声内容(spoken):sqlite 那份队列里它的条目类是
// kugouSoundReadClass。plist 那份队列只装歌,从它认出来的一律不是。见 02 章决策 195。
func kugouPlayingSongInfo(artist, title string, durationSecs float64) (mixID, albumID string, spoken bool) {
	mixID, albumID, spoken, _ = kugouPlayingSongIDs(artist, title, durationSecs)
	return mixID, albumID, spoken
}

// kugouPlayingSongIDs:同 kugouPlayingSongInfo,另带专辑 id 是否还在后台问(albumPending)。
func kugouPlayingSongIDs(artist, title string, durationSecs float64) (mixID, albumID string, spoken, albumPending bool) {
	if mixID, albumID, pending, ok := kugouPlayingSongFromPlist(artist, title, durationSecs); ok {
		return mixID, albumID, false, pending
	}
	// 推荐流、听书:plist 被清空,当前这首在 sqlite 那份队列里,条目自带歌曲 id 和专辑 id(payAlbumID)。见 05 章决策 93。
	if s, ok := kugouPlayingQueueSong(artist, title, durationSecs); ok {
		return rawDigitsID(s.Mix), rawDigitsID(s.Album), s.Class == kugouSoundReadClass, false
	}
	if mixID, albumID, ok := kugouLitePlayingSong(artist, title, durationSecs); ok {
		return mixID, albumID, false, false
	}
	return "", "", false, false
}

// kugouSoundReadClass:酷狗队列里听书(有声书、相声、评书等)条目的类名。歌是 CollectSongEntity、SinglesRecSongInfo、
// LocalMusicSongInfo 等,听书页里的电台轻音乐是 KGHotRadioAduioInfo,都不是它。
const kugouSoundReadClass = "KGSoundReadInfo"

// kugouPlayingSongFromPlist:「此刻在播」那份 plist 里当前曲目是这首、曲库里查得到它的 hash 时的歌曲 id 与专辑 id;
// 否则 ok 为 false。albumPending:专辑 id 还在后台问。
func kugouPlayingSongFromPlist(artist, title string, durationSecs float64) (mixID, albumID string, albumPending, ok bool) {
	path := kugouNowPlayingPath()
	if path == "" {
		return "", "", false, false
	}
	t, read := kugouReadNowPlaying(path)
	h := strings.ToUpper(strings.TrimSpace(t.hash))
	if !read || !isHexString(h) || normLoose(t.title) != normLoose(title) || !kugouCreditMatches(t.credit, t.artist, artist) {
		return "", "", false, false
	}
	var rows []kugouLibraryRow
	if !kugouLibraryQuery("SELECT ifnull(musictime, 0) AS t, mixId AS m, albumId AS a FROM Allmusic WHERE upper(musichash) = '"+h+"' LIMIT 1", &rows) ||
		len(rows) == 0 || (rows[0].Time > 0 && durationSecs > 0 && !sourceDurationFits(durationSecs, rows[0].Time)) {
		return "", "", false, false
	}
	mixID, albumID = rawDigitsID(rows[0].Mix), rawDigitsID(rows[0].Album)
	if mixID != "" && albumID == "" {
		albumID, albumPending = kugouPlayingAlbumID(h)
	}
	return mixID, albumID, albumPending, true
}

// kugouQueueSongSQL:sqlite 那份队列里每首认当前这首要用的字段,以及它自带的歌曲 id、专辑 id、专辑图、条目类名。
const kugouQueueSongSQL = `SELECT
  json_extract(cast(songInfo as text),'$.musicName') AS n,
  json_extract(cast(songInfo as text),'$.showName') AS sn,
  json_extract(cast(songInfo as text),'$.musicTime') AS d,
  json_extract(cast(songInfo as text),'$.mixId') AS m,
  json_extract(cast(songInfo as text),'$.payAlbumID') AS a,
  json_extract(cast(songInfo as text),'$.albumImgUrl') AS c,
  json_extract(cast(songInfo as text),'$.classname') AS k
FROM CurrentSongList ORDER BY songIndex LIMIT 2000`

// kugouQueueSongRow 是 kugouQueueSongSQL 的一行。payAlbumID 就是酷狗的专辑 id(实测跟 getSongInfo 回的 albumid 一致)。
type kugouQueueSongRow struct {
	Name     string          `json:"n"`
	ShowName string          `json:"sn"`
	Dur      float64         `json:"d"`
	Mix      json.RawMessage `json:"m"`
	Album    json.RawMessage `json:"a"`
	Cover    string          `json:"c"`
	Class    string          `json:"k"`
}

// kugouPlayingQueueSong:sqlite 那份队列(推荐流时酷狗写在这里)里正在放的这首:歌名(showName,没有时 musicName 的后半)一致、
// 署名对得上、两边时长都知道时对得上。不止一条时取第一条(同一首在队列里出现两次,id 是同一套)。读不了、没有为 false。
//
// 先看 Mac 版那份,再看 iPad 版的(kugouIPadQueuePath)。
func kugouPlayingQueueSong(artist, title string, durationSecs float64) (kugouQueueSongRow, bool) {
	if s, ok := kugouQueueSongIn(kugouUpcomingPath(), kugouQueueSongSQL, artist, title, durationSecs); ok {
		return s, true
	}
	return kugouQueueSongIn(kugouIPadQueuePath(), kugouIPadQueueSQL(kugouQueueSongSQL), artist, title, durationSecs)
}

// kugouQueueSongIn:按 query 读一份队列库,找正在放的这首,判据见 kugouPlayingQueueSong。
func kugouQueueSongIn(path, query, artist, title string, durationSecs float64) (kugouQueueSongRow, bool) {
	if path == "" {
		return kugouQueueSongRow{}, false
	}
	if _, err := os.Stat(path); err != nil {
		return kugouQueueSongRow{}, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	uri := (&neturl.URL{Scheme: "file", Path: path, RawQuery: "mode=ro"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, query).Output()
	if err != nil {
		return kugouQueueSongRow{}, false
	}
	var rows []kugouQueueSongRow
	if trimmed := bytes.TrimSpace(out); len(trimmed) == 0 || json.Unmarshal(trimmed, &rows) != nil {
		return kugouQueueSongRow{}, false
	}
	for _, r := range rows {
		credit, t := kugouUpcomingSplit(r.Name)
		if r.ShowName != "" {
			t = r.ShowName
		}
		if normLoose(t) != normLoose(title) || !kugouCreditMatches(credit, credit, artist) {
			continue
		}
		if r.Dur > 0 && durationSecs > 0 && !sourceDurationFits(durationSecs, r.Dur) {
			continue
		}
		return r, true
	}
	return kugouQueueSongRow{}, false
}

// kugouCoverURL:酷狗记的专辑图地址(`http://imge.kugou.com/stdmusic/{size}/…`)填上 800 档、换成 https(实测同一路径
// https 下 150~1000 档都给图)。别的图床、没有尺寸占位的不给。
func kugouCoverURL(raw string) string {
	u, err := neturl.Parse(strings.TrimSpace(raw))
	if err != nil || u.Host != "imge.kugou.com" || !strings.Contains(u.Path, "/{size}/") {
		return ""
	}
	u.Scheme = "https"
	u.Path = strings.Replace(u.Path, "/{size}/", "/800/", 1)
	u.RawPath = ""
	return u.String()
}

// kugouPlayingCoverURL:酷狗正在放的这首在它本机数据里记的专辑图(推荐流时 sqlite 那份队列里的 albumImgUrl)。没有为 ""。
func kugouPlayingCoverURL(artist, title string, durationSecs float64) string {
	s, ok := kugouPlayingQueueSong(artist, title, durationSecs)
	if !ok {
		return ""
	}
	return kugouCoverURL(s.Cover)
}

// kugouCreditMatches:播放器报的署名是不是酷狗记的这首的歌手(singerName),或者在它的全署名(musicName 的「歌手 - 」那一半)里。
func kugouCreditMatches(credit, singer, artist string) bool {
	a := normLoose(artist)
	return a != "" && (a == normLoose(singer) || a == normLoose(credit) || strings.Contains(normLoose(credit), a))
}

func isHexString(s string) bool {
	if s == "" {
		return false
	}
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'A' && r <= 'F' || r >= 'a' && r <= 'f') {
			return false
		}
	}
	return true
}

// ---- 同专辑兜底:问酷狗自己的专辑曲目表 ----

var (
	kugouAlbumMu      sync.Mutex
	kugouAlbumIDCache = map[string]string{}       // 大写 hash → 专辑 id
	kugouAlbumCache   = map[string][]albumTrack{} // 专辑 id → 曲目表
	// 正在放的这首交给后台问专辑 id:在问的 hash、上次没问成的时刻。
	kugouAlbumIDAsking   = map[string]bool{}
	kugouAlbumIDFailedAt = map[string]time.Time{}
)

// kugouAlbumIDRetryAfter:正在放的这首没问成专辑 id 后,隔多久才再交给后台问。
const kugouAlbumIDRetryAfter = 3 * time.Minute

// kugouAlbumIDGo 起后台查询的那一步,测试换成同步执行。
var kugouAlbumIDGo = func(f func()) { go f() }

// kugouPlayingAlbumID:正在放的这首(大写文件 hash)的专辑 id。在轮询主循环上调,不联网:只读已问到的结论;没有结论时
// 交给后台去问(同一个 hash 同时只问一份,没问成的 kugouAlbumIDRetryAfter 内不再问),pending 为 true;问完丢掉
// playerCatalogMemo 里还在等专辑 id 的那几条,下一拍重读就用上。没问成、还没到重试时候的也报 pending:playerCatalogMemo
// 按 pending 只记一小会儿,到点才会再交给后台问;报成「没有」会按命中记满 playerCatalogHitTTL。见 18 章决策 85。
func kugouPlayingAlbumID(hash string) (id string, pending bool) {
	kugouAlbumMu.Lock()
	if id, ok := kugouAlbumIDCache[hash]; ok {
		kugouAlbumMu.Unlock()
		return id, false
	}
	if kugouAlbumIDAsking[hash] {
		kugouAlbumMu.Unlock()
		return "", true
	}
	if at, ok := kugouAlbumIDFailedAt[hash]; ok && time.Since(at) < kugouAlbumIDRetryAfter {
		kugouAlbumMu.Unlock()
		return "", true
	}
	kugouAlbumIDAsking[hash] = true
	kugouAlbumMu.Unlock()
	kugouAlbumIDGo(func() { askKugouPlayingAlbumID(hash) })
	kugouAlbumMu.Lock()
	defer kugouAlbumMu.Unlock()
	id, answered := kugouAlbumIDCache[hash]
	return id, !answered && kugouAlbumIDAsking[hash]
}

// askKugouPlayingAlbumID 是 kugouPlayingAlbumID 交给后台的那一问。为正在放的这首问,按前台发:后台请求要给存量导入、
// 预取让路,常排不上。
func askKugouPlayingAlbumID(hash string) {
	ctx, cancel := withCancelAfter(context.Background(), 10*time.Second)
	defer cancel()
	_, answered := kugouAlbumIDByHashOK(ctx, hash)
	kugouAlbumMu.Lock()
	delete(kugouAlbumIDAsking, hash)
	if answered {
		delete(kugouAlbumIDFailedAt, hash)
	} else {
		kugouAlbumIDFailedAt[hash] = time.Now()
	}
	kugouAlbumMu.Unlock()
	forgetPendingPlayerCatalogIDs()
}

// kugouAlbumTracks 是酷狗的同专辑兜底:在队列里找到当前这首,拿它的 strFileHash 问酷狗这首属于哪张专辑
// (getSongInfo 的 albumid),再取那张专辑的曲目表(album/song)。曲目表里的「歌手 - 歌名」是酷狗自己的
// 写法,跟队列里的 musicName 同一种格式、同一套拆法。队列里没有这首、没有 hash、接口失败都返回 ok=false,
// 由 albumTracks 退回网易云那条。
func kugouAlbumTracks(artist, title, album string) ([]albumTrack, bool) {
	list, pos, handled := kugouLoadQueue(artist, title)
	if !handled || pos < 0 {
		return nil, false
	}
	hash := strings.ToUpper(list[pos].hash)
	if !isHexString(hash) {
		return nil, false
	}
	ctx, cancel := withCancelAfter(withBackgroundOutbound(context.Background()), 10*time.Second)
	defer cancel()
	albumID := kugouAlbumIDByHash(ctx, hash)
	if albumID == "" {
		return nil, false
	}
	tracks := kugouAlbumSongList(ctx, albumID)
	if len(tracks) == 0 {
		return nil, false
	}
	log.Printf("album prefetch: %q from kugou album %s (%d tracks)", album, albumID, len(tracks))
	return tracks, true
}

// kugouAlbumIDByHash 按文件 hash 问这首属于哪张专辑。查不到返回 ""。问成了的结论按 hash 记住(没有专辑也记,不反复问);
// 没问成的不记,下次再问。
func kugouAlbumIDByHash(ctx context.Context, hash string) string {
	id, _ := kugouAlbumIDByHashOK(ctx, hash)
	return id
}

// kugouAlbumIDByHashOK:同 kugouAlbumIDByHash,另带是否问成了(answered 为 false 是没问成,不是没有专辑)。
func kugouAlbumIDByHashOK(ctx context.Context, hash string) (id string, answered bool) {
	kugouAlbumMu.Lock()
	if id, ok := kugouAlbumIDCache[hash]; ok {
		kugouAlbumMu.Unlock()
		return id, true
	}
	kugouAlbumMu.Unlock()
	var out struct {
		AlbumID json.Number `json:"albumid"`
	}
	u := "http://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash=" + neturl.QueryEscape(hash)
	if err := kugouGet(ctx, u, &out); err != nil {
		return "", false
	}
	id = out.AlbumID.String()
	if id == "0" {
		id = ""
	}
	kugouAlbumMu.Lock()
	kugouAlbumIDCache[hash] = id
	kugouAlbumMu.Unlock()
	return id, true
}

// kugouAlbumSongList 取一张专辑的曲目表。area_code=1 必须带:不带时接口返回 status=1 但列表为空(实测)。
func kugouAlbumSongList(ctx context.Context, albumID string) []albumTrack {
	kugouAlbumMu.Lock()
	if v, ok := kugouAlbumCache[albumID]; ok {
		kugouAlbumMu.Unlock()
		return v
	}
	kugouAlbumMu.Unlock()
	var out struct {
		Data struct {
			Info []struct {
				Filename string  `json:"filename"`
				Duration float64 `json:"duration"` // 秒
			} `json:"info"`
		} `json:"data"`
	}
	u := "http://mobilecdn.kugou.com/api/v3/album/song?area_code=1&page=1&pagesize=100&albumid=" + neturl.QueryEscape(albumID)
	if err := kugouGet(ctx, u, &out); err != nil {
		return nil
	}
	tracks := make([]albumTrack, 0, len(out.Data.Info))
	for _, it := range out.Data.Info {
		artist, title := kugouUpcomingSplit(it.Filename)
		if title == "" {
			continue
		}
		tracks = append(tracks, albumTrack{title: title, artist: artist, duration: it.Duration})
	}
	if len(tracks) > 0 {
		kugouAlbumMu.Lock()
		kugouAlbumCache[albumID] = tracks
		kugouAlbumMu.Unlock()
	}
	return tracks
}
