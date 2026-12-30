package main

import (
	"runtime"
	"sync"
)

// daemonWarmThreads 常驻进程开工前先建好的线程数,略多于它平时同时用到的(二十几个)。不够用时运行时照常再建,
// 只是那几个又会各占住一块堆。
const daemonWarmThreads = 32

// warmDaemonThreads 趁堆还只有几 MB 时把线程建够,只给常驻进程调,必须放在加载缓存之前。
//
// macOS(Apple 芯片)上运行时每建一个线程就在堆里分一块信号栈、mlock 住其中一页(runtime.mpreinit)。
// 系统为锁这一页把所在的整块映射切开,切开之后对这块映射的归还(MADV_FREE_REUSABLE)照样返回成功,
// 但不再从进程占用里扣掉。线程随用随建时锁页散落在整个堆里,回收过的内存就一直算在占用里
// (见 15 章决策 229)。运行时建好的线程不会退出,所以先建够一次就行;绑着线程退出的 goroutine 会带走线程,
// 这里一律先解绑再结束。
func warmDaemonThreads(n int) {
	var up, down sync.WaitGroup
	gate := make(chan struct{})
	up.Add(n)
	down.Add(n)
	for range n {
		go func() {
			defer down.Done()
			runtime.LockOSThread()
			defer runtime.UnlockOSThread()
			up.Done()
			<-gate
		}()
	}
	up.Wait()
	close(gate)
	down.Wait()
}
