package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// `lyrimuse-engine plugin-test <文件或已装的插件 id> --title <歌名> [--artist …] [--album …] [--duration <秒>]
// [--external-id <键>=<值>]… [--setting <名字>=<值>]… [--secret <名字>=<环境变量名>]…`:拿一首歌把一个歌词源插件完整问一遍,
// 给插件作者调试和设置页的「测试」按钮用。
//
//   - 真的拉起 plugin-host、真的联网:请求走插件的网络出口,白名单、每次调用的请求数、应答大小、令牌桶、冷却照旧。
//   - 走的就是两段式适配器:换写法重搜、过闸、取前几份、挑一份、宿主纠正,每一步都记进输出。
//   - 不看实验总开关和插件自己的开关(这是用户或作者手动点的);别的把关照旧。
//   - 只在这个进程里:不经常驻引擎,不写歌词缓存、不记收听、不碰正在放的歌。插件来源在这个进程自己的登记表里登记一下
//     (它的小时额度才记得上),结束前撤掉;结束前把自己拉的 plugin-host 收掉。
//   - 给的是文件时存储只在内存里;给的是已装的插件 id 时用它自己的 storage.json。
//   - 设置项:已装的插件用用户填的(settings.json,凭据从钥匙串读);`--setting`、`--secret` 给的盖在上面,给的是文件时
//     只有它们。凭据的值从环境变量读,不写在命令行上;输出里不带任何设置项的值。
//
// 参数里带路径分隔符、或者以 .js 结尾的算文件,别的算已装的插件 id。stdout 是一份 JSON(pluginTestReport),日志在
// stderr。退出码见 pluginToolExit*:这一遍问完了就是 0,问没问到歌词看 outcome。见 09 章决策 412。

const (
	// pluginTestMaxLogs:输出里最多带几行脚本日志、几行进程日志。
	pluginTestMaxLogs = 200
	// pluginTestPreviewLines / pluginTestPreviewRunes:歌词预览带几行、每行最多几个字符。
	pluginTestPreviewLines = 5
	pluginTestPreviewRunes = 120
)

// pluginTestReport 是 plugin-test 的输出。
type pluginTestReport struct {
	// OK:这一遍问完了。问没问到歌词看 Outcome。
	OK     bool              `json:"ok"`
	Plugin *pluginTestPlugin `json:"plugin,omitempty"`
	Track  pluginTestTrack   `json:"track"`
	// Outcome:任务结论。没跑起来时没有。
	Outcome *pluginTestOutcome `json:"outcome,omitempty"`
	// Picked:挑中的那一条(结论是找到了、纯音乐、有歌没词时才有)。
	Picked *pluginTestItemRef `json:"picked,omitempty"`
	// Lyrics:挑中的那一份里各类歌词有没有。
	Lyrics *pluginTestLyrics `json:"lyrics,omitempty"`
	// Searches:按先后,每一次搜索和它带出来的取词。
	Searches []pluginTestSearch `json:"searches"`
	// Matches:脚本每次调 ctx.match 的裁决。
	Matches []pluginTestMatch `json:"matches"`
	// Requests:按处理完的先后,每个 ctx.fetch。
	Requests     []pluginTestRequest `json:"requests"`
	RequestCount int                 `json:"requestCount"`
	// LimitsHit:这一遍撞到的限额和冷却(requestsPerCall、responseBytes、cooldown、budget、rate 等),不重复。
	LimitsHit []string `json:"limitsHit"`
	// Cooldown:这一遍之后这个插件在不在冷却里。
	Cooldown  pluginTestCooldown `json:"cooldown"`
	ElapsedMs int64              `json:"elapsedMs"`
	// Logs:脚本写的日志;HostLog:plugin-host 进程的 stderr 和它怎么结束的。
	Logs     []string          `json:"logs"`
	HostLog  []string          `json:"hostLog"`
	Errors   []pluginToolIssue `json:"errors"`
	Warnings []pluginToolIssue `json:"warnings"`
}

type pluginTestPlugin struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Version string `json:"version"`
	// Source:它在缓存、留痕里的源名。
	Source string `json:"source"`
	// Installed:给的是已装的插件 id(用的是它自己的存储)。
	Installed bool   `json:"installed"`
	SHA256    string `json:"sha256"`
}

type pluginTestTrack struct {
	Title        string  `json:"title"`
	Artist       string  `json:"artist"`
	Album        string  `json:"album,omitempty"`
	DurationSecs float64 `json:"durationSecs,omitempty"`
	// ISRC:模拟引擎知道的这条录音的 ISRC(query.isrc)。
	ISRC        string            `json:"isrc,omitempty"`
	ExternalIDs map[string]string `json:"externalIds,omitempty"`
	// PeerIDs:模拟别的来源这一轮找到的平台曲目编号(query.peerIds)。
	PeerIDs map[string]string `json:"peerIds,omitempty"`
}

type pluginTestOutcome struct {
	// Status:任务结论(FOUND、INSTRUMENTAL、NO_LYRICS、NOT_FOUND、SKIPPED、RATE_LIMITED、UNAVAILABLE、AUTH_FAILED、
	// NEEDS_SETUP、BAD_RESPONSE、PLUGIN_ERROR、TIMEOUT、CANCELLED)。
	Status         string `json:"status"`
	RetryAfterSecs int    `json:"retryAfterSecs,omitempty"`
	// Corrected:结论是宿主拿上游请求的结果纠正出来的,不是脚本自报的。
	Corrected bool `json:"corrected"`
	// SideFailure:找到了歌词,但同一轮里另一份取词没成(它的结论)。
	SideFailure string `json:"sideFailure,omitempty"`
}

type pluginTestItemRef struct {
	ID           string  `json:"id"`
	Title        string  `json:"title"`
	Artist       string  `json:"artist"`
	Album        string  `json:"album,omitempty"`
	DurationSecs float64 `json:"durationSecs,omitempty"`
}

type pluginTestLyrics struct {
	// Synced:有带时间轴的逐行歌词;Word:有逐字;Plain:只有纯文本。
	Synced          bool   `json:"synced"`
	Word            bool   `json:"word"`
	Plain           bool   `json:"plain"`
	Translation     bool   `json:"translation"`
	TranslationLang string `json:"translationLang,omitempty"`
	Romanization    bool   `json:"romanization"`
	Background      bool   `json:"background"`
	Instrumental    bool   `json:"instrumental"`
	NoLyrics        bool   `json:"noLyrics"`
	Songwriters     int    `json:"songwriters"`
	// Lines:正文的行数;Preview:开头几行。
	Lines   int      `json:"lines"`
	Preview []string `json:"preview,omitempty"`
	// PageURL / CoverURL / CanonicalArtist:顺带交的三栏周边信息里过了校验的。
	PageURL         string `json:"pageURL,omitempty"`
	CoverURL        string `json:"coverURL,omitempty"`
	CanonicalArtist string `json:"canonicalArtist,omitempty"`
}

type pluginTestSearch struct {
	// Index / Count:这一轮第几次搜、最多几次;Variant:哪种写法(primary、titleOnly、rawTitle、normalized)。
	Index   int    `json:"index"`
	Count   int    `json:"count"`
	Variant string `json:"variant"`
	// Title / Artist:这一次建议脚本用的检索词。
	Title     string `json:"title"`
	Artist    string `json:"artist"`
	ElapsedMs int64  `json:"elapsedMs"`
	// Error:lyrics.search 这次调用没成。
	Error *pluginTestStageError `json:"error,omitempty"`
	// ItemCount:回了几条;Accepted:过闸的有几条。
	ItemCount int              `json:"itemCount"`
	Accepted  int              `json:"accepted"`
	Items     []pluginTestItem `json:"items"`
}

type pluginTestStageError struct {
	Status         string `json:"status"`
	RetryAfterSecs int    `json:"retryAfterSecs,omitempty"`
	Detail         string `json:"detail,omitempty"`
}

type pluginTestItem struct {
	pluginTestItemRef
	// Accepted:过了闸;Reason:没过时卡在哪一道(title、artist、version、language、duration)。
	Accepted bool   `json:"accepted"`
	Reason   string `json:"reason,omitempty"`
	// HasSynced:脚本在搜索结果里标的有没有同步歌词,没标时没有这一栏。
	HasSynced *bool `json:"hasSynced,omitempty"`
	// InlineLyrics:搜索结果自带歌词;Fetched:进了取词那一步(自带歌词的不再调 getLyrics,也算)。
	InlineLyrics bool `json:"inlineLyrics"`
	Fetched      bool `json:"fetched"`
	// Result:这一份取下来是什么;没进取词那一步的没有。
	Result *pluginTestFetch `json:"result,omitempty"`
	// Picked:最后挑中的是这一条。
	Picked bool `json:"picked"`
}

type pluginTestFetch struct {
	// Status:FOUND、INSTRUMENTAL、NO_LYRICS、NOT_FOUND、BAD_RESPONSE(交了正文却一行都用不了),或者取词没成时它的结论。
	Status string `json:"status"`
	Detail string `json:"detail,omitempty"`
	Synced bool   `json:"synced"`
	Word   bool   `json:"word"`
	Plain  bool   `json:"plain"`
}

type pluginTestMatch struct {
	// Asked:问了几条;Accepted:过闸的有几条。
	Asked    int                     `json:"asked"`
	Accepted int                     `json:"accepted"`
	Verdicts []pluginTestMatchResult `json:"verdicts"`
}

type pluginTestMatchResult struct {
	Title    string `json:"title"`
	Artist   string `json:"artist"`
	Accepted bool   `json:"accepted"`
	Reason   string `json:"reason,omitempty"`
}

type pluginTestRequest struct {
	Method string `json:"method"`
	URL    string `json:"url"`
	// Status:对方答的状态码;没拿到应答时是 0,原因在 Error。
	Status     int    `json:"status"`
	FinalURL   string `json:"finalURL,omitempty"`
	Redirected bool   `json:"redirected"`
	Bytes      int    `json:"bytes"`
	ElapsedMs  int64  `json:"elapsedMs"`
	// Error:回给脚本的错误。
	Error *pluginTestRequestError `json:"error,omitempty"`
}

type pluginTestRequestError struct {
	// Code:协议错误码(-32803 引擎不许、-32804 没拿到应答、-32805 被冷却 / 额度 / 令牌桶挡下、-32802 超出上限……)。
	Code    int    `json:"code"`
	Message string `json:"message"`
	// Reason / Limit:错误的 data.reason(hostNotAllowed、cooldown、rate……)、data.limit(requestsPerCall、responseBytes……)。
	Reason       string `json:"reason,omitempty"`
	Limit        string `json:"limit,omitempty"`
	RetryAfterMs int64  `json:"retryAfterMs,omitempty"`
}

type pluginTestCooldown struct {
	Active      bool  `json:"active"`
	RemainingMs int64 `json:"remainingMs,omitempty"`
}

// pluginTestRecorder 收这一遍的经过。钩子在不同的 goroutine 里调。
type pluginTestRecorder struct {
	mu       sync.Mutex
	attempts []twoStageAttemptTrace
	fetches  []pluginFetchTrace
	matches  []pluginMatchTrace
	logs     []string
}

func (r *pluginTestRecorder) attempt(t twoStageAttemptTrace) {
	r.mu.Lock()
	r.attempts = append(r.attempts, t)
	r.mu.Unlock()
}

func (r *pluginTestRecorder) fetch(t pluginFetchTrace) {
	r.mu.Lock()
	r.fetches = append(r.fetches, t)
	r.mu.Unlock()
}

func (r *pluginTestRecorder) match(t pluginMatchTrace) {
	r.mu.Lock()
	r.matches = append(r.matches, t)
	r.mu.Unlock()
}

func (r *pluginTestRecorder) logf(format string, args ...any) {
	r.mu.Lock()
	r.logs = append(r.logs, fmt.Sprintf(format, args...))
	r.mu.Unlock()
}

// take 交出到这一刻为止记下的搜索、请求、ctx.match,并清空;日志留着。
func (r *pluginTestRecorder) take() ([]twoStageAttemptTrace, []pluginFetchTrace, []pluginMatchTrace) {
	r.mu.Lock()
	defer r.mu.Unlock()
	attempts, fetches, matches := r.attempts, r.fetches, r.matches
	r.attempts, r.fetches, r.matches = nil, nil, nil
	return attempts, fetches, matches
}

// logTail:脚本和存储写的日志的最后几行。
func (r *pluginTestRecorder) logTail() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return pluginTestTail(r.logs)
}

func pluginTestRefOf(item TrackItem) pluginTestItemRef {
	return pluginTestItemRef{ID: item.ID, Title: item.Title, Artist: item.Artist, Album: item.Album, DurationSecs: item.DurationSecs}
}

// pluginTestFetchOf:一份取词的结论。
func pluginTestFetchOf(f twoStageFetched) *pluginTestFetch {
	if f.err != nil {
		return &pluginTestFetch{Status: f.err.Status, Detail: f.err.Detail}
	}
	p := f.payload
	out := &pluginTestFetch{Status: taskNotFound, Synced: p.synced(), Word: p.YRC != "", Plain: !p.synced() && p.hasPlain()}
	switch {
	case p.synced() || p.hasPlain():
		out.Status = taskFound
	case p.Instrumental:
		out.Status = taskInstrumental
	case p.Unusable:
		out.Status = taskBadResponse
	case p.NoLyrics:
		out.Status = taskNoLyrics
	}
	return out
}

// pluginTestSearchOf 把一次搜索的记录写成输出里的样子。picked 是这一次里挑中的那一条在 Fetched 里的位置,没有是 -1。
// 各条过没过闸,拿适配器过闸的那个入口、对照同一首歌再问一遍。
func pluginTestSearchOf(t twoStageAttemptTrace, picked int) pluginTestSearch {
	s := pluginTestSearch{
		Index: t.Query.Attempt.Index, Count: t.Query.Attempt.Count, Variant: t.Query.Attempt.Variant,
		Title: t.Query.SearchTitle, Artist: t.Query.SearchArtist, ElapsedMs: t.Elapsed.Milliseconds(),
		ItemCount: len(t.Items), Items: []pluginTestItem{},
	}
	if t.Failure != nil {
		s.Error = &pluginTestStageError{Status: t.Failure.Status, RetryAfterSecs: t.Failure.RetryAfterSecs, Detail: t.Failure.Detail}
	}
	next := 0
	for _, item := range t.Items {
		entry := pluginTestItem{pluginTestItemRef: pluginTestRefOf(item), HasSynced: item.HasSynced, InlineLyrics: item.Lyrics != nil}
		entry.Accepted, entry.Reason = twoStageGate(t.Local, item)
		if entry.Accepted {
			s.Accepted++
		}
		// Fetched 是 Items 里过了闸的那些按原来的先后取出来的一部分。
		if next < len(t.Fetched) && entry.Accepted && t.Fetched[next].item.ID == item.ID && t.Fetched[next].item.Lyrics == item.Lyrics {
			entry.Fetched, entry.Result, entry.Picked = true, pluginTestFetchOf(t.Fetched[next]), next == picked
			next++
		}
		s.Items = append(s.Items, entry)
	}
	return s
}

// pluginTestPickedIn:结论是 status 时,最后那次搜索的取词里挑中的是第几条;没有挑中的是 -1。
func pluginTestPickedIn(status string, fetched []twoStageFetched) int {
	switch {
	case status == taskFound:
		return twoStagePick(fetched)
	case (status == taskInstrumental || status == taskNoLyrics) && len(fetched) > 0:
		return 0
	}
	return -1
}

func pluginTestLyricsOf(r SourceResult) *pluginTestLyrics {
	out := &pluginTestLyrics{
		Synced: r.lyr != "" && !r.plainOnly, Word: r.yrc != "", Plain: r.lyr != "" && r.plainOnly,
		Translation: r.tr != "", TranslationLang: r.trLang, Romanization: r.roma != "", Background: r.bg != "",
		Instrumental: r.instrumental, NoLyrics: r.trackFoundNoLyrics, Songwriters: len(r.songwriters), PageURL: r.sourceURL,
		CoverURL: r.matchCover, CanonicalArtist: r.canonicalArtist,
	}
	for _, line := range strings.Split(r.lyr, "\n") {
		if line = strings.TrimSpace(line); line == "" {
			continue
		}
		out.Lines++
		if len(out.Preview) < pluginTestPreviewLines {
			if utf8.RuneCountInString(line) > pluginTestPreviewRunes {
				line = string([]rune(line)[:pluginTestPreviewRunes])
			}
			out.Preview = append(out.Preview, line)
		}
	}
	return out
}

func pluginTestRequestOf(t pluginFetchTrace) (pluginTestRequest, string) {
	req := pluginTestRequest{Method: t.Method, URL: t.URL, Status: t.Status, Redirected: t.Redirected, Bytes: t.Bytes, ElapsedMs: t.Elapsed.Milliseconds()}
	if t.FinalURL != t.URL {
		req.FinalURL = t.FinalURL
	}
	if t.Fault == nil {
		return req, ""
	}
	e := &pluginTestRequestError{Code: t.Fault.Code, Message: t.Fault.Message}
	e.Reason, _ = t.Fault.Data["reason"].(string)
	e.Limit, _ = t.Fault.Data["limit"].(string)
	switch ms := t.Fault.Data["retryAfterMs"].(type) {
	case int64:
		e.RetryAfterMs = ms
	case int:
		e.RetryAfterMs = int64(ms)
	case float64:
		e.RetryAfterMs = int64(ms)
	}
	req.Error = e
	hit := e.Limit
	if t.Fault.Code == rpcThrottled {
		hit = e.Reason
	}
	return req, hit
}

func pluginTestTail(lines []string) []string {
	if len(lines) > pluginTestMaxLogs {
		lines = lines[len(lines)-pluginTestMaxLogs:]
	}
	return append([]string{}, lines...)
}

// pluginTestTarget 是要测的那个插件。
type pluginTestTarget struct {
	manifest *pluginManifest
	text     string
	// storage:它的存储;flush 把还没落盘的写入落盘(只在内存里的存储是空操作)。
	storage pluginStorage
	flush   func()
	// installed:给的是已装的插件 id。
	installed bool
	// settings / secrets:它的设置项和凭据。
	settings *pluginSettings
	secrets  *pluginSecrets
	// folder:它的文件夹。
	folder *pluginFolder
}

// configure 给要测的插件接上设置项和凭据:user 是它装着时用户填的(给的是文件时为 nil),env 里命令行给的盖在上面。
func (t *pluginTestTarget) configure(env pluginToolEnv, user *pluginUserSettings, logf func(string, ...any)) {
	merged := &pluginUserSettings{Values: map[string]string{}, Secrets: map[string]string{}}
	if user != nil {
		maps.Copy(merged.Values, user.Values)
		maps.Copy(merged.Secrets, user.Secrets)
		merged.Folder = user.Folder
	}
	if env.folderPath != "" {
		merged.Folder = env.folderPath
	}
	maps.Copy(merged.Values, env.settingValues)
	for name := range env.secretValues {
		merged.Secrets[name] = "given"
	}
	var stored pluginSecretReader
	if t.installed && env.secrets != nil {
		stored = env.secrets(t.manifest.ID)
	}
	given := env.secretValues
	read := func() (map[string]string, error) {
		values := map[string]string{}
		var err error
		if stored != nil && len(given) < len(merged.Secrets) {
			var kept map[string]string
			if kept, err = stored(); err == nil {
				maps.Copy(values, kept)
			}
		}
		maps.Copy(values, given)
		return values, err
	}
	t.settings = newPluginSettings(t.manifest, merged)
	t.secrets = newPluginSecrets(t.manifest.sourceName(), t.manifest, t.settings, read, logf)
	t.folder = newPluginFolder(t.manifest, merged)
}

// pluginTestIsFile:plugin-test 的那个位置参数是文件还是已装的插件 id。带路径分隔符、或者以 .js 结尾的是文件。
func pluginTestIsFile(arg string) bool {
	return strings.ContainsRune(arg, filepath.Separator) || strings.Contains(arg, "/") || strings.HasSuffix(strings.ToLower(arg), ".js")
}

// loadPluginTestTarget 读出要测的插件。文件:只过清单的校验,存储在内存里。已装的 id:过加载时的全部把关(它自己的开关
// 除外),存储是它目录里的 storage.json。
func loadPluginTestTarget(env pluginToolEnv, arg string, logf func(string, ...any)) (*pluginTestTarget, []pluginToolIssue, *pluginToolIssue) {
	if !pluginTestIsFile(arg) {
		p := inspectInstalledPlugin(env.pluginsDir, arg)
		if !p.loadable() {
			return nil, nil, &pluginToolIssue{Stage: pluginToolStageInstall, Code: p.Reason, Detail: p.Detail}
		}
		storage := newPluginFileStorage(filepath.Join(env.pluginsDir, arg, pluginStorageFileName), p.Manifest.sourceName(), logf)
		target := &pluginTestTarget{manifest: p.Manifest, text: p.Text, storage: storage, flush: storage.Flush, installed: true}
		target.configure(env, p.Settings, logf)
		return target, nil, nil
	}
	text, err := readPluginFile(arg, pluginFileMaxBytes)
	if errors.Is(err, errPluginFileTooLarge) {
		return nil, nil, &pluginToolIssue{Stage: pluginToolStageManifest, Code: pluginManifestRuleFileSize, Detail: fmt.Sprintf("plugin file is larger than %d bytes", pluginFileMaxBytes)}
	}
	if err != nil {
		return nil, nil, &pluginToolIssue{Stage: pluginToolStageFile, Code: pluginNotLoadedUnreadable, Detail: err.Error(), tool: true}
	}
	manifest, warnings, err := parsePluginFile(text, pluginManifestOptions{HostVersion: clientVersion})
	if err != nil {
		issue := pluginManifestIssue(err)
		return nil, nil, &issue
	}
	target := &pluginTestTarget{manifest: manifest, text: string(text), storage: newPluginMemoryStorage(), flush: func() {}}
	target.configure(env, nil, logf)
	return target, pluginManifestWarnings(warnings), nil
}

// pluginTestRun 是给一个插件搭起来问歌的那一套:网络出口、plugin-host、两段式适配器,来源在这个进程的登记表里登记着
// (它的小时额度才记得上)。问几首都用同一套,用完 close。
type pluginTestRun struct {
	env      pluginToolEnv
	target   *pluginTestTarget
	source   string
	rec      *pluginTestRecorder
	host     *pluginToolHost
	provider *twoStageProvider
	// track:正在问的那一首,适配器要平台曲目编号时从这里拿。
	track atomic.Pointer[pluginTestTrack]
	// launches:拉起过几次 plugin-host。
	launches  atomic.Int64
	closeOnce sync.Once
}

// openPluginTestRun 读出 arg 指的插件、搭好这一套、登记进这个进程的登记表;不拉进程。没成时返回该报的那条错误,这时
// 什么都没留下。读出了插件的话,它是谁、清单的警告一起返回。
func openPluginTestRun(env pluginToolEnv, arg string) (*pluginTestRun, *pluginTestPlugin, []pluginToolIssue, *pluginToolIssue) {
	rec := &pluginTestRecorder{}
	target, warnings, issue := loadPluginTestTarget(env, arg, rec.logf)
	if issue != nil {
		return nil, nil, nil, issue
	}
	manifest := target.manifest
	source := manifest.sourceName()
	digest := sha256.Sum256([]byte(target.text))
	plugin := &pluginTestPlugin{
		ID: manifest.ID, Name: manifest.Name, Version: manifest.Version, Source: source,
		Installed: target.installed, SHA256: hex.EncodeToString(digest[:]),
	}
	hostPath, err := env.hostPath()
	if err != nil {
		return nil, plugin, warnings, &pluginToolIssue{Stage: pluginToolStageHost, Code: pluginToolCodeHostUnavailable, Detail: err.Error(), tool: true}
	}
	run := &pluginTestRun{env: env, target: target, source: source, rec: rec}
	counted := env
	counted.launch = func(path string, stderrLine func(string)) (pluginHostHandle, error) {
		run.launches.Add(1)
		return env.launch(path, stderrLine)
	}
	outbound := newPluginOutbound(source, manifest.Limits)
	run.host = newPluginToolHost(counted, hostPath, manifest, target.text, pluginHostServices{
		HTTP: outbound, Gate: outbound, Storage: target.storage, Settings: target.settings, Secrets: target.secrets, Folder: target.folder,
		Logf: rec.logf, OnFetch: rec.fetch, OnMatch: rec.match,
	})
	cfg := pluginTwoStageConfig(manifest)
	cfg.Trace = rec.attempt
	cfg.NeedsSetup = func() bool { return len(target.settings.missing()) > 0 || target.folder.missing() }
	cfg.ExternalIDs = func(context.Context, ProviderQuery, RoundEnv, []string) map[string]string {
		if track := run.track.Load(); track != nil {
			return track.ExternalIDs
		}
		return nil
	}
	cfg.PeerIDs = func(context.Context, RoundEnv, []string) map[string]string {
		if track := run.track.Load(); track != nil {
			return track.PeerIDs
		}
		return nil
	}
	run.provider = newTwoStageProvider(manifest.descriptor(), run.host.source, cfg)
	if err := env.register([]LyricProvider{run.provider}); err != nil {
		detail := err.Error()
		var rejected *dynamicSourceError
		if errors.As(err, &rejected) {
			detail = rejected.Rule
		}
		return nil, plugin, warnings, &pluginToolIssue{Stage: pluginToolStageInstall, Code: pluginNotLoadedRejected, Detail: detail}
	}
	return run, plugin, warnings, nil
}

// start 拉起 plugin-host、握手、复核沙箱、加载插件。没成时返回该报的那条错误。
func (r *pluginTestRun) start() *pluginToolIssue {
	_, issue := r.host.start(context.Background())
	return issue
}

// close 收掉进程、把存储落盘、撤掉登记。先收进程、再落盘:进程退出之前脚本还可能在写存储。可以重复调。
func (r *pluginTestRun) close() {
	r.closeOnce.Do(func() {
		r.host.close()
		r.target.flush()
		_ = r.env.register(nil)
	})
}

// pluginTestAsked 是问一首歌得到的:结论、歌词、用了多久,和这一首的各步记录(记录由调用方用 rec.take 取)。
type pluginTestAsked struct {
	result  SourceResult
	outcome TaskOutcome
	elapsed time.Duration

	attempts []twoStageAttemptTrace
	fetches  []pluginFetchTrace
	matches  []pluginMatchTrace
}

// pluginTestAsk 拿 track 问一遍:直接问这个来源的适配器,不经一轮搜索的收集和缓存;检索词照一轮真搜索的口径归一。
func pluginTestAsk(run *pluginTestRun, track pluginTestTrack) pluginTestAsked {
	run.track.Store(&track)
	ctx := withSearchQueryOriginal(context.Background(), track.Artist, track.Title, track.Album)
	if track.ISRC != "" {
		ctx = withRecordingISRC(ctx, track.ISRC)
	}
	artist, title, album := searchQueryFields(track.Artist, track.Title, track.Album)
	started := time.Now()
	result, outcome := run.provider.resolveTask(ctx, ProviderQuery{Artist: artist, Title: title, Album: album, DurationSecs: track.DurationSecs},
		RoundEnv{ForPlayingTrack: len(track.ExternalIDs) > 0 || len(track.PeerIDs) > 0})
	return pluginTestAsked{result: result, outcome: outcome, elapsed: time.Since(started)}
}

// pluginTestSearchesOf 把一首歌的各次搜索写成输出里的样子;挑中的只标在最后那一次里,返回挑中的那一条(没有是 nil)。
func pluginTestSearchesOf(asked pluginTestAsked) ([]pluginTestSearch, *pluginTestItemRef) {
	searches := []pluginTestSearch{}
	var chosen *pluginTestItemRef
	for i, attempt := range asked.attempts {
		picked := -1
		if i == len(asked.attempts)-1 {
			if picked = pluginTestPickedIn(asked.outcome.Status, attempt.Fetched); picked >= 0 {
				ref := pluginTestRefOf(attempt.Fetched[picked].item)
				chosen = &ref
			}
		}
		searches = append(searches, pluginTestSearchOf(attempt, picked))
	}
	return searches, chosen
}

// pluginTestRequestsOf 把一首歌发的请求写成输出里的样子,连同撞到的限额(不重复,按先后)。
func pluginTestRequestsOf(fetches []pluginFetchTrace) ([]pluginTestRequest, []string) {
	requests, limits := []pluginTestRequest{}, []string{}
	for _, f := range fetches {
		req, hit := pluginTestRequestOf(f)
		requests = append(requests, req)
		if hit != "" && !slices.Contains(limits, hit) {
			limits = append(limits, hit)
		}
	}
	return requests, limits
}

// pluginTest 拿 track 这首歌把 arg 指的插件问一遍,返回报告和退出码。
func pluginTest(env pluginToolEnv, arg string, track pluginTestTrack) (pluginTestReport, int) {
	report := pluginTestReport{
		Track: track, Searches: []pluginTestSearch{}, Matches: []pluginTestMatch{}, Requests: []pluginTestRequest{},
		LimitsHit: []string{}, Logs: []string{}, HostLog: []string{}, Errors: []pluginToolIssue{}, Warnings: []pluginToolIssue{},
	}
	fail := func(issue pluginToolIssue) (pluginTestReport, int) {
		report.Errors = append(report.Errors, issue)
		return report, pluginToolExit(report.Errors)
	}
	run, plugin, warnings, issue := openPluginTestRun(env, arg)
	report.Plugin = plugin
	report.Warnings = append(report.Warnings, warnings...)
	if issue != nil {
		return fail(*issue)
	}
	defer run.close()
	if issue := run.start(); issue != nil {
		report.HostLog = pluginTestTail(run.host.log())
		return fail(*issue)
	}
	asked := pluginTestAsk(run, track)
	run.close()
	asked.attempts, asked.fetches, asked.matches = run.rec.take()

	report.OK = true
	report.ElapsedMs = asked.elapsed.Milliseconds()
	outcome := asked.outcome
	report.Outcome = &pluginTestOutcome{Status: outcome.Status, RetryAfterSecs: outcome.RetryAfterSecs, Corrected: outcome.Corrected, SideFailure: outcome.SideFailure}
	report.Searches, report.Picked = pluginTestSearchesOf(asked)
	if report.Picked != nil {
		report.Lyrics = pluginTestLyricsOf(asked.result)
	}
	for _, m := range asked.matches {
		entry := pluginTestMatch{Asked: len(m.Items), Verdicts: []pluginTestMatchResult{}}
		for i, item := range m.Items {
			accepted := m.Reasons[i] == ""
			if accepted {
				entry.Accepted++
			}
			entry.Verdicts = append(entry.Verdicts, pluginTestMatchResult{Title: item.Title, Artist: item.Artist, Accepted: accepted, Reason: m.Reasons[i]})
		}
		report.Matches = append(report.Matches, entry)
	}
	report.Requests, report.LimitsHit = pluginTestRequestsOf(asked.fetches)
	report.RequestCount = len(report.Requests)
	if left, cooling := sharedLyricSourceBreaker().coolingDown(run.source); cooling {
		report.Cooldown = pluginTestCooldown{Active: true, RemainingMs: left.Milliseconds()}
		if !slices.Contains(report.LimitsHit, pluginThrottleCooldown) {
			report.LimitsHit = append(report.LimitsHit, pluginThrottleCooldown)
		}
	}
	report.Logs, report.HostLog = run.rec.logTail(), pluginTestTail(run.host.log())
	return report, pluginToolExitOK
}

// pluginExternalIDFlags 收 `--external-id <键>=<值>`,可以给几次。
type pluginExternalIDFlags map[string]string

func (f pluginExternalIDFlags) String() string { return fmt.Sprint(map[string]string(f)) }

func (f pluginExternalIDFlags) Set(value string) error {
	return pluginIDFlagSet(f, value, pluginExternalIDKeys)
}

// pluginPeerIDFlags 收 `--peer-id <键>=<值>`,可以给几次。
type pluginPeerIDFlags map[string]string

func (f pluginPeerIDFlags) String() string { return fmt.Sprint(map[string]string(f)) }

func (f pluginPeerIDFlags) Set(value string) error {
	return pluginIDFlagSet(f, value, pluginPeerIDKeys)
}

// pluginIDFlagSet:把一个 `<键>=<值>` 收进 into;键要在 known 里,值要是这种编号的形状(引擎平时不发形状不对的编号,
// 模拟的也不发)。
func pluginIDFlagSet(into map[string]string, value string, known []string) error {
	key, id, ok := strings.Cut(value, "=")
	if !ok || key == "" || id == "" {
		return errors.New("write it as <key>=<value>")
	}
	if !slices.Contains(known, key) {
		return fmt.Errorf("unknown key %q (known: %s)", key, strings.Join(known, ", "))
	}
	if !playerTrackIDShapeOK(key, id) {
		return fmt.Errorf("%q does not have the shape of a %s ID", id, key)
	}
	into[key] = id
	return nil
}

// pluginSettingFlags 收 `--setting <名字>=<值>`,可以给几次。
type pluginSettingFlags map[string]string

func (f pluginSettingFlags) String() string { return fmt.Sprint(len(f)) }

func (f pluginSettingFlags) Set(value string) error {
	name, text, ok := strings.Cut(value, "=")
	if !ok || !pluginSettingNameRe.MatchString(name) || !pluginSettingTextOK(text) {
		return errors.New("write it as <name>=<value>")
	}
	f[name] = text
	return nil
}

// pluginSecretFlags 收 `--secret <名字>=<环境变量名>`,可以给几次:凭据的值从那个环境变量读。
type pluginSecretFlags map[string]string

func (f pluginSecretFlags) String() string { return fmt.Sprint(len(f)) }

func (f pluginSecretFlags) Set(value string) error {
	name, variable, ok := strings.Cut(value, "=")
	if !ok || !pluginSettingNameRe.MatchString(name) || variable == "" {
		return errors.New("write it as <name>=<environment variable>")
	}
	secret := os.Getenv(variable)
	if !pluginSecretValueOK(secret) {
		return fmt.Errorf("the environment variable %s holds no usable value", variable)
	}
	f[name] = secret
	return nil
}

// pluginTestUsage:命令行写得不对时报的那一句。
const pluginTestUsage = "usage: lyrimuse-engine plugin-test <file or installed plugin id> [--setting <name>=<value>]... " +
	"[--secret <name>=<environment variable>]... [--folder <path>] (--title <title> [--artist <artist>] [--album <album>] " +
	"[--duration <seconds>] [--isrc <code>] [--external-id <key>=<value>]... [--peer-id <key>=<value>]... | --batch <jsonl file>)"

func runPluginTestCLI(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("plugin-test", flag.ContinueOnError)
	fs.SetOutput(stderr)
	var track pluginTestTrack
	ids, peers := pluginExternalIDFlags{}, pluginPeerIDFlags{}
	fs.StringVar(&track.Title, "title", "", "歌名(问一首时必填)")
	fs.StringVar(&track.Artist, "artist", "", "歌手")
	fs.StringVar(&track.Album, "album", "", "专辑")
	fs.Float64Var(&track.DurationSecs, "duration", 0, "时长(秒)")
	fs.StringVar(&track.ISRC, "isrc", "", "模拟引擎知道的这条录音的 ISRC")
	fs.Var(ids, "external-id", "模拟播放器报的平台曲目编号,写成 <键>=<值>,可以给几次")
	fs.Var(peers, "peer-id", "模拟别的来源这一轮找到的平台曲目编号,写成 <键>=<值>,可以给几次")
	batch := fs.String("batch", "", "一批歌的 JSONL 文件(每行一首):挨个问一遍、出统计;不跟上面几个一起给")
	settingValues, secretValues := pluginSettingFlags{}, pluginSecretFlags{}
	fs.Var(settingValues, "setting", "一个 text 设置项的值,写成 <名字>=<值>,可以给几次")
	fs.Var(secretValues, "secret", "一个 secret 设置项的值从哪个环境变量读,写成 <名字>=<环境变量名>,可以给几次")
	folderPath := fs.String("folder", "", "清单声明要一个文件夹时,拿哪个文件夹给它读")
	targets, err := pluginToolArgs(fs, args)
	usage := pluginToolIssue{Stage: pluginToolStageUsage, Code: pluginToolStageUsage, tool: true, Detail: pluginTestUsage}
	batchGiven, trackGiven := false, false
	fs.Visit(func(f *flag.Flag) {
		switch f.Name {
		case "batch":
			batchGiven = true
		case "setting", "secret", "folder":
		default:
			trackGiven = true
		}
	})
	toolEnv := func() pluginToolEnv {
		env := defaultPluginToolEnv()
		env.settingValues, env.secretValues = settingValues, secretValues
		if *folderPath != "" {
			// 相对路径按当前目录算;算不出来就原样留着,打开时会报文件夹不可用。
			if abs, err := filepath.Abs(*folderPath); err == nil {
				env.folderPath = abs
			} else {
				env.folderPath = *folderPath
			}
		}
		return env
	}
	// 设置(界面语言、译文语言)和共用的额度记账:子命令不走 main 的主流程,要自己读一遍。
	settings := func() {
		if configDir() != "" {
			setFeatures(loadFeatureFlags(filepath.Join(configDir(), clientName+"-features.json")))
			useSharedLyricSourceQuota()
		}
	}
	if batchGiven {
		if err != nil || len(targets) != 1 || trackGiven || strings.TrimSpace(*batch) == "" {
			report := newPluginBatchReport(*batch)
			report.Errors = append(report.Errors, usage)
			writePluginToolReport(stdout, report)
			return pluginToolExitToolError
		}
		settings()
		report, code := pluginTestBatch(toolEnv(), targets[0], *batch, func(asked, total int, row pluginBatchTrack) {
			fmt.Fprintf(stderr, "plugin-test: %d/%d line %d: %s (%d ms)\n", asked, total, row.Line, row.Status, row.ElapsedMs)
		})
		writePluginToolReport(stdout, report)
		return code
	}
	if err != nil || len(targets) != 1 || pluginBatchTrackProblem(track) != "" {
		report := pluginTestReport{
			Track: track, Searches: []pluginTestSearch{}, Matches: []pluginTestMatch{}, Requests: []pluginTestRequest{}, LimitsHit: []string{},
			Logs: []string{}, HostLog: []string{}, Warnings: []pluginToolIssue{}, Errors: []pluginToolIssue{usage},
		}
		writePluginToolReport(stdout, report)
		return pluginToolExitToolError
	}
	if len(ids) > 0 {
		track.ExternalIDs = ids
	}
	if len(peers) > 0 {
		track.PeerIDs = peers
	}
	settings()
	report, code := pluginTest(toolEnv(), targets[0], track)
	writePluginToolReport(stdout, report)
	return code
}
