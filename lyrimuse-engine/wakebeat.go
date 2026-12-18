package main

import (
	"sync"
	"time"
)

// 常驻循环的周期兜底(主轮询、伴随启动空闲兜底、请求循环兜底、分钟级的落盘 / 检查 / 重发)对齐到同一个节拍上:
// 周期是节拍整数倍的,由一个共用定时器在同一拍里一起叫醒。各自 time.NewTicker 时相位彼此错开,空闲时每个定时器
// 单独叫醒一次进程,每次连带运行时十几次线程唤醒;对齐后间隔不变,只是凑到同一拍。见 15 章决策 184。
//
// 周期短于节拍、或不是它整数倍的(盯不了目录时的亚秒轮询、伴随启动要盯时的 1 秒、测试里调小的间隔),照旧各自计时。

// sharedWakeBeat:引擎常驻循环共用的节拍。周期别调长:主轮询(pollInterval)和伴随启动空闲兜底都是 5 秒,
// 调长后它们会落回各自计时。
var sharedWakeBeat = &wakeBeat{period: 5 * time.Second}

// wakeBeat:共用节拍。有订阅时才计时,最后一个订阅退了就停表。
type wakeBeat struct {
	period time.Duration

	mu     sync.Mutex
	subs   map[*wakeBeatSub]struct{}
	ticker *time.Ticker
	stop   chan struct{}
	n      uint64 // 已走过的拍数,停表再起时接着数
}

type wakeBeatSub struct {
	every uint64
	next  uint64 // 下一次投递的拍号
	ch    chan<- time.Time
}

// fits 判周期 d 能不能挂到这个节拍上。
func (b *wakeBeat) fits(d time.Duration) bool {
	return b.period > 0 && d >= b.period && d%b.period == 0
}

// join:每 d(须满足 fits)往 ch 投一次当拍时刻,ch 满了这一拍就丢(同 time.Ticker)。只在拍号是 every 整数倍的
// 那几拍投,周期相同的订阅总在同一拍收到;第一次投在订阅后数满 every 拍以后的第一个这样的拍,离订阅不短于
// d 减一拍、不长于 2d(同 time.Ticker 先等一个周期)。返回取消函数,可重复调。
func (b *wakeBeat) join(d time.Duration, ch chan<- time.Time) func() {
	sub := &wakeBeatSub{every: uint64(d / b.period), ch: ch}
	b.mu.Lock()
	sub.next = alignUp(b.n+sub.every, sub.every)
	if b.subs == nil {
		b.subs = map[*wakeBeatSub]struct{}{}
	}
	b.subs[sub] = struct{}{}
	if b.ticker == nil {
		b.ticker = time.NewTicker(b.period)
		b.stop = make(chan struct{})
		go b.beatLoop(b.ticker, b.stop)
	}
	b.mu.Unlock()
	var once sync.Once
	return func() {
		once.Do(func() {
			b.mu.Lock()
			defer b.mu.Unlock()
			delete(b.subs, sub)
			if len(b.subs) == 0 && b.ticker != nil {
				b.ticker.Stop()
				close(b.stop)
				b.ticker, b.stop = nil, nil
			}
		})
	}
}

func (b *wakeBeat) beatLoop(t *time.Ticker, stop <-chan struct{}) {
	for {
		select {
		case <-stop:
			return
		case now := <-t.C:
			b.mu.Lock()
			// 停表和这一拍同时到时 select 可能先选到这一拍:表已经换掉或停了就不算。
			if b.ticker != t {
				b.mu.Unlock()
				return
			}
			b.tickLocked(now)
			b.mu.Unlock()
		}
	}
}

// tickLocked 走一拍:拍号加一,投给到点的订阅。调用方持有 b.mu。
func (b *wakeBeat) tickLocked(now time.Time) {
	b.n++
	for s := range b.subs {
		if b.n < s.next {
			continue
		}
		s.next = alignUp(b.n+1, s.every)
		select {
		case s.ch <- now:
		default:
		}
	}
}

// alignUp:不小于 n 的 every 的最小整数倍。
func alignUp(n, every uint64) uint64 {
	if r := n % every; r != 0 {
		n += every - r
	}
	return n
}

// running:节拍此刻在不在计时、有几个订阅,测试用。
func (b *wakeBeat) running() (bool, int) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.ticker != nil, len(b.subs)
}

// cadence:用法同 *time.Ticker(读 C、Stop,换周期用 retime),周期挂得上节拍时挂节拍,否则自己计时。C 在整个生命期内不变,
// retime、Stop 可以从别的 goroutine 调。
type cadence struct {
	C <-chan time.Time

	beat    *wakeBeat
	c       chan time.Time
	mu      sync.Mutex
	release func()
	onBeat  bool // 当前挂在节拍上
}

func newCadence(d time.Duration) *cadence { return sharedWakeBeat.cadence(d) }

func (b *wakeBeat) cadence(d time.Duration) *cadence {
	c := make(chan time.Time, 1)
	k := &cadence{C: c, beat: b, c: c}
	k.retime(d)
	return k
}

// retime 换周期。换之前已经投进 C 的那一拍不撤回。
func (k *cadence) retime(d time.Duration) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.release != nil {
		k.release()
		k.release = nil
	}
	k.onBeat = k.beat.fits(d)
	if k.onBeat {
		k.release = k.beat.join(d, k.c)
		return
	}
	t := time.NewTicker(d)
	done := make(chan struct{})
	go func() {
		defer t.Stop()
		for {
			select {
			case <-done:
				return
			case now := <-t.C:
				select {
				case k.c <- now:
				default:
				}
			}
		}
	}()
	k.release = func() { close(done) }
}

func (k *cadence) Stop() {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.release != nil {
		k.release()
		k.release = nil
	}
	k.onBeat = false
}

// beating:当前挂在节拍上,测试用。
func (k *cadence) beating() bool {
	k.mu.Lock()
	defer k.mu.Unlock()
	return k.onBeat
}
