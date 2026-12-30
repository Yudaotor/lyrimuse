package main

import (
	"bytes"
	"encoding/json"
	"iter"
	"maps"
	"slices"
	"unsafe"
)

// 主缓存在内存里的存法。enrichEntry 有一百多个字段、每条约 2KB,多数条目只用到其中三分之一;三万首的库光这些空位就
// 占几十 MB,每拷一次快照再占一份。enrichMap 里每条存成紧凑的 packedEntry,取出来时还原成 enrichEntry,
// 用的人看不出区别。见 15 章决策 221。
//
// 语义跟 map[string]enrichEntry 一样:赋值共用同一张表,零值可读不可写,并发读写照旧由调用方拿锁。

// enrichMap 歌词键 → 条目。
type enrichMap struct{ m map[string]*packedEntry }

func newEnrichMap(n int) enrichMap { return enrichMap{m: make(map[string]*packedEntry, n)} }

// enrichMapOf 把一份普通 map 装成 enrichMap。
func enrichMapOf(src map[string]enrichEntry) enrichMap {
	c := newEnrichMap(len(src))
	for k, e := range src {
		c.set(k, e)
	}
	return c
}

// at 取一条,没有就是零值。
func (c enrichMap) at(key string) enrichEntry {
	e, _ := c.get(key)
	return e
}

func (c enrichMap) get(key string) (enrichEntry, bool) {
	p, ok := c.m[key]
	if !ok {
		return enrichEntry{}, false
	}
	return p.unpack(), true
}

func (c enrichMap) has(key string) bool {
	_, ok := c.m[key]
	return ok
}

func (c enrichMap) set(key string, e enrichEntry) { c.m[key] = packEntry(&e) }

// share 把 from 里的 key 那一条放进来,两张表指着同一份。只是挑一批条目拿出锁外看的,用它,不要取出来再 set:那样每条重编一份。
func (c enrichMap) share(key string, from enrichMap) { c.m[key] = from.m[key] }

// briefAt 取一条,取到的跟 brief 一样只有标量字段和正文。
func (c enrichMap) briefAt(key string) (enrichEntry, bool) {
	p, ok := c.m[key]
	if !ok {
		return enrichEntry{}, false
	}
	return p.unpackPart(entryScalars), true
}

func (c enrichMap) del(key string) { delete(c.m, key) }

func (c enrichMap) size() int { return len(c.m) }

func (c enrichMap) isNil() bool { return c.m == nil }

// sortedKeys 全部键,按字典序。
func (c enrichMap) sortedKeys() []string { return slices.Sorted(maps.Keys(c.m)) }

func (c enrichMap) keys() iter.Seq[string] { return maps.Keys(c.m) }

// all 逐条过一遍。边走边改、边删的规矩跟 range map 一样。
func (c enrichMap) all() iter.Seq2[string, enrichEntry] {
	return func(yield func(string, enrichEntry) bool) {
		for k, p := range c.m {
			if !yield(k, p.unpack()) {
				return
			}
		}
	}
}

// brief 跟 all 一样逐条过,取出来的条目只有标量字段和正文:清单、表、判决一律是 nil,快得多、不产生垃圾。
// 只给反复整库扫、又不看那几样的地方用。取出来的不完整,写不回去(packEntry 会 panic),要改就先 at 取完整的一条。
func (c enrichMap) brief() iter.Seq2[string, enrichEntry] {
	return c.parts(entryScalars)
}

// lean 跟 all 一样逐条过,只是两槽判决一律是 nil。判决占一条的一大半,不看它的整库遍历用这个。取出来的同样写不回去。
func (c enrichMap) lean() iter.Seq2[string, enrichEntry] {
	return c.parts(entryNoVerdict)
}

// parts 整趟共用一个解码器。
func (c enrichMap) parts(part entryPart) iter.Seq2[string, enrichEntry] {
	return func(yield func(string, enrichEntry) bool) {
		d := new(entryCoder)
		for k, p := range c.m {
			e := enrichEntry{partial: true}
			d.decode(p.data, &e, part)
			p.bodiesInto(&e)
			if !yield(k, e) {
				return
			}
		}
	}
}

// matching 只取 keep 认的那些键。先看键再还原条目,按键挑少数几条时比 all 省得多。
func (c enrichMap) matching(keep func(key string) bool) iter.Seq2[string, enrichEntry] {
	return func(yield func(string, enrichEntry) bool) {
		for k, p := range c.m {
			if keep(k) && !yield(k, p.unpack()) {
				return
			}
		}
	}
}

// clone 一份快照。只拷指针表:条目建好就不再改,两边之后各改各的。
func (c enrichMap) clone() enrichMap { return enrichMap{m: maps.Clone(c.m)} }

// MarshalJSON 键按字典序,跟 encoding/json 写 map 一样。
func (c enrichMap) MarshalJSON() ([]byte, error) {
	if c.m == nil {
		return []byte("null"), nil
	}
	var b bytes.Buffer
	b.WriteByte('{')
	for i, k := range c.sortedKeys() {
		if i > 0 {
			b.WriteByte(',')
		}
		kb, err := json.Marshal(k)
		if err != nil {
			return nil, err
		}
		b.Write(kb)
		b.WriteByte(':')
		eb, err := json.Marshal(c.at(k))
		if err != nil {
			return nil, err
		}
		b.Write(eb)
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

func (c *enrichMap) UnmarshalJSON(b []byte) error {
	var m map[string]enrichEntry
	if err := json.Unmarshal(b, &m); err != nil {
		return err
	}
	if m == nil {
		c.m = nil
		return nil
	}
	*c = enrichMapOf(m)
	return nil
}

// packedEntry 内存里的一条:正文(摘要和位置)单放,其余的编成一段(entryCoder)。
// 建好之后不再改:换内容就换一份新的,所以拷一份指针表就是一份快照。
type packedEntry struct {
	data   string
	lyrics bodyText
	yrc    bodyText
	bodies *packedBodies // 少数条目才有的那几块,都没有就是 nil
	// details:判决里还带着候选明细(hasDecisionDetails),存盘时要拆到旁路文件。
	details bool
}

type packedBodies struct{ tr, roma, plain, bg bodyText }

const (
	// 超过 32 KB 的分配独占内存块,不跟别的对象混放。
	packedDataChunk    = 64 << 10
	packedEntriesChunk = 853 // 每块约 40 KB
)

// settle 把现有条目搬进几十 KB 一块的整块内存。启动时条目是夹在读盘、解析的临时对象中间一条条建的,临时对象收走之后,
// 它们各自钉着一块半空的内存,三万首的库光这些空位就有二十来 MB。条目的内容不变、指针全换,所以要赶在别处记下指针
// (songEntitySeen)之前做。一块里还剩一条在用就整块留着,之后换过的条目在旧块里的位置要到重启才收回。
func (c enrichMap) settle() {
	var data []byte
	var entries []packedEntry
	for k, p := range c.m {
		if len(entries) == cap(entries) {
			entries = make([]packedEntry, 0, packedEntriesChunk)
		}
		q := *p
		if n := len(q.data); n > 0 && n <= packedDataChunk/2 {
			if cap(data)-len(data) < n {
				data = make([]byte, 0, packedDataChunk)
			}
			from := len(data)
			data = append(data, q.data...)
			q.data = unsafe.String(&data[from], n)
		}
		entries = append(entries, q)
		c.m[k] = &entries[len(entries)-1]
	}
}

// settleEnrichCache 见 enrichMap.settle。只在常驻引擎的启动收尾调一次。
func settleEnrichCache() {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	enrichCache.settle()
}

func packEntry(e *enrichEntry) *packedEntry {
	if e.partial {
		panic("enrichMap: storing an entry read through brief() or lean()")
	}
	p := &packedEntry{data: encodeEntry(e), lyrics: e.Lyrics, yrc: e.LyricsYRC,
		details: hasDecisionDetails(e.LyricsDecision) || hasDecisionDetails(e.LyricsDecisionApplied)}
	if !e.LyricsTr.IsZero() || !e.LyricsRoma.IsZero() || !e.PlainLyrics.IsZero() || !e.LyricsBG.IsZero() {
		p.bodies = &packedBodies{tr: e.LyricsTr, roma: e.LyricsRoma, plain: e.PlainLyrics, bg: e.LyricsBG}
	}
	return p
}

func (p *packedEntry) unpack() (e enrichEntry) {
	decodeEntry(p.data, &e, entryWhole)
	p.bodiesInto(&e)
	return e
}

func (p *packedEntry) unpackPart(part entryPart) (e enrichEntry) {
	decodeEntry(p.data, &e, part)
	p.bodiesInto(&e)
	e.partial = true
	return e
}

func (p *packedEntry) bodiesInto(e *enrichEntry) {
	e.Lyrics, e.LyricsYRC = p.lyrics, p.yrc
	if b := p.bodies; b != nil {
		e.LyricsTr, e.LyricsRoma, e.PlainLyrics, e.LyricsBG = b.tr, b.roma, b.plain, b.bg
	}
}
