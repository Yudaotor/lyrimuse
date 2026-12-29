package main

import (
	"context"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// 自定义歌词来源顺带交的封面地址,引擎自己要取这张图(取主色、核动态封面、比清晰度、量尺寸)时走交它的那个来源的
// 网络出口(pluginFetcher 接 pluginOutbound):白名单、建立连接时的地址判定、重定向每一跳的核对、冷却、小时额度、
// 令牌桶都照那个来源的规矩,请求记在它名下。交它的来源此刻没登记着(停用、被自动停用、移除)时这张图
// 不取。见 09 章决策 493。
//
// 一个地址是不是哪个来源交的,记在进程内的来路表里,两处往里记:来源的结果进收集循环时(sealProviderResult)、常驻
// 进程启动时把缓存里已经记着的(条目的封面、判决里候选的封面)过一遍(seedPluginCoverOrigins)。

const (
	// pluginCoverFetchTimeout:经来源的出口取一张封面最多多久,连同它跟随的重定向。
	pluginCoverFetchTimeout = 4 * time.Second
	// pluginCoverOriginsMax:来路表最多记多少个地址。满了不再记新的。
	pluginCoverOriginsMax = 100000
)

type pluginCoverRegistry struct {
	mu sync.Mutex
	// origins:封面地址 → 交它的来源名。
	origins map[string]string
	// fetchers:来源名 → 它此刻的取图出口。只有登记着的来源有。
	fetchers map[string]*pluginFetcher
}

// pluginCovers:进程里的那一份来路表。
var pluginCovers = &pluginCoverRegistry{origins: map[string]string{}}

// note:coverURL 是 source 交的。同一个地址先记的算数。
func (r *pluginCoverRegistry) note(source, coverURL string) {
	if coverURL == "" || source == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if _, known := r.origins[coverURL]; !known && len(r.origins) < pluginCoverOriginsMax {
		r.origins[coverURL] = source
	}
}

// fromPlugin:coverURL 是不是某个自定义歌词来源交的。
func (r *pluginCoverRegistry) fromPlugin(coverURL string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.origins[coverURL] != ""
}

// pluginCoverOrigin:coverURL 是哪个自定义歌词来源交的,不是为空。来路表记着的为准;没记着时看条目自己记的封面来源
// coverSource 是不是 plugin: 开头。要离开这台机器的封面地址(lb.go 交给 ListenBrainz 的、relay.go 推给网页的)按它分流,
// 见 09 章决策 502。
func pluginCoverOrigin(coverURL, coverSource string) string {
	if coverURL == "" {
		return ""
	}
	pluginCovers.mu.Lock()
	source := pluginCovers.origins[coverURL]
	pluginCovers.mu.Unlock()
	if source != "" {
		return source
	}
	if strings.HasPrefix(coverSource, pluginSourcePrefix) {
		return coverSource
	}
	return ""
}

// route:coverURL 是某个来源交的时 fromPlugin 为 true,fetcher 是那个来源此刻的取图出口(它没登记着时为 nil)。
func (r *pluginCoverRegistry) route(coverURL string) (fetcher *pluginFetcher, fromPlugin bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	source := r.origins[coverURL]
	if source == "" {
		return nil, false
	}
	return r.fetchers[source], true
}

// setFetchers 把各来源的取图出口整份换成 fetchers(键是来源名;nil = 一个都没有)。
func (r *pluginCoverRegistry) setFetchers(fetchers map[string]*pluginFetcher) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.fetchers = fetchers
}

// forget 丢掉 source 交过的地址(来源被移除、它名下的东西清掉之后),连同替 App 取下的它的图(plugincoverapp.go)。
func (r *pluginCoverRegistry) forget(source string) {
	r.mu.Lock()
	for coverURL, from := range r.origins {
		if from == source {
			delete(r.origins, coverURL)
		}
	}
	r.mu.Unlock()
	forgetPluginCoverFiles(source)
}

// pluginCoverBytes:coverURL 是某个自定义歌词来源交的封面时 routed 为 true,data 是经那个来源的出口取到的图;没取到
// (来源没登记着、被它的冷却或额度挡下、对方没答 200、图比 maxBytes 大)时 data 为 nil。routed 为 false 的地址跟
// 自定义歌词来源无关,调用方照原来的办法取。
func pluginCoverBytes(ctx context.Context, coverURL string, maxBytes int) (data []byte, routed bool) {
	fetcher, fromPlugin := pluginCovers.route(coverURL)
	if !fromPlugin {
		return nil, false
	}
	if fetcher == nil {
		return nil, true
	}
	u, err := url.Parse(coverURL)
	if err != nil {
		return nil, true
	}
	result, fault := fetcher.fetch(ctx, &pluginFetchRequest{URL: u, Method: http.MethodGet, Header: http.Header{}, Timeout: pluginCoverFetchTimeout},
		isBackgroundOutbound(ctx), time.Now().Add(pluginCoverFetchTimeout))
	if fault != nil || result.Status != http.StatusOK || len(result.Body) > maxBytes {
		return nil, true
	}
	return result.Body, true
}

// seedPluginCoverOrigins 把缓存里已经记着的自定义歌词来源的封面记进来路表:封面来源是它的条目的封面,判决里它的候选的
// 封面。常驻进程启动时调一次。
func seedPluginCoverOrigins() {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	for _, e := range enrichCache.all() {
		if strings.HasPrefix(e.CoverSource, pluginSourcePrefix) {
			pluginCovers.note(e.CoverSource, e.CoverURL)
		}
		for _, d := range []*lyricsDecision{e.LyricsDecision, e.LyricsDecisionApplied} {
			if d == nil {
				continue
			}
			for _, c := range d.Candidates {
				if strings.HasPrefix(c.Source, pluginSourcePrefix) {
					pluginCovers.note(c.Source, c.CoverURL)
				}
			}
		}
	}
}
