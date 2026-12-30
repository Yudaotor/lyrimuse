package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
)

// 水位闸的行为契约。它决定 migrateLyricTimelines 这类存量迁移跑不跑,判错的代价是
// **静默少跑一道迁移** —— 不报错、不红、只有存量数据一直停在旧形态,所以每一条都钉住。
func TestStartupMigrationState(t *testing.T) {
	saved, savedPath := migrationState, migrationStatePath
	t.Cleanup(func() { migrationState, migrationStatePath = saved, savedPath })

	path := filepath.Join(t.TempDir(), "migrations.json")
	loadMigrationState(path)

	// 没跑过 → 该跑。
	if migrationDone("x", 1) {
		t.Error("水位文件不存在时该判为没跑过")
	}
	markMigrationDone("x", 1)
	if !migrationDone("x", 1) {
		t.Error("标记完该判为跑过")
	}

	// 版本号是"改了算法就重扫存量"的唯一开关:水位停在 1 时,要求 2 必须判为没跑过。
	if migrationDone("x", 2) {
		t.Error("水位低于要求的版本时该判为没跑过(改算法后存量要重扫)")
	}

	// 落了盘,新进程读得回来。
	migrationState = nil
	loadMigrationState(path)
	if !migrationDone("x", 1) {
		t.Error("水位该落盘并在重新载入后仍然成立")
	}

	// 外来数据进来 → 全部作废。
	invalidateMigrationState("test")
	if migrationDone("x", 1) {
		t.Error("作废之后该判为没跑过")
	}
	migrationState = nil
	loadMigrationState(path)
	if migrationDone("x", 1) {
		t.Error("作废要落盘,不能只改内存")
	}
}

// 路径没设 = 各 CLI 子命令的形态:水位必须整个失效,行为与加这层之前逐字节一致。
// 判反了的后果是 CLI 里那些迁移被静默跳过。
func TestStartupMigrationStateDisabledWithoutPath(t *testing.T) {
	saved, savedPath := migrationState, migrationStatePath
	t.Cleanup(func() { migrationState, migrationStatePath = saved, savedPath })

	migrationStatePath = ""
	migrationState = map[string]int{"x": 9}
	if migrationDone("x", 1) {
		t.Error("没有水位文件路径时,水位必须整个失效(CLI 子命令要跟加这层之前一样全量跑)")
	}
	// 写也不能写出去 —— 没有路径可写,更不能 panic。
	markMigrationDone("x", 1)
	invalidateMigrationState("test")
}

// 水位文件坏了(手工编辑坏、写一半崩)必须退化成"全部重跑",不能退化成"全部跳过" ——
// 这一层最坏的失效方式只允许是多跑一遍。
func TestStartupMigrationStateCorruptFileRerunsEverything(t *testing.T) {
	saved, savedPath := migrationState, migrationStatePath
	t.Cleanup(func() { migrationState, migrationStatePath = saved, savedPath })

	path := filepath.Join(t.TempDir(), "migrations.json")
	if err := os.WriteFile(path, []byte("{not json"), 0o644); err != nil {
		t.Fatal(err)
	}
	loadMigrationState(path)
	if migrationDone(migrationLyricTimelines, migrationLyricTimelinesVersion) {
		t.Error("水位文件解不出来时该判为一道都没跑过")
	}
}

// lyrics/ 文件夹只改写了几条:跑过的迁移这一轮只补扫那几条,补完各自把水位写回;没跑过的、升了版本号的照常全量。
// 补扫写回之前,磁盘上的水位是作废的 —— 中途被杀,下次启动全量跑,不会少跑。
func TestStartupMigrationRecheckOnlyRewrittenEntries(t *testing.T) {
	withTempMigrationState(t)
	path := migrationStatePath
	markMigrationDone("x", 1)
	markMigrationDone("y", 3)

	recheckMigrationsFor([]string{"a|t|b"}, "test")
	if s := migrationScopeOf("x", 1); s.all || len(s.keys) != 1 || s.keys[0] != "a|t|b" {
		t.Fatalf("跑过的迁移该只补扫改写过的那一条: %+v", s)
	}
	if s := migrationScopeOf("x", 2); !s.all {
		t.Errorf("升了版本号的照常全量: %+v", s)
	}
	if s := migrationScopeOf("z", 1); !s.all {
		t.Errorf("没跑过的照常全量: %+v", s)
	}
	if disk := readMigrationStateForTest(t, path); len(disk) != 0 {
		t.Errorf("补扫一开始磁盘上的水位就要作废(中途被杀,下次全量跑): %v", disk)
	}

	markMigrationDone("x", 1)
	if s := migrationScopeOf("x", 1); !s.skip() {
		t.Errorf("补扫完写回水位,这一道之后整道跳过: %+v", s)
	}
	if disk := readMigrationStateForTest(t, path); disk["x"] != 1 || disk["y"] != 0 {
		t.Errorf("补扫完的那道写回磁盘,还没补扫的那道不能提前写回: %v", disk)
	}

	// 补扫之后又整体作废(比如从快照恢复):全量跑,不能还按补扫的范围。
	invalidateMigrationState("test")
	if s := migrationScopeOf("y", 3); !s.all {
		t.Errorf("整体作废之后该全量跑: %+v", s)
	}
}

// 补扫到一半进程被杀:新进程读到的是作废的水位,全量跑。
func TestStartupMigrationRecheckInterruptedRerunsInFull(t *testing.T) {
	withTempMigrationState(t)
	path := migrationStatePath
	markMigrationDone("x", 1)
	recheckMigrationsFor([]string{"a|t|b"}, "test")
	loadMigrationState(path) // 新进程
	if s := migrationScopeOf("x", 1); !s.all {
		t.Errorf("补扫没写回水位就被杀,下次启动要全量跑: %+v", s)
	}
}

// 补扫期间内存里的水位是空的:这时整体作废也得生效,不能被"没东西可作废"的早退漏掉。一道都没跑过时补扫是
// 空操作(这一轮本来就全量跑);没有水位文件路径(CLI 子命令)同理。
func TestStartupMigrationRecheckEdges(t *testing.T) {
	withTempMigrationState(t)
	recheckMigrationsFor([]string{"a|t|b"}, "test")
	if s := migrationScopeOf("x", 1); !s.all {
		t.Errorf("一道都没跑过时补扫是空操作,照常全量: %+v", s)
	}

	markMigrationDone("x", 1)
	recheckMigrationsFor([]string{"a|t|b"}, "test")
	invalidateMigrationState("test")
	if s := migrationScopeOf("x", 1); !s.all {
		t.Errorf("补扫期间整体作废,要改成全量: %+v", s)
	}

	markMigrationDone("x", 1)
	migrationStatePath = ""
	recheckMigrationsFor([]string{"a|t|b"}, "test")
	if s := migrationScopeOf("x", 1); !s.all {
		t.Errorf("没有水位文件路径时照常全量: %+v", s)
	}
}

// 真迁移走补扫:只动改写过的那一条,没改写过的原样(实体解码不幂等,多扫一遍就多解一层);缓存里已经没有的
// key 不凭空造条目;补完水位写回,下一轮整道跳过。
func TestMigrateLyricEntitiesRechecksOnlyRewrittenEntries(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	enrichMu.Lock()
	enrichPath = ""
	enrichCache.set("a|imported|b", enrichEntry{Lyrics: bt("[00:01.00]they&apos;re")})
	enrichCache.set("a|other|b", enrichEntry{Lyrics: bt("[00:01.00]we&amp;apos;re")})
	enrichMu.Unlock()
	markMigrationDone(migrationLyricEntities, migrationLyricEntitiesVersion)

	recheckMigrationsFor([]string{"a|imported|b", "a|gone|b"}, "test")
	migrateLyricEntities()
	enrichMu.Lock()
	imported, other := enrichCache.at("a|imported|b").Lyrics, enrichCache.at("a|other|b").Lyrics
	gone := enrichCache.has("a|gone|b")
	enrichMu.Unlock()
	if !imported.EqualString("[00:01.00]they're") {
		t.Errorf("改写过的那条要补扫: %q", imported)
	}
	if !other.EqualString("[00:01.00]we&amp;apos;re") {
		t.Errorf("没改写过的不补扫: %q", other)
	}
	if gone {
		t.Error("缓存里没有的 key 不该被补扫造出来")
	}
	if s := migrationScopeOf(migrationLyricEntities, migrationLyricEntitiesVersion); !s.skip() {
		t.Errorf("补扫完要写回水位: %+v", s)
	}
}

// 带水位的迁移都要按 migrationScopeOf 定的范围扫:直接问 migrationDone 的那一道,lyrics/ 文件夹改一个文件
// 它就又全库重扫(不会错,只是慢回去)。main.go 的导入那一步要走补扫,不是整体作废。
func TestWatermarkedMigrationsHonorRecheckScope(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	direct := regexp.MustCompile(`\bmigrationDone\(`)
	background := regexp.MustCompile(`func start\w+\(ctx context\.Context\) \{\n\tscope := migrationScopeOf\(`)
	gated, backgrounds := 0, 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") || f == "startupmigration.go" {
			continue
		}
		data, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		src := string(data)
		if direct.MatchString(src) {
			t.Errorf("%s 直接问 migrationDone,改用 migrationScopeOf", f)
		}
		marks := strings.Count(src, "markMigrationDone(") + strings.Count(src, "scope.markDone(")
		// 放后台跑的迁移(常驻进程启动后起协程)跑的途中水位可能被运行中的恢复作废,跑完要按定范围那一刻的代号记。
		if background.MatchString(src) {
			backgrounds++
			if strings.Contains(src, "markMigrationDone(") || !strings.Contains(src, "scope.markDone(") {
				t.Errorf("%s 是放后台跑的迁移,记水位要用 scope.markDone", f)
			}
		}
		scopes := strings.Count(src, "migrationScopeOf(")
		ranges := strings.Count(src, "range scope.entries()") + strings.Count(src, "scope.entries().clone()") + strings.Count(src, "entries := newEnrichMap(0), scope.entries()\n\tfor k, e := range entries.")
		if marks != scopes || scopes != ranges {
			t.Errorf("%s: markMigrationDone %d 处、migrationScopeOf %d 处、遍历或拷 scope.entries() %d 处,要一一对应", f, marks, scopes, ranges)
		}
		gated += marks
	}
	if gated == 0 || backgrounds == 0 {
		t.Fatalf("带水位的迁移 %d 道、放后台跑的 %d 道,这条检查本身失效了", gated, backgrounds)
	}
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), "recheckMigrationsFor(keys, ") {
		t.Error("main.go 导入 lyrics/ 那一步要让迁移补扫改写过的条目(recheckMigrationsFor),不是整体作废水位")
	}
}

// 放后台跑的迁移定完范围之后,水位被运行中的恢复作废(adoptRestoreEdit):跑完不记水位,下次启动再全量跑。
// 作废时水位本来是空的(后台迁移头一回跑、还没记过)也一样。没被作废照常记。
func TestMigrationScopeMarkDoneSkipsAfterInvalidation(t *testing.T) {
	saved, savedPath, savedEpoch := migrationState, migrationStatePath, migrationEpoch
	t.Cleanup(func() { migrationState, migrationStatePath, migrationEpoch = saved, savedPath, savedEpoch })
	path := filepath.Join(t.TempDir(), "migrations.json")
	loadMigrationState(path)

	s := migrationScopeOf("bg", 1)
	if !s.all {
		t.Fatalf("没跑过该全库扫: %+v", s)
	}
	invalidateMigrationState("test: restore while empty")
	s.markDone("bg", 1)
	if migrationDone("bg", 1) {
		t.Error("水位为空时被作废,跑完也不该记上")
	}

	markMigrationDone("other", 1)
	s = migrationScopeOf("bg", 1)
	invalidateMigrationState("test: restore mid-run")
	s.markDone("bg", 1)
	if migrationDone("bg", 1) {
		t.Error("跑的途中水位被作废,跑完不该记上")
	}
	if got := readMigrationStateForTest(t, path); got["bg"] != 0 {
		t.Errorf("盘上也不该有它: %v", got)
	}

	s = migrationScopeOf("bg", 1)
	s.markDone("bg", 1)
	if !migrationDone("bg", 1) {
		t.Error("没被作废该照常记水位")
	}
}

// 跑完记水位和运行中的作废同时发生:不论谁先谁后,作废之后都不该留着这道迁移的水位(核对和写入在同一把锁里)。
func TestMigrationScopeMarkDoneRacesInvalidation(t *testing.T) {
	saved, savedPath, savedEpoch := migrationState, migrationStatePath, migrationEpoch
	t.Cleanup(func() { migrationState, migrationStatePath, migrationEpoch = saved, savedPath, savedEpoch })
	path := filepath.Join(t.TempDir(), "migrations.json")
	loadMigrationState(path)
	for i := 0; i < 300; i++ {
		markMigrationDone("other", i+1)
		s := migrationScopeOf("bg", 1)
		var wg sync.WaitGroup
		wg.Add(2)
		go func() { defer wg.Done(); s.markDone("bg", 1) }()
		go func() { defer wg.Done(); invalidateMigrationState("test: restore mid-run") }()
		wg.Wait()
		if migrationDone("bg", 1) {
			t.Fatalf("第 %d 轮:作废之后水位又被写了回去", i)
		}
	}
	if got := readMigrationStateForTest(t, path); got["bg"] != 0 {
		t.Errorf("盘上也不该有它: %v", got)
	}
}

func readMigrationStateForTest(t *testing.T, path string) map[string]int {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]int
	if err := json.Unmarshal(data, &got); err != nil {
		t.Fatal(err)
	}
	return got
}

// 主缓存这次没读进来(读出错,这一场不落盘):迁移跑的是从 lyrics/ 补回来的内存、不是盘上那份,水位一道都不记 ——
// 记了的话,下次读进来的那份就再也轮不到这些迁移。盘上原来的水位原样留着。
func TestMigrationNotMarkedWhenEnrichLoadFailed(t *testing.T) {
	withTempMigrationState(t)
	saveEnrichLoadFlags(t)
	dir := withTempIndexCache(t)
	statePath := filepath.Join(dir, "migrations.json")
	if err := os.WriteFile(statePath, []byte(`{"old":1}`), 0o600); err != nil {
		t.Fatal(err)
	}
	cachePath := filepath.Join(dir, "cache-is-a-dir.json")
	if err := os.Mkdir(cachePath, 0o755); err != nil {
		t.Fatal(err)
	}
	loadEnrichCache(cachePath)
	loadMigrationState(statePath)
	markMigrationDone("x", 1)
	scope := migrationScopeOf("y", 1)
	scope.markDone("y", 1)
	if got := readMigrationStateForTest(t, statePath); len(got) != 1 || got["old"] != 1 {
		t.Errorf("主缓存没读进来时不该记水位: %v", got)
	}
}

// 判据或源头改了、版本号升了的四道迁移:盘上还是旧版本的水位时,这一轮照常全库重扫。每一条用的都是旧版本放过、
// 现在才改得动的数据 —— 网易云原生逐字里的空白词条、中英连写职务的署名行(机翻译文、纯音乐占位)、不知道曲长时
// 没重挂的行级时间轴。版本号没升的话水位挡着,这几条永远停在旧形态。
func TestMigrationsRescanAfterVersionBumps(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	for name, v := range map[string]int{
		migrationYRCWhitespace: 1, migrationUnneededMachineLines: 2, migrationInstrumentalPlaceholder: 1, migrationLyricTimelines: 1,
	} {
		markMigrationDone(name, v)
	}
	const (
		wsKey, trKey, instKey, tlKey = "King Gnu|SPECIALZ|", "a|credit tr|", "a|bilingual credits|", "Adele|Rumour Has It|21"
	)
	creditLyrics := "[00:01.00]混音Mixing Engineer : Richard Furch\n[00:05.00]I will be your history\n[00:09.00]I'll be the blame"
	creditTr := "[00:01.00]混音工程师:理查德\n[00:05.00]我将成为你的历史\n[00:09.00]我愿承担所有责难"
	enrichMu.Lock()
	enrichPath = ""
	enrichCache.set(wsKey, enrichEntry{Lyrics: bt("[00:13.26]U R MY"), LyricsYRC: bt("[11780,6580](13260,60,0)U (13320,3620,0) (16940,180,0)R"), LyricsSource: "netease"})
	enrichCache.set(trKey, enrichEntry{Lyrics: bt(creditLyrics), LyricsTr: bt(creditTr), LyricsTrSource: lyricsTrSourceMachine, LyricsTrLang: "zh-CN"})
	enrichCache.set(instKey, enrichEntry{Lyrics: bt("[00:00.00] 作曲Composer : 甲\n[00:02.00] ⺟带⼯程师 Mastering Engineer : 乙\n[00:05.00]纯音乐，请欣赏"), LyricsSource: "netease"})
	enrichCache.set(tlKey, enrichEntry{Lyrics: bt(rumourLRC), LyricsYRC: bt(rumourYRC), DurationSecs: 223.266})
	enrichMu.Unlock()

	migrateUnneededMachineLines()
	migrateYRCWhitespaceTokens()
	migrateLyricTimelines()
	migrateInstrumentalPlaceholders()

	enrichMu.Lock()
	defer enrichMu.Unlock()
	if e := enrichCache.at(wsKey); !e.LyricsYRC.EqualString("[11780,6580](13260,3680,0)U  (16940,180,0)R") {
		t.Errorf("yrc_whitespace 升了版本,网易云逐字里的空白词条要并掉: %q", e.LyricsYRC)
	}
	if e := enrichCache.at(trKey); !e.LyricsTr.EqualString("[00:05.00]我将成为你的历史\n[00:09.00]我愿承担所有责难") {
		t.Errorf("unneeded_machine_lines 升了版本,中英连写职务那一行的机翻要删掉: %q", e.LyricsTr)
	}
	if e := enrichCache.at(instKey); !e.Instrumental {
		t.Error("instrumental_placeholder 升了版本,只有中英连写职员表加占位的要标成纯音乐")
	}
	if e := enrichCache.at(tlKey); e.Lyrics.EqualString(rumourLRC) {
		t.Error("lyric_timelines 升了版本,没重挂的行级时间轴要重扫")
	}
}
