package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strings"
	"testing"
	"time"
)

// ---- 测试里现造 LevelDB 文件(只造读取器要认的那部分格式)----

type testLDBEntry struct {
	key     string
	seq     uint64
	value   string
	deleted bool
}

func testInternalKey(e testLDBEntry) []byte {
	typ := uint64(1)
	if e.deleted {
		typ = 0
	}
	tag := make([]byte, 8)
	binary.LittleEndian.PutUint64(tag, e.seq<<8|typ)
	return append([]byte(e.key), tag...)
}

// testBuildBlock 按 LevelDB 块格式编码(每条都当 restart 点,不做前缀共享 —— 读取器两种都得认,
// 前缀共享那一支由 testBuildSharedBlock 覆盖)。
func testBuildBlock(keys, values [][]byte, share bool) []byte {
	var b bytes.Buffer
	var restarts []uint32
	var prev []byte
	for i := range keys {
		shared := 0
		if share && i > 0 {
			for shared < len(prev) && shared < len(keys[i]) && prev[shared] == keys[i][shared] {
				shared++
			}
		} else {
			restarts = append(restarts, uint32(b.Len()))
		}
		b.Write(binary.AppendUvarint(nil, uint64(shared)))
		b.Write(binary.AppendUvarint(nil, uint64(len(keys[i])-shared)))
		b.Write(binary.AppendUvarint(nil, uint64(len(values[i]))))
		b.Write(keys[i][shared:])
		b.Write(values[i])
		prev = keys[i]
	}
	if len(restarts) == 0 {
		restarts = []uint32{0}
	}
	for _, r := range restarts {
		_ = binary.Write(&b, binary.LittleEndian, r)
	}
	_ = binary.Write(&b, binary.LittleEndian, uint32(len(restarts)))
	return b.Bytes()
}

// testSnappyLiteral 把一段字节编码成「全是 literal」的 Snappy 流 —— 合法的 Snappy,足够让读取器走一遍
// 解压那一支。copy 元素的解码由 TestSnappyDecodeCopies 单独钉。
func testSnappyLiteral(src []byte) []byte {
	out := binary.AppendUvarint(nil, uint64(len(src)))
	for len(src) > 0 {
		n := len(src)
		if n > 60 {
			n = 60
		}
		out = append(out, byte((n-1)<<2))
		out = append(out, src[:n]...)
		src = src[n:]
	}
	return out
}

// testWriteTable 写一个 SSTable:entries 按 internal key 排序后,每 perBlock 条一个数据块。
func testWriteTable(t *testing.T, path string, entries []testLDBEntry, perBlock int, compress bool) {
	t.Helper()
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].key != entries[j].key {
			return entries[i].key < entries[j].key
		}
		return entries[i].seq > entries[j].seq // 同一个 user key 新版本在前
	})
	testWriteTableInOrder(t, path, entries, perBlock, compress)
}

// testWriteTableInOrder 同上,但条目照给的次序写,不重排:造不按字节序排的库用。
func testWriteTableInOrder(t *testing.T, path string, entries []testLDBEntry, perBlock int, compress bool) {
	t.Helper()
	var file bytes.Buffer
	writeBlock := func(content []byte) (off, size uint64) {
		off = uint64(file.Len())
		typ := byte(0)
		if compress {
			content = testSnappyLiteral(content)
			typ = 1
		}
		file.Write(content)
		file.WriteByte(typ)
		file.Write([]byte{0, 0, 0, 0}) // CRC:读取器不校验
		return off, uint64(len(content))
	}
	var idxKeys, idxVals [][]byte
	for i := 0; i < len(entries); i += perBlock {
		end := i + perBlock
		if end > len(entries) {
			end = len(entries)
		}
		var ks, vs [][]byte
		for _, e := range entries[i:end] {
			ks = append(ks, testInternalKey(e))
			vs = append(vs, []byte(e.value))
		}
		off, size := writeBlock(testBuildBlock(ks, vs, true))
		idxKeys = append(idxKeys, ks[len(ks)-1]) // 分隔 key 直接用块里最后一个 key
		idxVals = append(idxVals, append(binary.AppendUvarint(nil, off), binary.AppendUvarint(nil, size)...))
	}
	metaOff, metaSize := writeBlock(testBuildBlock(nil, nil, false))
	idxOff, idxSize := writeBlock(testBuildBlock(idxKeys, idxVals, false))
	footer := make([]byte, 0, 48)
	footer = binary.AppendUvarint(footer, metaOff)
	footer = binary.AppendUvarint(footer, metaSize)
	footer = binary.AppendUvarint(footer, idxOff)
	footer = binary.AppendUvarint(footer, idxSize)
	footer = append(footer, make([]byte, 40-len(footer))...)
	footer = binary.LittleEndian.AppendUint64(footer, 0xdb4775248b80fb57)
	file.Write(footer)
	if err := os.WriteFile(path, file.Bytes(), 0o644); err != nil {
		t.Fatalf("写 SSTable: %v", err)
	}
}

// testWriteLog 写一个写前日志,每个 batch 一条 FULL 记录。
func testWriteLog(t *testing.T, path string, batches [][]testLDBEntry) {
	t.Helper()
	var file bytes.Buffer
	for _, batch := range batches {
		var b bytes.Buffer
		_ = binary.Write(&b, binary.LittleEndian, batch[0].seq)
		_ = binary.Write(&b, binary.LittleEndian, uint32(len(batch)))
		for _, e := range batch {
			if e.deleted {
				b.WriteByte(0)
				b.Write(binary.AppendUvarint(nil, uint64(len(e.key))))
				b.WriteString(e.key)
				continue
			}
			b.WriteByte(1)
			b.Write(binary.AppendUvarint(nil, uint64(len(e.key))))
			b.WriteString(e.key)
			b.Write(binary.AppendUvarint(nil, uint64(len(e.value))))
			b.WriteString(e.value)
		}
		hdr := make([]byte, 7)
		binary.LittleEndian.PutUint16(hdr[4:], uint16(b.Len()))
		hdr[6] = 1
		file.Write(hdr)
		file.Write(b.Bytes())
	}
	if err := os.WriteFile(path, file.Bytes(), 0o644); err != nil {
		t.Fatalf("写 .log: %v", err)
	}
}

// ---- 测试 ----

func TestLDBGetAcrossBlocksAndCompression(t *testing.T) {
	for _, compress := range []bool{false, true} {
		dir := t.TempDir()
		var entries []testLDBEntry
		for i := 0; i < 40; i++ {
			entries = append(entries, testLDBEntry{key: "k" + string(rune('a'+i%26)) + string(rune('0'+i/26)), seq: uint64(i + 1), value: "v" + string(rune('A'+i%26))})
		}
		testWriteTable(t, filepath.Join(dir, "000001.ldb"), entries, 7, compress)
		got := ldbGet(dir, [][]byte{[]byte("ka0"), []byte("kn0"), []byte("kz0"), []byte("kb1"), []byte("nope")})
		want := map[string]string{"ka0": "vA", "kn0": "vN", "kz0": "vZ", "kb1": "vB"}
		if len(got) != len(want) {
			t.Fatalf("compress=%v: 取到 %d 条,期望 %d: %q", compress, len(got), len(want), got)
		}
		for k, v := range want {
			if string(got[k]) != v {
				t.Errorf("compress=%v: %s = %q, 期望 %q", compress, k, got[k], v)
			}
		}
	}
}

// 同一个 key 散在 .ldb 和 .log 里:按 sequence 取最新;最新的是删除标记就当不存在。
func TestLDBGetNewestVersionWinsAndDeletesHide(t *testing.T) {
	dir := t.TempDir()
	testWriteTable(t, filepath.Join(dir, "000005.ldb"), []testLDBEntry{
		{key: "a", seq: 10, value: "旧"},
		{key: "b", seq: 11, value: "会被删"},
		{key: "c", seq: 12, value: "只在表里"},
	}, 2, false)
	// 一个已经被合并掉、还没来得及删的旧文件:里面同一个 key 的 sequence 更小,不该盖掉新值。
	testWriteTable(t, filepath.Join(dir, "000003.ldb"), []testLDBEntry{{key: "c", seq: 2, value: "更旧的残留"}}, 4, true)
	testWriteLog(t, filepath.Join(dir, "000009.log"), [][]testLDBEntry{
		{{key: "a", seq: 20, value: "新"}},
		{{key: "b", seq: 21, deleted: true}},
	})
	got := ldbGet(dir, [][]byte{[]byte("a"), []byte("b"), []byte("c")})
	if string(got["a"]) != "新" {
		t.Errorf("a = %q,期望 .log 里 sequence 更大的「新」", got["a"])
	}
	if _, ok := got["b"]; ok {
		t.Errorf("b 最新一版是删除标记,不该返回值: %q", got["b"])
	}
	if string(got["c"]) != "只在表里" {
		t.Errorf("c = %q", got["c"])
	}
}

// 同一个 user key 的新旧两版恰好跨了数据块边界:读取器要接着看下一块。
func TestLDBGetVersionsSpanningBlocks(t *testing.T) {
	dir := t.TempDir()
	testWriteTable(t, filepath.Join(dir, "000001.ldb"), []testLDBEntry{
		{key: "a", seq: 1, value: "a"},
		{key: "x", seq: 9, value: "新版"},
		{key: "x", seq: 3, value: "旧版"},
		{key: "z", seq: 2, value: "z"},
	}, 2, false) // 块一:a, x@9;块二:x@3, z
	if got := ldbGet(dir, [][]byte{[]byte("x")}); string(got["x"]) != "新版" {
		t.Errorf("x = %q,期望「新版」", got["x"])
	}
}

// 坏文件(被截断 / 不是 SSTable)跳过,不影响其它文件,也不 panic。
func TestLDBGetSkipsBrokenFiles(t *testing.T) {
	dir := t.TempDir()
	testWriteTable(t, filepath.Join(dir, "000001.ldb"), []testLDBEntry{{key: "ok", seq: 1, value: "好"}}, 4, false)
	_ = os.WriteFile(filepath.Join(dir, "000002.ldb"), []byte("这不是一个 SSTable"), 0o644)
	_ = os.WriteFile(filepath.Join(dir, "000003.log"), []byte{1, 2, 3, 4, 0xff, 0xff, 1}, 0o644)
	if got := ldbGet(dir, [][]byte{[]byte("ok")}); string(got["ok"]) != "好" {
		t.Errorf("坏文件不该连累好文件: %q", got)
	}
	if got := ldbGet(filepath.Join(dir, "no-such-dir"), [][]byte{[]byte("ok")}); len(got) != 0 {
		t.Errorf("目录不存在该返回空")
	}
}

// testWriteManifest 写 CURRENT 和一份只有开头那条记录的 MANIFEST,记录里第一个字段是排序规则的名字。
func testWriteManifest(t *testing.T, dir, comparator string) {
	t.Helper()
	edit := append([]byte{1, byte(len(comparator))}, comparator...)
	edit = append(edit, 2, 0, 3, 2, 4, 0) // 后面照例还有别的字段
	rec := append([]byte{0, 0, 0, 0, byte(len(edit)), 0, 1}, edit...)
	for name, b := range map[string][]byte{"CURRENT": []byte("MANIFEST-000007\n"), "MANIFEST-000007": rec} {
		if err := os.WriteFile(filepath.Join(dir, name), b, 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// testGreenbaseKeys 是 Spotify 库里的 key,次序照真库里的排法手写,不经被测的比较函数。
func testGreenbaseKeys() []string {
	seg := func(s string) string { return string(binary.AppendUvarint(nil, uint64(len(s)))) + s + "#" }
	return []string{
		"!cit#art#" + seg("tag") + seg("") + seg("x"),
		"!cit#art#" + seg("tag") + seg("a"),
		"!cit#art#" + seg("tag") + seg("a") + seg("x"), // 段少的在前
		"!col#col#" + seg("z"),
		"!col#col.trk#" + seg("a"),
		"!pl#slc#" + seg("spotify:collection:tracks"),              // 长度字节 0x19
		"!pl#slc#" + seg("spotify:list:"+strings.Repeat("m", 120)), // 长度 133,varint 两字节
		"!pl#slc#" + seg("spotify:list:popular-release-segments"),
		"!pl#slc#" + seg("spotify:playlist:37i9dQZF1DX0Aaer4Jzfgm"),
		"!pl#slc#" + seg("spotify:user:31yltk2jdofve6pudvdxy4whhmle"), // 长度字节比下一条大
		"!pl#slc#" + seg("spotify:user:spotify"),
		"!pl#slc#" + seg("spotify:user:spotify2"),
		"!xmeta#cache#" + seg("\x2a") + seg("spotify:track:0000000000000000000000"),
		"!xmeta#cache#" + seg("\xd2") + seg("spotify:episode:0000000000000000000000"),
		"!xmeta#cache#" + seg("\xd2") + seg("spotify:track:0000000000000000000000"),
		"#pl#slc#items#" + seg("spotify:album:3rR7KqSI17tLhJCmwkLhrU") + seg("spotify:list:recents:main"), // 长度字节比下一条大
		"#pl#slc#items#" + seg("spotify:track:1") + seg("spotify:playlist:2"),
		"#pl#slc#items#" + seg("spotify:track:12") + seg("spotify:album:1"),
		"/col#options#art#db_version",
	}
}

// Spotify 的库不按字节序排:按它的规则二分,每个 key 都查得到,没有的照样查不到。
func TestLDBGetFollowsSpotifyKeyOrder(t *testing.T) {
	keys := testGreenbaseKeys()
	for _, perBlock := range []int{1, 2, 5} {
		dir := t.TempDir()
		var entries []testLDBEntry
		for i, k := range keys {
			entries = append(entries, testLDBEntry{key: k, seq: uint64(i + 1), value: "v" + k})
		}
		testWriteTableInOrder(t, filepath.Join(dir, "000001.ldb"), entries, perBlock, true)
		missing := 0
		for _, k := range keys {
			if ldbGet(dir, [][]byte{[]byte(k)})[k] == nil {
				missing++
			}
		}
		if missing == 0 {
			t.Errorf("每块 %d 条:没有 MANIFEST 时按字节序查,这组 key 该有查不到的,否则测不出排序规则", perBlock)
		}
		testWriteManifest(t, dir, "greenbase.KeyComparator")
		batch := [][]byte{[]byte("!pl#slc#\x03abc#")}
		for _, k := range keys {
			if got := ldbGet(dir, [][]byte{[]byte(k)}); string(got[k]) != "v"+k {
				t.Errorf("每块 %d 条:单查 %q 得到 %q", perBlock, k, got[k])
			}
			batch = append(batch, []byte(k))
		}
		if got := ldbGet(dir, batch); len(got) != len(keys) {
			t.Errorf("每块 %d 条:一起查得到 %d 条,期望 %d", perBlock, len(got), len(keys))
		}
	}
}

// 一个 key 只在范围含着它的那个表文件里找:首尾两个 key 都算在内;文件换过(大小或时间变了)范围重读;认不出排序规则的库不筛。
func TestLDBTableRangeFilter(t *testing.T) {
	keys := testGreenbaseKeys()
	dir := t.TempDir()
	testWriteManifest(t, dir, "greenbase.KeyComparator")
	write := func(name string, ks []string, seq int) {
		var entries []testLDBEntry
		for i, k := range ks {
			entries = append(entries, testLDBEntry{key: k, seq: uint64(seq + i), value: name + k})
		}
		testWriteTableInOrder(t, filepath.Join(dir, name), entries, 2, true)
	}
	mid := len(keys) / 2
	write("000001.ldb", keys[:mid], 1)
	write("000002.ldb", keys[mid:], 100)
	var all [][]byte
	for _, k := range keys {
		all = append(all, []byte(k))
	}
	inTable := func(name string) []string {
		ents, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, e := range ents {
			if e.Name() == name {
				var out []string
				for _, k := range ldbKeysInTable(filepath.Join(dir, name), e, all, ldbGreenbaseCompare) {
					out = append(out, string(k))
				}
				return out
			}
		}
		t.Fatalf("没有 %s", name)
		return nil
	}
	if got := inTable("000001.ldb"); !slices.Equal(got, keys[:mid]) {
		t.Errorf("第一个表筛出 %q", got)
	}
	if got := inTable("000002.ldb"); !slices.Equal(got, keys[mid:]) {
		t.Errorf("第二个表筛出 %q", got)
	}
	for i, k := range keys {
		want := "000001.ldb" + k
		if i >= mid {
			want = "000002.ldb" + k
		}
		if got := ldbGet(dir, [][]byte{[]byte(k)}); string(got[k]) != want {
			t.Errorf("%q 得到 %q", k, got[k])
		}
	}
	write("000001.ldb", keys, 200)
	if got := inTable("000001.ldb"); !slices.Equal(got, keys) {
		t.Errorf("文件换过之后筛出 %q", got)
	}
	if got := ldbGet(dir, all); len(got) != len(keys) || string(got[keys[mid]]) != "000001.ldb"+keys[mid] {
		t.Errorf("换过的文件要按新内容查: %d 条", len(got))
	}
}

func TestLDBGreenbaseCompare(t *testing.T) {
	keys := testGreenbaseKeys()
	sign := func(n int) int { return min(1, max(-1, n)) }
	for i, a := range keys {
		for j, b := range keys {
			if got, want := sign(ldbGreenbaseCompare([]byte(a), []byte(b))), sign(i-j); got != want {
				t.Errorf("比较 %q 和 %q 得到 %d,期望 %d", a, b, got, want)
			}
		}
	}
	// 形状不对的段不越界,跟自己相等、跟别的不等。
	broken := []string{"", "!", "!a#", "!a#b#", "!a#b#\x05ab#", "!a#b#\x02ab", "!a#b#\x02ab#", "!a#b#\x02abc", "!a#b#\xff", "!a#b#\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01#"}
	for i, a := range broken {
		for j, b := range broken {
			if got := ldbGreenbaseCompare([]byte(a), []byte(b)); (got == 0) != (i == j) {
				t.Errorf("比较 %q 和 %q 得到 %d", a, b, got)
			}
		}
	}
}

// 排序规则的名字从 MANIFEST 开头读;别的库和读不出来的都按字节序。
func TestLDBComparatorName(t *testing.T) {
	for _, name := range []string{"greenbase.KeyComparator", "leveldb.BytewiseComparator"} {
		dir := t.TempDir()
		testWriteManifest(t, dir, name)
		if got := ldbComparatorName(dir); got != name {
			t.Errorf("得到 %q,期望 %q", got, name)
		}
		compare, known := ldbKnownCompare(ldbComparatorName(dir))
		if !known {
			t.Errorf("%s 该认得", name)
		}
		greenbase := compare([]byte("!a#b#\x02ab#"), []byte("!a#b#\x01b#")) < 0
		if want := name == "greenbase.KeyComparator"; greenbase != want {
			t.Errorf("%s:按段内容比 = %v,期望 %v", name, greenbase, want)
		}
	}
	for _, manifest := range [][]byte{nil, {1, 2, 3}, {0, 0, 0, 0, 9, 0, 1, 1, 200, 1, 'x'}, {0, 0, 0, 0, 3, 0, 1, 2, 1, 'x'}} {
		dir := t.TempDir()
		testWriteManifest(t, dir, "x")
		_ = os.WriteFile(filepath.Join(dir, "MANIFEST-000007"), manifest, 0o644)
		if got := ldbComparatorName(dir); got != "" {
			t.Errorf("坏的 MANIFEST %v 得到 %q", manifest, got)
		}
	}
	if got := ldbComparatorName(t.TempDir()); got != "" {
		t.Errorf("没有 CURRENT 得到 %q", got)
	}
}

func TestSnappyDecodeCopies(t *testing.T) {
	// "abcd" literal,然后 copy1(offset 4, len 8)→ "abcdabcd",合起来 "abcdabcdabcd"(重叠拷贝)。
	src := []byte{12, (4 - 1) << 2, 'a', 'b', 'c', 'd', 0x01 | (8-4)<<2, 4}
	got, err := snappyDecode(nil, src)
	if err != nil || string(got) != "abcdabcdabcd" {
		t.Fatalf("得到 %q, %v", got, err)
	}
	// copy2(offset 2, len 3)
	src = []byte{5, (2 - 1) << 2, 'x', 'y', 0x02 | (3-1)<<2, 2, 0}
	if got, err := snappyDecode(nil, src); err != nil || string(got) != "xyxyx" {
		t.Fatalf("copy2 得到 %q, %v", got, err)
	}
	// 长度对不上 / offset 越界:报错而不是 panic
	for _, bad := range [][]byte{{9, 0, 'a'}, {4, 0x01 | 0<<2, 9}} {
		if _, err := snappyDecode(nil, bad); err == nil {
			t.Errorf("%v 该报错", bad)
		}
	}
}

func fileSize(t *testing.T, path string) int64 {
	t.Helper()
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return st.Size()
}

// ldbScanner 跟每次从头全扫给一样的结果,没变的文件不再读;读不出来的文件不记住,写全了就认。
func TestLDBScannerMatchesFullScan(t *testing.T) {
	dir := t.TempDir()
	match := func(k []byte) bool { return bytes.HasPrefix(k, []byte("a")) }
	s := newLDBScanner(match)
	step := func(name string, wantReads int, want map[string]string) {
		t.Helper()
		before := s.reads
		got, full := s.scan(dir), ldbScan(dir, match)
		if !reflect.DeepEqual(got, full) {
			t.Errorf("%s: %v, 全扫 %v", name, got, full)
		}
		vals := map[string]string{}
		for k, v := range got {
			vals[k] = string(v.value)
		}
		if !reflect.DeepEqual(vals, want) {
			t.Errorf("%s: %v, want %v", name, vals, want)
		}
		if n := s.reads - before; n != wantReads {
			t.Errorf("%s: 读了 %d 个文件, want %d", name, n, wantReads)
		}
	}
	table := filepath.Join(dir, "000001.ldb")
	testWriteTable(t, table, []testLDBEntry{{key: "a1", seq: 1, value: "旧"}, {key: "a2", seq: 2, value: "二"}, {key: "b1", seq: 3, value: "别的"}}, 1, true)
	step("一个表", 1, map[string]string{"a1": "旧", "a2": "二"})
	step("没变", 0, map[string]string{"a1": "旧", "a2": "二"})
	sizeBefore := fileSize(t, table)
	testWriteTable(t, table, []testLDBEntry{{key: "a1", seq: 1, value: "古"}, {key: "a2", seq: 2, value: "二"}, {key: "b1", seq: 3, value: "别的"}}, 1, true)
	later := time.Now().Add(time.Minute)
	if err := os.Chtimes(table, later, later); err != nil || fileSize(t, table) != sizeBefore {
		t.Fatalf("要造一个大小没变、时间变了的: %v", err)
	}
	step("大小没变、时间变了", 1, map[string]string{"a1": "古", "a2": "二"})
	wal := filepath.Join(dir, "000002.log")
	testWriteLog(t, wal, [][]testLDBEntry{{{key: "a1", seq: 10, value: "新"}}})
	step("多了 .log", 1, map[string]string{"a1": "新", "a2": "二"})
	stale := filepath.Join(dir, "000009.ldb")
	testWriteTable(t, stale, []testLDBEntry{{key: "a1", seq: 5, value: "文件号靠后的旧版本"}}, 1, true)
	step("旧版本在后读到的文件里", 1, map[string]string{"a1": "新", "a2": "二"})
	if err := os.Remove(stale); err != nil {
		t.Fatal(err)
	}
	testWriteLog(t, wal, [][]testLDBEntry{{{key: "a1", seq: 10, value: "新"}}, {{key: "a2", seq: 11, deleted: true}}})
	step(".log 里删了一条", 1, map[string]string{"a1": "新"})
	half := filepath.Join(dir, "000003.ldb")
	if err := os.WriteFile(half, []byte("还没写完"), 0o600); err != nil {
		t.Fatal(err)
	}
	step("写到一半的表", 1, map[string]string{"a1": "新"})
	step("写到一半的不记住", 1, map[string]string{"a1": "新"})
	testWriteTable(t, half, []testLDBEntry{{key: "a3", seq: 20, value: "三"}}, 1, false)
	step("写全了", 1, map[string]string{"a1": "新", "a3": "三"})
	if err := os.Remove(wal); err != nil {
		t.Fatal(err)
	}
	step(".log 没了", 0, map[string]string{"a1": "古", "a2": "二", "a3": "三"})
	if len(s.files) != 2 {
		t.Errorf("不在的文件要忘掉: 还记着 %d 个", len(s.files))
	}
}

// 按前缀扫只读相关的数据块,结果跟每块都解的一样:两种排序规则、各种块大小、前缀落在库头库尾、排序规则认不出。
func TestLDBPrefixScanMatchesFullScan(t *testing.T) {
	spotify := testGreenbaseKeys()
	bytewise := slices.Clone(spotify)
	slices.Sort(bytewise)
	seg := func(s string) string { return string(binary.AppendUvarint(nil, uint64(len(s)))) + s + "#" }
	prefixes := []string{"!cit#art#" + seg("tag"), "!pl#slc#" + seg("spotify:user:spotify"), "!pl#slc#" + seg("nope"),
		"!xmeta#cache#" + seg("\xd2"), "!xmeta#cache#" + seg("\x2a"), "#pl#slc#items#" + seg("spotify:track:12"), "#zz#zz#zz#" + seg("a")}
	for _, c := range []struct {
		comparator string
		keys       []string
	}{{"greenbase.KeyComparator", spotify}, {"leveldb.BytewiseComparator", bytewise}, {"someone.elses.Order", spotify}} {
		for perBlock := 1; perBlock <= len(c.keys)+1; perBlock++ {
			dir := t.TempDir()
			testWriteManifest(t, dir, c.comparator)
			var entries []testLDBEntry
			for i, k := range c.keys {
				entries = append(entries, testLDBEntry{key: k, seq: uint64(2*i + 2), value: "新" + k}, testLDBEntry{key: k, seq: uint64(2*i + 1), value: "旧" + k})
			}
			testWriteTableInOrder(t, filepath.Join(dir, "000001.ldb"), entries, perBlock, perBlock%2 == 0)
			for _, p := range prefixes {
				got := newLDBPrefixScanner([]byte(p)).scan(dir)
				want := ldbScan(dir, func(k []byte) bool { return bytes.HasPrefix(k, []byte(p)) })
				if !reflect.DeepEqual(got, want) {
					t.Fatalf("%s,每块 %d 条,前缀 %q:得到 %d 条,整扫 %d 条", c.comparator, perBlock, p, len(got), len(want))
				}
			}
		}
	}
}

// 按前缀扫真的只解相关的块:别的数据块坏了也不碰。
func TestLDBPrefixScanSkipsOtherBlocks(t *testing.T) {
	dir := t.TempDir()
	testWriteManifest(t, dir, "leveldb.BytewiseComparator")
	var entries []testLDBEntry
	for i := range 40 {
		entries = append(entries, testLDBEntry{key: fmt.Sprintf("k%02d#", i), seq: uint64(i + 1), value: strings.Repeat("v", 50)})
	}
	path := filepath.Join(dir, "000001.ldb")
	testWriteTable(t, path, entries, 1, false)
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	st, _ := f.Stat()
	handles, err := ldbTableIndex(f, st.Size())
	if err != nil || len(handles) != 40 {
		t.Fatalf("索引 %d 条,%v", len(handles), err)
	}
	picked := newLDBPrefixScanner([]byte("k07#")).blockPicker(dir)(handles)
	if len(picked) != 2 || string(picked[0].sep) != "k07#" {
		t.Errorf("挑了 %d 块,期望只有 k07 和紧跟着的那块", len(picked))
	}
}
