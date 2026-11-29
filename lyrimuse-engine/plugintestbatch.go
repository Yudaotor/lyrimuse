package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"math"
	"slices"
	"strings"
	"time"
)

// `lyrimuse-engine plugin-test <文件或已装的插件 id> --batch <jsonl>`:拿一批歌把一个歌词源插件挨个问一遍、出统计,给插件
// 作者量覆盖面用。<jsonl> 每行一首,字段跟单首输出里的 track 一样:
//
//	{"title":"…","artist":"…","album":"…","durationSecs":215,"isrc":"…","externalIds":{"appleMusic":"…"},"peerIds":{"netease":"…"}}
//
// 只有 title 必填,空行跳过。认不得的字段、空的 title、负的时长、不合规的 ISRC、认不得的曲目编号键都算这一行写错了:整批不跑,报出是
// 哪一行(写错的字段要是悄悄不算数,量出来的就不是作者以为的那批歌)。
//
//   - 跟单首的 plugin-test 是同一套(pluginTestRun):拉一个 plugin-host 挨个问,每一首走的就是那条两段式流程,白名单、
//     限额、令牌桶、冷却、小时额度的记账照旧。进程中途异常结束,下一首照常驻引擎的规矩再拉。
//   - 问到一半来源进了冷却(对方限流、额度头说用完了;脚本自己报被限流的,适配器也让它进冷却)、或者 plugin-host 连着
//     异常结束进了退避,就此停下:再问下去每一首都是同一个结论,量出来的就不是插件的覆盖面了。停在哪一行、为什么,在
//     batch.stopped 里;统计只算问过的那几首。
//   - stdout 是一份 JSON(pluginBatchReport):汇总加每首一行。每首的细节(各次搜索、各个请求)不在里面,要看就拿那一首
//     单独跑一遍 plugin-test。stderr 每问完一首打一行进度。退出码同 plugin-test:问起来了就是 0。见 09 章决策 417。

const (
	// pluginTestBatchMaxBytes / pluginTestBatchMaxTracks:曲目文件最大多少字节、最多多少首。
	pluginTestBatchMaxBytes  = 8 << 20
	pluginTestBatchMaxTracks = 5000
)

// 曲目文件有问题时的错误代码(stage 是 batch,都算工具这一头没跑成)。
const (
	pluginBatchUnreadable = "unreadable" // 读不了
	pluginBatchTooLarge   = "too_large"  // 超过 pluginTestBatchMaxBytes
	pluginBatchBadLine    = "bad_line"   // 有一行写错了,detail 里是行号和原因
	pluginBatchEmpty      = "empty"      // 一首都没有
	pluginBatchTooMany    = "too_many"   // 超过 pluginTestBatchMaxTracks 首
)

// 问到一半就此停下的原因(batch.stopped.reason)。
const (
	pluginBatchStopCooldown    = "cooldown"     // 这个来源进了冷却
	pluginBatchStopHostBackoff = "host_backoff" // plugin-host 连着异常结束,监管不再拉它
)

// pluginBatchReport 是 plugin-test --batch 的输出。
type pluginBatchReport struct {
	// OK:这一批问起来了(至少问了一首)。
	OK     bool              `json:"ok"`
	Plugin *pluginTestPlugin `json:"plugin,omitempty"`
	Batch  pluginBatchInfo   `json:"batch"`
	// Summary:问过的那几首的统计;没问起来时没有这一栏。
	Summary *pluginBatchSummary `json:"summary,omitempty"`
	// Tracks:问过的每一首一行,按文件里的先后。
	Tracks   []pluginBatchTrack `json:"tracks"`
	Logs     []string           `json:"logs"`
	HostLog  []string           `json:"hostLog"`
	Errors   []pluginToolIssue  `json:"errors"`
	Warnings []pluginToolIssue  `json:"warnings"`
}

type pluginBatchInfo struct {
	File string `json:"file"`
	// Tracks:文件里有几首;Asked:问了几首。
	Tracks int `json:"tracks"`
	Asked  int `json:"asked"`
	// Stopped:没问完就停下时,停在哪、为什么。
	Stopped *pluginBatchStop `json:"stopped,omitempty"`
}

type pluginBatchStop struct {
	Reason string `json:"reason"`
	// AfterLine:问完文件里第几行那一首之后停的。
	AfterLine int `json:"afterLine"`
	// RemainingMs:冷却、退避还剩多久。
	RemainingMs int64 `json:"remainingMs,omitempty"`
	// Detail:host_backoff 时是进程最近一次的死因。
	Detail string `json:"detail,omitempty"`
}

// pluginBatchSummary 是问过的那几首的统计。
type pluginBatchSummary struct {
	// Found:问到歌词的首数;FoundRate = Found / 问过的首数。
	Found     int     `json:"found"`
	FoundRate float64 `json:"foundRate"`
	// 问到的里面:带时间轴的、带逐字的、只有纯文本的、带译文的各几首。
	Synced      int `json:"synced"`
	Word        int `json:"word"`
	Plain       int `json:"plain"`
	Translation int `json:"translation"`
	// Outcomes:各种结论各几首,键是结论(单首输出里的 outcome.status)。没问到的原因看它。
	Outcomes map[string]int `json:"outcomes"`
	// Corrected:结论被宿主纠正过的首数。
	Corrected int             `json:"corrected"`
	Gate      pluginBatchGate `json:"gate"`
	// Searches / Requests:一共搜了几次、发了几个请求;PerTrack 是每首平均。
	Searches         int     `json:"searches"`
	SearchesPerTrack float64 `json:"searchesPerTrack"`
	Requests         int     `json:"requests"`
	RequestsPerTrack float64 `json:"requestsPerTrack"`
	// RequestsFailed:没拿到应答的请求数(被拒的、被限额挡下的、连不上的)。
	RequestsFailed int `json:"requestsFailed"`
	// LimitsHit:各项限额各有几首撞到,键同单首输出里的 limitsHit。
	LimitsHit map[string]int `json:"limitsHit"`
	// HostLaunches:plugin-host 拉起过几次(1 = 中途没有异常结束过)。
	HostLaunches      int   `json:"hostLaunches"`
	ElapsedMs         int64 `json:"elapsedMs"`
	ElapsedMsPerTrack int64 `json:"elapsedMsPerTrack"`
}

// pluginBatchGate 是过闸情况。条目按各次搜索交回来的数,换写法重搜时同一条会算几次。
type pluginBatchGate struct {
	Candidates int `json:"candidates"`
	Accepted   int `json:"accepted"`
	// Rejected:没过闸的按卡在哪一道分,键同单首输出里各条的 reason。
	Rejected map[string]int `json:"rejected"`
	// TracksWithCandidates:搜到过条目的首数;TracksNoneAccepted:搜到过条目、但一条都没过闸的首数。
	TracksWithCandidates int `json:"tracksWithCandidates"`
	TracksNoneAccepted   int `json:"tracksNoneAccepted"`
}

// pluginBatchTrack 是问过的一首。
type pluginBatchTrack struct {
	// Line:它在文件里的第几行(从 1 起,空行也算行)。
	Line        int                `json:"line"`
	Track       pluginTestTrack    `json:"track"`
	Status      string             `json:"status"`
	Corrected   bool               `json:"corrected"`
	SideFailure string             `json:"sideFailure,omitempty"`
	Picked      *pluginTestItemRef `json:"picked,omitempty"`
	Synced      bool               `json:"synced"`
	Word        bool               `json:"word"`
	Plain       bool               `json:"plain"`
	Translation bool               `json:"translation"`
	Searches    int                `json:"searches"`
	Candidates  int                `json:"candidates"`
	Accepted    int                `json:"accepted"`
	Requests    int                `json:"requests"`
	LimitsHit   []string           `json:"limitsHit"`
	ElapsedMs   int64              `json:"elapsedMs"`
}

func newPluginBatchReport(file string) pluginBatchReport {
	return pluginBatchReport{
		Batch: pluginBatchInfo{File: file}, Tracks: []pluginBatchTrack{},
		Logs: []string{}, HostLog: []string{}, Errors: []pluginToolIssue{}, Warnings: []pluginToolIssue{},
	}
}

// pluginBatchEntry 是曲目文件里的一首。
type pluginBatchEntry struct {
	line  int
	track pluginTestTrack
}

// pluginBatchTrackProblem:曲目文件里这一首哪里写得不对;没问题是空串。
func pluginBatchTrackProblem(track pluginTestTrack) string {
	switch {
	case strings.TrimSpace(track.Title) == "":
		return "title is required"
	case track.DurationSecs < 0:
		return "durationSecs must not be negative"
	case track.ISRC != "" && normalizeISRC(track.ISRC) == "":
		return "isrc is not a valid ISRC"
	}
	for _, ids := range []struct {
		field string
		given map[string]string
		known []string
	}{{"externalIds", track.ExternalIDs, pluginExternalIDKeys}, {"peerIds", track.PeerIDs, pluginPeerIDKeys}} {
		for _, key := range slices.Sorted(maps.Keys(ids.given)) {
			if !slices.Contains(ids.known, key) {
				return fmt.Sprintf("unknown %s key %q (known: %s)", ids.field, key, strings.Join(ids.known, ", "))
			}
			if ids.given[key] == "" {
				return fmt.Sprintf("%s.%s is empty", ids.field, key)
			}
			if !playerTrackIDShapeOK(key, ids.given[key]) {
				return fmt.Sprintf("%s.%s does not have the shape of a %s ID", ids.field, key, key)
			}
		}
	}
	return ""
}

// readPluginTestBatch 读曲目文件。有问题时返回该报的那条错误。
func readPluginTestBatch(path string) ([]pluginBatchEntry, *pluginToolIssue) {
	fail := func(code, detail string) ([]pluginBatchEntry, *pluginToolIssue) {
		return nil, &pluginToolIssue{Stage: pluginToolStageBatch, Code: code, Detail: detail, tool: true}
	}
	raw, err := readPluginFile(path, pluginTestBatchMaxBytes)
	if errors.Is(err, errPluginFileTooLarge) {
		return fail(pluginBatchTooLarge, fmt.Sprintf("the batch file is larger than %d bytes", pluginTestBatchMaxBytes))
	}
	if err != nil {
		return fail(pluginBatchUnreadable, err.Error())
	}
	var entries []pluginBatchEntry
	for i, line := range strings.Split(string(raw), "\n") {
		if line = strings.TrimSpace(line); line == "" {
			continue
		}
		var track pluginTestTrack
		dec := json.NewDecoder(strings.NewReader(line))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&track); err != nil {
			return fail(pluginBatchBadLine, fmt.Sprintf("line %d: %v", i+1, err))
		}
		if _, err := dec.Token(); err != io.EOF {
			return fail(pluginBatchBadLine, fmt.Sprintf("line %d: more than one JSON value", i+1))
		}
		if problem := pluginBatchTrackProblem(track); problem != "" {
			return fail(pluginBatchBadLine, fmt.Sprintf("line %d: %s", i+1, problem))
		}
		if len(track.ExternalIDs) == 0 {
			track.ExternalIDs = nil
		}
		if len(track.PeerIDs) == 0 {
			track.PeerIDs = nil
		}
		if len(entries) == pluginTestBatchMaxTracks {
			return fail(pluginBatchTooMany, fmt.Sprintf("the batch file has more than %d tracks", pluginTestBatchMaxTracks))
		}
		entries = append(entries, pluginBatchEntry{line: i + 1, track: track})
	}
	if len(entries) == 0 {
		return fail(pluginBatchEmpty, "the batch file has no tracks")
	}
	return entries, nil
}

// pluginBatchTally 一首一首地攒统计。
type pluginBatchTally struct {
	summary pluginBatchSummary
	elapsed time.Duration
}

func newPluginBatchTally() *pluginBatchTally {
	return &pluginBatchTally{summary: pluginBatchSummary{
		Outcomes: map[string]int{}, LimitsHit: map[string]int{}, Gate: pluginBatchGate{Rejected: map[string]int{}},
	}}
}

// add 记一首,返回它在输出里的那一行。
func (t *pluginBatchTally) add(entry pluginBatchEntry, asked pluginTestAsked) pluginBatchTrack {
	outcome := asked.outcome
	searches, picked := pluginTestSearchesOf(asked)
	requests, limits := pluginTestRequestsOf(asked.fetches)
	row := pluginBatchTrack{
		Line: entry.line, Track: entry.track, Status: outcome.Status, Corrected: outcome.Corrected, SideFailure: outcome.SideFailure,
		Picked: picked, Searches: len(searches), Requests: len(requests), LimitsHit: limits, ElapsedMs: asked.elapsed.Milliseconds(),
	}
	s := &t.summary
	for _, search := range searches {
		row.Candidates += search.ItemCount
		row.Accepted += search.Accepted
		for _, item := range search.Items {
			if !item.Accepted {
				s.Gate.Rejected[item.Reason]++
			}
		}
	}
	s.Outcomes[outcome.Status]++
	if outcome.Status == taskFound {
		lyrics := pluginTestLyricsOf(asked.result)
		row.Synced, row.Word, row.Plain, row.Translation = lyrics.Synced, lyrics.Word, lyrics.Plain, lyrics.Translation
		s.Found++
		for _, kind := range []struct {
			has   bool
			count *int
		}{{row.Synced, &s.Synced}, {row.Word, &s.Word}, {row.Plain, &s.Plain}, {row.Translation, &s.Translation}} {
			if kind.has {
				*kind.count++
			}
		}
	}
	if outcome.Corrected {
		s.Corrected++
	}
	s.Gate.Candidates += row.Candidates
	s.Gate.Accepted += row.Accepted
	if row.Candidates > 0 {
		s.Gate.TracksWithCandidates++
		if row.Accepted == 0 {
			s.Gate.TracksNoneAccepted++
		}
	}
	s.Searches += row.Searches
	s.Requests += row.Requests
	for _, request := range requests {
		if request.Error != nil {
			s.RequestsFailed++
		}
	}
	for _, limit := range limits {
		s.LimitsHit[limit]++
	}
	t.elapsed += asked.elapsed
	return row
}

// done 交出统计。asked 是问过的首数(不为 0),launches 是 plugin-host 拉起过几次。
func (t *pluginBatchTally) done(asked, launches int) *pluginBatchSummary {
	s := t.summary
	perTrack := func(total int) float64 { return math.Round(float64(total)/float64(asked)*100) / 100 }
	s.FoundRate = math.Round(float64(s.Found)/float64(asked)*10000) / 10000
	s.SearchesPerTrack, s.RequestsPerTrack = perTrack(s.Searches), perTrack(s.Requests)
	s.HostLaunches = launches
	s.ElapsedMs = t.elapsed.Milliseconds()
	s.ElapsedMsPerTrack = s.ElapsedMs / int64(asked)
	return &s
}

// pluginBatchStopAfter:问完一首之后,该不该就此停下。该停时返回原因(AfterLine 由调用方填)。结论是被限流的那一首不用
// 另看:适配器下这个结论时已经让来源进了冷却。
func pluginBatchStopAfter(run *pluginTestRun) *pluginBatchStop {
	if left, cooling := sharedLyricSourceBreaker().coolingDown(run.source); cooling {
		return &pluginBatchStop{Reason: pluginBatchStopCooldown, RemainingMs: left.Milliseconds()}
	}
	if state := run.host.supervisor.state(); !state.RetryAt.IsZero() {
		return &pluginBatchStop{Reason: pluginBatchStopHostBackoff, RemainingMs: time.Until(state.RetryAt).Milliseconds(), Detail: state.LastEnd.Reason}
	}
	return nil
}

// pluginTestBatch 拿 file 里的每一首把 arg 指的插件问一遍,返回报告和退出码。progress 不为 nil 时每问完一首调一次。
func pluginTestBatch(env pluginToolEnv, arg, file string, progress func(asked, total int, row pluginBatchTrack)) (pluginBatchReport, int) {
	report := newPluginBatchReport(file)
	fail := func(issue pluginToolIssue) (pluginBatchReport, int) {
		report.Errors = append(report.Errors, issue)
		return report, pluginToolExit(report.Errors)
	}
	entries, issue := readPluginTestBatch(file)
	if issue != nil {
		return fail(*issue)
	}
	report.Batch.Tracks = len(entries)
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
	tally := newPluginBatchTally()
	for _, entry := range entries {
		asked := pluginTestAsk(run, entry.track)
		asked.attempts, asked.fetches, asked.matches = run.rec.take()
		run.host.settle()
		row := tally.add(entry, asked)
		report.Tracks = append(report.Tracks, row)
		if progress != nil {
			progress(len(report.Tracks), len(entries), row)
		}
		if stop := pluginBatchStopAfter(run); stop != nil && len(report.Tracks) < len(entries) {
			stop.AfterLine = entry.line
			report.Batch.Stopped = stop
			break
		}
	}
	run.close()

	report.OK = true
	report.Batch.Asked = len(report.Tracks)
	report.Summary = tally.done(len(report.Tracks), int(run.launches.Load()))
	report.Logs, report.HostLog = run.rec.logTail(), pluginTestTail(run.host.log())
	return report, pluginToolExitOK
}
