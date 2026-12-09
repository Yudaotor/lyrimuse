//go:build devtools

package main

import (
	"context"
	"encoding/json"
	"flag"
	"log"
	"os"
	"path/filepath"
	"time"
)

// `lyrimuse-engine digest-preview`:按真推送同一套取数,算指定一期的听歌报告,打出数字和正文。不推送、不写水位,
// 歌手身份只读缓存不联网(ListenBrainz 新歌手那一句在没有本机收听历史时会请求统计接口,只发 GET)。

func init() {
	devSubcommands["digest-preview"] = runDigestPreviewCLI
}

type digestPreviewCLIOutput struct {
	Kind       string        `json:"kind"`
	Source     string        `json:"source"`
	From       string        `json:"from"`
	To         string        `json:"to"`
	ReadFrom   string        `json:"read_from"` // history = 本机收听历史,listens = 逐条翻接口,charts = Last.fm 周榜
	Stats      digestStats   `json:"stats"`
	Listens    int           `json:"listens"`
	Body       string        `json:"body"`
	TookMillis time.Duration `json:"took_ms"`
}

func runDigestPreviewCLI(args []string) {
	fs := flag.NewFlagSet("digest-preview", flag.ExitOnError)
	kind := fs.String("kind", "monthly", "daily | weekly | monthly | yearly")
	fromDay := fs.String("from", "", "这一期第一天(本地时间 YYYY-MM-DD);月报、年报取那一天所在的月 / 年")
	source := fs.String("source", digestSourceListenBrainz, "listenbrainz | lastfm")
	noHistory := fs.Bool("no-history", false, "不读本机收听历史,ListenBrainz 一律逐条翻接口(对数用)")
	if err := fs.Parse(args); err != nil {
		log.Fatalf("digest-preview: %v", err)
	}
	day, err := time.ParseInLocation("2006-01-02", *fromDay, time.Local)
	if err != nil {
		log.Fatalf("digest-preview: -from: %v", err)
	}
	cfgDir := configDir()
	if cfgDir == "" {
		log.Fatalf("digest-preview: cannot resolve home directory (and LYRIMUSE_CONFIG_DIR is unset)")
	}
	cfg, err := loadConfig(filepath.Join(cfgDir, "config.json"))
	if err != nil {
		log.Fatalf("digest-preview: load config: %v", err)
	}
	setFeatures(loadFeatureFlags(filepath.Join(cfgDir, clientName+"-features.json")))
	loadTopArtistsCaches(0)
	lastfmCatalogPath = filepath.Join(cfgDir, clientName+"-lastfm-catalog.json")
	if *noHistory {
		lbHistoryPath = func() string { return filepath.Join(os.TempDir(), "lyrimuse-digest-preview-no-history.json") }
	}

	var from, to time.Time
	var period digestPeriod
	switch *kind {
	case "daily":
		from, to = day, day.AddDate(0, 0, 1)
		period = dailyDigestPeriod(from, to)
	case "weekly":
		from, to = day, day.AddDate(0, 0, 7)
		period = weeklyDigestPeriod(from.Unix(), to.Unix())
	case "monthly":
		from = time.Date(day.Year(), day.Month(), 1, 0, 0, 0, 0, time.Local)
		to = from.AddDate(0, 1, 0)
		period = calendarDigestPeriod(calendarDigestMonthly, from, to)
	case "yearly":
		from = time.Date(day.Year(), 1, 1, 0, 0, 0, 0, time.Local)
		to = from.AddDate(1, 0, 0)
		period = calendarDigestPeriod(calendarDigestYearly, from, to)
	default:
		log.Fatalf("digest-preview: invalid -kind %q", *kind)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	start := time.Now()
	out := digestPreviewCLIOutput{Kind: *kind, Source: *source, From: from.Format(time.RFC3339), To: to.Format(time.RFC3339)}
	var stats digestStats
	switch *source {
	case digestSourceLastfm:
		stats, err = lastfmDigestStats(ctx, cfg.LastfmUser, cfg.lastfmBridgeAPIKey(), from.Unix(), to.Unix())
		out.ReadFrom = "charts"
	case digestSourceListenBrainz:
		stats, err = listenbrainzDigestStats(ctx, cfg.APIRoot, cfg.User, from.Unix(), to.Unix())
		out.ReadFrom = "listens"
		if stats.lbHistory != nil {
			out.ReadFrom = "history"
		}
	default:
		log.Fatalf("digest-preview: invalid -source %q", *source)
	}
	if err != nil {
		log.Fatalf("digest-preview: fetch: %v", err)
	}
	addDigestExtras(digestEnv{ctx: ctx, cfg: cfg, lbRoot: cfg.APIRoot}, *source, period, &stats, time.Now())
	out.Stats, out.Listens, out.Body = stats, len(stats.listens), digestBody(stats)
	out.TookMillis = time.Since(start) / time.Millisecond
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	enc.SetEscapeHTML(false)
	if err := enc.Encode(out); err != nil {
		log.Fatalf("digest-preview: %v", err)
	}
}
