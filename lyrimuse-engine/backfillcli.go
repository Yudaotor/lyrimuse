package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"
)

// `lyrimuse-engine backfill-lastfm [-dry-run] [-unverifiable]` —— 给 Swift 侧("账号连接"里那张回填卡)调用的
// 一次性子命令,形态跟 search-lyrics / top-artists 一致(见 main.go 里那串提前分支)。
//
// stdout 只输出**一行** JSON(backfillOutcome),stderr 留给日志。Swift 侧据此显示
// "已补 N 条 / 还有 M 条太旧 / K 条状态未知"。
//
// 为什么做成子命令而不是让常驻引擎自己跑:
//   - 回填是**用户显式点一下**才该发生的动作,不是后台自动行为 —— 往用户的 Last.fm 写
//     不可删除的数据,必须由人按下按钮
//   - 常驻进程每次设置变更都会被 kickstart 重启,把一个跨分钟级的批量任务挂在它身上,
//     随时可能被拦腰打断;子命令的生命周期由这次点击决定,清楚得多
//   - dry-run 能在不发任何请求的前提下先给现象是数
func runBackfillLastfmCLI(args []string) {
	fs := flag.NewFlagSet("backfill-lastfm", flag.ExitOnError)
	dryRun := fs.Bool("dry-run", false, "count what would be submitted without sending anything")
	unverifiable := fs.Bool("unverifiable", false, "submit only the quarantined listens that cannot be checked against Last.fm (read requests rejected on every API key); any of them may end up duplicated on Last.fm")
	timeoutSecs := fs.Int("timeout", 600, "overall timeout in seconds")
	_ = fs.Parse(args)
	ctx, cancel := backfillCLIContext(time.Duration(*timeoutSecs) * time.Second)
	defer cancel()

	if configDir() == "" {
		emitBackfillOutcome(backfillOutcome{AbortedReason: "cannot resolve home directory"})
		return
	}
	cfgDir := configDir()
	cfgPath := filepath.Join(cfgDir, "config.json")

	// 跟 searchcli.go 同一个理由:这条子命令走的是 main() 里那串提前 return 分支,
	// 包级变量 features / listenLogPath 此刻都还是零值,必须自己按同样的路径规则装一遍。
	setFeatures(loadFeatureFlags(filepath.Join(cfgDir, clientName+"-features.json")))
	// 只记路径、**不做压缩**:压缩会重写整份日志,而这条命令可能与常驻引擎的
	// 追加写并发。initListenLog 的压缩只该由启动路径做一次。
	listenLogPath = filepath.Join(cfgDir, clientName+"-listens.jsonl")
	// 常驻进程的 Last.fm 重发队列,只读:排在里面的这边不发(见 stillPendingForBackfill)。路径同 main.go。
	lfmRetryPath = filepath.Join(cfgDir, clientName+"-lastfm-retry.json")
	// 交上去的收听记进常驻进程那份已收下清单(lastfmscrobbled.go),路径同 main.go。
	lastfmScrobbledPath = filepath.Join(cfgDir, clientName+"-lastfm-scrobbled.json")

	cfg, err := loadConfig(cfgPath)
	if err != nil {
		emitBackfillOutcome(backfillOutcome{AbortedReason: fmt.Sprintf("load config: %v", err)})
		return
	}
	// 「智能」档编目判定缓存的路径是包级变量,平时由 main.go 跟其它落盘路径一起设 —— 这条
	// 子命令绕过了那段,自己设一次,否则回填里每首歌都要重新打 track.getInfo,而且
	// 常驻引擎已经判过的结论也拿不到(两条路径必须读同一份缓存才能发同一个写法)。
	lastfmCatalogPath = filepath.Join(cfgDir, clientName+"-lastfm-catalog.json")
	// 只读请求挑 key 要看常驻进程记下的结论(自己的 key 被拒过就用内置的),同一个文件。
	lastfmKeysPath = filepath.Join(cfgDir, clientName+"-lastfm-keys.json")
	// 跨进程的"feed 提前拉一次"信号文件,跟常驻进程 main.go 设的是同一个路径(见 lastfmfeed.go)。
	lastfmFeedNudgePath = filepath.Join(cfgDir, clientName+"-lastfm-feed-nudge")
	// App 跑真补交时轮询这份进度(ScrobbleBackfillService.progressURL,路径两边必须一致)。空跑不写。
	if !*dryRun {
		backfillProgressPath = filepath.Join(cfgDir, clientName+"-backfill-progress.json")
	}

	// 刻意**不**走 lastfmScrobblerIfEnabled:那个多包了一层 features().LastfmMirrorScrobble
	// 开关。回填是用户在界面上显式点的一次性动作,不该被"要不要持续镜像"这个偏好否决 ——
	// 一个只想补历史、不想让它持续跟着 scrobble 的人,是个成立的选择。
	writerKey, writerSecret := cfg.lastfmWriterCreds()
	scrobbler := newLastfmScrobbler(writerKey, writerSecret, cfg.LastfmScrobbleSessionKey)
	if scrobbler != nil {
		// 隔离行、清单都按账号认(markQuarantined、pendingBackfillListens),跟常驻进程那份同一个口径。
		scrobbler.user = lastfmScrobbleUser(cfg)
		// 用**只读**的那把 api_key:track.getInfo 不需要签名,读写本来就是两个 key
		// (理由见 lastfm.go 里同一处的注释)。
		scrobbler.catalog = newLastfmCatalogMatcher(cfg.lastfmReadPrimaryKey())
	}
	// dry-run 允许在没连账号时也跑 —— 那正是"还没连,先看看攒了多少条"这个场景。
	if scrobbler == nil && !*dryRun {
		emitBackfillOutcome(backfillOutcome{AbortedReason: "last.fm not connected"})
		return
	}

	if *unverifiable {
		emitBackfillOutcome(runBackfillUnverifiable(ctx, scrobbler, *dryRun))
		return
	}
	emitBackfillOutcome(runBackfill(ctx, scrobbler, *dryRun))
}

// backfillCLIContext:补交子命令的 ctx。子命令由 App 拉起、App 读着它的 stderr;App 退出或重启后读端关了,下一次写日志
// 按 Go 的规则以 SIGPIPE 退出,死在「这一批已经解除隔离 / Last.fm 已收下、还没记下结论」中间。所以忽略 SIGPIPE(日志写不出
// 不影响收尾),SIGTERM / SIGINT 转成取消:走发送前取消放回隔离、批间取消停手的出口,已发出那一批的回执照常写完。
// 见 12 章决策 118。
func backfillCLIContext(timeout time.Duration) (context.Context, context.CancelFunc) {
	signal.Ignore(syscall.SIGPIPE)
	sigCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	ctx, cancel := context.WithTimeout(sigCtx, timeout)
	return ctx, func() {
		cancel()
		stop()
	}
}

func emitBackfillOutcome(out backfillOutcome) {
	enc := json.NewEncoder(os.Stdout)
	_ = enc.Encode(out)
}
