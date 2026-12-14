package main

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"io"
	"log"
	"log/slog"
	"net"
	"net/http"
	neturl "net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// lastfmScrobbler 把 Mac 播放镜像写入 Last.fm(track.updateNowPlaying /
// track.scrobble)。跟文件里另一处"桥接"逻辑方向相反且互不影响:桥接是读 iPhone
// 已经 scrobble 到 Last.fm 的记录转发进 LB;这里是写 Mac 播放到 Last.fm,补全它作为
// 社交/统计门面时的历史。凭证是经一次性网页授权换取的永久 session key(sk)。
type lastfmScrobbler struct {
	apiKey, secret, sk string
	// user:这把授权属于哪个账号(小写)。待重发队列按它认条目,换账号后不把旧账号的收听交到新账号上。
	user string
	hc   *http.Client
	// dead:session key / API key 已被 Last.fm 判死(授权失效 9、key 被拒一击,error 4 两击,
	// 见 shouldDisable)。置位后停止一切后续提交 —— 原来这种情况下每首歌照样白打 2 个
	// 注定失败的请求,且除了日志刷屏没有任何机制让用户知道 scrobble 早就全停了
	// 。进程重启(保存配置/重连账号都会 kickstart 引擎)
	// 自然复位。
	dead atomic.Bool
	// deadKeyRejected:这次熔断是因为 key 被拒(classifyLastfmError)。只有这一种熔断会被 reviveIfKeyAccepted 探测解除。
	deadKeyRejected atomic.Bool
	// lastKeyProbe:上次探测 key 的时刻(UnixNano)。
	lastKeyProbe atomic.Int64
	// suspect4:第一次撞上 error 4(Authentication Failed)的时刻(UnixNano,0=无嫌疑)。
	// error 4 跟 9/10/26 不同:真撤销授权时它确实会出现,但 Last.fm 服务端不稳时也会
	// **误报**(实测:一上午 500/超时/DNS 失败之后来了一发 error 4,授权
	// 其实完好,进程重启后第一次提交就成功了——不重启的话镜像就永久停在一次误报上)。
	// 所以单发 error 4 只记嫌疑、不熔断;30s~30min 内再次撞上才坐实。真撤销时每次
	// 调用都失败,第二击最多半分钟就到,多打的请求屈指可数;换来的是孤立误报不再
	// 永久杀死镜像。成功一次即洗清嫌疑。
	suspect4 atomic.Int64
	// clearStatus:第一次提交成功时删掉上次运行留下的状态文件(有就删,没有白删一次),
	// sync.Once 保证整个进程生命周期只做一次这个 stat+remove。
	clearStatus sync.Once
	// catalog 是改写歌手 / 曲名用的编目匹配器(见 lastfmcatalog.go),只在
	// features().LastfmMatchArtist / LastfmMatchTrack 开着时被 resolveScrobbleTags
	// 调用;nil(没配只读 api_key)时整体退化成原样提交。
	catalog *lastfmCatalogMatcher
	// lastSentNP:最近一次 track.updateNowPlaying 实际发出去的歌手 / 曲名(编目匹配、合唱截断之后的那份)。
	// bridge 判「Last.fm 上的正在播放是不是我们自己的回声」要拿它比:改写过的写法(`鶴` 发成 `The Crane`)
	// 跟本地标签比永远对不上,自己的回声会被当成 iPhone 在播。
	lastSentNP atomic.Pointer[sentNowPlaying]
	// sentNPPath:lastSentNP 落盘的位置(空 = 不落盘)。重启后读回来,回声窗口照旧按发出时刻算。
	sentNPPath string
	// npSeq:正在播放的代次,见 nextNowPlaying。
	npSeq atomic.Uint64
}

type sentNowPlaying struct {
	artist, track string
	at            time.Time
	// corrArtist / corrTrack:track.updateNowPlaying 回执里 Last.fm 自动纠正之后的写法(没回执、没纠正时为空)。Last.fm 上
	// 挂着的是纠正之后的那份:发 `Leehom Wang`,主页挂的是 `王力宏`,只拿发出去的写法比认不出自己的回声。见 12 章决策 89。
	corrArtist, corrTrack string
}

// lastfmSentNPEchoWindow:发出去的正在播放多久之内还当回声认。Last.fm 按 duration 参数挂着,不给时按它自己的
// 默认;超过这么久还挂着的「正在播放」不会是我们那一条,同一首歌在 iPhone 上真的在放,不能被它挡掉。
const lastfmSentNPEchoWindow = 15 * time.Minute

type sentNowPlayingFile struct {
	Artist          string `json:"artist"`
	Track           string `json:"track"`
	At              int64  `json:"at"`
	CorrectedArtist string `json:"corrected_artist,omitempty"`
	CorrectedTrack  string `json:"corrected_track,omitempty"`
}

// noteSentNowPlaying 记下这次发出去的正在播放,并写进 sentNPPath。写失败只记日志:丢了顶多重启后认错一条回声。
func (s *lastfmScrobbler) noteSentNowPlaying(artist, track string, at time.Time) {
	v := &sentNowPlaying{artist: artist, track: track, at: at}
	s.lastSentNP.Store(v)
	s.saveSentNowPlaying(v)
}

// noteNowPlayingCorrection 把 track.updateNowPlaying 回执里纠正之后的写法记到发出去的那一条上。lastSentNP 已经换成
// 后来发的另一条时不记(回执晚到,说的不是现在挂着的那条)。
func (s *lastfmScrobbler) noteNowPlayingCorrection(sentArtist, sentTrack string, sentAt time.Time, corrArtist, corrTrack string) {
	corrArtist, corrTrack = strings.TrimSpace(corrArtist), strings.TrimSpace(corrTrack)
	if corrArtist == "" && corrTrack == "" || corrArtist == sentArtist && corrTrack == sentTrack {
		return
	}
	for {
		cur := s.lastSentNP.Load()
		if cur == nil || cur.artist != sentArtist || cur.track != sentTrack || !cur.at.Equal(sentAt) {
			return
		}
		next := *cur
		next.corrArtist, next.corrTrack = orDefault(corrArtist, sentArtist), orDefault(corrTrack, sentTrack)
		if s.lastSentNP.CompareAndSwap(cur, &next) {
			s.saveSentNowPlaying(&next)
			return
		}
	}
}

func (s *lastfmScrobbler) saveSentNowPlaying(v *sentNowPlaying) {
	if s.sentNPPath == "" {
		return
	}
	f := sentNowPlayingFile{Artist: v.artist, Track: v.track, At: v.at.Unix(), CorrectedArtist: v.corrArtist, CorrectedTrack: v.corrTrack}
	if b, err := json.Marshal(f); err == nil {
		_ = writeFileAtomic(s.sentNPPath, b)
	}
}

// loadSentNowPlaying 读回上次运行发出去的正在播放;文件不在、坏了或缺字段都返回 nil。
func loadSentNowPlaying(path string) *sentNowPlaying {
	if path == "" {
		return nil
	}
	b, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil
	}
	var f sentNowPlayingFile
	if err := json.Unmarshal(b, &f); err != nil {
		noteFileErr("decode", path, err)
		return nil
	}
	if f.Track == "" || f.At <= 0 {
		return nil
	}
	return &sentNowPlaying{artist: f.Artist, track: f.Track, at: time.Unix(f.At, 0), corrArtist: f.CorrectedArtist, corrTrack: f.CorrectedTrack}
}

// restoreSentNowPlaying 启动时把上次运行发出去的那条读回 lastSentNP。
func (s *lastfmScrobbler) restoreSentNowPlaying() {
	if v := loadSentNowPlaying(s.sentNPPath); v != nil {
		s.lastSentNP.Store(v)
	}
}

// sentNowPlayingAt:now 时刻仍在回声窗口内的、最近一次发出去的正在播放(歌手, 曲名);没有返回空串。nil 接收者安全。
func (s *lastfmScrobbler) sentNowPlayingAt(now time.Time) (string, string) {
	v := s.sentNowPlayingEntryAt(now)
	if v == nil {
		return "", ""
	}
	return v.artist, v.track
}

// sentNowPlayingEntryAt:同 sentNowPlayingAt,连同回执里纠正之后的写法;不在窗口内返回 nil。nil 接收者安全。
func (s *lastfmScrobbler) sentNowPlayingEntryAt(now time.Time) *sentNowPlaying {
	if s == nil {
		return nil
	}
	v := s.lastSentNP.Load()
	if v == nil || now.Sub(v.at) > lastfmSentNPEchoWindow {
		return nil
	}
	return v
}

// newLastfmScrobbler 三者任一为空则不启用(返回 nil,调用方需判空跳过)。
func newLastfmScrobbler(apiKey, secret, sk string) *lastfmScrobbler {
	if apiKey == "" || secret == "" || sk == "" {
		return nil
	}
	return &lastfmScrobbler{apiKey: apiKey, secret: secret, sk: sk, hc: &http.Client{Timeout: 8 * time.Second}}
}

// lastfmScrobbleUser:写入授权所属的账号(小写),没记授权账号时退回只读那个用户名。
func lastfmScrobbleUser(cfg *config) string {
	if u := strings.ToLower(strings.TrimSpace(cfg.LastfmScrobbleUsername)); u != "" {
		return u
	}
	return strings.ToLower(strings.TrimSpace(cfg.LastfmUser))
}

// lastfmScrobblerIfEnabled 是 newLastfmScrobbler 的唯一调用点(run() 里)，多包一层
// features().LastfmMirrorScrobble 开关——跟凭据判断是 AND 关系,任一为否都返回 nil。
func lastfmScrobblerIfEnabled(cfg *config) *lastfmScrobbler {
	if !features().LastfmMirrorScrobble {
		return nil
	}
	key, secret := cfg.lastfmWriterCreds()
	s := newLastfmScrobbler(key, secret, cfg.LastfmScrobbleSessionKey)
	if s != nil {
		s.user = lastfmScrobbleUser(cfg)
		// 用**只读**的那把 api_key:track.getInfo 不需要签名/session key,判定这一步不碰写凭据。
		// 三档都建(匹配器只是读了一下缓存文件),档位在 resolveScrobbleTags 里判。
		s.catalog = newLastfmCatalogMatcher(cfg.lastfmReadPrimaryKey())
		residentLastfmCatalog.Store(s.catalog)
		s.sentNPPath = lfmSentNPPath
		s.restoreSentNowPlaying()
	}
	return s
}

// sign 实现 Last.fm 签名算法:参数(不含 format/callback)按 key 字母序拼接、末尾接
// shared secret,取 MD5 十六进制。
func (s *lastfmScrobbler) sign(params map[string]string) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		b.WriteString(k)
		b.WriteString(params[k])
	}
	b.WriteString(s.secret)
	sum := md5.Sum([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

func (s *lastfmScrobbler) call(ctx context.Context, method string, params map[string]string) error {
	return s.callInto(ctx, method, params, nil)
}

// callInto 同 call,成功时再把应答解进 into(nil = 不要;解不开不算失败,into 留着零值)。
func (s *lastfmScrobbler) callInto(ctx context.Context, method string, params map[string]string, into any) error {
	p := make(map[string]string, len(params)+2)
	for k, v := range params {
		p[k] = v
	}
	p["method"] = method
	p["api_key"] = s.apiKey
	p["sk"] = s.sk
	form := neturl.Values{}
	for k, v := range p {
		form.Set(k, v)
	}
	form.Set("api_sig", s.sign(p))
	form.Set("format", "json")
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://ws.audioscrobbler.com/2.0/", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("User-Agent", clientName)
	// ctx 在发之前就结束了(进程退出取消了重发循环、编目匹配把时限用光):请求不会离开本机。报成「确定没发」,
	// 否则 http 那层回的 context canceled 不是 dial 错误,调用方会按「不确定」把这一条永久隔离。
	if err := ctx.Err(); err != nil {
		return errors.Join(errLastfmNotSent, err)
	}
	resp, err := doHTTPTracked(s.hc, req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	// Last.fm 的错误经常以 HTTP 200 + {"error":N,"message":...} 返回(读路径
	// LastfmAuthFlow.swift 早有同样的注释,写路径一直没做)——
	// 所以 200 和非 200 的 body 都要解析,先认 error 字段再看状态码。
	var out struct {
		Error     int    `json:"error"`
		Message   string `json:"message"`
		Scrobbles *struct {
			Attr struct {
				Accepted json.Number `json:"accepted"`
				Ignored  json.Number `json:"ignored"`
			} `json:"@attr"`
			// 单条 <scrobble> 里带着 ignoredMessage(code + 人话原因)。回填路径一直在
			// 解析它(backfill.go 的 scrobbleEntry/parseScrobbleEntries),活路径原来
			// 整个丢掉,只报一句笼统的 accepted=0 —— 排查那 5 条真实失败时
			// 只能靠翻日志上下文猜是哪首歌、为什么被拒,故补上,复用同一个解析器。
			Scrobble json.RawMessage `json:"scrobble"`
		} `json:"scrobbles"`
	}
	_ = json.Unmarshal(body, &out) // 解不开就当没有错误体,靠状态码兜底
	if err := lastfmResponseError(method, resp.StatusCode, out.Error, out.Message, resp.Header.Get("Content-Type"), body); err != nil {
		return err
	}
	// track.scrobble 的"被忽略"也是 200:accepted=0,原来会被当成功。不算致命错误,
	// 但必须如实报出去让日志可见。
	//
	// 带上服务端给的真实原因。原来这句只报 accepted=0,排查时无从判断是
	// 哪一类拒收 —— 实测那 5 条里 3 条是空艺人名(彼时守卫还没加)、2 条是艺人名
	// "群星"(Various Artists,Last.fm 当非艺人拒收),两种成因的处置完全不同,却报同
	// 一句话。旧注释里"时间戳超两周"这条对活路径不成立(当场提交不可能超窗),那是从
	// 回填场景顺手抄来的猜测,一并删掉,不再写没有依据的成因。
	if out.Scrobbles != nil {
		if accepted, _ := out.Scrobbles.Attr.Accepted.Int64(); accepted == 0 {
			return &lastfmIgnoredError{Method: method, Reason: ignoredReason(out.Scrobbles.Scrobble)}
		}
	}
	// track.scrobble 的 200 没带回执(代理 / 网关回了个别的页面、body 被截断解不开):这条到底收没收下不知道。
	// 当成功会把没落库的收听永久记成已发;当成确定没落库又会重发出重复 —— 报一个「请求到了、结果不明」的错,
	// 调用方按可能已落库那一档处理(留痕、隔离、不自动重发),口径同回执丢失。
	if method == "track.scrobble" && out.Scrobbles == nil {
		return &lastfmUnconfirmedError{Method: method}
	}
	if into != nil {
		_ = json.Unmarshal(body, into)
	}
	return nil
}

// lastfmUnconfirmedError:请求送到了、HTTP 200,但应答里没有回执。不是 *net.OpError,provablyNeverSent 判 false,
// 各处按「可能已落库」处理。
type lastfmUnconfirmedError struct {
	Method string
}

func (e *lastfmUnconfirmedError) Error() string {
	return fmt.Sprintf("lastfm %s: 200 without a scrobble receipt", e.Method)
}

// lastfmIgnoredError:请求到了服务端、服务端**看过并拒收**(HTTP 200 + accepted=0)。
//
// 单独成一个类型而不是 fmt.Errorf,是因为调用方要据此分流:这一类跟网络失败的处置完全
// 相反 —— 网络失败该留痕待补,被拒收的重发多少次都还是被拒,补提交是白费,只该把真实
// 原因暴露出来让人去改数据。判据见 poller.go 的 recordFailedMirror。
type lastfmIgnoredError struct {
	Method string
	Reason string // 服务端给的 ignoredMessage,可能为空
}

func (e *lastfmIgnoredError) Error() string {
	if e.Reason == "" {
		return fmt.Sprintf("lastfm %s: ignored by server (accepted=0)", e.Method)
	}
	return fmt.Sprintf("lastfm %s: ignored by server (accepted=0): %s", e.Method, e.Reason)
}

// ignoredReason 把回执里 <scrobble> 的 ignoredMessage 拼成一句可读的原因,拿不到就返回
// 空串。复用回填那边的 parseScrobbleEntries —— Last.fm 的 "一条是对象、多条是数组"
// 不一致由它吞掉。
func ignoredReason(raw json.RawMessage) string {
	entries := parseScrobbleEntries(raw)
	reasons := make([]string, 0, len(entries))
	for _, e := range entries {
		code := strings.TrimSpace(e.IgnoredMessage.Code)
		if code == "" || code == "0" {
			continue // 0 = 没被忽略,不该出现在这里,出现了也不当原因报
		}
		if text := strings.TrimSpace(e.IgnoredMessage.Text); text != "" {
			reasons = append(reasons, code+" "+text)
			continue
		}
		reasons = append(reasons, "code "+code)
	}
	return strings.Join(reasons, "; ")
}

// errLastfmNotSent:本地就决定不发了(退出兜底的时限在发之前已经用完),请求一个字节都没出去。
var errLastfmNotSent = errors.New("lastfm write not sent")

// provablyNeverSent 判断这次失败是不是**可以证明请求从没离开本机**。
//
// 只有 DNS 解析失败和 dial 阶段失败算数:这两种情况下 TCP 连接根本没建立起来,服务端
// 不可能看见过这个请求,所以事后补提交绝不会造成重复。其余一律判 false(宁可漏判,
// 不可误判)—— 尤其 `context deadline exceeded`,不管卡在 dial 还是等回执,错误链里都
// **没有** *net.OpError(只有 http 自己的 timeoutError),自然落到 false 这边,正是想要的。
//
// 必须用类型断言,不能用 strings.Contains 匹配错误文案:networkobs.go 会重写
// 出网错误的文案,按字符串判会在它改写之后静默失效。
func provablyNeverSent(err error) bool {
	if errors.Is(err, errLastfmNotSent) {
		return true
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		return true
	}
	var opErr *net.OpError
	return errors.As(err, &opErr) && opErr.Op == "dial"
}

// lastfmAPIError 是 Last.fm 应用层错误(区别于网络/HTTP 错误)。
// Code 0 表示应答里没有 error 码,只是 HTTP 状态归进了 key 被拒(见 lastfmResponseError)。
type lastfmAPIError struct {
	Code    int
	Message string
	Method  string
	// Status:应答的 HTTP 状态,0 = 不是从应答来的(熔断短路时造的)。
	Status int
}

func (e *lastfmAPIError) Error() string {
	if e.Status != 0 && e.Status != http.StatusOK {
		return fmt.Sprintf("lastfm %s: api error %d (http %d): %s", e.Method, e.Code, e.Status, e.Message)
	}
	return fmt.Sprintf("lastfm %s: api error %d: %s", e.Method, e.Code, e.Message)
}

func (e *lastfmAPIError) class() lastfmErrClass {
	return classifyLastfmError(e.Status, e.Code, e.Message)
}

// fatal:凭据级错误 —— 授权失效(4=Authentication Failed,9=Invalid session key)和 key 被拒(10=Invalid API key,
// 26=API key suspended,以及 classifyLastfmError 认作被拒的其余形态)。其余(服务暂时不可用/限流等)是暂时性的,
// 永不熔断。注意 fatal 不直接等于熔断:error 4 需要复发确认(服务端不稳时会误报),裁决在 shouldDisable。
func (e *lastfmAPIError) fatal() bool {
	return e.class() != lastfmErrOther
}

// mayHaveStored:这个错误码下,Last.fm **有可能已经落库、只是回执没回来**。
//
// 只有 8(Operation failed,官方说明是「后端服务出错」)/ 11(Service Offline)/ 16(temporarily unavailable)
// 属于这一档 —— 8 跟 11 / 16 一样是服务端内部出了事,写到一半失败还是没开始写,回执里分不出来。沿用 runBackfill
// 头注释里已经定过的口径("Last.fm 可能已经落库而回执丢了,重发是最大的自造重复源"),
// 不在这里另立一套。其余的服务端明确表过态、**确定没落库**:凭据类(4/9/10/26)、
// 限流(29)、参数错误等,补提交安全。
//
// 用途见 recordFailedMirror:这一位决定失败的收听是"记下来等回填"还是"记下来但永不
// 自动重试"。判宽了(把确定没落库的当成可能落库)只是漏补一条;判窄了(把可能落库的
// 当成确定没落库)会在用户历史里造出永久删不掉的重复,两边代价不对称,存疑就往
// mayHaveStored=true 靠。
func (e *lastfmAPIError) mayHaveStored() bool {
	switch e.Code {
	case 8, 11, 16:
		return true
	}
	return false
}

// shouldDisable 裁决这次 API 错误要不要熔断镜像:9 和 key 被拒一击致命;4 要两击坐实
// (间隔 ≥confirmGap 才算第二击 —— 换歌那一刻 nowPlaying+scrobble 几乎同时各失败
// 一发,那是同一次故障;超过 suspectWindow 的旧嫌疑作废,隔了半天的两次孤立误报
// 不该累积成死刑)。并发安全:CAS 输了说明别的 goroutine 刚记下同一桩嫌疑,这一发
// 按 burst 处理返回 false 即可。
func (s *lastfmScrobbler) shouldDisable(apiErr *lastfmAPIError, now time.Time) bool {
	switch apiErr.class() {
	case lastfmErrOther:
		return false
	case lastfmErrKeyRejected:
		return true
	}
	if apiErr.Code != 4 {
		return true
	}
	const confirmGap = 30 * time.Second
	const suspectWindow = 30 * time.Minute
	prev := s.suspect4.Load()
	age := time.Duration(now.UnixNano() - prev)
	if prev != 0 && age >= confirmGap && age <= suspectWindow {
		return true
	}
	if prev == 0 || age > suspectWindow {
		s.suspect4.CompareAndSwap(prev, now.UnixNano())
	}
	return false
}

// durationParam 按官方口径把曲长转成 track.scrobble / track.updateNowPlaying 的
// `duration` 参数:**整数秒**,拿不到(<=0)就不发这个键 —— 它是选填的,发一个 0 或负数
// 比不发更糟。跟 backfill.go 那边 `if it.DUR > 0` 的处理逐字一致,两条路径别各写一套。
func durationParam(p map[string]string, key string, durationSecs float64) {
	if durationSecs > 0 {
		p[key] = strconv.FormatInt(int64(durationSecs), 10)
	}
}

// resolveScrobbleTags 决定这条提交实际发哪个歌手名 + 曲名。设置里是三档(账号 → Last.fm →
// 设置 → Scrobble 卡 →「匹配模式」:智能 / 自定义 / 原始),但档位在 features 那边已经
// **摊平成三个布尔**了(resolveLastfmMatch),这里只按布尔办事:
//
//   - LastfmMatchArtist / LastfmMatchTrack:允许把歌手 / 曲名改写成 Last.fm 编目条目的
//     写法(lastfmcatalog.go)。两个都 false 就不打网络。智能档 = 两个都 true。
//   - LastfmMatchFirstArtistOnly:合唱串截成第一位(firstCreditedArtist,纯字符串、不联网)。
//
// ## 截断只在**没匹配到**编目条目时应用
//
// 匹配到的写法已经是 Last.fm 编目认的那一条,再截一刀就把它变成一个不存在的条目 ——
// `Hall & Oates / Maneater`(80 万听众的正规合体条目)会被截成 `Hall`,比不改还糟。
// 所以顺序是:先匹配;匹配上了就用它、不再截断;判成 keep(原样**就是**编目里那条,见 verdictKeep)同样不截,
// 道理一样 —— `Hall & Oates` 自己有 mbid 时判 keep,截成 `Hall` 就错了。只有 defer / 查询失败 / 压根没开匹配
// 才轮到截断。「只开截断、不开匹配」因此跟旧的 `first` 档逐字等价。
//
// ## 为什么默认是「原始」
//
//   - ListenBrainz 文档明写合唱 credit 应当 "include them all";
//   - Navidrome 的同名开关 `Lastfm.ScrobbleFirstArtistOnly` 默认也是 false,其代码注释
//     说明这是给 Last.fm API 缺陷用的 workaround,不是正确性修复;
//   - 无条件截断会丢信息且不可逆(把 "Khalil Fong & Fiona Sit" 发成 "方大同",薛凯琪就没了),
//     而不截断最坏只是 Last.fm 上多一个听众很少的合唱条目 —— 代价不对称。匹配不是
//     无条件截断:它只在编目里真有更多人听的同一首歌时才改写。
//
// now-playing、scrobble、回填三条路径必须调**同一个**函数:否则会出现 "now playing 显示 A、
// 落库却是 A & B" 的自相矛盾状态。匹配下唯一允许的分歧见 lastfmcatalog.go「一致性」一节。
func resolveScrobbleTags(ctx context.Context, c *lastfmCatalogMatcher, artist, track string, durationSecs float64) (string, string) {
	rule := lastfmMatchRule()
	matchDuration := durationSecs
	if catalogDurationUnknown(ctx) {
		matchDuration = 0
	}
	a, t, settled := c.resolveWith(ctx, artist, track, matchDuration, rule.scope(), true)
	return applyMatchRule(rule, a, t, settled)
}

// lastfmCatalogPending:这一首经 resolveScrobbleTags 取写法时还要联网问 Last.fm 编目(编目结论还没判过)。时长和写法范围的取法
// 同 resolveScrobbleTags,两处同步改。
func lastfmCatalogPending(ctx context.Context, c *lastfmCatalogMatcher, artist, track string, durationSecs float64) bool {
	if catalogDurationUnknown(ctx) {
		durationSecs = 0
	}
	_, _, _, known := c.cachedResolve(artist, track, durationSecs, lastfmMatchRule().scope(), true)
	return !known
}

// lastfmMatchRule:Last.fm 这一份写法(features().LastfmMatch*,档位已摊平)。
func lastfmMatchRule() lastfmMatchSettings {
	f := features()
	return lastfmMatchSettings{Mode: f.LastfmMatchMode, Artist: f.LastfmMatchArtist, Track: f.LastfmMatchTrack, FirstArtistOnly: f.LastfmMatchFirstArtistOnly}
}

// scope:这份写法允许编目改写哪几个字段。
func (r lastfmMatchSettings) scope() matchScope { return matchScope{artist: r.Artist, track: r.Track} }

// applyMatchRule 是 Last.fm 和 ListenBrainz 共用的歌手、歌名写法(12 章决策 165):artist / track 是编目判定(matcher
// resolveWith / cachedResolve)给出的写法,settled 是结论落在了编目条目上。落在条目上就照它发;没落上、又选了「仅第一位」
// 时把合唱串截成第一位。两边都只经这里,同一份写法、同一份编目结论发出去的字一样。
func applyMatchRule(rule lastfmMatchSettings, artist, track string, settled bool) (string, string) {
	if settled || !rule.FirstArtistOnly {
		return artist, track
	}
	if first := firstCreditedArtist(artist); first != "" {
		return first, track
	}
	return artist, track
}

// lastfmAlbumTag 决定往 Last.fm 发的专辑名,见 matchAlbumTag。now-playing、scrobble、回填三条路径必须调这同一个函数
// (同 resolveScrobbleTags)。
func lastfmAlbumTag(album string) string { return matchAlbumTag(lastfmMatchRule(), album) }

// matchAlbumTag:曲名按编目写法发时(智能档恒开、自定义档的「歌名：匹配条目」)同时剥掉 Apple 给单曲 / EP 加的
// 「 - Single」「 - EP」后缀(trimSingleOrEPSuffix):Last.fm 把带后缀和不带后缀的当成两张专辑,专辑榜会被拆成两条。
// 曲名原样发时专辑名也原样。Last.fm 和 ListenBrainz 共用(见 applyMatchRule)。
func matchAlbumTag(rule lastfmMatchSettings, album string) string {
	if !rule.Track {
		return album
	}
	return trimSingleOrEPSuffix(album)
}

// mirrorTimeout 是 mirrorAsync 给一次 Last.fm 写入的总窗口。会联网匹配时多给判定那份
// 预算(lastfmCatalogBudget,含扩展搜索),免得判定把真正的写入挤掉;不匹配就维持 8 秒。
func mirrorTimeout() time.Duration {
	const write = 8 * time.Second
	if features().LastfmMatchArtist || features().LastfmMatchTrack {
		return write + lastfmCatalogBudget
	}
	return write
}

// errNowPlayingSuperseded:这次正在播放匹配完时已经不是最新的一次,没发。mirrorAsync 既不当失败也不当成功。
var errNowPlayingSuperseded = errors.New("now-playing superseded")

// nextNowPlaying 作废之前取的所有正在播放代次,返回新的一个。主循环换了会话、或要发一次正在播放时调(announce)。
// updateNowPlaying 编目匹配要联网(最长 lastfmCatalogBudget),先开始的那次匹配得慢,就会晚于下一首的正在播放落到
// Last.fm、把它盖掉;带着代次的那次匹配完先核对,已经作废就不发。见 12 章决策 72。nil 接收者安全。
func (s *lastfmScrobbler) nextNowPlaying() uint64 {
	if s == nil {
		return 0
	}
	return s.npSeq.Add(1)
}

type nowPlayingSeqKey struct{}

// withNowPlayingSeq 让 updateNowPlaying 发之前核对代次(nextNowPlaying 取的号)。不带的照发(测试、别的调用方)。
func withNowPlayingSeq(ctx context.Context, seq uint64) context.Context {
	return context.WithValue(ctx, nowPlayingSeqKey{}, seq)
}

func (s *lastfmScrobbler) updateNowPlaying(ctx context.Context, artist, track, album string, durationSecs float64) error {
	artist, track = resolveScrobbleTags(ctx, s.catalog, artist, track, durationSecs)
	if seq, ok := ctx.Value(nowPlayingSeqKey{}).(uint64); ok && seq != s.npSeq.Load() {
		slog.Info("lastfm now-playing: superseded while matching, not sent", "artist", artist, "track", track)
		return errNowPlayingSuperseded
	}
	p := map[string]string{"artist": artist, "track": track}
	if album = lastfmAlbumTag(album); album != "" {
		p["album"] = album
	}
	// duration 让 Last.fm 知道这条"正在播放"该挂多久 —— 不给的话它只能自己猜一个默认
	// 时长,长曲子会提前掉、短曲子会挂太久。官方文档列了这个参数、标注选填。
	durationParam(p, "duration", durationSecs)
	// 发之前记:请求发出去、回执没回来时 Last.fm 那边也可能已经挂上了。回执里有 Last.fm 纠正之后的写法,再补记上。
	sentAt := time.Now()
	s.noteSentNowPlaying(artist, track, sentAt)
	var receipt struct {
		NowPlaying struct {
			Artist struct {
				Text string `json:"#text"`
			} `json:"artist"`
			Track struct {
				Text string `json:"#text"`
			} `json:"track"`
		} `json:"nowplaying"`
	}
	if err := s.callInto(ctx, "track.updateNowPlaying", p, &receipt); err != nil {
		return err
	}
	s.noteNowPlayingCorrection(artist, track, sentAt, receipt.NowPlaying.Artist.Text, receipt.NowPlaying.Track.Text)
	return nil
}

func (s *lastfmScrobbler) scrobble(ctx context.Context, artist, track, album string, timestamp int64, durationSecs float64) error {
	// 正在播放和完成收听必须走同一次判定,否则 Last.fm 上会出现"now playing 是 A、
	// 落库却是 A & B"这种自相矛盾的状态。
	localArtist, localTrack := artist, track
	artist, track = resolveScrobbleTags(ctx, s.catalog, artist, track, durationSecs)
	p := map[string]string{"artist": artist, "track": track, "timestamp": strconv.FormatInt(timestamp, 10)}
	if album = lastfmAlbumTag(album); album != "" {
		p["album"] = album
	}
	// 补:这条**活路径**原来不发 duration,而 backfill.go:200 一直在发 ——
	// 同一首歌当场 scrobble 反而比事后回填少一个字段,编目匹配的输入不如回填全。两条
	// 路径本该给 Last.fm 同样的信息,没有任何理由分叉。
	//
	// 数据现成:调用方 mirrorScrobbleTracked 早就拿着 durationSecs(第 ① 条给失败留痕
	// 加的形参),不用为这个再改一遍调用链。
	durationParam(p, "duration", durationSecs)
	if err := s.call(ctx, "track.scrobble", p); err != nil {
		return err
	}
	recordLastfmScrobbled(newLastfmScrobbledItem(s.user, artist, track, p["album"], localArtist, localTrack, timestamp, time.Now()))
	return nil
}

// mirrorsInflight:mirrorAsync 起的、还没结束的写入数,退出兜底据此等它们发完(waitMirrorsInflight)。
var mirrorsInflight atomic.Int64

// waitMirrorsInflight 等 mirrorAsync 起的写入全部结束,最多等到 ctx 结束;返回还没结束的条数。
// 用计数轮询而不是 WaitGroup:别的 goroutine(重发循环)可能恰好在等的时候又起一条,WaitGroup 的
// 「计数为零时 Add 必须先于 Wait」约束在这里保证不了。
func waitMirrorsInflight(ctx context.Context) int64 {
	for {
		n := mirrorsInflight.Load()
		if n <= 0 {
			return 0
		}
		select {
		case <-ctx.Done():
			return n
		case <-time.After(50 * time.Millisecond):
		}
	}
}

// mirrorAsync 异步、尽力而为地把一次 Last.fm 写入(track.updateNowPlaying /
// track.scrobble)镜像出去——不阻塞 poll 循环(Last.fm 可能慢/抽风)。goroutine 自带
// 超时上限,不会泄露(同 resolveEnrichAsync 的模式)。s==nil(未配置镜像凭证)时整体
// 跳过,call 不会被执行。
//
// onFail(可为 nil)在每一个失败分支上都被调用(包括入口处已熔断的短路、以及触发熔断的
// 这一次),让调用方决定这一条要不要留痕。
// 加它的理由(实测排查):
//
//	原来失败只打一行日志就完事,注释写的是"下一次 poll/scrobble 自然会覆盖"——那句话
//	对 now-playing 成立(瞬时状态,下一拍就盖掉),对 **scrobble 不成立**:一次收听只提交
//	这一次。而 mirrorScrobbleTracked 在发请求**之前**就把 uts 记进 lfmMirrored 并落盘
//	(防 bridge 抢跑),幂等守卫从此永久挡死这条;p.lfm != nil 时 appendListen 又被跳过。
//	三处同时不兜底 到 一次网络抖动 = 永久少一条 scrobble,且无处可查。用户真实日志里
//	2618 次成功收听对应 13 条这样的真丢失。
//
// onFail 跑在这个 goroutine 里,**只准碰自带锁的 listen log**(appendListen /
// markQuarantined,它们持 listenLogMu)。**绝不能碰 poller 的任何字段** —— 尤其
// p.lfmMirrored 是裸 map,主循环会经 persistedTTLSet.save 整个 range 它,并发写就是
// `fatal error: concurrent map iteration and map write`,recover 都救不回来;
// poller.go 顶部"所有状态变更只发生在 poll 主循环里"那条不变量必须守住。
func mirrorAsync(s *lastfmScrobbler, what string, call func(ctx context.Context) error, onFail func(error)) {
	if s == nil {
		return // 压根没配镜像凭证:这台机器不往 Last.fm 写,谈不上"失败",不留痕
	}
	if s.dead.Load() {
		// 凭据已被判死(见 shouldDisable):不再白打请求,但这一条**确定没写进去**,
		// 该留的痕照留 —— 否则用户重新授权之后,熔断那段时间的收听回填不回来。
		// listenlog.go 的 M 字段注释把这个窗口记成"刻意接受的漏补",现在有
		// recordFailedMirror 就不必再接受了。
		if onFail != nil {
			onFail(&lastfmAPIError{Code: 9, Message: "mirror disabled (credentials judged dead)", Method: what})
		}
		return
	}
	mirrorsInflight.Add(1)
	go func() {
		defer mirrorsInflight.Add(-1)
		ctx, cancel := context.WithTimeout(context.Background(), mirrorTimeout())
		defer cancel()
		err := call(ctx)
		if errors.Is(err, errNowPlayingSuperseded) {
			return
		}
		if err == nil {
			// 成功即洗清 error 4 的嫌疑(见 suspect4 注释)——能写进去就说明凭据活着。
			s.suspect4.Store(0)
			// 干净的一次成功:把上次运行可能留下的"授权失效"状态文件清掉(App 的
			// Last.fm 卡靠它显示红标),整个进程只查一次。
			s.clearStatus.Do(func() { os.Remove(lastfmStatusPath) })
			s.noteWriteOK()
			return
		}
		var apiErr *lastfmAPIError
		if errors.As(err, &apiErr) && s.shouldDisable(apiErr, time.Now()) {
			// 只有第一个发现者负责收尾:打一条(且只有一条)显眼日志 + 落状态文件给
			// App 读。之后 mirrorAsync 在入口处直接短路,不再刷屏、不再白打请求。
			s.disable(apiErr)
			// 凭据判死 = 这一条确定没写进去,跟入口短路那条同样要留痕,重新授权后回填能补回来。
			if onFail != nil {
				onFail(err)
			}
			return
		}
		if apiErr != nil && apiErr.fatal() {
			// 单发 error 4:嫌疑已记下,先不熔断 —— 复发才停(见 shouldDisable)。
			log.Printf("lastfm mirror %s: %v (single error 4 may be transient server flakiness; mirror stays up, disables only on recurrence)", what, apiErr)
			// 仍然交给 onFail:凭据当下没被判死,但这一发确实没写进去,该留痕的照样留。
			if onFail != nil {
				onFail(err)
			}
			return
		}
		warnf("lastfm mirror %s failed: %v", what, err)
		if onFail != nil {
			onFail(err)
		}
	}()
}

// disable 熔断写入器:置 dead、记下是不是 key 被拒、打一条日志、落状态文件。只有第一个发现者做(CAS)。
func (s *lastfmScrobbler) disable(apiErr *lastfmAPIError) {
	if !s.dead.CompareAndSwap(false, true) {
		return
	}
	keyRejected := apiErr.class() == lastfmErrKeyRejected
	s.deadKeyRejected.Store(keyRejected)
	lastfmStatusOwner.Store(lastfmStatusByWriter)
	if keyRejected {
		warnf("lastfm mirror DISABLED: %v (API key rejected for scrobbling, http %d; listens stay queued and resume once the key is accepted again)", apiErr, apiErr.Status)
	} else {
		warnf("lastfm mirror DISABLED: %v (fatal credential error; reconnect the account in Lyrimuse settings to resume)", apiErr)
	}
	writeLastfmMirrorStatusFor(apiErr, lastfmStatusByWriterTag, s.apiKey)
}

// noteWriteOK:写进去了一条,这把 key 和授权都没问题。不记进只读请求那条线的结论:写得进不等于读得通。
func (s *lastfmScrobbler) noteWriteOK() {
	noteLastfmWriteOK()
}

// writeLastfmMirrorStatus 把写入器的致命 Last.fm 错误落盘(lyrimuse-lastfm-status.json),by 记是谁写的(只有写入器写,记 writer),
// App 的账号卡读它来显示红标,reason 决定文案(key 被拒 / 授权失效)—— 沿用引擎落盘/Swift 读的既有约定
// (同 lfmMirroredPath 等)。key 被拒时沿用同一次被拒的 at:文件里已经是 key 被拒用它的,文件被撤了用本进程记着的
// (lastfmKeyRejectedAt)。App 按 at 判是不是新的一次、要不要再弹通知,引擎重启、探测解除后又被拒都不该再弹。
// 写失败只记日志:状态文件是通知通道,不是正确性依赖。
func writeLastfmMirrorStatus(apiErr *lastfmAPIError, by string) {
	writeLastfmMirrorStatusFor(apiErr, by, "")
}

// writeLastfmMirrorStatusFor 同 writeLastfmMirrorStatus,另记撞上的是哪把 key(key 字段:own / builtin;空 key 不记)。
// App 按它分出口:自己的 key 被拒,提示重新登录(改用内置 key);内置的被拒,提示可改用自己的 key。
func writeLastfmMirrorStatusFor(apiErr *lastfmAPIError, by, key string) {
	if lastfmStatusPath == "" {
		return
	}
	st := lastfmStatusFile{Error: apiErr.Code, Message: apiErr.Message, Method: apiErr.Method, At: lastfmStatusClock().Unix(), Status: apiErr.Status, By: by}
	if key != "" {
		st.Key = lastfmKeyRole(key)
	}
	if apiErr.class() == lastfmErrKeyRejected {
		st.Reason = lastfmReasonKeyRejected
		if prev, ok := readLastfmStatusFile(); ok && prev.Reason == lastfmReasonKeyRejected && prev.At > 0 {
			st.At = prev.At
		} else if at := lastfmKeyRejectedAt.Load(); at > 0 {
			st.At = at
		}
		lastfmKeyRejectedAt.Store(st.At)
	} else {
		st.Reason = lastfmReasonSession
	}
	data, err := json.Marshal(st)
	if err != nil {
		return
	}
	if err := writeFileAtomic(lastfmStatusPath, data); err != nil {
		slog.Error("lastfm mirror: write status file failed", "err", err)
	}
}

// lastfmTrack is a track from Last.fm. UTS is the scrobble time in unix seconds
// (0 for the currently-playing entry, which has no timestamp).
//
// Image是响应里 `image` 数组的 large 档 URL(拿不到退 extralarge、再退
// 最后一档),原样透传、不判占位星——App 侧 `imageURL()` 一直在做那道过滤(按固定 hash 认
// Last.fm 的"万能白星"),两边各判一次没有意义。只给 recent feed 用,桥接/去重逻辑不看它。
type lastfmTrack struct {
	Title, Artist, Album string
	Image                string
	UTS                  int64
}

// lastfmRecentPage 是一次 `user.getrecenttracks limit=50` 的完整解析结果。
//
// 之前 lastfmRecent 只返回 (nowPlaying, done):桥接只关心这两样。现在这次
// 拉取还要落成 App 读的 recent feed(见 lastfmfeed.go),feed 要把 `@attr.total`(账号
// 总 scrobble 数——App 那三个数字里的"总量"原来单独靠一次 page=1 请求的同一个字段)一并
// 带走,所以把响应里用得上的东西收成一个结构体整体返回。
type lastfmRecentPage struct {
	NowPlaying *lastfmTrack
	Done       []lastfmTrack // 已完成的 scrobble,新→旧
	Total      int           // @attr.total,解析不到时为 0
	TotalPages int           // @attr.totalPages,解析不到时为 0
}

// lastfmRecent fetches a user's recent Last.fm tracks: the currently-playing one
// (if any) and completed scrobbles with timestamps (newest first). Bridges iPhone
// playback (FastScrobbler→Last.fm) into ListenBrainz — now-playing mirrors the
// live track, completed scrobbles are forwarded as listens so "last played" and
// history reflect the phone on any device. 同一份响应也落成 App 读的
// recent feed(lastfmfeed.go),所以顺手多解 image / @attr.total。
func lastfmRecent(ctx context.Context, user, apiKey string) (page lastfmRecentPage, ok bool) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	u := fmt.Sprintf(
		"https://ws.audioscrobbler.com/2.0/?method=user.getrecenttracks&user=%s&api_key=%s&format=json&limit=50",
		neturl.QueryEscape(user), neturl.QueryEscape(apiKey))
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		log.Printf("lastfmRecent: build request: %v", err)
		return lastfmRecentPage{}, false
	}
	resp, err := doHTTPTracked(lastfmReadClient, req)
	if err != nil {
		infoFailf("lastfmRecent: request failed: %v", err)
		return lastfmRecentPage{}, false
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		log.Printf("lastfmRecent: read response: %v", err)
		return lastfmRecentPage{}, false
	}
	// 错误体先认(Last.fm 常以 200 + {"error":N} 回错,非 200 时 body 里也是它),再看状态码。
	page, err = parseLastfmRecent(body)
	var apiErr *lastfmAPIError
	if errors.As(err, &apiErr) {
		apiErr.Status = resp.StatusCode
		if apiErr.Code == 29 {
			lastfmRecentRateLimitedUntil.Store(time.Now().Add(lastfmRecentRateLimitBackoff).UnixNano())
		}
		noteLastfmKeyRejected(apiKey, apiErr)
		log.Printf("lastfmRecent: %v", err)
		return lastfmRecentPage{}, false
	}
	if resp.StatusCode != http.StatusOK {
		statusErr := lastfmResponseError("user.getrecenttracks", resp.StatusCode, 0, "", resp.Header.Get("Content-Type"), body)
		if errors.As(statusErr, &apiErr) {
			noteLastfmKeyRejected(apiKey, apiErr)
		}
		log.Printf("lastfmRecent: %v", statusErr)
		return lastfmRecentPage{}, false
	}
	if err != nil {
		log.Printf("lastfmRecent: decode response: %v", err)
		return lastfmRecentPage{}, false
	}
	noteLastfmReadOK(apiKey)
	return page, true
}

// lastfmRecentRateLimitedUntil:user.getrecenttracks 回了 29(限流)之后,这个时刻(UnixNano)之前 bridge 不再拉。
// Last.fm 的服务条款把持续撞限流列为可能停用 API key 的理由,撞上了就该停手,不是 15 秒后照拉。
var lastfmRecentRateLimitedUntil atomic.Int64

const lastfmRecentRateLimitBackoff = 2 * time.Minute

func lastfmRecentRateLimited(now time.Time) bool {
	return now.UnixNano() < lastfmRecentRateLimitedUntil.Load()
}

// lastfmRecentFailureBackoff:周期拉取连续失败 n 次之后,下一次至少隔多久再拉。Last.fm 偶尔整段一两个小时慢到超时
// 或回 500(别的服务都正常),照 15 秒一拉只是每次白等满 8 秒超时、再记一条失败。第二次连续失败起 30 秒,逐次翻倍,
// 封顶 5 分钟;成功一次回到正常节奏。镜像 scrobble、回填之后的提前拉取(lastfmFeedNudgeDue)不受它限制。
func lastfmRecentFailureBackoff(n int) time.Duration {
	if n < 2 {
		return 0
	}
	return min(30*time.Second<<min(n-2, 4), 5*time.Minute)
}

// lastfmRecentTrackJSON 是 recenttracks.track 里的一条。
type lastfmRecentTrackJSON struct {
	Name   string `json:"name"`
	Artist struct {
		Text string `json:"#text"`
	} `json:"artist"`
	Album struct {
		Text string `json:"#text"`
	} `json:"album"`
	Image []struct {
		Size string `json:"size"`
		Text string `json:"#text"`
	} `json:"image"`
	Date struct {
		UTS string `json:"uts"`
	} `json:"date"`
	Attr struct {
		NowPlaying string `json:"nowplaying"`
	} `json:"@attr"`
}

// decodeLastfmTrackList 解 recenttracks.track:Last.fm 的老毛病,多条是数组、只有一条时是对象(backfill.go 的
// parseScrobbleEntries 同一个坑)。只按数组解的话,账号里只有一条记录(或者只剩一条加正在播放)时整份解不开,
// feed 永远写不出来。
func decodeLastfmTrackList(raw json.RawMessage) ([]lastfmRecentTrackJSON, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return nil, nil
	}
	if trimmed[0] == '{' {
		var one lastfmRecentTrackJSON
		if err := json.Unmarshal(trimmed, &one); err != nil {
			return nil, err
		}
		return []lastfmRecentTrackJSON{one}, nil
	}
	var many []lastfmRecentTrackJSON
	if err := json.Unmarshal(trimmed, &many); err != nil {
		return nil, err
	}
	return many, nil
}

// parseLastfmRecent 把 `user.getrecenttracks` 的响应体解成 lastfmRecentPage。拆出来是为了
// 能用样本 JSON 单测(lastfmfeed_test.go);网络部分在 lastfmRecent。
func parseLastfmRecent(body []byte) (lastfmRecentPage, error) {
	var out struct {
		RecentTracks struct {
			Attr struct {
				Total      string `json:"total"`
				TotalPages string `json:"totalPages"`
			} `json:"@attr"`
			Track json.RawMessage `json:"track"`
		} `json:"recenttracks"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return lastfmRecentPage{}, err
	}
	// 200 + {"error":N}(限流、用户不存在、key 失效)解出来是一页空结果:当成功的话 App 读的 feed 会被写成空列表,
	// bridge 也会以为 iPhone 停了。
	var errBody struct {
		Error   int    `json:"error"`
		Message string `json:"message"`
	}
	if json.Unmarshal(body, &errBody) == nil && errBody.Error != 0 {
		return lastfmRecentPage{}, &lastfmAPIError{Code: errBody.Error, Message: errBody.Message, Method: "user.getrecenttracks"}
	}
	tracks, err := decodeLastfmTrackList(out.RecentTracks.Track)
	if err != nil {
		return lastfmRecentPage{}, err
	}
	var page lastfmRecentPage
	page.Total, _ = strconv.Atoi(out.RecentTracks.Attr.Total)
	page.TotalPages, _ = strconv.Atoi(out.RecentTracks.Attr.TotalPages)
	for _, t := range tracks {
		if t.Name == "" {
			continue
		}
		tr := lastfmTrack{Title: t.Name, Artist: t.Artist.Text, Album: t.Album.Text}
		// 依次取 large、extralarge、最后一档里第一个非空的,跟 App 侧 LastfmImage.pick 同一条规则,
		// 改一处必须同步改另一处。
		pick := func(size string) string {
			for _, im := range t.Image {
				if im.Size == size {
					return im.Text
				}
			}
			return ""
		}
		tr.Image = pick("large")
		if tr.Image == "" {
			tr.Image = pick("extralarge")
		}
		if tr.Image == "" && len(t.Image) > 0 {
			tr.Image = t.Image[len(t.Image)-1].Text
		}
		if t.Attr.NowPlaying == "true" {
			np := tr
			page.NowPlaying = &np
		} else if t.Date.UTS != "" {
			tr.UTS, _ = strconv.ParseInt(t.Date.UTS, 10, 64)
			page.Done = append(page.Done, tr)
		}
	}
	return page, nil
}
