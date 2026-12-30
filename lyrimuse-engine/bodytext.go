package main

import (
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash/maphash"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"unique"
	"unsafe"
	"weak"
)

// 歌词正文(主歌词 / 译文 / 罗马音 / 逐字 / 纯文本 / 背景人声)在内存里的形态,见 15 章决策 65。
//
// 正文小文件(lyrimuse-lyrics-bodies/)里本来就有一模一样的一份。常驻引擎把一块正文确认跟小文件里那一块逐字节相同之后,
// 就只留摘要和位置(退回),用到时再读那个文件。
//
// 规矩:
//   - 零值是空。bodyText 不可比较(== 编不过):比内容用 Equal,取内容用 String(),后者可能读一次小文件。
//   - 内容相同的正文共用一个 bodyBlob(bt 按摘要去重):reflect.DeepEqual 比条目时碰到同一个指针直接判等,
//     别改成每次新建 —— 那样内容相同的两份正文在 DeepEqual 里永远不等。
//   - 只有常驻引擎才真的退回;一次性命令里的正文一直常驻。常驻引擎从加载主缓存起就边补边退(evictBodiesWhileLoading),
//     启动那串迁移读回来的先留在内存(一份正文最多多读一次小文件),启动收尾时(enableBodyEviction)再全部退回。
//   - 任何改写 / 挪走 / 删除某一首正文小文件的地方,动手前先 pinBodiesAt(那个路径, 新内容):把退回到这份文件、
//     新内容里又没有同样一块的正文先读回内存。拷在别处的旧条目(改之前留的快照)因此永远读得回原来的内容。
type bodyText struct {
	_ [0]func() // 放在最前:零长字段在末尾会让整个结构体多占 8 字节
	b *bodyBlob
}

// bodyField 正文在小文件(enrichBody)里是哪一块。
type bodyField uint8

const (
	bodyFieldLyrics bodyField = iota
	bodyFieldTr
	bodyFieldRoma
	bodyFieldYRC
	bodyFieldPlain
	bodyFieldBG
	bodyFieldCount
)

type bodyBlob struct {
	sum  [2]uint64 // 两个种子的 maphash:只在本进程里比较,不落盘
	n    int
	text atomic.Pointer[string] // nil = 已退回,内容在 loc 指的小文件里
	loc  atomic.Pointer[bodyLoc]
	crc  uint32        // 内容的 CRC32(IEEE),落盘的校验值和指纹由它合成,不用读正文(crccombine.go)
	fact atomic.Uint32 // 内容标记,见 bodyfacts.go
}

// bodyLoc 一块退回的正文在哪:file 那份小文件的 field 块。
type bodyLoc struct {
	file  bodyPath
	field bodyField
}

// bodyPath 一份小文件的路径,紧凑写法:文件夹全库共用一份,文件名(decisionSidecarName 的 32 位十六进制)存成 16 字节。
// 几万份文件各留一整条路径字符串要多占几 MB。名字不是这个样子的整条路径放在 dir 里,name 全零。
type bodyPath struct {
	dir  unique.Handle[string]
	name [16]byte
}

func bodyPathOf(path string) bodyPath {
	var p bodyPath
	dir, base := filepath.Split(path)
	if name, ok := strings.CutSuffix(base, ".json"); ok && len(name) == 2*len(p.name) && strings.ToLower(name) == name {
		if _, err := hex.Decode(p.name[:], []byte(name)); err == nil && p.name != [16]byte{} {
			p.dir = unique.Make(dir)
			return p
		}
	}
	return bodyPath{dir: unique.Make(path)}
}

func (p bodyPath) String() string {
	if p.name == [16]byte{} {
		return p.dir.Value()
	}
	return p.dir.Value() + hex.EncodeToString(p.name[:]) + ".json"
}

var bodySeeds = [2]maphash.Seed{maphash.MakeSeed(), maphash.MakeSeed()}

func bodySum(s string) [2]uint64 {
	return [2]uint64{maphash.String(bodySeeds[0], s), maphash.String(bodySeeds[1], s)}
}

var (
	bodyInternMu sync.Mutex
	bodyIntern   = map[uint64]weak.Pointer[bodyBlob]{} // 键是 sum[0];认不认得看整个 sum 和长度
	bodySweepAt  = bodySweepMin                        // bodyIntern 长到这么多就清一遍没人用的
)

const bodySweepMin = 4096

// sweepBodyInternLocked 去掉已经没人用的登记。攒到比上次剩下的多四分之一才清一遍,不给每块正文各挂一个回收钩子:
// 十万块正文的钩子要占好几 MB。调用方持 bodyInternMu。
func sweepBodyInternLocked() {
	for k, w := range bodyIntern {
		if w.Value() == nil {
			delete(bodyIntern, k)
		}
	}
	bodySweepAt = max(bodySweepMin, len(bodyIntern)+len(bodyIntern)/4)
}

// bt 一块正文。空串是零值;内容相同的共用一个 bodyBlob,已经退回的那份读得回来就不再常驻一份。
func bt(s string) bodyText {
	if s == "" {
		return bodyText{}
	}
	t, _ := internBody(s, func(b *bodyBlob) { b.text.Store(&s) })
	return t
}

// btFromSide 刚从 file 那份小文件的 field 块读出来的正文,记成就在那里。退回打开时不常驻:s 只在这次调用里用,
// 调用方可以复用它指的缓冲区;要常驻时拷一份。
func btFromSide(s []byte, file bodyPath, field bodyField) bodyText {
	if len(s) == 0 {
		return bodyText{}
	}
	text := unsafe.String(unsafe.SliceData(s), len(s))
	evict := bodyEvictionOn.Load()
	t, fresh := internBody(text, func(b *bodyBlob) {
		if evict {
			b.loc.Store(&bodyLoc{file: file, field: field}) // 进表之前就有位置:别的协程按内容取到它时读得回来
		} else {
			kept := strings.Clone(text)
			b.text.Store(&kept)
		}
	})
	if evict {
		t.noteFacts(text, field)
		if field == bodyFieldLyrics || field == bodyFieldYRC {
			noteAccents(t, text, field)
		}
	}
	if fresh && evict {
		registerBodyLocation(t.b, file)
	} else {
		locateBodyAt(t, file, field)
	}
	return t
}

// internBody 内容是 s 的那个 bodyBlob;没有就新建一个(fresh=true),fill 填上内容或位置之后才放进去重表。
func internBody(s string, fill func(*bodyBlob)) (t bodyText, fresh bool) {
	sum := bodySum(s)
	bodyInternMu.Lock()
	defer bodyInternMu.Unlock()
	if w, ok := bodyIntern[sum[0]]; ok {
		if b := w.Value(); b != nil && b.sum == sum && b.n == len(s) {
			return bodyText{b: b}, false
		}
	}
	b := &bodyBlob{sum: sum, n: len(s), crc: crcPieceOf(s).crc}
	fill(b)
	bodyIntern[sum[0]] = weak.Make(b)
	if len(bodyIntern) >= bodySweepAt {
		sweepBodyInternLocked()
	}
	return bodyText{b: b}, true
}

// piece 内容的校验值和字节数,不读文件。
func (t bodyText) piece() crcPiece {
	if t.b == nil {
		return crcPiece{}
	}
	return crcPiece{crc: t.b.crc, n: t.b.n}
}

func (t bodyText) IsZero() bool { return t.b == nil }

// Len 字节数,不读文件。
func (t bodyText) Len() int {
	if t.b == nil {
		return 0
	}
	return t.b.n
}

// Equal 内容是否相同,不读文件。
func (t bodyText) Equal(u bodyText) bool {
	if t.b == u.b {
		return true
	}
	if t.b == nil || u.b == nil {
		return false
	}
	return t.b.n == u.b.n && t.b.sum == u.b.sum
}

// EqualString 跟一段明文比,不读文件。
func (t bodyText) EqualString(s string) bool {
	if t.b == nil {
		return s == ""
	}
	return t.b.n == len(s) && t.b.sum == bodySum(s)
}

// String 取内容;读不回来(见 load)时是空串并记一行错误。要写盘、导出的地方用 load,别拿空串当真内容写下去。
func (t bodyText) String() string {
	s, _ := t.load()
	return s
}

// errBodyUnreadable 退回的正文读不回来:小文件读出错、被挪走,或者内容对不上。
var errBodyUnreadable = errors.New("lyrics body: evicted body could not be read back from its side file")

// load 取内容;退回的正文读不回来时报 errBodyUnreadable,不交回空串冒充「没有正文」。
func (t bodyText) load() (string, error) {
	b := t.b
	if b == nil {
		return "", nil
	}
	if p := b.text.Load(); p != nil {
		return *p, nil
	}
	if s, ok := readLocatedBody(b); ok {
		return s, nil
	}
	// 改写小文件之前会先把内容钉回内存(pinBodiesAt),读到新文件对不上时这里一定已经有了。
	if p := b.text.Load(); p != nil {
		return *p, nil
	}
	if l := b.loc.Load(); l != nil {
		slog.Error("lyrics bodies: evicted body could not be read back", "path", l.file.String(), "field", l.field)
	} else {
		slog.Error("lyrics bodies: evicted body has neither text nor a side file")
	}
	return "", errBodyUnreadable
}

// MarshalJSON 读不回来时报错,整份编码跟着失败(存盘这一次作罢、下次再存),不把空串写下去。
func (t bodyText) MarshalJSON() ([]byte, error) {
	s, err := t.load()
	if err != nil {
		return nil, err
	}
	return json.Marshal(s)
}

func (t *bodyText) UnmarshalJSON(data []byte) error {
	var s string
	if err := json.Unmarshal(data, &s); err != nil {
		return err
	}
	*t = bt(s)
	return nil
}

// resident 这块正文此刻是否常驻(测试和统计用)。
func (t bodyText) resident() bool { return t.b != nil && t.b.text.Load() != nil }

// ---- 定位 / 退回 / 钉住 ----

var (
	bodyRegMu sync.Mutex
	// bodyLocated 按小文件路径登记定位到它的正文;弱引用,条目和快照都不再拿着时自然消失。
	bodyLocated = map[bodyPath][]weak.Pointer[bodyBlob]{}
	// bodyEvictionOn 只有常驻引擎打开:定位的同时就退回。
	bodyEvictionOn atomic.Bool
	// bodyKeepReadBack 启动期间打开:读回来的那份小文件里的正文先留在内存,免得每道迁移都把全库小文件读一遍。
	bodyKeepReadBack atomic.Bool
)

// evictBodiesWhileLoading 常驻引擎加载主缓存之前调:补回的正文确认跟小文件一致就不常驻。
func evictBodiesWhileLoading() {
	bodyEvictionOn.Store(true)
	bodyKeepReadBack.Store(true)
}

func registerBodyLocation(b *bodyBlob, file bodyPath) {
	bodyRegMu.Lock()
	bodyLocated[file] = append(bodyLocated[file], weak.Make(b))
	bodyRegMu.Unlock()
}

// keepReadBack 把 path 那份小文件里登记着的正文都留在内存,到 enableBodyEviction 为止。
func keepReadBack(file bodyPath, body *enrichBody) {
	bodyRegMu.Lock()
	defer bodyRegMu.Unlock()
	for _, w := range bodyLocated[file] {
		b := w.Value()
		if b == nil || b.text.Load() != nil {
			continue
		}
		if l := b.loc.Load(); l != nil && l.file == file {
			if s := body.field(l.field); len(s) == b.n && bodySum(s) == b.sum {
				b.text.Store(&s)
			}
		}
	}
}

// locateBody 记下 t 的内容就在 path 的 field 块(调用方已确认逐字节相同)。退回打开时同时丢掉常驻的内容。
func locateBody(t bodyText, path string, field bodyField) {
	locateBodyAt(t, bodyPathOf(path), field)
}

func locateBodyAt(t bodyText, file bodyPath, field bodyField) {
	b := t.b
	if b == nil {
		return
	}
	if l := b.loc.Load(); l == nil || l.file != file || l.field != field {
		b.loc.Store(&bodyLoc{file: file, field: field})
		registerBodyLocation(b, file)
	}
	if bodyEvictionOn.Load() {
		b.text.Store(nil)
	}
}

// enableBodyEviction 打开退回,把已经定位过的正文全部退回。常驻引擎启动收尾时调一次。
func enableBodyEviction() {
	bodyKeepReadBack.Store(false)
	takeAccentNotes()
	bodyEvictionOn.Store(true)
	bodyRegMu.Lock()
	defer bodyRegMu.Unlock()
	for file, ws := range bodyLocated {
		live := ws[:0]
		for _, w := range ws {
			b := w.Value()
			if b == nil {
				continue
			}
			if l := b.loc.Load(); l != nil && l.file == file {
				b.text.Store(nil)
				live = append(live, w)
			}
		}
		if len(live) == 0 {
			delete(bodyLocated, file)
		} else {
			bodyLocated[file] = live
		}
	}
}

// pinBodiesAt 在改写 / 挪走 / 删除 path 之前调:定位在这份文件里的正文,next(新内容,nil = 文件要没了)里同一块
// 不是同样内容的,从现在的文件读回内存。同样内容的照旧定位在这里。返回 false = 要钉的读不回来(登记原样放回),
// 调用方这一次别改写、挪走、删除这份文件。
func pinBodiesAt(path string, next *enrichBody) bool {
	file := bodyPathOf(path)
	bodyRegMu.Lock()
	ws := bodyLocated[file]
	delete(bodyLocated, file)
	bodyRegMu.Unlock()
	dropBodyFileCache(path)
	if len(ws) == 0 {
		return true
	}
	var cur *enrichBody
	var keep []weak.Pointer[bodyBlob]
	for _, w := range ws {
		b := w.Value()
		if b == nil {
			continue
		}
		l := b.loc.Load()
		if l == nil || l.file != file {
			continue
		}
		if next != nil && (bodyText{b: b}).EqualString(next.field(l.field)) {
			keep = append(keep, w)
			continue
		}
		// 不再定位在这里:以后同一路径重新定位时要重新登记,覆盖前才钉得到。
		if b.text.Load() != nil {
			b.loc.Store(nil)
			continue
		}
		if cur == nil {
			var err error
			if cur, err = readEnrichBodyChecked(path); err != nil {
				noteFileErr("read", path, err)
			}
			if cur == nil {
				slog.Error("lyrics bodies: could not pin bodies before rewriting their side file", "path", path, "err", err)
				restoreBodyLocations(file, ws)
				return false
			}
		}
		s := cur.field(l.field)
		if len(s) != b.n || bodySum(s) != b.sum {
			slog.Error("lyrics bodies: side file changed under an evicted body", "path", path, "field", l.field)
			continue
		}
		b.text.Store(&s)
		b.loc.Store(nil)
	}
	if len(keep) > 0 {
		bodyRegMu.Lock()
		bodyLocated[file] = append(bodyLocated[file], keep...)
		bodyRegMu.Unlock()
	}
	return true
}

// restoreBodyLocations 钉不成时把还定位在 path 的登记放回去,下次改写之前还钉得到。
func restoreBodyLocations(file bodyPath, ws []weak.Pointer[bodyBlob]) {
	var back []weak.Pointer[bodyBlob]
	for _, w := range ws {
		if b := w.Value(); b != nil {
			if l := b.loc.Load(); l != nil && l.file == file {
				back = append(back, w)
			}
		}
	}
	if len(back) == 0 {
		return
	}
	bodyRegMu.Lock()
	bodyLocated[file] = append(bodyLocated[file], back...)
	bodyRegMu.Unlock()
}

// readLocatedBody 从退回的位置读回内容,摘要对得上才算数。
func readLocatedBody(b *bodyBlob) (string, bool) {
	l := b.loc.Load()
	if l == nil {
		return "", false
	}
	path := l.file.String()
	match := func(body *enrichBody) (string, bool) {
		if body == nil {
			return "", false
		}
		s := body.field(l.field)
		return s, len(s) == b.n && bodySum(s) == b.sum
	}
	if s, ok := match(cachedBodyFile(path)); ok {
		return s, true
	}
	bodyFileReads.Add(1)
	body, err := readEnrichBodyChecked(path)
	if err == nil && body == nil {
		_, err = os.Stat(path)
	}
	if err != nil {
		noteFileErr("read", path, err)
		return "", false
	}
	rememberBodyFile(path, body)
	if body != nil && bodyKeepReadBack.Load() {
		keepReadBack(l.file, body)
	}
	return match(body)
}

// bodyFileReads 退回的正文从小文件读回的次数(不算命中缓存的),每次整份存盘的日志行带上并清零:
// 一段时间里成千上万次就是有地方在逐条扫全库正文。
var bodyFileReads atomic.Int64

// ---- 最近读过的几份小文件 ----

// bodyFileCacheSize 解析结果留几份:同一首歌的几块正文常常前后脚被读,在放的那首每拍都读。命中时挪到最近,按最久没用的挤掉。
const bodyFileCacheSize = 32

var (
	bodyFileMu    sync.Mutex
	bodyFileOrder []string
	bodyFiles     = map[string]*enrichBody{}
)

func cachedBodyFile(path string) *enrichBody {
	bodyFileMu.Lock()
	defer bodyFileMu.Unlock()
	body := bodyFiles[path]
	if body != nil {
		touchBodyFileLocked(path)
	}
	return body
}

// touchBodyFileLocked 把 path 挪到最近用过的那一头。调用方持 bodyFileMu。
func touchBodyFileLocked(path string) {
	for i, p := range bodyFileOrder {
		if p == path {
			bodyFileOrder = append(append(bodyFileOrder[:i:i], bodyFileOrder[i+1:]...), path)
			return
		}
	}
}

func rememberBodyFile(path string, body *enrichBody) {
	if body == nil {
		return
	}
	bodyFileMu.Lock()
	defer bodyFileMu.Unlock()
	if _, ok := bodyFiles[path]; ok {
		touchBodyFileLocked(path)
	} else {
		bodyFileOrder = append(bodyFileOrder, path)
		if len(bodyFileOrder) > bodyFileCacheSize {
			delete(bodyFiles, bodyFileOrder[0])
			bodyFileOrder = bodyFileOrder[1:]
		}
	}
	bodyFiles[path] = body
}

func dropBodyFileCache(path string) {
	bodyFileMu.Lock()
	defer bodyFileMu.Unlock()
	if _, ok := bodyFiles[path]; !ok {
		return
	}
	delete(bodyFiles, path)
	for i, p := range bodyFileOrder {
		if p == path {
			bodyFileOrder = append(bodyFileOrder[:i:i], bodyFileOrder[i+1:]...)
			break
		}
	}
}

// field 小文件里的第 f 块。
func (b *enrichBody) field(f bodyField) string {
	switch f {
	case bodyFieldLyrics:
		return b.Lyrics
	case bodyFieldTr:
		return b.LyricsTr
	case bodyFieldRoma:
		return b.LyricsRoma
	case bodyFieldYRC:
		return b.LyricsYRC
	case bodyFieldPlain:
		return b.PlainLyrics
	case bodyFieldBG:
		return b.LyricsBG
	}
	return ""
}

// bodyFieldsOf 条目上六块正文,顺序同 bodyField。
func (e *enrichEntry) bodyFieldsOf() [bodyFieldCount]bodyText {
	return [bodyFieldCount]bodyText{e.Lyrics, e.LyricsTr, e.LyricsRoma, e.LyricsYRC, e.PlainLyrics, e.LyricsBG}
}

func (e *enrichEntry) setBodyFields(f *[bodyFieldCount]bodyText) {
	e.Lyrics, e.LyricsTr, e.LyricsRoma = f[bodyFieldLyrics], f[bodyFieldTr], f[bodyFieldRoma]
	e.LyricsYRC, e.PlainLyrics, e.LyricsBG = f[bodyFieldYRC], f[bodyFieldPlain], f[bodyFieldBG]
}

// bodySidePath dir 里 key 那份小文件的路径。
func bodySidePath(dir, key string) string { return filepath.Join(dir, decisionSidecarName(key)) }
