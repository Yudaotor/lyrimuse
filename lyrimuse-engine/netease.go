package main

import (
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"log"
	"math"
	neturl "net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

type neteaseInfo struct {
	Cover, SongURL, Lyrics, Trans, Roma, YRC string
	// DurationSecs:网易云曲库里这首歌自报的时长(秒),0=没拿到。透传给
	// 候选(sourceReportedDurationSecs);参与打分,见
	// match.go:sourceDurationMismatchPenalty。
	DurationSecs float64
	// Artist 是网易云曲库里这首歌的官方歌手名(单一歌手才填,合唱/多歌手曲目留空——
	// 避免把本地"歌手A & 歌手B"的联合署名压缩成只剩其中一个)。用于统一同一歌手在历史
	// 记录里时而中文时而英文、时而全大写的写法(如 PRINCE/Prince、David Tao/陶喆)。
	Artist string
	// Title/Album 是这首歌在网易云曲库里实际匹配到的歌名/专辑名,取自 pick() 选中的
	// chosen(候选 neSong)。主要给"搜索候选歌词"弹窗展示用(用户想知道这个候选具体
	// 对应哪首歌/哪张专辑,不是只看"netease"这个来源名);Album 另外**参与封面选源**
	// (见 enrich.go 的 preferAppleCoverOverNetease:网易云这张封面属于另一次发行时,
	// 改用 Apple 那张对得上专辑的)—— 但两者都不参与 pick() 自己的匹配/打分。
	// 跟 Artist 不同,这两个字段不做"是否单一歌手"之类的过滤,原样如实展示网易云曲库
	// 里的名字。
	Title, Album string
	// SongID 是这首歌在网易云的 id,0=没拿到。给 amll-ttml-db 按 ID 直取歌词用
	// (见 amllttml.go)——那个库的目录就是按平台音乐 ID 命名的。
	SongID int64
	// FromLocalClient:这条曲目的身份(songID)读自网易云客户端本地曲库(neteaseLocalSong),
	// 不是搜索挑出来的。透传给 lyricCandidate.identityFromLocalClient,是同源加权的准入条件
	// 之一 —— 歌词正文仍然联网取,但"是哪首歌"这一步没经过 pick() 的挑选。
	FromLocalClient bool
	// AlbumID 是 Album 那张专辑在网易云的 id,0=没拿到。只给同专辑预取用
	// (见 neteaseAlbumTracks)。跟 Title/Album 一样取自 pick() 选中的 chosen。
	AlbumID int64
	// PureMusic:网易云明确说这首歌是**纯音乐**。
	//
	// 歌词接口对纯音乐会在顶层给 `pureMusic: true`,正文则是署名行(作曲、吉他、母带、OP/SP……)加一行
	// 「纯音乐,请欣赏」占位。正文只有署名和占位时不存进 Lyrics(署名多的占位过得了 isTimedLRC 的三行门槛,
	// 存进去 instrumentalMarker 就认不出来),网易云不产生候选 —— 而
	// "查过了、确实没有词"和"这首本来就没有词"在 UI 上是两句不同的话(「无歌词」vs
	// 「纯音乐」)。这个字段就是把后者那个明确结论带出来,跟 lrclib 的 instrumental
	// 标记汇到同一处(见 enrich.go 的 instrumentalMarker)。
	PureMusic bool
	// NoVocals:网易云曲目信息里 mark 带「无人声」位(neteaseMarkNoVocals)。纯音乐和伴奏版都带它,所以只在网易云
	// 没交出歌词时当纯音乐依据(instrumentalMarker);有歌词的伴奏版照常用歌词。跟 PureMusic 一样和
	// TrackFoundNoLyrics 互斥。抽样数据见 09 章决策 208。
	NoVocals bool
	// TrackFoundNoLyrics:网易云**曲库里有这首歌**(pick 选中了一条曲目),但歌词接口
	// 回的正文是空的 —— 平台上还没有歌词文本。
	//
	// 跟 PureMusic 是**两个不同的结论**,别合并:PureMusic 是"这首歌本来就没有词"
	// (纯音乐,以后也不会有);这个是"这首歌有词,只是平台还没收录"(新歌很常见,过阵子
	// 往往就补上了)。两者对用户意味着完全不同的下一步 —— 一个是别等了,一个是可以等、
	// 或者自己往 lyrics/ 放一份。判据里因此写死了 `!PureMusic`,两者互斥。
	//
	// 现象:网易云和 QQ 有时**都精准命中了曲目**(歌名/歌手/专辑/时长四项全中,如新发行
	// 曲目 Iris / OLORUNNS 这类),但两家都没有歌词文本,而弹窗显示的是跟"十个源都没搜到
	// 这首歌"一模一样的那句话 —— 匹配明明是对的,用户却完全看不出来,也无从判断该等还是
	// 该自己贴。见 enrich.go 的 noLyricsMarkers。
	TrackFoundNoLyrics bool
	// PlainLyrics:只有不带时间戳的歌词时理好的正文(untimedLyricsText),只给 plainOnly 用;有带时间戳的(Lyrics 非空)
	// 或判成纯音乐时为空。
	PlainLyrics string
}

// neteaseCache 是这个文件自己内部的网络请求结果缓存(避免短时间内重复打网易云的接口),
// 跟 enrichCache(enrich.go)是两回事、各自独立——enrichCache 里一条歌只要解析出结果就
// 永久生效,没有整体过期这回事;这里的 TTL 分级只管"多久内不用重新问网易云要一次数据"。
// 缓存本身是条数封顶的 ttlCache。封面拿到了才算"拿全了"，留满 lyricResultCacheTTL；只拿到 SongURL+Lyrics 但 Cover 仍是空(多半是取封面
// 那次请求单独限流/超时)用短 TTL,让它有机会自愈——否则会永久遮蔽 enrich.go 那边
// backfillPeripheralFields 的外围字段重试(重试时调到这里,却直接命中这份"缺封面"的
// 旧缓存,永远补不回封面)。
const (
	neteaseCacheTTL        = lyricResultCacheTTL
	neteaseCacheTTLNoCover = 10 * time.Minute
)

type neteaseCacheEntry struct {
	info neteaseInfo
	ts   int64
}

var (
	neteaseMu    sync.Mutex
	neteaseCache = newLyricResultCache[neteaseCacheEntry]()

	// neteaseLastFailureMu/neteaseLastFailureReason:诊断用的只读旁路(跟
	// ytmusic.go 的 ytmusicLastFailureReason 同一个思路——不改 neteaseLookup 的返回值
	// 形状,自动解析路径从来不需要"为什么没查到"这个原因,只给设置页"测试这个源"功能多开
	// 一条只读旁路)。 网易云对 405 限流本来就有备用接口兜底(见下面 get 闭包的注释),
	// 这条旁路只在**两个接口同一拍都被限流**这种少见情况下才有机会被读到——多数时候
	// 405 会被兜底吸收,压根不会走到"这个源整体没查到"这一步。
	neteaseLastFailureMu     sync.Mutex
	neteaseLastFailureReason string
)

// neteaseMinIntervalBetweenCalls:网易云按接口端点分桶、按短时间内的请求量限流(见 resolveNeteaseInfo 里 code 守卫那段)。
// 难匹配的歌会触发更多重试轮(换身份再搜、按标题反查),没有全局节流时十几秒内就能连发十几次请求,自己先撞上限流,表现成
// "这首歌搜不到"。这里给所有网易云请求加同一个最小间隔,跟 musicbrainzThrottle(musicbrainz.go)同一个模式;间隔比
// MusicBrainz 的 1.1s 短得多:网易云容忍的请求量宽松得多,只需削掉最密集的那段峰值。
// 测试里由 TestMain 调成 0,测节流本身的用例自己设。
var neteaseMinIntervalBetweenCalls = 250 * time.Millisecond

// neteaseBlockCooldown:探测到网易云在 body 里拒绝请求(限流/风控,见 neteaseReportBlocked)之后,这个端点桶要退避多久才再放行。
// 不退避的话下一次还是按原节奏 250ms 后再发,对着关上的门继续敲,每次撞上去都会把服务端的惩罚窗口续一次。
//
// 退避按端点分桶记(网易云是按端点分桶限流的:同一时刻 /api/search/get/web 被拒、/api/search/get 照常放行),不让整个网易云
// 一起停摆 —— 否则 neteaseSearch "主端点被拒立刻换备用端点"的兜底会被退避一起废掉。
//
// 时长按"这个桶连续被拒几次"指数递增(base → ×2 → … → 上限),该桶有一次请求成功就清零(neteaseReportSuccess)。base 2 分钟、
// 上限 15 分钟取自一份约 25 小时日志的拒绝间隔分布:一半以上的拒绝发生在上一次之后 35 秒内(退避刚满就再撞),真正的恢复
// 窗口是分钟级。数据见 09 章「网易云 405 反复出现」那一节,有新数据再调。
const (
	neteaseBlockCooldownBase = 2 * time.Minute
	neteaseBlockCooldownMax  = 15 * time.Minute
)

var (
	neteaseRateMu        sync.Mutex
	neteaseLastCall      time.Time
	neteaseCooldownUntil = map[string]time.Time{}
	// neteaseBlockStreak:每个端点桶**连续**被拒了几次(成功一次就清零)。指数退避的指数。
	neteaseBlockStreak = map[string]int{}
	// neteaseAnySuccess:这次进程生命周期里,网易云有没有任何一个请求真的成功过。
	// 它不参与节流,只给"该不该把限流当成这个源没给候选的原因"当判据 —— 见
	// neteaseSawSuccessNow 的头注。
	neteaseAnySuccess bool
)

// 网易云搜索的端点桶,按这个顺序试:/api/search/get 首选、/api/search/get/web 兜底,第三条是首选那个接口的 eapi 写法
// (另一条路径,返回结构相同,见 neteasefallback.go 头注)。/web 在服务端的宽容度低一个量级:两个端点请求量同一量级时,
// 拒绝几乎全落在 /web(见 09 章「网易云 405 反复出现」那一节)。响应结构完全一致(result.songs[] 里 name/id/artists/album/duration
// 都在)。兜底那条保留不删:分桶限流的意义就是一条路堵了还有另一条。三处搜索调用点都按这三条的顺序试。
const (
	neteaseSearchEndpointPrimary  = "https://music.163.com/api/search/get"
	neteaseSearchEndpointFallback = "https://music.163.com/api/search/get/web"
	neteaseSearchEndpointEapi     = "https://music.163.com/eapi/search/get"
)

// neteaseEndpointBucket 把请求 URL 归到"网易云按端点分桶限流"的那个桶——只取路径,
// query string 里 type=1/type=10 这类参数不影响服务端按哪个桶计数(实测同一路径下不同 query
// 一起被限、不同路径各自独立限流)。路径里的资源 ID 抹掉(normalizeAuditPath,跟出站闸同一个口径):
// /api/album/123 和 /api/album/456 是同一个接口,按 ID 分桶的话被拒的专辑各退各的,预取下一张照样撞上去。
func neteaseEndpointBucket(rawURL string) string {
	if u, err := neturl.Parse(rawURL); err == nil && u.Path != "" {
		return normalizeAuditPath(u.Path)
	}
	return rawURL
}

// neteaseReportBlocked 供各处"body code 显示被拒绝"的分支调用(见 resolveNeteaseInfo/
// neteaseAlbumTracks/neteaseAlbumIDByName/retryTitleFromArtistSearchDetailed 各自的
// get/fetch 闭包):让 rawURL 对应的端点桶接下来 cooldown 这么久都不再放行
// (neteaseThrottle 里的第二层等待)。同一个桶如果已经在更晚的退避期里(比如短时间内
// 连续被拒两次),只会延长、不会缩短——后到的拒绝信号更新鲜,没理由让它把已经算好的
// 更长退避覆盖成更短的,跟 LastfmRateLimiter.reportThrottled"只可能往后延"同一个理由。
func neteaseReportBlocked(rawURL string, cooldown time.Duration) {
	bucket := neteaseEndpointBucket(rawURL)
	target := time.Now().Add(cooldown)
	neteaseRateMu.Lock()
	if existing, ok := neteaseCooldownUntil[bucket]; !ok || target.After(existing) {
		neteaseCooldownUntil[bucket] = target
	}
	neteaseRateMu.Unlock()
}

// neteaseReportRejected 是各处 get/fetch 闭包真正该调的那个:记一次
// body 层面的拒绝 —— 递增这个桶的连撞计数、按指数算出这次退避多久、写进冷却表,把
// (退避时长, 连撞第几次)交回去给调用方打日志。
//
// 拆成两层而不是直接把指数逻辑塞进 neteaseReportBlocked:后者是"退避到某个时刻"这个
// 纯粹的原语,neteasethrottle_test.go 拿它构造精确的退避场景(毫秒级),指数逻辑混进去
// 就没法再构造了。
//
// 桶还在退避期里时,这次拒绝是退避之前就发出去的请求回来了(或者合并请求的几个调用方拿到同一份应答):不升档、
// 不续期,只交回剩下的时长,同熔断器「冷却期内的余震」那条规矩(sourcebreaker.go)。见 09 章决策 272。
func neteaseReportRejected(rawURL string) (time.Duration, int) {
	bucket := neteaseEndpointBucket(rawURL)
	neteaseRateMu.Lock()
	if until, ok := neteaseCooldownUntil[bucket]; ok && time.Now().Before(until) {
		streak := neteaseBlockStreak[bucket]
		neteaseRateMu.Unlock()
		return time.Until(until), streak
	}
	neteaseBlockStreak[bucket]++
	streak := neteaseBlockStreak[bucket]
	neteaseRateMu.Unlock()
	neteaseReportBlocked(rawURL, neteaseCooldownForStreak(streak))
	return neteaseCooldownForStreak(streak), streak
}

// neteaseCooldownForStreak:连撞第 streak 次该退避多久。base × 2^(streak-1),封顶。
// 移位前必须先卡住 streak:`time.Duration` 是 int64,base(2min=1.2e11ns)左移 30 位
// 就溢出成负数,而负的退避会被 neteaseReportBlocked 算成"已经过期",等于**没有退避**——
// 连撞越多反而越不退避,正好反了。streak ≥ 4 时 base<<3 = 16min 已经超过上限,直接封顶。
func neteaseCooldownForStreak(streak int) time.Duration {
	if streak < 1 {
		streak = 1
	}
	if streak >= 4 {
		return neteaseBlockCooldownMax
	}
	if scaled := neteaseBlockCooldownBase << (streak - 1); scaled < neteaseBlockCooldownMax {
		return scaled
	}
	return neteaseBlockCooldownMax
}

// neteaseReportSuccess:这个桶刚真的答了一次(HTTP 200 且 body 里没有拒绝码)。
// 三件事:①连撞计数清零,下次被拒重新从 base 起算(不然一个桶只会越退越久、永不复原);
// ②顺手清掉这个桶可能残留的冷却标记;③置那个"这次进程里网易云成功过"的全局标记。
func neteaseReportSuccess(rawURL string) {
	bucket := neteaseEndpointBucket(rawURL)
	neteaseRateMu.Lock()
	delete(neteaseBlockStreak, bucket)
	delete(neteaseCooldownUntil, bucket)
	neteaseAnySuccess = true
	neteaseRateMu.Unlock()
}

// neteaseSawSuccessNow:这次进程里网易云有没有任何一个请求成功过。只给 `lyricSourceFailureReasons`(搜索候选弹窗的
// 「歌词源可用情况」)和 `test-lyric-sources` 判"要不要把限流当成这个源没给出候选的原因"用:neteaseLastFailureReason 只要
// 进程里出现过一次 code 405 就会被贴上,而首个请求吃 405、换备用端点照常应答的情况很常见,"吃过 405"跟"没给出候选"不是
// 同一件事。只有该源一次都没成功过,才把限流报成原因,否则如实显示"未给出候选"。
func neteaseSawSuccessNow() bool {
	neteaseRateMu.Lock()
	defer neteaseRateMu.Unlock()
	return neteaseAnySuccess
}

// errNeteaseBucketCooling:这个端点桶正在退避期内。neteaseThrottle 立刻返回它,不睡:调用方(retryTitleFromArtistSearchDetailed /
// neteaseAlbumIDByName 等)都是"主端点不行就换备用端点"的两段式写法 ——
//
//	tracks, ok := get(".../api/search/get/web?...")  // 正在被 405 限流的桶
//	if !ok {
//	    tracks, ok = get(".../api/search/get?...")   // 另一个桶,健康,150ms 就回
//	}
//
// 睡满退避期再发的话,每个请求都要白等一整段退避、醒来再被拒一次(还把退避又续上),然后才轮到本来就健康的备用端点,
// 「搜索候选歌词」弹窗因此转过两分钟以上(见 09 章「150 秒 → 6 秒：退避睡满」那一节)。立刻返回对"被限流就别继续敲门"
// 更彻底:退避期内一个请求都不发。250ms 最小间隔那一层照旧睡(它管的是"发得太快",不是"这个桶被拒了"),两层的语义不一样,
// 别一起改。
var errNeteaseBucketCooling = errors.New("netease: endpoint bucket cooling down")

// neteaseThrottle 跟 musicbrainzThrottle 同一个模式:全局锁串行化 + 按需 sleep 补足最小间隔,ctx 取消时提前退出等待
// (不占用这次调用名额,不更新 neteaseLastCall)。rawURL 对应的端点桶在退避期内时立刻返回 errNeteaseBucketCooling。
// 不持锁 sleep:锁内只读/写状态、算出该睡多久,解锁再睡、睡醒回去重新排队;持锁睡的话一个桶的等待会把所有端点(包括没被
// 限流的备用端点、别的接口)一起卡住。
func neteaseThrottle(ctx context.Context, rawURL string) error {
	bucket := neteaseEndpointBucket(rawURL)
	for {
		neteaseRateMu.Lock()
		now := time.Now()
		// 退避期:不睡,直接告诉调用方"这个桶现在别用"。见 errNeteaseBucketCooling。
		if until, ok := neteaseCooldownUntil[bucket]; ok && until.After(now) {
			neteaseRateMu.Unlock()
			return errNeteaseBucketCooling
		}
		wait := neteaseMinIntervalBetweenCalls - now.Sub(neteaseLastCall)
		if wait <= 0 {
			neteaseLastCall = now
			neteaseRateMu.Unlock()
			return nil
		}
		neteaseRateMu.Unlock()
		select {
		case <-time.After(wait):
			// 睡醒了不代表这个名额一定还留着(别的调用者可能抢先拿走了、或者这期间这个桶
			// 被拒绝标记进了退避),回到循环开头重新读一次最新状态、重新排队,不假设睡完
			// 这一段就一定能通过。
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

func neteaseSetLastFailureReason(reason string) {
	neteaseLastFailureMu.Lock()
	neteaseLastFailureReason = reason
	neteaseLastFailureMu.Unlock()
}

// neteaseLastFailureReasonNow 供 test-lyric-sources 用——本次进程里最近一次识别出的
// 具体失败原因,识别不出就是空串。
func neteaseLastFailureReasonNow() string {
	neteaseLastFailureMu.Lock()
	defer neteaseLastFailureMu.Unlock()
	return neteaseLastFailureReason
}

// neteaseProvider 把 neteaseLookup 接到 LyricProvider 上。结果整份在 ne 里:歌词之外,这次查询顺带的封面、「网易云」链接、
// 规范歌手名也在(要 privPeripheral),源名由调度填(runLyricProvider)。查完把曲目 id 递给等它的源,没查到递空串。
type neteaseProvider struct{ desc *ProviderDescriptor }

func (p neteaseProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure:限流(405)的原因只置不清,这个进程里它只要成功答过一次就不报:吃过一次 405 跟「这个源没给出候选」
// 是两件事(neteaseSawSuccessNow)。补查轮照问它:限流过一会儿就好,不算跟检索词无关的失败。
func (p neteaseProvider) DiagnosedFailure() string {
	if neteaseSawSuccessNow() {
		return ""
	}
	return neteaseLastFailureReasonNow()
}

// HintsNoVocals:网易云在放时,客户端曲库里这一条带无人声位(PreSearchNoVocalsHinter)。
func (p neteaseProvider) HintsNoVocals(q ProviderQuery) bool {
	if playingPlayer() != playerNetease {
		return false
	}
	t, ok := neteaseLocalEntry(context.Background(), q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return ok && t.Mark&neteaseMarkNoVocals != 0
}

func (p neteaseProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	info := neteaseLookup(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	env.PublishTrackID(neteaseAMLLTrackID(info, q.DurationSecs))
	return SourceResult{ne: info}
}

// neteaseAMLLTrackID:递给 AMLL 的曲目 ID,没搜到时是空串。挑中那条自报的时长跟本地对不上 sourceDurationFits 时是另一次录音,
// AMLL 按它的 ID 取到的是那一版的词,却会顶着本地的歌名专辑去打分,也递空串;网易云自己交不交词不受影响。见 09 章决策 466。
func neteaseAMLLTrackID(info neteaseInfo, localSecs float64) string {
	if info.SongID <= 0 {
		return ""
	}
	if !sourceDurationFits(localSecs, info.DurationSecs) {
		log.Printf("lyrics: netease %d reports %.1fs against local %.1fs — another recording, id not handed to amll", info.SongID, info.DurationSecs, localSecs)
		return ""
	}
	return strconv.FormatInt(info.SongID, 10)
}

// unpackNeteaseResult 是网易云的 CandidateAssembly.Unpack:把 ne 上排序要读的内容摊到公共栏上。带时间轴的正文和不带
// 时间戳的正文是两栏(lyr / untimed),装候选时二选一;PureMusic、NoVocals 分别是「源明说纯音乐」「曲目信息说没有人声」。
// 公共栏上原有的值一律以 ne 为准。
func unpackNeteaseResult(r lyricSourceResult) lyricSourceResult {
	ne := r.ne
	r.lyr, r.yrc, r.tr, r.roma, r.untimed = ne.Lyrics, ne.YRC, ne.Trans, ne.Roma, ne.PlainLyrics
	r.matchTitle, r.matchArtist, r.matchAlbum, r.matchCover = ne.Title, ne.Artist, ne.Album, ne.Cover
	r.srcDur, r.identityFromLocalClient = ne.DurationSecs, ne.FromLocalClient
	r.instrumental, r.noVocals, r.trackFoundNoLyrics = ne.PureMusic, ne.NoVocals, ne.TrackFoundNoLyrics
	return r
}

// neteaseLookup returns a China-reachable album cover URL (p*.music.126.net) and
// the NetEase song page URL for a track. The album is used to disambiguate: the
// same song appears on many NetEase albums (originals, compilations, "This Is
// It"…), so picking songs[0] blindly grabs the wrong cover. Cached per
// artist|title|album; only cached once the song id is found.
func neteaseLookup(ctx context.Context, artist, title, album string, durationSecs float64) neteaseInfo {
	return withholdImpersonatorRiddenIdentity(artist, neteaseLookupAll(ctx, artist, title, album, durationSecs))
}

// neteaseCachedLookup 只读 neteaseLookupAll 的缓存、不发请求,不看缓存 key 里时长那一段(取还在有效期里的、key 最小的
// 那条),出口同 neteaseLookup 按艺人扣字段。给专辑预取用:当前这首刚按真实时长解析过,预取却不知道时长,按时长 0 的 key
// 永远命中不了 —— 每换一张专辑就要白发一整套网易云请求(网易云最容易被限流),时长锚定档又关着,正常播放时靠锚定档才找到的
// 曲目也拿不到 AlbumID。
func neteaseCachedLookup(artist, title, album string) (neteaseInfo, bool) {
	prefix := artist + "|" + title + "|" + album + "|"
	now := time.Now().Unix()
	neteaseMu.Lock()
	bestKey := ""
	var best neteaseInfo
	for k, e := range neteaseCache.snapshot() {
		if !strings.HasPrefix(k, prefix) {
			continue
		}
		ttl := int64(neteaseCacheTTL / time.Second)
		if e.info.Cover == "" {
			ttl = int64(neteaseCacheTTLNoCover / time.Second)
		}
		if now-e.ts >= ttl {
			continue
		}
		if bestKey == "" || k < bestKey {
			bestKey, best = k, e.info
		}
	}
	neteaseMu.Unlock()
	if bestKey == "" {
		return neteaseInfo{}, false
	}
	return withholdImpersonatorRiddenIdentity(artist, best), true
}

// withholdImpersonatorRiddenIdentity 对"版权整体下架、曲库里只剩仿冒号"的艺人(见 isNeteaseImpersonatorRidden)只保留歌词族
// 字段,把身份/封面/跳转链接/专辑 id 全部扣下:Cover 空 → 不写 CoverSource/CoverAlbum;AlbumID=0 → 专辑预取早退;SongURL 空 →
// 不写 NeteaseURL;Artist 空 → canonical_artist 走其它链路。歌词照常进入全源打分。见 09 章决策 12。
//
// 身份/封面不信:仿冒号能把歌名、专辑名、时长一字不差地抄成目标曲目,pick() 的标题/歌手名校验对这类艺人天然拦不住
// (见 isNeteaseImpersonatorRidden 注释)。采信它的署名就等于把仿冒号的名字写进 canonical_artist,采信它的封面就是挂错图。
//
// 歌词可以放行:歌词是按 songID 挂在网易云歌词库上的,跟"这条曲目记录是谁传的"是两回事;歌词候选另有一整套跟来源无关的
// 防线(lyricTitleAccepted + 歌手闸 + 版本限定词 -600 + 时长 -700/-500 + 语言闸 + creditOnly 闸 + 跨源共识),错版本的歌词
// 在打分层就会掉下去。整源跳过的代价是这位艺人的每一首歌都先天少一个源,而网易云恰好是少数同时供逐字 YRC、社区译文和
// 罗马音的那个。
func withholdImpersonatorRiddenIdentity(artist string, info neteaseInfo) neteaseInfo {
	if !isNeteaseImpersonatorRidden(artist) {
		return info
	}
	// Title/Album/DurationSecs 一并留下:它们是这条候选的**自证元数据**,正是版本限定词
	// (versionTagsMismatch)、专辑亲和(albumScore)、时长吻合那几道打分闸的输入 —— 扣掉
	// 它们等于把放行歌词之后唯一的把关依据也一起拿走。Album 虽然也参与封面选源,但那条
	// 路径以 Cover 非空为前提(见 enrich.go 里 e.CoverAlbum 的写入),Cover 已经扣掉了。
	//
	// PureMusic / NoVocals 不留:纯音乐标记是"这首歌本来就没词"的结论,由它写进条目会挡掉后续重搜
	// (见 needsLyricsFirstFill),而这类艺人的曲库记录本身就不可信,不该拿它下这种结论。
	//
	// SongID 留下:它跟 Lyrics/Trans/Roma/YRC 同属**歌词族**。这个函数开头那段注释自己
	// 写了理由 —— "歌词是按 songID 挂在网易云歌词库上的,跟这条曲目记录是谁传的是两回事"。
	// 它的唯一用途是拿去 amll-ttml-db 按 ID 直取(见 amllttml.go),而那边命不命中由那个
	// 库自己说了算:仿冒条目的 id 在人工提交的 amll 库里查不到,直接 404。
	return neteaseInfo{
		Lyrics:       info.Lyrics,
		PlainLyrics:  info.PlainLyrics,
		Trans:        info.Trans,
		Roma:         info.Roma,
		YRC:          info.YRC,
		SongID:       info.SongID,
		Title:        info.Title,
		Album:        info.Album,
		DurationSecs: info.DurationSecs,
	}
}

// neteaseLookupAll 是不分艺人、如实返回网易云这一趟查到的全部字段的内层实现。
// 调用方一律走 neteaseLookup(它在出口按艺人扣字段),不要直接调这个。
//
// durationSecs:本地真实曲长(秒),给 pick() 的时长锚定档用(见 pick 头注),不知道就传 0
// (锚定档关闭)。它参与缓存 key —— 否则预取路径
// (传 0)先跑,缓存住一个没经过锚定的结果,真播放那次(带时长)命中同一个 key,锚定档
// 永远轮不到生效,直到这份缓存过期。
func neteaseLookupAll(ctx context.Context, artist, title, album string, durationSecs float64) neteaseInfo {
	if title == "" {
		return neteaseInfo{}
	}
	key := artist + "|" + title + "|" + album + "|" + strconv.Itoa(int(durationSecs))
	now := time.Now().Unix()
	neteaseMu.Lock()
	e, cached := neteaseCache.get(key)
	neteaseMu.Unlock()
	// bypassed:缓存那份还有效,只是这一轮要按本机身份重走。
	bypassed := false
	if cached {
		ttl := int64(neteaseCacheTTL / time.Second)
		if e.info.Cover == "" {
			ttl = int64(neteaseCacheTTLNoCover / time.Second)
		}
		if now-e.ts < ttl {
			if e.info.FromLocalClient || !neteaseLocalOutranksCached(ctx, artist, title, album, durationSecs) {
				return e.info
			}
			bypassed = true
		}
	}

	ctx, sub := withLyricSubFetch(ctx)
	info := resolveNeteaseInfo(ctx, artist, title, album, durationSecs)
	// 只缓存"拿到实质内容"的结果:找到歌但封面+歌词都空(多半被限流)不缓存,以免遮蔽
	// enrich 的短 TTL 自愈——否则下次重解析命中这份空缓存、永远补不回封面/歌词。
	//
	// 取词、取逐字哪一趟没问成也不缓存(sub.complete,见 lyricsubfetch.go):封面走的是另一个限流桶,常常照样
	// 拿得到,于是一份「有封面、没歌词」的结果会按长的那一档缓存住,网易云这一路(唯一给译文 / 罗马音的源)
	// 在这期间补不回来。
	//
	// 只给歌词的结果(neteaseLyricOnlyPick,没有 SongURL、没有封面)有词就缓存,按没封面那一档的 TTL。
	if (info.Lyrics != "" || info.SongURL != "" && info.Cover != "") && sub.complete(ctx) {
		neteaseMu.Lock()
		neteaseCache.put(key, neteaseCacheEntry{info: info, ts: now})
		neteaseMu.Unlock()
	}
	// 按本机身份重走没取到词(多半被限流):手上那份有词的缓存照用,别让这一轮网易云这一路(唯一给译文 / 罗马音的源)空着。
	if bypassed && e.info.Lyrics != "" && (info.Lyrics == "" || !sub.complete(ctx)) {
		return e.info
	}
	return info
}

// neteaseLocalOutranksCached:缓存里那份的身份是搜出来的,这一轮又是在放的这首、网易云本机认得出它,该重走一遍
// resolveNeteaseInfo(本机认出就不搜,只取词)。见 playingRoundWantsLocalIdentity。
func neteaseLocalOutranksCached(ctx context.Context, artist, title, album string, durationSecs float64) bool {
	if !playingRoundWantsLocalIdentity(ctx) {
		return false
	}
	_, ok := neteaseLocalEntry(ctx, artist, title, album, durationSecs)
	return ok
}

// instrumentalPlaceholderLines:别的语言的纯音乐占位整行(小写)。汽水对纯音乐回的葡语「Apenas melodia」。见 09 章决策 442。
var instrumentalPlaceholderLines = map[string]bool{
	"apenas melodia": true,
}

// danceMusicPlaceholders:QQ 对没有填词的 DJ 舞曲回的占位整行「此歌曲为没有填词的DJ舞曲,请您欣赏」,键是 normLooseUncached
// 归一后的写法(繁简、大小写、空格、标点、全角都折掉),带不带「此歌曲为」「请您欣赏」都认。只认整行:「DJ舞曲」四个字真歌词里会有。
// 「没有填词的口白」不收,那是有声内容。见 09 章决策 540。
var danceMusicPlaceholders = func() map[string]bool {
	set := map[string]bool{}
	for _, head := range []string{"", "此歌曲为"} {
		for _, tail := range []string{"", "请欣赏", "请您欣赏"} {
			set[head+"没有填词的dj舞曲"+tail] = true
		}
	}
	return set
}()

func isDanceMusicPlaceholder(line string) bool {
	return strings.Contains(line, "舞曲") && danceMusicPlaceholders[normLooseUncached(line)]
}

// isInstrumentalPlaceholderLyric 判断这份 lrc 是不是"纯音乐占位"而不是真歌词。网易云和 QQ 音乐都适用:QQ 对纯音乐曲目回的
// 是单行 `[00:00:00]此歌曲为没有填词的纯音乐,请您欣赏`,正文含 neteaseInstrumentalPlaceholderMarker、除它之外没有别的正文行,
// 这个函数直接判 true。
//
// 网易云顶层的 pureMusic 标记是主判据,这个是备份:同一批曲目里有的条目只有正文占位、没有那个顶层字段。
//
// 占位文案复用 match.go 的 neteaseInstrumentalPlaceholderMarker(那边的 isCreditOnlyLRC 拿它判"这份不是真歌词"、直接判废),
// 同一个事实别各写一份。这里做的是另一件事:把"判废"升级成"得出结论"。判据收紧成「整份只有占位 + 可选的署名行」,任何一句
// 真歌词都让它不成立,免得把歌词里恰好唱到"纯音乐"的句子误判。别的语言的占位(instrumentalPlaceholderLines)和 DJ 舞曲的占位(danceMusicPlaceholders)
// 要整行相同才算。
func isInstrumentalPlaceholderLyric(lrc string) bool {
	if strings.TrimSpace(lrc) == "" {
		return false
	}
	hasPlaceholder := false
	for _, line := range strings.Split(lrc, "\n") {
		body := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if body == "" {
			continue
		}
		if strings.Contains(body, neteaseInstrumentalPlaceholderMarker) || instrumentalPlaceholderLines[strings.ToLower(body)] ||
			isDanceMusicPlaceholder(body) {
			hasPlaceholder = true
			continue
		}
		// 署名行(作曲/作词/编曲…)允许共存 —— 纯音乐条目基本都带一行作曲。用判只剩署名的那一套:`吉他 : X`、`OP : X`、
		// `作曲/编曲 : X` 这类排版严格版认不出,会让带完整职员表的占位判不成纯音乐。
		if isCreditTableLine(body, nil) {
			continue
		}
		return false // 有真正的歌词内容
	}
	return hasPlaceholder
}

// stripNeteaseEscapedApostrophes 清掉网易云 lyric/tlyric/romalrc/yrc 接口里一小撮曲目
// 自带的字面 `\'`(反斜杠+英文引号两个字符,不是 JSON 转义——json.Unmarshal 早就完成了
// 正常解码,这是网易云自己数据库里躺着的脏数据),避免反斜杠直接显示在歌词里(如
// It\'s / Can\'t 这类撇号)。全量按来源分组核实过:是网易云这一个源的孤立脏数据
// (只出现在英文歌词行、反斜杠紧贴撇号),其它源零命中,不是本仓转义/反转义链路的
// bug,所以固定替换反斜杠+撇号这一种组合就够,不用做成通用的转义清洗器。
func stripNeteaseEscapedApostrophes(s string) string {
	if !strings.Contains(s, `\'`) {
		return s
	}
	return strings.ReplaceAll(s, `\'`, "'")
}

// neSearchSong 是网易云 /api/search 返回的一条歌曲(只声明用得上的字段)。从
// resolveNeteaseInfo 的局部类型提到包级,跟 neteasePickSong 一起——理由见那边。
type neSearchSong struct {
	ID      int64  `json:"id"`
	Name    string `json:"name"`
	Artists []struct {
		Name string `json:"name"`
	} `json:"artists"`
	Album struct {
		Name string `json:"name"`
		// ID:专辑 id。给"提前解析同专辑其它曲目"用 —— 拿的是 **pick() 选中的这首歌
		// 自己所属**的专辑,不是拿专辑名去另搜一次,所以天然不会撞上同名专辑/精选集
		// (按专辑名搜常常前几条全是套装、精选集,原专辑排到十几条之后)。
		ID int64 `json:"id"`
		// PicID / PicURL:专辑封面。search/get 只给 picId(地址由 neteasePicURL 算),cloudsearch 直接给 picUrl。
		PicID  int64  `json:"picId"`
		PicURL string `json:"picUrl"`
	} `json:"album"`
	// Duration:搜索结果自带的曲长(毫秒)。透传给候选,不参与本文件内的任何挑选逻辑。
	Duration float64 `json:"duration"`
	// Mark:曲目属性位。只读 neteaseMarkNoVocals 这一位,见 neteaseInfo.NoVocals。
	Mark int64 `json:"mark"`
}

// neteaseMarkNoVocals 是曲目 mark 里的「无人声」位。搜索接口、/api/v3/song/detail 和本地客户端曲库里是同一个字段。
const neteaseMarkNoVocals = 1 << 17

// neteasePickSong 从一批搜索结果里挑出"就是本地这首歌"的那条;挑不出返回 nil。原是
// resolveNeteaseInfo 里的 pick 闭包,原样提成包级纯函数,让检索层金标
// (lyricsgolden_search_test.go)能拿真实搜索结果直接喂它——跟 enrich.go 的
// rankLyricSourceResults 同一个理由:测试跑生产同一份代码,不重抄骨架。判据与分层的
// 来龙去脉见下面各段注释(逐字原文搬入,一字未改)。
func neteasePickSong(songs []neSearchSong, artist, title, album string, durationSecs float64) *neSearchSong {
	type cand struct {
		s  *neSearchSong
		sc int
	}
	var numberCands, exactCands, looseCands []cand
	for i := range songs {
		s := &songs[i]
		if !lyricTitleAccepted(s.Name, title) {
			continue
		}
		artistMatch := false
		for _, a := range s.Artists {
			if neteaseArtistMatches(a.Name, artist) {
				artistMatch = true
				break
			}
		}
		if !artistMatch {
			continue
		}
		sc := albumScore(s.Album.Name, album)
		switch {
		case lyricTitleSameNumber(s.Name, title):
			numberCands = append(numberCands, cand{s, sc})
		case lyricTitleSameName(s.Name, title):
			exactCands = append(exactCands, cand{s, sc})
		default:
			looseCands = append(looseCands, cand{s, sc})
		}
	}
	// 时长+专辑锚定档,排在既有分层之前:曲库里混着同一首歌的多个实体版本时,"精确同名优先"这条排序对「源平台在曲名里
	// 多标注了演奏方式」的正确版本是盲的 —— 本地「X (Live)」,网易云的正确版本叫「X(Acoustic Piano)(Live)」,
	// 专辑对、自报时长与本地逐位吻合,却因为标题不精确落进 looseCands,被几条错场次的精确同名压住。时长 ≤1% 是"同一次录音"
	// 最硬的证据(第 14 条三角判据同一档)。见 09 章决策 33。
	//
	// 判据(全部成立才接管):①sameRecordingDespiteVersionTags 四道门(时长 ≤1% +
	// 专辑亲和 + 不缺本地限定词 + 多出的词全在 acoustic 家族白名单 —— 伴奏/粤语/国语
	// 这类"时长相同但确是另一次录音"的词永不锚定,见 match.go 那边的注释);
	// ②它的专辑分**严格高于**其它全部已通过校验的候选(证据必须是"唯独它对得上",
	// 不是"大家都差不多");③锚定候选唯一(两条都满足①且专辑分打平 → 有歧义,放弃)。
	// durationSecs 未知(=0,预取路径)时整档关闭。
	if durationSecs > 0 {
		all := append(append(append([]cand{}, numberCands...), exactCands...), looseCands...)
		var anchor *neSearchSong
		anchorSc := -1
		for _, c := range all {
			if !sameRecordingDespiteVersionTags(title, album, durationSecs, c.s.Name, c.s.Album.Name, c.s.Duration/1000) {
				continue
			}
			switch {
			case c.sc > anchorSc:
				anchor, anchorSc = c.s, c.sc
			case c.sc == anchorSc:
				anchor = nil // 两条锚定候选专辑分打平,有歧义,这一档整体放弃
			}
		}
		if anchor != nil && anchorSc >= 1 {
			strictlyHighest := true
			for _, c := range all {
				if c.s != anchor && c.sc >= anchorSc {
					strictlyHighest = false
					break
				}
			}
			if strictlyHighest {
				return anchor
			}
		}
	}
	// strict:looseCands 传 true——这批候选标题本身就带着"(Extended)"/"(Live)"/
	// "(Instrumental)"这类版本限定词,天然就是"另一个版本",唯一候选也不能免检直接信。
	// exactCands 传 false,保留"唯一精确同名候选、专辑名对不上也认"的既有行为,不能收紧。
	bestOf := func(cands []cand, strict bool) *neSearchSong {
		if len(cands) == 1 && !(strict && album != "" && cands[0].sc == 0) {
			return cands[0].s // 唯一候选,没有歧义,直接信
		}
		// 多条候选(有歧义)→ 要求专辑分>0 才采信,选分最高的;都是0就整体放弃。
		var best *neSearchSong
		bestSc := 0
		for _, c := range cands {
			if album != "" && c.sc == 0 {
				continue
			}
			if best == nil || c.sc > bestSc {
				best, bestSc = c.s, c.sc
			}
		}
		return best
	}
	// exactCands 优先,但优先到"没有 bestOf 选得出的"时不能直接放弃返回 nil——网易云上
	// 常年混着跟目标专辑无关、却标题恰好逐字同名的现场/盗版录音,这类候选一多就会让
	// exactCands 内部因"有歧义+都对不上专辑"被 bestOf 拒绝返回 nil;但 looseCands 里
	// 那条真正官方专辑版本(标题带"(Remaster)"等后缀、专辑分却明确对得上)本来是能唯一
	// 确定的,不该因为 exactCands 抢先返回 nil 就被连带放弃。
	// 本地歌名带编号时,编号也对得上的同名候选(lyricTitleSameNumber)先挑;挑不出来再照常看逐字同名。
	if len(numberCands) > 0 {
		if c := bestOf(numberCands, false); c != nil {
			return c
		}
	}
	if len(exactCands) > 0 {
		if c := bestOf(exactCands, false); c != nil {
			return c
		}
	}
	// looseCands 的"唯一候选直接信"不能像 exactCands 一样无条件生效——"查询词带上
	// 本地专辑名"这条优化(见上面 queries 构造处注释)可能让网易云的搜索排序把其它候选
	// 挤出结果窗口,只剩一条恰好通过标题/歌手校验、实为错误版本的候选,造成"看似唯一、
	// 其实只是被这次查询词意外筛剩下"的假象。looseCands 天然都是"标题带版本限定词"的
	// 候选(不然早被分进 exactCands 了),比 exactCands 更容易出现这种假象,所以收紧成
	// "本地有专辑名时,唯一候选也必须专辑分>0 才采信",专辑分对不上就整体放弃、交给
	// QQ 音乐兜底(宁可没有,也不要错,跟这个函数其它几处判断同一个原则)。
	if len(looseCands) > 0 {
		return bestOf(looseCands, true)
	}
	return nil
}

// neteaseLyricOnlyDurationTolerance:只给歌词的候选(neteaseLyricOnlyPick)自报时长跟本地差多少以内才收。比打分层
// 的 12% 严得多:没有专辑佐证时只剩时长能分出剪辑版和专辑版,两者歌词相同、行时间却会错开。
const neteaseLyricOnlyDurationTolerance = 0.03

// neteaseArtistMatches:网易云认身份时的歌手比对 —— 挑歌(封面、链接、专辑 id 跟着这一条走)、只给歌词的兜底、规范署名、
// 按专辑名找专辑、按歌手搜反查曲名、专辑曲目锚定。在 artistMatches 之上,「中文名 英文名」连写的署名汉字那段
// (bilingualHanPart)也算同一个人。只给网易云用,别的源的歌词闸别换成它,见 09 章决策 180。
func neteaseArtistMatches(name, artist string) bool {
	if artistMatches(name, artist) {
		return true
	}
	if h := bilingualHanPart(artist); h != "" && artistMatches(name, h) {
		return true
	}
	h := bilingualHanPart(name)
	return h != "" && artistMatches(h, artist)
}

// neteaseArtistCredit:一首歌的几位歌手拼成一条署名。
func neteaseArtistCredit(artists []struct {
	Name string `json:"name"`
}) string {
	names := make([]string, 0, len(artists))
	for _, a := range artists {
		names = append(names, a.Name)
	}
	return strings.Join(names, "/")
}

// neteaseLyricOnlyPick:neteasePickSong 挑不出(同名候选都对不上专辑、身份有歧义,或歌手写法对不上)时,给歌词用的
// 候选。只放行歌词:调用方不拿它给封面、链接、歌手名、专辑 id,那几样判的是身份,照旧宁缺毋滥。判据:歌名闸 +
// (歌手对得上,或收紧版三角验证 lyricRecordingTriangleMatchesGuarded)+ 版本闸 + 自报时长差在
// neteaseLyricOnlyDurationTolerance 以内;时长最贴近的胜出,打平取搜索排在前面的。本地时长未知时不给。
// 见 09 章决策 143。
func neteaseLyricOnlyPick(songs []neSearchSong, artist, title, album string, durationSecs float64) *neSearchSong {
	if durationSecs <= 0 {
		return nil
	}
	// 本地歌名「X - 宣传语」(「X - 电影《Y》主题曲」)在网易云上常只叫 X:歌名闸也认去掉最后一个「 - 」尾段的写法。
	// 版本闸仍按完整的本地歌名判,尾段里的 Live 之类照样拦。
	head := title
	if i := strings.LastIndex(title, " - "); i > 0 {
		head = strings.TrimSpace(title[:i])
	}
	var best *neSearchSong
	bestDiff := math.Inf(1)
	for i := range songs {
		s := &songs[i]
		d := s.Duration / 1000
		titleOK := lyricTitleAccepted(s.Name, title) || (head != title && lyricTitleAccepted(s.Name, head))
		if d <= 0 || !titleOK || versionTagsRejected(artist, title, album, durationSecs, neteaseArtistCredit(s.Artists), s.Name, s.Album.Name, d) {
			continue
		}
		diff := math.Abs(d-durationSecs) / durationSecs
		if diff > neteaseLyricOnlyDurationTolerance {
			continue
		}
		names := make([]string, 0, len(s.Artists))
		matched := false
		for _, a := range s.Artists {
			names = append(names, a.Name)
			matched = matched || neteaseArtistMatches(a.Name, artist)
		}
		if !matched && !lyricRecordingTriangleMatchesGuarded(s.Name, s.Album.Name, strings.Join(names, "/"), d, title, album, artist, durationSecs) {
			continue
		}
		if diff < bestDiff {
			best, bestDiff = s, diff
		}
	}
	return best
}

// neteaseLyricSiblingMaxFetches:挑中的那条没挂歌词时,最多再为几条兄弟条目取词。
const neteaseLyricSiblingMaxFetches = 2

// neteaseLyricSiblingMaxDiffMs:兄弟条目跟挑中那条的自报时长最多差多少毫秒。
const neteaseLyricSiblingMaxDiffMs = 500

// neteaseLyricSiblings:挑中的那条(chosen)在网易云上没挂歌词时,同一批搜索结果里可能是同一段录音的别的条目(原专辑、
// OST 分批发行、精选集各一条)。判据:跟 chosen 逐字同名(lyricTitleSameName)、有一位歌手过 neteaseArtistMatches、
// 按本地歌名、专辑和时长 durationSecs 过版本闸(versionTagsRejected)、没有无人声标记、自报时长跟 chosen 差不超过
// neteaseLyricSiblingMaxDiffMs。
// 按时长差从小到大、打平按搜索排序,最多 neteaseLyricSiblingMaxFetches 条。只拿来取歌词,身份、封面、链接照旧用 chosen 的。
// 见 09 章决策 418。
func neteaseLyricSiblings(songs []neSearchSong, chosen *neSearchSong, artist, title, album string, durationSecs float64) []neSearchSong {
	if chosen == nil || chosen.Duration <= 0 {
		return nil
	}
	type sibling struct {
		s    neSearchSong
		diff float64
	}
	var found []sibling
	seen := map[int64]bool{chosen.ID: true}
	for _, s := range songs {
		if seen[s.ID] || s.ID <= 0 || s.Duration <= 0 {
			continue
		}
		diff := math.Abs(s.Duration - chosen.Duration)
		if diff > neteaseLyricSiblingMaxDiffMs || s.Mark&neteaseMarkNoVocals != 0 || !lyricTitleSameName(s.Name, chosen.Name) ||
			versionTagsRejected(artist, title, album, durationSecs, neteaseArtistCredit(s.Artists), s.Name, s.Album.Name, s.Duration/1000) {
			continue
		}
		matched := false
		for _, a := range s.Artists {
			if neteaseArtistMatches(a.Name, artist) {
				matched = true
				break
			}
		}
		if !matched {
			continue
		}
		seen[s.ID] = true
		found = append(found, sibling{s, diff})
	}
	sort.SliceStable(found, func(i, j int) bool { return found[i].diff < found[j].diff })
	if len(found) > neteaseLyricSiblingMaxFetches {
		found = found[:neteaseLyricSiblingMaxFetches]
	}
	out := make([]neSearchSong, 0, len(found))
	for _, f := range found {
		out = append(out, f.s)
	}
	return out
}

// neteaseLyricsMissing:取回来的这一份算不算「这条曲目没挂歌词」:正文只有署名(有曲无词),或者网易云标了 uncollected
// 且正文没有带时间的整行。判成纯音乐(pureMusic 或占位正文)的不算,那是另一个结论。
func neteaseLyricsMissing(lrc string, pureMusic, uncollected bool) bool {
	if pureMusic || isInstrumentalPlaceholderLyric(lrc) {
		return false
	}
	return isCreditOnlyLRC(lrc) || uncollected && !isTimedLRC(lrc)
}

// neteaseLyricsUsable:兄弟条目取回来的这一份能不能顶上:有带时间的整行正文,不是只有署名,不是纯音乐。
func neteaseLyricsUsable(lrc string, pureMusic bool) bool {
	return isTimedLRC(lrc) && !isCreditOnlyLRC(lrc) && !pureMusic && !isInstrumentalPlaceholderLyric(lrc)
}

func resolveNeteaseInfo(ctx context.Context, artist, title, album string, durationSecs float64) neteaseInfo {
	// 这一轮的请求共用一个记录:某个请求在每个主机上都是传输层失败时,剩下的都不发(neteaseFetchBody)。
	ctx = withNeteaseRound(ctx)
	get := func(u string, v any) error {
		// 按 neteaseHosts 顺序取,只有没问成才换主机(见 neteasefallback.go)。
		body, err := neteaseFetchBody(ctx, u, "", 4*time.Second)
		if err != nil {
			return err
		}
		// 网易云限流时**照样回 HTTP 200**,把拒绝写在 body 的 code 字段里(实测
		// 短时间内连发几十次搜索之后,/api/search/get/web 稳定返回
		// {"result":{},"code":405},而同一刻 /api/search/get 仍然正常 —— 是按端点分桶的
		// 应用层限流,不是封 IP)。
		//
		// 只看 HTTP 状态码的话,这份响应会被解成"零首歌",跟"这首歌网易云真的没有"完全
		// 分不开。后果不是少一条候选那么轻:这一轮的结果会被**永久缓存**(缓存没有 TTL),
		// 而网易云是唯一提供译文和罗马音的源 —— 一次几分钟的限流,能让那段时间里解析的
		// 歌永远缺译文。当成错误返回之后,这个源就不会被记进 LyricsSourcesSeen,
		// needsLyricsRetry 才有机会在之后重搜(见那边的 missing 判断)。
		var probe struct {
			Code int `json:"code"`
		}
		// code 缺省(有些端点不带这个字段)时是 0,不当作错误。应答体解不开(风控页之类)不算这个桶答了。
		if err := json.Unmarshal(body, &probe); err != nil {
			return err
		}
		if probe.Code != 0 && probe.Code != 200 {
			// body 拒绝一律记日志 + 退避这个端点桶(neteaseReportBlocked),
			// 不只在 code==405 时才留痕——退避这层不需要先搞懂拒绝码具体是什么意思,
			// 任何非 0/200 都当"这个桶该歇一歇"处理,宁可偶尔多等一次没必要的退避,
			// 也不要对着还没搞懂的拒绝码继续按原速撞。
			cooldown, streak := neteaseReportRejected(u)
			log.Printf("netease: %s rejected (code %d), backing off %s (bucket rejected %d times in a row)",
				neteaseEndpointBucket(u), probe.Code, cooldown, streak)
			if probe.Code == 405 {
				// 具体原因,见 neteaseLastFailureReason 声明处注释。
				// 只在确认是这个 code 时才记**具体原因**——其它非零 code 目前没有验证过
				// 具体含义,不编一个没核实过的理由。存的是稳定代码不是文案,见
				// lyricsourcefailure.go 头注,两侧必须同步维护。（上面的退避不受这条限制,
				// 是两件事:退避只需要知道"被拒了",不需要知道"为什么"。）
				neteaseSetLastFailureReason(lyricFailureReasonNeteaseRateLimited)
			}
			return fmt.Errorf("netease api code %d", probe.Code)
		}
		// 走到这儿 = 这个桶真的答了(HTTP 200 且 body 里没有拒绝码):清连撞计数、
		// 记下"这次进程里网易云成功过"。见 neteaseReportSuccess / neteaseSawSuccessNow。
		neteaseReportSuccess(u)
		return json.Unmarshal(body, v)
	}

	// NetEase 搜索对词序/括号噪声敏感:带一堆 (feat.)/(with) 的完整标题常搜不到真曲、
	// 只回一堆热门歌兜底。用去括号标题查,不中再换一个词序(实测 "标题 歌手" 召回更好)。
	//
	// 这里**故意不走 searchTitleVariants**,是唯一一个不走的源 —— 别把它"顺手统一"过去。
	// 那个函数里的"版本限定词 → 原样标题优先"守卫是给 kugou/QQ 准备的,因为
	// 那两个源是**取第一条通过校验的候选就收工**,搜索词一偏就直接定死在错版本上。而下面
	// 的 pick() 是**扫完整页结果(limit=30)再排序挑**(精确同名 exactCands 优先于宽松 looseCands,
	// 再按专辑分),版本选择由排序负责,不依赖搜索词的写法。
	//
	// 改成"版本限定词原样优先"不会让网易云拿到的候选变好,只会白打最多 2 次请求,而网易云恰恰是各源里
	// 最容易被限流的那个(HTTP 200 + body code 405)。
	ct := stripParens(title)
	// ca:去掉艺人标签自带的括号别名再拼进搜索词——本地艺人字段有时是"主名 (罗马化别名)"
	// (YouTube Music 桥接给的常见形态,如
	// "溫嵐 (Landy Wen)"),整串原样拼进网易云的模糊搜索会把召回带偏、搜不到任何候选。
	// 跟 ct 去标题括号是同一个坑、同一个修法。下面 pick() 里的 neteaseArtistMatches 仍然拿
	// **原始** artist 去核验身份(底下的 artistMatches 有 stripParens 的兜底分支,核验不受影响),这里
	// 只改"拿什么去发搜索请求"。
	ca := stripParens(artist)
	var queries []string
	// 老歌撞新翻唱/新演出版本同名时,纯"歌手+标题"召回率不够——真正想要的旧版本可能在
	// NetEase 搜索排名里靠后,掉出 pick() 能看到的候选窗口,导致只看到新版本这一条"唯一
	// 候选"而选错了封面。带上本地专辑名一起查能大幅提升召回排名——只在本地专辑名非空时才
	// 加这条查询、且放在最前面优先尝试,不影响本来就没有专辑信息的情形(如"大鱼"那种本地
	// 专辑名对不上/为空的正常单曲，见 pick 注释)。
	// 专辑名去掉 Apple 的「 - Single」「 - EP」后缀再拼(带着后缀搜回来的是一批名字里带 Single 的无关歌);去掉后跟歌名
	// 相同的整条不加,它跟下一条只差一个重复词。见 09 章决策 418。
	if albumQ := trimSingleOrEPSuffix(album); album != "" && normLoose(albumQ) != normLoose(ct) && normLoose(albumQ) != normLoose(title) {
		queries = append(queries, ca+" "+ct+" "+albumQ)
	}
	queries = append(queries, ca+" "+ct)
	if ct != title {
		queries = append(queries, ca+" "+title) // 保留原始作为补充
	}
	queries = append(queries, ct+" "+ca)
	type neSong = neSearchSong
	// 选谁的封面/链接:同名歌里混着别歌手的翻唱/演奏/卡拉OK/同名他人歌。优先级:
	// ①歌名+歌手都匹配、且专辑分最高(专辑名 loose 相等=100 直接锁定正确专辑版本);
	// ②歌手名跨平台不一致但专辑强匹配(albumScore>0);③都无 → 返回空,不串错歌手。
	// 只信 byArtist(歌手名精确对上),不再有"歌手对不上、专辑名对上就认"的 byAlbum 兜底——
	// 专辑名字段能被仿冒号无成本抄成任意值(比 artistMatches 要防的"歌手名加个符号"更难防),
	// 官方曲库缺失时宁可 pick() 返回空,让 resolveTrackEnrichment 退到 QQ 音乐兜底(QQ 侧
	// 要求歌手名双重精确匹配,见 qqCoverFallback),也不要信一个只凭专辑名认亲的结果。
	// pick 分两步:①先把"歌手真的对上"的候选按标题精确/宽松分两档;②每档内部只有
	// 出现"不止一条"候选时才要求专辑分>0 才采信,单独一条候选时直接信它。
	// 按"是否有歧义"分情况,而不是无脑要求专辑分>0:很多正常单曲在网易云上专辑名字段本就
	// 跟本地(Apple Music)写法不一致、甚至整个空着,这时候只有一条真人候选、没有竞争者,
	// 没道理因为专辑名对不上就弃用。但当同一首歌出现两条以上"歌手都是真人、标题都精确同名"
	// 的候选时,说明网易云上确实存在多个实体版本(旧单曲发行版/后来收录进新专辑的版本等),
	// 这时候才需要专辑分>0 来确认选的是目标专辑对应的版本,选不出来宁可整体放弃、交给
	// QQ 音乐兜底,也不要矮子里拔将军选一个不确定对不对版本的候选。
	pick := func(songs []neSong) *neSong {
		if lyricSearchItemsTap != nil {
			lyricSearchItemsTap("netease", artist, title, album, durationSecs, songs)
		}
		return neteasePickSong(songs, artist, title, album, durationSecs)
	}
	// 仅用于统一"歌手名怎么写"的兜底候选:歌名+专辑名都精确对上(albumScore=200)、且这批
	// 结果里只有唯一一条这样的候选,才采信它的歌手名——即便歌手名字面对不上查询词也认(比如
	// 查询用了罗马化/英文名,网易云库里这首歌记的是中文名)。跟 pick() 分开、绝不影响封面/
	// 歌词选择:那条判定必须先核实歌手名(见 artistMatches 注释——版权下架的艺人满屏都是
	// 仿冒号,专辑名可以被仿冒号随意抄成目标专辑名蒙混过关)。这里放宽的代价只是"历史列表
	// 偶尔显示错一个名字"这种低风险的展示问题,跟"封面选错"不是一个量级,所以能接受;但
	// 仍要求"唯一候选"防止同名同专辑撞车时瞎选一个。繁简转换已下沉到 normLoose/albumScore
	// 本身(见 match.go 的 normLoose 注释),这里不用再手动转一遍。
	nameOnlyMatch := func(songs []neSong) string {
		var found string
		n := 0
		for i := range songs {
			s := &songs[i]
			if !lyricTitleSameName(s.Name, title) || albumScore(s.Album.Name, album) < 200 || len(s.Artists) != 1 {
				continue
			}
			n++
			found = s.Artists[0].Name
		}
		if n == 1 {
			return found
		}
		return ""
	}

	// limit=30:"带专辑名"这条查询词(queries 第一条)对某些歌曲的检索排序反而有害——
	// 正确候选可能压根没出现在其结果里,加大它的 limit 也无济于事;但"不带专辑名"的兜底
	// 查询词(queries 第二条)在 limit=30 时能捞到这条本来就存在、只是排得靠后的正确候选。
	// 不需要为"带专辑名"那条单独做排除/回退,它找不到东西时自然不会返回任何可用候选,
	// 后续查询词的结果照常生效(见下面 chosen 只在 albumScore 更高时才覆盖的逻辑)。
	var chosen *neSong
	var nameOnlyArtist string
	// 先问网易云客户端自己的本地曲库要 songID(neteaselocal.go)——命中就直接当作 pick()
	// 选中的那条,下面整个搜索循环都不跑。省掉的不只是一跳网络:那段搜索是这条源最脆的
	// 地方(按端点分桶的应用层限流、限流时照样回 HTTP 200,见上面 get() 里那段长注释),
	// 而本地给的是客户端为这首歌记下的 songID,不是搜索排序猜出来的最像的那条。
	var fromLocalClient bool
	if local, ok := neteaseLocalSong(ctx, artist, title, album, durationSecs); ok {
		chosen = &local
		// 身份来自客户端曲库记下的 songID,不经搜索 —— 同源加权的准入条件。
		fromLocalClient = true
		// 置空查询词让下面的循环整个跳过 —— queries 在该循环之后不再被使用。
		queries = nil
	} else if keyed, ok := neteaseFileKeySong(ctx, artist, title, durationSecs); ok {
		// 本地文件标签里网易云记下的这首(neteasefilekey.go),同样不经搜索。
		chosen = &keyed
		fromLocalClient = true
		queries = nil
	}
	// allSongs:各条查询词搜回来的全部结果,身份挑不出时给 neteaseLyricOnlyPick 用,挑中的那条没词时给 neteaseLyricSiblings 用。
	var allSongs []neSong
	// searchRound:几条查询词共用,前一条判出网易云确实没有这首时,后面的不再往下退(neteaseSearchPathsIn)。
	var searchRound neteaseSearchRound
	// asked:这一轮已经发过的查询词,挑中的那条没词时的补搜(siblingQuery)问过就不再问。
	asked := map[string]bool{}
	for _, q := range queries {
		asked[q] = true
		songs, err := neteaseSearchSongsIn(&searchRound, get, q)
		if err != nil {
			// 这条查询词没问成(多半是带专辑名、最可能命中对的版本的那条),后面的查询词挑中别的版本时这一份不进缓存
			// (见 lyricsubfetch.go)。
			noteLyricSubFetchFailure(ctx)
			continue
		}
		allSongs = append(allSongs, songs...)
		if c := pick(songs); c != nil {
			// 专辑名完全相等(albumScore=200)已是最优,直接采用;否则继续尝试下个查询看能否
			// 更好——注意 100 分只是"宽松包含"(可能是重发/纪念版),不能当作已经够好而提前退出。
			if chosen == nil || albumScore(c.Album.Name, album) > albumScore(chosen.Album.Name, album) {
				chosen = c
			}
			if albumScore(c.Album.Name, album) >= 200 {
				break
			}
		}
		// 跟 chosen 分支同样的道理(见下方注释):本地标签本来就是多人合credit时不用这条
		// 兜底,避免用只记了其中一位的 NetEase 单曲数据悄悄丢掉本地已经写全的合作者。
		// isNeteaseImpersonatorRidden(artist) 时也跳过——见该函数注释,这类艺人网易云
		// 官方曲库整体缺失,任何"标题+专辑名精确匹配"的候选先天就是仿冒号,nameOnlyMatch
		// 的"歌手名字面对不上也认"这条规则对他们而言等于直接采信仿冒号的署名。
		if nameOnlyArtist == "" && len(artistCreditParts(artist)) < 2 && !isNeteaseImpersonatorRidden(artist) {
			nameOnlyArtist = nameOnlyMatch(songs)
		}
	}
	// 专辑锚定兜底:四条查询词全部无可信匹配 ≠ 网易云没有这首歌 —— 官方老曲目会被 UGC 翻唱/仿冒号从曲目搜索排名里彻底挤出
	// 窗口,而专辑的曲目列表里它就躺着。本地专辑名 + 真实时长都已知时,改走"搜专辑(neteaseAlbumIDByName,neteaseArtistMatches
	// + albumScore>=100 双闸)→ 浏览曲目 → 标题/歌手闸 + 时长唯一锚定"这条不依赖曲目搜索排名的入口,拿曲目 ID 接回既有的取词/
	// 取封面流程。闸门与 pick() 同强度(见 anchorAlbumTrackForLocalTitle 头注),不是放宽。见 09 章决策 35。
	//
	// 不交给 enrich.go 的标题反查轮:那轮能找到同一条曲目,但只把标题文字带出来重搜 —— 标题跟本地 normLoose 相等时重搜轮直接
	// 被"纠正后标题没变化"跳过,就算不跳,拿文字重搜撞的还是同一堵召回墙。ID 在手却只回传文字,正是这条兜底要补的缺口。
	//
	// 成本:仅在"搜索召回已全空 + 本地有专辑名"时多两次网易云请求(搜专辑 + 浏览曲目),走同一个 neteaseThrottle 节流;
	// durationSecs=0(预取路径)时整档关闭,跟 pick() 的时长锚定档同一条纪律。
	if chosen == nil && album != "" && durationSecs > 0 {
		if albumID, found := neteaseAlbumIDByName(ctx, artist, album); found {
			if tracks, ok := neteaseAlbumTracks(ctx, albumID); ok {
				if t, ok := anchorAlbumTrackForLocalTitle(tracks, artist, title, durationSecs); ok {
					var anchored neSong
					anchored.ID = t.neteaseSongID
					anchored.Name = t.title
					anchored.Album.Name = t.neteaseAlbum
					anchored.Album.ID = albumID
					anchored.Duration = t.duration * 1000 // neSong.Duration 是毫秒
					if t.artist != "" {
						anchored.Artists = make([]struct {
							Name string `json:"name"`
						}, 1)
						anchored.Artists[0].Name = t.artist
					}
					chosen = &anchored
				}
			}
		}
	}
	// 身份挑不出时只给歌词(neteaseLyricOnlyPick):不给封面、链接、歌手名、专辑 id。满是仿冒号的歌手不走这条。
	lyricOnly := false
	if chosen == nil && !isNeteaseImpersonatorRidden(artist) {
		if c := neteaseLyricOnlyPick(allSongs, artist, title, album, durationSecs); c != nil {
			chosen, lyricOnly = c, true
		}
	}
	if chosen == nil {
		if nameOnlyArtist != "" {
			return neteaseInfo{Artist: nameOnlyArtist} // 只拿到统一歌手名用的信号,不给封面/歌词
		}
		return neteaseInfo{} // 三种查询都没可信匹配 → 不给封面,别串错歌
	}
	id := chosen.ID
	info := neteaseInfo{
		SongURL:         fmt.Sprintf("https://music.163.com/song?id=%d", id),
		Title:           chosen.Name,
		Album:           chosen.Album.Name,
		AlbumID:         chosen.Album.ID,
		DurationSecs:    chosen.Duration / 1000,
		FromLocalClient: fromLocalClient,
		NoVocals:        chosen.Mark&neteaseMarkNoVocals != 0,
	}
	if lyricOnly {
		info.SongURL, info.AlbumID, info.Artist = "", 0, nameOnlyArtist
	}
	// 只有本地(Apple Music)标签本身就是单一人名(没有 &/、/, 等分隔符)时,才尝试用
	// NetEase 这条数据统一拼写:pick() 选中候选已经证明其中恰好一位通过 neteaseArtistMatches 核实
	// 等于本地这唯一一人,复用那次核实结果统一这一位的写法即可。
	// 但如果本地标签本来就是多人合credit(如「A & The B」),就完全不碰、
	// 让 lbMeta 原样用本地标签——NetEase 对同一张专辑不同曲目的"合credit拆分"口径本就
	// 不统一(有的单曲只记其中一位),拿这种残缺的单曲级别数据去顶替本地已经写全的多人
	// credit,会悄悄丢人。
	if !lyricOnly && len(artistCreditParts(artist)) < 2 {
		for _, a := range chosen.Artists {
			if neteaseArtistMatches(a.Name, artist) {
				info.Artist = a.Name
				break
			}
		}
	}
	var dr struct {
		Songs []struct {
			Album struct {
				PicURL string `json:"picUrl"`
			} `json:"album"`
		} `json:"songs"`
	}
	picURL := ""
	// 只给歌词时不取封面。搜索结果自带封面的(cloudsearch 的 picUrl、search/get 的 picId)不为它另问详情接口。
	if !lyricOnly {
		if picURL = chosen.Album.PicURL; picURL == "" {
			picURL = neteasePicURL(chosen.Album.PicID)
		}
	}
	if !lyricOnly && picURL == "" {
		if err := get(fmt.Sprintf("https://music.163.com/api/song/detail?ids=[%d]", id), &dr); err == nil {
			if len(dr.Songs) > 0 {
				picURL = dr.Songs[0].Album.PicURL
			}
		} else {
			// 老详情接口没问成(或这个桶被拒):退到 v3 详情接口,另一个桶,字段名是 al / ar / dt;
			// 它也没问成时问老详情接口的 eapi 写法(返回结构同 dr)。
			var v3 struct {
				Songs []struct {
					Al struct {
						PicURL string `json:"picUrl"`
					} `json:"al"`
				} `json:"songs"`
			}
			if err := get("https://music.163.com/api/v3/song/detail?c="+neturl.QueryEscape(fmt.Sprintf(`[{"id":%d}]`, id)), &v3); err == nil {
				if len(v3.Songs) > 0 {
					picURL = v3.Songs[0].Al.PicURL
				}
			} else if get(fmt.Sprintf("https://music.163.com/eapi/song/detail?ids=[%d]", id), &dr) == nil && len(dr.Songs) > 0 {
				picURL = dr.Songs[0].Album.PicURL
			}
		}
	}
	if picURL != "" {
		info.Cover = picURL + neteaseCoverQuery
	}
	// 取词:一个 v1 请求拿齐整行(lrc)+ 中文翻译(tlyric)+ 罗马音(romalrc)+ 逐字(yrc,词级,只有部分歌有),
	// 纯音乐标记也在;署名行换回老接口写法(neteaseV1LyricLines)。整行、译文、罗马音三者时间轴对齐;逐字是另一套轴,
	// 断行也不同,不能按时间戳跟整行配对。v1 没问成(或这个桶被拒)时先问 v1 的 eapi 写法(同一份返回),
	// 再不行退到老接口 /api/song/lyric(另一个桶,同一套整行 / 译文 / 罗马音,没有逐字)。见 09 章决策 143。
	// ok=false 表示这次取词请求**根本没成功**(限流/超时/非 200)。必须跟"成功拿到响应、
	// 但正文是空的"分开:后者才是 TrackFoundNoLyrics 说的"平台没有歌词",前者是源故障,
	// 报成"这首歌没词"就是把网络问题栽赃给曲库(deezer.go 头注同理)。
	type neLyricResp struct {
		Lrc struct {
			Lyric string `json:"lyric"`
		} `json:"lrc"`
		Tlyric struct {
			Lyric string `json:"lyric"`
		} `json:"tlyric"`
		Romalrc struct {
			Lyric string `json:"lyric"`
		} `json:"romalrc"`
		Yrc struct {
			Lyric string `json:"lyric"`
		} `json:"yrc"`
		// 纯音乐标记,见 neteaseInfo.PureMusic。
		PureMusic bool `json:"pureMusic"`
		// Uncollected:这一条曲目没挂歌词,同一段录音别的条目可能有(neteaseLyricSiblings)。
		Uncollected bool `json:"uncollected"`
	}
	type neLyricBundle struct {
		lrc, tr, roma, yrc     string
		pureMusic, uncollected bool
	}
	fetchBundle := func(songID int64) (neLyricBundle, bool) {
		for _, base := range []string{"https://music.163.com/api/song/lyric/v1", "https://music.163.com/eapi/song/lyric/v1"} {
			var r neLyricResp
			if err := get(fmt.Sprintf("%s?id=%d&lv=-1&tv=-1&rv=-1&yv=-1", base, songID), &r); err != nil {
				continue
			}
			b := neLyricBundle{
				lrc:         stripNeteaseEscapedApostrophes(neteaseV1LyricLines(r.Lrc.Lyric)),
				tr:          stripNeteaseEscapedApostrophes(neteaseV1LyricLines(r.Tlyric.Lyric)),
				roma:        stripNeteaseEscapedApostrophes(neteaseV1LyricLines(r.Romalrc.Lyric)),
				pureMusic:   r.PureMusic,
				uncollected: r.Uncollected,
			}
			// 逐字不设长度上限(应答体已由 lyricSourceResponseMaxBytes 封顶),长歌的逐字常过 40 KB。见 09 章决策 418。
			if y := stripNeteaseEscapedApostrophes(r.Yrc.Lyric); strings.Contains(y, "[") {
				// 网易云原生逐字也有纯空白的独立词条(实测《SPECIALZ》"U" 60ms 后跟一个 3620ms 的空格),
				// 跟 qrcToYRC / krcToYRC 一样在源头归并,见 yrcwhitespace.go 头注、09 章决策 303。
				b.yrc, _ = yrcMergeWhitespaceTokens(y)
			}
			return b, true
		}
		var r neLyricResp
		if err := get(fmt.Sprintf("https://music.163.com/api/song/lyric?id=%d&lv=-1&kv=-1&tv=-1&rv=-1", songID), &r); err != nil {
			noteLyricSubFetchFailure(ctx)
			return neLyricBundle{}, false
		}
		// 老接口没有逐字:这次的逐字是因为 v1 没问成才缺的,这份结果不进缓存,下次重取。
		noteLyricSubFetchFailure(ctx)
		return neLyricBundle{
			lrc:         stripNeteaseEscapedApostrophes(r.Lrc.Lyric),
			tr:          stripNeteaseEscapedApostrophes(r.Tlyric.Lyric),
			roma:        stripNeteaseEscapedApostrophes(r.Romalrc.Lyric),
			pureMusic:   r.PureMusic,
			uncollected: r.Uncollected,
		}, true
	}
	info.SongID = id
	bundle, lyricFetchOK := fetchBundle(id)
	// 挑中的那条没挂歌词:同一批搜索结果里同一段录音的别的条目(neteaseLyricSiblings)挨个取词,第一份能用的顶上。
	// 只换歌词,SongID、身份、封面、链接照旧是挑中那条的。
	// 这一轮的结果里没有兄弟条目(带专辑名那条一次挑中就收工、本机曲库认出的身份没搜过)时,按「歌手 歌名」补搜一次,
	// 这条检索词这一轮问过就不补。补搜没问成同样不进缓存。见 09 章决策 418。
	if lyricFetchOK && !info.NoVocals && neteaseLyricsMissing(bundle.lrc, bundle.pureMusic, bundle.uncollected) {
		siblings := neteaseLyricSiblings(allSongs, chosen, artist, title, album, durationSecs)
		if siblingQuery := ca + " " + ct; len(siblings) == 0 && !asked[siblingQuery] {
			log.Printf("netease: song %d has no lyrics and no sibling entry in this round's results, searching %q for one", id, siblingQuery)
			if songs, err := neteaseSearchSongs(get, siblingQuery); err == nil {
				siblings = neteaseLyricSiblings(songs, chosen, artist, title, album, durationSecs)
			} else {
				noteLyricSubFetchFailure(ctx)
			}
		}
		for _, s := range siblings {
			if b, ok := fetchBundle(s.ID); ok && neteaseLyricsUsable(b.lrc, b.pureMusic) {
				log.Printf("netease: song %d has no lyrics, using those of song %d (same title, artist and duration)", id, s.ID)
				bundle = b
				break
			}
		}
	}
	lrc, tr, roma, yrc, pureMusic := bundle.lrc, bundle.tr, bundle.roma, bundle.yrc, bundle.pureMusic
	// 纯音乐这个结论跟"有没有可用歌词"分开记:占位正文过不了 isTimedLRC,Lyrics 会留空,
	// 而"留空"本身分不出"这首没词"和"没查到词"。见 neteaseInfo.PureMusic。
	info.PureMusic = pureMusic || isInstrumentalPlaceholderLyric(lrc)
	// "曲库里有这首歌,但平台上没有歌词文本"(见 neteaseInfo.TrackFoundNoLyrics)。
	//
	// 判据是 isCreditOnlyLRC 而**不是** `lrc == ""`:网易云对没有词的歌回的不是空串,而是两行带时间戳的
	// 署名占位(`[00:00.00-1] 作曲 : …` + `[00:00.00-1] 制作人 : …`),按空串判的话这个最典型的形态一条都
	// 认不出来。isCreditOnlyLRC 正是为这种"只有 credit、没有正文"的形态写的,空串也归它(nonCredit=0),
	// 一把尺子两种形态。
	//
	// 反过来也不能用 `!isTimedLRC(lrc)`:那会把"有真词但没时间戳"(纯文本歌词)也算进来,
	// 那种情况平台**是有词的**,只是这条链路用不上它(自动兜底那路会按 plainTextFallback
	// 采纳,见 enrich.go),报成"平台没有歌词"是错的。
	//
	// !info.PureMusic / !info.NoVocals:纯音乐是另一个更强的结论,由 instrumentalMarker 那条路负责,两者互斥。
	//
	// 两个接口对没词的曲目给的都是只有署名的正文(v1 是 JSON 署名行,换回老接口写法之后同形,实测)。
	info.TrackFoundNoLyrics = id > 0 && lyricFetchOK && isCreditOnlyLRC(lrc) && !info.PureMusic && !info.NoVocals
	// 判成纯音乐或没有人声、正文又只有署名和占位时不交歌词,见 neteaseInfo.PureMusic。
	creditOnlyInstrumental := (info.PureMusic || info.NoVocals) && isCreditOnlyLRC(lrc)
	if isTimedLRC(lrc) && !creditOnlyInstrumental {
		info.Lyrics = lrc
		if isTimedLRC(tr) {
			info.Trans = tr
		}
		if isTimedLRC(roma) {
			info.Roma = roma
		}
		info.YRC = yrc // 逐字，无则空串，前端退回行级
	} else if !info.PureMusic {
		info.PlainLyrics = untimedLyricsText(lrc)
	}
	return info
}

// neteaseAlbumTracks 按专辑 id 列出这张专辑的全部曲目,给"提前解析同专辑其它曲目"用。
//
// 必须带 Cookie: os=pc。实测:不带 cookie 时这个端点会**间歇性**返回
// HTTP 200 + body {"code":-462,"message":"请绑定手机后再试哦~"}(9 次里中 5 次,同一个
// 专辑 id 有时通有时不通,是反爬闸门不是"这张专辑要登录");带上之后 9/9 全通。HTTP 状态
// 码始终是 200,所以只看 status 会把拒绝解成"这张专辑零首歌" —— 跟本文件 resolveNeteaseInfo
// 里那个 code 守卫同一个坑,同一个修法。
//
// 备用端点 /api/v1/album/{id} 的 shape 不同(曲目在顶层 songs 而不是 album.songs),两种
// 都吃。网易云是**按端点分桶**限流的(见 resolveNeteaseInfo 里那段注释),主端点被限时
// 备用桶往往还通。
//
// ctx:调用方的取消 / 截止一路传下去。两个调用方都在有 20 秒截止的搜索轮里(resolveNeteaseInfo 的专辑锚定档、
// 「搜索候选歌词」弹窗走的 retryTitleFromAlbumDetailed),截止之后它不该再占着网易云全局节流的名额跑满
// 两个端点 × 几个主机 × 6 秒。专辑预取不需要取消,传 context.Background()。
func neteaseAlbumTracks(ctx context.Context, albumID int64) ([]albumTrack, bool) {
	if albumID <= 0 {
		return nil, false
	}
	// 两个端点的字段名不一样:老端点是 duration/artists,v1 端点是 dt/ar(id/name 两边一致)。只解一套的话,走另一个端点时
	// 时长恒为 0、歌手恒为空,bestAlbumTrackByDuration 对时长 <=0 的曲目直接跳过,主端点被限流时这条兜底就静默失效,而且表现
	// 跟"专辑里没有时长接近的歌"一模一样。两套字段都解,谁有值用谁。
	type neAlbumSong struct {
		ID       int64   `json:"id"`
		Name     string  `json:"name"`
		Duration float64 `json:"duration"` // 毫秒(老端点)
		DT       float64 `json:"dt"`       // 毫秒(v1 端点)
		Artists  []struct {
			Name string `json:"name"`
		} `json:"artists"`
		Ar []struct {
			Name string `json:"name"`
		} `json:"ar"`
	}
	var payload struct {
		Code  int `json:"code"`
		Album struct {
			Name  string        `json:"name"`
			Size  int           `json:"size"`
			Songs []neAlbumSong `json:"songs"`
		} `json:"album"`
		Songs []neAlbumSong `json:"songs"` // /api/v1/album/{id} 把曲目放在顶层
	}
	fetch := func(u string) bool {
		// 端点桶在退避期内时不睡、立刻返回(见 errNeteaseBucketCooling),这里最长只等 neteaseMinIntervalBetweenCalls 那一档:
		// 调用方 retryTitleFromAlbumDetailed 在「搜索候选歌词」弹窗的同步路径上。
		// Cookie os=pc 见函数注释,少了它会间歇性被 -462 拦掉。按 neteaseHosts 顺序取。
		body, err := neteaseFetchBody(ctx, u, "os=pc", 6*time.Second)
		if err != nil {
			return false
		}
		payload = struct {
			Code  int `json:"code"`
			Album struct {
				Name  string        `json:"name"`
				Size  int           `json:"size"`
				Songs []neAlbumSong `json:"songs"`
			} `json:"album"`
			Songs []neAlbumSong `json:"songs"`
		}{}
		if json.Unmarshal(body, &payload) != nil {
			return false
		}
		// 404 = 没有这张专辑(05 章实测),问成了、不退避。
		if payload.Code == 404 {
			return true
		}
		// 其余 code 非 200/0 一律当失败(-462 就走这里),别把限流解成"零首歌"。
		if payload.Code != 0 && payload.Code != 200 {
			cooldown, streak := neteaseReportRejected(u)
			log.Printf("netease: %s rejected (code %d), backing off %s (bucket rejected %d times in a row)",
				neteaseEndpointBucket(u), payload.Code, cooldown, streak)
			return false
		}
		neteaseReportSuccess(u) // 见 resolveNeteaseInfo 的 get 里同一句的注释
		return true
	}
	// 第三条是老专辑接口的 eapi 写法(返回结构同老接口,cookie 照样带)。
	if !fetch(fmt.Sprintf("https://music.163.com/api/album/%d", albumID)) &&
		!fetch(fmt.Sprintf("https://music.163.com/api/v1/album/%d", albumID)) &&
		!fetch(fmt.Sprintf("https://music.163.com/eapi/album/%d", albumID)) {
		return nil, false
	}
	songs := payload.Album.Songs
	if len(songs) == 0 {
		songs = payload.Songs
	}
	if len(songs) == 0 {
		return nil, false
	}
	out := make([]albumTrack, 0, len(songs))
	for _, s := range songs {
		if s.Name == "" {
			continue
		}
		// 合唱曲目 artists 是数组,按 " & " 拼回去 —— 跟本地标签"歌手A & 歌手B"的写法
		// 对齐,别压缩成第一位(压缩会让 enrich 的 key 跟真播到这首歌时算出来的对不上,
		// 预取的结果白存)。
		artists := s.Artists
		if len(artists) == 0 {
			artists = s.Ar // v1 端点的字段名,见 neAlbumSong 注释
		}
		names := make([]string, 0, len(artists))
		for _, a := range artists {
			if a.Name != "" {
				names = append(names, a.Name)
			}
		}
		dur := s.Duration
		if dur <= 0 {
			dur = s.DT // v1 端点的字段名,见 neAlbumSong 注释
		}
		out = append(out, albumTrack{
			title:    s.Name,
			artist:   strings.Join(names, " & "),
			duration: dur / 1000, // 网易云给的是毫秒
			// payload.Album.Name 两种端点 shape 都带(v1 把曲目放顶层,但 album 对象照样有),这里不用分情况。
			neteaseSongID: s.ID,
			neteaseAlbum:  payload.Album.Name,
		})
	}
	return out, len(out) > 0
}

// neteaseAlbumIDByName 按歌手+专辑名搜网易云的专辑索引(type=10),不依赖任何具体曲目的
// 标题能不能搜到——给 retryTitleFromAlbum 用,专救"整张专辑名对得上、但某一首歌的标题
// 在平台间是意译、文字层面完全无法互认"这种场景,这一步不能像 resolveNeteaseInfo 那样
// 靠曲目搜索间接带出专辑,必须直接搜专辑本身。
//
// 四条路径和判定见 neteaseSearchPaths,body 里的拒绝码(限流照样回 HTTP 200)见 neteaseSearchResult:
// 拒绝当没问成、换下一条,不当"零张专辑"。
func neteaseAlbumIDByName(ctx context.Context, artist, album string) (int64, bool) {
	// 本地艺人标签有时自带括号里的罗马化别名(YouTube Music 给的「溫嵐 (Landy Wen)」),整串拼进搜索词会把网易云的模糊搜索
	// 带偏、专辑一条都搜不到,所以 artist 也去括号(跟 retryTitleFromArtistSearch 对标题的 stripParens 同理)。后面 neteaseArtistMatches
	// 那道身份核验闸不受影响:底下的 artistMatches 有 stripParens 的兜底分支,核验用的仍然是完整的原始 artist。
	q := stripParens(artist) + " " + album
	albums, err := neteaseSearchPaths(q, "?type=10&limit=5&s="+neturl.QueryEscape(q), func(u string, _ bool) (neteaseSearchAnswer[[]neteaseSearchAlbum], error) {
		raw, err := neteaseSearchResult(ctx, u)
		if err != nil {
			return neteaseSearchAnswer[[]neteaseSearchAlbum]{}, err
		}
		return neteaseAlbumSearchVerdict(raw, q), nil
	})
	if err != nil {
		return 0, false
	}
	// 扫完这一页全部结果、取 albumScore **最高**的那个,而不是"扫到第一条满足门槛
	// (>=100)的专辑就收工"——网易云的搜索排名不保证精确同名的排在前面:名字里带着专辑名的演唱会
	// 专辑可能排在正好同名的录音室专辑前面,两者的 albumScore 都够门槛(前者是"字符串包含"档 100,
	// 后者是"完全同名"档 200,但"第一条满足门槛就收工"从不比较、只看谁先出现),浏览曲目时就进了
	// 演唱会专辑,配出来的是 Live 版而不是录音室版。同分才按到达顺序决胜——跟 bestAlbumTrackByDuration
	// "不是谁先到就信谁,而是比谁更贴切"是同一个原则。
	bestID := int64(0)
	bestScore := -1
	for _, a := range albums {
		if !neteaseArtistMatches(a.Artist.Name, artist) {
			continue
		}
		s := albumScore(a.Name, album)
		if s >= 100 && s > bestScore {
			bestID, bestScore = a.ID, s
		}
	}
	return bestID, bestID != 0
}

// neteaseSearchResult 问一条搜索地址,交回响应里的 result 原样(判能不能用交给各自的 verdict)。
// 网易云限流照样回 HTTP 200,拒绝写在 body 的 code 字段里,不能当成"零条结果":body code 非 200/0 记日志、
// 指数退避这个端点桶、405 时额外记具体原因(见 resolveNeteaseInfo 的 get 那段注释),交 error。
func neteaseSearchResult(ctx context.Context, u string) (json.RawMessage, error) {
	body, err := neteaseFetchBody(ctx, u, "", 4*time.Second)
	if err != nil {
		return nil, err
	}
	var probe struct {
		Code int `json:"code"`
	}
	if err := json.Unmarshal(body, &probe); err != nil {
		return nil, err
	}
	if probe.Code != 0 && probe.Code != 200 {
		cooldown, streak := neteaseReportRejected(u)
		log.Printf("netease: %s rejected (code %d), backing off %s (bucket rejected %d times in a row)",
			neteaseEndpointBucket(u), probe.Code, cooldown, streak)
		if probe.Code == 405 {
			neteaseSetLastFailureReason(lyricFailureReasonNeteaseRateLimited)
		}
		return nil, fmt.Errorf("netease: %s rejected (code %d)", neteaseEndpointBucket(u), probe.Code)
	}
	neteaseReportSuccess(u) // 见 resolveNeteaseInfo 的 get 里同一句的注释
	var out struct {
		Result json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, err
	}
	return out.Result, nil
}

// retryTitleFromAlbumMaxDurationDiffSecs 故意卡得很紧:这是**唯一**一处纯粹依赖时长做
// 身份判定、完全不借助任何文字信号的匹配,专辑内两首不同的歌时长凑巧接近并非不可能,
// 容差每放宽一秒,错配的风险都在涨,不能像别的地方那样给几秒钟余量。
const retryTitleFromAlbumMaxDurationDiffSecs = 2.0

// retryTitleFromAlbum 是"标题彻底搜不到、但本地专辑名已知"时的最后一道兜底:有些歌在不同平台间是意译标题(方大同「Revisited」
// = 网易云「回留」,同一张专辑、时长精确到毫秒吻合),文字层面完全无法互认,任何基于文字的匹配都碰不到。
//
// 只在网易云上做:QQ/酷狗都没有"按专辑名直接搜出专辑再浏览全部曲目"这条可靠入口。查到网易云自己认定的标题后,回喂给
// enrich.go 的 scoredLyricCandidatesStreaming 重新查一遍全部源(别的平台多半也收录在这个标题下,只是按原标题搜不到)。
//
// 两首歌时长同样接近、分不出该是哪首时返回空,宁可不给也不猜。
func retryTitleFromAlbum(ctx context.Context, artist, album, localTitle string, durationSecs float64) string {
	title, _, _, _ := retryTitleFromAlbumDetailed(ctx, artist, album, localTitle, durationSecs)
	return title
}

// retryTitleFromAlbumDetailed 同 retryTitleFromAlbum,多带回命中时的时长误差——见
// bestAlbumTrackByDurationDetailed 头注,给 enrich.go 裁决"这条兜底 vs retryTitleFromArtistSearch
// 谁更可信"用。titleBacked=true 表示命中的是曲目表里跟本地标题近似的那首
// (albumTrackByNearTitle),不是纯时长挑出来的。
//
// 必须先走 albumTrackByNearTitle、它弃权才退到纯时长:同专辑相邻曲目时长可以只差一两秒,
// 本地标题只错一个字时纯时长会挑中别的歌(见 09 章决策 69)。近似标题**有歧义**时整条放弃,
// 不退到纯时长。
func retryTitleFromAlbumDetailed(ctx context.Context, artist, album, localTitle string, durationSecs float64) (title string, diff float64, titleBacked, ok bool) {
	if album == "" || durationSecs <= 0 {
		return "", 0, false, false
	}
	albumID, found := neteaseAlbumIDByName(ctx, artist, album)
	if !found {
		return "", 0, false, false
	}
	tracks, found := neteaseAlbumTracks(ctx, albumID)
	if !found {
		return "", 0, false, false
	}
	near, nearDiff, nearFound, nearAmbiguous := albumTrackByNearTitle(tracks, localTitle, durationSecs)
	if nearAmbiguous {
		return "", 0, false, false
	}
	if nearFound {
		return near, nearDiff, true, true
	}
	title, diff, ok = bestAlbumTrackByDurationDetailed(sameVersionAlbumTracks(tracks, localTitle, album), durationSecs)
	return title, diff, false, ok
}

// sameVersionAlbumTracks:纯时长挑曲之前,去掉版本限定词跟本地对不上的曲目(versionTagsMismatch,打分层同一把尺)。
// 按专辑名找到的专辑不一定收着目标录音,里面的现场版时长凑巧落在容差内就会被挑中,别的源跟着拿错歌名去查。
func sameVersionAlbumTracks(tracks []albumTrack, localTitle, localAlbum string) []albumTrack {
	kept := make([]albumTrack, 0, len(tracks))
	for _, t := range tracks {
		if versionTagsMismatch(localTitle, localAlbum, t.title, "") {
			continue
		}
		kept = append(kept, t)
	}
	return kept
}

// retryTitleFromAlbumNearTitleMaxDurationDiffSecs:近似标题命中时的时长容差。身份由标题文字
// 担保,时长只用来排除专辑里另一次录音,所以比纯时长判据的 2s 宽;各平台对同一录音的曲长
// 常差 2s 左右,卡 2s 会把正确答案卡在边缘。
const retryTitleFromAlbumNearTitleMaxDurationDiffSecs = 5.0

// albumTrackNearTitleMaxEditRatio:归一化后编辑距离 × 这个数 ≤ 较短一方的字符数才算近似,
// 即至多 1/5 的字不同。5 个字的标题允许错 1 个字,4 个字及以下必须完全相等。
const albumTrackNearTitleMaxEditRatio = 5

// albumTrackByNearTitle 在专辑曲目表里找跟本地标题近似(错字/漏字/多字)的那一首。
// 比较对象是 normLoose(stripParens(·)),编辑距离按 rune 算。
//
// 返回:found=唯一命中;ambiguous=有两首**标题不同**的曲目距离一样近,调用方必须整体弃权。
// 两者都为 false 表示曲目表里没有近似标题,调用方可退回纯时长判据。
//
// 两边的数字序列不同就不算近似:「Part 1 / Part 2」「Interlude 1 / Interlude 2」这类
// 系列曲目只差一个数字,编辑距离同样是 1。
func albumTrackByNearTitle(tracks []albumTrack, localTitle string, durationSecs float64) (title string, diff float64, found, ambiguous bool) {
	nl := []rune(normLoose(stripParens(localTitle)))
	if len(nl) == 0 {
		return "", 0, false, false
	}
	localDigits := digitRunes(nl)
	localFull := []rune(normLoose(localTitle))
	bestDist, bestFullDist := -1, 0
	bestNorm := ""
	for _, t := range tracks {
		if t.title == "" || t.duration <= 0 {
			continue
		}
		d := math.Abs(t.duration - durationSecs)
		if d > retryTitleFromAlbumNearTitleMaxDurationDiffSecs {
			continue
		}
		nt := []rune(normLoose(stripParens(t.title)))
		if len(nt) == 0 || digitRunes(nt) != localDigits {
			continue
		}
		dist := runeEditDistance(nl, nt)
		if dist*albumTrackNearTitleMaxEditRatio > min(len(nl), len(nt)) {
			continue
		}
		// 同一首歌在曲目表里出现多次(去括号后相同)不算歧义:先挑带括号的完整标题跟本地更近的
		// (别让「(Live)」顶掉原版),再挑时长更近的。
		fullDist := runeEditDistance(localFull, []rune(normLoose(t.title)))
		switch {
		case bestDist < 0 || dist < bestDist:
			title, diff, bestDist, bestFullDist, bestNorm, ambiguous = t.title, d, dist, fullDist, string(nt), false
		case dist == bestDist && string(nt) != bestNorm:
			ambiguous = true
		case dist == bestDist && (fullDist < bestFullDist || (fullDist == bestFullDist && d < diff)):
			title, diff, bestFullDist = t.title, d, fullDist
		}
	}
	if bestDist < 0 {
		return "", 0, false, false
	}
	if ambiguous {
		return "", 0, false, true
	}
	return title, diff, true, false
}

func digitRunes(rs []rune) string {
	var b strings.Builder
	for _, r := range rs {
		if unicode.IsDigit(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// runeEditDistance 是按 rune 的 Levenshtein 距离(插入/删除/替换各记 1)。
func runeEditDistance(a, b []rune) int {
	prev := make([]int, len(b)+1)
	cur := make([]int, len(b)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(a); i++ {
		cur[0] = i
		for j := 1; j <= len(b); j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
		}
		prev, cur = cur, prev
	}
	return prev[len(b)]
}

// retryTitleFromArtistSearch 是 retryTitleFromAlbum 找不到时的第二道兜底,专救"本地专辑名对应的网易云专辑收的不是目标那次
// 录音"的情况:本地专辑名对上的是一张精选集,里面那首是时长差十几秒的重制版,原版录音收在另一张专辑名跟本地标签完全对不上的
// 专辑里,retryTitleFromAlbum 只能正确地弃权。
//
// 不按专辑找,直接拿"歌手+本地标题"去网易云曲库搜索(跟 resolveNeteaseInfo 同一个搜索入口),对搜索结果按歌手过滤后复用
// bestAlbumTrackByDuration 判定。pick()/lyricTitleAccepted 是纯文字比较,会漏掉意译标题(中文歌名跟它的英文译名
// 一个字都不共享),但网易云的全文搜索认得英文译名(曲目自带 transNames),照样能把它排进搜索结果。这里绕开纯文字的 accept 闸,
// 复用同一个 bestAlbumTrackByDuration(同一份 2 秒容差、同一份"两首同样接近就拒绝"守卫)。
//
// 只按"歌手对上"过滤、不比标题文字,所以极度依赖 bestAlbumTrackByDuration 的严格容差 + 排歧义守卫兜底;传入的 artist 必须是
// 调用方已经做过别名解析的那个(网易云上登记的名字,而不是播放器报的另一种语言的写法),否则 neteaseArtistMatches 直接判不上、白搜。
func retryTitleFromArtistSearch(ctx context.Context, artist, title string, durationSecs float64) string {
	found, _, _ := retryTitleFromArtistSearchDetailed(ctx, artist, title, durationSecs)
	return found
}

// retryTitleFromArtistSearchDetailed 同 retryTitleFromArtistSearch,多带回命中时的时长
// 误差——见 bestAlbumTrackByDurationDetailed 头注。
func retryTitleFromArtistSearchDetailed(ctx context.Context, artist, title string, durationSecs float64) (found string, diff float64, ok bool) {
	if artist == "" || title == "" || durationSecs <= 0 {
		return "", 0, false
	}
	// stripParens(artist):同 neteaseAlbumIDByName 头注,本地艺人标签自带的罗马化别名
	// 括号(如"溫嵐 (Landy Wen)")原样拼进搜索词会带偏网易云的模糊搜索。
	q := stripParens(artist) + " " + stripParens(title)
	songs, reqOK := neteaseSongSearch(ctx, neteaseSearchTypeSong, 30, q)
	if !reqOK {
		return "", 0, false
	}
	tracks := neteaseSongsByArtist(songs, []string{artist})
	return bestAlbumTrackByDurationDetailed(topSearchRanked(tracks, retryTitleFromArtistSearchMaxRank), durationSecs)
}

// neteaseSearchSong:网易云曲目搜索结果里的一首。按歌名搜(type=1)和按歌词搜(type=1006)回的形状相同。
type neteaseSearchSong struct {
	Name     string  `json:"name"`
	Duration float64 `json:"duration"`
	Artists  []struct {
		Name string `json:"name"`
	} `json:"artists"`
}

// 网易云曲目搜索的两种查法。
const (
	neteaseSearchTypeSong  = 1
	neteaseSearchTypeLyric = 1006
)

// neteaseSongSearch:网易云曲目搜索,四条路径和判定见 neteaseSearchPaths;reqOK=false 是都没问成。
func neteaseSongSearch(ctx context.Context, searchType, limit int, q string) (songs []neteaseSearchSong, reqOK bool) {
	norm := normLoose
	if searchType == neteaseSearchTypeLyric {
		norm = normLooseUncached
	}
	query := fmt.Sprintf("?type=%d&limit=%d&s=%s", searchType, limit, neturl.QueryEscape(q))
	songs, err := neteaseSearchPaths(q, query, func(u string, _ bool) (neteaseSearchAnswer[[]neteaseSearchSong], error) {
		raw, err := neteaseSearchResult(ctx, u)
		if err != nil {
			return neteaseSearchAnswer[[]neteaseSearchSong]{}, err
		}
		return neteaseSongSearchVerdict(raw, q, norm), nil
	})
	return songs, err == nil
}

// neteaseSongsByArtist:搜索结果里歌手对得上 artists 其中一个的那些,保持搜索结果的排名顺序;albumTrack.artist 记对上的那个。
func neteaseSongsByArtist(songs []neteaseSearchSong, artists []string) []albumTrack {
	tracks := make([]albumTrack, 0, len(songs))
	for _, s := range songs {
		if s.Name == "" {
			continue
		}
		matched := ""
		for _, a := range s.Artists {
			for _, artist := range artists {
				if artist != "" && neteaseArtistMatches(a.Name, artist) {
					matched = artist
					break
				}
			}
			if matched != "" {
				break
			}
		}
		if matched == "" {
			continue
		}
		tracks = append(tracks, albumTrack{title: s.Name, artist: matched, duration: s.Duration / 1000})
	}
	return tracks
}

// retryTitleFromArtistSearchMaxRank:泛搜回来的 30 条里,只有排名最靠前的这几条够格交给纯时长判据。这条兜底不看标题文字
// (理由见 retryTitleFromArtistSearch 头注),判据只剩"歌手对得上 + 时长差 < 2s";标题一个字都没命中时,搜索引擎返回的就是这个
// 歌手的整个曲库,30 条里总能挑出一首时长凑巧接近的另一首歌。排名是缺的那个信号:引擎认得那个标题时正确答案排在最前面,时长
// 撞车的另一首歌排在十名开外。取 5 给已知最差的正例(第 2 名)留一倍余量。数据见 09 章「标题反查的「泛搜」兜底会在同一歌手的
// 曲库里撞车」那一节。
//
// 只对这条泛搜路径生效,不能下放进 bestAlbumTrackByDurationDetailed:retryTitleFromAlbum 喂进去的是某张专辑的完整曲目表,那里的
// 顺序是曲序、不是相关性排名,截断前几条等于随机丢掉后半张专辑。排名是过滤掉非本歌手之后的名次(get 里的 neteaseArtistMatches 那道闸
// 先跑),只会更靠前。
//
// 不拿搜索结果里的 alias/transNames 当文字佐证做硬闸:有的正确答案这两个字段全空。
const retryTitleFromArtistSearchMaxRank = 5

// topSearchRanked 取前 n 条(不足就全给)。单独拆出来是为了让上面那条判据能被断言覆盖。
func topSearchRanked(tracks []albumTrack, n int) []albumTrack {
	if n <= 0 || len(tracks) <= n {
		return tracks
	}
	return tracks[:n]
}

// bestAlbumTrackByDuration 是 retryTitleFromAlbum 的判据部分,拆出来是为了能不发网络请求就对这条纯时长匹配写断言。两首不同
// 歌时长同样接近、分不出该是哪首时返回空,宁可不给也不猜。同一个标题出现多次(同一首歌被不同专辑/合辑重复收录,时长分毫
// 不差)不算歧义:泛搜结果里这是常态,当成歧义会把正确答案白白丢掉。
func bestAlbumTrackByDuration(tracks []albumTrack, durationSecs float64) string {
	title, _, ok := bestAlbumTrackByDurationDetailed(tracks, durationSecs)
	if !ok {
		return ""
	}
	return title
}

// anchorAlbumTrackForLocalTitle 在"浏览专辑全部曲目"的结果里,为本地曲目锚定唯一对应的网易云曲目(带 neteaseSongID,给
// resolveNeteaseInfo 的专辑锚定兜底按 ID 直取歌词用)。
//
// 跟 bestAlbumTrackByDurationDetailed 的分工:那个是纯时长判据(给标题反查用,标题在平台间是意译时文字信号本来就不可用,只能赌
// 时长);这里产出的是完整歌词候选,闸门必须与 pick() 同强度 —— lyricTitleAccepted + neteaseArtistMatches 先把关
// (曲目 artist 为空时跳过歌手闸:专辑记录本身已在 neteaseAlbumIDByName 里按歌手核验过),时长只负责在同名多版本里挑对那一个。
// 容差沿用同一个常量。
//
// 同误差出现两个标题不同的曲目时判有歧义、整体放弃(宁可没有,也不要错,跟 bestAlbumTrackByDurationDetailed 同一个原则)。
func anchorAlbumTrackForLocalTitle(tracks []albumTrack, artist, title string, durationSecs float64) (albumTrack, bool) {
	var best albumTrack
	bestDiff := math.Inf(1)
	found := false
	ambiguous := false
	for _, t := range tracks {
		// neteaseSongID<=0 = 不是 neteaseAlbumTracks 填的(Apple 本地资料库/搜索结果
		// 两条来源都不带 ID),这条兜底拿它没用。
		if t.neteaseSongID <= 0 || t.title == "" || t.duration <= 0 {
			continue
		}
		if !lyricTitleAccepted(t.title, title) {
			continue
		}
		if t.artist != "" && !neteaseArtistMatches(t.artist, artist) {
			continue
		}
		d := math.Abs(t.duration - durationSecs)
		if d > retryTitleFromAlbumMaxDurationDiffSecs {
			continue
		}
		switch {
		case d < bestDiff:
			best, bestDiff, found, ambiguous = t, d, true, false
		case d == bestDiff && normLoose(t.title) != normLoose(best.title):
			ambiguous = true
		}
	}
	if !found || ambiguous {
		return albumTrack{}, false
	}
	return best, true
}

// bestAlbumTrackAmbiguityMarginSecs:亚军(标题跟冠军不同的那些候选里最接近的一个)跟冠军的误差差距小于这个值,就判"分不出是
// 哪首"、整体弃权。别写成浮点精确相等(`d == bestDiff`):两首不同的歌时长差要 bit 级相同才会触发,等于没有这道守卫。
// 0.5s:容差本身是 2s,两首不同的歌时长差在半秒以内,已经在纯时长判据分辨不了的范围里。方向是弃权,弃权只是这轮兜底不出
// 结果,上层还有别的候选源兜着,代价远小于给出一首错歌。
const bestAlbumTrackAmbiguityMarginSecs = 0.5

// bestAlbumTrackByDurationDetailed 是 bestAlbumTrackByDuration 的完整版本,多带回命中时的时长误差(diff,秒),给 enrich.go
// 那处"泛搜 vs 按专辑名浏览,两条兜底都给出候选时谁更可信"的裁决用:两条兜底各自都有更准的时候(泛搜排名进不了前 30 的只有
// 按专辑浏览才摸得到;按专辑名找到的是错误专辑时泛搜反而第一条就对),谁先跑就无条件采纳谁必然在另一种情况上出错,所以两条
// 都跑、比谁的 diff 更小。
func bestAlbumTrackByDurationDetailed(tracks []albumTrack, durationSecs float64) (title string, diff float64, ok bool) {
	best := ""
	bestDiff := math.Inf(1)
	// runnerDiff:跟当前冠军标题不同的候选里,最接近的那个的误差。同名重复(同一首歌被不同专辑/合辑反复收录)不进这里,
	// 见 bestAlbumTrackByDuration 头注。
	runnerDiff := math.Inf(1)
	for _, t := range tracks {
		if t.title == "" || t.duration <= 0 {
			continue
		}
		d := math.Abs(t.duration - durationSecs)
		if d > retryTitleFromAlbumMaxDurationDiffSecs {
			continue
		}
		switch {
		case d < bestDiff:
			// 冠军被换掉时,旧冠军**降级成亚军候选**——不这么做的话,先出现的那条会被
			// 静默忘掉,守卫又会退化成只看"最后一次打平"。
			if best != "" && normLoose(best) != normLoose(t.title) && bestDiff < runnerDiff {
				runnerDiff = bestDiff
			}
			best, bestDiff = t.title, d
		case normLoose(t.title) != normLoose(best) && d < runnerDiff:
			runnerDiff = d
		}
	}
	if best == "" {
		return "", 0, false
	}
	if runnerDiff-bestDiff <= bestAlbumTrackAmbiguityMarginSecs {
		return "", 0, false
	}
	return best, bestDiff, true
}

// neteaseCoverQuery 是网易云封面的取图参数:thumbnail 按原图封顶(不放大、保持比例),所以就是原图尺寸,
// 3000 封顶;type=jpg 把 PNG 原图转成 JPEG —— 实测有 3000px 的 PNG 原图 9.3MB,转完 1.4MB。别换成
// 不带参数的原图地址:那样 PNG 原图照原样下发。取色(loadCoverImage)和清晰度判定
// (coverURLIntendedEdge)都认这个形状,改写法时三处一起改。
const neteaseCoverQuery = "?imageView&thumbnail=3000y3000&type=jpg&quality=90"

// neteasePicURL 由专辑的 picId 算出封面地址:网易云图床的路径段是 picId 的十进制串逐字节跟固定串异或、取 md5、
// URL 安全的 base64,跟详情接口给的 picUrl 逐字节相同(实测)。picId<=0 返回空串。
func neteasePicURL(picID int64) string {
	if picID <= 0 {
		return ""
	}
	magic := []byte("3go8&$8*3*3h0k(2)2")
	id := []byte(strconv.FormatInt(picID, 10))
	for i := range id {
		id[i] ^= magic[i%len(magic)]
	}
	sum := md5.Sum(id)
	seg := strings.NewReplacer("/", "_", "+", "-").Replace(base64.StdEncoding.EncodeToString(sum[:]))
	return "https://p1.music.126.net/" + seg + "/" + strconv.FormatInt(picID, 10) + ".jpg"
}

// neteaseCoverUpgrade 把存量的 `?param=WxH` 网易云封面地址换成 neteaseCoverQuery:同一张图的另一档,
// 不是换封面。不是网易云图床、或已经是这个形状的,原样返回。
func neteaseCoverUpgrade(u string) string {
	if !strings.Contains(u, ".music.126.net/") {
		return u
	}
	i := strings.Index(u, "?param=")
	if i <= 0 {
		return u
	}
	return u[:i] + neteaseCoverQuery
}

// migrateNeteaseCoverURLs:存量条目的网易云封面地址换成 neteaseCoverQuery(同一张图的另一档,不是换封面,
// 不动 CoverSource / CoverAlbum / AccentColor)。纯字符串替换,不发请求;挂水位闸,只跑一次。
func migrateNeteaseCoverURLs() {
	scope := migrationScopeOf(migrationNeteaseCoverURLs, migrationNeteaseCoverURLsVersion)
	if scope.skip() {
		return
	}
	enrichMu.Lock()
	n := 0
	for k, e := range scope.entries().all() {
		if u := neteaseCoverUpgrade(e.CoverURL); u != e.CoverURL {
			e.CoverURL = u
			enrichCache.set(k, e)
			n++
		}
	}
	if n > 0 {
		enrichDirty = true // 不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	if n > 0 {
		log.Printf("netease cover urls: upgraded %d entries", n)
		saveEnrichCache()
	}
	markMigrationDone(migrationNeteaseCoverURLs, migrationNeteaseCoverURLsVersion)
}
