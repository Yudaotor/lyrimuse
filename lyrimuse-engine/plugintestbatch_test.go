package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// plugin-test --batch 的用例。用 plugintool_test.go 的那套假进程夹具;最后一条起真的 plugin-host、打本机的假上游。

// writeBatch 把几行写成曲目文件,返回路径。
func writeBatch(t *testing.T, dir string, lines ...string) string {
	t.Helper()
	path := filepath.Join(dir, "tracks.jsonl")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")), 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

func batchLine(title string) string {
	return `{"title":` + strconv.Quote(title) + `,"artist":"Lyrimuse Test Band"}`
}

// batchCatalog:按搜的歌名交条目的假 plugin-host,歌词按条目的 id 找。
func batchCatalog() *toolSearchScript {
	band := func(id, title string, extra map[string]any) map[string]any {
		return toolItem(id, title, "Lyrimuse Test Band", extra)
	}
	catalog := map[string][]any{
		"Paper Lanterns": {
			toolItem("other", "Paper Lanterns", "Someone Else", nil),
			band("p1", "Paper Lanterns", map[string]any{"lyrics": map[string]any{"lines": toolLRC, "translation": map[string]any{"lang": "zh-Hans", "lrc": toolLRC}}}),
		},
		"Wrong Singer": {toolItem("w1", "Wrong Singer", "Someone Else", nil), band("w2", "Wrong Singer (Live)", nil)},
		"Plain Words":  {band("pl", "Plain Words", nil)},
		"No Words":     {band("in", "No Words", nil)},
		"Word By Word": {band("wd", "Word By Word", nil)},
	}
	return &toolSearchScript{
		items: func(search map[string]any) []any {
			title, _ := search["title"].(string)
			if items := catalog[title]; items != nil {
				return items
			}
			return []any{}
		},
		lyrics: map[string]any{
			"pl": map[string]any{"plain": "Plain words\nonly"},
			"in": map[string]any{"instrumental": true},
			"wd": map[string]any{"words": map[string]any{"format": "timeline", "lines": []any{
				map[string]any{"start": 1000, "end": 2000, "text": "Word", "words": []any{map[string]any{"start": 1000, "end": 2000, "text": "Word"}}},
				map[string]any{"start": 2000, "end": 3000, "text": "by"}, map[string]any{"start": 3000, "end": 4000, "text": "word"}}}},
		},
	}
}

// 一批问完:汇总里的找到率、各种结论、过闸情况、每首平均的搜索和请求数,每首一行;全程一个 plugin-host,问完收掉、
// 撤掉登记;曲目编号只交给写了它的那一首。
func TestPluginTestBatchSummarizesTheWholeBatch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := batchCatalog()
		f := newToolFixture(t, script.script())
		path := f.write(pluginFixture{id: "org.example.batch", manifest: map[string]any{"requery": "self", "externalIds": []any{"spotify"}}})
		file := writeBatch(t, f.root,
			`{"title":"Paper Lanterns","artist":"Lyrimuse Test Band","album":"Fixtures","durationSecs":215}`,
			"",
			batchLine("Quiet Song")+"\r",
			batchLine("Wrong Singer"),
			batchLine("Plain Words"),
			batchLine("No Words"),
			"   ",
			`{"title":"Word By Word","artist":"Lyrimuse Test Band","externalIds":{"spotify":"4uLU6hMCjMI75M1A2tKUQC"}}`,
			"")
		var progress []string
		started := time.Now()
		report, code := pluginTestBatch(f.env, path, file, func(asked, total int, row pluginBatchTrack) {
			progress = append(progress, strconv.Itoa(asked)+"/"+strconv.Itoa(total)+" "+row.Track.Title)
		})
		if took := time.Since(started); took >= pluginToolEndWait {
			t.Errorf("进程好好的时候一首接一首问,中间不等:用了 %v", took)
		}
		synctest.Wait()
		if code != pluginToolExitOK || !report.OK || len(report.Errors) != 0 || report.Summary == nil {
			t.Fatalf("该问完:%d %s", code, toolIssueCodes(report.Errors))
		}
		if !reflect.DeepEqual(report.Batch, pluginBatchInfo{File: file, Tracks: 6, Asked: 6}) {
			t.Errorf("这一批 %+v", report.Batch)
		}
		if !slices.Equal(progress, []string{"1/6 Paper Lanterns", "2/6 Quiet Song", "3/6 Wrong Singer", "4/6 Plain Words", "5/6 No Words", "6/6 Word By Word"}) {
			t.Errorf("进度 %v", progress)
		}
		type row struct {
			line                             int
			title, status, picked            string
			corrected                        bool
			synced, word, plain, translation bool
			searches, candidates, accepted   int
		}
		var rows []row
		for _, r := range report.Tracks {
			got := row{line: r.Line, title: r.Track.Title, status: r.Status, corrected: r.Corrected, synced: r.Synced, word: r.Word, plain: r.Plain,
				translation: r.Translation, searches: r.Searches, candidates: r.Candidates, accepted: r.Accepted}
			if r.Picked != nil {
				got.picked = r.Picked.ID
			}
			if r.Requests != 0 || len(r.LimitsHit) != 0 || r.LimitsHit == nil {
				t.Errorf("%s 没发请求:%+v", r.Track.Title, r)
			}
			rows = append(rows, got)
		}
		// 条目都没过闸的那一首是什么结论,以单独问它一遍为准。
		alone, _ := pluginTest(f.env, path, pluginTestTrack{Title: "Wrong Singer", Artist: "Lyrimuse Test Band"})
		if alone.Outcome == nil || alone.Outcome.Status == taskFound {
			t.Fatalf("单独问那一首:%+v", alone.Outcome)
		}
		want := []row{
			{line: 1, title: "Paper Lanterns", status: taskFound, picked: "p1", synced: true, translation: true, searches: 1, candidates: 2, accepted: 1},
			{line: 3, title: "Quiet Song", status: taskSkipped, corrected: true, searches: 1},
			{line: 4, title: "Wrong Singer", status: alone.Outcome.Status, corrected: alone.Outcome.Corrected, searches: 1, candidates: 2},
			{line: 5, title: "Plain Words", status: taskFound, picked: "pl", plain: true, searches: 1, candidates: 1, accepted: 1},
			{line: 6, title: "No Words", status: taskInstrumental, picked: "in", searches: 1, candidates: 1, accepted: 1},
			{line: 8, title: "Word By Word", status: taskFound, picked: "wd", synced: true, word: true, searches: 1, candidates: 1, accepted: 1},
		}
		if !reflect.DeepEqual(rows, want) {
			t.Errorf("各首\n%+v\n期望\n%+v", rows, want)
		}
		if first := report.Tracks[0].Track; first.Album != "Fixtures" || first.DurationSecs != 215 || report.Tracks[5].Track.ExternalIDs["spotify"] != "4uLU6hMCjMI75M1A2tKUQC" {
			t.Errorf("曲目照文件里写的:%+v", report.Tracks)
		}
		outcomes := map[string]int{taskFound: 3, taskInstrumental: 1}
		outcomes[taskSkipped]++
		outcomes[alone.Outcome.Status]++
		corrected := 1
		if alone.Outcome.Corrected {
			corrected++
		}
		s := *report.Summary
		wantSummary := pluginBatchSummary{
			Found: 3, FoundRate: 0.5, Synced: 2, Word: 1, Plain: 1, Translation: 1, Outcomes: outcomes, Corrected: corrected,
			Gate: pluginBatchGate{Candidates: 7, Accepted: 4, Rejected: map[string]int{gateReasonArtist: 2, gateReasonVersion: 1},
				TracksWithCandidates: 5, TracksNoneAccepted: 1},
			Searches: 6, SearchesPerTrack: 1, LimitsHit: map[string]int{}, HostLaunches: 1,
			ElapsedMs: s.ElapsedMs, ElapsedMsPerTrack: s.ElapsedMs / 6,
		}
		if !reflect.DeepEqual(s, wantSummary) {
			t.Errorf("汇总\n%+v\n期望\n%+v", s, wantSummary)
		}
		if report.Plugin == nil || report.Plugin.ID != "org.example.batch" || report.Plugin.Installed {
			t.Errorf("插件 %+v", report.Plugin)
		}
		// 批量问的那六首之后才是上面单独问的那一遍:一批只拉一个进程,问完收掉。
		if f.hosts.launched() != 2 || !f.allExited() || len(registeredPlugins()) != 0 || f.registers.Load() != 4 {
			t.Errorf("拉了 %d 个进程、换了 %d 次登记表,现在登记着 %v", f.hosts.launched(), f.registers.Load(), registeredPlugins())
		}
		var ids []string
		for _, call := range script.calls {
			if call["method"] != "lyrics/search" {
				continue
			}
			query, _ := call["params"].(map[string]any)["query"].(map[string]any)
			ids = append(ids, string(mustJSON(query["externalIds"])))
		}
		if !slices.Equal(ids, []string{"null", "null", "null", "null", "null", `{"spotify":"4uLU6hMCjMI75M1A2tKUQC"}`, "null"}) {
			t.Errorf("曲目编号只交给写了它的那一首:%v", ids)
		}
		for path, keys := range map[string]string{
			"":             "batch,errors,hostLog,logs,ok,plugin,summary,tracks,warnings",
			"batch":        "asked,file,tracks",
			"summary":      "corrected,elapsedMs,elapsedMsPerTrack,found,foundRate,gate,hostLaunches,limitsHit,outcomes,plain,requests,requestsFailed,requestsPerTrack,searches,searchesPerTrack,synced,translation,word",
			"summary/gate": "accepted,candidates,rejected,tracksNoneAccepted,tracksWithCandidates",
			"tracks/0":     "accepted,candidates,corrected,elapsedMs,limitsHit,line,picked,plain,requests,searches,status,synced,track,translation,word",
			"tracks/1":     "accepted,candidates,corrected,elapsedMs,limitsHit,line,plain,requests,searches,status,synced,track,translation,word",
		} {
			var steps []string
			if path != "" {
				steps = strings.Split(path, "/")
			}
			if got := jsonKeys(t, report, steps...); got != keys {
				t.Errorf("输出里 %q 的字段是 %s,期望 %s", path, got, keys)
			}
		}
	})
}

// 引擎换写法重搜的每一次都算进搜索数和过闸的条目数;每首平均照问过的首数算。
func TestPluginTestBatchCountsEveryResearch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := &toolSearchScript{items: func(map[string]any) []any {
			return []any{toolItem("x", "Paper Lanterns", "Someone Else", nil)}
		}}
		f := newToolFixture(t, script.script())
		path := f.write(pluginFixture{id: "org.example.research"})
		line := string(mustJSON(toolTrack))
		report, code := pluginTestBatch(f.env, path, writeBatch(t, f.root, line, line), nil)
		searched := len(script.searches())
		if code != pluginToolExitOK || searched < 4 || searched%2 != 0 {
			t.Fatalf("两首各该搜几次:%d %d", code, searched)
		}
		s := report.Summary
		if s.Searches != searched || s.SearchesPerTrack != float64(searched)/2 || s.Gate.Candidates != searched || s.Gate.Accepted != 0 ||
			!reflect.DeepEqual(s.Gate.Rejected, map[string]int{gateReasonArtist: searched}) || s.Gate.TracksWithCandidates != 2 || s.Gate.TracksNoneAccepted != 2 ||
			report.Tracks[0].Searches != searched/2 || report.Tracks[1].Candidates != searched/2 || s.Found != 0 || s.FoundRate != 0 {
			t.Errorf("汇总 %s", mustJSONString(s))
		}
	})
	// 被限流、对方只让等一下:等完整个重来的那一次也算,两次搜索各有一条过闸。
	synctest.Test(t, func(t *testing.T) {
		fetches := 0
		f := newToolFixture(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			if request["method"] == "lyrics/search" {
				p.reply(request, map[string]any{"items": []any{toolItem("a", "Paper Lanterns", "Lyrimuse Test Band", nil), toolItem("b", "Paper Lanterns", "Someone Else", nil)}})
				return
			}
			if fetches++; fetches == 1 {
				p.fail(request, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 1})
				return
			}
			p.reply(request, map[string]any{"lyrics": map[string]any{"lines": toolLRC}})
		}})
		path := f.write(pluginFixture{id: "org.example.waited"})
		report, _ := pluginTestBatch(f.env, path, writeBatch(t, f.root, string(mustJSON(toolTrack))), nil)
		row := report.Tracks[0]
		if row.Status != taskFound || row.Searches != 2 || row.Candidates != 4 || row.Accepted != 2 || report.Summary.Gate.Accepted != 2 ||
			!reflect.DeepEqual(report.Summary.Gate.Rejected, map[string]int{gateReasonArtist: 2}) || row.ElapsedMs < 1000 || report.Batch.Stopped != nil {
			t.Errorf("等完重来 %s", mustJSONString(report))
		}
	})
}

// 统计里的比率:找到率留四位小数,每首平均留两位,平均用时取整。
func TestPluginBatchTallyRates(t *testing.T) {
	tally := newPluginBatchTally()
	for i, status := range []string{taskFound, taskNotFound, taskNotFound} {
		asked := pluginTestAsked{outcome: TaskOutcome{Status: status, Corrected: i == 1}, elapsed: 100 * time.Millisecond}
		asked.attempts = make([]twoStageAttemptTrace, i+2)
		asked.fetches = []pluginFetchTrace{{Fault: &pluginWireError{Code: rpcThrottled, Data: map[string]any{"reason": "cooldown"}}}, {Status: 200}}[:i]
		row := tally.add(pluginBatchEntry{line: i + 1, track: pluginTestTrack{Title: "t"}}, asked)
		if row.Line != i+1 || row.Searches != i+2 || row.Requests != i || row.ElapsedMs != 100 || row.Status != status {
			t.Errorf("第 %d 首的那一行 %+v", i+1, row)
		}
	}
	s := tally.done(3, 2)
	if s.Found != 1 || s.FoundRate != 0.3333 || s.Searches != 9 || s.SearchesPerTrack != 3 || s.Requests != 3 || s.RequestsPerTrack != 1 || s.RequestsFailed != 2 ||
		!reflect.DeepEqual(s.LimitsHit, map[string]int{"cooldown": 2}) || s.HostLaunches != 2 || s.ElapsedMs != 300 || s.ElapsedMsPerTrack != 100 ||
		s.Corrected != 1 || !reflect.DeepEqual(s.Outcomes, map[string]int{taskFound: 1, taskNotFound: 2}) {
		t.Errorf("汇总 %s", mustJSONString(s))
	}
	if again := tally.done(7, 1); again.FoundRate != 0.1429 || again.SearchesPerTrack != 1.29 || again.ElapsedMsPerTrack != 42 {
		t.Errorf("七首时 %s", mustJSONString(again))
	}
}

// 再问下去没有意义时就此停下:来源进了冷却(脚本报被限流时适配器也让它进冷却)、plugin-host 连着异常结束进了退避。
// 停在哪一行、为什么记在 batch.stopped 里,后面的不问;统计只算问过的。最后一首之后才碰上的不算「没问完」。
func TestPluginTestBatchStopsWhenAskingOnIsPointless(t *testing.T) {
	titled := func(request map[string]any) string {
		params, _ := request["params"].(map[string]any)
		query, _ := params["query"].(map[string]any)
		title, _ := query["title"].(string)
		return title
	}
	t.Run("脚本报被对方限流", func(t *testing.T) {
		synctest.Test(t, func(t *testing.T) {
			script := batchCatalog()
			wired := script.script()
			answer := wired.call
			wired.call = func(p *rpcPeer, request map[string]any) {
				if titled(request) == "Limited" {
					p.fail(request, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 600})
					return
				}
				answer(p, request)
			}
			f := newToolFixture(t, wired)
			path := f.write(pluginFixture{id: "org.example.limited", manifest: map[string]any{"requery": "self"}})
			file := writeBatch(t, f.root, batchLine("Plain Words"), "", batchLine("Limited"), batchLine("No Words"))
			report, code := pluginTestBatch(f.env, path, file, nil)
			if code != pluginToolExitOK || !report.OK || report.Batch.Tracks != 3 || report.Batch.Asked != 2 || len(report.Tracks) != 2 {
				t.Fatalf("问了两首就停:%d %s", code, mustJSONString(report.Batch))
			}
			stop := report.Batch.Stopped
			if stop == nil || stop.Reason != pluginBatchStopCooldown || stop.AfterLine != 3 || stop.RemainingMs != 600_000 || stop.Detail != "" {
				t.Errorf("停下的原因 %+v", stop)
			}
			if got := script.searches(); len(got) != 1 {
				t.Errorf("停下之后不再问(限流那一次不经目录):%v", got)
			}
			if s := report.Summary; s.Found != 1 || s.FoundRate != 0.5 || !reflect.DeepEqual(s.Outcomes, map[string]int{taskFound: 1, taskRateLimited: 1}) {
				t.Errorf("统计只算问过的两首:%s", mustJSONString(s))
			}
			if jsonKeys(t, report, "batch") != "asked,file,stopped,tracks" || jsonKeys(t, report, "batch", "stopped") != "afterLine,reason,remainingMs" {
				t.Errorf("输出里 batch 的字段:%s", mustJSONString(report.Batch))
			}
		})
	})
	t.Run("来源进了冷却", func(t *testing.T) {
		synctest.Test(t, func(t *testing.T) {
			script := batchCatalog()
			script.during = func(_ *rpcPeer, request map[string]any) {
				if titled(request) == "Quiet Song" {
					sharedLyricSourceBreaker().coolSource("plugin:org.example.cooling", 5*time.Minute)
				}
			}
			f := newToolFixture(t, script.script())
			path := f.write(pluginFixture{id: "org.example.cooling", manifest: map[string]any{"requery": "self"}})
			file := writeBatch(t, f.root, batchLine("Plain Words"), batchLine("Quiet Song"), batchLine("No Words"), batchLine("Word By Word"))
			report, code := pluginTestBatch(f.env, path, file, nil)
			stop := report.Batch.Stopped
			if code != pluginToolExitOK || report.Batch.Asked != 2 || stop == nil || stop.Reason != pluginBatchStopCooldown || stop.AfterLine != 2 ||
				stop.RemainingMs <= 0 || stop.RemainingMs > 300_000 {
				t.Fatalf("进了冷却就停:%d %s", code, mustJSONString(report.Batch))
			}
			// 最后一首之后才进冷却:这一批问完了。
			f = newToolFixture(t, script.script())
			path = f.write(pluginFixture{id: "org.example.cooling", manifest: map[string]any{"requery": "self"}})
			report, _ = pluginTestBatch(f.env, path, writeBatch(t, f.root, batchLine("Plain Words"), batchLine("Quiet Song")), nil)
			if report.Batch.Asked != 2 || report.Batch.Stopped != nil {
				t.Errorf("最后一首之后才进冷却不算没问完:%s", mustJSONString(report.Batch))
			}
		})
	})
	t.Run("plugin-host 连着异常结束", func(t *testing.T) {
		synctest.Test(t, func(t *testing.T) {
			var f *toolFixture
			f = newToolFixture(t, sourceScript{call: func(p *rpcPeer, _ map[string]any) {
				f.hosts.handleOf(p).die(pluginHostExitMemory)
			}})
			// 进程死了之后隔一秒才读得到它的退出状态:监管要到那时才记得上这次结束。问下一首之前得等它记完,不然该不该
			// 再拉、要不要停下都是拿旧账判的。
			launch := f.env.launch
			f.env.launch = func(path string, stderrLine func(string)) (pluginHostHandle, error) {
				h, err := launch(path, stderrLine)
				if err != nil {
					return nil, err
				}
				return slowExitHandle{h}, nil
			}
			path := f.write(pluginFixture{id: "org.example.dying", manifest: map[string]any{"requery": "self"}})
			file := writeBatch(t, f.root, batchLine("a"), batchLine("b"), batchLine("c"), batchLine("d"))
			started := time.Now()
			report, code := pluginTestBatch(f.env, path, file, nil)
			// 监管一记完就接着问,不等满时限:两次结束各隔一秒才记得上。
			if took := time.Since(started); took < 2*time.Second || took >= pluginToolEndWait {
				t.Errorf("等监管记完用了 %v", took)
			}
			stop := report.Batch.Stopped
			// 头一次异常结束不退避、下一首再拉;第二次起退避,这一批就此停下。
			if code != pluginToolExitOK || report.Batch.Asked != 2 || stop == nil || stop.Reason != pluginBatchStopHostBackoff || stop.AfterLine != 2 ||
				stop.Detail != pluginHostEndMemoryExceeded || stop.RemainingMs <= 0 || stop.RemainingMs > pluginHostBackoffMax.Milliseconds() {
				t.Fatalf("进了退避就停:%d %s", code, mustJSONString(report.Batch))
			}
			if report.Summary.HostLaunches != 2 || f.hosts.launched() != 2 || !f.allExited() || report.Summary.Found != 0 || len(report.Summary.Outcomes) != 1 {
				t.Errorf("拉过两次:%s", mustJSONString(report.Summary))
			}
			if len(report.HostLog) == 0 || !strings.Contains(strings.Join(report.HostLog, "\n"), pluginHostEndMemoryExceeded) {
				t.Errorf("进程日志里该有死因:%v", report.HostLog)
			}
		})
	})
}

// slowExitHandle:进程结束之后隔一秒才读得到退出状态的假进程。
type slowExitHandle struct{ pluginHostHandle }

func (h slowExitHandle) Exit() pluginHostExit {
	time.Sleep(time.Second)
	return h.pluginHostHandle.Exit()
}

// 曲目文件有问题:整批不跑,是工具这一头没跑成(2);不读插件、不找 plugin-host。写错的行报出行号。
func TestPluginTestBatchFileProblems(t *testing.T) {
	f := newToolFixture(t, sourceScript{})
	plugin := f.write(pluginFixture{id: "org.example.batchfile"})
	many := strings.Repeat(`{"title":"a"}`+"\n", pluginTestBatchMaxTracks)
	for name, c := range map[string]struct {
		content *string
		want    string
		detail  string
	}{
		"没有这个文件":      {nil, "2 batch:unreadable", ""},
		"空文件":         {new(""), "2 batch:empty", ""},
		"只有空行":        {new(" \n\r\n\n"), "2 batch:empty", ""},
		"不是 JSON":     {new(`{"title":"a"}` + "\n\n" + `title: b`), "2 batch:bad_line", "line 3: "},
		"认不得的字段":      {new(`{"title":"a","duration":215}`), "2 batch:bad_line", `line 1: json: unknown field "duration"`},
		"歌名是空的":       {new(`{"title":"a"}` + "\n" + `{"title":"  ","artist":"b"}`), "2 batch:bad_line", "line 2: title is required"},
		"null":        {new(`null`), "2 batch:bad_line", "line 1: title is required"},
		"数组":          {new(`["a"]`), "2 batch:bad_line", "line 1: "},
		"时长是负的":       {new(`{"title":"a","durationSecs":-1}`), "2 batch:bad_line", "line 1: durationSecs must not be negative"},
		"ISRC 不合规":    {new(`{"title":"a","isrc":"ZZZZZ9999999"}`), "2 batch:bad_line", "line 1: isrc is not a valid ISRC"},
		"认不得的曲目编号键":   {new(`{"title":"a","externalIds":{"tidal":"1"}}`), "2 batch:bad_line", `line 1: unknown externalIds key "tidal"`},
		"曲目编号是空的":     {new(`{"title":"a","externalIds":{"spotify":""}}`), "2 batch:bad_line", "line 1: externalIds.spotify is empty"},
		"曲目编号形状不对":    {new(`{"title":"a","externalIds":{"spotify":"4uLU"}}`), "2 batch:bad_line", "line 1: externalIds.spotify does not have the shape of a spotify ID"},
		"别的来源的编号形状不对": {new(`{"title":"a","peerIds":{"netease":"abc"}}`), "2 batch:bad_line", "line 1: peerIds.netease does not have the shape of a netease ID"},
		"一行两个值":       {new(`{"title":"a"} {"title":"b"}`), "2 batch:bad_line", "line 1: more than one JSON value"},
		"多了一首":        {new(many + `{"title":"a"}`), "2 batch:too_many", ""},
		"文件太大":        {new(strings.Repeat(" ", pluginTestBatchMaxBytes+1)), "2 batch:too_large", ""},
		"正好到首数上限":     {new(many), "", ""},
		"正好到字节数上限":    {new(`{"title":"a"}` + strings.Repeat(" ", pluginTestBatchMaxBytes-len(`{"title":"a"}`))), "", ""},
		"曲目编号写了个空对象":  {new(`{"title":"a","externalIds":{}}`), "", ""},
	} {
		path := filepath.Join(t.TempDir(), "tracks.jsonl")
		if c.content != nil {
			if err := os.WriteFile(path, []byte(*c.content), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		if c.want == "" {
			entries, issue := readPluginTestBatch(path)
			if issue != nil || len(entries) == 0 || entries[0].track.ExternalIDs != nil {
				t.Errorf("%s:该读得出来:%+v", name, issue)
			}
			continue
		}
		report, code := pluginTestBatch(f.env, plugin, path, nil)
		if got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors); got != c.want || !strings.HasPrefix(report.Errors[0].Detail, c.detail) {
			t.Errorf("%s:%q(%s),期望 %q(%s…)", name, got, report.Errors[0].Detail, c.want, c.detail)
		}
		if report.OK || report.Plugin != nil || report.Summary != nil || report.Batch.File != path || report.Batch.Asked != 0 || len(report.Tracks) != 0 {
			t.Errorf("%s:没跑起来 %s", name, mustJSONString(report))
		}
	}
	if report, code := pluginTestBatch(f.env, plugin, t.TempDir(), nil); code != pluginToolExitToolError || toolIssueCodes(report.Errors) != "batch:unreadable" {
		t.Errorf("给的是目录:%d %s", code, toolIssueCodes(report.Errors))
	}
	if f.hostAsked.Load() != 0 || f.registers.Load() != 0 || f.hosts.launched() != 0 {
		t.Errorf("曲目文件有问题时不读插件、不找 plugin-host:%d %d %d", f.hostAsked.Load(), f.registers.Load(), f.hosts.launched())
	}
	entries, issue := readPluginTestBatch(writeBatch(t, f.root, "", batchLine("a")+"\r", "\t", `{"title":"b","durationSecs":1.5,"album":"c","externalIds":{"qqMusic":"002bbbbCCCCddd"}}`))
	want := []pluginBatchEntry{
		{line: 2, track: pluginTestTrack{Title: "a", Artist: "Lyrimuse Test Band"}},
		{line: 4, track: pluginTestTrack{Title: "b", Album: "c", DurationSecs: 1.5, ExternalIDs: map[string]string{"qqMusic": "002bbbbCCCCddd"}}},
	}
	if issue != nil || !reflect.DeepEqual(entries, want) {
		t.Errorf("读出来的 %+v %+v", entries, issue)
	}
}

// 跑不起来的几种跟单首一样判:清单不合规、脚本加载不了是插件的问题(1),找不到 plugin-host 是工具出错(2);一首都没问。
// 曲目文件先看:它有问题时不管插件怎么样。
func TestPluginTestBatchFailuresBeforeTheFlow(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newToolFixture(t, sourceScript{load: func(p *rpcPeer, request map[string]any) {
			p.fail(request, rpcPluginError, map[string]any{"code": "SYNTAX_ERROR"})
		}})
		f.stderr = "fixture host says boom"
		file := writeBatch(t, f.root, batchLine("a"), batchLine("b"))
		good := f.write(pluginFixture{id: "org.example.unloadable"})
		report, code := pluginTestBatch(f.env, good, file, nil)
		synctest.Wait()
		if !slices.Contains(report.HostLog, "lyrics: plugin:org.example.unloadable host stderr: fixture host says boom") {
			t.Errorf("跑不起来时带上进程日志:%v", report.HostLog)
		}
		if got := strconv.Itoa(code) + " " + toolIssueCodes(report.Errors); got != "1 load:SYNTAX_ERROR" || report.OK || report.Summary != nil || report.Plugin == nil ||
			report.Batch.Tracks != 2 || report.Batch.Asked != 0 || !f.allExited() || len(registeredPlugins()) != 0 {
			t.Errorf("脚本加载不了:%q %s", got, mustJSONString(report.Batch))
		}
		bad := f.write(pluginFixture{id: "org.example.bad", manifest: map[string]any{"hosts": []any{"http://localhost"}}})
		if report, code := pluginTestBatch(f.env, bad, file, nil); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "1 manifest:hosts_private_port@hosts[0]" || report.Plugin != nil {
			t.Errorf("清单不合规:%d %s", code, toolIssueCodes(report.Errors))
		}
		if report, code := pluginTestBatch(f.env, bad, filepath.Join(f.root, "missing.jsonl"), nil); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "2 batch:unreadable" {
			t.Errorf("曲目文件先看:%d %s", code, toolIssueCodes(report.Errors))
		}
		f.hostErr = os.ErrNotExist
		if report, code := pluginTestBatch(f.env, good, file, nil); strconv.Itoa(code)+" "+toolIssueCodes(report.Errors) != "2 host:host_unavailable" || report.Plugin == nil {
			t.Errorf("找不到 plugin-host:%d %s", code, toolIssueCodes(report.Errors))
		}
	})
}

// 给已装的插件 id:整批共用它目录里的 storage.json,问完落盘一次。
func TestPluginTestBatchOfAnInstalledPlugin(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		script := &toolSearchScript{items: func(map[string]any) []any { return []any{} }}
		script.during = func(p *rpcPeer, request map[string]any) {
			call := rpcCallID(request)
			got := p.ask("host/storage.get", map[string]any{"call": call, "key": "visits"})
			visits := 0.0
			if result, _ := got["result"].(map[string]any); result["found"] == true {
				visits = result["value"].(float64)
			}
			p.ask("host/storage.set", map[string]any{"call": call, "key": "visits", "value": visits + 1})
		}
		f := newToolFixture(t, script.script())
		const id = "org.example.batchinstalled"
		pluginFixture{id: id, manifest: map[string]any{"requery": "self"}}.install(t, f.env.pluginsDir, "")
		featuresRef().LyricPlugins = lyricPluginSettings{}
		report, code := pluginTestBatch(f.env, id, writeBatch(t, f.root, batchLine("a"), batchLine("b"), batchLine("c")), nil)
		if code != pluginToolExitOK || !report.Plugin.Installed || report.Batch.Asked != 3 || f.hosts.launched() != 1 {
			t.Fatalf("已装的插件:%d %s", code, toolIssueCodes(report.Errors))
		}
		storage := filepath.Join(f.env.pluginsDir, id, pluginStorageFileName)
		if raw, err := os.ReadFile(storage); err != nil || string(raw) != `{"version":1,"entries":{"visits":{"value":3}}}`+"\n" {
			t.Errorf("问完之后的存储文件:%s %v", raw, err)
		}
	})
}

// 命令行:--batch 不跟问一首的那几个开关一起给;用法不对时 stdout 上是批量那种形状的 JSON。批量跟单首一样只在这个
// 进程里问,不碰常驻引擎的东西。
func TestPluginTestBatchCommandLine(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "p.js")
	if err := os.WriteFile(path, []byte(pluginFixture{id: "org.example.batchcli"}.text()), 0o644); err != nil {
		t.Fatal(err)
	}
	file := writeBatch(t, dir, batchLine("a"))
	for _, args := range [][]string{{"--batch", file}, {path, path, "--batch", file}, {path, "--batch", file, "--title", "x"}, {path, "--batch", file, "--duration", "3"},
		{path, "--batch", file, "--external-id", "spotify=1"}, {path, "--batch", " "}, {path, "--batch", file, "--artist", ""}} {
		var stdout, stderr bytes.Buffer
		code := runPluginTestCLI(args, &stdout, &stderr)
		var report map[string]any
		if err := json.Unmarshal(stdout.Bytes(), &report); err != nil {
			t.Fatalf("%v:stdout 不是一份 JSON:%v\n%s", args, err, stdout.String())
		}
		issues, _ := report["errors"].([]any)
		batch, isBatch := report["batch"].(map[string]any)
		if code != pluginToolExitToolError || len(issues) != 1 || report["ok"] != false || !isBatch || batch["asked"] != 0.0 {
			t.Errorf("plugin-test %v 该是用法错误、批量的形状:%d %s", args, code, stdout.String())
			continue
		}
		if first, _ := issues[0].(map[string]any); first["stage"] != "usage" || first["code"] != "usage" || first["detail"] != pluginTestUsage {
			t.Errorf("plugin-test %v:%v", args, first)
		}
	}
	cli := goFuncSource(t, "plugintestcli.go", "runPluginTestCLI")
	if !containsCode(cli, "report, code := pluginTestBatch(defaultPluginToolEnv(), targets[0], *batch, func(asked, total int, row pluginBatchTrack) {") ||
		!containsCode(cli, `fmt.Fprintf(stderr, "plugin-test: %d/%d line %d: %s (%d ms)\n", asked, total, row.Line, row.Status, row.ElapsedMs)`) {
		t.Error("--batch 该接到 pluginTestBatch 上,进度打在 stderr")
	}
	body := goFuncSource(t, "plugintestbatch.go", "pluginTestBatch")
	for _, forbidden := range []string{"features()", "loadLyricPluginsOnce", "storeEnrich", "saveEnrich", "trackEnrichment(", "startLyricPlugins"} {
		if strings.Contains(body, forbidden) {
			t.Errorf("pluginTestBatch 里不该出现 %s", forbidden)
		}
	}
	if !containsCode(body, "asked := pluginTestAsk(run, entry.track)") {
		t.Error("批量的每一首走的就是单首那一条")
	}
}

// 真的拉起 plugin-host、真的发请求(打本机的假上游):一批四首,第三首被对方限流、来源进了冷却,就此停下;前三首的
// 请求都记在这个插件的小时额度上;全程一个进程,测完不留。
func TestPluginTestBatchAgainstTheRealPluginHost(t *testing.T) {
	binary, err := testbin.Build(t.TempDir(), "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	guard, _ := useFreshOutboundState(t)
	guard.sourceBudget = lyricSourceBudgetPerHour
	upstream := newToolUpstream(t)
	root := t.TempDir()
	env := toolRealEnv(t, binary, filepath.Join(root, pluginsDirName))
	t.Cleanup(func() {
		out, _ := exec.Command("/usr/bin/pgrep", "-f", binary).Output()
		if left := strings.TrimSpace(string(out)); left != "" {
			t.Errorf("测完还留着 plugin-host 进程:%s", left)
		}
	})
	const id = "org.example.realbatch"
	fixture := pluginFixture{id: id, manifest: map[string]any{"hosts": []any{upstream.URL}, "requery": "self", "limits": map[string]any{"maxRequestsPerCall": 3, "fetchTop": 1}},
		body: toolRealBody(upstream.URL)}
	path := filepath.Join(root, id+".js")
	if err := os.WriteFile(path, []byte(fixture.text()), 0o644); err != nil {
		t.Fatal(err)
	}
	line := func(title string) string {
		return `{"title":` + strconv.Quote(title) + `,"artist":"Lyrimuse Test Band","durationSecs":215}`
	}
	report, code := pluginTestBatch(env, path, writeBatch(t, root, line("Paper Lanterns"), line("many"), line("limited"), line("Paper Lanterns")), nil)
	if code != pluginToolExitOK || !report.OK || report.Batch.Tracks != 4 || report.Batch.Asked != 3 {
		t.Fatalf("问三首就停:%d %s\n%s", code, toolIssueCodes(report.Errors), mustJSONString(report))
	}
	if stop := report.Batch.Stopped; stop == nil || stop.Reason != pluginBatchStopCooldown || stop.AfterLine != 3 || stop.RemainingMs < 100_000 || stop.RemainingMs > 120_000 {
		t.Errorf("停下的原因 %+v", report.Batch.Stopped)
	}
	s := report.Summary
	want := pluginBatchSummary{
		Found: 1, FoundRate: 0.3333, Synced: 1, Outcomes: map[string]int{taskFound: 1, taskNotFound: 1, taskRateLimited: 1}, Corrected: 1,
		Gate:     pluginBatchGate{Candidates: 2, Accepted: 1, Rejected: map[string]int{gateReasonArtist: 1}, TracksWithCandidates: 1},
		Searches: 3, SearchesPerTrack: 1, Requests: 7, RequestsPerTrack: 2.33, RequestsFailed: 1, LimitsHit: map[string]int{"requestsPerCall": 1},
		HostLaunches: 1, ElapsedMs: s.ElapsedMs, ElapsedMsPerTrack: s.ElapsedMs / 3,
	}
	if !reflect.DeepEqual(*s, want) {
		t.Errorf("汇总\n%+v\n期望\n%+v", *s, want)
	}
	first, second, third := report.Tracks[0], report.Tracks[1], report.Tracks[2]
	if first.Status != taskFound || first.Picked == nil || first.Picked.ID != "1" || !first.Synced || first.Requests != 2 ||
		second.Status != taskNotFound || second.Requests != 4 || !slices.Equal(second.LimitsHit, []string{"requestsPerCall"}) ||
		third.Status != taskRateLimited || !third.Corrected || third.Requests != 1 {
		t.Errorf("各首 %s", mustJSONString(report.Tracks))
	}
	guard.mu.Lock()
	hits := len(guard.sourceHits["plugin:"+id])
	guard.mu.Unlock()
	if upstream.hits.Load() != 6 || hits != 6 {
		t.Errorf("上游收到 %d 个请求,记在这个插件小时额度上的 %d 个:都该是 6", upstream.hits.Load(), hits)
	}
	if len(registeredPlugins()) != 0 {
		t.Errorf("问完登记撤掉:%v", registeredPlugins())
	}
}
