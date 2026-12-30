package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestWriteJSONWithMapMatchesMarshal(t *testing.T) {
	for _, m := range []map[string]lyricsFileStamp{
		{},
		{"b <&> \"引号\".lrc": {Size: 1, ModNs: 2, CRC: 3}},
		{"b.lrc": {Size: 1}, "a\u2028.lrc": {}, "é.lrc": {CRC: 9}, `"files":{}`: {Size: 5}},
	} {
		whole := lyricsFileStateFile{Dir: `/x/"files":{}`, Files: m, WordFormats: []string{"yrc"}}
		want, err := json.Marshal(whole)
		if err != nil {
			t.Fatal(err)
		}
		head := whole
		head.Files = map[string]lyricsFileStamp{}
		var got bytes.Buffer
		if err := writeJSONWithMap(&got, head, "files", m); err != nil || got.String() != string(want) {
			t.Errorf("要跟整份编的一样(err=%v):\n%s\n%s", err, got.String(), want)
		}
		if err := writeJSONWithMap(&got, head, "nothing", m); err == nil {
			t.Error("没有这一项时要报错")
		}
	}
}

func seedTestTable() *songEntityTableFile {
	return &songEntityTableFile{Version: songEntityTableVersion, BuiltAt: 1_700_000_123,
		Songs: map[string]songEntityRecord{
			"s2": {Created: 5, Variants: []string{"A|<x>|1", "A|x|2"}, Share: []int{0, 2},
				more: `"duration_secs":[1,2.5],"evidence":[{"kind":"isrc","a":"A|\u003cx\u003e|1","b":"A|x|2","value":"US1"}]`},
			"s1": {Created: 7, Variants: []string{"B|y|1"}},
		},
		Vetoed:    []songVetoRecord{{Reason: "r", A: "a", B: "b"}},
		Redirects: map[string]string{"s0": "s1"}}
}

// 种子只留延续要看的几样,记下的摘要要跟按那份表算出来的一样(一样就不重写文件)。
func TestReadSongEntityTableSeed(t *testing.T) {
	saved := songEntityWritten
	t.Cleanup(func() { songEntityWritten = saved })
	path := filepath.Join(t.TempDir(), "t.json")
	table := seedTestTable()
	want, err := json.Marshal(table)
	if err != nil {
		t.Fatal(err)
	}
	var streamed bytes.Buffer
	if err := writeSongEntityTableTo(&streamed, table); err != nil || !bytes.Equal(streamed.Bytes(), want) {
		t.Fatalf("要跟整份编的一样(err=%v):\n%s\n%s", err, streamed.Bytes(), want)
	}
	zero := *table
	zero.BuiltAt = 0
	zeroRaw, _ := json.Marshal(&zero)
	digest, err := songEntityTableDigest(table)
	if err != nil || digest != sha256.Sum256(zeroRaw) {
		t.Errorf("摘要按 built_at 是 0 算: err=%v", err)
	}

	read := func(raw string) *songEntityTableFile {
		t.Helper()
		songEntityWritten.path, songEntityWritten.digest = "", [sha256.Size]byte{}
		if err := os.WriteFile(path, []byte(raw), 0o600); err != nil {
			t.Fatal(err)
		}
		return readSongEntityTableSeed(path)
	}
	got := read(string(want))
	if got == nil || got.BuiltAt != table.BuiltAt || !reflect.DeepEqual(got.Songs, map[string]songEntityRecord{
		"s2": {Created: 5, Variants: []string{"A|<x>|1", "A|x|2"}, Share: []int{0, 2}}, "s1": {Created: 7, Variants: []string{"B|y|1"}}}) || !maps.Equal(got.Redirects, table.Redirects) {
		t.Errorf("种子: %+v", got)
	}
	if songEntityWritten.path != path || songEntityWritten.digest != digest {
		t.Error("读种子时记下的摘要要跟那份表算出来的一样")
	}
	// 键的先后不是自己写的那样:照样读得出,只是不记摘要(下次多写一遍)。
	if read(fmt.Sprintf(`{"songs":{},"version":%d,"built_at":3}`, songEntityTableVersion)) == nil {
		t.Error("键的先后不同也要读得出")
	}
	if songEntityWritten.path != "" {
		t.Error("认不出开头时不记摘要")
	}
	for name, raw := range map[string]string{"截断": string(want[:len(want)-9]), "后面还有东西": string(want) + "{}", "空文件": "", "不是对象": "[]",
		"别的版本": strings.Replace(string(want), `{"version":`, `{"version":9`, 1), "一条坏了": strings.Replace(string(want), `"created":7`, `"created":"x"`, 1)} {
		if got := read(raw); got != nil || songEntityWritten.path != "" {
			t.Errorf("%s: 不该当种子,也不该记摘要: %+v", name, got)
		}
	}
	if readSongEntityTableSeed(filepath.Join(t.TempDir(), "none")) != nil {
		t.Error("没有文件时没有种子")
	}
}

// 用种子延续出来的实体表跟用整份旧表的一样。
func TestSongEntitySeedContinuesLikeWholeTable(t *testing.T) {
	saved := songEntityWritten
	t.Cleanup(func() { songEntityWritten = saved })
	src := &songEntitySource{cache: enrichMapOf(map[string]enrichEntry{
		"A|Song|One":    {DurationSecs: 200, ISRCs: []string{"USAAA1100001"}},
		"A|Song|Two":    {DurationSecs: 200.1, ISRCs: []string{"USAAA1100001"}},
		"B|Other|Three": {DurationSecs: 180},
	})}
	first := src.build().table(nil, nil, time.Unix(100, 0))
	live := slices.Sorted(maps.Keys(first.Songs))[0]
	first.Redirects = map[string]string{"s_older": live, "s_lost": "s_nowhere"}
	path := filepath.Join(t.TempDir(), "t.json")
	raw, _ := json.Marshal(first)
	if err := os.WriteFile(path, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	now := time.Unix(900, 0)
	whole, seeded := src.build().table(readSongEntityTable(path), nil, now), src.build().table(readSongEntityTableSeed(path), nil, now)
	if !reflect.DeepEqual(whole, seeded) || seeded.Redirects["s_older"] != live || seeded.Redirects["s_lost"] != "" || seeded.Songs[live].Created != first.Songs[live].Created {
		t.Errorf("两份要一样,id、建立时刻、重定向都延续:\n%+v\n%+v", whole, seeded)
	}
}

// 边编边写的原子写:写到一半报错时原来的文件原样留着,也不留临时文件。
func TestWriteFileAtomicFromKeepsOldOnError(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "x.json")
	if err := os.WriteFile(path, []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	broken := errors.New("broken")
	if err := writeFileAtomicFrom(path, func(w io.Writer) error {
		if _, err := w.Write(make([]byte, 200<<10)); err != nil {
			return err
		}
		return broken
	}); !errors.Is(err, broken) {
		t.Errorf("要把错误交回去: %v", err)
	}
	if b, _ := os.ReadFile(path); string(b) != "old" {
		t.Error("原来的文件不能动")
	}
	if files, _ := os.ReadDir(dir); len(files) != 1 {
		t.Errorf("不该留临时文件: %v", files)
	}
	if err := writeFileAtomicFrom(path, func(w io.Writer) error { _, err := io.WriteString(w, "new"); return err }); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(path); string(b) != "new" {
		t.Errorf("写成了要换上新内容: %q", b)
	}
}

// 一首歌的 id、时长、证据边在内存里是一段编好的 JSON:写出来要跟逐项放着时一样,读回来、取出来也一样。
func TestSongEntityRecordKeepsDetails(t *testing.T) {
	more := songEntityMore{IDs: songEntityIDSet{{ns: "isrc", ids: []songIDRecord{{ID: "US<1>", Level: "same"}}}, {ns: "qq", ids: []songIDRecord{{ID: "晴天", Level: "x"}, {ID: "b", Level: "y"}}}},
		DurationSecs: []float64{200.25, 201}, Evidence: []songEdgeRecord{{Kind: "isrc", A: "a|<b>|c", B: "d", Value: `"&`, CountOnly: true}}}
	usual := songEntityMore{DurationSecs: more.DurationSecs, Evidence: []songEdgeRecord{{Kind: "isrc", A: "a", B: "b", Value: "US1"}, {Kind: "qq_song", A: "\x01", B: "\x12\x1f"}}}
	for _, ns := range []string{songIDAppleSong, "apple_song_player", songIDISRC, songIDNeteaseSong, songIDQQSong} {
		for _, level := range []songIDLevel{songIDSearched, songIDVerified, songIDPlayer} {
			usual.IDs.add(ns, songIDRecord{ID: ns + level.String(), Level: level.String()})
		}
	}
	if enc, err := usual.encode(); err != nil || strings.Contains(enc, `"level"`) || strings.Contains(enc, `"evidence"`) || strings.Contains(enc, `":[{"id"`) {
		t.Errorf("常见的几样该全缩写掉(err=%v): %q", err, enc)
	}
	for name, m := range map[string]songEntityMore{"都有": more, "都没有": {}, "只有时长": {DurationSecs: more.DurationSecs}, "常见的": usual} {
		want, err := json.Marshal(struct {
			Created      int64            `json:"created"`
			Variants     []string         `json:"variants"`
			Share        []int            `json:"share,omitempty"`
			IDs          songEntityIDSet  `json:"ids,omitempty"`
			DurationSecs []float64        `json:"duration_secs,omitempty"`
			Evidence     []songEdgeRecord `json:"evidence,omitempty"`
		}{3, []string{"a|<b>|c"}, []int{1}, m.IDs, m.DurationSecs, m.Evidence})
		if err != nil {
			t.Fatal(err)
		}
		enc, err := m.encode()
		if err != nil {
			t.Fatal(err)
		}
		rec := songEntityRecord{Created: 3, Variants: []string{"a|<b>|c"}, Share: []int{1}, more: enc}
		if got, err := json.Marshal(rec); err != nil || string(got) != string(want) {
			t.Errorf("%s 写出来(err=%v):\n%s\n%s", name, err, got, want)
		}
		var back songEntityRecord
		if err := json.Unmarshal(want, &back); err != nil || !reflect.DeepEqual(back, rec) {
			t.Errorf("%s 读回来(err=%v): %+v", name, err, back)
		}
		if got := rec.details(); !reflect.DeepEqual(got, m) {
			t.Errorf("%s 取出来: %+v", name, got)
		}
	}
}
