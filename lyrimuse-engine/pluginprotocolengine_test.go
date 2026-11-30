package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

// 把真的引擎端(pluginSource、pluginRPCClient、两段式适配器)接到一致性用例上:另一头仍是照脚本演的 plugin-host。
// 每个用例跑在一个 synctest 气泡里,时间是假的:用例里的时钟步骤两头各睡一次,气泡里所有 goroutine 都停住时钟才走,
// 所以「前面的步骤都发生了」就是 synctest.Wait 返回的那一刻。
//
// 适配器顺着用例的步骤走,不看线上的报文(那由照脚本演的一头核对):
//   - 走到带标签的步骤,先等气泡静下来,再做 drive 里挂在这个标签上的动作(start / resolve / cancel / releaseHttp / stop);
//   - 走到时钟步骤,睡那么久;
//   - 走到 observe,等气泡静下来,核对引擎对那个任务的结论。

// ppExternalIDsKey:resolve 时引擎「此刻知道的平台曲目编号」挂在 ctx 上的键。
type ppExternalIDsKey struct{}

// ppPeerIDsKey:resolve 时「别的来源这一轮找到的平台曲目编号」挂在 ctx 上的键。
type ppPeerIDsKey struct{}

// ppEngineTransport 把用例的连接当成跟 plugin-host 进程的连接。
type ppEngineTransport struct {
	conn   *ppConn
	killed chan struct{}
	once   sync.Once
}

func (t *ppEngineTransport) Read(p []byte) (int, error)  { return t.conn.in.Read(p) }
func (t *ppEngineTransport) Write(p []byte) (int, error) { return t.conn.out.Write(p) }
func (t *ppEngineTransport) Close() error {
	t.conn.closeWrite()
	return nil
}

func (t *ppEngineTransport) Kill() error {
	t.once.Do(func() { close(t.killed) })
	t.conn.closeWrite()
	return t.conn.in.CloseWithError(io.EOF)
}

func (t *ppEngineTransport) wasKilled() bool {
	select {
	case <-t.killed:
		return true
	default:
		return false
	}
}

// ppOneShotDialer 只交一次连接:用例里一条连接演到底,连接没了之后引擎再要就是拉不起来。
type ppOneShotDialer struct {
	mu        sync.Mutex
	transport pluginTransport
}

func (d *ppOneShotDialer) Dial(context.Context) (pluginTransport, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.transport == nil {
		return nil, errors.New("plugin host already exited")
	}
	t := d.transport
	d.transport = nil
	return t, nil
}

// ppFakeUpstream 照 fixture.http 演假上游,是引擎端「真正发请求的那一步」。
type ppFakeUpstream struct {
	source string
	mu     sync.Mutex
	stubs  []ppHTTPStub
	used   map[string]int
	gates  map[string]chan struct{}
	// problems:假上游看到的不该有的东西(没布置的请求、源标签不对、带了不许设的请求头)。
	problems []string
}

func newPPFakeUpstream(source string, stubs []ppHTTPStub) *ppFakeUpstream {
	u := &ppFakeUpstream{source: source, stubs: stubs, used: map[string]int{}, gates: map[string]chan struct{}{}}
	for _, s := range stubs {
		if s.Gate != "" && u.gates[s.Gate] == nil {
			u.gates[s.Gate] = make(chan struct{})
		}
	}
	return u
}

func (u *ppFakeUpstream) problem(format string, args ...any) {
	u.problems = append(u.problems, fmt.Sprintf(format, args...))
}

func (u *ppFakeUpstream) release(gate string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if ch := u.gates[gate]; ch != nil {
		close(ch)
		delete(u.gates, gate)
	}
}

func (u *ppFakeUpstream) Do(ctx context.Context, req *pluginHTTPRequest) (*pluginHTTPResponse, error) {
	key := req.Method + " " + req.URL.String()
	u.mu.Lock()
	if req.Source != u.source {
		u.problem("%s 的源标签是 %q,期望 %q", key, req.Source, u.source)
	}
	if name := pluginForbiddenHeader(req.Header); name != "" {
		u.problem("%s 带着不许插件设的请求头 %s 到了发请求这一步", key, name)
	}
	var matching []ppHTTPStub
	for _, s := range u.stubs {
		if s.Request.Method+" "+s.Request.URL == key {
			matching = append(matching, s)
		}
	}
	if len(matching) == 0 {
		u.problem("引擎发了 fixture.http 里没有的请求 %s", key)
		u.mu.Unlock()
		return nil, errors.New("no such upstream")
	}
	stub := matching[min(u.used[key], len(matching)-1)]
	u.used[key]++
	gate := u.gates[stub.Gate]
	u.mu.Unlock()

	if stub.ResolvesTo != "" && !req.AllowAddr(netip.MustParseAddr(stub.ResolvesTo)) {
		return nil, errPluginAddressNotAllowed
	}
	// 真正发出去的那一步:凭据占位符在这里换成值。
	sent := req.Header
	if req.FillSecrets != nil {
		sent = req.FillSecrets(req.Header)
	}
	for name, want := range stub.Request.Headers {
		if sent.Get(name) != want {
			return &pluginHTTPResponse{Status: http.StatusTeapot, Header: http.Header{}, Body: []byte("fixture: request header " + name + " is not what the stub expects")}, nil
		}
	}
	for _, name := range stub.Request.AbsentHeaders {
		if sent.Get(name) != "" {
			return &pluginHTTPResponse{Status: http.StatusTeapot, Header: http.Header{}, Body: []byte("fixture: request header " + name + " must not be sent")}, nil
		}
	}
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	switch stub.Fail {
	case "network":
		return nil, errors.New("connection refused")
	case "hang":
		<-ctx.Done()
		return nil, ctx.Err()
	}
	r := stub.Response
	resp := &pluginHTTPResponse{Status: r.Status, Header: http.Header{}, Body: []byte(r.Body)}
	for _, h := range r.Headers {
		resp.Header.Add(h[0], h[1])
	}
	if r.BodyBase64 != "" {
		resp.Body, _ = base64.StdEncoding.DecodeString(r.BodyBase64)
	}
	if r.BodyRepeat != nil {
		resp.Body = []byte(strings.Repeat(r.BodyRepeat.Text, r.BodyRepeat.Count))
	}
	return resp, nil
}

// ppDrivenTask 是 drive 里 resolve 开的一个任务。
type ppDrivenTask struct {
	cancel  context.CancelFunc
	done    bool
	outcome TaskOutcome
}

// ppRealEngine 是被测的真引擎端。
type ppRealEngine struct{}

// ppWriteFolderFile 在用例的文件夹 root 里写一个文件,name 是 `/` 分段的相对名字。
func ppWriteFolderFile(root, name string, content []byte) error {
	path := filepath.Join(root, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	return os.WriteFile(path, content, 0o644)
}

func (ppRealEngine) Play(_ context.Context, c *ppCase, _ string, conn *ppConn, _ *ppClock) error {
	manifest, _, err := parsePluginFile([]byte(c.values.source), pluginManifestOptions{})
	if err != nil {
		return fmt.Errorf("用例的插件文件过不了清单校验: %w", err)
	}
	upstream := newPPFakeUpstream(manifest.sourceName(), c.Fixture.HTTP)
	gate := newPluginLocalFetchGate(manifest.Limits)
	limits := pluginEngineLimits{}
	for key, value := range c.Fixture.Config[ppEngine] {
		switch key {
		case "maxLineBytes":
			limits.MaxLineBytes = value
		case "maxInFlightHostRequests":
			limits.MaxInFlightHostRequests = value
		case "rateTokensLeft":
			gate.tokens = float64(value)
		case "hourlyBudgetLeft":
			gate.windowStart, gate.used = time.Now(), gate.budget-value
		default:
			return fmt.Errorf("fixture.config.engine 里的 %s 适配器不认识", key)
		}
	}
	transport := &ppEngineTransport{conn: conn, killed: make(chan struct{})}
	var logMu sync.Mutex
	var logged []string
	// 在途的调用数、任务数:给拉起进程的那一层的两个钩子。演到哪一步都不许是负的,演完要回到 0。
	var callsInFlight, tasksInFlight, countWentNegative atomic.Int64
	count := func(counter *atomic.Int64) func(int) {
		return func(delta int) {
			if counter.Add(int64(delta)) < 0 {
				countWentNegative.Add(1)
			}
		}
	}
	user := &pluginUserSettings{Values: map[string]string{}, Secrets: map[string]string{}}
	stored := map[string]string{}
	if given := c.Fixture.Settings; given != nil {
		maps.Copy(user.Values, given.Values)
		maps.Copy(stored, given.Secrets)
		for name := range given.Secrets {
			user.Secrets[name] = "set"
		}
	}
	if given := c.Fixture.Folder; given != nil {
		dir, err := os.MkdirTemp("", "pp-folder-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(dir)
		user.Folder = filepath.Join(dir, "picked")
		for name, content := range given.Files {
			if err := ppWriteFolderFile(user.Folder, name, []byte(content)); err != nil {
				return err
			}
		}
		for name, size := range given.Large {
			if err := ppWriteFolderFile(user.Folder, name, bytes.Repeat([]byte("x"), size)); err != nil {
				return err
			}
		}
		if !given.Missing {
			if err := os.MkdirAll(user.Folder, 0o755); err != nil {
				return err
			}
		}
	}
	settings := newPluginSettings(manifest, user)
	secrets := newPluginSecrets(manifest.sourceName(), manifest, settings, func() (map[string]string, error) { return stored, nil }, nil)
	source := newPluginSource(manifest, c.values.source, &ppOneShotDialer{transport: transport}, pluginHostServices{
		HTTP: upstream, Gate: gate, Settings: settings, Secrets: secrets, Folder: newPluginFolder(manifest, user),
		Logf: func(format string, args ...any) {
			logMu.Lock()
			logged = append(logged, fmt.Sprintf(format, args...))
			logMu.Unlock()
		},
		OnCall: count(&callsInFlight), OnTask: count(&tasksInFlight),
	}, limits)
	provider := newPluginLyricProvider(source)
	provider.cfg.UILanguage, provider.cfg.TranslationTarget = func() string { return "en" }, func() string { return "" }
	// 哪种轮次给、形状对不对照常驻进程的规矩判(playerTrackIDsForRound),「此刻知道的编号」换成用例给的。
	provider.cfg.ExternalIDs = func(ctx context.Context, _ ProviderQuery, env RoundEnv, keys []string) map[string]string {
		ids, _ := ctx.Value(ppExternalIDsKey{}).(map[string]string)
		return playerTrackIDsForRound(ctx, env, keys, func(key string) string { return ids[key] })
	}
	provider.cfg.PeerIDs = func(ctx context.Context, env RoundEnv, keys []string) map[string]string {
		ids, _ := ctx.Value(ppPeerIDsKey{}).(map[string]string)
		return peerTrackIDsForRound(ctx, env, keys, func(key string) string { return ids[key] })
	}

	var mu sync.Mutex
	var wg sync.WaitGroup
	tasks := map[string]*ppDrivenTask{}
	background := func(f func()) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			f()
		}()
	}
	drive := func(d map[string]any) error {
		switch do, _ := d["do"].(string); do {
		case "start":
			background(func() { _, _ = source.session(context.Background()) })
		case "stop":
			background(source.stop)
		case "releaseHttp":
			gateName, _ := d["gate"].(string)
			upstream.release(gateName)
		case "cancel":
			name, _ := d["task"].(string)
			mu.Lock()
			task := tasks[name]
			mu.Unlock()
			if task == nil {
				return fmt.Errorf("drive 要取消的任务 %s 还没开", name)
			}
			task.cancel()
		case "resolve":
			name, _ := d["task"].(string)
			track, _ := d["track"].(map[string]any)
			text := func(key string) string { s, _ := track[key].(string); return s }
			secs, _ := track["durationSecs"].(float64)
			q := ProviderQuery{Artist: text("artist"), Title: text("title"), Album: text("album"), SourceTitle: text("title"), DurationSecs: secs}
			ctx, env := context.Background(), RoundEnv{}
			switch round, _ := d["round"].(string); round {
			case twoStageRoundPlaying:
				ctx, env.ForPlayingTrack = withOnDemandLyricRound(ctx), true
			case twoStageRoundQueue:
				ctx, env.ForPlayingTrack = withPlayerQueueTrack(ctx), true
			case twoStageRoundManual:
				ctx = withManualLyricSearch(ctx)
			case twoStageRoundBackground:
				ctx = withBackgroundOutbound(ctx)
			default:
				return fmt.Errorf("drive 的 round %q 适配器不认识", round)
			}
			for field, key := range map[string]any{"externalIds": ppExternalIDsKey{}, "peerIds": ppPeerIDsKey{}} {
				if given, ok := d[field].(map[string]any); ok {
					ids := map[string]string{}
					for name, value := range given {
						ids[name], _ = value.(string)
					}
					ctx = context.WithValue(ctx, key, ids)
				}
			}
			// rewritten:这个任务是换了歌名或歌手再查的那种轮次。
			if rewritten, _ := d["rewritten"].(bool); rewritten {
				ctx = withLyricQueryReason(ctx, lyricQueryReasonAliasRescue)
			}
			// isrc:resolve 时引擎「此刻知道的这条录音的 ISRC」。
			if isrc, ok := d["isrc"].(string); ok {
				ctx = withRecordingISRC(ctx, isrc)
			}
			// songLanguage:resolve 时引擎「此刻知道的语种」,引擎内部的取值。
			if language, ok := d["songLanguage"].(string); ok {
				ctx = withKnownSongLanguage(ctx, language)
			}
			ctx, cancel := context.WithCancel(ctx)
			if ms, ok := d["deadlineMs"].(float64); ok {
				ctx, cancel = context.WithTimeout(ctx, time.Duration(ms)*time.Millisecond)
			}
			task := &ppDrivenTask{cancel: cancel}
			mu.Lock()
			tasks[name] = task
			mu.Unlock()
			background(func() {
				defer cancel()
				_, outcome := provider.resolveTask(ctx, q, env)
				mu.Lock()
				task.done, task.outcome = true, outcome
				mu.Unlock()
			})
		case "refetch":
			// 按记下的条目重取:一个只有 lyrics/getLyrics 的任务。item 是当时记在缓存条目上的那一条。
			name, _ := d["task"].(string)
			track, _ := d["track"].(map[string]any)
			text := func(key string) string { s, _ := track[key].(string); return s }
			secs, _ := track["durationSecs"].(float64)
			q := ProviderQuery{Artist: text("artist"), Title: text("title"), Album: text("album"), SourceTitle: text("title"), DurationSecs: secs}
			token, err := json.Marshal(d["item"])
			if err != nil {
				return err
			}
			ctx, cancel := context.WithCancel(withBackgroundOutbound(context.Background()))
			task := &ppDrivenTask{cancel: cancel}
			mu.Lock()
			tasks[name] = task
			mu.Unlock()
			background(func() {
				defer cancel()
				_, outcome := provider.refetchTask(ctx, q, string(token))
				mu.Lock()
				task.done, task.outcome = true, outcome
				mu.Unlock()
			})
		default:
			return fmt.Errorf("drive 的 do %q 适配器不认识", do)
		}
		return nil
	}

	play := func() error {
		for i := range c.Steps {
			s := &c.Steps[i]
			for _, d := range c.Drive {
				if before, _ := d["before"].(string); s.Label != "" && before == s.Label {
					synctest.Wait()
					if err := drive(d); err != nil {
						return err
					}
				}
			}
			switch s.kind() {
			case "clock":
				time.Sleep(time.Duration(s.Clock.AdvanceMs) * time.Millisecond)
			case "observe":
				synctest.Wait()
				mu.Lock()
				task := tasks[s.Observe.Task]
				var got ppDrivenTask
				if task != nil {
					got = *task
				}
				mu.Unlock()
				want := s.Observe.Outcome
				switch {
				case task == nil || !got.done:
					return fmt.Errorf("第 %d 步 observe:任务 %s 还没有结论", i+1, s.Observe.Task)
				case got.outcome.Status != want.Status:
					return fmt.Errorf("第 %d 步 observe:任务 %s 的结论是 %+v,用例要 %s", i+1, s.Observe.Task, got.outcome, want.Status)
				case want.RetryAfter != nil && got.outcome.RetryAfterSecs != *want.RetryAfter:
					return fmt.Errorf("第 %d 步 observe:任务 %s 的 retryAfter 是 %d,用例要 %d", i+1, s.Observe.Task, got.outcome.RetryAfterSecs, *want.RetryAfter)
				case want.Corrected != nil && got.outcome.Corrected != *want.Corrected:
					return fmt.Errorf("第 %d 步 observe:任务 %s 是不是纠正出来的 = %v,用例要 %v", i+1, s.Observe.Task, got.outcome.Corrected, *want.Corrected)
				}
			}
		}
		return nil
	}
	err = play()
	if err != nil {
		// 没演完:掐断连接,让引擎这一头在途的东西都结束。
		_ = transport.Kill()
	}
	wg.Wait()
	synctest.Wait()
	if err != nil {
		return err
	}
	wantKill := slices.ContainsFunc(c.Steps, func(s ppStep) bool { return s.From == ppEngine && s.Close && s.Kill })
	source.mu.Lock()
	client := source.client
	source.mu.Unlock()
	switch {
	case len(upstream.problems) > 0:
		return fmt.Errorf("假上游:%s", strings.Join(upstream.problems, ";"))
	case transport.wasKilled() != wantKill:
		return fmt.Errorf("引擎杀没杀 plugin-host = %v,用例要 %v", transport.wasKilled(), wantKill)
	case client != nil && client.alive():
		_ = transport.Kill()
		return errors.New("脚本演完了,引擎还留着这条连接没收尾")
	case callsInFlight.Load() != 0 || tasksInFlight.Load() != 0 || countWentNegative.Load() != 0:
		return fmt.Errorf("演完之后在途的调用数是 %d、任务数是 %d(该都是 0),中途有 %d 次减成了负数",
			callsInFlight.Load(), tasksInFlight.Load(), countWentNegative.Load())
	}
	for _, s := range c.Steps {
		if s.From != ppHost || s.Message == nil || !strings.Contains(string(s.Message), `"host/log"`) || s.Invalid != "" {
			continue
		}
		logMu.Lock()
		n := len(logged)
		logMu.Unlock()
		if n == 0 {
			return errors.New("用例里 plugin-host 发了 host/log,引擎一行都没记")
		}
	}
	return nil
}

// 能拿来测引擎的用例(只测引擎的,加两头都能测的)全部用「真引擎端对照脚本演的 plugin-host」演得通。
func TestPluginProtocolCasesPlayOutAgainstRealEngine(t *testing.T) {
	bySubject := map[string]int{}
	for _, c := range ppLoadCases(t) {
		if !c.subjectIncludes(ppEngine) {
			continue
		}
		bySubject[c.Subject]++
		t.Run(c.ID, func(t *testing.T) {
			t.Parallel()
			synctest.Test(t, func(t *testing.T) {
				engineErr, hostErr, _ := ppRunWithin(20*time.Second, c, ppRealEngine{}, ppScripted{}, &ppClock{realTime: true})
				if err := ppFirstCause(engineErr, hostErr); err != nil {
					t.Fatal(err)
				}
			})
		})
	}
	if bySubject[ppEngine] < 57 || bySubject["both"] < 63 {
		t.Errorf("被测为引擎的用例:只测引擎的 %d 个、两头都能测的 %d 个,比写这条用例时(57、63)少了", bySubject[ppEngine], bySubject["both"])
	}
}
