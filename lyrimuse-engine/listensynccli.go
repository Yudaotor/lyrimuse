package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// `lyrimuse-engine sync-listens -dir lfm2lb|lb2lfm [-dry-run [-list]] [-sources a,b] [-since <unix 秒>]` —— 两页「规则」段
// 「从 Last.fm 同步」「从 ListenBrainz 同步」调的一次性子命令,形态同 backfill-listenbrainz:stdout 只输出一行 JSON(listenSyncOutcome),
// stderr 留给日志。-sources 是 lb2lfm 按来源分组时勾选了的组键(逗号分隔),没给就一组都不交。
//
// -file 是从文件导入 Last.fm 历史(listenimportfile.go):只配 -dir lfm2lb,读这份导出文件而不读 Last.fm 账号,-dry-run 同样
// 只数不交;进度写进 lyrimuse-listen-import-progress[-debug].json(空跑读 ListenBrainz 时也写)。
//
// -auto 是自动同步的一轮(listensyncauto.go):-since 给打开自动同步的那一刻,-interval 给两轮的间隔(秒,缺省 1 小时,只在本机验证时
// 调短);没到下一轮就回 skipped,不联网。
//
// 本机验证:-api-root / -user 指到假 ListenBrainz(令牌经环境变量 LISTENBRAINZ_TOKEN 给),-lastfm-root / -lastfm-user 指到假 Last.fm
// (写入用一套假凭据)。指了任一个假服务器时台账、进度写进 *-debug 那两份文件,Last.fm 的 key 结论、已收下清单、编目结论都不落盘,
// 不碰真实的那几份。
func runSyncListensCLI(args []string) {
	fs := flag.NewFlagSet("sync-listens", flag.ExitOnError)
	dir := fs.String("dir", "", "lfm2lb (Last.fm to ListenBrainz) or lb2lfm (ListenBrainz to Last.fm)")
	dryRun := fs.Bool("dry-run", false, "count what would be synced without sending anything")
	list := fs.Bool("list", false, "with -dry-run, also list every listen that would be synced")
	sources := fs.String("sources", "", "lb2lfm without Last.fm reads: comma-separated source keys to sync")
	since := fs.Int64("since", 0, "only look at listens at or after this unix time (default: the last 30 days)")
	apiRoot := fs.String("api-root", "", "ListenBrainz API root to use instead of the configured one")
	user := fs.String("user", "", "ListenBrainz user name to use instead of the configured one")
	lastfmRoot := fs.String("lastfm-root", "", "Last.fm API root to use instead of the real one (local verification only)")
	lastfmUser := fs.String("lastfm-user", "", "Last.fm user name to use with -lastfm-root")
	auto := fs.Bool("auto", false, "one round of automatic sync: -since is when it was turned on; skipped until the next round is due")
	interval := fs.Int("interval", 0, "with -auto, seconds between rounds (default: one hour)")
	file := fs.String("file", "", "with -dir lfm2lb, import listens from this Last.fm export file (lastfm.ghan.nl or lastfmstats.com JSON / CSV) instead of the Last.fm account")
	timeoutSecs := fs.Int("timeout", 1200, "overall timeout in seconds")
	_ = fs.Parse(args)
	ctx, cancel := backfillCLIContext(time.Duration(*timeoutSecs) * time.Second)
	defer cancel()

	emit := func(out listenSyncOutcome) { _ = json.NewEncoder(os.Stdout).Encode(out) }
	if *dir != listenSyncLFMToLB && *dir != listenSyncLBToLFM {
		emit(listenSyncOutcome{Dir: *dir, AbortedReason: "invalid -dir"})
		return
	}
	if *file != "" && (*dir != listenSyncLFMToLB || *auto) {
		emit(listenSyncOutcome{Dir: *dir, AbortedReason: "-file needs -dir lfm2lb without -auto"})
		return
	}
	if *auto && *since <= 0 {
		emit(listenSyncOutcome{Dir: *dir, AbortedReason: "-auto needs -since"})
		return
	}
	if *auto {
		*dryRun = false
	}
	cfgDir := configDir()
	if cfgDir == "" {
		emit(listenSyncOutcome{Dir: *dir, AbortedReason: "cannot resolve home directory"})
		return
	}
	debug := strings.TrimSpace(*apiRoot) != "" || strings.TrimSpace(*lastfmRoot) != ""
	// 子命令走 main() 里提前 return 的分支,包级路径都还是零值,按 main.go 同样的规则装一遍。只读的那几份照常读。
	featuresPath := filepath.Join(cfgDir, clientName+"-features.json")
	setFeatures(loadFeatureFlags(featuresPath))
	setLastfmExcludePath(featuresPath)
	listenLogPath = filepath.Join(cfgDir, clientName+"-listens.jsonl")
	lbRetryPath = filepath.Join(cfgDir, clientName+"-lb-retry.json")
	lbUnsentPath = filepath.Join(cfgDir, clientName+"-lb-unsent.jsonl")
	lfmRetryPath = filepath.Join(cfgDir, clientName+"-lastfm-retry.json")
	forwardedPath = filepath.Join(cfgDir, clientName+"-lastfm-forwarded.json")
	lfmMirroredPath = filepath.Join(cfgDir, clientName+"-lastfm-mirrored.json")
	suffix := ""
	if debug {
		suffix = "-debug"
	} else {
		lastfmKeysPath = filepath.Join(cfgDir, clientName+"-lastfm-keys.json")
		lastfmScrobbledPath = filepath.Join(cfgDir, clientName+"-lastfm-scrobbled.json")
		lastfmCatalogPath = filepath.Join(cfgDir, clientName+"-lastfm-catalog.json")
		lastfmFeedNudgePath = filepath.Join(cfgDir, clientName+"-lastfm-feed-nudge")
		// 改写记录(lbrewrites.go):同步交上去的收听按智能 / 自定义档改写了的,跟实时提交、补交一样记一条,ListenBrainz 页
		// 「最近改写」能看到。空跑不记(同 backfill-listenbrainz)。
		if !*dryRun {
			lbRewritesPath = filepath.Join(cfgDir, clientName+lbRewritesFileName)
		}
	}
	listenSyncLedgerPath = filepath.Join(cfgDir, clientName+"-listen-sync"+suffix+".json")
	switch {
	case *file != "" && *list:
		// 清单那一趟空跑没人轮询进度,写了会跟同时在跑的预览 / 补交抢同一份文件,收尾还会把它删掉。
	case *file != "":
		listenSyncProgressPath = filepath.Join(cfgDir, clientName+"-listen-import-progress"+suffix+".json")
	case !*dryRun:
		listenSyncProgressPath = filepath.Join(cfgDir, clientName+"-listen-sync-progress"+suffix+".json")
	}
	_ = loadTopArtistsCaches(0)

	cfg, err := loadConfig(filepath.Join(cfgDir, "config.json"))
	if err != nil {
		emit(listenSyncOutcome{Dir: *dir, AbortedReason: fmt.Sprintf("load config: %v", err)})
		return
	}
	t := listenSyncTarget{lbRoot: cfg.APIRoot, lbToken: cfg.Token, lbUser: cfg.User, lbHC: lbHTTPClient(),
		lfmUser: lastfmScrobbleUser(cfg), lfmReadPrimary: cfg.lastfmReadPrimaryKey(), lfmHC: &http.Client{Timeout: backfillRequestTimeout}}
	if r := strings.TrimRight(strings.TrimSpace(*apiRoot), "/"); r != "" {
		t.lbRoot = r
	}
	if u := strings.TrimSpace(*user); u != "" {
		t.lbUser = u
	}
	if r := strings.TrimSpace(*lastfmRoot); r != "" {
		lastfmAPIRoot = r
		t.lfmUser = strings.ToLower(strings.TrimSpace(*lastfmUser))
		t.lfmReadPrimary, t.lfmFixedKey = listenSyncDebugLastfmKey, true
		if !*dryRun {
			t.lfm = newLastfmScrobbler(listenSyncDebugLastfmKey, listenSyncDebugLastfmKey, listenSyncDebugLastfmKey)
		}
	} else if !*dryRun {
		key, secret := cfg.lastfmWriterCreds()
		t.lfm = newLastfmScrobbler(key, secret, cfg.LastfmScrobbleSessionKey)
		if t.lfm != nil {
			t.lfm.catalog = newLastfmCatalogMatcher(cfg.lastfmReadPrimaryKey())
		}
	}
	if t.lfm != nil {
		t.lfm.user = t.lfmUser
	}
	refreshLBCatalog(cfg, t.lfm)
	selected := map[string]bool{}
	for _, k := range strings.Split(*sources, ",") {
		if k = strings.TrimSpace(k); k != "" {
			selected[k] = true
		}
	}
	o := listenSyncOptions{Dir: *dir, DryRun: *dryRun, List: *list, Sources: selected, Since: *since, File: *file}
	if *auto {
		o.Auto, o.EnabledAt, o.Interval = true, *since, listenSyncAutoIntervalOr(*interval)
	}
	emit(runListenSync(ctx, t, o))
}

// listenSyncDebugLastfmKey:对着本机假 Last.fm 时用的 key / secret / session,不带真实凭据出去。
const listenSyncDebugLastfmKey = "lyrimuse-debug"
