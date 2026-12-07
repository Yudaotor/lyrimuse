package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// App 显示自定义歌词来源交的封面时不自己连那个地址:它在请求目录里投一份 `<键>.json`(`{"url","source"}`,键是地址
// 的 SHA-256 前 32 位十六进制),引擎经那个来源的出口取图(pluginCoverBytes:主机名单、重定向每一跳、冷却、额度、令牌桶,
// 跟引擎自己取它交的封面同一条路),取到写成封面目录下按请求里的来源分的子目录(`<插件 id>/`)里的 `<键>.img`,取不到写
// `<键>.miss`。App 先看那里有没有 `<键>.img`,没有才投请求、等这两个文件之一。按来源分目录,是为了移除来源时整个删掉,
// 不靠只在进程里的来路表(引擎重启过就不全了)。见 09 章决策 501。
//
// 请求里的来源名只在来路表还没记过这个地址时用(App 从搜索子进程的结果里看到的封面,常驻进程没经手):那个来源此刻
// 登记着、地址过得了它清单的 pluginDeclaredLink,才记进来路表再取;否则当没取到。
//
// 文件名与 App 侧 PluginCoverFetch 逐字一致。

const (
	pluginCoverRequestDirName = clientName + "-plugin-cover-requests"
	pluginCoverDirName        = clientName + "-plugin-covers"
	// pluginCoverAppWorkers:同时经出口取几张。各来源的令牌桶、冷却照样各管各的。
	pluginCoverAppWorkers = 4
	// pluginCoverStaleAfter:没取到的记号、没认领的请求、认领后进程退了留下的文件,过了这么久清掉。
	pluginCoverStaleAfter    = time.Hour
	pluginCoverPollInterval  = 2 * time.Second
	pluginCoverClaimedSuffix = ".claimed"
)

var (
	pluginCoverRequestDir string
	pluginCoverDir        string
	// pluginCoverKeepFiles / pluginCoverKeepBytes:封面目录里的图超过这么多张或这么大时,从最旧的删起。单测调小。
	pluginCoverKeepFiles       = 600
	pluginCoverKeepBytes int64 = 96 << 20
)

// pluginCoverServe 管在途的请求:同一个键同时只取一次,同时最多 pluginCoverAppWorkers 张。
var pluginCoverServe = struct {
	mu       sync.Mutex
	inFlight map[string]bool
	slots    chan struct{}
	writes   int
	// running:在取的那几个 goroutine,单测等它们做完。
	running sync.WaitGroup
}{inFlight: map[string]bool{}, slots: make(chan struct{}, pluginCoverAppWorkers)}

// pluginCoverAppFetch 取一张图;单测换成假的。
var pluginCoverAppFetch = pluginCoverForApp

type pluginCoverRequest struct {
	URL    string `json:"url"`
	Source string `json:"source"`
}

// pluginCoverKey:App 和引擎给同一个地址起的文件名。
func pluginCoverKey(rawURL string) string {
	sum := sha256.Sum256([]byte(rawURL))
	return hex.EncodeToString(sum[:])[:32]
}

// setPluginCoverDirs 在 main() 启动时调一次:建好两个目录,清掉过期的文件,封面目录超出上限的删到上限以内。
func setPluginCoverDirs() {
	pluginCoverRequestDir = configFilePath(pluginCoverRequestDirName)
	pluginCoverDir = configFilePath(pluginCoverDirName)
	noteFileErr("mkdir", pluginCoverRequestDir, os.MkdirAll(pluginCoverRequestDir, 0o700))
	noteFileErr("mkdir", pluginCoverDir, os.MkdirAll(pluginCoverDir, 0o700))
	prunePluginCovers(time.Now())
}

// setOneShotPluginCoverDir:一次性子命令(apply-enrich-edit)里只记封面目录的路径,不建目录、不淘汰:移除来源并清歌词时
// 照样删得到它的子目录(pluginCovers.forget)。cfgDir 是这个子命令解析出的配置目录。
func setOneShotPluginCoverDir(cfgDir string) {
	pluginCoverDir = filepath.Join(cfgDir, pluginCoverDirName)
}

// startPluginCoverWatcher 请求目录一变就扫一次,由 run() 单开 goroutine,ctx 取消时退出。
func startPluginCoverWatcher(ctx context.Context) {
	if pluginCoverRequestDir == "" {
		return
	}
	writes, ticker := requestWakeups(ctx, pluginCoverRequestDir, pluginCoverPollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-writes:
		case <-ticker.C:
		}
		processPluginCoverRequests(ctx)
	}
}

// processPluginCoverRequests 认领请求目录里的每一份请求,各起一个 goroutine 去取(受 pluginCoverAppWorkers 限)。
func processPluginCoverRequests(ctx context.Context) {
	entries, err := os.ReadDir(pluginCoverRequestDir)
	if err != nil {
		return
	}
	for _, ent := range entries {
		name := ent.Name()
		if ent.IsDir() || !strings.HasSuffix(name, ".json") {
			// 认领之后进程退了留下的、App 写到一半退了留下的临时文件:过期后清掉。
			removeIfStale(filepath.Join(pluginCoverRequestDir, name), ent)
			continue
		}
		key := strings.TrimSuffix(name, ".json")
		path := filepath.Join(pluginCoverRequestDir, name)
		claimed := path + pluginCoverClaimedSuffix
		if os.Rename(path, claimed) != nil {
			continue
		}
		data, err := os.ReadFile(claimed)
		_ = os.Remove(claimed)
		var req pluginCoverRequest
		if err != nil || json.Unmarshal(data, &req) != nil || req.URL == "" || pluginCoverKey(req.URL) != key ||
			pluginCoverSourceDir(req.Source) == "" {
			slog.Warn("plugin cover: ignoring malformed request", "name", name)
			continue
		}
		pluginCoverServe.mu.Lock()
		busy := pluginCoverServe.inFlight[key]
		pluginCoverServe.inFlight[key] = true
		pluginCoverServe.mu.Unlock()
		if busy {
			continue
		}
		pluginCoverServe.running.Add(1)
		go func() {
			defer pluginCoverServe.running.Done()
			servePluginCover(ctx, key, req)
		}()
	}
}

// servePluginCover 取一张、把结果写成文件。封面目录里已经有这张就不再取(两档缩略图各投了一份请求的那种),中继那边
// 正在取同一张就等它(storedPluginCover)。没取到时来源还登记着就写 `<键>.miss`(子目录没有就建);来源已经移除、
// 子目录删了的,不为它重新建出来,App 等满时限当没有。只看子目录在不在不够:还没取成功过的来源也没有子目录(见 09 章决策 515)。
func servePluginCover(ctx context.Context, key string, req pluginCoverRequest) {
	defer func() {
		pluginCoverServe.mu.Lock()
		delete(pluginCoverServe.inFlight, key)
		pluginCoverServe.mu.Unlock()
	}()
	dir := pluginCoverSourceDir(req.Source)
	miss := filepath.Join(dir, key+".miss")
	data := storedPluginCover(ctx, req.URL, req.Source, func(ctx context.Context) []byte {
		select {
		case pluginCoverServe.slots <- struct{}{}:
		case <-ctx.Done():
			return nil
		}
		defer func() { <-pluginCoverServe.slots }()
		return pluginCoverAppFetch(ctx, req.URL, req.Source)
	})
	if data != nil {
		_ = os.Remove(miss)
		return
	}
	if ctx.Err() != nil {
		return
	}
	if pluginCovers.registered(req.Source) {
		noteFileErr("mkdir", dir, os.MkdirAll(dir, 0o700))
		noteFileErr("write", miss, writeFileAtomicUnlogged(miss, nil))
	} else if info, err := os.Stat(dir); err == nil && info.IsDir() {
		noteFileErr("write", miss, writeFileAtomicUnlogged(miss, nil))
	}
	slog.Info("plugin cover: not fetched for the app", "source", req.Source, "key", key)
}

// pluginCoverFlight:同一张图(按 `<键>.img` 的路径)正在取的那一次,别的调用方等它的结果。
type pluginCoverFlight struct {
	done chan struct{}
	data []byte
	// background:发起方走的是后台档(中继);cut:发起方的 ctx 在取完之前结束了。done 关闭之前写好。
	background bool
	cut        bool
}

// worthRetrying:这一次没取到,等着的调用方(ctx 是它自己的)该不该自己再取一次。只在没取到的原因可能跟等着的一方无关时
// 再取:发起方自己被取消 / 到点(cut),或者发起方是后台档、等着的是前台。后一种按档位判,不分发起方是被出口闸挡下还是
// 真取了没拿到:真没拿到的前台再取一次同样拿不到,随后写 .miss,不会反复取。发起方跟它同档、没取到的不再取,
// 同一张图不经出口取第二次。见 09 章决策 509。
func (f *pluginCoverFlight) worthRetrying(ctx context.Context) bool {
	return f.data == nil && (f.cut || (f.background && !isBackgroundOutbound(ctx)))
}

var pluginCoverFlights = struct {
	mu sync.Mutex
	m  map[string]*pluginCoverFlight
}{m: map[string]*pluginCoverFlight{}}

// pluginCoverFlightJoined:单测钩子,有调用方等上了别人正在取的那一次时调;正式运行为 nil。
var pluginCoverFlightJoined func()

// storedPluginCover:source 交的封面 rawURL 的字节。封面目录里已有就读它;没有就调 fetch 取,同一张图同一时刻只取一次
// (App 请求和中继共用这一处),取到写进来源子目录(这时才建目录)、计数,每写 20 张淘汰一次。没取到为 nil。
// ctx 带着调用方的档位(中继是后台档),fetch 拿到的就是它。等别人那一次没取到时,按 worthRetrying 自己再取至多一次。
func storedPluginCover(ctx context.Context, rawURL, source string, fetch func(context.Context) []byte) []byte {
	dir := pluginCoverSourceDir(source)
	if dir == "" {
		return nil
	}
	img := filepath.Join(dir, pluginCoverKey(rawURL)+".img")
	for joined := 0; ; joined++ {
		if data, err := os.ReadFile(img); err == nil && len(data) > 0 {
			return data
		}
		pluginCoverFlights.mu.Lock()
		f, ok := pluginCoverFlights.m[img]
		if !ok {
			f = &pluginCoverFlight{done: make(chan struct{}), background: isBackgroundOutbound(ctx)}
			pluginCoverFlights.m[img] = f
			pluginCoverFlights.mu.Unlock()
			return fetchPluginCoverFlight(ctx, f, dir, img, fetch)
		}
		pluginCoverFlights.mu.Unlock()
		if hook := pluginCoverFlightJoined; hook != nil {
			hook()
		}
		select {
		case <-f.done:
		case <-ctx.Done():
			return nil
		}
		if joined > 0 || !f.worthRetrying(ctx) {
			return f.data
		}
	}
}

// fetchPluginCoverFlight:storedPluginCover 里登记了 f 的那一方去取。
func fetchPluginCoverFlight(ctx context.Context, f *pluginCoverFlight, dir, img string, fetch func(context.Context) []byte) []byte {
	defer func() {
		pluginCoverFlights.mu.Lock()
		delete(pluginCoverFlights.m, img)
		pluginCoverFlights.mu.Unlock()
		close(f.done)
	}()
	// 登记之前别人刚取完、写好了:读它,不再取。
	if data, err := os.ReadFile(img); err == nil && len(data) > 0 {
		f.data = data
		return data
	}
	data := fetch(ctx)
	if data == nil {
		f.cut = ctx.Err() != nil
		return nil
	}
	f.data = data
	noteFileErr("mkdir", dir, os.MkdirAll(dir, 0o700))
	noteFileErr("write", img, writeFileAtomicUnlogged(img, data))
	pluginCoverServe.mu.Lock()
	pluginCoverServe.writes++
	prune := pluginCoverServe.writes%20 == 0
	pluginCoverServe.mu.Unlock()
	if prune {
		prunePluginCovers(time.Now())
	}
	return data
}

// pluginCoverForApp:App 要显示的这张封面经交它的来源的出口取到的字节;没取到为 nil。来路表还没记过这个地址时,
// 只认 source 此刻登记着、地址过得了它清单的那种(见文件头)。
func pluginCoverForApp(ctx context.Context, rawURL, source string) []byte {
	if !pluginCovers.fromPlugin(rawURL) {
		if !strings.HasPrefix(source, pluginSourcePrefix) || !pluginCovers.declares(source, rawURL) {
			return nil
		}
		pluginCovers.note(source, rawURL)
	}
	data, _ := pluginCoverBytes(ctx, rawURL, coverImageMaxBytes)
	return data
}

// registered:source 此刻登记着。
func (r *pluginCoverRegistry) registered(source string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.fetchers[source] != nil
}

// declares:source 此刻登记着,且 rawURL 过得了它清单的 pluginDeclaredLink。
func (r *pluginCoverRegistry) declares(source, rawURL string) bool {
	r.mu.Lock()
	fetcher := r.fetchers[source]
	r.mu.Unlock()
	return fetcher != nil && pluginDeclaredLink(fetcher.hosts, rawURL) != ""
}

// pluginCoverSourceDir:来源 source 的图放在哪个子目录;不是合规的插件来源名(或封面目录没设)时为空。
func pluginCoverSourceDir(source string) string {
	if pluginCoverDir == "" || !purgeablePluginSource(source) {
		return ""
	}
	return filepath.Join(pluginCoverDir, strings.TrimPrefix(source, pluginSourcePrefix))
}

// forgetPluginCoverFiles 删掉 source 那个子目录(来源被移除、它名下的东西清掉时)。
func forgetPluginCoverFiles(source string) {
	if dir := pluginCoverSourceDir(source); dir != "" {
		noteFileErr("remove", dir, os.RemoveAll(dir))
	}
}

// prunePluginCovers 清掉过期的记号、写到一半的临时文件和封面目录顶层的散文件,各来源子目录里的图合起来超过
// pluginCoverKeepFiles 张或 pluginCoverKeepBytes 时从最旧的删起;清完空着、又过了 pluginCoverStaleAfter 没动过的来源子目录删掉
// (刚建出来、正要写图的那种不删)。
func prunePluginCovers(now time.Time) {
	if pluginCoverDir == "" {
		return
	}
	sources, err := os.ReadDir(pluginCoverDir)
	if err != nil {
		return
	}
	type kept struct {
		path string
		size int64
		mod  time.Time
	}
	var images []kept
	var total int64
	stale := func(path string, info os.FileInfo) {
		if now.Sub(info.ModTime()) > pluginCoverStaleAfter {
			_ = os.Remove(path)
		}
	}
	for _, src := range sources {
		top := filepath.Join(pluginCoverDir, src.Name())
		if !src.IsDir() {
			if info, err := src.Info(); err == nil {
				stale(top, info)
			}
			continue
		}
		entries, err := os.ReadDir(top)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			name := ent.Name()
			path := filepath.Join(top, name)
			info, err := ent.Info()
			if err != nil || ent.IsDir() {
				continue
			}
			if !strings.HasSuffix(name, ".img") {
				stale(path, info)
				continue
			}
			images = append(images, kept{path, info.Size(), info.ModTime()})
			total += info.Size()
		}
	}
	sort.Slice(images, func(i, j int) bool { return images[i].mod.Before(images[j].mod) })
	for len(images) > 0 && (len(images) > pluginCoverKeepFiles || total > pluginCoverKeepBytes) {
		_ = os.Remove(images[0].path)
		total -= images[0].size
		images = images[1:]
	}
	for _, src := range sources {
		if !src.IsDir() {
			continue
		}
		top := filepath.Join(pluginCoverDir, src.Name())
		info, err := os.Stat(top)
		if err != nil || now.Sub(info.ModTime()) <= pluginCoverStaleAfter {
			continue
		}
		if left, err := os.ReadDir(top); err == nil && len(left) == 0 {
			_ = os.Remove(top)
		}
	}
}

// removeIfStale 删掉 ent 这个过了 pluginCoverStaleAfter 的文件。
func removeIfStale(path string, ent os.DirEntry) {
	if info, err := ent.Info(); err == nil && time.Since(info.ModTime()) > pluginCoverStaleAfter {
		_ = os.Remove(path)
	}
}
