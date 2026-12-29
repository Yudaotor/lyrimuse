package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

// 只读的 LevelDB 取数:给定一个 LevelDB 目录和一组 key,返回每个 key 当前的值。
//
// ## 为什么自己写
//
// 引擎主包零外部依赖(同 plistxml.go / exec sqlite3 那几处的理由),而 Go 标准库既没有
// LevelDB 也没有 Snappy。要读的是别的 App(Spotify)正在用的库,所以:
//
//   - **不开库、不抢锁**:LevelDB 的 LOCK 文件由 Spotify 持有,这里只按文件格式读 .ldb / .log
//     原始字节,不写任何东西。
//   - **只按 key 精确查**:SSTable 自带索引块,先读索引定位到可能含这个 key 的那一个数据块,
//     再解那一块,不把整个库(实测 27 万条、几十 MB)读进内存。
//   - **读的途中文件被合并掉是正常的**(Spotify 在跑,compaction 随时会发生):单个文件读失败就
//     跳过,整体仍按"尽力而为"返回;调用方拿不到就退回别的路径,不报错。
//
// ## 版本与删除
//
// 同一个 user key 可能同时出现在好几个文件里(新写入还在 .log、旧值在某个 .ldb 里等着被合并),
// 每条都带一个 sequence number,取最大的那条;最大的那条是删除标记就当作不存在。这里不读
// MANIFEST 判断哪些 .ldb 还"活着"——已经被合并掉、但还没来得及删的旧文件,它们里面的条目
// sequence 一定更小,按 sequence 取最新天然就把它们盖掉了。
//
// 有一个窗口是这条推理盖不住的:合并到最底层时删除标记会跟旧值一起被丢掉,要是列目录之后、打开文件之前
// 放删除标记的那个文件先被删了,旧文件里那条旧值就会被当成现值读出来。只是一瞬间的脏读(下一次读就对了),
// 读出来的也只是预取 / 队列这类提示性数据,认了这个窗口,不为它去解析 MANIFEST。
//
// ## 排序规则
//
// 二分索引块、在块里提前收住,都得按写这个库的程序的次序比 key。规则的名字在 MANIFEST 开头(见 ldbKnownCompare):
// 多数库按字节序,Spotify 的 primary.ldb 用它自己的 greenbase.KeyComparator(见 ldbGreenbaseCompare)。
//
// 格式依据:LevelDB 的 table_format.md / log_format.md;Snappy 的 format_description.txt。

// ldbMaxFileBytes:单个文件的读入上限。实测 Spotify 的 .ldb 在 2MB 上下,.log 也是 2MB 级;
// 64MB 防的是"文件异常膨胀"把内存吃光,不是格式约束。
const ldbMaxFileBytes = 64 << 20

// ldbValue 是查到的一个版本。
type ldbValue struct {
	seq     uint64
	value   []byte
	deleted bool
}

// ldbGet 在 dir 这个 LevelDB 目录里查 keys,返回 key → 当前值(不存在 / 已删除的不在结果里)。
func ldbGet(dir string, keys [][]byte) map[string][]byte {
	if len(keys) == 0 {
		return nil
	}
	want := make(map[string]bool, len(keys))
	sorted := make([][]byte, 0, len(keys))
	for _, k := range keys {
		if !want[string(k)] {
			want[string(k)] = true
			sorted = append(sorted, k)
		}
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	compare, known := ldbKnownCompare(ldbComparatorName(dir))
	sort.Slice(sorted, func(i, j int) bool { return compare(sorted[i], sorted[j]) < 0 })
	best := map[string]ldbValue{}
	keep := func(k []byte, v ldbValue) {
		if cur, ok := best[string(k)]; !ok || v.seq > cur.seq {
			best[string(k)] = v
		}
	}
	for _, e := range ents {
		name := e.Name()
		path := filepath.Join(dir, name)
		switch {
		case ldbIsTable(name):
			in := sorted
			if known {
				in = ldbKeysInTable(path, e, sorted, compare)
			}
			if len(in) == 0 {
				continue
			}
			// 读失败(被合并掉 / 格式不认识)就跳过这个文件
			_ = ldbSafely(path, func() error { return ldbTableLookup(path, in, compare, keep) })
		case strings.HasSuffix(name, ".log"):
			_ = ldbSafely(path, func() error { return ldbLogScan(path, func(k []byte) bool { return want[string(k)] }, keep) })
		}
	}
	out := make(map[string][]byte, len(best))
	for k, v := range best {
		if !v.deleted {
			out[k] = v.value
		}
	}
	return out
}

// ldbScan 取 dir 里所有 user key 满足 match 的当前版本(带 sequence;已删除的不在结果里)。给 key 事先拼不全的场合用
// (KKBOX 的 Local Storage key 里带着账号):每个数据块都要解一遍,只适合小库。同一个库要反复扫就留着 ldbScanner。
func ldbScan(dir string, match func([]byte) bool) map[string]ldbValue {
	return newLDBScanner(match).scan(dir)
}

// ldbScanner 反复扫同一个库时用:记住每个文件里满足 match 的条目,大小和修改时间都没变的文件不再读。.ldb 写完就不改,
// 正在跑的客户端几秒往 .log 追加一次,所以平时每次只重读 .log 和新合并出来的那几个 .ldb。结果跟每次全扫一样。
// 不并发安全,调用方自己持锁。
type ldbScanner struct {
	match func([]byte) bool
	seek  []byte // 见 newLDBPrefixScanner;空 = 每个数据块都看
	// reduce 非空时每条只留它给出的那部分值:扫描器常驻,整条值动辄几百字节。
	reduce func(key string, value []byte) []byte
	files  map[string]ldbScannedFile // 完整路径 → 上次扫出来的
	reads  int                       // 累计真读了几个文件,单测用
}

type ldbScannedFile struct {
	size    int64
	mod     time.Time
	entries map[string]ldbValue // 这个文件里每个 key 最新的那版,删除标记也留着
}

func newLDBScanner(match func([]byte) bool) *ldbScanner {
	return &ldbScanner{match: match, files: map[string]ldbScannedFile{}}
}

// newLDBPrefixScanner 只要 prefix 开头的 key 时用:.ldb 只解可能含有它们的那几个数据块,别的块不读。prefix 必须是连表名带
// 整段的写法(含段尾的 `#`),这样在 ldbKnownCompare 的两种次序里同前缀的 key 都是连着排的。
func newLDBPrefixScanner(prefix []byte) *ldbScanner {
	s := newLDBScanner(func(k []byte) bool { return bytes.HasPrefix(k, prefix) })
	s.seek = bytes.Clone(prefix)
	return s
}

func (s *ldbScanner) scan(dir string) map[string]ldbValue {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	pick := s.blockPicker(dir)
	best := map[string]ldbValue{}
	present := make(map[string]bool, len(ents))
	for _, e := range ents {
		path := filepath.Join(dir, e.Name())
		present[path] = true
		for k, v := range s.file(path, e, pick) {
			ldbKeepNewest(best, k, v)
		}
	}
	for path := range s.files {
		if filepath.Dir(path) == filepath.Clean(dir) && !present[path] {
			delete(s.files, path)
		}
	}
	for k, v := range best {
		if v.deleted {
			delete(best, k)
		}
	}
	return best
}

// blockPicker 给从索引块的分隔 key 里挑数据块的函数;每块都要看时为 nil。库用的排序规则认不出时也每块都看:次序不对会漏。
func (s *ldbScanner) blockPicker(dir string) func([]ldbIndexHandle) []ldbIndexHandle {
	if len(s.seek) == 0 {
		return nil
	}
	compare, known := ldbKnownCompare(ldbComparatorName(dir))
	if !known {
		return nil
	}
	return func(handles []ldbIndexHandle) []ldbIndexHandle {
		// 每块的 key 都不大于自己的分隔 key、大于前一块的:从第一个分隔 key ≥ seek 的块开始,到第一个分隔 key 已经不满足
		// match 的块(含)为止。
		start := sort.Search(len(handles), func(i int) bool { return compare(handles[i].sep, s.seek) >= 0 })
		end := start
		for end < len(handles) && s.match(handles[end].sep) {
			end++
		}
		return handles[start:min(end+1, len(handles))]
	}
}

// file 给一个文件里满足 match 的条目。读失败的(被合并掉、还没写完)不记,下次再读。
func (s *ldbScanner) file(path string, e os.DirEntry, pick func([]ldbIndexHandle) []ldbIndexHandle) map[string]ldbValue {
	table := ldbIsTable(e.Name())
	if !table && !strings.HasSuffix(e.Name(), ".log") {
		return nil
	}
	// 先取大小和时间再读:读的途中又写进来的,下次比对不上就会重读。
	info, statErr := e.Info()
	if statErr == nil {
		if f, ok := s.files[path]; ok && f.size == info.Size() && f.mod.Equal(info.ModTime()) {
			return f.entries
		}
	}
	s.reads++
	entries := map[string]ldbValue{}
	keep := func(k []byte, v ldbValue) {
		key := string(k)
		if s.reduce != nil && !v.deleted {
			v.value = s.reduce(key, v.value)
		}
		ldbKeepNewest(entries, key, v)
	}
	err := ldbSafely(path, func() error {
		if table {
			return ldbTableScan(path, s.match, pick, keep)
		}
		return ldbLogScan(path, s.match, keep)
	})
	if err != nil || statErr != nil {
		delete(s.files, path)
		return entries
	}
	s.files[path] = ldbScannedFile{size: info.Size(), mod: info.ModTime(), entries: entries}
	return entries
}

func ldbKeepNewest(best map[string]ldbValue, k string, v ldbValue) {
	if cur, ok := best[k]; !ok || v.seq > cur.seq {
		best[k] = v
	}
}

func ldbIsTable(name string) bool {
	return strings.HasSuffix(name, ".ldb") || strings.HasSuffix(name, ".sst")
}

// ldbSafely 读一个文件,解析里万一还有没挡住的越界就当这个文件读失败,不让它带走整个进程。
//
// 读的是别的 App 的库(Spotify / KKBOX / Amazon),不校验 CRC,坏文件和写到一半的 .log 是常态;
// 边界检查本身已经逐项挡了(见 ldbBlockEntries),这里是最后一道兜底 —— 一个越界 panic 会让
// 引擎崩溃,而坏的 .ldb 不会自己消失,每次换歌再崩一次。
func ldbSafely(path string, read func() error) (err error) {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("leveldb: %s is malformed (%v), skipping it", filepath.Base(path), r)
			err = fmt.Errorf("leveldb: malformed %s: %v", filepath.Base(path), r)
		}
	}()
	return read()
}

func ldbReadFile(path string) ([]byte, error) {
	st, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	if st.Size() > ldbMaxFileBytes {
		return nil, errors.New("leveldb: file too large")
	}
	return os.ReadFile(path)
}

// ---- SSTable ----

// ldbBlockHandle 是 (offset, size) 两个 varint。
func ldbBlockHandle(b []byte) (off, size uint64, rest []byte, ok bool) {
	off, n := binary.Uvarint(b)
	if n <= 0 {
		return 0, 0, nil, false
	}
	size, m := binary.Uvarint(b[n:])
	if m <= 0 {
		return 0, 0, nil, false
	}
	return off, size, b[n+m:], true
}

// ldbReadBlock 按位置读出一个块(按块尾的压缩类型决定要不要解 Snappy)。
//
// 用 ReadAt 只读这一块,不把整个文件读进来:一次换歌要查二十来个 2MB 的 .ldb,整份读就是每次
// 几十 MB 的 I/O,而实际用到的只有每个文件的尾部、索引块和命中的那一个数据块。
//
// 返回的内容在 buf 里,同一个 buf 下一次再读就被盖掉。
func ldbReadBlock(f io.ReaderAt, fileSize int64, off, size uint64, buf *ldbBlockBuf) ([]byte, error) {
	if off+size+5 > uint64(fileSize) || size > ldbMaxFileBytes { // 块后面跟 1 字节压缩类型 + 4 字节 CRC
		return nil, errors.New("leveldb: block out of range")
	}
	buf.raw = slices.Grow(buf.raw[:0], int(size)+1)[:size+1]
	if _, err := f.ReadAt(buf.raw, int64(off)); err != nil {
		return nil, err
	}
	raw, typ := buf.raw[:size], buf.raw[size]
	switch typ {
	case 0:
		return raw, nil
	case 1:
		out, err := snappyDecode(buf.plain, raw)
		if err == nil {
			buf.plain = out
		}
		return out, err
	}
	return nil, errors.New("leveldb: unknown block compression")
}

// ldbBlockBuf 读块用的两块缓冲(盘上原样、解压后)。一个文件几百上千块轮流用同一份。
type ldbBlockBuf struct{ raw, plain []byte }

// ldbBlockEntries 遍历一个块里的全部条目(key 前缀压缩,块尾是 restart 数组)。交给 fn 的 key 只在那一次调用里有效,要留就拷。
func ldbBlockEntries(b []byte, fn func(key, value []byte) bool) error {
	if len(b) < 4 {
		return errors.New("leveldb: short block")
	}
	nRestart := binary.LittleEndian.Uint32(b[len(b)-4:])
	end := len(b) - 4 - int(nRestart)*4
	if end < 0 {
		return errors.New("leveldb: bad restart count")
	}
	var key []byte
	i := 0
	for i < end {
		shared, n1 := binary.Uvarint(b[i:])
		if n1 <= 0 {
			return errors.New("leveldb: bad entry")
		}
		i += n1
		nonShared, n2 := binary.Uvarint(b[i:])
		if n2 <= 0 {
			return errors.New("leveldb: bad entry")
		}
		i += n2
		vlen, n3 := binary.Uvarint(b[i:])
		if n3 <= 0 {
			return errors.New("leveldb: bad entry")
		}
		i += n3
		// 逐项跟剩余字节比,不做加法:varint 能到 2^64,uint64(i)+nonShared+vlen 会回绕成小数、
		// 把这道检查绕过去,下面 int(nonShared) 变成负数就是切片越界 panic(坏文件 / 写到一半的 .log)。
		if i > end || shared > uint64(len(key)) || nonShared > uint64(end-i) || vlen > uint64(end-i)-nonShared {
			return errors.New("leveldb: entry out of range")
		}
		key = append(key[:shared], b[i:i+int(nonShared)]...)
		i += int(nonShared)
		value := b[i : i+int(vlen)]
		i += int(vlen)
		if !fn(key, value) {
			return nil
		}
	}
	return nil
}

// ldbSplitInternalKey 把 internal key 拆成 user key 与 (sequence, type)。
func ldbSplitInternalKey(ik []byte) (user []byte, seq uint64, typ byte, ok bool) {
	if len(ik) < 8 {
		return nil, 0, 0, false
	}
	tag := binary.LittleEndian.Uint64(ik[len(ik)-8:])
	return ik[:len(ik)-8], tag >> 8, byte(tag & 0xff), true
}

// ldbTableScan 把一个 SSTable 的数据块逐块解开,user key 满足 match 的都交给 keep(见 ldbScan)。pick 非空时只解它挑出来的块。
func ldbTableScan(path string, match func([]byte) bool, pick func([]ldbIndexHandle) []ldbIndexHandle, keep func([]byte, ldbValue)) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return err
	}
	// 每个数据块都要读时整份一次读进来,别按块(4KB)逐个发系统调用。
	var src io.ReaderAt = f
	if pick == nil && st.Size() <= ldbMaxFileBytes {
		data := make([]byte, st.Size())
		if _, err := io.ReadFull(f, data); err != nil {
			return err
		}
		src = bytes.NewReader(data)
	}
	handles, err := ldbTableIndex(src, st.Size())
	if err != nil {
		return err
	}
	if pick != nil {
		handles = pick(handles)
	}
	var buf ldbBlockBuf
	for _, h := range handles {
		blk, err := ldbReadBlock(src, st.Size(), h.off, h.size, &buf)
		if err != nil {
			continue
		}
		_ = ldbBlockEntries(blk, func(k, v []byte) bool {
			user, seq, typ, ok := ldbSplitInternalKey(k)
			if ok && match(user) {
				keep(append([]byte(nil), user...), ldbValue{seq: seq, value: append([]byte(nil), v...), deleted: typ == 0})
			}
			return true
		})
	}
	return nil
}

// ldbIndexHandle 是索引块里的一条:这个数据块的分隔 key 与它在文件里的位置。
type ldbIndexHandle struct {
	sep       []byte
	off, size uint64
}

// ldbTableIndex 读 SSTable 的尾部与索引块,交回全部数据块的位置(按这个库自己的 key 次序)。
func ldbTableIndex(f io.ReaderAt, size int64) ([]ldbIndexHandle, error) {
	if size < 48 {
		return nil, errors.New("leveldb: short table")
	}
	footer := make([]byte, 48)
	if _, err := f.ReadAt(footer, size-48); err != nil {
		return nil, err
	}
	if binary.LittleEndian.Uint64(footer[40:]) != 0xdb4775248b80fb57 {
		return nil, errors.New("leveldb: bad table magic")
	}
	_, _, rest, ok := ldbBlockHandle(footer) // metaindex,用不上
	if !ok {
		return nil, errors.New("leveldb: bad footer")
	}
	ioff, isize, _, ok := ldbBlockHandle(rest)
	if !ok {
		return nil, errors.New("leveldb: bad footer")
	}
	index, err := ldbReadBlock(f, size, ioff, isize, &ldbBlockBuf{})
	if err != nil {
		return nil, err
	}
	handles := make([]ldbIndexHandle, 0, len(index)/64)
	// 分隔 key 挨着放进 seps,不逐个分配;装不下时换一段新的,前面交出去的仍指着旧的那段。
	seps := make([]byte, 0, len(index))
	if err := ldbBlockEntries(index, func(k, v []byte) bool {
		user, _, _, ok := ldbSplitInternalKey(k)
		off, size, _, ok2 := ldbBlockHandle(v)
		if ok && ok2 {
			if len(seps)+len(user) > cap(seps) {
				seps = make([]byte, 0, max(len(index), len(user)))
			}
			at := len(seps)
			seps = append(seps, user...)
			handles = append(handles, ldbIndexHandle{sep: seps[at:len(seps):len(seps)], off: off, size: size})
		}
		return true
	}); err != nil {
		return nil, err
	}
	return handles, nil
}

// ---- 排序规则 ----

// ldbKnownCompare 按排序规则的名字给比较函数;known 为 false 是认不出(按字节序比,不保证跟库里的次序一致)。
func ldbKnownCompare(name string) (compare func(a, b []byte) int, known bool) {
	switch name {
	case "greenbase.KeyComparator":
		return ldbGreenbaseCompare, true
	case "leveldb.BytewiseComparator":
		return bytes.Compare, true
	}
	return bytes.Compare, false
}

// ldbComparatorName 读 CURRENT 指着的那份 MANIFEST 的开头:第一条记录的第一个字段(tag 1)就是排序规则的名字。
// 只读开头几百字节,MANIFEST 本身可以有几百 KB。读不出来为 ""。
func ldbComparatorName(dir string) string {
	currentPath := filepath.Join(dir, "CURRENT")
	current, err := os.ReadFile(currentPath)
	if err != nil {
		noteFileErr("read", currentPath, err)
		return ""
	}
	manifest := filepath.Join(dir, filepath.Base(strings.TrimSpace(string(current))))
	f, err := os.Open(manifest)
	if err != nil {
		noteFileErr("read", manifest, err)
		return ""
	}
	defer f.Close()
	head := make([]byte, 256)
	n, _ := io.ReadFull(f, head)
	const recordHeader = 7
	if n < recordHeader+2 || head[recordHeader] != 1 {
		return ""
	}
	name := head[recordHeader+1 : n]
	size, m := binary.Uvarint(name)
	if m <= 0 || size > uint64(len(name)-m) {
		return ""
	}
	return string(name[m : m+int(size)])
}

// ldbGreenbaseCompare 是 Spotify 的 greenbase.KeyComparator。key 由表名和若干段组成:`!库#表#` 或 `#库#表#索引#`,
// 后面每段是「varint 长度 + 内容 + `#`」。表名按字节比,各段依次只比内容,长度字节不参与;一边先完的排前面。
// 不是这种形状的 key(如 `/col#options#…`)整串按字节比。依据见 09 章决策 564。
func ldbGreenbaseCompare(a, b []byte) int {
	head := ldbGreenbaseHead(a)
	if head == 0 || len(b) < head || !bytes.Equal(a[:head], b[:head]) {
		return bytes.Compare(a, b)
	}
	ra, rb := a[head:], b[head:]
	for len(ra) > 0 && len(rb) > 0 {
		sa, na, ok1 := ldbGreenbaseSegment(ra)
		sb, nb, ok2 := ldbGreenbaseSegment(rb)
		if !ok1 || !ok2 {
			return bytes.Compare(ra, rb)
		}
		if c := bytes.Compare(sa, sb); c != 0 {
			return c
		}
		ra, rb = na, nb
	}
	return len(ra) - len(rb)
}

// ldbGreenbaseHead 给表名那一截的长度(含结尾的 `#`),不是这种 key 为 0。
func ldbGreenbaseHead(k []byte) int {
	if len(k) == 0 {
		return 0
	}
	names := 0
	switch k[0] {
	case '!':
		names = 2
	case '#':
		names = 3
	default:
		return 0
	}
	for i := 1; i < len(k); i++ {
		if k[i] == '#' {
			if names--; names == 0 {
				return i + 1
			}
		}
	}
	return 0
}

// ldbGreenbaseSegment 切下一段的内容,rest 是它后面的部分。
func ldbGreenbaseSegment(k []byte) (content, rest []byte, ok bool) {
	size, n := binary.Uvarint(k)
	if n <= 0 || size >= uint64(len(k)-n) || k[n+int(size)] != '#' {
		return nil, nil, false
	}
	end := n + int(size)
	return k[n:end], k[end+1:], true
}

// ldbTableRange 是一个 SSTable 的 key 范围:第一个 key 与最后一块的分隔 key(不小于表里任何 key)。size / mod 是读它时的文件属性。
type ldbTableRange struct {
	size        int64
	mod         time.Time
	first, last []byte
}

var (
	ldbRangeMu sync.Mutex
	ldbRanges  = map[string]ldbTableRange{} // 键是文件路径
)

// ldbRangeCap:最多记几个文件的范围,满了整份丢掉重记(合并掉的文件不逐个清)。
const ldbRangeCap = 2048

// ldbKeysInTable 从 sorted 里挑出可能在这个 SSTable 里的那一段(按 compare 的次序连着)。SSTable 写完就不再变,范围按大小和
// 修改时间记住,范围外的文件不用打开。只在认得这个库的排序规则时能用。范围读不出来就原样交回,由查找那一步去报错跳过。
func ldbKeysInTable(path string, e os.DirEntry, sorted [][]byte, compare func(a, b []byte) int) [][]byte {
	info, err := e.Info()
	if err != nil {
		return sorted
	}
	ldbRangeMu.Lock()
	r, ok := ldbRanges[path]
	ldbRangeMu.Unlock()
	if !ok || r.size != info.Size() || !r.mod.Equal(info.ModTime()) {
		r = ldbTableRange{size: info.Size(), mod: info.ModTime()}
		if err := ldbSafely(path, func() (err error) { r.first, r.last, err = ldbTableBounds(path); return err }); err != nil {
			return sorted
		}
		ldbRangeMu.Lock()
		if len(ldbRanges) >= ldbRangeCap {
			ldbRanges = map[string]ldbTableRange{}
		}
		ldbRanges[path] = r
		ldbRangeMu.Unlock()
	}
	lo := sort.Search(len(sorted), func(i int) bool { return compare(sorted[i], r.first) >= 0 })
	hi := sort.Search(len(sorted), func(i int) bool { return compare(sorted[i], r.last) > 0 })
	return sorted[lo:max(lo, hi)]
}

// ldbTableBounds 读一个 SSTable 的第一个 key 与最后一块的分隔 key。
func ldbTableBounds(path string) (first, last []byte, err error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, nil, err
	}
	handles, err := ldbTableIndex(f, st.Size())
	if err != nil {
		return nil, nil, err
	}
	if len(handles) == 0 {
		return nil, nil, errors.New("leveldb: empty table")
	}
	blk, err := ldbReadBlock(f, st.Size(), handles[0].off, handles[0].size, &ldbBlockBuf{})
	if err != nil {
		return nil, nil, err
	}
	found := false
	if err := ldbBlockEntries(blk, func(k, _ []byte) bool {
		if user, _, _, ok := ldbSplitInternalKey(k); ok {
			first, found = bytes.Clone(user), true
		}
		return false
	}); err != nil {
		return nil, nil, err
	}
	if !found {
		return nil, nil, errors.New("leveldb: no first key")
	}
	return first, bytes.Clone(handles[len(handles)-1].sep), nil
}

// ldbTableLookup 在一个 SSTable 里查 sorted 这些 key。compare 必须是写这个库时用的排序规则,用错了不报错、只会漏。
//
// 索引块的每一条是「≥ 该数据块最后一个 key 的分隔 key → 数据块位置」,按序排列。所以一个 key
// 只可能落在第一个分隔 key ≥ 它的那个块里 —— 同一个 user key 的多个版本恰好跨块时,会接着落进
// 后面的块,这里继续往后看,直到块的第一个 key 已经比它大为止。
func ldbTableLookup(path string, sorted [][]byte, compare func(a, b []byte) int, keep func([]byte, ldbValue)) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return err
	}
	size := st.Size()
	handles, err := ldbTableIndex(f, size)
	if err != nil {
		return err
	}
	// sorted 跟分隔 key 同一个次序,要看的块号只增不减:留着最近解开的那一块就够。
	var buf ldbBlockBuf
	var blk []byte
	decoded := -1
	for _, want := range sorted {
		start := sort.Search(len(handles), func(i int) bool { return compare(handles[i].sep, want) >= 0 })
		for bi := start; bi < len(handles); bi++ {
			if bi != decoded {
				decoded = -1
				if blk, err = ldbReadBlock(f, size, handles[bi].off, handles[bi].size, &buf); err != nil {
					break
				}
				decoded = bi
			}
			passed := false
			_ = ldbBlockEntries(blk, func(k, v []byte) bool {
				user, seq, typ, ok := ldbSplitInternalKey(k)
				if !ok {
					return true
				}
				switch c := compare(user, want); {
				case c == 0:
					keep(want, ldbValue{seq: seq, value: append([]byte(nil), v...), deleted: typ == 0})
				case c > 0:
					passed = true
					return false
				}
				return true
			})
			if passed {
				break
			}
		}
	}
	return nil
}

// ---- 写前日志(.log)----

// ldbLogScan 读一个写前日志:32KB 一块,每条物理记录 7 字节头(CRC 4 + 长度 2 + 类型 1),
// FULL / FIRST+MIDDLE*+LAST 拼成一条 WriteBatch,再拆出里面的 Put / Delete。
func ldbLogScan(path string, match func([]byte) bool, keep func([]byte, ldbValue)) error {
	data, err := ldbReadFile(path)
	if err != nil {
		return err
	}
	const blockSize = 32768
	var rec []byte
	for i := 0; i+7 <= len(data); {
		if left := blockSize - i%blockSize; left < 7 {
			i += left // 块尾不够放一个头,补零跳过
			continue
		}
		length := int(binary.LittleEndian.Uint16(data[i+4:]))
		typ := data[i+6]
		if i+7+length > len(data) {
			break // 写到一半的尾巴
		}
		payload := data[i+7 : i+7+length]
		i += 7 + length
		switch typ {
		case 1: // FULL
			ldbApplyBatch(payload, match, keep)
		case 2: // FIRST
			rec = append(rec[:0], payload...)
		case 3: // MIDDLE
			rec = append(rec, payload...)
		case 4: // LAST
			rec = append(rec, payload...)
			ldbApplyBatch(rec, match, keep)
			rec = rec[:0]
		}
	}
	return nil
}

// ldbApplyBatch 拆一条 WriteBatch:8 字节起始 sequence + 4 字节条数 + 若干 (type, key[, value])。
func ldbApplyBatch(b []byte, match func([]byte) bool, keep func([]byte, ldbValue)) {
	if len(b) < 12 {
		return
	}
	seq := binary.LittleEndian.Uint64(b)
	count := binary.LittleEndian.Uint32(b[8:])
	i := 12
	readSlice := func() ([]byte, bool) {
		n, m := binary.Uvarint(b[i:])
		// 不做加法,理由同 ldbBlockEntries。
		if m <= 0 || n > uint64(len(b)-i-m) {
			return nil, false
		}
		s := b[i+m : i+m+int(n)]
		i += m + int(n)
		return s, true
	}
	for c := uint32(0); c < count && i < len(b); c++ {
		typ := b[i]
		i++
		k, ok := readSlice()
		if !ok {
			return
		}
		var v []byte
		if typ == 1 {
			if v, ok = readSlice(); !ok {
				return
			}
		}
		if match(k) {
			keep(append([]byte(nil), k...), ldbValue{seq: seq + uint64(c), value: append([]byte(nil), v...), deleted: typ == 0})
		}
	}
}

// ---- Snappy(块格式,不是 framing 格式)----

// snappyDecode 解一段 Snappy 块:开头是解压后长度(varint),之后是 literal / copy 两类元素。结果写进 dst 的空间,不够才另分配。
func snappyDecode(dst, src []byte) ([]byte, error) {
	n, hdr := binary.Uvarint(src)
	if hdr <= 0 || n > ldbMaxFileBytes {
		return nil, errors.New("snappy: bad header")
	}
	// 头部声明的长度只当上限用、不照着预分配:几个字节的坏块也能声称自己解开有 64MB。
	// 真实数据的压缩比不会离谱,按输入的几倍起步,不够 append 自己会长。
	capHint := uint64(len(src)) * 4
	if capHint > n {
		capHint = n
	}
	dst = slices.Grow(dst[:0], int(capHint))
	for i := hdr; i < len(src); {
		tag := src[i]
		i++
		var length, offset int
		switch tag & 3 {
		case 0: // literal
			length = int(tag >> 2)
			if length >= 60 {
				nb := length - 59
				if i+nb > len(src) {
					return nil, errors.New("snappy: bad literal")
				}
				length = 0
				for k := 0; k < nb; k++ {
					length |= int(src[i+k]) << (8 * k)
				}
				i += nb
			}
			length++
			if i+length > len(src) {
				return nil, errors.New("snappy: literal out of range")
			}
			if uint64(len(dst)+length) > n {
				return nil, errors.New("snappy: output exceeds declared length")
			}
			dst = append(dst, src[i:i+length]...)
			i += length
			continue
		case 1:
			if i >= len(src) {
				return nil, errors.New("snappy: bad copy1")
			}
			length = int(tag>>2&7) + 4
			offset = int(tag>>5)<<8 | int(src[i])
			i++
		case 2:
			if i+2 > len(src) {
				return nil, errors.New("snappy: bad copy2")
			}
			length = int(tag>>2) + 1
			offset = int(binary.LittleEndian.Uint16(src[i:]))
			i += 2
		case 3:
			if i+4 > len(src) {
				return nil, errors.New("snappy: bad copy4")
			}
			length = int(tag>>2) + 1
			offset = int(binary.LittleEndian.Uint32(src[i:]))
			i += 4
		}
		if offset <= 0 || offset > len(dst) {
			return nil, errors.New("snappy: bad offset")
		}
		// copy 元素能把几个字节放大几十倍:不在途中按声明长度截住,坏块能先撑出远超 n 的缓冲才报错。
		if uint64(len(dst)+length) > n {
			return nil, errors.New("snappy: output exceeds declared length")
		}
		// 源和目标可能重叠(offset < length 表示重复一段):一次只拷已经写好的那一截。
		for from := len(dst) - offset; length > 0; {
			step := min(length, len(dst)-from)
			dst = append(dst, dst[from:from+step]...)
			length -= step
		}
	}
	if uint64(len(dst)) != n {
		return nil, errors.New("snappy: length mismatch")
	}
	return dst, nil
}
