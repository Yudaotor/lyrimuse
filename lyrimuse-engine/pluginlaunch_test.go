package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// 引擎拉起真的 plugin-host(cmd/plugin-host 编出来的那个可执行文件)跑一个夹具插件,上游是本机的假服务器。
// 夹具插件按歌名选行为:平常的歌名去问上游,别的几个是对抗脚本(死循环、吃内存、卡在打不断的原生调用里)。
// 对抗脚本的结局都不看机器快慢:hog 分配完拿着那 1 GB 等一个永远不结束的 Promise,自己不会应答;native 的第一条语句
// 就是一次打不断、自己也结束不了的原生调用(在 2^53-1 个下标里找一个不存在的值,不占内存)。

// launchFixtureBody 是夹具插件的脚本正文,base 是假上游的地址。
func launchFixtureBody(base string) string {
	return `const base = ` + strconv.Quote(base) + `;
let kept = null;
module.exports = { lyrics: { async search(q, ctx) {
  switch (q.title) {
    case "spin": for (;;) {}
    case "hog": kept = "x".repeat(2 ** 30); await new Promise(() => {}); return [];
    case "native": Array.prototype.indexOf.call({ length: 2 ** 53 - 1 }, 1); return [];
    case "hold": kept = new Array(4000000).fill(1.5); await ctx.fetch(base + "/hang"); return [];
    case "slow": await ctx.fetch(base + "/slow"); return [];
    case "limited": await ctx.fetch(base + "/limited"); return [];
    case "visit": await ctx.storage.set("visits", ((await ctx.storage.get("visits")) || 0) + 1, { ttlSecs: 3600 }); return [];
    case "language": {
      const seen = JSON.stringify(q.language === undefined ? null : q.language);
      return (await ctx.fetch(base + "/search?title=language&language=" + encodeURIComponent(seen), { responseType: "json" })).body.items;
    }
  }
  const res = await ctx.fetch(base + "/search?title=" + encodeURIComponent(q.search.title), { responseType: "json" });
  return res.body.items;
} } };`
}

// launchUpstream 是假上游:/search 交一条带歌词的条目(请求带了 language 参数的记下来),/slow 拖 1.2 秒才答、/hang 拖 8 秒
// (请求被取消就提前结束),/limited 答 429、让等两分钟。
type launchUpstream struct {
	*httptest.Server
	mu         sync.Mutex
	userAgents []string
	languages  []string
}

func newLaunchUpstream(t *testing.T) *launchUpstream {
	t.Helper()
	u := &launchUpstream{}
	u.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		u.mu.Lock()
		u.userAgents = append(u.userAgents, r.UserAgent())
		u.mu.Unlock()
		switch r.URL.Path {
		case "/search":
			if r.URL.Query().Has("language") {
				u.mu.Lock()
				u.languages = append(u.languages, r.URL.Query().Get("language"))
				u.mu.Unlock()
			}
			item := map[string]any{"id": "1", "title": r.URL.Query().Get("title"), "artist": "Snapshot Artist", "durationSecs": 70,
				"lyrics": map[string]any{"lines": snapshotStubLRC}}
			_ = json.NewEncoder(w).Encode(map[string]any{"items": []any{item}})
		case "/slow", "/hang":
			wait := 1200 * time.Millisecond
			if r.URL.Path == "/hang" {
				wait = 8 * time.Second
			}
			select {
			case <-r.Context().Done():
			case <-time.After(wait):
			}
			_, _ = w.Write([]byte("{}"))
		case "/limited":
			w.Header().Set("Retry-After", "120")
			w.WriteHeader(http.StatusTooManyRequests)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(u.Close)
	return u
}

// realSupervised 是一个夹具插件接着真 plugin-host 的那一套,不经登记表:几条用例可以同时跑。
type realSupervised struct {
	supervisor *pluginHostSupervisor
	provider   *twoStageProvider

	mu     sync.Mutex
	logged []string
}

func (r *realSupervised) logs() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return strings.Join(r.logged, "\n")
}

func newRealSupervised(t *testing.T, binary, id string, upstream *launchUpstream, policy pluginHostPolicy) *realSupervised {
	t.Helper()
	fixture := pluginFixture{id: id, manifest: map[string]any{"hosts": []any{upstream.URL}, "requery": "self"}, body: launchFixtureBody(upstream.URL)}
	manifest, _, err := parsePluginFile([]byte(fixture.text()), pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	r := &realSupervised{}
	r.supervisor = newPluginHostSupervisor(manifest.sourceName(), policy, func(stderrLine func(string)) (pluginHostHandle, error) {
		return launchPluginHost(binary, stderrLine)
	}, func(format string, args ...any) {
		r.mu.Lock()
		r.logged = append(r.logged, fmt.Sprintf(format, args...))
		r.mu.Unlock()
	})
	services := r.supervisor.services()
	outbound := newPluginOutbound(manifest.sourceName(), manifest.Limits)
	services.HTTP, services.Gate = outbound, outbound
	source := newPluginSource(manifest, fixture.text(), r.supervisor, services, r.supervisor.engineLimits())
	r.supervisor.attach(source)
	r.provider = newPluginLyricProvider(source)
	t.Cleanup(r.supervisor.retire)
	return r
}

// ask 用歌名 title 问一次这个插件,返回结果和花了多久。
func (r *realSupervised) ask(ctx context.Context, title string) (SourceResult, time.Duration) {
	start := time.Now()
	result := r.provider.Resolve(ctx, ProviderQuery{Artist: "Snapshot Artist", Title: title, DurationSecs: 70}, RoundEnv{})
	return result, time.Since(start)
}

// pid:这个插件此刻在跑的进程,没有时是 0。
func (r *realSupervised) pid() int {
	if session := r.supervisor.current.Load(); session != nil && !session.exited() {
		return session.Pid()
	}
	return 0
}

// ended 等到最近一次进程结束被记下来,返回那条记录。
func (r *realSupervised) ended(t *testing.T) pluginHostEndRecord {
	t.Helper()
	for deadline := time.Now().Add(15 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		if state := r.supervisor.state(); !state.Running && state.LastEnd.Reason != "" {
			return state.LastEnd
		}
	}
	t.Fatalf("15 秒里没等到进程结束;日志:\n%s", r.logs())
	return pluginHostEndRecord{}
}

// loggedSoon 等到日志里出现 want(进程结束的那一行是在状态记下之后才写的)。
func (r *realSupervised) loggedSoon(want string) bool {
	for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		if strings.Contains(r.logs(), want) {
			return true
		}
	}
	return false
}

func processGone(pid int) bool {
	for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		if syscall.Kill(pid, 0) == syscall.ESRCH {
			return true
		}
	}
	return false
}

func TestEngineRunsPluginsInTheRealPluginHost(t *testing.T) {
	binary, err := testbin.Build(t.TempDir(), "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	upstream := newLaunchUpstream(t)
	t.Cleanup(func() {
		// 这条用例拉起的 plugin-host 一个都不许留下。
		out, _ := exec.Command("/usr/bin/pgrep", "-f", binary).Output()
		if left := strings.TrimSpace(string(out)); left != "" {
			t.Errorf("测完还留着 plugin-host 进程:%s", left)
		}
	})

	// 目录里放一个插件、打开它的开关:一轮搜索经登记表问到它,拿到歌词候选。进程套着沙箱、拿到的环境是空的;请求经插件的
	// 网络出口发出去(记在它的源名下);收掉之后进程没了。
	t.Run("目录里的插件经登记表被问到", func(t *testing.T) {
		builtinSourcesOff(t)
		saved := pluginHostExecutablePath
		pluginHostExecutablePath = func() (string, error) { return binary, nil }
		t.Cleanup(func() { pluginHostExecutablePath = saved })
		const id = "org.example.launch"
		pluginFixture{id: id, manifest: map[string]any{"hosts": []any{upstream.URL}, "requery": "self"},
			body: launchFixtureBody(upstream.URL)}.install(t, configFilePath(pluginsDirName), "")
		featuresRef().LyricPlugins = lyricPluginSettings{On: pluginsOn(id)}
		guard := sharedHostGuard()
		guard.sourceBudget = lyricSourceBudgetPerHour

		m := newLyricPluginManager(configFilePath(pluginsDirName), configFilePath(pluginStatusFileName), "")
		t.Cleanup(func() {
			m.shutDown()
			_ = setDynamicLyricProviders(nil)
		})
		m.reconcile()
		if got := registeredPlugins(); !slices.Equal(got, []string{"plugin:" + id}) {
			t.Fatalf("登记的来源 %v;状态文件里:%+v", got, m.statusLocked())
		}
		_, finished := startSnapshotRound(context.Background())
		if got := recvWithin(t, finished, "这一轮结束"); !slices.Equal(got, []string{"plugin:" + id}) {
			t.Fatalf("这一轮出候选的来源 %v,期望只有这个插件", got)
		}
		supervisor := m.loaded[id].supervisor
		session := supervisor.current.Load()
		if session == nil || session.exited() || !seatbelt.Check(session.Pid()) {
			t.Fatal("插件的进程该在跑、套着沙箱")
		}
		pid := session.Pid()
		if out, _ := exec.Command("/bin/ps", "-E", "-ww", "-o", "command=", "-p", strconv.Itoa(pid)).Output(); strings.TrimSpace(string(out)) != binary {
			t.Errorf("进程的命令行和环境该只有可执行文件自己:%q", out)
		}
		upstream.mu.Lock()
		agents := slices.Clone(upstream.userAgents)
		upstream.mu.Unlock()
		if len(agents) != 1 || agents[0] != pluginDefaultUserAgent() {
			t.Errorf("上游收到的请求 %q", agents)
		}
		if left, limited := guard.sourceBudgetLeft("plugin:" + id); !limited || left != pluginHourlyBudget-1 {
			t.Errorf("请求记在这个插件的小时额度上:还剩 %d(限额=%v)", left, limited)
		}
		// 对方限流(429,让等两分钟):冷却记在共享熔断器里这个插件的名下(经总管接上的记账闸),下一轮搜索开头就跳过它。
		lyricProviders().provider("plugin:"+id).Resolve(context.Background(), ProviderQuery{Artist: "Snapshot Artist", Title: "limited", DurationSecs: 70}, RoundEnv{})
		if left, cooling := sharedLyricSourceBreaker().coolingDown("plugin:" + id); !cooling || left < 100*time.Second || left > 120*time.Second {
			t.Errorf("被限流之后这个插件该冷却两分钟:冷却=%v,还剩 %s", cooling, left)
		}
		m.publishStatus()
		raw, err := os.ReadFile(m.statusPath)
		if err != nil || !strings.Contains(string(raw), `"running": true`) || !strings.Contains(string(raw), `"state": "loaded"`) {
			t.Errorf("状态文件:%s %v", raw, err)
		}
		// 脚本往 ctx.storage 里写的东西:引擎退出时落进插件目录里的 storage.json,过期时刻跟着存。
		for range 2 {
			lyricProviders().provider("plugin:"+id).Resolve(context.Background(), ProviderQuery{Artist: "Snapshot Artist", Title: "visit", DurationSecs: 70}, RoundEnv{})
		}
		m.shutDown()
		if !processGone(pid) || len(registeredPlugins()) != 0 {
			t.Errorf("收掉之后进程 %d 该没了、登记该撤掉", pid)
		}
		stored, err := os.ReadFile(filepath.Join(configFilePath(pluginsDirName), id, pluginStorageFileName))
		if err != nil || !strings.HasPrefix(string(stored), `{"version":1,"entries":{"visits":{"value":2,"expiresAt":`) {
			t.Errorf("存储文件:%s %v", stored, err)
		}
		// 进程结束由看着进程的那一路记下,shutDown 返回时可能还没记上:等到有记录再比。
		state := supervisor.state()
		for deadline := time.Now().Add(3 * time.Second); state.LastEnd.Reason == "" && time.Now().Before(deadline); state = supervisor.state() {
			time.Sleep(5 * time.Millisecond)
		}
		if state.LastEnd.Reason != pluginHostEndStopped || state.LastEnd.ExitCode != 0 {
			t.Errorf("正常收尾的进程以 0 退出:%+v", state.LastEnd)
		}
	})

	// 条目里记着语种的歌:重查时挂到 ctx 上的语种经适配器、线上的 query.language 到脚本手上(脚本原样带给假上游);
	// 条目没记语种的歌,脚本读到的 query 里没有这个字段。
	t.Run("已知的语种交到脚本手上", func(t *testing.T) {
		r := newRealSupervised(t, binary, "com.example.songlanguage", upstream, defaultPluginHostPolicy())
		const known, unknown = "Snapshot Artist|language|Known", "Snapshot Artist|language|Unknown"
		withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
			known:   {Lyrics: bt(snapshotStubLRC), SongLanguage: songLanguageCantonese},
			unknown: {Lyrics: bt(snapshotStubLRC)},
		}))
		for _, key := range []string{known, unknown} {
			enrichMu.Lock()
			ctx := withCachedSongLanguageLocked(context.Background(), key)
			enrichMu.Unlock()
			if result := r.provider.Resolve(ctx, ProviderQuery{Artist: "Snapshot Artist", Title: "language", DurationSecs: 70}, RoundEnv{}); result.lyr != snapshotStubLRC {
				t.Fatalf("%s:这一次该拿到歌词:%+v\n%s", key, result, r.logs())
			}
		}
		upstream.mu.Lock()
		seen := slices.Clone(upstream.languages)
		upstream.mu.Unlock()
		if !slices.Equal(seen, []string{`"yue"`, "null"}) {
			t.Errorf("脚本读到的 query.language 依次是 %q,期望记着粤语的那首是 \"yue\"、没记的没有这个字段", seen)
		}
	})

	t.Run("对抗", func(t *testing.T) {
		policy := defaultPluginHostPolicy()

		// 脚本死循环:1 秒后被 plugin-host 打断,这一次调用作废,进程和连接留着接着用。
		t.Run("死循环被打断、进程留着", func(t *testing.T) {
			t.Parallel()
			r := newRealSupervised(t, binary, "org.example.spin", upstream, policy)
			result, took := r.ask(context.Background(), "spin")
			pid := r.pid()
			if result.lyr != "" || took < time.Second || pid == 0 || r.provider.DiagnosedFailure() != twoStageFailureError {
				t.Fatalf("死循环的调用该在用满 1 秒执行时间之后作废:%s,pid %d,原因 %q", took, pid, r.provider.DiagnosedFailure())
			}
			if result, _ := r.ask(context.Background(), "Snapshot Song"); result.lyr != snapshotStubLRC || r.pid() != pid {
				t.Errorf("之后同一个进程照常干活:%+v,pid %d → %d", result, pid, r.pid())
			}
			if state := r.supervisor.state(); state.LastEnd.Reason != "" || !state.Running {
				t.Errorf("进程没死过:%+v", state)
			}
		})

		// 一次分配就越过 plugin-host 自己的内存自杀线:它以 86 退出,引擎读到这个死因。
		t.Run("内存越过自杀线以 86 退出", func(t *testing.T) {
			t.Parallel()
			own := policy
			own.MemoryLimit = 64 << 30
			r := newRealSupervised(t, binary, "org.example.hog", upstream, own)
			result, _ := r.ask(context.Background(), "hog")
			end := r.ended(t)
			if result.lyr != "" || end.Reason != pluginHostEndMemoryExceeded || end.ExitCode != pluginHostExitMemory {
				t.Fatalf("死因 %+v;日志:\n%s", end, r.logs())
			}
			if !r.loggedSoon("plugin:org.example.hog host ended: memory_exceeded (exit code 86)") || !r.loggedSoon("plugin:org.example.hog host stderr: ") {
				t.Errorf("死因和它的 stderr 要进日志:\n%s", r.logs())
			}
			if result, _ := r.ask(context.Background(), "Snapshot Song"); result.lyr != snapshotStubLRC {
				t.Errorf("死过一次之后下一个任务另拉进程:%+v\n%s", result, r.logs())
			}
		})

		// 进程占的内存过了引擎的硬杀线(这里调到 40 MB,脚本占住 60 多 MB 再去等一个要拖 8 秒的请求):引擎在轮询里杀掉它,
		// 不等那个请求。被杀的进程退出码多半是 -1(被信号结束);Kill 发完信号紧接着关管道,信号落在一个还没排上核的线程上时,
		// 读线程会先读到 stdin 到头、自己以 1 退出,死因照样是引擎杀的。
		t.Run("内存过了引擎的硬杀线被杀", func(t *testing.T) {
			t.Parallel()
			low := policy
			low.MemoryLimit = 40 << 20
			r := newRealSupervised(t, binary, "org.example.hold", upstream, low)
			result, took := r.ask(context.Background(), "hold")
			end := r.ended(t)
			if result.lyr != "" || end.Reason != pluginHostEndMemoryKilled || (end.ExitCode != -1 && end.ExitCode != 1) || took > 6*time.Second {
				t.Fatalf("死因 %+v,花了 %s(那个请求要拖 8 秒,该在那之前就杀掉);日志:\n%s", end, took, r.logs())
			}
		})

		// 卡在打不断的原生调用里:plugin-host 打断之后 800 毫秒不停,自己以 87 退出。
		t.Run("卡在原生调用里以 87 退出", func(t *testing.T) {
			t.Parallel()
			r := newRealSupervised(t, binary, "org.example.native", upstream, policy)
			_, took := r.ask(context.Background(), "native")
			end := r.ended(t)
			if end.Reason != pluginHostEndUnresponsive || end.ExitCode != pluginHostExitUnresponsive || took < 1800*time.Millisecond {
				t.Fatalf("死因 %+v,花了 %s;日志:\n%s", end, took, r.logs())
			}
		})

		// 任务被取消时脚本正卡在原生调用里:plugin-host 宽限 200 毫秒、打断之后再等 800 毫秒自己以 87 退出,
		// 引擎要到取消之后 1.5 秒才杀,所以读到的是 87,不是「被引擎杀掉」。
		t.Run("取消之后先读到 87、不是引擎先杀", func(t *testing.T) {
			t.Parallel()
			r := newRealSupervised(t, binary, "org.example.cancelled", upstream, policy)
			// 先让进程起来、握完手,下面那次调用才赶得上在截止之前发出去。
			if result, _ := r.ask(context.Background(), "Snapshot Song"); result.lyr != snapshotStubLRC {
				t.Fatalf("先问一次该成功:%+v\n%s", result, r.logs())
			}
			ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
			defer cancel()
			if _, took := r.ask(ctx, "native"); took > 1200*time.Millisecond {
				t.Errorf("任务到截止就该返回,不等进程(它要再过 1 秒才退):%s", took)
			}
			if end := r.ended(t); end.Reason != pluginHostEndUnresponsive || end.ExitCode != pluginHostExitUnresponsive {
				t.Fatalf("死因 %+v;日志:\n%s", end, r.logs())
			}
		})

		// 心跳看门狗(周期调到 150 毫秒,线是 750 毫秒):1.2 秒的慢调用期间心跳照来,不杀;进程被冻住(SIGSTOP)之后 5 个周期
		// 没有心跳,杀掉。
		t.Run("没有心跳的进程被杀", func(t *testing.T) {
			t.Parallel()
			fast := policy
			fast.HeartbeatInterval = 150 * time.Millisecond
			r := newRealSupervised(t, binary, "org.example.frozen", upstream, fast)
			if _, took := r.ask(context.Background(), "slow"); took < time.Second || r.pid() == 0 || r.supervisor.state().LastEnd.Reason != "" {
				t.Fatalf("心跳照来的慢调用不该被杀:花了 %s,%+v\n%s", took, r.supervisor.state(), r.logs())
			}
			pid := r.pid()
			frozen := make(chan struct{})
			go func() {
				defer close(frozen)
				time.Sleep(200 * time.Millisecond)
				_ = syscall.Kill(pid, syscall.SIGSTOP)
			}()
			_, took := r.ask(context.Background(), "slow")
			<-frozen
			end := r.ended(t)
			if end.Reason != pluginHostEndHeartbeatLost || took < 5*fast.HeartbeatInterval || !processGone(pid) {
				t.Fatalf("冻住的进程该在 5 个周期没有心跳之后被杀:死因 %+v,花了 %s;日志:\n%s", end, took, r.logs())
			}
		})

		// 引擎进程被强杀(SIGKILL,来不及收尾):它拉起的 plugin-host 读到 stdin 到头自己退出,不留孤儿。
		t.Run("引擎被强杀之后没有孤儿", func(t *testing.T) {
			t.Parallel()
			engine := exec.Command(os.Args[0], "-test.run=^TestPluginHostHelperEngine$", "-test.v")
			engine.Env = append(os.Environ(), "LYRIMUSE_TEST_PLUGIN_HOST_HELPER="+binary)
			stdout, err := engine.StdoutPipe()
			if err != nil {
				t.Fatal(err)
			}
			if err := engine.Start(); err != nil {
				t.Fatal(err)
			}
			defer func() {
				_ = engine.Process.Kill()
				_ = engine.Wait()
			}()
			hostPid := 0
			scanner := bufio.NewScanner(stdout)
			for scanner.Scan() {
				if rest, ok := strings.CutPrefix(scanner.Text(), "HOSTPID "); ok {
					hostPid, _ = strconv.Atoi(strings.TrimSpace(rest))
					break
				}
			}
			if hostPid == 0 || syscall.Kill(hostPid, 0) != nil || !seatbelt.Check(hostPid) {
				t.Fatalf("另起的那份引擎没拉起 plugin-host(pid %d)", hostPid)
			}
			if err := engine.Process.Signal(syscall.SIGKILL); err != nil {
				t.Fatal(err)
			}
			if !processGone(hostPid) {
				_ = syscall.Kill(hostPid, syscall.SIGKILL)
				t.Fatalf("引擎被强杀 3 秒之后 plugin-host(pid %d)还活着", hostPid)
			}
		})
	})
}

// 不是一条用例:TestEngineRunsPluginsInTheRealPluginHost 把测试二进制另起一份当「引擎」,由它拉起 plugin-host、握手、
// 报出进程号,然后一直等着被强杀。
func TestPluginHostHelperEngine(t *testing.T) {
	binary := os.Getenv("LYRIMUSE_TEST_PLUGIN_HOST_HELPER")
	if binary == "" {
		t.Skip("只在被另一条用例拉起时运行")
	}
	fixture := pluginFixture{id: "org.example.orphan", manifest: map[string]any{"requery": "self"}}
	manifest, _, err := parsePluginFile([]byte(fixture.text()), pluginManifestOptions{})
	if err != nil {
		t.Fatal(err)
	}
	supervisor := newPluginHostSupervisor(manifest.sourceName(), defaultPluginHostPolicy(), func(stderrLine func(string)) (pluginHostHandle, error) {
		return launchPluginHost(binary, stderrLine)
	}, t.Logf)
	source := newPluginSource(manifest, fixture.text(), supervisor, supervisor.services(), supervisor.engineLimits())
	supervisor.attach(source)
	task, err := source.BeginTask(context.Background(), twoStageTrack{Title: "x", Artist: "y"})
	if err != nil {
		t.Fatal(err)
	}
	defer task.End()
	fmt.Printf("\nHOSTPID %d\n", supervisor.current.Load().Pid())
	_ = os.Stdout.Sync()
	select {}
}

// 引擎等取消的应答的时限要明显大于 plugin-host 自己的两段时限之和(取消宽限 + 打断之后的硬线),它先退、引擎才读得到
// 退出码 87;心跳看门狗的线要在「一个周期 + 脚本执行上限 + 硬线」之上。plugin-host 那几个数在 internal/pluginhost/limits.go。
func TestEngineWaitsLongerThanThePluginHostsOwnLimits(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("internal", "pluginhost", "limits.go"))
	if err != nil {
		t.Fatal(err)
	}
	src := string(raw)
	for _, line := range []string{"jsTimePerCall: time.Second,", "interruptHardKill: 800 * time.Millisecond,", "cancelGrace: 200 * time.Millisecond,",
		"heapHardBytes: 280 << 20,", "exitSandboxNotApplied = 70", "exitSandboxLeaks = 71", "exitMemory = 86", "exitUnresponsive = 87"} {
		if !containsCode(src, line) {
			t.Fatalf("internal/pluginhost/limits.go 里找不到 %q:plugin-host 的上限或退出码变了,引擎这边跟着核一遍", line)
		}
	}
	const jsTime, hardKill, cancelGrace = time.Second, 800 * time.Millisecond, 200 * time.Millisecond
	if margin := pluginCancelKillWait - (cancelGrace + hardKill); margin < 400*time.Millisecond {
		t.Errorf("取消之后引擎等 %s,只比 plugin-host 的 %s 多 %s,读不稳退出码 87", pluginCancelKillWait, cancelGrace+hardKill, margin)
	}
	watchdog := time.Duration(pluginHostHeartbeatMisses) * pluginHeartbeatInterval
	if pluginHostHeartbeatMisses < 3 || watchdog < pluginHeartbeatInterval+jsTime+hardKill+time.Second {
		t.Errorf("心跳看门狗的线 %s 太紧:健康的进程最久隔 %s 才发一次心跳", watchdog, pluginHeartbeatInterval+jsTime+hardKill)
	}
	if pluginHostMemoryLimit <= 280<<20 {
		t.Errorf("引擎的内存硬杀线 %d 要在 plugin-host 自己的自杀线之上", pluginHostMemoryLimit)
	}
	if pluginHostExitSandboxNotApplied != 70 || pluginHostExitSandboxLeaks != 71 || pluginHostExitMemory != 86 || pluginHostExitUnresponsive != 87 || pluginHostExitRuntimeFatal != 2 {
		t.Error("引擎认的退出码跟 plugin-host 定的对不上")
	}
	if pluginHostIdleExit != 10*time.Minute || pluginHostMemoryPoll != 20*time.Millisecond || pluginMaxLoaded != 10 {
		t.Error("闲置 10 分钟、内存 20 毫秒轮询、最多 10 个插件是方案定的数")
	}
}
