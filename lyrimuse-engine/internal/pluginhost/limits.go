package pluginhost

import (
	"runtime"
	"runtime/debug"
	"time"

	"github.com/dlclark/regexp2/v2"
)

const (
	protocolVersion = "0.1"
	pluginAPI       = "0.1"
	hostName        = "lyrimuse-plugin-host"
	scriptMediaType = "text/javascript"

	// 协议定的行长上限(字节,不含行尾换行):握手完成之前两个方向都是 preHandshakeMaxLineBytes,
	// 握手之后各守对方声明的 maxLineBytes;声明值必须落在 [minMaxLineBytes, maxMaxLineBytes]。
	preHandshakeMaxLineBytes = 65536
	minMaxLineBytes          = 65536
	maxMaxLineBytes          = 67108864
	defaultMaxLineBytes      = 33554432
	defaultMaxInFlightCalls  = 16

	maxMatchItems      = 50
	maxLogMessageBytes = 4096
	maxErrorMessage    = 1024
)

// 进程的退出码。0 和 1 是协议定的(应答过 shutdown 是 0,否则 1);其余是给拉起它的引擎分辨死因用的。
// Go 运行时自己 fatal(原生深递归撑破 maxGoStackBytes 这类)退出码是 2。
const (
	exitAfterShutdown     = 0
	exitWithoutShutdown   = 1
	exitSandboxNotApplied = 70
	exitSandboxLeaks      = 71
	exitMemory            = 86
	exitUnresponsive      = 87
)

// limits 是 plugin-host 自己守的资源上限。产品只用 productionLimits 这一份;测试在进程内构造 server 时可以给小值。
type limits struct {
	// 一次调用(加载也算一次)累计的脚本执行时间,等网络的时间不算。到点 Interrupt,应答 -32802 jsTime。
	jsTimePerCall time.Duration
	// Interrupt 发出之后脚本还没停(卡在打不断的原生调用里)多久就直接退出进程(exitUnresponsive)。
	// 要大于 regexMatchTimeout:回溯中的正则要等它自己超时,Interrupt 才落得了地。
	interruptHardKill time.Duration
	// 收到取消(或到了截止、shutdown)之后给脚本多久收尾,到点还没结束就替它应答。协议的 cancelGraceMs。
	cancelGrace time.Duration
	// regexp2.DefaultMatchTimeout:单次正则匹配的时限,超了在脚本里是 RangeError。
	regexMatchTimeout time.Duration
	// goja 调用栈的帧数上限,超了是脚本接不住的 StackOverflowError。
	maxCallStackSize int
	// debug.SetMaxStack:原生递归(深嵌套对象的 JSON.stringify 这类)把 goroutine 栈撑到这么大时 Go 运行时直接 fatal。
	maxGoStackBytes int
	// debug.SetMemoryLimit:软上限,只让 GC 更勤。
	memoryLimitBytes int64
	// 堆看门狗:每 heapPollInterval 读一次堆对象字节数。过 heapSoftBytes 就打断脚本、作废 runtime、
	// 在途调用应答 -32802 memory;过 heapHardBytes 直接退出进程(exitMemory)。
	heapSoftBytes    uint64
	heapHardBytes    uint64
	heapPollInterval time.Duration
	// runtime.GOMAXPROCS。
	maxProcs int
	// 一次调用最多发几条 host/log、同时挂几个定时器。
	maxLogsPerCall   int
	maxTimersPerCall int
	// ctx.zlib.inflate 解出来的字节数上限;脚本只能往小里调。
	maxInflateBytes int
	// ctx.xml.parse:文档的字节数、元素嵌套的层数、节点数(元素、属性、文本段都算)的上限。
	maxXMLBytes int
	maxXMLDepth int
	maxXMLNodes int
	// crypto.getRandomValues 一次最多填多少字节(Web Crypto 定的 65536)。
	maxRandomBytes int
}

var productionLimits = limits{
	jsTimePerCall:     time.Second,
	interruptHardKill: 800 * time.Millisecond,
	cancelGrace:       200 * time.Millisecond,
	regexMatchTimeout: 500 * time.Millisecond,
	maxCallStackSize:  4096,
	maxGoStackBytes:   64 << 20,
	memoryLimitBytes:  256 << 20,
	heapSoftBytes:     200 << 20,
	heapHardBytes:     280 << 20,
	heapPollInterval:  10 * time.Millisecond,
	maxProcs:          2,
	maxLogsPerCall:    100,
	maxTimersPerCall:  256,
	maxInflateBytes:   8 << 20,
	maxXMLBytes:       8 << 20,
	maxXMLDepth:       200,
	maxXMLNodes:       100000,
	maxRandomBytes:    65536,
}

// applyProcessLimits 设进程级的那几项。必须在套上沙箱之后、建 runtime 之前调。
func applyProcessLimits(l limits) {
	regexp2.DefaultMatchTimeout = l.regexMatchTimeout
	debug.SetMemoryLimit(l.memoryLimitBytes)
	debug.SetMaxStack(l.maxGoStackBytes)
	runtime.GOMAXPROCS(l.maxProcs)
}
