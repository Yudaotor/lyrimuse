package main

import (
	"context"
	"errors"
	"log"
	"math"
	"slices"
	"strings"
	"sync"
	"time"
)

// 两段式歌词来源的通用适配器:后端只管「按检索词搜出一批条目」和「取某一条的歌词」,适配器把它包成引擎认的
// LyricProvider。一轮对一首歌是一个任务:搜索 → 过闸(twoStageGate)→ 没有条目过闸就换一种写法再搜 → 按名次取前几条
// 去取词 → 挑一份 → 摊成 SourceResult。任务的结论(TaskOutcome)连同「后端说没有,但它替这个任务发的上游请求没有一个
// 真得到了回答」的纠正都在这里定。歌词源插件经它接进来;形状相同的内置源以后也可以用。见 09 章决策 402。

// 任务结论的取值(TaskOutcome.Status、StageError.Status)。
const (
	taskFound        = "FOUND"
	taskInstrumental = "INSTRUMENTAL"
	taskNoLyrics     = "NO_LYRICS"
	taskNotFound     = "NOT_FOUND"
	taskSkipped      = "SKIPPED"
	taskRateLimited  = "RATE_LIMITED"
	taskUnavailable  = "UNAVAILABLE"
	taskAuthFailed   = "AUTH_FAILED"
	taskNeedsSetup   = "NEEDS_SETUP"
	taskBadResponse  = "BAD_RESPONSE"
	taskPluginError  = "PLUGIN_ERROR"
	taskTimeout      = "TIMEOUT"
	taskCancelled    = "CANCELLED"
)

// 换写法重搜的几种写法(SearchAttempt.Variant)。
const (
	searchVariantPrimary    = "primary"
	searchVariantTitleOnly  = "titleOnly"
	searchVariantRawTitle   = "rawTitle"
	searchVariantNormalized = "normalized"
)

// 查询所在轮次的写法(TwoStageQuery.Round)。
const (
	twoStageRoundPlaying    = "playing"
	twoStageRoundQueue      = "queue"
	twoStageRoundManual     = "manual"
	twoStageRoundBackground = "background"
)

// 两段式来源交给失败诊断的通用原因代码(FailureDiagnoser、QueryIndependentFailer)。App 侧文案在 LyricSourceFailureReason.swift,两边由 TestLyricSourceFailureCodesMatchSwiftSide 守着。
const (
	twoStageFailureNeedsSetup = "plugin_needs_setup"
	twoStageFailureAuthFailed = "plugin_auth_failed"
	twoStageFailureError      = "plugin_error"
	// twoStageFailureRateLimited 只给补查轮看(这一轮被限流的来源不进补查轮),不显示。
	twoStageFailureRateLimited = "plugin_rate_limited"
)

const (
	// twoStageDurationTolerance / twoStageMaxDurationDiffSecs:时长闸。两边时长都知道时,差出这个比例或这么多秒就不是同一版。
	twoStageDurationTolerance   = 0.25
	twoStageMaxDurationDiffSecs = 8.0
)

// 闸没过时卡在哪一道(twoStageGate 的 reason)。
const (
	gateReasonTitle    = "title"
	gateReasonArtist   = "artist"
	gateReasonVersion  = "version"
	gateReasonLanguage = "language"
	gateReasonDuration = "duration"
)

// twoStageTrack 是闸对照的那一方:本地这首歌。
type twoStageTrack struct {
	Title, Artist, Album string
	DurationSecs         float64
	// Language:闸拿来跟条目比的语种(songLanguageMandarin / songLanguageCantonese),空 = 不比。baseQuery 不填它。
	Language string
	// ISRC:引擎为这一轮知道的这条录音的 ISRC(normalizeISRC 过的写法),不知道为空。条目报的 ISRC 跟它相同时,闸不再比
	// 歌名、歌手、版本。
	ISRC string
}

// TrackItem 是后端搜出来的一条。
type TrackItem struct {
	ID                   string
	Title, Artist, Album string
	DurationSecs         float64
	ISRC                 string
	// Language:songLanguageMandarin / songLanguageCantonese,别的取值后端折成空。
	Language string
	// HasSynced:对方在搜索结果里标了有没有同步歌词时才有,nil = 没说。
	HasSynced *bool
	// Lyrics:搜索结果自带的正文;nil = 没带,要走第二段去取。
	Lyrics *LyricsPayload
	// Opaque:后端自己的东西,原样带回第二段,适配器不看。
	Opaque any
}

// LyricsPayload 是一份取回来的歌词,各栏已经是引擎内部的写法。
type LyricsPayload struct {
	// Lines:逐行 LRC。有逐字(YRC)时它是同一份时间轴的整行写法。
	Lines, YRC string
	// Plain:不带时间轴的正文,Lines 为空时才用。
	Plain string
	// Translation / TranslationLang / Romanization:逐行 LRC 写法的译文和它的语言、读音。
	Translation, TranslationLang, Romanization string
	// Background:背景人声轨,YRC 语法。
	Background             string
	Instrumental, NoLyrics bool
	Songwriters            []string
	// PageURL:这首歌在对方那里的页面;CoverURL:这首歌的封面;CanonicalArtist:对方曲库里这位歌手的规范写法。后端核过
	// 形状才填(插件的在 pluginLyricsDecoder.payload)。
	PageURL, CoverURL, CanonicalArtist string
	// Unusable:后端交了带时间轴的正文,但校验下来一行都用不了。没有别的歌词时任务按 BAD_RESPONSE 记。
	Unusable bool
}

func (p *LyricsPayload) synced() bool { return p.Lines != "" }

func (p *LyricsPayload) hasPlain() bool { return p.Plain != "" }

// SearchAttempt:这是这一轮第几次搜、最多几次、哪种写法。
type SearchAttempt struct {
	Index, Count int
	Variant      string
}

// TwoStageQuery 是交给后端的一次查询。
type TwoStageQuery struct {
	// Title / Artist / Album:这首歌的歌名、歌手、专辑,没经过归一的写法。
	Title, Artist, Album string
	DurationSecs         float64
	// CleanTitle:去掉括号段的歌名;PrimaryArtist:第一位歌手;Artists:拆开的歌手名单。
	CleanTitle, PrimaryArtist string
	Artists                   []string
	// SearchTitle / SearchArtist:这一次建议用的检索词,SearchArtist 可能为空。
	SearchTitle, SearchArtist string
	Attempt                   SearchAttempt
	// ExternalIDs:播放器报的平台曲目编号,只有来源声明过、引擎又知道的键;没有时为 nil。
	ExternalIDs map[string]string
	// PeerIDs:别的来源这一轮找到的平台曲目编号,只有来源声明过、这一轮又递出来了的键;没有时为 nil。
	PeerIDs map[string]string
	// ISRC:引擎为这一轮知道的这条录音的 ISRC(twoStageRoundISRC),不知道为空。
	ISRC string
	// Language:这一轮开查时引擎已经知道的语种(knownSongLanguageFrom:songLanguageMandarin / songLanguageCantonese /
	// songLanguageHokkien),不知道为空。只交给后端看。
	Language                      string
	TranslationTarget, UILanguage string
	// Round:twoStageRound* 之一。
	Round string
}

// StageError:后端的一次调用没成。Status 是任务结论里表示失败的那几种之一。
type StageError struct {
	Status         string
	RetryAfterSecs int
	Detail         string
	// Throttled:Status 是 RATE_LIMITED 时,挡下请求的是这个来源自己的冷却、额度或令牌桶,不是对方这一次说的。
	Throttled bool
	// Fault:这次没成算不算后端(脚本)自己的错,taskFault* 之一;空串 = 不算、或者认不出。只在认得出的地方填。
	Fault string
}

func (e *StageError) Error() string {
	if e.Detail == "" {
		return e.Status
	}
	return e.Status + ": " + e.Detail
}

// stageErrorOf:err 里的 StageError;别的错误一律当成后端自己出了错。
func stageErrorOf(err error) *StageError {
	var se *StageError
	if errors.As(err, &se) {
		return se
	}
	return &StageError{Status: taskPluginError, Detail: err.Error()}
}

// UpstreamAnswer:后端替一个任务发的一个上游请求得到了什么。Status 为 0 是没拿到对方的应答(被拒、连不上、超时)。
type UpstreamAnswer struct {
	Status         int
	RetryAfterSecs int
	// Throttled:请求没发出去,被这个来源自己的冷却、额度或令牌桶挡下了(Status 为 0);RetryAfterSecs 是多久之后放行。
	Throttled bool
	// Refused:请求没发出去,是引擎没让发(主机不在白名单、设了禁设的请求头、超过次数或大小上限、参数不对),跟网络和
	// 对方都无关(Status 为 0)。
	Refused bool
}

// answered:对方确实答了。
func (a UpstreamAnswer) answered() bool {
	return (a.Status >= 200 && a.Status < 400) || a.Status == 404 || a.Status == 410
}

// unsettled:这个请求没问成:没拿到对方的应答(连不上、超时、还在途就被取消、被这个来源自己的闸挡下,Status 都是 0)、
// 对方答 5xx 或 429。引擎没让发的(Refused)不算。
func (a UpstreamAnswer) unsettled() bool {
	return !a.Refused && (a.Status == 0 || a.Status == 429 || a.Status >= 500)
}

// SearchFetcher 是两段式来源的后端。
type SearchFetcher interface {
	// BeginTask 开一个任务。ctx 带任务的截止,任务里的每次调用都不会晚于它;local 是这个任务里闸对照的那首歌。
	BeginTask(ctx context.Context, local twoStageTrack) (SearchFetchTask, error)
}

// SearchFetchTask 是一个任务里后端的那一头。Search、Fetch 可以并发调;错误是 *StageError。
type SearchFetchTask interface {
	Search(ctx context.Context, q *TwoStageQuery) ([]TrackItem, error)
	// CanFetch:后端有没有第二段。没有时,过闸的条目里不带歌词的直接丢掉。
	CanFetch() bool
	Fetch(ctx context.Context, q *TwoStageQuery, item TrackItem) (*LyricsPayload, error)
	// Upstream:这个任务到现在为止,后端替它发的上游请求各得到了什么。
	Upstream() []UpstreamAnswer
	// NoteRateLimited:这个任务的结论是被限流,要这个来源冷却 d。
	NoteRateLimited(d time.Duration)
	// End:任务结束,恰好调一次。
	End()
}

// TaskOutcome 是一个任务的结论。
type TaskOutcome struct {
	Status string
	// RetryAfterSecs:Status 是 RATE_LIMITED 时对方要等多久,不知道为 0。
	RetryAfterSecs int
	// Throttled:Status 是 RATE_LIMITED 时,挡下请求的是这个来源自己的冷却、额度或令牌桶:冷却已经记着,不再让它冷却一次。
	Throttled bool
	// Corrected:结论是拿上游请求的结果纠正出来的,不是后端自报的。
	Corrected bool
	// SideFailure:结论是找到了或纯音乐时,同一轮里没成的那份取词是什么失败(任务结论的取值);都成了为空。只给诊断看。
	SideFailure string
	// Fault:结论是 PLUGIN_ERROR / BAD_RESPONSE / TIMEOUT 时,给任务定名的那次失败算不算后端自己的错(taskFault*)。
	Fault string
}

// twoStageTaskEnd:后端接过的一个任务结束时交给 TwoStageConfig.OnTaskEnd 的那一份。
type twoStageTaskEnd struct {
	Outcome TaskOutcome
	// Upstream:这个任务名下的上游请求各得到了什么。
	Upstream []UpstreamAnswer
	// Started:后端接下这个任务的时刻。
	Started time.Time
	// Lookup:这个任务属于哪一轮搜索(lyricLookupFrom):一首歌的一次解析里,首轮、别名轮、补查轮各是一个任务,
	// Lookup 相同。不在哪一轮里时为空。
	Lookup string
}

// TwoStageConfig:一个两段式来源的配置。
type TwoStageConfig struct {
	// SelfRequery:后端自己管换不换写法,适配器每轮只搜一次。
	SelfRequery bool
	// FetchTop:过闸之后按名次取前几条去取词。
	FetchTop int
	// ExternalIDKeys:这个来源声明要用的平台曲目编号的键。
	ExternalIDKeys []string
	// ExternalIDs:播放器为这一首报的平台曲目编号里 keys 列的那几种,不知道的键不出现;nil = 这个进程里不给。只在解析
	// 在播的歌(RoundEnv.ForPlayingTrack)时问,keys 是 ExternalIDKeys。常驻进程接的是 playerReportedTrackIDs。
	ExternalIDs func(ctx context.Context, q ProviderQuery, env RoundEnv, keys []string) map[string]string
	// PeerIDKeys:这个来源声明要用的、别的来源找到的平台曲目编号的键。
	PeerIDKeys []string
	// PeerIDs:别的来源这一轮递出来的平台曲目编号里 keys 列的那几种,没有的键不出现;nil = 这个进程里不给。只在解析
	// 在播的歌时问,keys 是 PeerIDKeys;可能要等别的来源(有上限),所以在排任务名额之前问。常驻进程接的是 roundPeerTrackIDs。
	PeerIDs func(ctx context.Context, env RoundEnv, keys []string) map[string]string
	// RefetchRevision:这个来源声明的歌词内容修订号。大于 0 时,选中的那份歌词是经第二段取回来的,结果里记下那一条
	// (lyricsRefetchRecord),以后可以按它重取(RefetchLyrics);0 = 不记、不重取。
	RefetchRevision int
	// RefetchToken / RefetchItem:取过词的一条怎么写成记在缓存条目上的那一份(写不出来交空串)、怎么读回来;
	// RefetchRevision 大于 0 时要有。
	RefetchToken func(item TrackItem) string
	RefetchItem  func(token string) (TrackItem, bool)
	// UILanguage / TranslationTarget:界面语言、用户要的译文语言。
	UILanguage, TranslationTarget func() string
	// Probe:这个来源自己的探测曲,描述符带 Probe 时要有。
	Probe *twoStageTrack
	// Deadline:一个任务最多多久,0 = lyricSearchDeadline。排队等名额的时间算在里面。
	Deadline time.Duration
	// Trace:非 nil 时,每次搜索连同它带出来的取词做完交一份记录。只有 plugin-test 给它;记录不影响任务怎么走。
	Trace func(twoStageAttemptTrace)
	// Suspended:非 nil 且返回 true 时这个来源不接任务(结论 SKIPPED),后端不会被调到。
	Suspended func() bool
	// NeedsSetup:非 nil 且返回 true 时用户还没把这个来源配置好(必填的设置项没填),它不接任务(结论 NEEDS_SETUP),
	// 后端不会被调到。
	NeedsSetup func() bool
	// OnTaskEnd:非 nil 时,后端接过的每个任务结束时交一份;不影响任务怎么走。排队时就结束、后端没接下的任务不交。
	OnTaskEnd func(twoStageTaskEnd)
	// VerifyPageURL:核一个来源页地址(手动采纳候选时 App 带回来的那一个),过了交原文、没过交空串;nil = 这个来源不链回。
	VerifyPageURL func(raw string) string
}

// twoStageAttemptTrace:一次搜索和它带出来的取词,给 TwoStageConfig.Trace。
type twoStageAttemptTrace struct {
	// Query:这一次交给后端的查询;Local:闸对照的那首歌。
	Query   TwoStageQuery
	Local   twoStageTrack
	Elapsed time.Duration
	// Failure:搜索那次调用没成(后端答「没有」不算)。
	Failure *StageError
	// Items:搜出来的条目,按名次,过闸之前的。
	Items []TrackItem
	// Fetched:按名次,取了词的那几条。
	Fetched []twoStageFetched
}

// twoStageGate 判一条搜索结果是不是本地这首:歌名、歌手(对不上时退到「同名、专辑对得上、时长吻合」的三角验证)、版本、
// 语种、时长,按这个先后,卡在哪一道就交哪一道。适配器对搜索结果过闸、后端回答「哪些条目能过闸」的提问,都只许调
// 这一个入口,参数是同一个 local:后端问到的结论不能比最后过闸时宽。
//
// 引擎知道这条录音的 ISRC(local.ISRC)、条目报的又是同一个时,歌名、歌手、版本三道不比:同一条录音在对方曲库里登记的
// 可能是另一种文字的写法。语种和时长照比,时长是 ISRC 本身不对时剩下的一道。见 09 章决策 489。
func twoStageGate(local twoStageTrack, item TrackItem) (accepted bool, reason string) {
	if !twoStageSameRecording(local, item) {
		if !lyricTitleAccepted(item.Title, local.Title) {
			return false, gateReasonTitle
		}
		if !lyricSourceArtistMatches(item.Artist, local.Artist) &&
			!lyricRecordingTriangleMatchesGuarded(item.Title, item.Album, item.Artist, item.DurationSecs, local.Title, local.Album, local.Artist, local.DurationSecs) {
			return false, gateReasonArtist
		}
		if versionTagsRejected(local.Artist, local.Title, local.Album, local.DurationSecs, item.Artist, item.Title, item.Album, item.DurationSecs) {
			return false, gateReasonVersion
		}
	}
	if local.Language != "" && item.Language != "" && local.Language != item.Language {
		return false, gateReasonLanguage
	}
	if local.DurationSecs > 0 && item.DurationSecs > 0 {
		diff := math.Abs(item.DurationSecs - local.DurationSecs)
		if diff/local.DurationSecs > twoStageDurationTolerance || diff > twoStageMaxDurationDiffSecs {
			return false, gateReasonDuration
		}
	}
	return true, ""
}

// twoStageSameRecording:引擎知道这条录音的 ISRC,条目报的是同一个。
func twoStageSameRecording(local twoStageTrack, item TrackItem) bool {
	return local.ISRC != "" && normalizeISRC(item.ISRC) == local.ISRC
}

// twoStageRoundISRC:引擎为这一轮知道的这条录音的 ISRC:播放器报的(按播放器原样标签查,别的歌那一轮没有),其次是按
// ISRC 补取那一轮挂在 ctx 上的。读法同内置来源(lyricSourceISRC);形状不对、占位符样式的不算。要读播放器的本机缓存,
// 调用方不能持着 enrichMu。
func twoStageRoundISRC(ctx context.Context, q ProviderQuery) string {
	return normalizeISRC(lyricSourceISRC(ctx, q.Artist, q.Title, q.Album))
}

// twoStageSlots:一个来源同时最多两个任务,其中一个只给前台(正在放的、手动搜索),后台只能用另一个。
type twoStageSlots struct {
	shared, foreground chan struct{}
}

func newTwoStageSlots() twoStageSlots {
	return twoStageSlots{shared: make(chan struct{}, 1), foreground: make(chan struct{}, 1)}
}

// acquire 等一个名额,ctx 先结束返回 nil。返回的函数还名额。前台先不阻塞地试只给前台的那个:两个都空着时 select 随机挑,
// 挑中共用的那个会让后台白等。
func (s twoStageSlots) acquire(ctx context.Context, background bool) (release func()) {
	foreground := s.foreground
	if background {
		foreground = nil
	} else {
		select {
		case foreground <- struct{}{}:
			return func() { <-s.foreground }
		default:
		}
	}
	select {
	case foreground <- struct{}{}:
		return func() { <-s.foreground }
	case s.shared <- struct{}{}:
		return func() { <-s.shared }
	case <-ctx.Done():
		return nil
	}
}

// twoStageProvider 把一个 SearchFetcher 包成 LyricProvider。
type twoStageProvider struct {
	desc    *ProviderDescriptor
	backend SearchFetcher
	cfg     TwoStageConfig
	slots   twoStageSlots

	mu sync.Mutex
	// last:最近一个任务的结论。
	last TaskOutcome
}

// newTwoStageProvider:desc 是这个来源的描述符,backend 是它的后端。
func newTwoStageProvider(desc *ProviderDescriptor, backend SearchFetcher, cfg TwoStageConfig) *twoStageProvider {
	if cfg.FetchTop <= 0 {
		cfg.FetchTop = pluginDefaultFetchTop
	}
	if cfg.Deadline <= 0 {
		cfg.Deadline = lyricSearchDeadline
	}
	return &twoStageProvider{desc: desc, backend: backend, cfg: cfg, slots: newTwoStageSlots()}
}

func (p *twoStageProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p *twoStageProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	r, _ := p.resolveTask(ctx, q, env)
	return r
}

// VerifiedPageURL:这个来源的来源页地址核过之后的样子(SourcePageVerifier)。
func (p *twoStageProvider) VerifiedPageURL(raw string) string {
	if p.cfg.VerifyPageURL == nil {
		return ""
	}
	return p.cfg.VerifyPageURL(raw)
}

// QueryIndependentFailure:最近一个任务是鉴权被拒、要先配置或者被限流时非空,补查轮不问它。
func (p *twoStageProvider) QueryIndependentFailure() string {
	switch p.lastOutcome().Status {
	case taskAuthFailed:
		return twoStageFailureAuthFailed
	case taskNeedsSetup:
		return twoStageFailureNeedsSetup
	case taskRateLimited:
		return twoStageFailureRateLimited
	}
	return ""
}

// DiagnosedFailure:最近一个任务没问成时,界面上显示的通用原因代码。
func (p *twoStageProvider) DiagnosedFailure() string {
	switch p.lastOutcome().Status {
	case taskAuthFailed:
		return twoStageFailureAuthFailed
	case taskNeedsSetup:
		return twoStageFailureNeedsSetup
	case taskBadResponse, taskPluginError:
		return twoStageFailureError
	}
	return ""
}

// ProbeOwnTrack:拿这个来源自己的探测曲问一次,问出了歌词返回 true。
func (p *twoStageProvider) ProbeOwnTrack(ctx context.Context) bool {
	probe := p.cfg.Probe
	if probe == nil {
		return false
	}
	q := ProviderQuery{Artist: probe.Artist, Title: probe.Title, Album: probe.Album, SourceTitle: probe.Title, DurationSecs: probe.DurationSecs}
	_, outcome := p.resolveTask(ctx, q, RoundEnv{})
	return outcome.Status == taskFound
}

func (p *twoStageProvider) lastOutcome() TaskOutcome {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.last
}

// resolveTask 跑一个任务,交结果和结论。结论不是「找到了 / 纯音乐 / 有歌没词」时结果是空的。
func (p *twoStageProvider) resolveTask(ctx context.Context, q ProviderQuery, env RoundEnv) (SourceResult, TaskOutcome) {
	result, outcome := p.runTask(ctx, q, env)
	p.mu.Lock()
	p.last = outcome
	p.mu.Unlock()
	if outcome.Status == taskRateLimited {
		lyricSourceRoundFrom(ctx).markSkippedBecause(p.desc.Name, lyricSourceSkipReasonPaused)
	}
	if outcome.SideFailure != "" {
		log.Printf("lyrics: source %s kept what it fetched, another fetch in the same round failed (%s)", p.desc.Name, outcome.SideFailure)
	}
	return result, outcome
}

func (p *twoStageProvider) runTask(parent context.Context, q ProviderQuery, env RoundEnv) (result SourceResult, outcome TaskOutcome) {
	base, local := p.baseQuery(parent, q, env)
	if local.Title == "" || (p.cfg.Suspended != nil && p.cfg.Suspended()) {
		return SourceResult{}, TaskOutcome{Status: taskSkipped}
	}
	if p.cfg.NeedsSetup != nil && p.cfg.NeedsSetup() {
		return SourceResult{}, TaskOutcome{Status: taskNeedsSetup}
	}
	ctx, cancel := context.WithTimeout(parent, p.cfg.Deadline)
	defer cancel()
	base.PeerIDs = p.peerIDs(ctx, env)
	background := isBackgroundOutbound(parent)
	release := p.slots.acquire(ctx, background)
	if release == nil {
		return SourceResult{}, TaskOutcome{Status: ctxTaskStatus(ctx)}
	}
	defer release()
	// 名额和截止同时到的时候可能两个都拿到:排到时已经过了截止的不调后端。截止按表判,不等 ctx 的定时器轮到。
	if deadline, _ := ctx.Deadline(); !time.Now().Before(deadline) {
		return SourceResult{}, TaskOutcome{Status: taskTimeout}
	}
	if ctx.Err() != nil {
		return SourceResult{}, TaskOutcome{Status: taskCancelled}
	}
	task, err := p.backend.BeginTask(ctx, local)
	if err != nil {
		se := stageErrorOf(err)
		return SourceResult{}, TaskOutcome{Status: se.Status, RetryAfterSecs: se.RetryAfterSecs}
	}
	defer task.End()
	if p.cfg.OnTaskEnd != nil {
		started := time.Now()
		defer func() {
			p.cfg.OnTaskEnd(twoStageTaskEnd{Outcome: outcome, Upstream: task.Upstream(), Started: started, Lookup: lyricLookupFrom(parent)})
		}()
	}

	attempts := p.attempts(base, q)
	retried := false
	for i := 0; ; {
		result, outcome = SourceResult{}, TaskOutcome{}
		tq := base
		tq.SearchTitle, tq.SearchArtist = attempts[i].title, attempts[i].artist
		tq.Attempt = SearchAttempt{Index: i + 1, Count: len(attempts), Variant: attempts[i].variant}
		asked := len(task.Upstream())
		round := p.runAttempt(ctx, task, local, &tq)
		if ctx.Err() != nil {
			ended := TaskOutcome{Status: ctxTaskStatus(ctx)}
			if ended.Status == taskTimeout {
				ended.Fault = round.timeoutFault()
			}
			return SourceResult{}, ended
		}
		if round.failure == nil && round.gated == 0 && i+1 < len(attempts) {
			// 换写法的前提是这一次搜索没被限流:它名下的请求里有 429 或被这个来源自己的闸挡下的,下一种写法也发不出去。
			upstream := task.Upstream()
			held, throttled := twoStageThrottledAnswer(upstream[min(asked, len(upstream)):])
			if !throttled {
				i++
				continue
			}
			outcome = TaskOutcome{Status: taskRateLimited, RetryAfterSecs: held.RetryAfterSecs, Throttled: held.Throttled, Corrected: true}
		} else {
			result, outcome = concludeTwoStageRound(round, task.Upstream())
			result.refetch = p.refetchRecord(round.fetched)
		}
		if outcome.Status != taskRateLimited {
			return result, outcome
		}
		wait := time.Duration(outcome.RetryAfterSecs) * time.Second
		if !outcome.Throttled {
			task.NoteRateLimited(wait)
		}
		if retried || background || !twoStageWaitOutRateLimit(ctx, wait) {
			return result, outcome
		}
		retried = true
	}
}

// twoStageThrottledAnswer:几个上游请求里被限流的那一个:对方答了 429 的排在前面,没有 429 时取被这个来源自己的闸挡下的
// (Throttled)。都没有时 ok 为 false。
func twoStageThrottledAnswer(answers []UpstreamAnswer) (answer UpstreamAnswer, ok bool) {
	for _, limited := range []func(UpstreamAnswer) bool{
		func(a UpstreamAnswer) bool { return a.Status == 429 },
		func(a UpstreamAnswer) bool { return a.Throttled },
	} {
		if i := slices.IndexFunc(answers, limited); i >= 0 {
			return answers[i], true
		}
	}
	return UpstreamAnswer{}, false
}

// ctxTaskStatus:任务的 ctx 结束了,是到了截止还是被取消。
func ctxTaskStatus(ctx context.Context) string {
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return taskTimeout
	}
	return taskCancelled
}

// twoStageWaitOutRateLimit:对方只让等一下(不超过 lyricSourceShortRetryMax)、等完还在截止之前时,等满它再加一点随机
// 抖动,返回 true;等不到或 ctx 先结束返回 false。
func twoStageWaitOutRateLimit(ctx context.Context, wait time.Duration) bool {
	if wait <= 0 || wait > lyricSourceShortRetryMax {
		return false
	}
	wait = lrclibJittered(wait)
	if deadline, ok := ctx.Deadline(); ok && time.Until(deadline) <= wait {
		return false
	}
	timer := time.NewTimer(wait)
	defer timer.Stop()
	select {
	case <-timer.C:
		return true
	case <-ctx.Done():
		return false
	}
}

// twoStageAttempt:一次搜索用的检索词。
type twoStageAttempt struct {
	variant, title, artist string
}

// attempts:这一轮按先后要搜的几种写法(一共四种,所以一轮最多搜四次),跟前面某一次检索词完全相同的跳过。后端自己管
// 换写法的只有第一种。
func (p *twoStageProvider) attempts(base TwoStageQuery, q ProviderQuery) []twoStageAttempt {
	all := []twoStageAttempt{{searchVariantPrimary, base.CleanTitle, base.PrimaryArtist}}
	if !p.cfg.SelfRequery {
		all = append(all,
			twoStageAttempt{searchVariantTitleOnly, base.CleanTitle, ""},
			twoStageAttempt{searchVariantRawTitle, base.Title, ""},
			twoStageAttempt{searchVariantNormalized, twoStageCleanTitle(twoStageSourceTitle(q)), firstCreditedArtist(q.Artist)})
	}
	var out []twoStageAttempt
	for _, a := range all {
		if a.title == "" || slices.ContainsFunc(out, func(b twoStageAttempt) bool { return b.title == a.title && b.artist == a.artist }) {
			continue
		}
		out = append(out, a)
	}
	return out
}

// twoStageSourceTitle:这一轮交给源去搜、去比的歌名。
func twoStageSourceTitle(q ProviderQuery) string {
	if q.SourceTitle != "" {
		return q.SourceTitle
	}
	return q.Title
}

// twoStageCleanTitle:去掉括号段的歌名;整个歌名都在括号里时原样返回。
func twoStageCleanTitle(title string) string {
	if clean := strings.TrimSpace(stripParens(title)); clean != "" {
		return clean
	}
	return strings.TrimSpace(title)
}

// twoStageArtists:把署名拆成歌手名单,第一位照 firstCreditedArtist,保持原来的大小写。
func twoStageArtists(artist string) []string {
	artist = strings.TrimSpace(artist)
	first := firstCreditedArtist(artist)
	if first == "" {
		return []string{}
	}
	out := []string{first}
	rest := strings.TrimPrefix(normalizeArtistCreditHanAnd(artist), first)
	for _, part := range strings.FieldsFunc(rest, isArtistCreditSep) {
		if part = strings.TrimSpace(part); part != "" && !slices.Contains(out, part) {
			out = append(out, part)
		}
	}
	return out
}

// twoStageRound:这一轮是为什么问的。
func twoStageRound(ctx context.Context) string {
	switch {
	case manualLyricSearch(ctx):
		return twoStageRoundManual
	case isPlayerQueueTrack(ctx):
		return twoStageRoundQueue
	case isBackgroundOutbound(ctx):
		return twoStageRoundBackground
	}
	return twoStageRoundPlaying
}

// baseQuery:这一轮查询里每次搜索都一样的部分,和闸对照的那首歌。闸照内置源的口径拿这一轮归一过的写法去比;交给后端的
// 歌名、歌手、专辑是归一之前的写法(这一轮问的就是那组标签时),检索词的第一种写法也照它。
func (p *twoStageProvider) baseQuery(ctx context.Context, q ProviderQuery, env RoundEnv) (TwoStageQuery, twoStageTrack) {
	title := twoStageSourceTitle(q)
	local := twoStageTrack{Title: title, Artist: q.Artist, Album: q.Album, DurationSecs: q.DurationSecs}
	base := TwoStageQuery{Title: title, Artist: q.Artist, Album: q.Album, DurationSecs: q.DurationSecs, Round: twoStageRound(ctx)}
	if oa, ot, oal, ok := searchQueryOriginalFrom(ctx); ok && title == q.Title {
		if qa, qt, qal := searchQueryFields(oa, ot, oal); qa == q.Artist && qt == q.Title && qal == q.Album {
			base.Artist, base.Title, base.Album = oa, ot, oal
		}
	}
	base.CleanTitle, base.PrimaryArtist, base.Artists = twoStageCleanTitle(base.Title), firstCreditedArtist(base.Artist), twoStageArtists(base.Artist)
	// 已知的语种只放进查询,别填进 local.Language:条目里记的可能是台语,或者平台标错的国语,拿去过闸会把对的条目挡掉。
	// 语种版本的判决在排序里做(applyLanguageVersionVerdicts)。见 09 章决策 475。
	base.Language = knownSongLanguageFrom(ctx)
	base.ISRC = twoStageRoundISRC(ctx, q)
	local.ISRC = base.ISRC
	if p.cfg.UILanguage != nil {
		base.UILanguage = p.cfg.UILanguage()
	}
	if p.cfg.TranslationTarget != nil {
		base.TranslationTarget = p.cfg.TranslationTarget()
	}
	if env.ForPlayingTrack && p.cfg.ExternalIDs != nil && len(p.cfg.ExternalIDKeys) > 0 {
		known := p.cfg.ExternalIDs(ctx, q, env, p.cfg.ExternalIDKeys)
		for _, key := range p.cfg.ExternalIDKeys {
			if id := known[key]; id != "" {
				if base.ExternalIDs == nil {
					base.ExternalIDs = map[string]string{}
				}
				base.ExternalIDs[key] = id
			}
		}
	}
	return base, local
}

// peerIDs:这个任务的查询里放哪几个别的来源找到的编号。没声明、这个进程里不给、不是在播的歌时不问,也就不等。
func (p *twoStageProvider) peerIDs(ctx context.Context, env RoundEnv) map[string]string {
	if !env.ForPlayingTrack || p.cfg.PeerIDs == nil || len(p.cfg.PeerIDKeys) == 0 {
		return nil
	}
	known := p.cfg.PeerIDs(ctx, env, p.cfg.PeerIDKeys)
	var ids map[string]string
	for _, key := range p.cfg.PeerIDKeys {
		if id := known[key]; id != "" {
			if ids == nil {
				ids = map[string]string{}
			}
			ids[key] = id
		}
	}
	return ids
}

// refetchRecord:挑中的那一条记成以后能重取的样子。来源没声明修订号、挑中的那份歌词是搜索结果自带的(没走第二段)、
// 条目写不出来时是零值。fetched 是下结论用的那一批,挑法同 concludeTwoStageRound(twoStagePick)。
func (p *twoStageProvider) refetchRecord(fetched []twoStageFetched) lyricsRefetchRecord {
	i := twoStagePick(fetched)
	if i < 0 || p.cfg.RefetchRevision <= 0 || p.cfg.RefetchToken == nil || fetched[i].item.Lyrics != nil {
		return lyricsRefetchRecord{}
	}
	token := p.cfg.RefetchToken(fetched[i].item)
	if token == "" {
		return lyricsRefetchRecord{}
	}
	return lyricsRefetchRecord{Source: p.desc.Name, Item: token, Revision: p.cfg.RefetchRevision}
}

// RefetchRevision:这个来源声明的歌词内容修订号;没声明、或者没给读回条目的办法时是 0(不重取)。
func (p *twoStageProvider) RefetchRevision() int {
	if p.cfg.RefetchItem == nil {
		return 0
	}
	return p.cfg.RefetchRevision
}

// RefetchLyrics 拿缓存条目上记的那一条再取一次歌词,见 refetchTask。取到歌词时 ok 为 true。
func (p *twoStageProvider) RefetchLyrics(parent context.Context, q ProviderQuery, token string) (*LyricsPayload, bool) {
	payload, outcome := p.refetchTask(parent, q, token)
	return payload, outcome.Status == taskFound
}

// refetchTask:一个只有取词、没有搜索的任务。排后台的任务名额、走任务的截止,结束时照常交给 OnTaskEnd;被限流时照常
// 通知后端冷却。不过闸(这一条当时过了闸才被取词),不给平台曲目编号。结论只有找到了(取回来的有歌词)、没找到、
// 和取词那次调用的各种失败;来源不接任务、条目读不回、排不上名额、任务开不了、后端没有第二段时是跳过,没有歌词可交。
func (p *twoStageProvider) refetchTask(parent context.Context, q ProviderQuery, token string) (payload *LyricsPayload, outcome TaskOutcome) {
	outcome = TaskOutcome{Status: taskSkipped}
	if p.RefetchRevision() <= 0 || (p.cfg.Suspended != nil && p.cfg.Suspended()) || (p.cfg.NeedsSetup != nil && p.cfg.NeedsSetup()) {
		return nil, outcome
	}
	item, ok := p.cfg.RefetchItem(token)
	if !ok {
		return nil, outcome
	}
	base, local := p.baseQuery(parent, q, RoundEnv{})
	if local.Title == "" {
		return nil, outcome
	}
	ctx, cancel := context.WithTimeout(parent, p.cfg.Deadline)
	defer cancel()
	release := p.slots.acquire(ctx, true)
	if release == nil {
		return nil, outcome
	}
	defer release()
	if ctx.Err() != nil {
		return nil, outcome
	}
	task, err := p.backend.BeginTask(ctx, local)
	if err != nil {
		return nil, outcome
	}
	defer task.End()
	if p.cfg.OnTaskEnd != nil {
		started := time.Now()
		defer func() {
			p.cfg.OnTaskEnd(twoStageTaskEnd{Outcome: outcome, Upstream: task.Upstream(), Started: started})
		}()
	}
	if !task.CanFetch() {
		return nil, outcome
	}
	base.SearchTitle, base.SearchArtist = base.CleanTitle, base.PrimaryArtist
	base.Attempt = SearchAttempt{Index: 1, Count: 1, Variant: searchVariantPrimary}
	fetched, err := task.Fetch(ctx, &base, item)
	switch {
	case ctx.Err() != nil:
		outcome = TaskOutcome{Status: ctxTaskStatus(ctx)}
	case err != nil:
		se := stageErrorOf(err)
		outcome = TaskOutcome{Status: se.Status, RetryAfterSecs: se.RetryAfterSecs, Throttled: se.Throttled, Fault: se.Fault}
		if se.Status == taskRateLimited && !se.Throttled {
			task.NoteRateLimited(time.Duration(se.RetryAfterSecs) * time.Second)
		}
	case fetched == nil || (!fetched.synced() && !fetched.hasPlain()):
		outcome = TaskOutcome{Status: taskNotFound}
	default:
		return fetched, TaskOutcome{Status: taskFound}
	}
	return nil, outcome
}

// twoStageFetched:取了词的一条和取回来的东西。
type twoStageFetched struct {
	item    TrackItem
	payload *LyricsPayload
	err     *StageError
}

// twoStageRoundResult:一次搜索和它带出来的取词。
type twoStageRoundResult struct {
	// failure:搜索那次调用没成。后端答「没有」不算失败,当成空结果。
	failure *StageError
	// gated:过闸的条目数。
	gated int
	// fetched:按名次,取了词的那几条。
	fetched []twoStageFetched
}

// timeoutFault:任务到了截止时,这一次搜索和取词里有没有一次调用是到截止还没交结果的(后端报的超时带着归因);
// 有就返回它的归因,没有(截止到的时候后端没在被调)返回空串。
func (r twoStageRoundResult) timeoutFault() string {
	if r.failure != nil && r.failure.Status == taskTimeout {
		return r.failure.Fault
	}
	for _, f := range r.fetched {
		if f.err != nil && f.err.Status == taskTimeout && f.err.Fault != "" {
			return f.err.Fault
		}
	}
	return ""
}

// runAttempt:搜一次,过闸,按名次取前几条的歌词。几份取词并发,条目自带歌词的不再取。
func (p *twoStageProvider) runAttempt(ctx context.Context, task SearchFetchTask, local twoStageTrack, q *TwoStageQuery) twoStageRoundResult {
	started := time.Now()
	items, err := task.Search(ctx, q)
	if err != nil {
		if se := stageErrorOf(err); se.Status != taskNotFound {
			if p.cfg.Trace != nil {
				p.cfg.Trace(twoStageAttemptTrace{Query: *q, Local: local, Elapsed: time.Since(started), Failure: se})
			}
			return twoStageRoundResult{failure: se}
		}
		items = nil
	}
	var passed []TrackItem
	for _, item := range items {
		if ok, _ := twoStageGate(local, item); ok {
			passed = append(passed, item)
		}
	}
	round := twoStageRoundResult{gated: len(passed)}
	if !task.CanFetch() {
		passed = slices.DeleteFunc(passed, func(item TrackItem) bool { return item.Lyrics == nil })
	}
	// 对方标了「没有同步歌词」的条目先放一边,一条别的都不剩才回头用它们。
	if synced := slices.DeleteFunc(slices.Clone(passed), func(item TrackItem) bool { return item.HasSynced != nil && !*item.HasSynced }); len(synced) > 0 {
		passed = synced
	}
	passed = passed[:min(len(passed), p.cfg.FetchTop)]
	round.fetched = make([]twoStageFetched, len(passed))
	var wg sync.WaitGroup
	for i, item := range passed {
		round.fetched[i].item = item
		if item.Lyrics != nil {
			round.fetched[i].payload = item.Lyrics
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			payload, err := task.Fetch(ctx, q, item)
			if err != nil {
				round.fetched[i].err = stageErrorOf(err)
				return
			}
			round.fetched[i].payload = payload
		}()
	}
	wg.Wait()
	if p.cfg.Trace != nil {
		p.cfg.Trace(twoStageAttemptTrace{Query: *q, Local: local, Elapsed: time.Since(started), Items: items, Fetched: round.fetched})
	}
	return round
}

// twoStagePick:取了词的几条里挑哪一份。按名次取第一份带同步歌词的;都没有同步的,取第一份纯文本;都没有返回 -1。
func twoStagePick(fetched []twoStageFetched) int {
	for _, want := range []func(*LyricsPayload) bool{(*LyricsPayload).synced, (*LyricsPayload).hasPlain} {
		for i, f := range fetched {
			if f.payload != nil && want(f.payload) {
				return i
			}
		}
	}
	return -1
}

// twoStageFetchFailure:这一轮没成的取词里,给任务定名的那一个:有后端报的超时取它,否则有后端自己出错取它,再否则取名次
// 最前的那个失败。后端答「没有」不算失败;都成了返回 nil。
func twoStageFetchFailure(fetched []twoStageFetched) *StageError {
	for _, status := range []string{taskTimeout, taskPluginError} {
		for _, f := range fetched {
			if f.err != nil && f.err.Status == status {
				return f.err
			}
		}
	}
	for _, f := range fetched {
		if f.err != nil && f.err.Status != taskNotFound {
			return f.err
		}
	}
	return nil
}

// concludeTwoStageRound 给最后一次搜索和它带出来的取词下结论。调用方已经看过任务的 ctx(被取消、到了截止先于这里)。
// 先后是硬约束:
//  1. 搜索那次调用没成,结论就是它的失败。
//  2. 按名次取第一份带同步歌词的;都没有同步的,取第一份纯文本。同一轮里别的取词没成不改这个结论,只记进 SideFailure。
//  3. 没有歌词时,名次最前的那一份标了纯音乐,结论是纯音乐;别的名次标的不认。
//  4. 取词里有一次是后端报的超时,任务按超时记;有一次是后端自己出错,任务按出错记。
//  5. 按名次,交了正文却一行都用不了的,结论是 BAD_RESPONSE;没有这种、取词又有别的失败的,结论是名次最前的那一个失败。
//  6. 剩下的是后端说「没有」或「有歌没词」:名次最前的那一份标了有歌没词才算「有歌没词」,别的名次标的不认。拿这个
//     任务里上游请求的结果核一遍(upstream),至少有一个对方确实答了才照它说的记;一个请求都没发按 SKIPPED,见过
//     429 或者有请求被这个来源自己的闸挡下的按 RATE_LIMITED,其余按 UNAVAILABLE。
//
// 见 09 章决策 405、407、464。
func concludeTwoStageRound(round twoStageRoundResult, upstream []UpstreamAnswer) (SourceResult, TaskOutcome) {
	if round.failure != nil {
		return SourceResult{}, TaskOutcome{Status: round.failure.Status, RetryAfterSecs: round.failure.RetryAfterSecs, Throttled: round.failure.Throttled, Fault: round.failure.Fault}
	}
	failed, side := twoStageFetchFailure(round.fetched), ""
	if failed != nil {
		side = failed.Status
	}
	if i := twoStagePick(round.fetched); i >= 0 {
		return twoStageSourceResult(round.fetched[i].item, round.fetched[i].payload), TaskOutcome{Status: taskFound, SideFailure: side}
	}
	if len(round.fetched) > 0 && round.fetched[0].payload != nil && round.fetched[0].payload.Instrumental {
		top := round.fetched[0].item
		return SourceResult{instrumental: true, matchTitle: top.Title, matchArtist: top.Artist, matchAlbum: top.Album, srcDur: top.DurationSecs},
			TaskOutcome{Status: taskInstrumental, SideFailure: side}
	}
	if failed != nil && (failed.Status == taskTimeout || failed.Status == taskPluginError) {
		return SourceResult{}, TaskOutcome{Status: failed.Status, Fault: failed.Fault}
	}
	if slices.ContainsFunc(round.fetched, func(f twoStageFetched) bool { return f.payload != nil && f.payload.Unusable }) {
		return SourceResult{}, TaskOutcome{Status: taskBadResponse, Fault: taskFaultScript}
	}
	if failed != nil {
		return SourceResult{}, TaskOutcome{Status: failed.Status, RetryAfterSecs: failed.RetryAfterSecs, Throttled: failed.Throttled, Fault: failed.Fault}
	}
	claimed := SourceResult{}
	claim := TaskOutcome{Status: taskNotFound}
	if len(round.fetched) > 0 && round.fetched[0].payload != nil && round.fetched[0].payload.NoLyrics {
		top := round.fetched[0].item
		claimed = SourceResult{trackFoundNoLyrics: true, matchTitle: top.Title, matchArtist: top.Artist, matchAlbum: top.Album, srcDur: top.DurationSecs}
		claim.Status = taskNoLyrics
	}
	if slices.ContainsFunc(upstream, UpstreamAnswer.answered) {
		return claimed, claim
	}
	if len(upstream) == 0 {
		return SourceResult{}, TaskOutcome{Status: taskSkipped, Corrected: true}
	}
	if held, throttled := twoStageThrottledAnswer(upstream); throttled {
		return SourceResult{}, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: held.RetryAfterSecs, Throttled: held.Throttled, Corrected: true}
	}
	return SourceResult{}, TaskOutcome{Status: taskUnavailable, Corrected: true}
}

// twoStageSourceResult 把挑中的那一条和它的歌词摊成 SourceResult。只有纯文本时正文是纯文本、标 plainOnly。
func twoStageSourceResult(item TrackItem, payload *LyricsPayload) SourceResult {
	r := SourceResult{
		matchTitle: item.Title, matchArtist: item.Artist, matchAlbum: item.Album, srcDur: item.DurationSecs,
		isrc: item.ISRC, language: item.Language,
		tr: payload.Translation, trLang: payload.TranslationLang, roma: payload.Romanization,
		songwriters: payload.Songwriters, sourceURL: payload.PageURL,
		matchCover: payload.CoverURL, canonicalArtist: payload.CanonicalArtist,
	}
	if payload.synced() {
		r.lyr, r.yrc, r.bg = payload.Lines, payload.YRC, payload.Background
		return r
	}
	r.lyr, r.plainOnly = payload.Plain, true
	return r
}
