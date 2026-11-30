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
// 跟引擎自己取它交的封面同一条路),取到写成封面目录里的 `<键>.img`,取不到写 `<键>.miss`。App 先看封面目录里有没有
// `<键>.img`,没有才投请求、等这两个文件之一。见 09 章决策 501。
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
		if err != nil || json.Unmarshal(data, &req) != nil || req.URL == "" || pluginCoverKey(req.URL) != key {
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

// servePluginCover 取一张、把结果写成文件。封面目录里已经有这张就不再取(两档缩略图各投了一份请求的那种)。
func servePluginCover(ctx context.Context, key string, req pluginCoverRequest) {
	defer func() {
		pluginCoverServe.mu.Lock()
		delete(pluginCoverServe.inFlight, key)
		pluginCoverServe.mu.Unlock()
	}()
	img := filepath.Join(pluginCoverDir, key+".img")
	miss := filepath.Join(pluginCoverDir, key+".miss")
	if _, err := os.Stat(img); err == nil {
		_ = os.Remove(miss)
		return
	}
	select {
	case pluginCoverServe.slots <- struct{}{}:
	case <-ctx.Done():
		return
	}
	data := pluginCoverAppFetch(ctx, req.URL, req.Source)
	<-pluginCoverServe.slots
	if data == nil {
		noteFileErr("write", miss, writeFileAtomicUnlogged(miss, nil))
		slog.Info("plugin cover: not fetched for the app", "source", req.Source, "key", key)
		return
	}
	noteFileErr("write", img, writeFileAtomicUnlogged(img, data))
	_ = os.Remove(miss)
	pluginCoverServe.mu.Lock()
	pluginCoverServe.writes++
	prune := pluginCoverServe.writes%20 == 0
	pluginCoverServe.mu.Unlock()
	if prune {
		prunePluginCovers(time.Now())
	}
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

// declares:source 此刻登记着,且 rawURL 过得了它清单的 pluginDeclaredLink。
func (r *pluginCoverRegistry) declares(source, rawURL string) bool {
	r.mu.Lock()
	fetcher := r.fetchers[source]
	r.mu.Unlock()
	return fetcher != nil && pluginDeclaredLink(fetcher.hosts, rawURL) != ""
}

// forgetPluginCoverFiles 删掉 urls 在封面目录里的图和记号(来源被移除、它名下的东西清掉时)。
func forgetPluginCoverFiles(urls []string) {
	if pluginCoverDir == "" {
		return
	}
	for _, u := range urls {
		key := pluginCoverKey(u)
		_ = os.Remove(filepath.Join(pluginCoverDir, key+".img"))
		_ = os.Remove(filepath.Join(pluginCoverDir, key+".miss"))
	}
}

// prunePluginCovers 清掉过期的记号和写到一半的临时文件,图超过 pluginCoverKeepFiles 张或 pluginCoverKeepBytes 时从最旧的删起。
func prunePluginCovers(now time.Time) {
	if pluginCoverDir == "" {
		return
	}
	entries, err := os.ReadDir(pluginCoverDir)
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
	for _, ent := range entries {
		name := ent.Name()
		path := filepath.Join(pluginCoverDir, name)
		info, err := ent.Info()
		if err != nil || ent.IsDir() {
			continue
		}
		if !strings.HasSuffix(name, ".img") {
			if now.Sub(info.ModTime()) > pluginCoverStaleAfter {
				_ = os.Remove(path)
			}
			continue
		}
		images = append(images, kept{path, info.Size(), info.ModTime()})
		total += info.Size()
	}
	sort.Slice(images, func(i, j int) bool { return images[i].mod.Before(images[j].mod) })
	for len(images) > 0 && (len(images) > pluginCoverKeepFiles || total > pluginCoverKeepBytes) {
		_ = os.Remove(images[0].path)
		total -= images[0].size
		images = images[1:]
	}
}

// removeIfStale 删掉 ent 这个过了 pluginCoverStaleAfter 的文件。
func removeIfStale(path string, ent os.DirEntry) {
	if info, err := ent.Info(); err == nil && time.Since(info.ModTime()) > pluginCoverStaleAfter {
		_ = os.Remove(path)
	}
}
