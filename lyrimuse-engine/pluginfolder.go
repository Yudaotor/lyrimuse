package main

import (
	"context"
	"encoding/binary"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"unicode/utf16"
	"unicode/utf8"
)

// 歌词源插件读用户选的那个文件夹。清单声明要一个文件夹(pluginManifest.Folder),用户选的路径由 App 写进 settings.json 的
// folder,引擎替脚本列出、读取里面的歌词文件(host/folder.list、host/folder.read)。plugin-host 进程照旧没有文件权限:
// 文件是引擎这头读的,脚本拿到的只有相对名字、大小、修改时刻和文件内容,这个文件夹在哪它不知道。
//
// 交给脚本的范围:
//   - 只认 pluginFolderExtensions 里的扩展名(不分大小写),只交普通文件;
//   - 名字是相对这个文件夹的路径,用 `/` 分段,最多 pluginFolderMaxDepth 段;以 `.` 开头的文件和文件夹不看;
//   - 文件夹经 os.Root 打开:`..`、绝对路径、指到文件夹外面的符号链接都出不去。文件夹里面的符号链接一律不跟:是符号
//     链接的文件不列、不读,是符号链接的子文件夹不进;
//   - 列出有条数上限,读取有单个文件的大小上限,一次调用里这两种请求合起来有个数上限。
//
// 见 09 章决策 497。

const (
	// pluginFolderMaxDepth:名字最多几段。文件夹里的文件是一段,每进一层子文件夹多一段。
	pluginFolderMaxDepth = 3
	// pluginFolderMaxEntries:host/folder.list 一次最多交多少条;还有更多时 truncated 为 true。
	pluginFolderMaxEntries = 2000
	// pluginFolderMaxScan:host/folder.list 一次最多看多少个目录项(连不交的在内);看满了就停,truncated 为 true。
	pluginFolderMaxScan = 20000
	// pluginFolderMaxFileBytes:host/folder.read 肯读的单个文件的大小上限。
	pluginFolderMaxFileBytes = 2 << 20
	// pluginFolderMaxNameBytes:名字最多多少字节。
	pluginFolderMaxNameBytes = 512
	// pluginFolderMaxRequestsPerCall:一次调用累计能发几个 host/folder.* 请求,连同被拒掉的。
	pluginFolderMaxRequestsPerCall = 32
	// pluginFolderReadDirBatch:列目录时一批读多少项。
	pluginFolderReadDirBatch = 512
)

// pluginFolderExtensions:文件夹里脚本看得到的文件的扩展名(小写)。
var pluginFolderExtensions = []string{".lrc", ".ttml", ".txt"}

// host/folder.* 被拒时的 data.reason(-32803)。
const (
	pluginFolderDeniedNotDeclared = "folderNotDeclared" // 清单没声明文件夹
	pluginFolderDeniedNotSet      = "folderNotSet"      // 清单声明了,用户还没选文件夹
	pluginFolderDeniedUnavailable = "folderUnavailable" // 选的文件夹打不开(不在了、被移走、没权限),或者是不许选的位置
	pluginFolderDeniedName        = "nameNotAllowed"    // 名字不是这个文件夹里许读的文件的写法
)

// 状态文件里一个插件的文件夹状态(pluginStatusEntry.Folder)。
const (
	pluginFolderStateOK          = "ok"
	pluginFolderStateNotSet      = "not_set"
	pluginFolderStateUnavailable = "unavailable"
)

// pluginFolderEntry 是 host/folder.list 交的一条。
type pluginFolderEntry struct {
	// Name:相对用户选的文件夹的路径,`/` 分段,照磁盘上的写法。
	Name string `json:"name"`
	// Size:字节数。
	Size int64 `json:"size"`
	// ModifiedMs:修改时刻,Unix 毫秒。
	ModifiedMs int64 `json:"modifiedMs"`
}

// pluginFolder 是一个加载着的插件此刻的文件夹:清单声明没声明,用户选的是哪个。路径不变,用户重选了总管会另建一份。
type pluginFolder struct {
	decl *pluginFolderDecl
	// path:用户选的文件夹的绝对路径;空 = 没选。
	path string
	// onChange:unavailable 变了时调(总管拿它重写状态文件)。
	onChange func()

	// maxEntries / maxScan / maxFileBytes:列出的条数、看的目录项数、单个文件大小的上限。
	maxEntries, maxScan int
	maxFileBytes        int64

	mu sync.Mutex
	// unavailable:最近一次打开这个文件夹没成。
	unavailable bool
}

// newPluginFolder:user 为 nil = 没选。清单没声明文件夹时用户设置里的路径不看。
func newPluginFolder(m *pluginManifest, user *pluginUserSettings) *pluginFolder {
	f := &pluginFolder{decl: m.Folder, maxEntries: pluginFolderMaxEntries, maxScan: pluginFolderMaxScan, maxFileBytes: pluginFolderMaxFileBytes}
	if user != nil && m.Folder != nil {
		f.path = user.Folder
	}
	return f
}

// declares:清单声明了要一个文件夹。没声明的插件引擎握手时不报 host.folder,它的 plugin-host 调不到 host/folder.*:
// 脚本调 ctx.folder 由 plugin-host 自己拒(prelude.js 的 folderRequest),原因跟 pluginFolderDeniedNotDeclared 是同一个词。
func (f *pluginFolder) declares() bool { return f != nil && f.decl != nil }

// missing:清单标了必须有文件夹、用户还没选。这时这个来源不接任务。
func (f *pluginFolder) missing() bool { return f.declares() && f.decl.Required && f.path == "" }

// state:写进状态文件的那个词;清单没声明文件夹时为空。
func (f *pluginFolder) state() string {
	if !f.declares() {
		return ""
	}
	if f.path == "" {
		return pluginFolderStateNotSet
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.unavailable {
		return pluginFolderStateUnavailable
	}
	return pluginFolderStateOK
}

// note 记下这一次打开成没成;变了就通知。
func (f *pluginFolder) note(opened bool) {
	f.mu.Lock()
	changed := f.unavailable == opened
	f.unavailable = !opened
	f.mu.Unlock()
	if changed && f.onChange != nil {
		f.onChange()
	}
}

// probe 试着打开一次文件夹,只为更新状态。没选文件夹时什么都不做。
func (f *pluginFolder) probe() {
	if !f.declares() || f.path == "" {
		return
	}
	if root, fault := f.open(); fault == nil {
		root.Close()
	}
}

// pluginFolderDenied:host/folder.* 的拒绝。说明里不带路径,也不带系统给的错误文字(里面有路径)。
func pluginFolderDenied(reason string) *pluginWireError {
	detail := map[string]string{
		pluginFolderDeniedNotDeclared: "the manifest does not declare a folder",
		pluginFolderDeniedNotSet:      "the user has not chosen a folder",
		pluginFolderDeniedUnavailable: "the chosen folder cannot be opened",
		pluginFolderDeniedName:        "name is not a readable file name in the folder",
	}[reason]
	return newPluginWireError(rpcDenied, detail, "reason", reason)
}

// pluginFolderPlaceRefused:这个位置不许当脚本读的文件夹:文件系统的根、家目录和它上面的各级、Lyrimuse 自己的数据目录
// 和它里面的位置。resolved 是解开符号链接之后的绝对路径。
func pluginFolderPlaceRefused(resolved string) bool {
	resolved = pluginFolderFirmlinked(resolved)
	within := func(inner, outer string) bool {
		rel, err := filepath.Rel(outer, inner)
		return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
	}
	real := func(path string) string {
		if resolved, err := filepath.EvalSymlinks(path); err == nil {
			return pluginFolderFirmlinked(resolved)
		}
		return path
	}
	if resolved == string(filepath.Separator) || resolved == pluginFolderDataVolume {
		return true
	}
	if home := pluginFolderHomeDir(); home != "" && within(real(home), resolved) {
		return true
	}
	if data := configDir(); data != "" {
		data = real(data)
		return within(data, resolved) || within(resolved, data)
	}
	return false
}

// pluginFolderDataVolume:系统数据卷挂的位置。家目录这些在它下面还有一个路径(firmlink),EvalSymlinks 解不开,
// 比位置前要换回短的那个;它本身就是整个数据卷,跟根一样拒。App 那头 LyricPluginFolderRule 是同一条。见 14 章决策 277。
const pluginFolderDataVolume = "/System/Volumes/Data"

// pluginFolderFirmlinked:path 在数据卷下面、去掉卷前缀的那个路径是同一个文件夹时,换成后者;别的原样。
func pluginFolderFirmlinked(path string) string {
	rest, ok := strings.CutPrefix(path, pluginFolderDataVolume+"/")
	if !ok {
		return path
	}
	short := "/" + rest
	long, errLong := os.Stat(path)
	same, errShort := os.Stat(short)
	if errLong != nil || errShort != nil || !os.SameFile(long, same) {
		return path
	}
	return short
}

// pluginFolderHomeDir:家目录;测试换掉。
var pluginFolderHomeDir = func() string {
	home, _ := os.UserHomeDir()
	return home
}

// open 打开用户选的文件夹。调用方用完要 Close。
func (f *pluginFolder) open() (*os.Root, *pluginWireError) {
	if !f.declares() {
		return nil, pluginFolderDenied(pluginFolderDeniedNotDeclared)
	}
	if f.path == "" {
		return nil, pluginFolderDenied(pluginFolderDeniedNotSet)
	}
	root, err := openPluginFolderRoot(f.path)
	f.note(err == nil)
	if err != nil {
		return nil, pluginFolderDenied(pluginFolderDeniedUnavailable)
	}
	return root, nil
}

// openPluginFolderRoot:path 得是绝对路径,指着一个读得了的文件夹,而且不是 pluginFolderPlaceRefused 说的那些位置。
func openPluginFolderRoot(path string) (*os.Root, error) {
	if !filepath.IsAbs(path) || strings.ContainsRune(path, 0) {
		return nil, errors.New("folder path is not absolute")
	}
	resolved, err := filepath.EvalSymlinks(filepath.Clean(path))
	if err != nil {
		return nil, err
	}
	if pluginFolderPlaceRefused(resolved) {
		return nil, errors.New("folder is a location scripts may not read")
	}
	root, err := os.OpenRoot(resolved)
	if err != nil {
		return nil, err
	}
	// 打得开不等于读得了(系统没授权时列目录才报错),这里就读一项试出来。
	dir, err := root.Open(".")
	if err == nil {
		_, err = dir.ReadDir(1)
		dir.Close()
	}
	if err != nil && !errors.Is(err, io.EOF) {
		root.Close()
		return nil, err
	}
	return root, nil
}

// pluginFolderSegmentOK:名字里的一段(一个文件名或文件夹名)许不许:非空、不以 `.` 开头(连 `.`、`..` 在内)、合法
// UTF-8、没有控制字符、没有路径分隔符。
func pluginFolderSegmentOK(segment string) bool {
	return segment != "" && segment[0] != '.' && utf8.ValidString(segment) && !pluginTextHasControl(segment) &&
		!strings.ContainsAny(segment, "/\\")
}

// pluginFolderFileNameOK:文件名的扩展名在 pluginFolderExtensions 里(不分大小写)。
func pluginFolderFileNameOK(name string) bool {
	return slices.Contains(pluginFolderExtensions, strings.ToLower(filepath.Ext(name)))
}

// pluginFolderNameOK:脚本给的名字是不是这个文件夹里许读的文件的写法。
func pluginFolderNameOK(name string) bool {
	if name == "" || len(name) > pluginFolderMaxNameBytes {
		return false
	}
	segments := strings.Split(name, "/")
	if len(segments) > pluginFolderMaxDepth || slices.ContainsFunc(segments, func(s string) bool { return !pluginFolderSegmentOK(s) }) {
		return false
	}
	return pluginFolderFileNameOK(segments[len(segments)-1])
}

// list 列出文件夹里脚本读得了的文件:一个文件夹里的文件按名字排,排在它的子文件夹前面,子文件夹也按名字排。
// 交满 maxEntries 条或者看满 maxScan 个目录项就停,truncated 为 true。
func (f *pluginFolder) list(ctx context.Context) (entries []pluginFolderEntry, truncated bool, fault *pluginWireError) {
	root, fault := f.open()
	if fault != nil {
		return nil, false, fault
	}
	defer root.Close()
	entries = []pluginFolderEntry{}
	scanned := 0
	var walk func(prefix string, depth int)
	walk = func(prefix string, depth int) {
		dir, err := root.Open(pluginFolderDirPath(prefix))
		if err != nil {
			return
		}
		var items []fs.DirEntry
		for !truncated {
			batch, err := dir.ReadDir(min(pluginFolderReadDirBatch, f.maxScan-scanned+1))
			if scanned += len(batch); scanned > f.maxScan {
				truncated = true
				batch = batch[:len(batch)-(scanned-f.maxScan)]
			}
			items = append(items, batch...)
			if err != nil || len(batch) == 0 {
				break
			}
		}
		dir.Close()
		slices.SortFunc(items, func(a, b fs.DirEntry) int { return strings.Compare(a.Name(), b.Name()) })
		var folders []string
		for _, item := range items {
			name := item.Name()
			if !pluginFolderSegmentOK(name) || len(prefix)+len(name) > pluginFolderMaxNameBytes {
				continue
			}
			if item.IsDir() {
				if depth < pluginFolderMaxDepth {
					folders = append(folders, name)
				}
				continue
			}
			if !pluginFolderFileNameOK(name) {
				continue
			}
			info, err := root.Lstat(filepath.FromSlash(prefix + name))
			if err != nil || !info.Mode().IsRegular() {
				continue
			}
			if len(entries) >= f.maxEntries {
				truncated = true
				return
			}
			entries = append(entries, pluginFolderEntry{Name: prefix + name, Size: info.Size(), ModifiedMs: info.ModTime().UnixMilli()})
		}
		for _, name := range folders {
			if truncated || ctx.Err() != nil {
				return
			}
			walk(prefix+name+"/", depth+1)
		}
	}
	walk("", 1)
	return entries, truncated, nil
}

// pluginFolderDirPath:名字前缀 prefix(空串,或者以 `/` 结尾)指的那个文件夹在 os.Root 里的写法。
func pluginFolderDirPath(prefix string) string {
	if prefix == "" {
		return "."
	}
	return filepath.FromSlash(strings.TrimSuffix(prefix, "/"))
}

// read 读文件夹里的一个文件,交它的文本。没有这个文件、它不是普通文件、路径上有符号链接时 found 为 false。
// 超过 maxFileBytes 的回 -32802。
func (f *pluginFolder) read(name string) (text string, found bool, fault *pluginWireError) {
	if !pluginFolderNameOK(name) {
		return "", false, pluginFolderDenied(pluginFolderDeniedName)
	}
	root, fault := f.open()
	if fault != nil {
		return "", false, fault
	}
	defer root.Close()
	// 一段一段看:中间的每一段得是真的文件夹,最后一段得是普通文件,哪一段是符号链接都不读。
	for i := range len(name) {
		if name[i] != '/' {
			continue
		}
		if info, err := root.Lstat(filepath.FromSlash(name[:i])); err != nil || !info.IsDir() {
			return "", false, nil
		}
	}
	if info, err := root.Lstat(filepath.FromSlash(name)); err != nil || !info.Mode().IsRegular() {
		return "", false, nil
	}
	file, err := root.Open(filepath.FromSlash(name))
	if err != nil {
		return "", false, nil
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return "", false, nil
	}
	tooLarge := newPluginWireError(rpcResourceExhausted, "the file is larger than the folder read limit", "limit", "fileBytes")
	if info.Size() > f.maxFileBytes {
		return "", false, tooLarge
	}
	data, err := io.ReadAll(io.LimitReader(file, f.maxFileBytes+1))
	if err != nil {
		return "", false, nil
	}
	if int64(len(data)) > f.maxFileBytes {
		return "", false, tooLarge
	}
	return pluginFolderText(data), true, nil
}

// pluginFolderText 把歌词文件的字节转成交给脚本的文本:带 BOM 的 UTF-16 按 UTF-16 解,其余走 decodeLyricBytes(UTF-8
// 原样,老编码按行转);开头的 BOM 去掉。
func pluginFolderText(data []byte) string {
	var order binary.ByteOrder
	switch {
	case len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE:
		order = binary.LittleEndian
	case len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF:
		order = binary.BigEndian
	}
	if order != nil {
		units := make([]uint16, 0, len(data)/2)
		for i := 2; i+1 < len(data); i += 2 {
			units = append(units, order.Uint16(data[i:]))
		}
		return stripLyricControlChars(string(utf16.Decode(units)))
	}
	text, _ := decodeLyricBytes(data)
	return strings.TrimPrefix(text, "\ufeff")
}
