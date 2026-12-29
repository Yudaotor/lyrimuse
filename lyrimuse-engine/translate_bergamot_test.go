package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// useFakeBergamot 打开 Bergamot 那一级,装上假翻译和一个空的模型目录,返回模型目录。
func useFakeBergamot(t *testing.T, fake func(context.Context, string, string, []string) ([]string, error)) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), bergamotModelsDirName)
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	// 目录时间放到过去,免得跟条目的 TranslationTS 落在同一秒。
	setBergamotModelsTime(t, dir, time.Now().Add(-time.Hour))
	saved, savedDir, savedTimeout, savedPressure := bergamotTranslator, bergamotModelsDir, bergamotTranslateTimeout, memoryPressureCritical
	savedFeatures := features()
	bergamotSkips.reset()
	bergamotTranslator = fake
	bergamotModelsDir = func() string { return dir }
	memoryPressureCritical = func() bool { return false }
	setTranslationEngine(translationEngineBergamot, true)
	t.Cleanup(func() {
		bergamotTranslator, bergamotModelsDir, bergamotTranslateTimeout, memoryPressureCritical = saved, savedDir, savedTimeout, savedPressure
		setFeatures(savedFeatures)
		bergamotSkips.reset()
	})
	return dir
}

func setBergamotModelsTime(t *testing.T, dir string, at time.Time) {
	t.Helper()
	if err := os.Chtimes(dir, at, at); err != nil {
		t.Fatal(err)
	}
}

// bergamotFake 给每行加「伯」前缀,记下每次收到的行。
func bergamotFake(calls *[][]string, mu *sync.Mutex) func(context.Context, string, string, []string) ([]string, error) {
	return func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		mu.Lock()
		defer mu.Unlock()
		*calls = append(*calls, append([]string(nil), lines...))
		return translateAll("伯", lines), nil
	}
}

func noOnDevice(context.Context, string, string, []string) ([]string, error) {
	return nil, errOnDeviceUnavailable
}

// googleServer 是假 Google:down 时回 503,echo 时原样退回(翻不动),否则每行加「谷」。
func googleServer(t *testing.T, mode string, calls *int32) {
	t.Helper()
	useFakeGoogle(t, func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(calls, 1)
		_ = r.ParseForm()
		lines := strings.Split(r.PostForm.Get("q"), "\n")
		switch mode {
		case "down":
			w.WriteHeader(http.StatusServiceUnavailable)
		case "echo":
			fmt.Fprint(w, googleReply(t, lines))
		default:
			fmt.Fprint(w, googleReply(t, translateAll("谷", lines)))
		}
	})
}

const bergamotSong = "[00:01.00]I found a secret note\n[00:02.00]You never let me go\n[00:03.00]Dancing in the dark\n"

// 链顺序:Google 正常就不起 Bergamot;Google 不通或翻不动才轮到它;它接得住就不再找 MyMemory。
func TestBergamotSitsBetweenGoogleAndMyMemory(t *testing.T) {
	for _, tc := range []struct {
		name, google, engines string
		off, noModels         bool
		bergamot, myMemory    int
	}{
		{name: "Google 正常", google: "ok", engines: "google=3"},
		{name: "Google 不通", google: "down", engines: "bergamot=3", bergamot: 1},
		{name: "Google 翻不动", google: "echo", engines: "bergamot=3", bergamot: 1},
		{name: "开关关着", google: "down", engines: "mymemory=3", off: true, myMemory: 1},
		{name: "一个模型都没装", google: "down", engines: "mymemory=3", noModels: true, myMemory: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls [][]string
			var mu sync.Mutex
			var google int32
			myMemory := setupTranslateStart(t)
			useFakeOnDevice(t, noOnDevice)
			dir := useFakeBergamot(t, bergamotFake(&calls, &mu))
			googleServer(t, tc.google, &google)
			setTranslationEngine(translationEngineBergamot, !tc.off)
			if tc.noModels {
				bergamotModelsDir = func() string { return filepath.Join(dir, "none") }
			}
			res, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, bergamotSong, "zh-CN", "", "")
			if err != nil {
				t.Fatal(err)
			}
			if res.engines != tc.engines || len(calls) != tc.bergamot || *myMemory != tc.myMemory || google == 0 {
				t.Fatalf("engines=%q bergamot=%d mymemory=%d google=%d", res.engines, len(calls), *myMemory, google)
			}
		})
	}
}

// 端上翻好了日文、Google 不通:Bergamot 只收剩下的英文行,补齐之后就当翻完,不找 MyMemory。
func TestBergamotFillsOnlyWhatGoogleOutageLeft(t *testing.T) {
	var calls [][]string
	var mu sync.Mutex
	var google int32
	myMemory := setupTranslateStart(t)
	useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		if !hasKana(lines[0]) {
			return nil, errOnDevicePackMissing
		}
		return translateAll("端", lines), nil
	})
	useFakeBergamot(t, bergamotFake(&calls, &mu))
	googleServer(t, "down", &google)
	res, err := machineTranslateLRCWithBase(context.Background(), translateClient, translateBaseURL, mixedJapaneseEnglishLRC, "zh-CN", "", "")
	if err != nil {
		t.Fatal(err)
	}
	if res.engines != "on-device=3 bergamot=2" || len(calls) != 1 || len(calls[0]) != 2 || *myMemory != 0 {
		t.Fatalf("engines=%q calls=%q mymemory=%d", res.engines, calls, *myMemory)
	}
}

// 缺模型、超时、helper 出错都记住,不会每首歌重起一遍;装好模型(目录时间变了)马上再试。
func TestBergamotFailureIsRememberedUntilModelsChange(t *testing.T) {
	for _, tc := range []struct {
		name string
		fail func(context.Context) error
	}{
		{"缺模型", func(context.Context) error { return errBergamotModelMissing }},
		{"helper 崩了", func(context.Context) error { return errors.New("signal: illegal instruction") }},
		{"超时", func(ctx context.Context) error { <-ctx.Done(); return ctx.Err() }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls int32
			dir := useFakeBergamot(t, func(ctx context.Context, _, _ string, _ []string) ([]string, error) {
				atomic.AddInt32(&calls, 1)
				return nil, tc.fail(ctx)
			})
			bergamotTranslateTimeout = 30 * time.Millisecond
			try := func() {
				out := make([]string, 2)
				pending, unanswered := translateWithBergamot(context.Background(), "zh-CN", onDeviceSkipTexts, []int{0, 1}, out, translationSources{})
				if len(pending) != 2 || len(unanswered) != 2 {
					t.Fatalf("没翻成的要整组交给下一级: %v %v", pending, unanswered)
				}
			}
			try()
			try()
			if calls != 1 {
				t.Fatalf("记住之后还在起 helper: %d 次", calls)
			}
			setBergamotModelsTime(t, dir, time.Now())
			try()
			if calls != 2 {
				t.Fatalf("装了新模型还被挡着: %d 次", calls)
			}
		})
	}
}

// 认不出语种、本来就是目标语言算回了话:不记「走不通」。
func TestBergamotNotNeededCountsAsAnswered(t *testing.T) {
	var calls int
	useFakeBergamot(t, func(context.Context, string, string, []string) ([]string, error) {
		calls++
		return nil, errBergamotNotNeeded
	})
	for range 2 {
		pending, unanswered := translateWithBergamot(context.Background(), "zh-CN", onDeviceSkipTexts, []int{0, 1}, make([]string, 2), translationSources{})
		if len(pending) != 2 || len(unanswered) != 0 {
			t.Fatalf("pending=%v unanswered=%v", pending, unanswered)
		}
	}
	if calls != 2 {
		t.Fatalf("起了 %d 次", calls)
	}
}

// 内存告急时不起 helper。
func TestBergamotSkipsUnderMemoryPressure(t *testing.T) {
	useFakeBergamot(t, func(context.Context, string, string, []string) ([]string, error) {
		t.Error("内存告急还起了 helper")
		return nil, errOnDeviceUnavailable
	})
	memoryPressureCritical = func() bool { return true }
	if pending, _ := translateWithBergamot(context.Background(), "zh-CN", onDeviceSkipTexts, []int{0, 1}, make([]string, 2), translationSources{}); len(pending) != 2 {
		t.Fatalf("pending=%v", pending)
	}
}

// 几首歌同时补译,同一刻只有一个 helper 在跑;等的那首被取消了就放手。
func TestBergamotRunsOneAtATime(t *testing.T) {
	var running, peak int32
	entered, release := make(chan struct{}, 4), make(chan struct{})
	useFakeBergamot(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		if n := atomic.AddInt32(&running, 1); n > atomic.LoadInt32(&peak) {
			atomic.StoreInt32(&peak, n)
		}
		entered <- struct{}{}
		<-release
		atomic.AddInt32(&running, -1)
		return translateAll("伯", lines), nil
	})
	run := func(ctx context.Context) []int {
		pending, _ := translateWithBergamot(ctx, "zh-CN", onDeviceSkipTexts, []int{0, 1}, make([]string, 2), translationSources{})
		return pending
	}
	var wg sync.WaitGroup
	for range 3 {
		wg.Go(func() {
			if p := run(context.Background()); len(p) != 0 {
				t.Errorf("排到了却没翻: %v", p)
			}
		})
	}
	<-entered
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if p := run(cancelled); len(p) != 2 {
		t.Errorf("取消了的不该再等: %v", p)
	}
	close(release)
	wg.Wait()
	if peak != 1 {
		t.Fatalf("同时跑了 %d 个", peak)
	}
}

// 只用本机翻译:自填密钥的服务、Google、MyMemory 一个请求都不发,Bergamot 紧跟端上补剩下的行。
func TestOnDeviceOnlyNeverTouchesNetwork(t *testing.T) {
	const key = "A|B|C"
	run := func(t *testing.T, song string) enrichEntry {
		t.Helper()
		enrichMu.Lock()
		enrichCache = enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt(song)}})
		startTranslationBackfillLocked(key, enrichCache.at(key))
		enrichMu.Unlock()
		waitTranslationDone(t, key)
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at(key)
	}
	setup := func(t *testing.T, onDevice, bergamot func(context.Context, string, string, []string) ([]string, error)) {
		t.Helper()
		myMemory := setupTranslateStart(t)
		useFakeOnDevice(t, onDevice)
		useFakeBergamot(t, bergamot)
		var google, userKey int32
		googleServer(t, "ok", &google)
		useFakeUserKey(t, userKeyServiceDeepL, func(w http.ResponseWriter, _ *http.Request) {
			atomic.AddInt32(&userKey, 1)
			w.WriteHeader(http.StatusInternalServerError)
		})
		setOnDeviceOnly(true)
		t.Cleanup(func() {
			if google != 0 || userKey != 0 || *myMemory != 0 {
				t.Errorf("只用本机却发了请求: userkey=%d google=%d mymemory=%d", userKey, google, *myMemory)
			}
		})
	}
	kanaOnly := func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		if !hasKana(lines[0]) {
			return nil, errOnDevicePackMissing
		}
		return translateAll("端", lines), nil
	}
	t.Run("端上剩下的归 Bergamot", func(t *testing.T) {
		var calls [][]string
		var mu sync.Mutex
		setup(t, kanaOnly, bergamotFake(&calls, &mu))
		if e := run(t, mixedJapaneseEnglishLRC); len(parseLRCLines(e.LyricsTr.String())) != 5 || e.LyricsTrSource != lyricsTrSourceMachine || len(calls) != 1 {
			t.Fatalf("tr=%q source=%q calls=%d", e.LyricsTr, e.LyricsTrSource, len(calls))
		}
	})
	t.Run("Bergamot 关着,端上够数就收下", func(t *testing.T) {
		setup(t, kanaOnly, noOnDevice)
		setTranslationEngine(translationEngineBergamot, false)
		if e := run(t, mixedJapaneseEnglishLRC); len(parseLRCLines(e.LyricsTr.String())) != 3 {
			t.Fatalf("tr=%q", e.LyricsTr)
		}
	})
	t.Run("本机接不住只节流,不记一次尝试", func(t *testing.T) {
		setup(t, noOnDevice, func(context.Context, string, string, []string) ([]string, error) { return nil, errBergamotModelMissing })
		e := run(t, bergamotSong)
		if !e.LyricsTr.IsZero() || e.TranslationRetryCount != 0 || e.TranslationTS == 0 {
			t.Fatalf("tr=%q retry=%d ts=%d", e.LyricsTr, e.TranslationRetryCount, e.TranslationTS)
		}
		if needsTranslationBackfill(e, key) {
			t.Fatal("节流期内不该再起")
		}
		setBergamotModelsTime(t, bergamotModelsDir(), time.Now().Add(time.Minute))
		if !needsTranslationBackfill(e, key) {
			t.Fatal("下载了模型该马上再试")
		}
	})
	t.Run("回了话但翻不动,照常记一次", func(t *testing.T) {
		setup(t, noOnDevice, func(_ context.Context, _, _ string, lines []string) ([]string, error) { return lines, nil })
		if e := run(t, bergamotSong); !e.LyricsTr.IsZero() || e.TranslationRetryCount != 1 {
			t.Fatalf("tr=%q retry=%d", e.LyricsTr, e.TranslationRetryCount)
		}
	})
	t.Run("翻到一半打开,后面的不发", func(t *testing.T) {
		setup(t, func(context.Context, string, string, []string) ([]string, error) {
			setOnDeviceOnly(true)
			return nil, errOnDeviceUnavailable
		}, noOnDevice)
		setOnDeviceOnly(false)
		run(t, bergamotSong)
	})
}

// 翻到一半关掉机翻:Bergamot 不起。
func TestMachineTranslationOffStopsBergamot(t *testing.T) {
	setupTranslateStart(t)
	useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
		featuresRef().LyricsMachineTranslation = false
		return nil, errOnDeviceUnavailable
	})
	useFakeBergamot(t, func(context.Context, string, string, []string) ([]string, error) {
		t.Error("关掉开关还起了 helper")
		return nil, errOnDeviceUnavailable
	})
	setOnDeviceOnly(true)
	if _, err := machineTranslateLRCWithBase(withTranslationSwitch(context.Background()), translateClient, "", bergamotSong, "zh-CN", "", ""); !errors.Is(err, errMachineTranslationOff) {
		t.Fatalf("err=%v", err)
	}
}

// useBergamotScript 把 helper 换成一段 sh,$IN 是它收到的请求;请求逐条追加到返回的文件。
func useBergamotScript(t *testing.T, body string) string {
	t.Helper()
	dir := t.TempDir()
	bin, log := filepath.Join(dir, bergamotHelperName), filepath.Join(dir, "requests")
	script := "#!/bin/sh\nIN=$(cat)\nprintf '%s\\n' \"$IN\" >> '" + log + "'\n" + body + "\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	saved := bergamotHelperPath
	bergamotHelperPath = func() string { return bin }
	t.Cleanup(func() { bergamotHelperPath = saved })
	return log
}

// 日译中两跳:第一跳只到英语,再起一次翻到中文;第一跳补上的句号不带进第二跳。
func TestBergamotTwoHops(t *testing.T) {
	log := useBergamotScript(t, `case "$IN" in
*'"source":"ja"'*) echo '{"ok":true,"source":"ja","target":"en","lines":["I want to see you."]}' ;;
*) echo '{"ok":true,"source":"en","target":"zh-Hans","lines":["我想见你。"]}' ;;
esac`)
	got, err := bergamotTranslate(context.Background(), "ja", "zh-Hans", []string{"会いたい"})
	if err != nil || len(got) != 1 || got[0] != "我想见你" {
		t.Fatalf("got=%q err=%v", got, err)
	}
	raw, _ := os.ReadFile(log)
	reqs := strings.Split(strings.TrimSpace(string(raw)), "\n")
	if len(reqs) != 2 || !strings.Contains(reqs[1], `"source":"en"`) || !strings.Contains(reqs[1], `"lines":["I want to see you"]`) {
		t.Fatalf("请求: %q", reqs)
	}
}

func TestParseBergamotReply(t *testing.T) {
	exit1 := errors.New("exit status 1")
	for _, tc := range []struct {
		out    string
		runErr error
		want   error
		failed bool
	}{
		{`{"ok":true,"target":"en","lines":["a","b"]}`, nil, nil, false},
		{`{"ok":true,"target":"en","lines":["a"]}`, nil, nil, true},
		{`{"ok":false,"reason":"model-missing","missing":["ja-en"]}`, exit1, errBergamotModelMissing, true},
		{`{"ok":false,"reason":"model-missing","source":"ja","missing":["ja-en"]}`, exit1, errBergamotModelMissing, true},
		{`{"ok":false,"reason":"same-language"}`, exit1, errBergamotNotNeeded, true},
		{`{"ok":false,"reason":"undetected-source"}`, exit1, errBergamotNotNeeded, true},
		{`{"ok":false,"reason":"engine-error: boom"}`, exit1, nil, true},
		{``, errors.New("signal: killed"), nil, true},
		{`not json`, nil, nil, true},
	} {
		_, err := parseBergamotReply([]byte(tc.out), tc.runErr, 2)
		if (err != nil) != tc.failed || (tc.want != nil && !errors.Is(err, tc.want)) {
			t.Errorf("%s: err=%v", tc.out, err)
		}
		if tc.want == nil && tc.failed && errors.Is(err, errOnDeviceUnavailable) {
			t.Errorf("%s: 真故障不该算成走不通", tc.out)
		}
	}
}

// helper 缺模型时报回它认出来的源语言:挂在错误上,errors.Is 照旧认得出缺模型。
func TestBergamotModelMissingCarriesDetectedSource(t *testing.T) {
	_, err := parseBergamotReply([]byte(`{"ok":false,"reason":"model-missing","source":"es","missing":["es-en"]}`), errors.New("exit status 1"), 1)
	if !errors.Is(err, errBergamotModelMissing) || !errors.Is(err, errOnDeviceUnavailable) || missingSourceOf(err) != "es" {
		t.Fatalf("err=%v source=%q", err, missingSourceOf(err))
	}
	if _, err := parseBergamotReply([]byte(`{"ok":false,"reason":"model-missing","missing":["es-en"]}`), errors.New("exit status 1"), 1); missingSourceOf(err) != "" {
		t.Fatalf("没报源语言就不挂: %v", err)
	}
}

// 引擎认的 reason 在 helper 源码里都有。
func TestBergamotReasonContract(t *testing.T) {
	raw, err := os.ReadFile("../lyrimuse/native/bergamot/lyrics-translate-bergamot.mm")
	if err != nil {
		t.Skipf("读不到 helper 源码: %v", err)
	}
	for _, reason := range []string{"same-language", "undetected-source", "model-missing"} {
		if !strings.Contains(string(raw), `@"`+reason+`"`) {
			t.Errorf("helper 不产出 %q", reason)
		}
	}
}

func TestCleanBergamotLine(t *testing.T) {
	for _, tc := range []struct{ orig, tr, target, want string }{
		{"I miss you", "我想念你。", "zh-Hans", "我想念你"},
		{"I miss you.", "我想念你。", "zh-Hans", "我想念你。"},
		{"la la la", "拉拉·拉拉", "zh-Hans", "拉拉拉拉"},
		{"Ana·Maria", "安娜·玛丽亚", "zh-Hans", "安娜·玛丽亚"},
		{"well, why?", "嗯, 为什么?", "zh-Hans", "嗯，为什么？"},
		{"at 3:15", "在3:15", "zh-Hans", "在3:15"},
		{"1,000 miles", "1,000英里", "zh-Hans", "1,000英里"},
		{"你是谁", "Who’s “you”", "en", `Who's "you"`},
		{"you", "Toi, l’amour", "fr", "Toi, l’amour"},
	} {
		if got := cleanBergamotLine(tc.orig, tc.tr, tc.target); got != tc.want {
			t.Errorf("%q → %q,想要 %q", tc.tr, got, tc.want)
		}
	}
}

// 交给 helper 识别的组缺模型:按 helper 报回来的源语言记(同 TestOnDeviceMissingKeyedByHelperDetectedSource),缺西英模型不挡英语。
func TestBergamotMissingModelDoesNotBlockSameScript(t *testing.T) {
	var calls int32
	useFakeBergamot(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
		atomic.AddInt32(&calls, 1)
		if lines[0] == "Te quiero tanto" {
			return nil, withMissingSource(errBergamotModelMissing, "es")
		}
		return []string{"我非常爱你"}, nil
	})
	translateWithBergamot(context.Background(), "zh-CN", []string{"Te quiero tanto"}, []int{0}, make([]string, 1), translationSources{})
	translateWithBergamot(context.Background(), "zh-CN", []string{"Te quiero tanto"}, []int{0}, make([]string, 1), translationSources{scripts: map[lyricScript]string{scriptLatin: "es"}})
	out := make([]string, 1)
	pending, _ := translateWithBergamot(context.Background(), "zh-CN", []string{"I love you so much"}, []int{0}, out, translationSources{})
	if len(pending) != 0 || out[0] == "" {
		t.Fatalf("缺西英模型挡住了英语: pending=%v out=%q", pending, out)
	}
	if got := atomic.LoadInt32(&calls); got != 2 {
		t.Fatalf("识别出是西班牙语的那次该直接跳过、英语照常翻: 起了 %d 次 helper", got)
	}
}
