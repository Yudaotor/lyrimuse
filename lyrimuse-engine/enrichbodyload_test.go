package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

func testFullEnrichEntries() enrichMap {
	return enrichMapOf(map[string]enrichEntry{
		"周杰伦|晴天|叶惠美": {CoverURL: "https://example.com/a.jpg", Lyrics: bt("[00:01.00]故事的小黄花"),
			LyricsTr: bt("[00:01.00]tr"), LyricsRoma: bt("[00:01.00]roma"), LyricsYRC: bt("[1000,500](1000,500,0)故"),
			LyricsSource: "netease", LyricsSourcesSeen: []string{"netease", "qq"},
			LyricsDecision: &lyricsDecision{Path: "first-resolve"}},
		"Coldplay|Yellow|Parachutes": {Lyrics: bt("[00:02.00]Look at the stars"), LyricsSource: "qq"},
		"方大同|手拖手|":                   {PlainLyrics: bt("纯文本"), Unknown: map[string]json.RawMessage{"future": json.RawMessage(`1`)}},
		"Nobody|Instrumental|":       {CoverURL: "https://example.com/b.jpg", Instrumental: true},
	})
}

// writeLeanForTest 按第二步要写的形状写:正文小文件 + 精简条目。
func writeLeanForTest(t *testing.T, full enrichMap, dir string) enrichMap {
	t.Helper()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	lean := newEnrichMap(0)
	for k, e := range full.all() {
		crc := enrichBodyCRC(e)
		if crc != 0 {
			writeTestBody(t, dir, k, enrichBody{CRC: crc, Lyrics: e.Lyrics.String(), LyricsTr: e.LyricsTr.String(),
				LyricsRoma: e.LyricsRoma.String(), LyricsYRC: e.LyricsYRC.String(), PlainLyrics: e.PlainLyrics.String()})
		}
		lean.set(k, leanForIndex(e, crc))
	}
	return lean
}

func writeTestBody(t *testing.T, dir, key string, b enrichBody) {
	t.Helper()
	data, err := json.Marshal(b)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, decisionSidecarName(key)), data, 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestHydrateEnrichBodiesRoundTrip(t *testing.T) {
	full := testFullEnrichEntries()
	dir := t.TempDir()
	lean := writeLeanForTest(t, full, dir)
	if !lean.at("周杰伦|晴天|叶惠美").LyricsYRC.IsZero() || lean.at("周杰伦|晴天|叶惠美").BodyCRC == 0 {
		t.Fatal("测试前提:精简条目不带逐字、带校验值")
	}
	st := hydrateEnrichBodies(lean, dir)
	if !reflect.DeepEqual(lean, full) {
		t.Errorf("补回正文之后跟完整条目不一致:\n got %#v\nwant %#v", lean, full)
	}
	if st.lean != 3 || st.restored != 3 || st.newer != 0 || st.missing != 0 {
		t.Errorf("stats = %+v", st)
	}
}

func TestHydrateEnrichBodiesLeavesFullEntriesAlone(t *testing.T) {
	full := testFullEnrichEntries()
	dir := t.TempDir()
	// 目录里有一份内容不同的小文件,但条目是完整格式(没有 body_crc):不看小文件。
	writeTestBody(t, dir, "Coldplay|Yellow|Parachutes", enrichBody{CRC: enrichBodyCRC(enrichEntry{Lyrics: bt("别的")}), Lyrics: "别的"})
	got := testFullEnrichEntries()
	if st := hydrateEnrichBodies(got, dir); st.lean != 0 || !reflect.DeepEqual(got, full) {
		t.Errorf("完整条目被改了: %+v", st)
	}
}

func TestHydrateEnrichBodiesMissingOrDamagedFile(t *testing.T) {
	full := testFullEnrichEntries()
	dir := t.TempDir()
	lean := writeLeanForTest(t, full, dir)
	if err := os.Remove(filepath.Join(dir, decisionSidecarName("周杰伦|晴天|叶惠美"))); err != nil {
		t.Fatal(err)
	}
	// 校验值对不上内容的小文件等于没有。
	writeTestBody(t, dir, "Coldplay|Yellow|Parachutes", enrichBody{CRC: 12345, Lyrics: "被截断的"})
	st := hydrateEnrichBodies(lean, dir)
	if st.missing != 2 || st.restored != 1 {
		t.Errorf("stats = %+v", st)
	}
	jay := lean.at("周杰伦|晴天|叶惠美")
	if !jay.Lyrics.IsZero() || !jay.LyricsYRC.IsZero() || !jay.LyricsTr.IsZero() || jay.BodyCRC != 0 || jay.BodyFields != 0 {
		t.Errorf("小文件缺失时正文(连主歌词)都没有、清掉校验值,等 lyrics/ 导入补回: %#v", jay)
	}
	if got := lean.at("Coldplay|Yellow|Parachutes").Lyrics; !got.IsZero() {
		t.Errorf("损坏的小文件不能拿来当正文: %q", got)
	}
	if !st.missingSet["周杰伦|晴天|叶惠美"] || !st.missingSet["Coldplay|Yellow|Parachutes"] {
		t.Errorf("缺失 / 损坏的两首都要记进补回名单: %v", st.missingSet)
	}
}

// 先写正文小文件、再写主缓存,两步之间被打断:小文件是新的,主缓存记的校验值是旧的。用小文件。
func TestHydrateEnrichBodiesPrefersNewerSideFile(t *testing.T) {
	full := testFullEnrichEntries()
	dir := t.TempDir()
	lean := writeLeanForTest(t, full, dir)
	newer := enrichEntry{Lyrics: bt("[00:02.00]Look at the stars (fixed)"), LyricsTr: bt("[00:02.00]看星星")}
	writeTestBody(t, dir, "Coldplay|Yellow|Parachutes", enrichBody{CRC: enrichBodyCRC(newer), Lyrics: newer.Lyrics.String(), LyricsTr: newer.LyricsTr.String()})
	st := hydrateEnrichBodies(lean, dir)
	if st.newer != 1 {
		t.Errorf("stats = %+v", st)
	}
	if got := lean.at("Coldplay|Yellow|Parachutes"); !got.Lyrics.Equal(newer.Lyrics) || !got.LyricsTr.Equal(newer.LyricsTr) {
		t.Errorf("没用更新的那份小文件: %#v", got)
	}
}

// 命令行子命令的只读加载也要补回正文,且不设 enrichPath(不会写盘)。
func TestLoadEnrichCacheReadOnlyHydratesLeanEntries(t *testing.T) {
	oldCache, oldPath := enrichCache, enrichPath
	t.Cleanup(func() { enrichCache, enrichPath = oldCache, oldPath })
	enrichPath = ""

	full := testFullEnrichEntries()
	cfg := t.TempDir()
	path := filepath.Join(cfg, clientName+"-enrich-cache.json")
	lean := writeLeanForTest(t, full, enrichBodiesDirFor(path))
	data, err := json.Marshal(lean)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	loadEnrichCacheReadOnly(path)
	if !reflect.DeepEqual(enrichCache, full) {
		t.Errorf("只读加载没补回正文:\n got %#v", enrichCache)
	}
	if enrichPath != "" {
		t.Error("只读加载不该设 enrichPath")
	}
}

// 只读元数据:精简条目的正文留空、元数据照有,待落盘小文件照样叠上(它比主缓存新时是完整条目)。
func TestLoadEnrichCacheMetaReadOnlySkipsBodiesKeepsPending(t *testing.T) {
	oldCache, oldPath := enrichCache, enrichPath
	t.Cleanup(func() { enrichCache, enrichPath = oldCache, oldPath })
	enrichPath = ""

	full := testFullEnrichEntries()
	cfg := t.TempDir()
	path := filepath.Join(cfg, clientName+"-enrich-cache.json")
	lean := writeLeanForTest(t, full, enrichBodiesDirFor(path))
	data, err := json.Marshal(lean)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
	var pendingKey string
	for k := range full.keys() {
		pendingKey = k
		break
	}
	pending, err := json.Marshal(enrichPendingFile{Entries: enrichMapOf(map[string]enrichEntry{pendingKey: full.at(pendingKey)})})
	if err != nil {
		t.Fatal(err)
	}
	pendingPath := enrichPendingPathFor(path)
	if err := os.WriteFile(pendingPath, pending, 0o644); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Minute)
	if err := os.Chtimes(pendingPath, later, later); err != nil {
		t.Fatal(err)
	}
	loadEnrichCacheMetaReadOnly(path)
	if !reflect.DeepEqual(enrichCache.at(pendingKey), full.at(pendingKey)) {
		t.Errorf("待落盘小文件没叠上: %#v", enrichCache.at(pendingKey))
	}
	for k, e := range full.all() {
		if k == pendingKey || e.Lyrics.IsZero() {
			continue
		}
		got := enrichCache.at(k)
		if !got.Lyrics.IsZero() {
			t.Errorf("%s: 只读元数据不该补回正文", k)
		}
		if got.LyricsSource != e.LyricsSource {
			t.Errorf("%s: 元数据丢了: %q != %q", k, got.LyricsSource, e.LyricsSource)
		}
	}
	if enrichPath != "" {
		t.Error("只读加载不该设 enrichPath")
	}
}
