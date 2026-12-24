package main

import (
	"context"
	"log/slog"
	"sync"
	"time"
)

// 低电量模式:系统开着它时,没人在等结果的后台批量活停下,关掉后从停下的地方接着跑。见 15 章决策 199。
//
// 开没开由 App 写在播放状态文件里(`low_power`,见 appstate.go),poller 每读一次状态就交给 lowPower.set;App 不在、在退出、字段缺失都当没开,
// 状态只是过期(系统刚醒、App 一时卡住)时沿用上一次的。
// 停的办法是在两条之间等(waitLowPowerOff):正在做的那条照常做完、写回,不取消。等的时候只挂在一个通道上,不轮询。
//
// 新加后台批量活:启动延迟用 waitBackgroundStart,循环里每条之前调 waitLowPowerOff。握着锁、占着 enrichInflight、或者循环同时要接
// 用户请求的地方别在里面等,看 lowPower.on() 停下、关掉后再起(补空扫描、实体表与按实体同步歌词、导出读音这三处)。
// 正在放的那首、待播和同专辑预取、用户点出来的(手动补搜、全量扫库、重新匹配、手动搜索、存手改)、收听的提交与补发都不看它。

// lowPowerGate:低电量模式开没开。零值 = 没开。
type lowPowerGate struct {
	mu sync.Mutex
	// off 开着时非 nil,关掉那一刻 close。
	off chan struct{}
}

var lowPower lowPowerGate

// liftedAlready:没开时 lifted 给的通道,一直读得到。
var liftedAlready = func() chan struct{} {
	c := make(chan struct{})
	close(c)
	return c
}()

// set 记下此刻开没开,变了才打一行日志。
func (g *lowPowerGate) set(on bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	switch {
	case on && g.off == nil:
		g.off = make(chan struct{})
		slog.Info("low power mode: on, pausing background backfill")
	case !on && g.off != nil:
		close(g.off)
		g.off = nil
		slog.Info("low power mode: off, resuming background backfill")
	}
}

func (g *lowPowerGate) on() bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.off != nil
}

// lifted 给一个关掉低电量模式时读得到的通道;此刻没开的话马上读得到。读到之后可能又开了,要再看一次 on。
func (g *lowPowerGate) lifted() <-chan struct{} {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.off == nil {
		return liftedAlready
	}
	return g.off
}

// wait 等到低电量模式没开;没开时当场返回。ctx 取消时返回 false。
func (g *lowPowerGate) wait(ctx context.Context) bool {
	for g.on() {
		select {
		case <-ctx.Done():
			return false
		case <-g.lifted():
		}
	}
	return ctx.Err() == nil
}

// waitLowPowerOff:后台批量活每做一条之前调,低电量模式开着时等它关掉。返回 false = ctx 取消了,该收尾退出。
func waitLowPowerOff(ctx context.Context) bool { return lowPower.wait(ctx) }

// waitBackgroundStart:后台批量活开工前先等 d,再等低电量模式关掉。返回 false = ctx 取消了。
func waitBackgroundStart(ctx context.Context, d time.Duration) bool {
	return sleepCtx(ctx, d) && waitLowPowerOff(ctx)
}
