package main

import (
	"os"
	"runtime/debug"
	"sync/atomic"
)

// daemonGCPercent 常驻进程的回收目标:堆长到上一轮回收后存活量的 1.5 倍就回收(Go 默认 2 倍)。存活量的大头是
// 整份歌词缓存,默认那一档要多占百来 MB(见 15 章决策 20)。
//
// 别换成固定的内存上限(debug.SetMemoryLimit):存活量跟着曲库长,超过上限之后回收会一刻不停地跑。
const daemonGCPercent = 50

// tuneDaemonGC 只给常驻进程调,放在加载缓存之前。环境变量 GOGC 设了就照它。
func tuneDaemonGC() {
	daemonMemory.Store(true)
	if os.Getenv("GOGC") != "" {
		return
	}
	debug.SetGCPercent(daemonGCPercent)
}

// daemonMemory:这是常驻进程(tuneDaemonGC 调过)。
var daemonMemory atomic.Bool

// releaseSpareMemory 回收一遍、把空出来的页当场还给系统。只在一段会把堆顶高几十 MB 的重活做完之后调(启动收尾、整库建实体表):
// 运行时自己要等下一轮回收再慢慢还,没放歌时那要好几分钟,而且只还到回收目标的 1.1 倍。代价是一次完整回收(3 万首的库约 0.1 秒
// CPU),别放进跟着放歌走的路径。见 15 章决策 229。
func releaseSpareMemory() {
	if daemonMemory.Load() {
		debug.FreeOSMemory()
	}
}
