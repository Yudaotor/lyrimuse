package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// App 和引擎给同一个地址起同一个文件名(App 侧 PluginCoverFetchTests 用同一组值)。
func TestPluginCoverKeyMatchesTheApp(t *testing.T) {
	if got := pluginCoverKey("https://lyrics.example/a.png"); got != "2765d72873e826b7958238d0e2a92732" {
		t.Errorf("键 = %s", got)
	}
	if pluginCoverRequestDirName != "lyrimuse-plugin-cover-requests" || pluginCoverDirName != "lyrimuse-plugin-covers" {
		t.Errorf("目录名跟 App 的 PluginCoverFetch 对不上:%s %s", pluginCoverRequestDirName, pluginCoverDirName)
	}
}

// usePluginCoverDirs:单测用的请求目录和封面目录,测完还原。
func usePluginCoverDirs(t *testing.T) (requests, covers string) {
	t.Helper()
	root := t.TempDir()
	savedReq, savedDir := pluginCoverRequestDir, pluginCoverDir
	pluginCoverRequestDir, pluginCoverDir = filepath.Join(root, "requests"), filepath.Join(root, "covers")
	for _, dir := range []string{pluginCoverRequestDir, pluginCoverDir} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { pluginCoverRequestDir, pluginCoverDir = savedReq, savedDir })
	return pluginCoverRequestDir, pluginCoverDir
}

func writePluginCoverRequest(t *testing.T, name, rawURL, source string) {
	t.Helper()
	body, _ := json.Marshal(pluginCoverRequest{URL: rawURL, Source: source})
	if err := os.WriteFile(filepath.Join(pluginCoverRequestDir, name+".json"), body, 0o600); err != nil {
		t.Fatal(err)
	}
}

// App 要显示的插件封面:经交它的来源的出口取(请求记在它名下、占它的令牌、不是后台);来路表没记过的地址只认请求里那个
// 来源登记着、地址在它清单里的;名单外的主机、没登记着的来源、冷却着的来源一个请求都不发。
func TestPluginCoverForAppGoesThroughTheSourceOutlet(t *testing.T) {
	useFreshPluginCovers(t)
	const cover = "https://lyrics.example/cover/9.png"
	picture := tinyPNG(t, 16)
	fetcher, doer, gate := fetchFixture(t, nil, func(_ context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
		return &pluginHTTPResponse{Status: http.StatusOK, Header: http.Header{}, Body: picture}, nil
	})
	source := fetcher.source
	sent := func() int { doer.mu.Lock(); defer doer.mu.Unlock(); return len(doer.seen) }
	ctx := context.Background()

	if data := pluginCoverForApp(ctx, cover, source); data != nil || sent() != 0 {
		t.Fatalf("来源没登记着:不取,得到 %d 字节、发了 %d 个请求", len(data), sent())
	}
	if pluginCovers.fromPlugin(cover) {
		t.Fatal("来源没登记着时不记进来路表")
	}
	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fetcher})
	for name, u := range map[string]string{
		"清单外的主机":   "https://other.example/cover/9.png",
		"不是 https": "http://localhost:8080/cover/9.png",
		"带用户名":     "https://user@lyrics.example/cover/9.png",
	} {
		if data := pluginCoverForApp(ctx, u, source); data != nil || sent() != 0 || pluginCovers.fromPlugin(u) {
			t.Errorf("%s:不取也不记,得到 %d 字节、发了 %d 个请求", name, len(data), sent())
		}
	}
	if data := pluginCoverForApp(ctx, cover, "netease"); data != nil || sent() != 0 {
		t.Errorf("请求说是内置来源的:不归这里取,发了 %d 个请求", sent())
	}

	before := gate.tokens
	if data := pluginCoverForApp(ctx, cover, source); !bytes.Equal(data, picture) || sent() != 1 {
		t.Fatalf("登记着、地址在清单里:经它的出口取到,得到 %d 字节、发了 %d 个请求", len(data), sent())
	}
	doer.mu.Lock()
	req := doer.seen[0]
	doer.mu.Unlock()
	if req.Source != source || req.Background || req.AllowAddr == nil || req.MaxBodyBytes != fetcher.maxResponseBytes {
		t.Errorf("这一跳该记在它名下、不是后台、带地址判定和它的响应上限:%+v", req)
	}
	if gate.tokens != before-1 {
		t.Errorf("占它自己的令牌:原有 %v,现在 %v", before, gate.tokens)
	}
	if !pluginCovers.fromPlugin(cover) {
		t.Error("取过之后记进来路表,引擎自己再取这张也走它的出口")
	}

	// 来路表里记的是先交它的那个来源:请求里报的别的来源不改它的去处。
	const other = "plugin:org.example.other"
	otherFetcher, otherDoer, _ := fetchFixture(t, nil, fetchOK("x"))
	otherFetcher.source = other
	pluginCovers.setFetchers(map[string]*pluginFetcher{source: fetcher, other: otherFetcher})
	if data := pluginCoverForApp(ctx, cover, other); !bytes.Equal(data, picture) || len(otherDoer.seen) != 0 {
		t.Errorf("记过来路的地址走先交它的来源的出口:得到 %d 字节,别的来源发了 %d 个", len(data), len(otherDoer.seen))
	}

	// 冷却着:不发。
	gate.Cooldown(time.Now(), time.Minute)
	n := sent()
	if data := pluginCoverForApp(ctx, cover, source); data != nil || sent() != n {
		t.Errorf("它在冷却:不取、不发请求,得到 %d 字节、多发了 %d 个", len(data), sent()-n)
	}
}

// 请求目录里的请求:取到写进来源子目录的 `<键>.img`、没取到写 `<键>.miss`;键对不上地址的、来源名不合规的、解不开的
// 丢掉;已有的不再取;同一个键在取的时候再来一份不重复取。
func TestPluginCoverRequestsAreServedAsFiles(t *testing.T) {
	requests, root := usePluginCoverDirs(t)
	covers := filepath.Join(root, "org.example.lyrics")
	if err := os.MkdirAll(covers, 0o700); err != nil {
		t.Fatal(err)
	}
	const good, bad, cached = "https://lyrics.example/a.png", "https://lyrics.example/b.png", "https://lyrics.example/c.png"
	picture := tinyPNG(t, 8)
	var mu sync.Mutex
	var asked []string
	askedNow := func() []string { mu.Lock(); defer mu.Unlock(); return append([]string(nil), asked...) }
	saved := pluginCoverAppFetch
	pluginCoverAppFetch = func(_ context.Context, rawURL, source string) []byte {
		mu.Lock()
		asked = append(asked, rawURL+" "+source)
		mu.Unlock()
		if rawURL == good {
			return picture
		}
		return nil
	}
	t.Cleanup(func() { pluginCoverAppFetch = saved })
	if err := os.WriteFile(filepath.Join(covers, pluginCoverKey(cached)+".img"), picture, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(covers, pluginCoverKey(good)+".miss"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	writePluginCoverRequest(t, pluginCoverKey(good), good, "plugin:org.example.lyrics")
	writePluginCoverRequest(t, pluginCoverKey(bad), bad, "plugin:org.example.lyrics")
	writePluginCoverRequest(t, pluginCoverKey(cached), cached, "plugin:org.example.lyrics")
	writePluginCoverRequest(t, strings.Repeat("0", 32), good, "plugin:org.example.lyrics")
	writePluginCoverRequest(t, pluginCoverKey(good+"#x"), good+"#x", "plugin:../escape")
	writePluginCoverRequest(t, pluginCoverKey(good+"#y"), good+"#y", "netease")
	if err := os.WriteFile(filepath.Join(requests, "junk.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}

	processPluginCoverRequests(context.Background())
	pluginCoverServe.running.Wait()

	if got, err := os.ReadFile(filepath.Join(covers, pluginCoverKey(good)+".img")); err != nil || !bytes.Equal(got, picture) {
		t.Errorf("取到的图写成 <键>.img:%v", err)
	}
	if _, err := os.Stat(filepath.Join(covers, pluginCoverKey(good)+".miss")); !os.IsNotExist(err) {
		t.Error("取到之后,上一次没取到的记号删掉")
	}
	if _, err := os.Stat(filepath.Join(covers, pluginCoverKey(bad)+".miss")); err != nil {
		t.Errorf("没取到写 <键>.miss:%v", err)
	}
	if got := askedNow(); len(got) != 2 {
		t.Errorf("只取 good、bad 两张(已有的不取,键对不上、来源名不合规、解不开的丢掉),实际取了:%v", got)
	}
	if left, _ := os.ReadDir(requests); len(left) != 0 {
		t.Errorf("请求都认领掉了,还剩 %d 个文件", len(left))
	}
	if dirs, _ := os.ReadDir(root); len(dirs) != 1 {
		t.Errorf("只有合规来源的子目录:%d 个", len(dirs))
	}

	// 在取的这一张又来一份请求:不重复取。
	pluginCoverServe.mu.Lock()
	pluginCoverServe.inFlight[pluginCoverKey(bad)] = true
	pluginCoverServe.mu.Unlock()
	writePluginCoverRequest(t, pluginCoverKey(bad), bad, "plugin:org.example.lyrics")
	processPluginCoverRequests(context.Background())
	pluginCoverServe.running.Wait()
	pluginCoverServe.mu.Lock()
	delete(pluginCoverServe.inFlight, pluginCoverKey(bad))
	pluginCoverServe.mu.Unlock()
	if got := askedNow(); len(got) != 2 {
		t.Errorf("同一个键在取时不再取:%v", got)
	}
}

// 封面目录各来源子目录里的图合起来按张数、总大小从最旧的删起;过期的记号、临时文件、顶层的散文件清掉,新的留着。
// 移除来源时整个删掉它的子目录,来路表里没有记录(引擎重启过)也删。
func TestPluginCoverFilesArePrunedAndForgotten(t *testing.T) {
	useFreshPluginCovers(t)
	_, root := usePluginCoverDirs(t)
	covers, other := filepath.Join(root, "org.example.lyrics"), filepath.Join(root, "org.example.other")
	for _, dir := range []string{covers, other} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	savedFiles, savedBytes := pluginCoverKeepFiles, pluginCoverKeepBytes
	pluginCoverKeepFiles, pluginCoverKeepBytes = 2, 1<<20
	t.Cleanup(func() { pluginCoverKeepFiles, pluginCoverKeepBytes = savedFiles, savedBytes })
	now := time.Now()
	put := func(name string, age time.Duration, size int) string {
		path := filepath.Join(covers, name) // "../" 开头的落在别的子目录或顶层
		if err := os.WriteFile(path, make([]byte, size), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, now.Add(-age), now.Add(-age)); err != nil {
			t.Fatal(err)
		}
		return path
	}
	oldest := put("a.img", 3*time.Hour, 10)
	middle := put("../org.example.other/b.img", 2*time.Hour, 10)
	newest := put("c.img", time.Minute, 10)
	staleMiss := put("d.miss", 2*time.Hour, 0)
	freshMiss := put("e.miss", time.Minute, 0)
	staleTemp := put("f.img.tmp.123", 2*time.Hour, 5)
	looseTop := put("../g.miss", 2*time.Hour, 0)
	prunePluginCovers(now)
	exists := func(p string) bool { _, err := os.Stat(p); return err == nil }
	if exists(oldest) || !exists(middle) || !exists(newest) {
		t.Errorf("超过张数从最旧的删:a=%v b=%v c=%v", exists(oldest), exists(middle), exists(newest))
	}
	if exists(staleMiss) || !exists(freshMiss) || exists(staleTemp) || exists(looseTop) {
		t.Errorf("过期的记号、临时文件、顶层散文件清掉,新的留着:d=%v e=%v f=%v g=%v", exists(staleMiss), exists(freshMiss), exists(staleTemp), exists(looseTop))
	}
	pluginCoverKeepBytes = 15
	prunePluginCovers(now)
	if exists(middle) || !exists(newest) {
		t.Errorf("超过总大小从最旧的删:b=%v c=%v", exists(middle), exists(newest))
	}

	img := put(pluginCoverKey("https://lyrics.example/z.png")+".img", 0, 4)
	keep := put("../org.example.other/"+pluginCoverKey("https://other.example/z.png")+".img", 0, 4)
	pluginCovers.forget("plugin:org.example.lyrics")
	if exists(img) || exists(covers) || !exists(keep) {
		t.Errorf("移除来源时删它的子目录、别的来源的留着:它的=%v 目录=%v 别的=%v", exists(img), exists(covers), exists(keep))
	}
	pluginCovers.forget("plugin:..")
	if !exists(keep) || !exists(root) {
		t.Error("不合规的来源名不删任何东西")
	}
}

// 一次性子命令 apply-enrich-edit(后台服务没在跑时 App 改走它)也认得封面目录:移除来源并清歌词时删得到它的子目录。
func TestOneShotEnrichEditForgetsPluginCovers(t *testing.T) {
	useFreshPluginCovers(t)
	saved := pluginCoverDir
	pluginCoverDir = ""
	t.Cleanup(func() { pluginCoverDir = saved })
	cfgDir := t.TempDir()
	covers := filepath.Join(cfgDir, pluginCoverDirName, "org.example.lyrics")
	if err := os.MkdirAll(covers, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(covers, "a.img"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	setOneShotPluginCoverDir(cfgDir)
	pluginCovers.forget("plugin:org.example.lyrics")
	if _, err := os.Stat(covers); !os.IsNotExist(err) {
		t.Fatalf("移除来源时删它的子目录:%v", err)
	}
	src, err := os.ReadFile("enrichedit.go")
	if err != nil {
		t.Fatal(err)
	}
	i := bytes.Index(src, []byte("func runApplyEnrichEditCLI("))
	j := bytes.Index(src[i:], []byte("applyEnrichEdit(req)"))
	if i < 0 || j < 0 || !containsCode(string(src[i:i+j]), "setOneShotPluginCoverDir(cfgDir)") {
		t.Fatal("runApplyEnrichEditCLI 在执行请求之前要设封面目录(setOneShotPluginCoverDir)")
	}
}

// 来源移除之后才到的请求:没取到时不为它把子目录重新建出来、也不写记号;淘汰时空着又久没动过的来源子目录删掉。
func TestPluginCoverRequestForRemovedSourceLeavesNoDirectory(t *testing.T) {
	useFreshPluginCovers(t)
	_, root := usePluginCoverDirs(t)
	saved := pluginCoverAppFetch
	pluginCoverAppFetch = func(context.Context, string, string) []byte { return nil }
	t.Cleanup(func() { pluginCoverAppFetch = saved })
	const cover = "https://lyrics.example/gone.png"
	dir := filepath.Join(root, "org.example.gone")
	servePluginCover(context.Background(), pluginCoverKey(cover), pluginCoverRequest{URL: cover, Source: "plugin:org.example.gone"})
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatalf("没取到时不建子目录:%v", err)
	}

	// 还登记着、只是从没取成功过的来源:子目录还没有,取不到也要写 .miss,App 不用等满时限。
	const live, liveCover = "plugin:org.example.live", "https://lyrics.example/first.png"
	pluginCovers.setFetchers(map[string]*pluginFetcher{live: {}})
	servePluginCover(context.Background(), pluginCoverKey(liveCover), pluginCoverRequest{URL: liveCover, Source: live})
	if _, err := os.Stat(filepath.Join(root, "org.example.live", pluginCoverKey(liveCover)+".miss")); err != nil {
		t.Fatalf("登记着的来源第一张就没取到时写 .miss:%v", err)
	}

	empty, fresh := filepath.Join(root, "org.example.empty"), filepath.Join(root, "org.example.fresh")
	for _, d := range []string{empty, fresh} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	old := time.Now().Add(-2 * pluginCoverStaleAfter)
	if err := os.Chtimes(empty, old, old); err != nil {
		t.Fatal(err)
	}
	prunePluginCovers(time.Now())
	if _, err := os.Stat(empty); !os.IsNotExist(err) {
		t.Errorf("空着又久没动过的来源子目录删掉:%v", err)
	}
	if _, err := os.Stat(fresh); err != nil {
		t.Errorf("刚建出来的空子目录留着:%v", err)
	}
}

// App 的请求和中继取同一张插件封面:同一时刻只经出口取一次,后到的等先到的那次;写进封面目录只计一次。
func TestPluginCoverAppAndRelayShareOneFetch(t *testing.T) {
	useFreshPluginCovers(t)
	usePluginCoverDirs(t)
	const cover, source = "https://lyrics.example/shared.png", "plugin:org.example.lyrics"
	picture := tinyPNG(t, 8)
	started, release, joined := make(chan struct{}), make(chan struct{}), make(chan struct{}, 4)
	var mu sync.Mutex
	fetches := 0
	saved, savedHook := pluginCoverAppFetch, pluginCoverFlightJoined
	pluginCoverAppFetch = func(context.Context, string, string) []byte {
		mu.Lock()
		fetches++
		first := fetches == 1
		mu.Unlock()
		if first {
			close(started)
			<-release
		}
		return picture
	}
	pluginCoverFlightJoined = func() { joined <- struct{}{} }
	t.Cleanup(func() { pluginCoverAppFetch, pluginCoverFlightJoined = saved, savedHook })
	pluginCoverServe.mu.Lock()
	writesBefore := pluginCoverServe.writes
	pluginCoverServe.mu.Unlock()

	relayDone := make(chan []byte, 1)
	go func() {
		data, _ := pluginCoverForRelay(context.Background(), cover, source)
		relayDone <- data
	}()
	<-started
	appDone := make(chan struct{})
	go func() {
		servePluginCover(context.Background(), pluginCoverKey(cover), pluginCoverRequest{URL: cover, Source: source})
		close(appDone)
	}()
	select {
	case <-joined:
	case <-time.After(5 * time.Second):
		t.Fatal("App 的请求应等上中继正在取的那一次")
	}
	close(release)
	<-appDone
	if data := <-relayDone; !bytes.Equal(data, picture) {
		t.Fatalf("中继拿到 %d 字节", len(data))
	}
	mu.Lock()
	n := fetches
	mu.Unlock()
	pluginCoverServe.mu.Lock()
	writes := pluginCoverServe.writes - writesBefore
	pluginCoverServe.mu.Unlock()
	if n != 1 || writes != 1 {
		t.Fatalf("经出口取 %d 次、计 %d 张,都该是 1", n, writes)
	}
	if got, err := os.ReadFile(filepath.Join(pluginCoverSourceDir(source), pluginCoverKey(cover)+".img")); err != nil || !bytes.Equal(got, picture) {
		t.Fatalf("写进封面目录:%v", err)
	}
}

// sharedCoverFlight:中继先取(发起方)、App 的请求等上它。first 是发起方那次取图(拿到中继的 ctx),之后各次交 picture。
// 交回 App 那边拿到的字节、中继那边拿到的字节和经出口取了几次。
func sharedCoverFlight(t *testing.T, relayCtx context.Context, first func(ctx context.Context) []byte) (app, relay []byte, fetches int) {
	t.Helper()
	useFreshPluginCovers(t)
	usePluginCoverDirs(t)
	const cover, source = "https://lyrics.example/retry.png", "plugin:org.example.lyrics"
	picture := tinyPNG(t, 8)
	started, joined := make(chan struct{}), make(chan struct{}, 4)
	var mu sync.Mutex
	var backgrounds []bool
	saved, savedHook := pluginCoverAppFetch, pluginCoverFlightJoined
	pluginCoverAppFetch = func(ctx context.Context, _, _ string) []byte {
		mu.Lock()
		backgrounds = append(backgrounds, isBackgroundOutbound(ctx))
		n := len(backgrounds)
		mu.Unlock()
		if n == 1 {
			close(started)
			<-joined
			return first(ctx)
		}
		return picture
	}
	pluginCoverFlightJoined = func() { joined <- struct{}{} }
	t.Cleanup(func() { pluginCoverAppFetch, pluginCoverFlightJoined = saved, savedHook })

	relayDone := make(chan []byte, 1)
	go func() {
		data, _ := pluginCoverForRelay(relayCtx, cover, source)
		relayDone <- data
	}()
	<-started
	servePluginCover(context.Background(), pluginCoverKey(cover), pluginCoverRequest{URL: cover, Source: source})
	relay = <-relayDone
	app, _ = os.ReadFile(filepath.Join(pluginCoverSourceDir(source), pluginCoverKey(cover)+".img"))
	mu.Lock()
	defer mu.Unlock()
	if len(backgrounds) > 0 && !backgrounds[0] {
		t.Fatal("中继那次取图走后台档")
	}
	if len(backgrounds) > 1 && backgrounds[1] {
		t.Fatal("App 自己再取走前台档")
	}
	if _, err := os.Stat(filepath.Join(pluginCoverSourceDir(source), pluginCoverKey(cover)+".miss")); err == nil && app != nil {
		t.Fatal("取到了还留着没取到的记号")
	}
	return app, relay, len(backgrounds)
}

// 中继先取、取到一半它自己超时了:等着的 App 请求不跟着当没有,自己再取一次。
func TestPluginCoverJoinerRefetchesWhenTheLeaderIsCut(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	app, relay, fetches := sharedCoverFlight(t, ctx, func(ctx context.Context) []byte {
		cancel()
		<-ctx.Done()
		return nil
	})
	if app == nil || relay != nil || fetches != 2 {
		t.Fatalf("App 拿到 %d 字节、中继 %d 字节、取 %d 次;App 该自己取到、共取 2 次", len(app), len(relay), fetches)
	}
}

// 中继走后台档被挡下(前台照样放行的那种):等着的前台 App 请求自己再取一次。
func TestPluginCoverForegroundJoinerRefetchesAfterABackgroundMiss(t *testing.T) {
	app, _, fetches := sharedCoverFlight(t, context.Background(), func(context.Context) []byte { return nil })
	if app == nil || fetches != 2 {
		t.Fatalf("App 拿到 %d 字节、取 %d 次;该自己取到、共取 2 次", len(app), fetches)
	}
}

// App 先取(前台)、真没取到:等着的中继(后台)不再经出口取第二次。
func TestPluginCoverBackgroundJoinerTakesAForegroundMiss(t *testing.T) {
	useFreshPluginCovers(t)
	usePluginCoverDirs(t)
	const cover, source = "https://lyrics.example/none.png", "plugin:org.example.lyrics"
	started, joined := make(chan struct{}), make(chan struct{}, 4)
	var mu sync.Mutex
	fetches := 0
	saved, savedHook := pluginCoverAppFetch, pluginCoverFlightJoined
	pluginCoverAppFetch = func(context.Context, string, string) []byte {
		mu.Lock()
		fetches++
		first := fetches == 1
		mu.Unlock()
		if first {
			close(started)
			<-joined
		}
		return nil
	}
	pluginCoverFlightJoined = func() { joined <- struct{}{} }
	t.Cleanup(func() { pluginCoverAppFetch, pluginCoverFlightJoined = saved, savedHook })

	appDone := make(chan struct{})
	go func() {
		servePluginCover(context.Background(), pluginCoverKey(cover), pluginCoverRequest{URL: cover, Source: source})
		close(appDone)
	}()
	<-started
	if data, err := pluginCoverForRelay(context.Background(), cover, source); data != nil || err == nil {
		t.Fatalf("中继该拿到没取到:%d 字节 %v", len(data), err)
	}
	<-appDone
	mu.Lock()
	defer mu.Unlock()
	if fetches != 1 {
		t.Fatalf("经出口取了 %d 次,该是 1", fetches)
	}
}
