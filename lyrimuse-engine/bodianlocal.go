package main

import (
	"errors"
	"io/fs"
	"log"
	"math"
	neturl "net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

// 波点音乐(酷我旗下)的本机数据。官网那份不带沙盒,数据在 ~/Library/Caches/cn.wenyu.bodian.bodianPc 下,不用授权:
//   - database/songDB.db 的 hist_song:放过的歌,一行一首,json 列里有酷我的曲目 id、歌名、歌手、专辑、专辑图和整秒时长。换歌后几百
//     毫秒写进这一首,重放的那首删掉旧行、插到最后;系统会话从不报专辑和曲目 id,都从这里认。
//   - database/<账号 id>_self_collect_songlist.db:登录后「我喜欢的」那份列表,一行一首、按 ord 排(接下来放什么用,见 bodianqueue.go)。
//   - cache/lyric/<曲目 id>.lrc:客户端为这一首取的歌词(在放的和预加载的),正文是酷我 lrcx 那种 `<a,b>` 字级时间,按字符跟
//     bodianLyricKey 循环异或。解开后走酷我那几个转换函数,当酷我源的本机歌词用(kuwoOnDeviceLyric)。
//   - bdlog:运行日志,接下来放什么从这里认(bodianqueue.go)。
//
// 全程 fail-soft:没装、读不动、格式变了一律当没有,调用方照常走网络。见 09 章决策 532。

// 让单测把库、歌词目录、快照临时目录指到临时路径。空 = 用真实路径(快照是系统临时目录)。
var bodianDBOverride, bodianLyricDirOverride, bodianSnapshotRoot string

func bodianDBPath() string {
	if bodianDBOverride != "" {
		return bodianDBOverride
	}
	return homeSubdir("Library/Caches/" + bodianMusicBundleID + "/database/songDB.db")
}

func bodianLyricDir() string {
	if bodianLyricDirOverride != "" {
		return bodianLyricDirOverride
	}
	return homeSubdir("Library/Caches/" + bodianMusicBundleID + "/cache/lyric")
}

const (
	// bodianDBMaxBytes:库超过这个数不拷(实测几十 KB)。
	bodianDBMaxBytes = 64 << 20
	// bodianDurationSlackSecs:库里的整秒时长跟会话报的差出这个数就是另一版。
	bodianDurationSlackSecs = 2
	// bodianLyricIndexMax:按歌词头认歌时最多看最近写的这么多份。
	bodianLyricIndexMax = 500
	// bodianLyricRescanMin:两次重扫歌词目录的最小间隔(同 kuwoLocalRescanMin)。
	bodianLyricRescanMin = 2 * time.Second
	// bodianLyricKey:歌词文件按字符循环异或的密钥。
	bodianLyricKey = "BD1BYDH79nXZ"
)

// bodianSong 是放过的一首。
type bodianSong struct {
	ID           string  `json:"id"`
	Title        string  `json:"name"`
	Artist       string  `json:"artist"`
	Album        string  `json:"album"`
	AlbumID      string  `json:"albumId"`
	AlbumPic     string  `json:"albumPic"`
	DurationSecs float64 `json:"duration"`
}

// bodianSongColumns:两份库的 json 字段一样。
const bodianSongColumns = `SELECT CAST(id AS TEXT) AS id,
  CAST(ifnull(json_extract(json,'$.name'),'') AS TEXT) AS name,
  CAST(ifnull(json_extract(json,'$.artist'),'') AS TEXT) AS artist,
  CAST(ifnull(json_extract(json,'$.album'),'') AS TEXT) AS album,
  CAST(ifnull(json_extract(json,'$.albumId'),'') AS TEXT) AS albumId,
  CAST(ifnull(json_extract(json,'$.albumPic'),'') AS TEXT) AS albumPic,
  CAST(ifnull(json_extract(json,'$.duration'),0) AS REAL) AS duration
`

const (
	// bodianSongsSQL:放过的歌,最近的在前。
	bodianSongsSQL = bodianSongColumns + `FROM hist_song WHERE id IS NOT NULL AND json_valid(json) ORDER BY ord DESC LIMIT 2000;`
	// bodianLikedSQL:「我喜欢的」,按列表的先后。
	bodianLikedSQL = bodianSongColumns + `FROM songs_data WHERE id IS NOT NULL AND json_valid(json) ORDER BY ord LIMIT 2000;`
)

var errBodianDBUnusable = errors.New("bodian history database changed while copying or is larger than the copy limit")

type bodianSeenRows struct {
	stamp streetVoiceStamp
	songs []bodianSong
}

var (
	bodianMu   sync.Mutex
	bodianSeen = map[string]bodianSeenRows{}
)

// bodianSongs:放过的歌,最近的在前。没装、读不出时为 nil。
func bodianSongs() []bodianSong { return bodianRows(bodianDBPath(), bodianSongsSQL) }

// bodianLikedLists:本机存着的每份「我喜欢的」(文件名前面是账号 id)。
func bodianLikedLists() [][]bodianSong {
	paths, _ := filepath.Glob(filepath.Join(filepath.Dir(bodianDBPath()), "*_self_collect_songlist.db"))
	var lists [][]bodianSong
	for _, p := range paths {
		lists = append(lists, bodianRows(p, bodianLikedSQL))
	}
	return lists
}

// bodianRows 按 query 读 path 那份库;库没变时用上一次读到的。
func bodianRows(path, query string) []bodianSong {
	if path == "" {
		return nil
	}
	stamp, err := streetVoiceStampOf(path)
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			noteLocalCacheReadFailure("bodian_music", path)
		}
		return nil
	}
	bodianMu.Lock()
	defer bodianMu.Unlock()
	if seen, ok := bodianSeen[path]; ok && seen.stamp == stamp {
		return seen.songs
	}
	songs, err := bodianQuerySnapshot(path, query, stamp)
	if errors.Is(err, errBodianDBUnusable) {
		return nil
	}
	if err != nil {
		noteLocalCacheReadFailure("bodian_music", path)
	} else {
		noteLocalCacheReadable("bodian_music")
	}
	bodianSeen[path] = bodianSeenRows{stamp, songs}
	return songs
}

// bodianQuerySnapshot:把库(有 -wal 时连它)拷进临时目录查,查完删掉,不对客户端的库开连接。拷完库变了作废,下一拍再拷。
func bodianQuerySnapshot(path, query string, stamp streetVoiceStamp) ([]bodianSong, error) {
	if stamp.dbSize+stamp.walSize > bodianDBMaxBytes {
		return nil, errBodianDBUnusable
	}
	dir, err := os.MkdirTemp(bodianSnapshotRoot, "lyrimuse-bodian-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	copyPath := filepath.Join(dir, "songs.sqlite")
	if err := copyFileNoFollow(path, copyPath); err != nil {
		return nil, err
	}
	if stamp.walSize > 0 {
		if err := copyFileNoFollow(path+"-wal", copyPath+"-wal"); err != nil {
			return nil, err
		}
	}
	if after, err := streetVoiceStampOf(path); err != nil || after != stamp {
		return nil, errBodianDBUnusable
	}
	return streetVoiceQueryRows[bodianSong](copyPath, query, "bodian-songs")
}

// bodianPlayingSong:放过的歌里歌名、歌手都对得上、时长也对得上(两边都知道时)的最近一首。
func bodianPlayingSong(artist, title string, durationSecs float64) (bodianSong, bool) {
	if strings.TrimSpace(artist) == "" || strings.TrimSpace(title) == "" {
		return bodianSong{}, false
	}
	want := loosenEnrichKey(artist + "|" + title)
	for _, s := range bodianSongs() {
		if !playerSongIDOK(bodianMusicBundleID, s.ID) || loosenEnrichKey(s.Artist+"|"+s.Title) != want {
			continue
		}
		if durationSecs > 0 && s.DurationSecs > 0 && math.Abs(s.DurationSecs-durationSecs) > bodianDurationSlackSecs {
			continue
		}
		return s, true
	}
	return bodianSong{}, false
}

// bodianListedAlbum:波点在放的这一首在它本机库里登记的专辑名。不是波点、认不出这一首、占位专辑名都是空。
func bodianListedAlbum(bundleID, artist, title string, durationSecs float64) string {
	if bundleID != bodianMusicBundleID {
		return ""
	}
	s, _ := bodianPlayingSong(artist, title, durationSecs)
	return coverAlbumOrNone(strings.TrimSpace(s.Album))
}

// playerListedAlbum:播放器没报专辑时,它自己登记的那张:Kaset 按 videoId 判出来的,波点在放时按它本机库认的。
func playerListedAlbum(videoID, artist, title string, durationSecs float64) string {
	if album := kasetListedAlbumFor(videoID, durationSecs, artist, title); album != "" {
		return album
	}
	if playingPlayer() != playerBodian {
		return ""
	}
	return bodianListedAlbum(bodianMusicBundleID, artist, title, durationSecs)
}

// bodianAlbumPicPath 认专辑图地址里「尺寸/路径」那一段:…/star/albumcover/800/s4s82/91/1352131729.webp。
var bodianAlbumPicPath = regexp.MustCompile(`^/star/albumcover/[0-9]+/([0-9A-Za-z/_-]+)\.[A-Za-z]+$`)

// coverURL:这一首的专辑图原图(酷我图床同一路径的 jpg,kuwoCoverURL);没有专辑图、不是酷我图床的为 ""。
func (s bodianSong) coverURL() string {
	u, err := neturl.Parse(s.AlbumPic)
	if err != nil || !strings.HasSuffix(strings.ToLower(u.Hostname()), ".kuwo.cn") || albumIsPlaceholder(s.Album) {
		return ""
	}
	m := bodianAlbumPicPath.FindStringSubmatch(u.Path)
	if m == nil {
		return ""
	}
	return kuwoCoverURL("0/" + m[1] + ".jpg")
}

func bodianPlayingCoverURL(artist, title string, durationSecs float64) string {
	s, _ := bodianPlayingSong(artist, title, durationSecs)
	return s.coverURL()
}

type bodianLyricEntry struct {
	name  string
	mod   time.Time
	key   string // 歌词头里的歌手|歌名(loosenEnrichKey);头里缺一样的为空
	title string
	arts  string
}

var (
	bodianLyricMu      sync.Mutex
	bodianLyricSeenDir string
	bodianLyricDirMod  time.Time
	bodianLyricScanned time.Time
	bodianLyricIndex   map[string]bodianLyricEntry // 键是文件名
)

// bodianLyricByHeader:歌词头 [ti:] / [ar:] 跟 artist / title 对得上的最近一份。预加载的歌还没放、不在放过的歌里,只能这样认;头里
// 的字偶尔是错的(歌手写成影视剧名)或者空着,那几份认不出,照常走网络。
func bodianLyricByHeader(artist, title string) (bodianLyricEntry, bool) {
	if strings.TrimSpace(artist) == "" || strings.TrimSpace(title) == "" {
		return bodianLyricEntry{}, false
	}
	want := loosenEnrichKey(artist + "|" + title)
	bodianLyricMu.Lock()
	defer bodianLyricMu.Unlock()
	refreshBodianLyricIndexLocked()
	var hit bodianLyricEntry
	for _, e := range bodianLyricIndex {
		if e.key == want && (hit.name == "" || e.mod.After(hit.mod) || (e.mod.Equal(hit.mod) && e.name < hit.name)) {
			hit = e
		}
	}
	return hit, hit.name != ""
}

// bodianLyricHeader:这个曲目 id 的歌词头,歌名、歌手都有才算。
func bodianLyricHeader(id string) (bodianLyricEntry, bool) {
	bodianLyricMu.Lock()
	defer bodianLyricMu.Unlock()
	refreshBodianLyricIndexLocked()
	e, ok := bodianLyricIndex[id+".lrc"]
	return e, ok && e.key != ""
}

// refreshBodianLyricIndexLocked:目录变过、且距上次扫描够久时重列一遍,只读新写的几份。调用方持有 bodianLyricMu。
func refreshBodianLyricIndexLocked() {
	dir := bodianLyricDir()
	st, err := os.Stat(dir)
	if dir == "" || err != nil || !st.IsDir() {
		bodianLyricIndex, bodianLyricSeenDir = nil, ""
		return
	}
	now := time.Now()
	if bodianLyricSeenDir == dir && (st.ModTime().Equal(bodianLyricDirMod) || now.Sub(bodianLyricScanned) < bodianLyricRescanMin) {
		return
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		noteLocalCacheReadFailure("bodian_music", dir)
		return
	}
	var files []bodianLyricEntry
	for _, e := range ents {
		rid, ok := strings.CutSuffix(e.Name(), ".lrc")
		if !ok || !e.Type().IsRegular() || !playerSongIDOK(bodianMusicBundleID, rid) {
			continue
		}
		if info, err := e.Info(); err == nil {
			files = append(files, bodianLyricEntry{name: e.Name(), mod: info.ModTime()})
		}
	}
	slices.SortFunc(files, func(a, b bodianLyricEntry) int { return b.mod.Compare(a.mod) })
	if len(files) > bodianLyricIndexMax {
		files = files[:bodianLyricIndexMax]
	}
	index := make(map[string]bodianLyricEntry, len(files))
	for _, f := range files {
		if old, ok := bodianLyricIndex[f.name]; ok && bodianLyricSeenDir == dir && old.mod.Equal(f.mod) {
			index[f.name] = old
			continue
		}
		if text, ok := bodianLyricText(filepath.Join(dir, f.name)); ok {
			f.title, f.arts = krcTag(text, "ti"), krcTag(text, "ar")
			if f.title != "" && f.arts != "" {
				f.key = loosenEnrichKey(f.arts + "|" + f.title)
			}
		}
		index[f.name] = f
	}
	bodianLyricIndex, bodianLyricSeenDir, bodianLyricDirMod, bodianLyricScanned = index, dir, st.ModTime(), now
}

// bodianLyricText 读一份歌词文件并解开;读不了、解出来没有带时间戳的行都当没有。
func bodianLyricText(path string) (string, bool) {
	st, err := os.Lstat(path)
	if err != nil || !st.Mode().IsRegular() || st.Size() > kuwoLocalMaxFileBytes {
		return "", false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return "", false
	}
	text := bodianDecodeLyric(string(raw))
	if kuwoLrcxToLRC(text) == "" {
		if len(raw) > 0 && !strings.Contains(text, "[") {
			noteParserUnrecognized("bodian-lyric", "lyric body did not decode")
		}
		return "", false
	}
	noteParserRecognized("bodian-lyric")
	return text, true
}

// bodianDecodeLyric:文件是 UTF-8,每个字符的码点跟 bodianLyricKey 循环异或。
func bodianDecodeLyric(raw string) string {
	var b strings.Builder
	b.Grow(len(raw))
	i := 0
	for _, r := range raw {
		b.WriteRune(r ^ rune(bodianLyricKey[i%len(bodianLyricKey)]))
		i++
	}
	return b.String()
}

// bodianLocalLyric 在波点客户端落盘的歌词里找这首歌:先按放过的歌认出曲目 id,认不出(预加载、还没放)再按歌词头认。
// 第二个返回值 false = 没命中。durationSecs 另外挡「歌词比歌还长」的另一个版本(kugouLocalLyricFitsDuration)。
func bodianLocalLyric(artist, title string, durationSecs float64) (kuwoResult, bool) {
	r := kuwoResult{title: title, artist: artist}
	if s, ok := bodianPlayingSong(artist, title, durationSecs); ok {
		r.rid, r.title, r.artist, r.album, r.cover = s.ID, s.Title, s.Artist, strings.TrimSpace(s.Album), s.coverURL()
	} else if e, ok := bodianLyricByHeader(artist, title); ok {
		r.rid, r.title, r.artist = strings.TrimSuffix(e.name, ".lrc"), e.title, e.arts
	} else {
		return kuwoResult{}, false
	}
	text, ok := bodianLyricText(filepath.Join(bodianLyricDir(), r.rid+".lrc"))
	if !ok {
		return kuwoResult{}, false
	}
	mark := kuwoMachineMarkOf(text)
	r.lyrics = mark.stamp(kuwoLrcxToLRC(text))
	if !kugouLocalLyricFitsDuration(r.lyrics, durationSecs) {
		return kuwoResult{}, false
	}
	r.yrc, r.machineGenerated = kuwoLrcxToYRC(text), mark.machine
	r.fromLocalClient, r.onDevice = true, true
	log.Printf("bodian local: hit %q - %q (rid %s)", artist, title, r.rid)
	return r, true
}

// kuwoOnDeviceLyric:酷我源的本机歌词,酷我和波点两家客户端落盘的都算(同一套曲库);波点在放时先问它自己那份。
func kuwoOnDeviceLyric(artist, title string, durationSecs float64) (kuwoResult, bool) {
	first, second := kuwoLocalLyric, bodianLocalLyric
	if playingPlayer() == playerBodian {
		first, second = second, first
	}
	if r, ok := first(artist, title, durationSecs); ok {
		return r, true
	}
	return second(artist, title, durationSecs)
}
