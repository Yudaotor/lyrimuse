package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"io"
	"log"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// 给 App 读的**精简索引** + **按 key 的歌词正文小文件**。
//
// ## 为什么(App 常驻 290–380 MB)
//
// App 的 `EnrichCacheReader` 播放时靠主缓存的 mtime 发现新歌词,mtime 一变就在后台把整份
// `lyrimuse-enrich-cache.json`(107 MB)重新 JSONDecoder 一遍 —— 每次 0.5 秒以上的 CPU、外加一份整缓存
// 大小的临时内存;而换歌、预取后面几首、补译文、换封面都会写盘。可 App 真正要正文的只有一处:
// `lookup()` 取**当前这首**的歌词;其余几十处只用封面 / 链接 / 时长 / 解析标记这类元数据。主歌词 `lyrics`
// 也只在正文小文件里,精简条目用位图 32 记「有主歌词」(App 判有没有词认它);用到主歌词的地方(当前这首、
// 「歌词管理」点开的那一首和锁定开关比对的那几首)读正文小文件(15 章决策 24、29)。
//
// ## 两份文件
//
//   - `lyrimuse-enrich-index.json`:主缓存的每一条去掉 `lyrics_yrc` / `lyrics_roma` / `lyrics_tr` /
//     `plain_lyrics`(约 74 MB),加 `body_crc`。App 播放时解析这份(约 33 MB)。
//   - `lyrimuse-lyrics-bodies/<sha256(key) 前 32 位十六进制>.json`:`{"crc", "lyrics", "lyrics_tr",
//     "lyrics_roma", "lyrics_yrc", "plain_lyrics"}`,一首一个。App 取当前这首时读它,`crc` 跟索引那条的
//     `body_crc` 对不上就不用(退回整份主缓存),绝不拼出一份错的歌词。只在正文变了时重写(上次写出的
//     校验值记在 `enrichBodyCRCs`,启动时从磁盘上的旧索引种回来)。
//
// ## 主缓存也是精简形态
//
// 主缓存跟索引写的是**同一种**精简条目(正文小文件确认写好了的那些,见 `leanEnrichSnapshot`),四块正文
// 只在正文小文件里,加载时补回(enrichbodyload.go)。于是索引跟主缓存内容一样,不再单独编码、单独写一遍,
// 而是主缓存落盘之后做一个指向它的硬链接(`linkEnrichIndex`)。App 读哪一份都一样。
//
// 第一次把老格式(正文整块在主缓存里)改写成精简格式之前,原样留一份 `.full-format.bak`
// (`backupFullEnrichCacheOnce`)。
//
// ## 顺序与新鲜度
//
// 每次保存:判决旁路 → 正文小文件 → 主缓存 → 索引(索引**最后**落盘)。App 只在「索引存在、且不比主缓存
// 旧(容 5 秒)」时读索引,否则照旧读主缓存。主缓存只有引擎写(App 的「歌词管理」改动也是交给
// 引擎执行,见 enrichedit.go);引擎被重启之后 `refreshEnrichIndexAtStartup` 发现索引缺失或比
// 主缓存旧,重新生成。命令行子命令的保存同样会写这两份(它们也设了 enrichPath)。

// enrichBodyCRCs:上次写出的正文校验值(key → crc,0 = 没有正文、不写文件)。enrichSaveMu 保护;
// nil = 还没从磁盘上的索引种过。它说的是「盘上这份小文件就是这个校验值」:任何删掉正文小文件的地方,都要持着
// enrichSaveMu 把那个 key 记进 noteEnrichBodiesToRewrite,不然校验值不变时不再重写,主缓存写成精简条目、正文却
// 不在任何地方(见 09 章决策 444)。
var enrichBodyCRCs map[string]uint32

// enrichBodyCRCsDir:enrichBodyCRCs 记的是哪个目录里的文件。主缓存只在「小文件确认写好了」时才写精简条目
// (leanEnrichSnapshot),而这份记录就是那个「确认」:目录换了(测试 / 换了配置目录)还拿旧目录的记录,
// 新目录里一个文件都没写,主缓存却会写成精简条目,正文就丢了。所以目录一变就重新种。
var enrichBodyCRCsDir string

// enrichBodySanitizedCRCs:写正文小文件时换过非法 UTF-8 字节的那几首,记「内存里原样内容的校验值 → 文件里的校验值」。
// 内存里那份没变时按文件里的算,不每次保存都重写一遍。enrichSaveMu 保护。
var enrichBodySanitizedCRCs map[string]sanitizedBodyCRC

type sanitizedBodyCRC struct{ raw, file uint32 }

// enrichBodiesToRewrite:加载时正文小文件缺失或损坏的那几首(hydrateEnrichBodies 记下),下一次保存不管正文变没变都
// 重写。种回来的校验值只说明文件在,不说明它没坏;正文没变的话,坏掉的文件永远等不到重写。
var (
	enrichBodiesToRewriteMu sync.Mutex
	enrichBodiesToRewrite   map[string]bool
)

func noteEnrichBodiesToRewrite(keys map[string]bool) {
	if len(keys) == 0 {
		return
	}
	enrichBodiesToRewriteMu.Lock()
	defer enrichBodiesToRewriteMu.Unlock()
	if enrichBodiesToRewrite == nil {
		enrichBodiesToRewrite = map[string]bool{}
	}
	for k := range keys {
		enrichBodiesToRewrite[k] = true
	}
}

func takeEnrichBodiesToRewrite() map[string]bool {
	enrichBodiesToRewriteMu.Lock()
	defer enrichBodiesToRewriteMu.Unlock()
	keys := enrichBodiesToRewrite
	enrichBodiesToRewrite = nil
	return keys
}

func enrichIndexPath() string {
	if enrichPath == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(enrichPath), clientName+"-enrich-index.json")
}

func enrichBodiesDir() string {
	if enrichPath == "" {
		return ""
	}
	return enrichBodiesDirFor(enrichPath)
}

// enrichBodiesDirFor 跟主缓存 cachePath 同目录的正文小文件目录。只读加载(没有设 enrichPath)也要用。
func enrichBodiesDirFor(cachePath string) string {
	return filepath.Join(filepath.Dir(cachePath), clientName+"-lyrics-bodies")
}

// enrichBodyCRC 正文字段的校验值;全空为 0(没有正文就不写文件)。字段之间用 0x00 隔开,
// 免得「a|bc」和「ab|c」撞成同一个值。背景人声(LyricsBG)只在非空时接在五个字段后面算进去:没有背景
// 人声的条目校验值跟加这个字段之前一样,存量正文文件不用重写。App 侧 EnrichCacheSlim.bodyCRC 同一算法。
//
// 每次整份落盘都要给全部条目算一遍(几千条、上百 MB 正文),所以正文拷进池里复用的缓冲区再算,
// 别写成 hash.Write([]byte(s)):经接口调用的转换每次都在堆上复制一整份正文,实测一次落盘因此多分配
// 一百多 MB。见 09 章决策 112。
func enrichBodyCRC(e enrichEntry) uint32 {
	if e.Lyrics.IsZero() && e.LyricsTr.IsZero() && e.LyricsRoma.IsZero() && e.LyricsYRC.IsZero() && e.PlainLyrics.IsZero() &&
		e.LyricsBG.IsZero() {
		return 0
	}
	return bodyCRCOf([bodyFieldCount]string{e.Lyrics.String(), e.LyricsTr.String(), e.LyricsRoma.String(), e.LyricsYRC.String(),
		e.PlainLyrics.String(), e.LyricsBG.String()})
}

// bodyCRCOf 六块正文(顺序同 bodyField)的校验值,算法同 enrichBodyCRC;全空为 0。
func bodyCRCOf(fields [bodyFieldCount]string) uint32 {
	if fields == [bodyFieldCount]string{} {
		return 0
	}
	bp := enrichBodyCRCBufs.Get().(*[]byte)
	var c uint32
	n := len(fields)
	if fields[bodyFieldBG] == "" {
		n--
	}
	for _, s := range fields[:n] {
		b := append(append((*bp)[:0], s...), 0)
		c = crc32.Update(c, crc32.IEEETable, b)
		*bp = b
	}
	enrichBodyCRCBufs.Put(bp)
	if c != 0 {
		return c
	}
	return 1 // 极小概率算出 0,跟「没有正文」区分开
}

// sanitizeEnrichBody 把正文里的非法 UTF-8 字节换成 U+FFFD(跟 json 落盘的结果一样),并按换过的内容重算校验值;
// 没有非法字节时 changed=false。只查这次要写的那几首,别改成每次保存把全部正文都查一遍(那是每次多扫上百 MB)。
func sanitizeEnrichBody(b enrichBody) (enrichBody, bool) {
	changed := false
	for _, f := range []*string{&b.Lyrics, &b.LyricsTr, &b.LyricsRoma, &b.LyricsYRC, &b.PlainLyrics, &b.LyricsBG} {
		if !utf8.ValidString(*f) {
			*f = jsonSafeString(*f)
			changed = true
		}
	}
	if changed {
		b.CRC = bodyCRCOf(b.fields())
	}
	return b, changed
}

// enrichBodyCRCBufs:enrichBodyCRC 的拷贝缓冲区。加载时正文小文件是并发校验的,不能共用一块。
var enrichBodyCRCBufs = sync.Pool{New: func() any { b := make([]byte, 0, 64<<10); return &b }}

// enrichBodyCRCMemo 上次算校验值时每首的六块正文(按 bodyBlob 指针认)和结果。内容相同的正文共用一个 bodyBlob,
// 指针没变就是内容没变,直接用上次的值,不必把退回的正文读回来再算。调用方持 enrichSaveMu。
var enrichBodyCRCMemo map[string]bodyCRCMemo

type bodyCRCMemo struct {
	blobs [bodyFieldCount]*bodyBlob
	crc   uint32
}

func bodyBlobsOf(e *enrichEntry) (out [bodyFieldCount]*bodyBlob) {
	for i, t := range e.bodyFieldsOf() {
		out[i] = t.b
	}
	return out
}

// noteBodyCRC 记下 e 这六块正文的校验值是 crc(补正文时用文件里记的)。
func noteBodyCRC(k string, e *enrichEntry, crc uint32) {
	if enrichBodyCRCMemo == nil {
		enrichBodyCRCMemo = map[string]bodyCRCMemo{}
	}
	enrichBodyCRCMemo[k] = bodyCRCMemo{blobs: bodyBlobsOf(e), crc: crc}
}

func enrichBodyCRCMemoized(k string, e *enrichEntry) uint32 {
	blobs := bodyBlobsOf(e)
	if m, ok := enrichBodyCRCMemo[k]; ok && m.blobs == blobs {
		return m.crc
	}
	crc := enrichBodyCRC(*e)
	noteBodyCRC(k, e, crc)
	return crc
}

// locateEntryBodies 条目上跟 body(path 那份小文件)里同一块逐字节相同的正文,记成就在那里(见 bodytext.go)。
func locateEntryBodies(e *enrichEntry, path string, body *enrichBody) {
	for f, t := range e.bodyFieldsOf() {
		if !t.IsZero() && t.EqualString(body.field(bodyField(f))) {
			locateBody(t, path, bodyField(f))
		}
	}
}

// hasUnlocatedResidentBody 条目上有没有常驻、又没定位到哪份小文件的正文。
func hasUnlocatedResidentBody(e *enrichEntry) bool {
	for _, t := range e.bodyFieldsOf() {
		if t.b != nil && t.b.text.Load() != nil && t.b.loc.Load() == nil {
			return true
		}
	}
	return false
}

// fields 小文件里的六块正文,顺序同 bodyField。
func (b *enrichBody) fields() [bodyFieldCount]string {
	return [bodyFieldCount]string{b.Lyrics, b.LyricsTr, b.LyricsRoma, b.LyricsYRC, b.PlainLyrics, b.LyricsBG}
}

// enrichBodyLocateTried:校验值没变、却有常驻又没定位的正文时,对着小文件试过定位的那份校验值。调用方持 enrichSaveMu。
var enrichBodyLocateTried map[string]uint32

// enrichBodyOf 条目这六块正文拼成小文件的内容;退回的正文读不回来时报错。
func enrichBodyOf(e enrichEntry, crc uint32) (enrichBody, error) {
	body := enrichBody{CRC: crc}
	for _, f := range []struct {
		dst *string
		src bodyText
	}{{&body.Lyrics, e.Lyrics}, {&body.LyricsTr, e.LyricsTr}, {&body.LyricsRoma, e.LyricsRoma},
		{&body.LyricsYRC, e.LyricsYRC}, {&body.PlainLyrics, e.PlainLyrics}, {&body.LyricsBG, e.LyricsBG}} {
		s, err := f.src.load()
		if err != nil {
			return enrichBody{}, err
		}
		*f.dst = s
	}
	return body, nil
}

// enrichBody 是正文小文件的形状(App 侧 `EnrichCacheReader` 按同样的键读)。
type enrichBody struct {
	CRC         uint32 `json:"crc"`
	Lyrics      string `json:"lyrics,omitempty"`
	LyricsTr    string `json:"lyrics_tr,omitempty"`
	LyricsRoma  string `json:"lyrics_roma,omitempty"`
	LyricsYRC   string `json:"lyrics_yrc,omitempty"`
	PlainLyrics string `json:"plain_lyrics,omitempty"`
	LyricsBG    string `json:"lyrics_bg,omitempty"`
}

// enrichBodyFields 索引里去掉的几块正文各有没有:1 逐字 / 2 译文 / 4 罗马音 / 8 纯文本 / 16 背景人声 / 32 主歌词,128 恒置位 ——
// App(`EnrichCacheSlim.Fields`)靠「有 body_crc 却没有 body_fields」认出这个字段出现之前写的老索引。
func enrichBodyFields(e enrichEntry) uint8 {
	f := uint8(128)
	if !e.LyricsYRC.IsZero() {
		f |= 1
	}
	if !e.LyricsTr.IsZero() {
		f |= 2
	}
	if !e.LyricsRoma.IsZero() {
		f |= 4
	}
	if !e.PlainLyrics.IsZero() {
		f |= 8
	}
	if !e.LyricsBG.IsZero() {
		f |= 16
	}
	if !e.Lyrics.IsZero() {
		f |= 32
	}
	return f
}

// leanForIndex 索引里的那一条:去掉主歌词和几块大正文(逐字 / 译文 / 罗马音 / 纯文本 / 背景人声),记上校验值和位图。
// 没有正文(crc 0)的不记位图,也不去主歌词(crc 0 时主歌词本来就是空的)。
func leanForIndex(e enrichEntry, crc uint32) enrichEntry {
	e.dropStaleLyricsConfirmation()
	if crc != 0 {
		e.BodyFields = enrichBodyFields(e)
	}
	e.Lyrics, e.LyricsTr, e.LyricsRoma, e.LyricsYRC, e.PlainLyrics, e.LyricsBG = bodyText{}, bodyText{}, bodyText{}, bodyText{}, bodyText{}, bodyText{}
	e.BodyCRC = crc
	return e
}

// seedEnrichBodyCRCs 第一次保存前从磁盘上的旧索引种回「上次写出的校验值」,并去掉文件已经不在的那些
// (免得认为写过、其实没有)。调用方持 enrichSaveMu。
func seedEnrichBodyCRCs() {
	enrichBodyCRCs = map[string]uint32{}
	path, dir := enrichIndexPath(), enrichBodiesDir()
	if path == "" || dir == "" {
		return
	}
	b, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var idx map[string]struct {
		BodyCRC uint32 `json:"body_crc"`
	}
	if json.Unmarshal(b, &idx) != nil {
		return
	}
	for k, v := range idx {
		if v.BodyCRC == 0 {
			continue
		}
		if _, err := os.Stat(bodySidePath(dir, k)); err == nil {
			enrichBodyCRCs[k] = v.BodyCRC
		}
	}
}

// writeEnrichBodies 写正文有变化的那几首的小文件,返回全部 key 的校验值(给索引用)。调用方持 enrichSaveMu。
func writeEnrichBodies(snapshot map[string]enrichEntry) map[string]uint32 {
	crcs := make(map[string]uint32, len(snapshot))
	for k := range enrichBodyCRCMemo {
		if _, ok := snapshot[k]; !ok {
			delete(enrichBodyCRCMemo, k)
		}
	}
	for k, e := range snapshot {
		crc := enrichBodyCRCMemoized(k, &e)
		if s, ok := enrichBodySanitizedCRCs[k]; ok && s.raw == crc {
			crc = s.file
		}
		crcs[k] = crc
	}
	dir := enrichBodiesDir()
	if dir == "" {
		return crcs
	}
	if enrichBodyCRCs == nil || enrichBodyCRCsDir != dir {
		seedEnrichBodyCRCs()
		enrichBodyCRCsDir = dir
	}
	for k := range takeEnrichBodiesToRewrite() {
		delete(enrichBodyCRCs, k)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		slog.Error("lyrics bodies: mkdir", "err", err)
		return crcs
	}
	written, failed := 0, 0
	for k, crc := range crcs {
		if crc == 0 {
			continue
		}
		e := snapshot[k]
		if enrichBodyCRCs[k] == crc {
			// 被清洗过的那几块原文跟文件永远对不上:同一份校验值试过一次就不再每次存盘重读这份小文件。
			if hasUnlocatedResidentBody(&e) && enrichBodyLocateTried[k] != crc {
				path := bodySidePath(dir, k)
				if b, err := readEnrichBodyChecked(path); err == nil && b != nil && b.CRC == crc {
					locateEntryBodies(&e, path, b)
				}
				if enrichBodyLocateTried == nil {
					enrichBodyLocateTried = map[string]uint32{}
				}
				enrichBodyLocateTried[k] = crc
			}
			continue
		}
		body, err := enrichBodyOf(e, crc)
		if err == nil {
			// 校验值来自按 blob 指针的备忘,写之前按要写的内容核一遍:对不上就别把一份自相矛盾的小文件写下去。
			want := crc
			if s, ok := enrichBodySanitizedCRCs[k]; ok && s.file == crc {
				want = s.raw
			}
			if got := bodyCRCOf(body.fields()); got != want {
				err = fmt.Errorf("lyrics body CRC %08x does not match the expected %08x", got, want)
			}
		}
		if err != nil {
			failed++
			if failed == 1 {
				slog.Error("lyrics bodies: could not assemble the body to write", "key", k, "err", err)
			}
			continue
		}
		if fixed, changed := sanitizeEnrichBody(body); changed {
			if enrichBodySanitizedCRCs == nil {
				enrichBodySanitizedCRCs = map[string]sanitizedBodyCRC{}
			}
			// raw 按内存里的内容现算:crc 可能已经被上面换成了文件里的校验值(强制重写时会走到这里)。
			enrichBodySanitizedCRCs[k] = sanitizedBodyCRC{raw: enrichBodyCRC(e), file: fixed.CRC}
			body, crc = fixed, fixed.CRC
			crcs[k] = crc
			if enrichBodyCRCs[k] == crc {
				continue
			}
		}
		path := bodySidePath(dir, k)
		b, err := json.Marshal(body)
		if err == nil && !pinBodiesAt(path, &body) {
			err = errBodyUnreadable
		}
		if err == nil {
			err = writeFileAtomic(path, b)
		}
		if err != nil {
			failed++
			if failed == 1 {
				slog.Error("lyrics bodies: write", "key", k, "err", err)
			}
			continue
		}
		enrichBodyCRCs[k] = crc
		locateEntryBodies(&e, path, &body)
		written++
	}
	if written > 50 {
		log.Printf("lyrics bodies: wrote %d file(s)", written)
	}
	return crcs
}

// leanEnrichSnapshot 主缓存落盘的那一份:正文小文件确认写好了的条目(`enrichBodyCRCs` 记的正是这一次的
// 校验值)换成精简条目,其余(没有正文 / 小文件这次没写成)原样整块写 —— 正文绝不能只落在一个没写成的地方。
// 调用方持 enrichSaveMu,在 writeEnrichBodies 之后调。
func leanEnrichSnapshot(snapshot map[string]enrichEntry, crcs map[string]uint32) map[string]enrichEntry {
	out := make(map[string]enrichEntry, len(snapshot))
	for k, e := range snapshot {
		if crc := crcs[k]; crc != 0 && enrichBodyCRCs != nil && enrichBodyCRCs[k] == crc {
			e = leanForIndex(e, crc)
		}
		out[k] = e
	}
	return out
}

// enrichDiskFullFormat:这次加载时盘上的主缓存还有条目把正文整块写在里面(老格式)。enrichSaveMu 保护
// (加载时进程里还没有保存在跑)。
var enrichDiskFullFormat bool

// backupFullEnrichCacheOnce 第一次把老格式改写成精简格式之前,把盘上那份原样复制成 `.full-format.bak`
// (已经有了就不再写,不覆盖最早那一份)。返回 false = 备份没做成,这一次仍写完整格式,下次保存再试。
// 调用方持 enrichSaveMu。
func backupFullEnrichCacheOnce() bool {
	if !enrichDiskFullFormat {
		return true
	}
	backup := enrichPath + ".full-format.bak"
	if _, err := os.Stat(backup); err != nil {
		if !os.IsNotExist(err) {
			slog.Error("enrich cache: cannot check the full-format backup, keeping the full format", "err", err)
			return false
		}
		if err := copyFileAtomic(enrichPath, backup); err != nil {
			slog.Error("enrich cache: full-format backup failed, keeping the full format", "err", err)
			return false
		}
		log.Printf("enrich cache: backed up the full-format cache to %s before switching to lean entries", filepath.Base(backup))
	}
	enrichDiskFullFormat = false
	return true
}

// copyFileAtomic 流式复制到临时文件再改名,中途失败不留半份。
func copyFileAtomic(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp, err := os.CreateTemp(filepath.Dir(dst), filepath.Base(dst)+".tmp.*")
	if err != nil {
		return err
	}
	if _, err := io.Copy(tmp, in); err != nil {
		tmp.Close()
		os.Remove(tmp.Name())
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmp.Name())
		return err
	}
	if err := os.Rename(tmp.Name(), dst); err != nil {
		os.Remove(tmp.Name())
		return err
	}
	return nil
}

// linkEnrichIndex 让索引成为主缓存的硬链接:主缓存已经是精简形态,两份内容一样,不必再编码、再写一遍。
// 同一个 inode,mtime 天然一致,App 照旧按「索引不比主缓存旧」读它。文件系统不支持硬链接(或出了错)就
// 照旧单独写一份(`writeEnrichIndex`)。调用方持 enrichSaveMu,在主缓存改名落盘之后调。
func linkEnrichIndex(snapshot map[string]enrichEntry, crcs map[string]uint32) {
	path := enrichIndexPath()
	if path == "" {
		return
	}
	tmp := fmt.Sprintf("%s.tmp.link-%d-%d", path, os.Getpid(), time.Now().UnixNano())
	if err := os.Link(enrichPath, tmp); err == nil {
		if err := os.Rename(tmp, path); err == nil {
			return
		}
		os.Remove(tmp)
	}
	writeEnrichIndex(snapshot, crcs)
}

// writeEnrichIndex 写精简索引(流式,同 writeEnrichSnapshot 的格式)。调用方持 enrichSaveMu。
// 只在做不了硬链接时用(见 linkEnrichIndex)。
func writeEnrichIndex(snapshot map[string]enrichEntry, crcs map[string]uint32) {
	path := enrichIndexPath()
	if path == "" {
		return
	}
	// 只有正文小文件这次确实写成了的条目才换成精简形态、带上校验值(同 leanEnrichSnapshot):没写成的也记上新
	// 校验值的话,下一个进程从这份索引种回「已经写过」,写出指向旧正文文件的精简条目,加载时静默回退成旧内容。
	lean := make(map[string]enrichEntry, len(snapshot))
	for k, e := range snapshot {
		if crc := crcs[k]; crc != 0 && enrichBodyCRCs != nil && enrichBodyCRCs[k] == crc {
			e = leanForIndex(e, crc)
		}
		lean[k] = e
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp.*")
	if err != nil {
		slog.Error("enrich index: create temp", "err", err)
		return
	}
	if err := writeEnrichSnapshot(tmp, lean); err != nil {
		tmp.Close()
		os.Remove(tmp.Name())
		slog.Error("enrich index: write", "err", err)
		return
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmp.Name())
		slog.Error("enrich index: close", "err", err)
		return
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		os.Remove(tmp.Name())
		slog.Error("enrich index: rename", "err", err)
	}
}

// writeFileAtomic 写临时文件再改名。临时文件名是随机的:常驻进程和一次性命令(App 调的 search-lyrics 等)
// 会同时保存同一份缓存,固定的 `.tmp` 名会让一方把另一方写到一半的文件改名上位,读取时解析失败、整份缓存悄悄变空。
func writeFileAtomic(path string, b []byte) error {
	err := writeFileAtomicUnlogged(path, b)
	noteFileErr("write", path, err)
	return err
}

// writeFileAtomicUnlogged 同 writeFileAtomic,失败不记日志。缓存目录被删掉了就建回来再写一次(recreateCacheDirFor)。
func writeFileAtomicUnlogged(path string, b []byte) error {
	err := writeFileAtomicOnce(path, b)
	if err != nil && recreateCacheDirFor(path, err) {
		err = writeFileAtomicOnce(path, b)
	}
	return err
}

func writeFileAtomicOnce(path string, b []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp.*")
	if err != nil {
		return err
	}
	if _, err := tmp.Write(b); err != nil {
		tmp.Close()
		os.Remove(tmp.Name())
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmp.Name())
		return err
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		os.Remove(tmp.Name())
		return err
	}
	return nil
}

// removeStaleWriteTemps 删掉写 path 时(writeFileAtomic,或同样拿 `<文件名>.tmp.*` 起临时文件的保存)留下、
// 超过 olderThan 的临时文件:进程在改名之前没了(被杀、退出时没等写完、断电)就会留一个。只认这个文件名起的
// 临时文件,别的一概不碰。返回删了几个、腾出多少字节。
func removeStaleWriteTemps(path string, olderThan time.Duration) (removed int, freed int64) {
	matches, err := filepath.Glob(filepath.Join(filepath.Dir(path), filepath.Base(path)+".tmp.*"))
	if err != nil {
		return 0, 0
	}
	for _, m := range matches {
		info, err := os.Stat(m)
		if err != nil || info.IsDir() || time.Since(info.ModTime()) < olderThan {
			continue
		}
		if os.Remove(m) == nil {
			removed++
			freed += info.Size()
		}
	}
	return removed, freed
}

// enrichIndexOutdated 索引是 body_fields 出现之前写的(有校验值、没有位图):App 不拿它当精简快照,得重写。
func enrichIndexOutdated(path string) bool {
	b, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return true
	}
	return bytes.Contains(b, []byte(`"body_crc"`)) && !bytes.Contains(b, []byte(`"body_fields"`))
}

// refreshEnrichIndexAtStartup:索引缺失、比主缓存旧(App 改过主缓存会删掉它;老版本从没写过)或是老格式
// 就整份重写一遍(连带正文小文件),然后清掉没有对应条目的正文文件和歌曲实体同步的留底。常驻进程启动时调一次。
func refreshEnrichIndexAtStartup() {
	idx := enrichIndexPath()
	if idx == "" {
		return
	}
	mainInfo, err := os.Stat(enrichPath)
	if err != nil {
		return
	}
	if idxInfo, err := os.Stat(idx); err != nil || idxInfo.ModTime().Before(mainInfo.ModTime().Add(-time.Second)) ||
		enrichIndexOutdated(idx) {
		enrichMu.Lock()
		enrichDirty = true
		enrichMu.Unlock()
		saveEnrichCache()
		log.Printf("enrich index: regenerated for the app")
	}
	sweepKeyedDir(enrichBodiesDir(), "lyrics bodies")
	sweepKeyedDir(songSharePreDir(), "song entity pre")
}

// sweepKeyedDir 删掉按 key 命名(decisionSidecarName)的目录里没有对应条目的文件,以及写到一半留下的
// 临时文件。只在常驻进程启动时跑。扫的是正文小文件目录时,已经没有条目、却还记着校验值的 key 记进
// noteEnrichBodiesToRewrite(它们的文件这就要当孤儿删掉,同一个 key 带着同一份正文回来时要重写);整段持 enrichSaveMu,
// 清完之前没有保存能按旧记录跳过重写。
func sweepKeyedDir(dir, label string) {
	if dir == "" {
		return
	}
	names, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	enrichSaveMu.Lock()
	defer enrichSaveMu.Unlock()
	enrichMu.Lock()
	live := make(map[string]bool, len(enrichCache))
	for k := range enrichCache {
		live[decisionSidecarName(k)] = true
	}
	var gone map[string]bool
	if dir == enrichBodiesDir() {
		for k := range enrichBodyCRCs {
			if _, ok := enrichCache[k]; !ok {
				if gone == nil {
					gone = map[string]bool{}
				}
				gone[k] = true
			}
		}
	}
	enrichMu.Unlock()
	noteEnrichBodiesToRewrite(gone)
	removed := 0
	for _, n := range names {
		name := n.Name()
		stale := strings.Contains(name, ".json.tmp.")
		if n.IsDir() || (!stale && (!strings.HasSuffix(name, ".json") || live[name])) {
			continue
		}
		if !pinBodiesAt(filepath.Join(dir, name), nil) {
			continue
		}
		if os.Remove(filepath.Join(dir, name)) == nil {
			removed++
		}
	}
	if removed > 0 {
		log.Printf("%s: removed %d orphaned file(s)", label, removed)
	}
}
