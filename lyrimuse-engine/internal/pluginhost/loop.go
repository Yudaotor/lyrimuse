package pluginhost

import (
	"sync"
	"time"

	"github.com/dop251/goja"
)

// eventLoop 是一个不设上限的任务队列:读线程、定时器、看门狗往里投函数,事件循环那一个 goroutine 逐个执行。
// 投的一头从不阻塞。
type eventLoop struct {
	mu    sync.Mutex
	queue []func()
	wake  chan struct{}
	// afterJob 在每个任务返回之后调:这时事件循环的栈上不留任何指向 runtime 的东西。
	afterJob func()
}

func newEventLoop() *eventLoop {
	return &eventLoop{wake: make(chan struct{}, 1)}
}

func (l *eventLoop) post(job func()) {
	l.mu.Lock()
	l.queue = append(l.queue, job)
	l.mu.Unlock()
	select {
	case l.wake <- struct{}{}:
	default:
	}
}

func (l *eventLoop) run(quit <-chan struct{}) {
	for {
		select {
		case <-l.wake:
		case <-quit:
			return
		}
		for {
			l.mu.Lock()
			batch := l.queue
			l.queue = nil
			l.mu.Unlock()
			if len(batch) == 0 {
				break
			}
			for _, job := range batch {
				select {
				case <-quit:
					return
				default:
				}
				job()
				l.afterJob()
			}
		}
	}
}

// interruptToken 是传给 goja Interrupt 的值:事件循环拿到 InterruptedError 时据此知道是谁打断的。
type interruptToken int

const (
	tokenJSTime interruptToken = iota + 1
	tokenCancel
	tokenMemory
)

// runState 记事件循环此刻是不是正在跑脚本、替哪次调用跑。别的 goroutine 要打断脚本都经它:
// 只有脚本确实在跑时才发 Interrupt,脚本一停就不会再有迟到的 Interrupt 留在 runtime 上。
type runState struct {
	mu          sync.Mutex
	gen         uint64
	active      bool
	interrupted bool
	owner       *call
	vm          *goja.Runtime
	started     time.Time
}

func (r *runState) begin(owner *call, vm *goja.Runtime) uint64 {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.gen++
	r.active, r.interrupted, r.owner, r.vm, r.started = true, false, owner, vm, time.Now()
	return r.gen
}

func (r *runState) end() time.Duration {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.active, r.owner, r.vm = false, nil, nil
	return time.Since(r.started)
}

// elapsedFor:owner 名下正在跑的这一段脚本已经跑了多久;不是它在跑返回 0。
func (r *runState) elapsedFor(owner *call) time.Duration {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.active || r.owner != owner {
		return 0
	}
	return time.Since(r.started)
}

// interrupt 打断正在跑的那一段脚本。match 决定这一段是不是要打断的那一段;返回有没有发出 Interrupt。
// 头一次对这一段发出 Interrupt 时调 onFirst(用来挂「到点还没停就退出进程」的定时器)。
func (r *runState) interrupt(token interruptToken, match func(gen uint64, owner *call) bool, onFirst func(gen uint64)) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.active || !match(r.gen, r.owner) {
		return false
	}
	r.vm.Interrupt(token)
	if !r.interrupted {
		r.interrupted = true
		onFirst(r.gen)
	}
	return true
}

// interruptPending:正在跑的这一段脚本已经被发过 Interrupt。跑得久的原生函数(解压、解析、解码、摘要)每做完
// 一块问一次,是就提前收手、让 Interrupt 落地,不用拖到「打断之后还不停」的硬线。
func (r *runState) interruptPending() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.active && r.interrupted
}

func (r *runState) stillRunning(gen uint64) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.active && r.gen == gen
}
