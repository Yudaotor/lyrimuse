package main

import (
	"maps"
	"slices"
	"strconv"
)

// 插件来源的主版本号变了之后,它以前答了没有的歌按「新开的源」补问一次(见 09 章决策 480)。条目记下问它的那一轮它清单
// version 的主版本号(enrichEntry.LyricsPluginMajors,跟 LyricsSourcesEnabled 同一处写、同一个「连上了源才记」的条件),
// needsLyricsFirstFillFor 拿它跟现在登记着的那一份比。小版本变了不补问;没记这份账的老条目不触发。

// pluginMajorVersion:semver 写法的 version 的主版本号;不是 pluginSemverRe 认的写法返回 false。
func pluginMajorVersion(version string) (int, bool) {
	m := pluginSemverRe.FindStringSubmatch(version)
	if m == nil {
		return 0, false
	}
	n, err := strconv.Atoi(m[1])
	return n, err == nil
}

// pluginSourceMajor:source 是登记着的插件来源时,返回它清单 version 的主版本号。登记表里的动态来源外面包着一层
// dynamicLyricSource,这里直接看里面那份实现。
func pluginSourceMajor(source string) (int, bool) {
	provider := lyricProviders().provider(source)
	if dynamic, ok := provider.(*dynamicLyricSource); ok {
		provider = dynamic.inner
	}
	p, _ := provider.(*twoStageProvider)
	if p == nil {
		return 0, false
	}
	s, _ := p.backend.(*pluginSource)
	if s == nil || s.manifest == nil {
		return 0, false
	}
	return pluginMajorVersion(s.manifest.Version)
}

// pluginMajorsOf:sources 里登记着的插件来源各自此刻的主版本号;一个都没有返回 nil。
func pluginMajorsOf(sources []string) map[string]int {
	var out map[string]int
	for _, s := range sources {
		if major, ok := pluginSourceMajor(s); ok {
			if out == nil {
				out = map[string]int{}
			}
			out[s] = major
		}
	}
	return out
}

// pluginMajorChanged:prev 记着 source、它现在登记着、主版本号跟记的不一样。
func pluginMajorChanged(prev map[string]int, source string) bool {
	was, recorded := prev[source]
	if !recorded {
		return false
	}
	now, ok := pluginSourceMajor(source)
	return ok && now != was
}

// lyricPluginMajorChangedFor:prev 记着的插件来源里,现在开着、主版本号变了的有没有。bulk 为真时(补空扫描在问)只在播放
// 那一侧问的来源不算,理由同 lyricSourceEnabledSinceFor。
func lyricPluginMajorChangedFor(prev map[string]int, bulk bool) bool {
	for source := range prev {
		if bulk && onDemandOnlyLyricSource(source) {
			continue
		}
		if pluginMajorChanged(prev, source) {
			return true
		}
	}
	return false
}

// mergedPluginMajors:一轮结束后条目该记的那份主版本账。全源那一轮照这一轮的;只补问几个源的那一轮只换这几个源的,
// 别的来源留着上一次全源那轮记的(同 mergedSources)。
func (o lyricsRescoreOpts) mergedPluginMajors(prev, round map[string]int) map[string]int {
	if len(o.onlySources) == 0 {
		return round
	}
	out := maps.Clone(prev)
	for source, major := range round {
		if slices.Contains(o.onlySources, source) {
			if out == nil {
				out = map[string]int{}
			}
			out[source] = major
		}
	}
	return out
}
