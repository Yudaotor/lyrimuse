package main

import (
	"context"
	"sync"
	"time"
)

// pluginSource 是一个装好的插件在引擎里的那一份:校验过的清单、插件文件全文,和跟它的 plugin-host 的连接。它是两段式
// 适配器的后端(SearchFetcher):第一次用到时经 dialer 接上 plugin-host、握手、加载,之后每个任务在这条连接上发
// lyrics/search 和 lyrics/getLyrics;连接没了,下一个任务另接一条。见 09 章决策 402。

// pluginHostDialer 拉起这个插件的 plugin-host 进程并交回跟它的连接。进程是独立的可执行文件;怎么拉起、怎么套沙箱、
// 闲置多久收掉都在实现里。
type pluginHostDialer interface {
	Dial(ctx context.Context) (pluginTransport, error)
}

type pluginSource struct {
	manifest *pluginManifest
	// text:插件文件全文(含清单注释),plugin/load 送过去的就是它。
	text     string
	dialer   pluginHostDialer
	services pluginHostServices
	limits   pluginEngineLimits

	mu     sync.Mutex
	client *pluginRPCClient
	// loadErr:插件加载不了(语法错、导出对不上)。脚本没换之前再接一条连接结果也一样,记下来不再试。
	loadErr error
}

// newPluginSource:services 里没给的存储、冷却 / 额度 / 令牌桶用进程内的实现。
func newPluginSource(manifest *pluginManifest, text string, dialer pluginHostDialer, services pluginHostServices, limits pluginEngineLimits) *pluginSource {
	if services.Storage == nil {
		services.Storage = newPluginMemoryStorage()
	}
	if services.Gate == nil {
		services.Gate = newPluginLocalFetchGate(manifest.Limits)
	}
	return &pluginSource{manifest: manifest, text: text, dialer: dialer, services: services, limits: limits}
}

// session 交一条握过手、加载好插件的连接。没有、或者上一条没了,就接一条新的。
func (s *pluginSource) session(ctx context.Context) (*pluginRPCClient, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.loadErr != nil {
		return nil, s.loadErr
	}
	if s.client != nil && s.client.alive() {
		return s.client, nil
	}
	transport, err := s.dialer.Dial(ctx)
	if err != nil {
		return nil, &StageError{Status: taskPluginError, Detail: "plugin host did not start: " + err.Error()}
	}
	client := newPluginRPCClient(transport, s.manifest, s.services, s.limits)
	err = client.start(s.text)
	if s.services.OnStart != nil {
		s.services.OnStart(err)
	}
	if err != nil {
		if start, ok := err.(*pluginStartError); ok && start.Stage == "load" {
			s.loadErr = &StageError{Status: taskPluginError, Detail: err.Error()}
		}
		client.stop()
		return nil, &StageError{Status: taskPluginError, Detail: err.Error()}
	}
	s.client = client
	return client, nil
}

// connected:手上有一条还能用的连接。
func (s *pluginSource) connected() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.client != nil && s.client.alive()
}

// detach 把当前这条连接从来源上摘下来交给调用方收尾(没有时返回 nil)。之后再用到会另接一条连接。
func (s *pluginSource) detach() *pluginRPCClient {
	s.mu.Lock()
	defer s.mu.Unlock()
	client := s.client
	s.client = nil
	return client
}

// stop 停用这个插件:让它的 plugin-host 收尾退出。之后再用到会另接一条连接。
func (s *pluginSource) stop() {
	if client := s.detach(); client != nil {
		client.stop()
	}
}

// noteTask:在途的任务数变了 delta。
func (s *pluginSource) noteTask(delta int) {
	if s.services.OnTask != nil {
		s.services.OnTask(delta)
	}
}

func (s *pluginSource) BeginTask(ctx context.Context, local twoStageTrack) (SearchFetchTask, error) {
	// 先记任务、再要连接:闲置收尾看到有任务在途就不动这条连接。
	s.noteTask(1)
	client, err := s.session(ctx)
	if err != nil {
		s.noteTask(-1)
		return nil, err
	}
	deadline, ok := ctx.Deadline()
	if !ok {
		deadline = time.Now().Add(lyricSearchDeadline)
	}
	task := client.beginTask(deadline, isBackgroundOutbound(ctx))
	task.values = context.WithoutCancel(ctx)
	return &pluginSourceTask{source: s, client: client, local: local, task: task}, nil
}

// pluginSourceTask 是一个任务在插件这一头的样子。
type pluginSourceTask struct {
	source *pluginSource
	client *pluginRPCClient
	task   *pluginTask
	local  twoStageTrack
}

func (t *pluginSourceTask) decoder(q *TwoStageQuery) pluginLyricsDecoder {
	return pluginLyricsDecoder{hosts: t.source.manifest.Hosts, target: q.TranslationTarget}
}

func (t *pluginSourceTask) Search(ctx context.Context, q *TwoStageQuery) ([]TrackItem, error) {
	result, fault := t.client.invoke(ctx, t.task, "lyrics/search", t.local, map[string]any{"query": pluginWireQuery(q)})
	if fault != nil {
		return nil, fault
	}
	items, ok := t.decoder(q).items(result)
	if !ok {
		return nil, &StageError{Status: taskPluginError, Detail: "lyrics/search result has no items array", Fault: taskFaultScript}
	}
	return items, nil
}

func (t *pluginSourceTask) CanFetch() bool { return t.client.exportsGetLyrics() }

func (t *pluginSourceTask) Fetch(ctx context.Context, q *TwoStageQuery, item TrackItem) (*LyricsPayload, error) {
	result, fault := t.client.invoke(ctx, t.task, "lyrics/getLyrics", t.local, map[string]any{"query": pluginWireQuery(q), "item": pluginItemForFetch(item)})
	if fault != nil {
		return nil, fault
	}
	payload, ok := t.decoder(q).lyrics(result)
	if !ok {
		return nil, &StageError{Status: taskPluginError, Detail: "lyrics/getLyrics result has no lyrics object", Fault: taskFaultScript}
	}
	return payload, nil
}

func (t *pluginSourceTask) Upstream() []UpstreamAnswer { return t.task.answers() }

func (t *pluginSourceTask) NoteRateLimited(d time.Duration) {
	t.source.services.Gate.Cooldown(time.Now(), d)
}

func (t *pluginSourceTask) End() { t.source.noteTask(-1) }

// pluginWireQuery 把一次查询写成线上的 query。没有的可选字段不带。
func pluginWireQuery(q *TwoStageQuery) map[string]any {
	wire := map[string]any{
		"title": q.Title, "artist": q.Artist, "album": q.Album, "durationSecs": q.DurationSecs,
		"cleanTitle": q.CleanTitle, "primaryArtist": q.PrimaryArtist, "artists": q.Artists,
		"search":     map[string]any{"title": q.SearchTitle, "artist": q.SearchArtist},
		"attempt":    map[string]any{"index": q.Attempt.Index, "count": q.Attempt.Count, "variant": q.Attempt.Variant},
		"uiLanguage": q.UILanguage, "round": q.Round,
	}
	if q.ISRC != "" {
		wire["isrc"] = q.ISRC
	}
	if len(q.ExternalIDs) > 0 {
		wire["externalIds"] = q.ExternalIDs
	}
	if len(q.PeerIDs) > 0 {
		wire["peerIds"] = q.PeerIDs
	}
	if language := pluginWireLanguage(q.Language); language != "" {
		wire["language"] = language
	}
	if q.TranslationTarget != "" {
		wire["translationTarget"] = q.TranslationTarget
	}
	return wire
}

// pluginWireLanguage 把引擎内部的语种取值写成线上 query.language 的语言标签(BCP 47):国语 cmn、粤语 yue、台语 nan。
// 别的取值不发(交空串):内部加了新取值,要在这里和协议文档 8.1 的对照表里各加一行才会出现在线上。
func pluginWireLanguage(language string) string {
	switch language {
	case songLanguageMandarin:
		return "cmn"
	case songLanguageCantonese:
		return "yue"
	case songLanguageHokkien:
		return "nan"
	}
	return ""
}

// pluginUILanguage:界面语言。App 写进设置的那一个;没写过时用系统语言,再没有是 en。
func pluginUILanguage() string {
	f := features()
	for _, lang := range []string{string(f.ReportLanguage), f.SystemLanguage} {
		if lang != "" {
			return lang
		}
	}
	return "en"
}

// pluginTranslationTarget:用户要的译文语言。
func pluginTranslationTarget() string { return features().LyricsTranslationLanguage }

// newPluginLyricProvider 把一个插件包成能交给 setDynamicLyricProviders 的歌词来源:描述符从清单生成,两段式适配器接在
// 它的连接后面。播放器报的、别的来源找到的平台曲目编号从哪读(TwoStageConfig.ExternalIDs / PeerIDs)不在这里接:
// 常驻进程的总管给它接上(lyricPluginManager.trackIDs / peerIDs),别处建的拿不到。
func newPluginLyricProvider(source *pluginSource) *twoStageProvider {
	return newTwoStageProvider(source.manifest.descriptor(), source, pluginTwoStageConfig(source.manifest))
}

// pluginTwoStageConfig:一个插件的两段式适配器配置,照清单来。
func pluginTwoStageConfig(m *pluginManifest) TwoStageConfig {
	hosts := m.Hosts
	cfg := TwoStageConfig{
		SelfRequery: m.SelfRequery, FetchTop: m.Limits.FetchTop, ExternalIDKeys: m.ExternalIDs, PeerIDKeys: m.PeerIDs,
		UILanguage: pluginUILanguage, TranslationTarget: pluginTranslationTarget,
		VerifyPageURL: func(raw string) string { return pluginDeclaredLink(hosts, raw) },
	}
	if m.LyricsRevision > 0 {
		cfg.RefetchRevision, cfg.RefetchToken, cfg.RefetchItem = m.LyricsRevision, pluginRefetchToken, pluginRefetchItem
	}
	if m.Probe != nil {
		cfg.Probe = &twoStageTrack{Title: m.Probe.Title, Artist: m.Probe.Artist, Album: m.Probe.Album, DurationSecs: m.Probe.DurationSecs}
	}
	return cfg
}
