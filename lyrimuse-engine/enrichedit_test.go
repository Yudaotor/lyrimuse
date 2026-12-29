package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// setUpEnrichEditTest 准备一个临时配置目录(缓存、歌词目录、废纸篓),测试结束全部还原。
func setUpEnrichEditTest(t *testing.T, entries enrichMap) (lyrics, trash string) {
	t.Helper()
	resetFeaturesForTest(t)
	setFeatures(featureFlags{})
	root := t.TempDir()
	home := filepath.Join(root, "home")
	trash = filepath.Join(home, ".Trash")
	if err := os.MkdirAll(trash, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	lyrics = filepath.Join(root, "lyrics")
	if err := os.MkdirAll(lyrics, 0o755); err != nil {
		t.Fatal(err)
	}
	savedDir, savedCache, savedPath, savedDirty := lyricsDir(), enrichCache, enrichPath, enrichDirty
	savedEditDir, savedRestore := enrichEditDir, enrichRestorePath
	t.Cleanup(func() {
		enrichMu.Lock()
		setLyricsDir(savedDir)
		enrichCache, enrichPath, enrichDirty = savedCache, savedPath, savedDirty
		enrichMu.Unlock()
		enrichEditDir, enrichRestorePath = savedEditDir, savedRestore
	})
	enrichMu.Lock()
	setLyricsDir(lyrics)
	enrichCache = entries
	enrichPath = filepath.Join(root, "enrich-cache.json")
	enrichMu.Unlock()
	return lyrics, trash
}

func cacheEntry(t *testing.T, key string) (enrichEntry, bool) {
	t.Helper()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e, ok := enrichCache.get(key)
	return e, ok
}

func strPtr(s string) *string { return &s }

var editKey = enrichKey("Edit Artist", "Edit Song", "Edit Album")

func TestSaveEditClearsTranslationBookkeepingWhenTranslationChanges(t *testing.T) {
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {
		Lyrics: bt("[00:01.00]old"), LyricsTr: bt("[00:01.00]旧译文"), LyricsTrLang: "en", LyricsTrSource: "machine",
		TranslationTS: 123, TranslationRetryCount: 2,
	}}))
	res := applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]old", Tr: "[00:01.00]新译文"})
	if !res.OK {
		t.Fatalf("res=%+v", res)
	}
	e, _ := cacheEntry(t, editKey)
	if e.LyricsTrLang != "" || e.LyricsTrSource != "" || e.TranslationTS != 0 || e.TranslationRetryCount != 0 {
		t.Errorf("换了译文,描述旧译文的四个字段应清掉 got %+v", e)
	}

	e.LyricsTrLang = "zh"
	enrichMu.Lock()
	enrichCache.set(editKey, e)
	enrichMu.Unlock()
	applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]changed", Tr: "[00:01.00]新译文"})
	if e, _ := cacheEntry(t, editKey); e.LyricsTrLang != "zh" {
		t.Errorf("译文没变就不该清译文语言 got %q", e.LyricsTrLang)
	}
}

func TestSaveEditDropsRomanizationThatDescribesOldLyrics(t *testing.T) {
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {Lyrics: bt("[00:01.00]旧"), LyricsRoma: bt("[00:01.00]kyu")}}))
	applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]新", Roma: "[00:01.00]kyu"})
	if e, _ := cacheEntry(t, editKey); !e.LyricsRoma.IsZero() {
		t.Errorf("正文改了、罗马音原样交回,应清掉 got %q", e.LyricsRoma)
	}
	applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]再改", Roma: "[00:01.00]mine"})
	if e, _ := cacheEntry(t, editKey); !e.LyricsRoma.EqualString("[00:01.00]mine") {
		t.Errorf("用户自己改了罗马音就照他的来 got %q", e.LyricsRoma)
	}
}

func TestSaveEditOptionalFields(t *testing.T) {
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {
		Lyrics: bt("[00:01.00]x"), LyricsYRC: bt("yrc-old"), LyricsSourceChoice: "qq", LyricsScore: 5, LyricsScoringVersion: 3,
		LyricsSource: "qq", ManualPickSHA: "abc",
	}}))
	// 可选字段都不传:source_choice / yrc / 打分都不动;source 为空 = 清掉;指纹清掉。
	applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]y", MarkManual: true})
	e, _ := cacheEntry(t, editKey)
	if e.LyricsSourceChoice != "qq" || !e.LyricsYRC.EqualString("yrc-old") || e.LyricsScore != 5 || e.LyricsScoringVersion != 3 {
		t.Errorf("没传的可选字段不该动 got %+v", e)
	}
	if e.LyricsSource != "" || e.ManualPickSHA != "" || !e.ManualLyrics {
		t.Errorf("source 空 = 清掉、非采纳清指纹、mark_manual 置上 got source=%q sha=%q manual=%v", e.LyricsSource, e.ManualPickSHA, e.ManualLyrics)
	}

	// 显式传:空 source_choice / 空 yrc = 清掉;采纳留指纹。
	applyEnrichEdit(enrichEditRequest{
		Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]picked", Source: "netease",
		SourceChoice: strPtr(""), YRC: strPtr(""), FromManualPick: true,
	})
	e, _ = cacheEntry(t, editKey)
	if e.LyricsSourceChoice != "" || !e.LyricsYRC.IsZero() {
		t.Errorf("显式传的字段没生效 got %+v", e)
	}
	if e.ManualPickSHA == "" || e.ManualPickSHA != manualPickFingerprint("[00:01.00]picked") {
		t.Errorf("采纳候选应按新正文留指纹 got %q", e.ManualPickSHA)
	}
	if e.ManualLyrics {
		t.Error("采纳候选(mark_manual=false)不该置 manual_lyrics")
	}
}

// 保存之后:存盘、导出的歌词文件带 [manual:1] 头。
func TestSaveEditPersistsAndExports(t *testing.T) {
	lyrics, _ := setUpEnrichEditTest(t, newEnrichMap(0))
	res := applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]hello", MarkManual: true, Source: "manual"})
	if !res.OK || res.Changed != 1 {
		t.Fatalf("res=%+v", res)
	}
	body, err := os.ReadFile(filepath.Join(lyrics, "Edit Artist - Edit Song - Edit Album.lrc"))
	if err != nil || !strings.Contains(string(body), "[manual:1]") || !strings.Contains(string(body), "hello") {
		t.Errorf("导出文件不对 err=%v body=%q", err, body)
	}
	disk, err := os.ReadFile(enrichPath)
	if err != nil || !strings.Contains(string(disk), "Edit Song") {
		t.Errorf("没存盘 err=%v", err)
	}
	if b, _ := readBodyForTest(t, editKey); b.Lyrics != "[00:01.00]hello" {
		t.Errorf("主歌词存进正文小文件: %q", b.Lyrics)
	}
}

func TestSetManualLockFlipsOnlyOriginalPicks(t *testing.T) {
	picked := "[00:01.00]picked"
	stillOriginal := enrichKey("A", "Original", "X")
	replaced := enrichKey("A", "Replaced", "X")
	never := enrichKey("A", "Never", "X")
	lyrics, _ := setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{
		stillOriginal: {Lyrics: bt(picked), ManualPickSHA: manualPickFingerprint(picked)},
		replaced:      {Lyrics: bt("[00:01.00]auto upgraded"), ManualPickSHA: manualPickFingerprint(picked)},
		never:         {Lyrics: bt(picked)},
	}))
	res := applyEnrichEdit(enrichEditRequest{Op: "set_manual_lock", Value: true})
	if res.Changed != 1 {
		t.Fatalf("只有指纹对得上的那条该翻 changed=%d", res.Changed)
	}
	if e, _ := cacheEntry(t, stillOriginal); !e.ManualLyrics {
		t.Error("指纹对得上的那条没锁上")
	}
	if e, _ := cacheEntry(t, replaced); e.ManualLyrics {
		t.Error("内容已被换掉的不该锁")
	}
	body, _ := os.ReadFile(filepath.Join(lyrics, "A - Original - X.lrc"))
	if !strings.Contains(string(body), "[manual:1]") {
		t.Errorf("锁定要连文件头一起重写,不然下次启动被导入改回去 body=%q", body)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_manual_lock", Value: true}); res.Changed != 0 {
		t.Errorf("已经是目标状态的不再计数 changed=%d", res.Changed)
	}
}

// 只数不改:数出来的就是 set_manual_lock 会翻的那几首;缓存一条不动,也不落盘。
func TestCountManualLockMatchesSetWithoutChanging(t *testing.T) {
	picked := "[00:01.00]picked"
	locked := enrichKey("A", "Locked", "X")
	unlocked := enrichKey("A", "Unlocked", "X")
	replaced := enrichKey("A", "Replaced", "X")
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{
		locked:   {Lyrics: bt(picked), ManualPickSHA: manualPickFingerprint(picked), ManualLyrics: true},
		unlocked: {Lyrics: bt(picked), ManualPickSHA: manualPickFingerprint(picked)},
		replaced: {Lyrics: bt("[00:01.00]auto upgraded"), ManualPickSHA: manualPickFingerprint(picked), ManualLyrics: true},
	}))
	for _, locking := range []bool{false, true} {
		if res := applyEnrichEdit(enrichEditRequest{Op: "count_manual_lock", Value: locking}); !res.OK || res.Changed != 1 {
			t.Errorf("locking=%v: 只有指纹对得上、状态跟目标相反的那一首 res=%+v", locking, res)
		}
	}
	if e, _ := cacheEntry(t, locked); !e.ManualLyrics {
		t.Error("只数不改:锁着的那首不该被解开")
	}
	if e, _ := cacheEntry(t, unlocked); e.ManualLyrics {
		t.Error("只数不改:没锁的那首不该被锁上")
	}
	if _, err := os.Stat(enrichPath); !os.IsNotExist(err) {
		t.Errorf("只数不改不该存盘 err=%v", err)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_manual_lock", Value: false}); res.Changed != 1 {
		t.Errorf("真翻的跟数出来的对不上 changed=%d", res.Changed)
	}
	if b, err := os.ReadFile("../lyrimuse/Sources/lyrimuse/LyricsManager/EnrichCacheStore.swift"); err != nil ||
		!strings.Contains(string(b), `"count_manual_lock"`) {
		t.Errorf("App 问计数用的 op 名得跟这里一样 err=%v", err)
	}
}

// 多选「全部标为纯音乐」一次请求带一串 key:在缓存里的都改,不在的跳过,一首都没改成(要标上)时才报错;单个 key 的行为不变。
func TestSetInstrumentalAcceptsKeys(t *testing.T) {
	other := enrichKey("Other", "Song", "Album")
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{
		editKey: {Lyrics: bt("[00:01.00]x")},
		other:   {},
	}))
	res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental", Keys: []string{editKey, other, "No|Such|Key"}, Value: true})
	if !res.OK || res.Changed != 2 {
		t.Fatalf("在缓存里的两首都该标上、不在的跳过 res=%+v", res)
	}
	for _, k := range []string{editKey, other} {
		if e, _ := cacheEntry(t, k); !e.Instrumental {
			t.Errorf("%s 没标上", k)
		}
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental", Keys: []string{"No|Such|Key"}, Value: true}); res.OK {
		t.Errorf("一首都不在缓存里时要报错 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental", Keys: []string{editKey, other}, Value: false}); !res.OK || res.Changed != 2 {
		t.Errorf("撤标同样一次改完 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental", Key: "No|Such|Key", Value: true}); res.OK {
		t.Errorf("单个 key 不在缓存里、要标上时照旧报错 res=%+v", res)
	}
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental"}); res.OK {
		t.Errorf("没给 key 要报错 res=%+v", res)
	}
}

func TestDeleteTrashesFilesAndSkipsUnknownKeys(t *testing.T) {
	other := enrichKey("Other", "Song", "Album")
	lyrics, trash := setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{
		editKey: {Lyrics: bt("[00:01.00]bye")},
		other:   {Lyrics: bt("[00:01.00]stay")},
	}))
	exportLyricsFiles()
	res := applyEnrichEdit(enrichEditRequest{Op: "delete", Keys: []string{editKey, "No|Such|Key"}})
	if !res.OK || res.Changed != 1 {
		t.Fatalf("只删真的在的 res=%+v", res)
	}
	if _, ok := cacheEntry(t, editKey); ok {
		t.Error("条目还在")
	}
	if _, err := os.Stat(filepath.Join(lyrics, "Edit Artist - Edit Song - Edit Album.lrc")); !os.IsNotExist(err) {
		t.Errorf("歌词文件应挪走 err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(trash, "Edit Artist - Edit Song - Edit Album.lrc")); err != nil {
		t.Errorf("歌词文件应进废纸篓 err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(lyrics, "Other - Song - Album.lrc")); err != nil {
		t.Errorf("别的歌的文件不该动 err=%v", err)
	}
}

// 正文存成空的:条目留着,导出过的歌词文件挪进废纸篓,下次启动导入不把正文导回来。见 11 章决策 158。
func TestSaveEditEmptyLyricsTrashesExportedFiles(t *testing.T) {
	other := enrichKey("Other", "Song", "Album")
	lyrics, trash := setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{
		editKey: {Lyrics: bt("[00:01.00]old"), LyricsTr: bt("[00:01.00]旧")},
		other:   {Lyrics: bt("[00:01.00]stay")},
	}))
	exportLyricsFiles()
	name := "Edit Artist - Edit Song - Edit Album.lrc"
	if _, err := os.Stat(filepath.Join(lyrics, name)); err != nil {
		t.Fatalf("先要有导出的文件 err=%v", err)
	}
	res := applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "", Tr: "", MarkManual: true})
	if !res.OK || res.Changed != 1 {
		t.Fatalf("res=%+v", res)
	}
	if _, ok := cacheEntry(t, editKey); !ok {
		t.Fatal("条目应留着")
	}
	if left := lyricsFilesOwnedBy(editKey); len(left) != 0 {
		t.Errorf("这首导出过的文件应全挪走 剩 %v", left)
	}
	if _, err := os.Stat(filepath.Join(trash, name)); err != nil {
		t.Errorf("歌词文件应进废纸篓 err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(lyrics, "Other - Song - Album.lrc")); err != nil {
		t.Errorf("别的歌的文件不该动 err=%v", err)
	}
	importLyricsFromFiles()
	if e, _ := cacheEntry(t, editKey); !e.Lyrics.IsZero() {
		t.Errorf("导入不该把正文导回来 got %q", e.Lyrics.String())
	}
	// 存一份有正文的照常导出,不挪。
	if res := applyEnrichEdit(enrichEditRequest{Op: "save_edit", Key: editKey, Lyrics: "[00:01.00]new"}); !res.OK {
		t.Fatalf("res=%+v", res)
	}
	if _, err := os.Stat(filepath.Join(lyrics, name)); err != nil {
		t.Errorf("有正文的照常导出 err=%v", err)
	}
}

func TestClearAllEmptiesCacheAndLyricsFilesOnly(t *testing.T) {
	lyrics, _ := setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {Lyrics: bt("[00:01.00]x")}}))
	exportLyricsFiles()
	if err := os.WriteFile(filepath.Join(lyrics, "notes.txt"), []byte("mine"), 0o644); err != nil {
		t.Fatal(err)
	}
	res := applyEnrichEdit(enrichEditRequest{Op: "clear_all"})
	if !res.OK {
		t.Fatalf("res=%+v", res)
	}
	enrichMu.Lock()
	n := enrichCache.size()
	enrichMu.Unlock()
	if n != 0 {
		t.Errorf("缓存应清空 剩 %d", n)
	}
	entries, _ := os.ReadDir(lyrics)
	if len(entries) != 1 || entries[0].Name() != "notes.txt" {
		t.Errorf("只清歌词文件,别的文件留着 got %v", entries)
	}
	var disk map[string]json.RawMessage
	raw, _ := os.ReadFile(enrichPath)
	_ = json.Unmarshal(raw, &disk)
	if len(disk) != 0 {
		t.Errorf("盘上也要是空的 got %d 条", len(disk))
	}
}

func TestAdoptRestoreImportsLyricsFiles(t *testing.T) {
	lyrics, _ := setUpEnrichEditTest(t, newEnrichMap(0))
	enrichRestorePath = ""
	file := lyricsFileHeader("Restored", "Song", "Album", "", false, lyricsCreditRecord{}) + "[00:01.00]restored line"
	if err := os.WriteFile(filepath.Join(lyrics, "Restored - Song - Album.lrc"), []byte(file), 0o644); err != nil {
		t.Fatal(err)
	}
	res := applyEnrichEdit(enrichEditRequest{Op: "adopt_restore"})
	if !res.OK {
		t.Fatalf("res=%+v", res)
	}
	if e, ok := cacheEntry(t, enrichKey("Restored", "Song", "Album")); !ok || !strings.Contains(e.Lyrics.String(), "restored line") {
		t.Errorf("铺回去的歌词文件应收进缓存 got %+v ok=%v", e, ok)
	}
}

// 请求目录:处理完删请求、写结果;太老的请求不执行;坏请求回一个带错误的结果。
func TestProcessEnrichEditRequests(t *testing.T) {
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {Lyrics: bt("[00:01.00]x")}}))
	enrichEditDir = t.TempDir()
	write := func(name, body string, age time.Duration) {
		path := filepath.Join(enrichEditDir, name)
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		at := time.Now().Add(-age)
		_ = os.Chtimes(path, at, at)
	}
	write("0001-ok.json", `{"op":"set_instrumental","key":"`+editKey+`","value":true}`, 0)
	write("0002-stale.json", `{"op":"delete","keys":["`+editKey+`"]}`, 2*enrichEditStaleAfter)
	write("0003-bad.json", `{not json`, 0)

	processEnrichEditRequests()

	readResult := func(id string) (enrichEditResult, bool) {
		data, err := os.ReadFile(filepath.Join(enrichEditDir, id+".result.json"))
		if err != nil {
			return enrichEditResult{}, false
		}
		var r enrichEditResult
		_ = json.Unmarshal(data, &r)
		return r, true
	}
	if r, ok := readResult("0001-ok"); !ok || !r.OK || r.ID != "0001-ok" {
		t.Errorf("正常请求应回 ok 结果 got %+v ok=%v", r, ok)
	}
	if e, ok := cacheEntry(t, editKey); !ok || !e.Instrumental {
		t.Error("过期的删除请求不该执行,正常请求应生效")
	}
	if _, ok := readResult("0002-stale"); ok {
		t.Error("过期请求不该回结果(App 早已报了失败)")
	}
	if r, ok := readResult("0003-bad"); !ok || r.OK || r.Error == "" {
		t.Errorf("坏请求应回带错误的结果 got %+v", r)
	}
	for _, name := range []string{"0001-ok.json", "0002-stale.json", "0003-bad.json"} {
		if _, err := os.Stat(filepath.Join(enrichEditDir, name)); !os.IsNotExist(err) {
			t.Errorf("%s 处理后应删掉", name)
		}
	}
}

// 跟 Swift 侧 ManualPickLock.shouldFlip 同一判据:没留痕 / 内容换过 / 已是目标状态,都不翻。
func TestManualPickShouldFlip(t *testing.T) {
	l := "[00:01.00]a"
	sha := manualPickFingerprint(l)
	cases := []struct {
		sha, lyrics     string
		locked, locking bool
		want            bool
	}{
		{sha, l, false, true, true},
		{sha, l, true, false, true},
		{sha, l, true, true, false},
		{"", l, false, true, false},
		{sha, "[00:01.00]b", false, true, false},
	}
	for i, c := range cases {
		if got := manualPickShouldFlip(c.sha, c.lyrics, c.locked, c.locking); got != c.want {
			t.Errorf("case %d got %v want %v", i, got, c.want)
		}
	}
}

// 超长 key 在加长度上限之前导出过截断前的长文件名,删除时也要一起挪走,不然下次启动被导入复活。
func TestDeleteAlsoTrashesUntruncatedLegacyFile(t *testing.T) {
	longKey := strings.Repeat("A", 140) + "|" + strings.Repeat("B", 60) + "|专辑"
	lyrics, _ := setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{longKey: {Lyrics: bt("[00:01.00]x")}}))
	artist, title, album := splitEnrichKey(longKey)
	legacy := filepath.Join(lyrics, sanitizeLyricsFilenameUntruncated(longKey)+".lrc")
	if err := os.WriteFile(legacy, []byte(lyricsFileHeader(artist, title, album, "", false, lyricsCreditRecord{})+"[00:01.00]x"), 0o644); err != nil {
		t.Skipf("文件系统不收这么长的名字: %v", err)
	}
	applyEnrichEdit(enrichEditRequest{Op: "delete", Keys: []string{longKey}})
	if _, err := os.Stat(legacy); !os.IsNotExist(err) {
		t.Errorf("截断前的长名字文件应一起挪走 err=%v", err)
	}
}

// 标纯音乐(单选、多选都算):被改到的每个 key 都记改动序号、叫停在飞的首轮解析,解析收尾时不拿改动之前算好的
// 整条盖回去,把标记冲掉。
func TestSetInstrumentalMarksEveryKeyEdited(t *testing.T) {
	other := enrichKey("Other", "Song", "Album")
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {Lyrics: bt("[00:01.00]x")}, other: {}}))
	cancelled := map[string]bool{}
	enrichMu.Lock()
	stamp := enrichEditStampLocked()
	for _, k := range []string{editKey, other} {
		enrichCancelFuncs[k] = func() { cancelled[k] = true }
	}
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		delete(enrichCancelFuncs, editKey)
		delete(enrichCancelFuncs, other)
		enrichMu.Unlock()
	})
	if res := applyEnrichEdit(enrichEditRequest{Op: "set_instrumental", Keys: []string{editKey, other}, Value: true}); !res.OK {
		t.Fatalf("标纯音乐失败 res=%+v", res)
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for _, k := range []string{editKey, other} {
		if !enrichEditedSinceLocked(k, stamp) {
			t.Errorf("%s 没记改动序号,在飞的首轮解析收尾时会把标记盖掉", k)
		}
		if !cancelled[k] {
			t.Errorf("%s 在飞的解析没叫停", k)
		}
	}
}

// 请求目录:先改名认领再执行。认领之后进程退了留下的那条不再当待办执行(App 早已报了失败),过期之后清掉;
// 正常处理完不留认领文件。
func TestProcessEnrichEditRequestsClaimsBeforeRunning(t *testing.T) {
	setUpEnrichEditTest(t, enrichMapOf(map[string]enrichEntry{editKey: {Lyrics: bt("[00:01.00]x")}}))
	enrichEditDir = t.TempDir()
	write := func(name, body string, age time.Duration) {
		path := filepath.Join(enrichEditDir, name)
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		at := time.Now().Add(-age)
		_ = os.Chtimes(path, at, at)
	}
	deleteReq := `{"op":"delete","keys":["` + editKey + `"]}`
	write("0001-left.json"+enrichEditClaimedSuffix, deleteReq, 0)
	write("0002-old.json"+enrichEditClaimedSuffix, deleteReq, 2*enrichEditStaleAfter)
	write("0003-ok.json", `{"op":"set_instrumental","key":"`+editKey+`","value":true}`, 0)

	processEnrichEditRequests()

	if e, ok := cacheEntry(t, editKey); !ok || !e.Instrumental {
		t.Error("认领过的请求不该再执行,正常请求应生效")
	}
	if _, err := os.Stat(filepath.Join(enrichEditDir, "0001-left.json"+enrichEditClaimedSuffix)); err != nil {
		t.Error("没过期的认领文件留着,过期再清")
	}
	if _, err := os.Stat(filepath.Join(enrichEditDir, "0002-old.json"+enrichEditClaimedSuffix)); !os.IsNotExist(err) {
		t.Error("过期的认领文件应清掉")
	}
	if _, err := os.Stat(filepath.Join(enrichEditDir, "0003-ok.json"+enrichEditClaimedSuffix)); !os.IsNotExist(err) {
		t.Error("处理完的请求不该留下认领文件")
	}
	if _, err := os.Stat(filepath.Join(enrichEditDir, "0003-ok.result.json")); err != nil {
		t.Error("处理完应写结果")
	}
}
