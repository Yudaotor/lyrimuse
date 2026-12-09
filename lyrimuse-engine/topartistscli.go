package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"time"
)

// `lyrimuse-engine top-artists -period <7day|1month|12month|overall> -limit N`:拉当前配置
// 账号的 Top 歌手榜,**合并同一个人的多个名字**后输出 JSON 数组 [{name, playCount}]。
//
// 给 Lyrimuse 的 Last.fm 信息页用。App 直连 user.getTopArtists 拿到的是 Last.fm 的
// 原始记录 —— 同一个真人常被拆成多条:中英文艺名("Dean Ting"/"丁世光")、繁简
// ("周杰倫"/"周杰伦")、合唱 credit("Prince & The Revolution"/"Prince")各占一行,
// 排名和次数都被稀释。网页版"历史播放 Top 歌手"早就用 mergeAliasedArtists(名字键 +
// mbid 双信号并查集,见 topartists.go)解决过,这个子命令就是把同一套机器借给 App,
// 不在 Swift 里重抄一遍繁简表/别名表/并查集。
//
// 凭据直接读 config.json(跟常驻进程同一份),不走命令行传参 —— 少一条把 API Key 写进
// 进程参数列表(ps 里可见)的通道。
func runTopArtistsCLI(args []string) {
	fs := flag.NewFlagSet("top-artists", flag.ExitOnError)
	period := fs.String("period", "overall", "7day|1month|3month|6month|12month|overall")
	limit := fs.Int("limit", 10, "merged entries to output")
	// -all-periods:一次进程拿全 App 用的四个时段,输出 {"7day":[...],...}。
	// App 的歌手榜切时段原来每档各起一个引擎进程(spawn + 磁盘加载 + 网络往返),
	// 四档并发取数在 Go 里只是四个 goroutine —— 一次 spawn,切时段零等待(
	// 发散采纳)。
	allPeriods := fs.Bool("all-periods", false, "fetch 7day/1month/12month/overall in one run")
	// -with-previous(配 -all-periods):每档再取上一期、按同一套合并对齐名次,给 App 画升降箭头。
	// 输出换成 {"7day":{"rows":[...],"previous":{...}},...},见 topArtistsPeriodOutput。
	withPrevious := fs.Bool("with-previous", false, "with -all-periods: also compare each period with the previous one")
	mbBudget := fs.Int("mb-budget", 0, "resolve up to N uncached artist identities via MusicBrainz (0 = cache only)")
	// -stdin:不取 Last.fm,从标准输入读一档歌手榜的原始行(和上一期),按同一套判据合并后输出,形状见 topArtistsStdinInput /
	// topArtistsStdinOutput。给 ListenBrainz 歌手榜用,不要求配了 Last.fm,见 12 章决策 134。
	fromStdin := fs.Bool("stdin", false, "merge one chart read from stdin instead of fetching Last.fm")
	if err := fs.Parse(args); err != nil {
		log.Fatalf("top-artists: %v", err)
	}
	// -limit 0/负数会让下面的切片截断 panic;period 打错的话 Last.fm 会静默按默认处理,
	// 返回一份跟请求对不上的数据 —— 都在本地挡掉。
	if *limit < 1 {
		*limit = 10
	}
	switch *period {
	case "7day", "1month", "3month", "6month", "12month", "overall":
	default:
		log.Fatalf("top-artists: invalid -period %q", *period)
	}

	if configDir() == "" {
		log.Fatalf("top-artists: cannot resolve home directory (and LYRIMUSE_CONFIG_DIR is unset)")
	}
	if *fromStdin {
		resolve := loadTopArtistsCaches(*mbBudget)
		out, err := topArtistsFromReader(os.Stdin, *limit, resolve)
		saveArtistIdentityCache()
		if err != nil {
			log.Fatalf("top-artists: %v", err)
		}
		if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
			log.Fatalf("top-artists: encode: %v", err)
		}
		return
	}
	cfg, err := loadConfig(filepath.Join(configDir(), "config.json"))
	if err != nil {
		log.Fatalf("top-artists: load config: %v", err)
	}
	if cfg.LastfmUser == "" || cfg.lastfmBridgeAPIKey() == "" {
		log.Fatal("top-artists: lastfm_user / api key not configured")
	}
	resolve := loadTopArtistsCaches(*mbBudget)
	defer saveArtistIdentityCache()

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	if *allPeriods {
		results := topArtistsAllPeriods(ctx, cfg.LastfmUser, cfg.lastfmBridgeAPIKey(), *limit, resolve, *withPrevious, time.Now())
		var out any
		if *withPrevious {
			out = results
		} else {
			plain := map[string][]topArtistEntry{}
			for pd, r := range results {
				rows := make([]topArtistEntry, 0, len(r.Rows))
				for _, row := range r.Rows {
					rows = append(rows, topArtistEntry{Name: row.Name, PlayCount: row.PlayCount})
				}
				plain[pd] = rows
			}
			out = plain
		}
		if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
			log.Fatalf("top-artists: encode: %v", err)
		}
		return
	}
	// 跟网页推送同一个道理(topArtistsFetchPool 的注释):合并会把多条折成一条,原始
	// 条目必须拉得比要展示的多,不然合并完不足数。上限对齐那边的经验值,再按 limit
	// 放大一档兜住大 limit 的调用。
	pool := topArtistsFetchPool
	if pool < *limit*3 {
		pool = *limit * 3
	}
	entries, err := lastfmTopArtistsPeriod(ctx, cfg.LastfmUser, cfg.lastfmBridgeAPIKey(), *period, pool)
	if err != nil {
		log.Fatalf("top-artists: fetch: %v", err)
	}
	merged := mergeAliasedArtistsResolved(entries, resolve)
	if len(merged) > *limit {
		merged = merged[:*limit]
	}

	out := make([]topArtistEntry, 0, len(merged))
	for _, e := range merged {
		out = append(out, topArtistEntry{Name: e.Name, PlayCount: e.PlayCount})
	}
	if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
		log.Fatalf("top-artists: encode: %v", err)
	}
}

// loadTopArtistsCaches 加载归并要用的缓存(三份歌手缓存 + 从 enrich 缓存推的别名表)并返回身份解析函数,
// top-artists 和 artist-tracks 共用。
func loadTopArtistsCaches(mbBudget int) artistIdentityFn {
	// 身份缓存(mbid+中文名)与常驻进程共用同一份文件;默认预算 0 = 只读缓存不联网,
	// App 统计页那条调用路径保持毫秒级。手动导出想现场解析就传 -mb-budget(每个未缓存
	// 名字 ≤2 次 MusicBrainz 请求、全局 1.1s 限速,预算大时耐心等)。
	loadArtistIdentityCache(cacheFilePath(clientName + "-artist-identity-cache.json"))
	// 归并的名字键(artistMergeNameKey)还会经 resolveGenericArtistCanonicalName 查
	// "英文标签 → 中文常用名"——那条链有自己的两份缓存(MusicBrainz 中文别名 / QQ 歌手名),
	// 跟常驻进程共用同一份文件,这里也得加载,否则每个名字都当"没查过"(实测 CLI
	// 因此跑 1 分 49 秒被 App 看门狗杀掉)。预算为 0 时那条链同样只读缓存不联网,见
	// artistCanonicalCacheOnly。
	loadArtistAliasCache(cacheFilePath(clientName + "-artist-alias-cache.json"))
	loadQQArtistNameCache(cacheFilePath(clientName + "-qq-artist-name-cache.json"))
	// 归并的第四个信号(另一种文字的名字)从 enrich 缓存推,见 artistsourcealias.go。
	loadArtistSourceAliases(filepath.Join(configDir(), clientName+"-enrich-cache.json"))
	artistCanonicalCacheOnly = mbBudget <= 0
	return budgetedArtistIdentity(mbBudget)
}

// topArtistsPeriodSpan 是各时段的长度,上一期 = 紧挨着的前一段同样长的窗口。按这三个长度用
// user.getWeekly*Chart 取出的本期榜跟 Last.fm 滚动榜(user.getTop* 的 7day / 1month / 12month)
// 逐条一致,两期同口径。overall 没有上一期。App 侧 LyrimuseCore.ChartComparison 用同一组长度,
// 两处必须同步改(selftest 对账)。
var topArtistsPeriodSpan = map[string]time.Duration{
	"7day":    7 * 24 * time.Hour,
	"1month":  30 * 24 * time.Hour,
	"12month": 365 * 24 * time.Hour,
}

// topArtistsCLIRow 是 -with-previous 输出里的一行。
type topArtistsCLIRow struct {
	Name      string `json:"name"`
	PlayCount int    `json:"playCount"`
	// PrevRank:上一期合并后榜里的名次;0 = 上一期榜里没有。nil = 这一档没有可比的上一期
	// (overall、上一期取数失败、或上一期一条收听都没有)。
	PrevRank *int `json:"prevRank,omitempty"`
}

// topArtistsPrevious 是这一档对比的上一期窗口。Listens 为 0 时 App 不画箭头、只说明原因。
type topArtistsPrevious struct {
	From    int64 `json:"from"`
	To      int64 `json:"to"`
	Listens int   `json:"listens"`
}

type topArtistsPeriodOutput struct {
	Rows []topArtistsCLIRow `json:"rows"`
	// Previous 为 nil = 没有上一期可比(overall 或上一期取数失败)。
	Previous *topArtistsPrevious `json:"previous,omitempty"`
}

// topArtistsAllPeriods 四个时段并发取数、合并、截断;withPrevious 时每档再取上一期并对齐名次。
// 单个时段本期失败就不出现在结果里(App 按失败态给重试);上一期失败只是这一档没有箭头。
func topArtistsAllPeriods(ctx context.Context, user, apiKey string, limit int, resolve artistIdentityFn, withPrevious bool, now time.Time) map[string]topArtistsPeriodOutput {
	periods := []string{"7day", "1month", "12month", "overall"}
	type periodResult struct {
		period   string
		entries  []lastfmChartEntry
		err      error
		previous []lastfmChartEntry
		window   *topArtistsPrevious
	}
	ch := make(chan periodResult, len(periods))
	for _, pd := range periods {
		go func(pd string) {
			pool := topArtistsFetchPool
			if pool < limit*3 {
				pool = limit * 3
			}
			r := periodResult{period: pd}
			r.entries, r.err = lastfmTopArtistsPeriod(ctx, user, apiKey, pd, pool)
			if span, ok := topArtistsPeriodSpan[pd]; ok && withPrevious && r.err == nil {
				from, to := now.Add(-2*span).Unix(), now.Add(-span).Unix()
				prev, err := lastfmWeeklyTopArtists(ctx, user, apiKey, from, to)
				if err != nil {
					log.Printf("top-artists: previous %s failed: %v", pd, err)
				} else {
					listens := 0
					for _, e := range prev {
						listens += e.PlayCount
					}
					r.previous = prev
					r.window = &topArtistsPrevious{From: from, To: to, Listens: listens}
				}
			}
			ch <- r
		}(pd)
	}
	out := map[string]topArtistsPeriodOutput{}
	for range periods {
		r := <-ch
		if r.err != nil {
			// 单个时段失败不拖垮整批 —— 缺的那档 App 侧会按失败态显示重试,
			// 其余三档照常可用。
			log.Printf("top-artists: period %s failed: %v", r.period, r.err)
			continue
		}
		buckets, ranks := mergeTopArtistsPeriod(r.entries, r.previous, r.window != nil && r.window.Listens > 0, limit, resolve)
		rows := make([]topArtistsCLIRow, 0, len(buckets))
		for i, b := range buckets {
			e := b.lastfmChartEntry
			row := topArtistsCLIRow{Name: e.Name, PlayCount: e.PlayCount}
			if ranks != nil {
				rank := ranks[i]
				row.PrevRank = &rank
			}
			rows = append(rows, row)
		}
		out[r.period] = topArtistsPeriodOutput{Rows: rows, Previous: r.window}
	}
	return out
}

// mergeTopArtistsPeriod 合并一档歌手榜、取前 limit 行;comparePrevious 时上一期按同一套合并后对齐名次(ranks 跟返回的行一一对应,
// 0 = 上一期没有),否则 ranks 为 nil。Last.fm(-all-periods)和 ListenBrainz(-stdin)都走这一份。
func mergeTopArtistsPeriod(entries, previous []lastfmChartEntry, comparePrevious bool, limit int, resolve artistIdentityFn) ([]mergedArtist, []int) {
	return mergeTopArtistsPeriodCanonical(entries, nil, previous, nil, comparePrevious, limit, resolve)
}

// mergeTopArtistsPeriodCanonical 同 mergeTopArtistsPeriod,canonical / previousCanonical 是各行的服务端规范名(见
// mergeAliasedArtistBucketsCanonical)。
func mergeTopArtistsPeriodCanonical(entries []lastfmChartEntry, canonical []string, previous []lastfmChartEntry, previousCanonical []string,
	comparePrevious bool, limit int, resolve artistIdentityFn) ([]mergedArtist, []int) {
	buckets, ids := mergeAliasedArtistBucketsCanonical(entries, canonical, resolve, artistMergeNameKey, artistMergeDisplayName)
	if len(buckets) > limit {
		buckets = buckets[:limit]
	}
	if !comparePrevious {
		return buckets, nil
	}
	prev, prevIDs := mergeAliasedArtistBucketsCanonical(previous, previousCanonical, resolve, artistMergeNameKey, artistMergeDisplayName)
	return buckets, previousBucketRanks(buckets, entries, ids, prev, previous, prevIDs, artistMergeNameKey)
}

// topArtistsStdinRow 是 -stdin 输入里的一行:一位歌手(或一串合唱署名)在这一档的次数和 MBID(没有时省略)。
type topArtistsStdinRow struct {
	Name      string `json:"name"`
	PlayCount int    `json:"playCount"`
	Mbid      string `json:"mbid,omitempty"`
	// Canonical:统计服务端那边同一位歌手(带 MBID 的那一行)的写法,没对上省略。
	Canonical string `json:"canonical,omitempty"`
}

// topArtistsStdinInput 是 -stdin 读的一档:本期按次数降序的原始行;Previous 为 nil = 没有可比的上一期(不出名次),
// 空数组 = 上一期没有这些歌手(都算新上榜)。共用样例 shared/testdata/top-artists-stdin.json,App 侧 selftest 读同一份。
//
// Names:定显示名用的另一档(本机算榜给「全部」档的原始行),省略 = 按本期自己挑。给了的话,本期一行的显示名取它的成员
// (按本期次数从多到少)在 Names 合并结果里所在那一行的显示名,各档同一位歌手同一个名字;成员都不在 Names 里才按本期自己挑。
type topArtistsStdinInput struct {
	Rows     []topArtistsStdinRow  `json:"rows"`
	Previous *[]topArtistsStdinRow `json:"previous,omitempty"`
	Names    []topArtistsStdinRow  `json:"names,omitempty"`
}

// topArtistsStdinOutRow 是合并后的一行。Members 是并进这一行的输入行下标(按输入顺序),App 按它取各写法的名字和 MBID。
type topArtistsStdinOutRow struct {
	Name      string `json:"name"`
	PlayCount int    `json:"playCount"`
	PrevRank  *int   `json:"prevRank,omitempty"`
	Members   []int  `json:"members"`
}

type topArtistsStdinOutput struct {
	Rows []topArtistsStdinOutRow `json:"rows"`
}

func topArtistsFromReader(r io.Reader, limit int, resolve artistIdentityFn) (topArtistsStdinOutput, error) {
	var in topArtistsStdinInput
	if err := json.NewDecoder(r).Decode(&in); err != nil {
		return topArtistsStdinOutput{}, fmt.Errorf("read stdin: %w", err)
	}
	return mergeTopArtistsInput(in, limit, resolve), nil
}

// topArtistsStdinEntries:-stdin 的行 → 合并要的条目和一一对应的服务端规范名。
func topArtistsStdinEntries(rows []topArtistsStdinRow) ([]lastfmChartEntry, []string) {
	out := make([]lastfmChartEntry, 0, len(rows))
	canonical := make([]string, 0, len(rows))
	for _, row := range rows {
		out = append(out, lastfmChartEntry{Name: row.Name, PlayCount: row.PlayCount, Mbid: row.Mbid})
		canonical = append(canonical, row.Canonical)
	}
	return out, canonical
}

// topArtistsShownAs 合并定名池(-stdin 的 Names),返回其中每种写法 → 它所在那一行的显示名;池子为空返回 nil。
func topArtistsShownAs(names []topArtistsStdinRow, resolve artistIdentityFn, nameKey, displayName func(string) string) map[string]string {
	if len(names) == 0 {
		return nil
	}
	nameEntries, nameCanonical := topArtistsStdinEntries(names)
	named, _ := mergeAliasedArtistBucketsCanonical(nameEntries, nameCanonical, resolve, nameKey, displayName)
	shownAs := make(map[string]string, len(nameEntries))
	for _, b := range named {
		for _, m := range b.members {
			shownAs[nameEntries[m].Name] = b.Name
		}
	}
	return shownAs
}

// topArtistsShownName:一行的显示名取它的成员(按本期次数从多到少)在定名池里所在那一行的显示名,成员都不在池里用它自己挑的。
func topArtistsShownName(b mergedArtist, entries []lastfmChartEntry, shownAs map[string]string) string {
	for _, m := range b.members {
		if shown, ok := shownAs[entries[m].Name]; ok {
			return shown
		}
	}
	return b.Name
}

func mergeTopArtistsInput(in topArtistsStdinInput, limit int, resolve artistIdentityFn) topArtistsStdinOutput {
	var previous []lastfmChartEntry
	var previousCanonical []string
	if in.Previous != nil {
		previous, previousCanonical = topArtistsStdinEntries(*in.Previous)
	}
	entries, canonical := topArtistsStdinEntries(in.Rows)
	buckets, ranks := mergeTopArtistsPeriodCanonical(entries, canonical, previous, previousCanonical, in.Previous != nil, limit, resolve)
	shownAs := topArtistsShownAs(in.Names, resolve, artistMergeNameKey, artistMergeDisplayName)
	out := topArtistsStdinOutput{Rows: make([]topArtistsStdinOutRow, 0, len(buckets))}
	for i, b := range buckets {
		row := topArtistsStdinOutRow{Name: topArtistsShownName(b, entries, shownAs), PlayCount: b.PlayCount, Members: b.members}
		if ranks != nil {
			rank := ranks[i]
			row.PrevRank = &rank
		}
		out.Rows = append(out.Rows, row)
	}
	return out
}

// previousBucketRanks 给本期每一桶找它在上一期榜里的名次,找不到为 0。按桶的**身份**对齐:桶里任一成员的名字键、
// 任一成员的 mbid 在上一期某桶里出现过就算同一个人。只拿展示名对齐的话,两期的展示名挑法可能不同
// (本期桶里有「窦靖童」、展示成中文,上一期只有「Leah Dou」、展示成英文),同一个人被标成「新」。
// 上一期几桶都对得上时取名次最靠前的。
func previousBucketRanks(current []mergedArtist, curEntries []lastfmChartEntry, curIDs []mbArtistIdentity,
	previous []mergedArtist, prevEntries []lastfmChartEntry, prevIDs []mbArtistIdentity, nameKey func(string) string) []int {
	keysOf := func(b mergedArtist, entries []lastfmChartEntry, ids []mbArtistIdentity) []string {
		keys := []string{"n:" + nameKey(b.Name)}
		for _, m := range b.members {
			if m < 0 || m >= len(entries) {
				continue
			}
			keys = append(keys, "n:"+nameKey(entries[m].Name))
			if m < len(ids) && ids[m].Mbid != "" {
				keys = append(keys, "m:"+ids[m].Mbid)
			}
		}
		return keys
	}
	prevRank := map[string]int{}
	for i, b := range previous {
		for _, k := range keysOf(b, prevEntries, prevIDs) {
			if _, seen := prevRank[k]; k != "n:" && !seen {
				prevRank[k] = i + 1
			}
		}
	}
	out := make([]int, len(current))
	for i, b := range current {
		for _, k := range keysOf(b, curEntries, curIDs) {
			if r := prevRank[k]; r > 0 && (out[i] == 0 || r < out[i]) {
				out[i] = r
			}
		}
	}
	return out
}
