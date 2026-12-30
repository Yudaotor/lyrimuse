package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log"
	neturl "net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// Serato DJ 的 Prepare 面板:DJ 拖进去、准备接着放的候选,存在它的历史库 master.sqlite(WAL 模式)里。面板是 container 表里
// 父节点为「Prepare root」、名字叫「Prepare」的那一行(Serato DJ Lite 5.1 新建的库里 id 是 16),成员在 container_asset
// (list_order 是面板里的顺序),经 location_container 认是哪个面板、经 asset_id 连到曲目表 asset。拖进去当场写库,退出后
// 还在,下次启动时 Serato 自己清空。
//
// Serato 没有播放队列,下一首是 DJ 现场挑的;Prepare 是他挑出来的候选、不是播放顺序,按面板顺序取当前这首之外的前几首预取,
// 猜错只是白解析几首。读不到库、面板空、除了当前这首没有能预取的,退回同专辑预取。只由引擎读、只读打开,不写 Serato 的库。
// 见 02 章决策 298。

// seratoLibraryOverride:测试用,非空时代替真实的库路径。
var seratoLibraryOverride string

const seratoQueryTimeout = 4 * time.Second

// seratoPrepareFrom:Prepare 面板的成员连到曲目表。曲库视图 location_connections 给出这首所在曲库的库文件,外接盘上的曲目
// 按它拼路径;%LIBRARY% 换成视图那一列,视图查不了时换成 NULL 再查一次(同 App 的 SeratoPlayerInfo)。
const seratoPrepareFrom = `FROM container c
JOIN container p ON p.id = c.parent_id
JOIN location_container lc ON lc.container_id = c.id
JOIN container_asset ca ON ca.location_container_id = lc.id
JOIN asset a ON a.id = ca.asset_id
WHERE c.name = 'Prepare' AND p.name = 'Prepare root'`

const seratoPrepareSQL = `SELECT a.id AS id, a.name AS name, a.artist AS artist, a.album AS album, a.length_sec AS length_sec,
a.length_ms AS length_ms, a.portable_id AS portable_id, %LIBRARY% AS library
` + seratoPrepareFrom + `
ORDER BY ca.list_order, ca.id`

type seratoPrepareRow struct {
	ID         int64    `json:"id"`
	Name       string   `json:"name"`
	Artist     string   `json:"artist"`
	Album      string   `json:"album"`
	LengthSec  *float64 `json:"length_sec"`
	LengthMS   *float64 `json:"length_ms"`
	PortableID string   `json:"portable_id"`
	Library    *string  `json:"library"`
}

func seratoLibraryPath() string {
	if seratoLibraryOverride != "" {
		return seratoLibraryOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, "Library/Application Support/Serato/Library/master.sqlite")
}

// seratoUpcoming:Prepare 面板里当前这首之外的前 n 首。当前这首按 App 报的当前文件认,没有当前文件时按歌名歌手认。
// 读不到库、面板空、没有能预取的 ok=false,退回同专辑预取。
func seratoUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	rows, ok := seratoPrepareRows()
	if !ok {
		return nil, false
	}
	res := seratoPrepareTracks(rows, localFileCurrentPath(artist, title), artist, title, n)
	return res, len(res) > 0
}

// seratoPrepareTracks:面板顺序里当前这首之外、能预取的前 n 首。纯函数。
func seratoPrepareTracks(rows []seratoPrepareRow, currentPath, artist, title string, n int) []upcomingTrack {
	current := newQueueCurrentMatcher(artist, title)
	var res []upcomingTrack
	for _, r := range rows {
		if len(res) >= n {
			break
		}
		t, ok := seratoPrepareTrack(r)
		if !ok {
			continue
		}
		if currentPath != "" && t.path == currentPath {
			continue
		}
		if current.match(t.artist, t.title) != queueNoMatch {
			continue
		}
		res = append(res, t)
	}
	return res
}

// seratoPrepareTrack:一条换成预取的曲目。没写标签的(歌名或歌手空,App 按文件名拆,这里不猜)、像乱码的、Serato 自带的
// 采样素材(seratoBundledSample)跳过。时长优先取毫秒那一列。纯函数。
func seratoPrepareTrack(r seratoPrepareRow) (upcomingTrack, bool) {
	if r.Name == "" || r.Artist == "" || looksLatin1Mojibake(r.Name+r.Artist+r.Album) || seratoBundledSample(r.PortableID) {
		return upcomingTrack{}, false
	}
	var dur float64
	switch {
	case r.LengthMS != nil && *r.LengthMS > 0:
		dur = *r.LengthMS / 1000
	case r.LengthSec != nil && *r.LengthSec > 0:
		dur = *r.LengthSec
	}
	library := ""
	if r.Library != nil {
		library = *r.Library
	}
	return upcomingTrack{artist: r.Artist, title: r.Name, album: r.Album, duration: dur,
		path: seratoFilePath(r.PortableID, library)}, true
}

// seratoBundledSampleFolders:Serato 装机时放进 `_Serato_/Imported/` 的采样、搓碟素材和搓碟伴奏目录,不是歌。
// 跟 App 的 SeratoPlayerInfo.bundledSampleFolders 是同一份,两处一起改。
var seratoBundledSampleFolders = map[string]bool{"Samples": true, "ScratchBankSamples": true, "Scratch Beats": true}

// seratoBundledSample:portable_id 落在 `_Serato_/Imported/<采样目录>/` 下。同 App 的 SeratoPlayerInfo.isBundledSample。纯函数。
func seratoBundledSample(portableID string) bool {
	var parts []string
	for _, p := range strings.Split(portableID, "/") {
		if p != "" {
			parts = append(parts, p)
		}
	}
	for i := 0; i+3 < len(parts); i++ {
		if parts[i] == "_Serato_" && parts[i+1] == "Imported" && seratoBundledSampleFolders[parts[i+2]] {
			return true
		}
	}
	return false
}

// seratoIsStreaming:带 scheme 的 portable_id(`streaming://apple_music/<id>` 这类流媒体曲目)不是文件。同 App 的
// SeratoStreaming.isStreaming。纯函数。
func seratoIsStreaming(portableID string) bool {
	i := strings.Index(portableID, "://")
	if i <= 0 {
		return false
	}
	for _, r := range portableID[:i] {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '+' || r == '-' || r == '.') {
			return false
		}
	}
	return true
}

// seratoFilePath:portable_id 换成文件路径。本机曲库是去掉开头斜杠的绝对路径;外接盘的曲库库文件在 `<盘>/_Serato_/…` 下,
// 路径接在 `_Serato_` 的上一级后面。同 App 的 SeratoPlayerInfo.filePath。空串、流媒体曲目(seratoIsStreaming)为 ""。纯函数。
func seratoFilePath(portableID, library string) string {
	rel := strings.TrimPrefix(portableID, "/")
	if rel == "" || seratoIsStreaming(portableID) {
		return ""
	}
	if library != "" {
		parts := strings.Split(library, "/")
		for i, p := range parts {
			if p == "_Serato_" && i > 1 {
				return filepath.Join("/", strings.Join(parts[:i], "/"), rel)
			}
		}
	}
	return "/" + rel
}

// seratoPrepareRows:Prepare 面板的全部成员,按面板顺序。库不在、查不了为 ok=false;面板空为 (nil, true)。
func seratoPrepareRows() ([]seratoPrepareRow, bool) {
	path := seratoLibraryPath()
	if path == "" {
		return nil, false
	}
	if _, err := os.Stat(path); err != nil {
		return nil, false
	}
	out, err := seratoQuery(path, strings.ReplaceAll(seratoPrepareSQL, "%LIBRARY%", "(SELECT database_uri FROM location_connections v WHERE v.location_id = a.location_id)"))
	if err != nil && sqliteSchemaMismatch(err) {
		out, err = seratoQuery(path, strings.ReplaceAll(seratoPrepareSQL, "%LIBRARY%", "NULL"))
	}
	if err != nil {
		if sqliteSchemaMismatch(err) {
			noteParserUnrecognized("serato-prepare", sqliteErrorDetail(err))
		}
		return nil, false
	}
	noteParserRecognized("serato-prepare")
	trimmed := bytes.TrimSpace(out)
	if len(trimmed) == 0 {
		return nil, true
	}
	var rows []seratoPrepareRow
	if err := json.Unmarshal(trimmed, &rows); err != nil {
		noteParserUnrecognized("serato-prepare", err.Error())
		return nil, false
	}
	return rows, true
}

// seratoQuery 只读查 Serato 的库。WAL 模式:先按 mode=ro 打开,读得到还没并回主库的改动;Serato 退出时并完、删了 -wal 的话
// 只读连接建不了它、打不开,这时改用 immutable=1。immutable 一定跟 mode=ro 一起带:单带 immutable 时 sqlite3 仍以读写方式
// 打开文件(不写,但系统会给 Serato 的库打上 com.apple.provenance 属性);别退回读写连接,那会在 Serato 的数据目录里建文件(见 02 章决策 300)。
func seratoQuery(path, sql string) ([]byte, error) {
	run := func(query string) ([]byte, error) {
		ctx, cancel := context.WithTimeout(context.Background(), seratoQueryTimeout)
		defer cancel()
		uri := (&neturl.URL{Scheme: "file", Path: path, RawQuery: query}).String()
		return spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, sql).Output()
	}
	out, err := run("mode=ro")
	if err == nil {
		return out, nil
	}
	if _, walErr := os.Stat(path + "-wal"); walErr == nil {
		return nil, err
	}
	return run("mode=ro&immutable=1")
}

var seratoPrepareStampMemo struct {
	sync.Mutex
	file, stamp string
}

// seratoPrepareStamp:Prepare 面板此刻的成员。DJ 多半在这一首放着时往面板里拖下一首,面板变了就重读一次
// (refreshUpcomingOnQueueChange)。Serato 放歌时也常写这个库(历史、曲目计数),所以库文件变了才查一次面板。读不到为 ""。
func seratoPrepareStamp() string {
	path := seratoLibraryPath()
	if path == "" {
		return ""
	}
	var file strings.Builder
	for _, p := range []string{path, path + "-wal"} {
		if st, err := os.Stat(p); err == nil {
			fmt.Fprintf(&file, "%d/%d;", st.ModTime().UnixNano(), st.Size())
		}
	}
	if file.Len() == 0 {
		return ""
	}
	seratoPrepareStampMemo.Lock()
	defer seratoPrepareStampMemo.Unlock()
	if file.String() == seratoPrepareStampMemo.file {
		return seratoPrepareStampMemo.stamp
	}
	out, err := seratoQuery(path, `SELECT group_concat(id, ',') AS q FROM (SELECT a.id AS id `+seratoPrepareFrom+` ORDER BY ca.list_order, ca.id)`)
	if err != nil {
		return seratoPrepareStampMemo.stamp
	}
	stamp := "serato:" + string(bytes.TrimSpace(out))
	if stamp != seratoPrepareStampMemo.stamp && seratoPrepareStampMemo.stamp != "" {
		log.Printf("serato upcoming: the Prepare list changed (%s)", strings.TrimPrefix(stamp, "serato:"))
	}
	seratoPrepareStampMemo.file, seratoPrepareStampMemo.stamp = file.String(), stamp
	return stamp
}
