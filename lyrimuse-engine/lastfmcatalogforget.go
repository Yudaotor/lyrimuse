package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
)

// ---- 作废一批编目结论 ----
//
// keep / match 判出来就不再重查(lastfmcatalog.go 头注)。判据用过的名字事后被认定不该用时(移除插件来源时它自报的
// 歌词署名,pluginsourceforget.go),靠这里把那几条结论删掉,下次放到时按现在的名字重判。只删、不联网。

var (
	// lastfmCatalogStoreMu:匹配器存一条结论(取快照到写完文件)和作废一批结论互斥,删掉的结论不会被一份更早的快照写回去。
	lastfmCatalogStoreMu sync.Mutex
	// lastfmCatalogForgetGen:每作废一次加一。一次判定开始时读它、存结论时对它(storeSince),中间被作废过就不存。
	lastfmCatalogForgetGen atomic.Int64
	// residentLastfmCatalog:常驻进程里上送用的匹配器(lastfmScrobblerIfEnabled 最近建的那个);没建过、没配只读 key 时为 nil。
	residentLastfmCatalog atomic.Pointer[lastfmCatalogMatcher]
)

// lastfmCatalogFilePath:编目缓存文件。没设 lastfmCatalogPath 的进程(apply-enrich-edit 子命令)按配置目录找。
func lastfmCatalogFilePath() string {
	if lastfmCatalogPath != "" {
		return lastfmCatalogPath
	}
	return configFilePath(clientName + "-lastfm-catalog.json")
}

// forgetLastfmCatalogMatches 删掉 stale 认出的编目结论:常驻匹配器内存里的那份和缓存文件里的那份。返回删了几条
// (同一个键两边都有只算一条)。在飞的判定由 lastfmCatalogForgetGen 挡住,不会把删掉的结论存回来。
func forgetLastfmCatalogMatches(stale func(key string, d lastfmCatalogDecision) bool) int {
	lastfmCatalogStoreMu.Lock()
	defer lastfmCatalogStoreMu.Unlock()
	lastfmCatalogForgetGen.Add(1)
	dropped := map[string]bool{}
	if c := residentLastfmCatalog.Load(); c != nil {
		c.mu.Lock()
		for k, d := range c.cache {
			if stale(k, d) {
				delete(c.cache, k)
				dropped[k] = true
			}
		}
		c.mu.Unlock()
	}
	for _, k := range dropLastfmCatalogFileKeys(lastfmCatalogFilePath(), stale) {
		dropped[k] = true
	}
	return len(dropped)
}

// dropLastfmCatalogFileKeys 从缓存文件里删掉 stale 认出的条目,返回删掉的键。其余条目按原始 JSON 原样写回
// (结构体里没有的字段不丢)。文件不在、读不出、解不开、写不回去都当没删。调用方持 lastfmCatalogStoreMu。
func dropLastfmCatalogFileKeys(path string, stale func(key string, d lastfmCatalogDecision) bool) []string {
	if !filepath.IsAbs(path) {
		return nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		if !os.IsNotExist(err) {
			noteFileErr("read", path, err)
		}
		return nil
	}
	var decisions map[string]lastfmCatalogDecision
	var raw map[string]json.RawMessage
	if json.Unmarshal(data, &decisions) != nil || json.Unmarshal(data, &raw) != nil {
		return nil
	}
	var keys []string
	for k, d := range decisions {
		if stale(k, d) {
			delete(raw, k)
			keys = append(keys, k)
		}
	}
	if len(keys) == 0 {
		return nil
	}
	out, err := json.Marshal(raw)
	if err != nil {
		return nil
	}
	if err := writeFileAtomic(path, out); err != nil {
		noteFileErr("write", path, err)
		return nil
	}
	return keys
}
