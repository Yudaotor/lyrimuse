package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log"
	"math"
	neturl "net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 街声(StreetVoice 中国版)的本机歌曲缓存:客户端用 Core Data 把列表里、在放的歌存进容器里的 streetvoice_<版本>.sqlite
// (WAL 模式;换歌那一刻把这一首写进 -wal,播放、暂停不写)。ManagedSong 一行有平台曲目 id(ZID)、歌名(ZNAME,
// 跟它报给系统会话的一字不差)、整秒时长(ZLENGTH),上传者经 ZMANAGEDUSER 关联,昵称(报给系统会话的歌手)在
// ZNONIDENTIFIABLEMANAGEDPROFILE、用户名(拼歌曲页用)在 ZMANAGEDUSER。系统会话不报时长,引擎按歌名 + 歌手
// 认出这一首,拿它补打卡时长、记平台曲目 id 和网页歌曲页 www.streetvoice.cn/<用户名>/songs/<id>/;歌词列(ZLYRICS)当本机歌词
// (streetvoicelyrics.go)。
//
// 只读快照:主库和 -wal 拷进自己的临时目录再查,不对它的库开连接(不占读锁、不建 -shm,跟它的写入和检查点都不抢);
// 拷之前、之后各取一次修改时间和大小,中间变了这次作废、下一拍再拷。没有「完全磁盘访问」、读不到、对不上都当没有,
// 调用方退回原来的做法(时长从歌词补)。见 02 章决策 370。

// streetVoiceDBOverride 让单测把库指到临时路径。空 = 用真实路径。
var streetVoiceDBOverride string

// streetVoiceSnapshotRoot:快照临时目录建在哪。空 = 系统临时目录;单测指到自己的目录,好核对查完删干净。
var streetVoiceSnapshotRoot string

const (
	streetVoiceDBDefaultName = "streetvoice_13.sqlite"
	// streetVoiceDBMaxBytes:主库加 -wal 超过这个数不拷(实测共约 2.5 MB)。
	streetVoiceDBMaxBytes = 64 << 20
	// streetVoiceMaxLengthSecs:时长超过这个数的不当歌曲时长用。
	streetVoiceMaxLengthSecs = 3 * 60 * 60
)

// streetVoiceDBPath:容器里版本号最大的 streetvoice_<数字>.sqlite;目录读不到时给默认那个名字(启动探测按它找容器)。
// 没有「完全磁盘访问」时为 ""。
func streetVoiceDBPath() string {
	if streetVoiceDBOverride != "" {
		return streetVoiceDBOverride
	}
	dir := otherAppContainer(homeSubdir("Library/Containers/streetvoice.streetvoice.streetvoicecn/Data/Library/Application Support/streetvoice"))
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, streetVoiceDBFileName(dir))
}

// streetVoiceDBFileName:dir 里 streetvoice_<数字>.sqlite 中数字最大的那个文件名;一个都没有时是默认名。
func streetVoiceDBFileName(dir string) string {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return streetVoiceDBDefaultName
	}
	best, bestVer := streetVoiceDBDefaultName, -1
	for _, e := range ents {
		v, ok := strings.CutPrefix(e.Name(), "streetvoice_")
		if !ok {
			continue
		}
		v, ok = strings.CutSuffix(v, ".sqlite")
		if !ok {
			continue
		}
		if n, err := strconv.Atoi(v); err == nil && n > bestVer && e.Type().IsRegular() {
			best, bestVer = e.Name(), n
		}
	}
	return best
}

// streetVoiceCachedSong:缓存里的一首。artist 是上传者昵称,username 是上传者用户名。
type streetVoiceCachedSong struct {
	ID         string  `json:"id"`
	Name       string  `json:"name"`
	LengthSecs float64 `json:"length"`
	Artist     string  `json:"artist"`
	Username   string  `json:"username"`
	// lyrics:上传者给这首登的歌词,原样;没有时为空。取用见 streetvoicelyrics.go。
	lyrics string
}

// streetVoiceSongsSQL 只取这几列;ZMANAGEDUSER 里另有邮箱等账号字段,别改成 select *。
const streetVoiceSongsSQL = `SELECT CAST(s.ZID AS TEXT) AS id, s.ZNAME AS name, CAST(s.ZLENGTH AS REAL) AS length,
  p.ZNICKNAME AS artist, u.ZUSERNAME AS username
FROM ZMANAGEDPLAYABLEITEM s
JOIN Z_PRIMARYKEY k ON k.Z_ENT = s.Z_ENT AND k.Z_NAME = 'ManagedSong'
LEFT JOIN ZMANAGEDUSER u ON u.Z_PK = s.ZUSER
LEFT JOIN ZNONIDENTIFIABLEMANAGEDPROFILE p ON p.Z_PK = u.ZPROFILE
WHERE s.ZID IS NOT NULL AND s.ZNAME IS NOT NULL;`

// streetVoiceLyricsSQL 单独查一次:库里没有歌词列(别的版本的街声)时只是没有歌词,时长、曲目 id 照样读得到。
const streetVoiceLyricsSQL = `SELECT CAST(ZID AS TEXT) AS id, ZLYRICS AS lyrics FROM ZMANAGEDPLAYABLEITEM
WHERE ZID IS NOT NULL AND length(ZLYRICS) BETWEEN 1 AND 65536;`

// streetVoiceStamp:主库和 -wal 的修改时间、大小,两份都没变就是缓存没变。
type streetVoiceStamp struct {
	dbMod, walMod   time.Time
	dbSize, walSize int64
}

func streetVoiceStampOf(path string) (streetVoiceStamp, error) {
	st, err := os.Stat(path)
	if err != nil {
		return streetVoiceStamp{}, err
	}
	s := streetVoiceStamp{dbMod: st.ModTime(), dbSize: st.Size()}
	if wal, err := os.Stat(path + "-wal"); err == nil {
		s.walMod, s.walSize = wal.ModTime(), wal.Size()
	}
	return s, nil
}

var (
	streetVoiceMu        sync.Mutex
	streetVoiceSeenPath  string
	streetVoiceSeenStamp streetVoiceStamp
	streetVoiceSeenSongs []streetVoiceCachedSong
	streetVoiceSeenOK    bool
)

// streetVoiceSongs:缓存里的全部歌曲;主库和 -wal 都没变时用上一次读到的。没装、没授权、读不出时 ok=false。
func streetVoiceSongs() ([]streetVoiceCachedSong, bool) {
	path := streetVoiceDBPath()
	if path == "" {
		return nil, false
	}
	stamp, err := streetVoiceStampOf(path)
	if err != nil {
		noteLocalCacheDenied("streetvoice_cn", path, err)
		return nil, false
	}
	streetVoiceMu.Lock()
	defer streetVoiceMu.Unlock()
	if streetVoiceSeenPath == path && streetVoiceSeenStamp == stamp {
		return streetVoiceSeenSongs, streetVoiceSeenOK
	}
	songs, err := streetVoiceQuerySnapshot(path, stamp)
	if err == errStreetVoiceDBChanged {
		return nil, false
	}
	if err != nil {
		noteLocalCacheReadFailure("streetvoice_cn", path)
	} else {
		noteLocalCacheReadable("streetvoice_cn")
	}
	streetVoiceSeenPath, streetVoiceSeenStamp, streetVoiceSeenSongs, streetVoiceSeenOK = path, stamp, songs, err == nil
	return songs, err == nil
}

type streetVoiceError string

func (e streetVoiceError) Error() string { return string(e) }

const (
	errStreetVoiceDBChanged streetVoiceError = "streetvoice cache changed while copying"
	errStreetVoiceDBTooBig  streetVoiceError = "streetvoice cache is larger than the copy limit"
)

// streetVoiceQuerySnapshot:把主库和 -wal 拷进临时目录查,查完删掉。-shm 不拷:查的那一份第一次打开时按 -wal 重建,
// 拷到一半的帧校验不过、自动丢掉。拷完 stamp 变了返回 errStreetVoiceDBChanged。
func streetVoiceQuerySnapshot(path string, stamp streetVoiceStamp) ([]streetVoiceCachedSong, error) {
	if stamp.dbSize+stamp.walSize > streetVoiceDBMaxBytes {
		return nil, errStreetVoiceDBTooBig
	}
	dir, err := os.MkdirTemp(streetVoiceSnapshotRoot, "lyrimuse-streetvoice-")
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
		return nil, errStreetVoiceDBChanged
	}
	songs, err := streetVoiceQueryRows[streetVoiceCachedSong](copyPath, streetVoiceSongsSQL, "streetvoice-songs")
	if err != nil {
		return nil, err
	}
	type lyricsRow struct {
		ID     string `json:"id"`
		Lyrics string `json:"lyrics"`
	}
	rows, _ := streetVoiceQueryRows[lyricsRow](copyPath, streetVoiceLyricsSQL, "streetvoice-lyrics")
	byID := make(map[string]string, len(rows))
	for _, r := range rows {
		byID[r.ID] = r.Lyrics
	}
	for i := range songs {
		songs[i].lyrics = byID[songs[i].ID]
	}
	return songs, nil
}

// streetVoiceQueryRows 在快照上跑一条查询。parser 是认不出列、解不开时记账用的名字(parserdrift.go)。
func streetVoiceQueryRows[T any](copyPath, query, parser string) ([]T, error) {
	ctx, cancel := context.WithTimeout(context.Background(), neteaseLocalQueryTimeout)
	defer cancel()
	uri := (&neturl.URL{Scheme: "file", Path: copyPath}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, query).Output()
	if err != nil {
		if sqliteSchemaMismatch(err) {
			noteParserUnrecognized(parser, sqliteErrorDetail(err))
		}
		return nil, err
	}
	noteParserRecognized(parser)
	trimmed := bytes.TrimSpace(out)
	// sqlite3 -json 对零行输出空串,不是 "[]"。
	if len(trimmed) == 0 {
		return nil, nil
	}
	var rows []T
	if err := json.Unmarshal(trimmed, &rows); err != nil {
		noteParserUnrecognized(parser, "rows")
		return nil, err
	}
	return rows, nil
}

// copyFileNoFollow:src 是普通文件(不跟符号链接)才拷。
func copyFileNoFollow(src, dst string) error {
	st, err := os.Lstat(src)
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() {
		return streetVoiceError("not a regular file: " + src)
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, io.LimitReader(in, streetVoiceDBMaxBytes)); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

// streetVoicePlayingSong:缓存里歌名、歌手(上传者昵称)都对得上 artist / title 的那一首。对上的不止一首、而且曲目 id
// 不同时认不出是哪首,当没有;曲目 id 形状不对的不认。
func streetVoicePlayingSong(artist, title string) (streetVoiceCachedSong, bool) {
	want := loosenEnrichKey(artist + "|" + title)
	if want == "|" || strings.TrimSpace(artist) == "" || strings.TrimSpace(title) == "" {
		return streetVoiceCachedSong{}, false
	}
	songs, ok := streetVoiceSongs()
	if !ok {
		return streetVoiceCachedSong{}, false
	}
	var found streetVoiceCachedSong
	n := 0
	for _, s := range songs {
		if !playerSongIDOK(streetVoiceCNBundleID, s.ID) || loosenEnrichKey(s.Artist+"|"+s.Name) != want {
			continue
		}
		if n > 0 && s.ID == found.ID {
			continue
		}
		found, n = s, n+1
	}
	if n != 1 {
		if n > 1 && streetVoiceFirstAmbiguous(want) {
			log.Printf("streetvoice local: %q - %q matches %d songs in the client cache, not using any", artist, title, n)
		}
		return streetVoiceCachedSong{}, false
	}
	return found, true
}

var (
	streetVoiceAmbiguousMu     sync.Mutex
	streetVoiceAmbiguousLogged string
)

// streetVoiceFirstAmbiguous:这对歌名歌手对上多首时该不该记日志,同一对连着问只记第一次。会话还没有曲长时每一拍都会问到
// streetVoicePlayingSong(missingSessionDurationSecs),不去重的话整首歌每拍一行。
func streetVoiceFirstAmbiguous(want string) bool {
	streetVoiceAmbiguousMu.Lock()
	defer streetVoiceAmbiguousMu.Unlock()
	if streetVoiceAmbiguousLogged == want {
		return false
	}
	streetVoiceAmbiguousLogged = want
	return true
}

// lengthSecs:缓存里这一首的时长;没有、不像一首歌的长度时为 0。
func (s streetVoiceCachedSong) lengthSecs() float64 {
	if s.LengthSecs <= 0 || s.LengthSecs > streetVoiceMaxLengthSecs || math.IsNaN(s.LengthSecs) {
		return 0
	}
	return s.LengthSecs
}

// streetVoiceSongPageURL:上传者用户名和曲目 id 拼成网页歌曲页(不登录能开);任一形状不对为 ""。App 侧
// PlatformLinks.streetVoiceSongURL 的形状闸与这里同源。
func streetVoiceSongPageURL(username, songID string) string {
	if !playerSongIDOK(streetVoiceCNBundleID, songID) || !streetVoiceUsernameOK(username) {
		return ""
	}
	return "https://www.streetvoice.cn/" + username + "/songs/" + songID + "/"
}

// streetVoiceUsernameOK:用户名 1～64 位字母数字和 _ . -(实测只见过字母数字和 _),不以 . 开头。
func streetVoiceUsernameOK(username string) bool {
	return !strings.HasPrefix(username, ".") && catalogIDChars(username, 1, 64, func(r rune) bool {
		return isASCIIAlnumRune(r) || r == '_' || r == '.' || r == '-'
	})
}
