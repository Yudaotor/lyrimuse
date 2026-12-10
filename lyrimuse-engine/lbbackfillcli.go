package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// `lyrimuse-engine backfill-listenbrainz [-dry-run [-list]] [-api-root <地址>] [-user <名字>]` —— ListenBrainz 页「规则」段「补交本机记录」
// 调的一次性子命令,形态同 backfill-lastfm:stdout 只输出一行 JSON(lbBackfillOutcome),stderr 留给日志。只由用户在界面上
// 点一下才跑,不做成常驻行为。-api-root / -user 只给本机验证指到假服务器用(令牌经环境变量 LISTENBRAINZ_TOKEN 给),
// 不带时用配置里的。
func runBackfillListenBrainzCLI(args []string) {
	fs := flag.NewFlagSet("backfill-listenbrainz", flag.ExitOnError)
	dryRun := fs.Bool("dry-run", false, "count what would be submitted without sending anything")
	list := fs.Bool("list", false, "with -dry-run, also list every listen that would be submitted")
	apiRoot := fs.String("api-root", "", "ListenBrainz API root to submit to instead of the configured one")
	user := fs.String("user", "", "ListenBrainz user name to compare existing listens with instead of the configured one")
	timeoutSecs := fs.Int("timeout", 900, "overall timeout in seconds")
	_ = fs.Parse(args)
	ctx, cancel := backfillCLIContext(time.Duration(*timeoutSecs) * time.Second)
	defer cancel()

	cfgDir := configDir()
	if cfgDir == "" {
		emitLBBackfillOutcome(lbBackfillOutcome{AbortedReason: "cannot resolve home directory"})
		return
	}
	// 子命令走 main() 里提前 return 的分支,包级路径都还是零值,按 main.go 同样的规则装一遍。只记路径、不压缩收听日志。
	featuresPath := filepath.Join(cfgDir, clientName+"-features.json")
	setFeatures(loadFeatureFlags(featuresPath))
	setLastfmExcludePath(featuresPath)
	listenLogPath = filepath.Join(cfgDir, clientName+"-listens.jsonl")
	lbRetryPath = filepath.Join(cfgDir, clientName+"-lb-retry.json")
	lbUnsentPath = filepath.Join(cfgDir, clientName+"-lb-unsent.jsonl")
	if !*dryRun {
		lbBackfillProgressPath = filepath.Join(cfgDir, clientName+"-lb-backfill-progress.json")
		lbRewritesPath = filepath.Join(cfgDir, clientName+lbRewritesFileName)
		lastfmCatalogPath = filepath.Join(cfgDir, clientName+"-lastfm-catalog.json")
	}

	cfg, err := loadConfig(filepath.Join(cfgDir, "config.json"))
	if err != nil {
		emitLBBackfillOutcome(lbBackfillOutcome{AbortedReason: fmt.Sprintf("load config: %v", err)})
		return
	}
	refreshLBCatalog(cfg, nil)
	t := lbBackfillTarget{root: cfg.APIRoot, token: cfg.Token, user: cfg.User, hc: lbHTTPClient()}
	if r := strings.TrimRight(strings.TrimSpace(*apiRoot), "/"); r != "" {
		t.root = r
	}
	if u := strings.TrimSpace(*user); u != "" {
		t.user = u
	}
	emitLBBackfillOutcome(runLBBackfillCLI(ctx, t, *dryRun, *list))
}

// runLBBackfillCLI:list 只在空跑时生效,把待补清单(跟补交同一份判据)带在结果里;不带 list 时结果里没有清单。
func runLBBackfillCLI(ctx context.Context, t lbBackfillTarget, dryRun, list bool) lbBackfillOutcome {
	out := runLBBackfill(ctx, t, dryRun)
	if dryRun && list {
		out.Items = lbBackfillItems(pendingLBBackfillListens())
	}
	return out
}

func emitLBBackfillOutcome(out lbBackfillOutcome) {
	_ = json.NewEncoder(os.Stdout).Encode(out)
}
