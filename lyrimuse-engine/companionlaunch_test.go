package main

import (
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// 现象是坐实的真实 bug 的回归测试:「打开 Music 时顺带启动 Lyrimuse」在
// Lyrimuse 已经在跑的情况下仍然去 `open`,而那不是空操作 —— 会让设置窗口自己弹出来,
// 甚至起出第二个 App 实例。详见 shouldCompanionLaunch 的注释。
func TestShouldCompanionLaunch(t *testing.T) {
	cases := []struct {
		label       string
		justStarted string
		enabled     bool
		running     bool
		want        bool
		wantChecked bool // 是否应该真的去查"Lyrimuse 在不在跑"(短路语义)
	}{
		{"播放器刚启动+开关开+Lyrimuse没跑 → 启动", "Music", true, false, true, true},
		{"Lyrimuse 已在跑 → 跳过(本次修复的核心)", "Music", true, true, false, true},
		{"没有播放器发生启动跳变 → 跳过", "", true, false, false, false},
		{"开关关着 → 跳过", "Music", false, false, false, false},
		{"开关关着且已在跑 → 跳过", "Music", false, true, false, false},
		{"手动选定的其它播放器同样适用", "QQMusic", true, false, true, true},
	}
	for _, c := range cases {
		checked := false
		got := shouldCompanionLaunch(c.justStarted, c.enabled, func() bool {
			checked = true
			return c.running
		})
		if got != c.want {
			t.Errorf("%s: shouldCompanionLaunch(%q, %v, →%v) = %v, want %v",
				c.label, c.justStarted, c.enabled, c.running, got, c.want)
		}
		// 短路很重要:前两个条件绝大多数轮次就否决了,不该每秒白 fork 一次 pgrep
		if checked != c.wantChecked {
			t.Errorf("%s: 是否查询运行状态 = %v, want %v(短路语义)", c.label, checked, c.wantChecked)
		}
	}
}

// 加的回归测试:酷狗当初接进引擎时(system.go / features.go 都补了
// playerKugou)漏了 companionLaunch 这一路 —— playerProcessName() 的 switch 没有 kugou
// 分支,落进 `default: return "Music"`,于是**选了酷狗的用户,这个联动实际在盯 Music.app**:
// 打开酷狗不会唤起 Lyrimuse,反倒是打开 Apple Music 会。knownPlayerProcessNames 同样漏了
// 它,连"自动识别"档也盖不住。
//
// 这条测试钉的是"每个受支持的播放器都必须有自己的进程名,而且不能悄悄退化成 Music" ——
// 以后再加播放器时漏接同一处会当场失败。
func TestPlayerProcessNameCoversEveryPlayer(t *testing.T) {
	saved, savedLaunch := features().Players, features().LaunchLyrimuseOnPlayers
	t.Cleanup(func() { featuresRef().Players, featuresRef().LaunchLyrimuseOnPlayers = saved, savedLaunch })
	// 跟随启动勾满全部播放器:下面看的是候选集合本身(选中集合 / auto 全量)盯哪些进程。
	allPlayers := map[string]bool{}
	for player := range playerBundleIDs {
		allPlayers[player] = true
	}
	featuresRef().LaunchLyrimuseOnPlayers = allPlayers

	cases := []struct{ player, want string }{
		{playerAppleMusic, "Music"},
		{playerQQMusic, "QQMusic"},
		{playerNetease, "NeteaseMusic"},
		{playerSpotify, "Spotify"},
		// 可执行文件名是中文:/Applications/酷狗音乐.app 的 CFBundleExecutable 就是这个
		// (PlistBuddy 实测)。UTF-8 下 12 字节,没超过内核 p_comm 的 16 字节上限,
		// `pgrep -x` 能精确匹配(拿中文名进程实测过)。
		{playerKugou, "酷狗音乐"},
		// 1.x 的 App 文件名是 reAMP.app,2.x 是 Reamp.app,可执行文件名都是这个。
		{playerReamp, "Reamp"},
	}
	for _, c := range cases {
		if got := playerProcessNameFor(c.player); got != c.want {
			t.Errorf("playerProcessNameFor(%s) = %q, want %q", c.player, got, c.want)
		}
	}

	// 多选年代同一个道理:选中集合里每个成员各自的进程名都要出现在
	// companionLaunchProcessNames() 的结果里,不能只盯着某一个。
	featuresRef().Players = map[string]bool{playerQQMusic: true, playerKugou: true}
	multi := companionLaunchProcessNames()
	for _, want := range []string{"QQMusic", "酷狗音乐", "kugou", "kgyouth"} {
		found := false
		for _, name := range multi {
			if name == want {
				found = true
				break
			}
		}
		if !found {
			t.Errorf("多选 {qq, kugou} 时 companionLaunchProcessNames() 缺 %q: %v", want, multi)
		}
	}
	if len(multi) != 4 {
		t.Errorf("多选 {qq, kugou} 时应恰好盯 4 个进程名(酷狗连 iPad 版的 kugou、概念版的 kgyouth), got %v", multi)
	}

	// 手动选定的每一个播放器,它的进程名都必须在"自动识别"那份列表里 —— 否则
	// playerAuto 档会盖不住某个明明支持的播放器(酷狗当初就是这么漏的)。
	featuresRef().Players = map[string]bool{playerAuto: true}
	auto := companionLaunchProcessNames()
	for _, c := range cases {
		found := false
		for _, name := range auto {
			if name == c.want {
				found = true
				break
			}
		}
		if !found {
			t.Errorf("knownPlayerProcessNames 缺 %q(%s),playerAuto 档会漏掉这个播放器", c.want, c.player)
		}
	}

	// 自动识别跟具体播放器一起勾选时,auto 是超集,按 auto 的全量列表处理——不能因为
	// 同时也勾了 QQ 音乐就退化成只盯 QQMusic 一个,那样反而丢了"自动检测本地新的
	// 播放器"这条 auto 本该有的能力。
	featuresRef().Players = map[string]bool{playerAuto: true, playerQQMusic: true}
	if got := companionLaunchProcessNames(); len(got) != len(knownPlayerProcessNames) {
		t.Errorf("auto+qq 组合应等同于纯 auto(全量列表), got %v", got)
	}
}

// 「跟随播放器启动」逐播放器勾选:勾选集合与候选(选中集合 / auto 全量)取交,键缺失 = 不跟随。
func TestCompanionLaunchProcessNamesHonorsChosenPlayers(t *testing.T) {
	defer func() {
		featuresRef().Players = map[string]bool{playerAuto: true}
		featuresRef().LaunchLyrimuseOnPlayers = nil
	}()

	// 键缺失 = 不跟随:只有布尔的老配置由 App 加载设置时迁移成列表,引擎不认那个布尔。
	featuresRef().Players = map[string]bool{playerQQMusic: true, playerKugou: true}
	featuresRef().LaunchLyrimuseOnPlayers = loadFeatureFlagsFromJSON(t, `{"launch_lyrimuse_on_music_open":true}`).LaunchLyrimuseOnPlayers
	if got := companionLaunchProcessNames(); len(got) != 0 {
		t.Errorf("键缺失时一个都不盯, got %v", got)
	}

	// 只勾了 QQ 音乐:只盯 QQMusic。
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{playerQQMusic: true}
	if got := companionLaunchProcessNames(); len(got) != 1 || got[0] != "QQMusic" {
		t.Errorf("只勾 qq 时应只盯 QQMusic, got %v", got)
	}

	// 网易云连 iPad 版的进程名一起盯(大小写不同,pgrep -x 分得开)。
	featuresRef().Players = map[string]bool{playerNetease: true}
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{playerNetease: true}
	if got := companionLaunchProcessNames(); len(got) != 2 || got[0] != "NeteaseMusic" || got[1] != "neteasemusic" {
		t.Errorf("只勾网易云时应盯 NeteaseMusic 和 neteasemusic, got %v", got)
	}
	featuresRef().Players = map[string]bool{playerAuto: true}
	if got := companionLaunchProcessNames(); len(got) != 2 {
		t.Errorf("自动识别 + 勾网易云 应盯两个进程名, got %v", got)
	}

	// Serato DJ Pro 跟 Lite 是同一个 bundle id、可执行文件名不同,两个都盯。
	featuresRef().Players = map[string]bool{playerSeratoDJ: true}
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{playerSeratoDJ: true}
	if got := companionLaunchProcessNames(); len(got) != 2 || got[0] != "Serato DJ Lite" || got[1] != "Serato DJ Pro" {
		t.Errorf("只勾 Serato 时应盯 Serato DJ Lite 和 Serato DJ Pro, got %v", got)
	}
	featuresRef().Players = map[string]bool{playerQQMusic: true, playerKugou: true}

	// 勾了但没选中的播放器不算(勾选记录保留,选回来自动恢复 —— 跟 Swift 侧 PlayerLinkage.effective 同一规则)。
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{playerSpotify: true}
	if got := companionLaunchProcessNames(); len(got) != 0 {
		t.Errorf("勾了未选中的 spotify 不该盯任何进程, got %v", got)
	}

	// 空列表 = 明确关掉。
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{}
	if got := companionLaunchProcessNames(); len(got) != 0 {
		t.Errorf("空列表应一个都不盯, got %v", got)
	}

	// 自动识别 + 勾了两个:候选是全量五个,勾的两个都在 → 盯两个。
	featuresRef().Players = map[string]bool{playerAuto: true}
	featuresRef().LaunchLyrimuseOnPlayers = map[string]bool{playerSpotify: true, playerAppleMusic: true}
	if got := companionLaunchProcessNames(); len(got) != 2 {
		t.Errorf("auto + 勾两个 应盯 2 个, got %v", got)
	}

	// 解析层:auto / 不认识的值被丢掉,缺失按空集合。
	if got := resolveLaunchLyrimuseOnPlayers([]string{playerAuto, "bogus", playerNetease}); len(got) != 1 || !got[playerNetease] {
		t.Errorf("resolveLaunchLyrimuseOnPlayers 应只留 netease, got %v", got)
	}
	// 每个内置播放器都认。
	for player := range playerBundleIDs {
		if got := resolveLaunchLyrimuseOnPlayers([]string{player}); !got[player] {
			t.Errorf("resolveLaunchLyrimuseOnPlayers 该认 %q, got %v", player, got)
		}
	}
	if got := resolveLaunchLyrimuseOnPlayers(nil); got == nil || len(got) != 0 {
		t.Errorf("缺失按空集合, got %v", got)
	}
}

// 引擎由 launchd 拉起时没有 UTF-8 locale:中文名的播放器进程照样要按名字认出来。父进程设成 C locale,
// 经名叫「汽水音乐」的符号链接起一个 sleep(p_comm 取链接名;拷一份系统二进制会被拒绝执行),processSnapshot 必须原样
// 读到这个名字。
func TestProcessSnapshotReadsNonASCIINamesWithoutLocale(t *testing.T) {
	t.Setenv("LC_ALL", "C")
	t.Setenv("LANG", "")
	t.Setenv("LC_CTYPE", "")
	bin := filepath.Join(t.TempDir(), "汽水音乐")
	if err := os.Symlink("/bin/sleep", bin); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(bin, "30")
	if err := cmd.Start(); err != nil {
		t.Skipf("起不了拷出来的 sleep: %v", err)
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	procs, ok := processSnapshot()
	if !ok {
		t.Fatal("ps 没跑成")
	}
	if !slices.Contains(procs["汽水音乐"], cmd.Process.Pid) {
		t.Fatalf("C locale 下没按名字认出「汽水音乐」(pid %d)", cmd.Process.Pid)
	}
}

// ps -axco pid=,comm= 的输出:PID 前面有对齐空格,名字可能带空格、可能是中文。
func TestParseProcessList(t *testing.T) {
	out := "    1 launchd\n  512 Google Chrome Helper\n98009 Music\n 9465 酷狗音乐\n98010 Music\n\nbogus line\n"
	got := parseProcessList(out)
	if len(got["Music"]) != 2 || got["Music"][0] != 98009 || got["Music"][1] != 98010 {
		t.Errorf("同名多个进程都要记下,得到 %v", got["Music"])
	}
	if len(got["Google Chrome Helper"]) != 1 {
		t.Errorf("名字带空格要整段保留,得到 %v", got)
	}
	if len(got["酷狗音乐"]) != 1 || got["酷狗音乐"][0] != 9465 {
		t.Errorf("中文名要认得出来,得到 %v", got["酷狗音乐"])
	}
	if _, ok := got["line"]; ok {
		t.Error("PID 不是数字的行该跳过")
	}
}

// 引擎自己叫 lyrimuse-engine,以 App 的进程名开头:只有引擎在跑时不能当成 App 在跑。
func TestEngineProcessIsNotTheApp(t *testing.T) {
	if got := parseProcessList("  101 lyrimuse-engine\n"); len(got[lyrimuseAppProcessName]) != 0 {
		t.Fatalf("只有引擎在跑,不该认成 App 在跑: %v", got)
	}
	if got := parseProcessList("  101 lyrimuse-engine\n  102 lyrimuse\n"); len(got[lyrimuseAppProcessName]) != 1 {
		t.Fatalf("App 也在跑时要认得出来: %v", got)
	}
	src, err := os.ReadFile("companionlaunch.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), `spawn.CommandContext(ctx, "pgrep", "-x", name)`) {
		t.Error("isProcessRunning 要用 pgrep -x 精确匹配,不然 lyrimuse 会命中 lyrimuse-engine")
	}
}

// 「刚启动」= 这一轮出现了上一轮没有的 PID:新开的、两次采样之间退出又重开的都算;PID 没变不算;
// 不在盯的名单里的不算。
func TestCompanionJustStarted(t *testing.T) {
	watch := []string{"Music", "Spotify"}
	cases := []struct {
		name      string
		prev, now map[string][]int
		want      string
	}{
		{"新开", map[string][]int{}, map[string][]int{"Spotify": {20}}, "Spotify"},
		{"一直在跑", map[string][]int{"Music": {10}}, map[string][]int{"Music": {10}}, ""},
		{"两次采样之间重开(PID 换了)", map[string][]int{"Music": {10}}, map[string][]int{"Music": {11}}, "Music"},
		{"退出了", map[string][]int{"Music": {10}}, map[string][]int{}, ""},
		{"没盯着的播放器", map[string][]int{}, map[string][]int{"QQMusic": {30}}, ""},
		{"两个都刚开,按名单顺序取第一个", map[string][]int{}, map[string][]int{"Music": {1}, "Spotify": {2}}, "Music"},
	}
	for _, c := range cases {
		if got := companionJustStarted(watch, c.prev, c.now); got != c.want {
			t.Errorf("%s: 得到 %q,期望 %q", c.name, got, c.want)
		}
	}
}

// 引擎刚起的第一轮只记录不判断:那时已经开着的播放器不算刚启动。之后照常比 PID。
func TestCompanionObserveSeedsOnFirstRound(t *testing.T) {
	watch := []string{"Music", "Spotify"}
	running := map[string][]int{"Music": {10}, "Spotify": {20}}
	got, next := companionObserve(watch, nil, running)
	if got != "" {
		t.Fatalf("第一轮不该判刚启动, got %q", got)
	}
	if len(next["Music"]) != 1 || len(next["Spotify"]) != 1 {
		t.Fatalf("第一轮要把在跑的记下来: %v", next)
	}
	if got, _ := companionObserve(watch, next, running); got != "" {
		t.Errorf("第二轮一直在跑也不算, got %q", got)
	}
	if got, _ := companionObserve(watch, next, map[string][]int{"Music": {11}, "Spotify": {20}}); got != "Music" {
		t.Errorf("之后重开要认出来, got %q", got)
	}
	if got, _ := companionObserve(watch, map[string][]int{}, map[string][]int{"Spotify": {20}}); got != "Spotify" {
		t.Errorf("上一轮记录为空(不是 nil)时照常判, got %q", got)
	}
}

// 不必盯的时候一个进程都不起:App 可用(它就在跑)、开关关着、没有要盯的播放器。
func TestCompanionWatchNeeded(t *testing.T) {
	watch := []string{"Music"}
	cases := []struct {
		label        string
		appAvailable bool
		enabled      bool
		names        []string
		want         bool
	}{
		{"App 不可用、开关开、有要盯的 → 盯", false, true, watch, true},
		{"App 可用 → 不盯", true, true, watch, false},
		{"开关关着 → 不盯", false, false, watch, false},
		{"没有要盯的播放器 → 不盯", false, true, nil, false},
	}
	for _, c := range cases {
		if got := companionWatchNeeded(c.appAvailable, c.enabled, c.names); got != c.want {
			t.Errorf("%s: 得到 %v", c.label, got)
		}
	}
}

// App 开着时不读进程表;App 一退出马上取基准,退出前就开着的播放器不算刚启动,之后重开的照常认出来。
func TestCompanionWatchSkipsWhileAppAvailable(t *testing.T) {
	watch := []string{"Music"}
	running := map[string][]int{}
	calls := 0
	sample := func() (map[string][]int, bool) {
		calls++
		return maps.Clone(running), true
	}
	base := time.Unix(1_000_000, 0)
	at := func(sec int) time.Time { return base.Add(time.Duration(sec) * time.Second) }
	var w companionWatch

	if got, _ := w.step(at(0), true, watch, sample); got != "" || calls != 1 {
		t.Fatalf("App 不在时第一轮马上读、只当基准: got %q, calls %d", got, calls)
	}
	if w.step(at(1), true, watch, sample); calls != 1 {
		t.Fatalf("不到间隔不该读, calls %d", calls)
	}
	running["Music"] = []int{10} // App 开着的时候打开了 Music
	for s := 2; s <= 30; s++ {
		w.step(at(s), false, watch, sample)
	}
	if calls != 1 || w.prev != nil {
		t.Fatalf("App 可用期间不该读、记录要作废: calls %d, prev %v", calls, w.prev)
	}
	if got, _ := w.step(at(31), true, watch, sample); got != "" || calls != 2 {
		t.Fatalf("App 刚退出马上取基准,开着的 Music 不算刚启动: got %q, calls %d", got, calls)
	}
	running["Music"] = []int{11}
	if got, _ := w.step(at(32), true, watch, sample); got != "" || calls != 2 {
		t.Fatalf("不到间隔不该读: got %q, calls %d", got, calls)
	}
	if got, _ := w.step(at(34), true, watch, sample); got != "Music" || calls != 3 {
		t.Errorf("重开的 Music 要认出来: got %q, calls %d", got, calls)
	}
}

// ps 没跑成:不动记录,隔满间隔再读,不会每秒起一次。
func TestCompanionWatchRetriesAfterInterval(t *testing.T) {
	calls := 0
	fail := func() (map[string][]int, bool) {
		calls++
		return nil, false
	}
	base := time.Unix(1_000_000, 0)
	var w companionWatch
	for s := 0; s < 3; s++ {
		w.step(base.Add(time.Duration(s)*time.Second), true, []string{"Music"}, fail)
	}
	if calls != 1 {
		t.Fatalf("失败后不到间隔不该再读, calls %d", calls)
	}
	w.step(base.Add(companionLaunchInterval), true, []string{"Music"}, fail)
	if calls != 2 {
		t.Errorf("满间隔要再读一次, calls %d", calls)
	}
}
