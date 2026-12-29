package main

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// 逐条读主缓存跟整份 json.Unmarshal 的结果一样:收下的内容一样,该当成坏文件的都当成坏文件。
func TestDecodeEnrichCacheMatchesUnmarshal(t *testing.T) {
	decision := `{"path":"round","winner":"qq","query_title":"t","sources_responded":["qq","kugou"]}`
	entry := func(extra string) string {
		return `{"ts":5,"cover_url":"https://c/1","lyrics":"[00:01.00]a","lyrics_source":"qq","lyrics_sources_seen":["qq","kugou"],` +
			`"lyrics_sources_enabled":["qq","kugou"],"lyrics_sources_skipped":["netease"]` + extra + `}`
	}
	good := map[string]string{
		"空对象":     `{}`,
		"几条共用内容":  `{"a\u0000t\u0000l":` + entry("") + `,"b":` + entry(`,"lyrics_decision":`+decision+`,"lyrics_decision_applied":`+decision) + `,"c":{}}`,
		"同名键后者算数": `{"a":` + entry(`,"song":"旧"`) + `,"a":{"ts":9}}`,
		"没见过的字段":  `{"a":` + entry(`,"zz_future":{"x":[1,2]}`) + `}`,
		"带空白和换行":  " {\n \"a\" : " + entry("") + " ,\n\"b\": {} }\n ",
		"条目是null": `{"a":null}`,
		"键里有转义":   `{"\u4e2d<b>\ud83c\udfb5":{"ts":1}}`,
	}
	for name, in := range good {
		var want map[string]enrichEntry
		if err := json.Unmarshal([]byte(in), &want); err != nil {
			t.Fatalf("%s:用例本身解不开:%v", name, err)
		}
		m, err := decodeEnrichCache(strings.NewReader(in))
		if err != nil {
			t.Errorf("%s:%v", name, err)
			continue
		}
		got := map[string]enrichEntry{}
		for k, e := range m.all() {
			got[k] = e
		}
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%s:读出来不一样\n%+v\n%+v", name, got, want)
		}
	}
	for name, in := range map[string]string{
		"空文件": ``, "半份": `{"a":{"ts":5`, "条目之间断了": `{"a":{"ts":5},`, "少收尾": `{"a":{"ts":5}`,
		"null": `null`, "数组": `[]`, "末尾多出内容": `{"a":{}}{"b":{}}`, "末尾多个括号": `{"a":{}}}`, "缺逗号": `{"a":{} "b":{}}`,
		"字段类型不对": `{"a":{"ts":"x"}}`, "条目不是对象": `{"a":3}`, "键不是字符串": `{1:{}}`, "多个逗号": `{"a":{},}`,
	} {
		if m, err := decodeEnrichCache(strings.NewReader(in)); err == nil || !m.isNil() {
			t.Errorf("%s:该当成坏文件,却收下了 %d 条(err=%v)", name, m.size(), err)
		}
	}
}

// 重复的字符串、清单读进来只留一份,但条目之间互不牵连:往一条的清单后面接,不能写到另一条上。
func TestDecodeEnrichCacheSharesWithoutAliasing(t *testing.T) {
	in := `{"a":{"lyrics_sources_seen":["qq","kugou"],"lyrics_sources_enabled":["qq"]},"b":{"lyrics_sources_seen":["qq","kugou"],"lyrics_sources_enabled":["qq"]}}`
	m, err := decodeEnrichCache(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	a, b := m.at("a"), m.at("b")
	if &a.LyricsSourcesSeen[0] != &b.LyricsSourcesSeen[0] || m.m["a"].asked != m.m["b"].asked {
		t.Error("一样的清单该共用一份")
	}
	_ = append(a.LyricsSourcesSeen, "netease")
	if cap(a.LyricsSourcesSeen) != len(a.LyricsSourcesSeen) || !reflect.DeepEqual(m.at("b").LyricsSourcesSeen, []string{"qq", "kugou"}) {
		t.Error("往一条的清单后面接,动到了另一条")
	}
	a.LyricsSourcesEnabled = []string{"kugou"}
	m.set("a", a)
	if got := m.at("b").LyricsSourcesEnabled; !reflect.DeepEqual(got, []string{"qq"}) {
		t.Errorf("改一条查过的源,另一条跟着变成 %v", got)
	}
}

// 只差一点的清单不许合成一份:拼起来一样的、跳过名单不同的都要各留各的。
func TestDecodeEnrichCacheKeepsNearlyEqualListsApart(t *testing.T) {
	in := `{"a":{"lyrics_sources_seen":["ab","c"],"lyrics_sources_enabled":["qq"],"lyrics_sources_skipped":["netease"]},` +
		`"b":{"lyrics_sources_seen":["a","bc"],"lyrics_sources_enabled":["qq"],"lyrics_sources_skipped":["kugou"]},` +
		`"c":{"lyrics_sources_seen":["abc"],"lyrics_sources_enabled":["qq","netease"]}}`
	var want map[string]enrichEntry
	if err := json.Unmarshal([]byte(in), &want); err != nil {
		t.Fatal(err)
	}
	m, err := decodeEnrichCache(strings.NewReader(in))
	if err != nil {
		t.Fatal(err)
	}
	for k, w := range want {
		if got := m.at(k); !reflect.DeepEqual(got, w) {
			t.Errorf("%s:%+v\n想要 %+v", k, got, w)
		}
	}
}

// 读不出来(I/O)和内容坏了要分得开:前者不许动原文件。
func TestReadEnrichCacheFileTellsIOErrorFromCorrupt(t *testing.T) {
	dir := t.TempDir()
	if _, err := readEnrichCacheFile(filepath.Join(dir, "none.json")); !os.IsNotExist(err) {
		t.Errorf("不存在的文件:%v", err)
	}
	// 目录打得开、读不了,正好是一个 I/O 错误。
	if _, err := readEnrichCacheFile(dir); err == nil || errors.Is(err, errEnrichCacheCorrupt) {
		t.Errorf("读不出来被当成内容坏了:%v", err)
	}
	bad := filepath.Join(dir, "bad.json")
	if err := os.WriteFile(bad, []byte(`{"a":{"ts":`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := readEnrichCacheFile(bad); !errors.Is(err, errEnrichCacheCorrupt) || !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Errorf("坏文件:%v", err)
	}
}

// 写盘时写到哪条才换成精简形态:小文件写好了的(两边校验值一致)精简,没写好的整块写,内存里的条目不变。
func TestWriteEnrichSnapshotLeansOnlyWrittenBodies(t *testing.T) {
	saved := enrichBodyCRCs
	t.Cleanup(func() { enrichBodyCRCs = saved })
	e := enrichEntry{TS: 1, Lyrics: bt("[00:01.00]a"), LyricsYRC: bt("[1000,500](1000,500,0)a")}
	crc := enrichBodyCRC(e)
	m := enrichMapOf(map[string]enrichEntry{"ok": e, "stale": e, "none": e})
	enrichBodyCRCs = map[string]uint32{"ok": crc, "stale": crc + 1}
	var b strings.Builder
	if err := writeEnrichSnapshot(&b, m, map[string]uint32{"ok": crc, "stale": crc}); err != nil {
		t.Fatal(err)
	}
	var got map[string]enrichEntry
	if err := json.Unmarshal([]byte(b.String()), &got); err != nil {
		t.Fatal(err)
	}
	if got["ok"].LyricsYRC.String() != "" || !reflect.DeepEqual(got["ok"], leanForIndex(e, crc)) {
		t.Errorf("小文件写好的那条该写成精简形态:%+v", got["ok"])
	}
	for _, k := range []string{"stale", "none"} {
		if got[k].LyricsYRC.String() != e.LyricsYRC.String() {
			t.Errorf("%s:小文件没写好,正文却没写进主缓存", k)
		}
	}
	if m.at("ok").LyricsYRC.String() != e.LyricsYRC.String() {
		t.Error("写盘改了内存里的条目")
	}
}
