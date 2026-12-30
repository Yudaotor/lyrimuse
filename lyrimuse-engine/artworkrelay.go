package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// 把「设备直送封面」托管到状态中继上,让这台机器**外面**的消费者也能加载它。
//
// ## 要修的是什么
//
// deviceartwork.go 会把设备直送的封面(取自 App 写的当前封面文件)落到本机
// 数据目录的 `artwork/<sha>.jpg`,并把 `cover_url` 写成
// `file://<数据目录>/artwork/<sha>.jpg`。对本机 App 这是纯升级
// (封面身份由"读取时刻"保证,比按文字去网易云/Apple/QQ 猜准得多,见 deviceartwork.go 头注)。
//
// 问题在于这个值被**原样带出了这台机器**:
//
//   - relay.go 的 relayState 把它当 artwork 推给网页。浏览器不可能读别人机器上的本地
//     文件,表现是网页封面整个空白。
//     更隐蔽的是网页那条 iTunes 兜底的闸写的是 `if (!art)` —— `file://…` 是个**非空**
//     字符串,顺利绕过这道闸,于是兜底根本不触发,直接把 file:// 塞进 <img src>。
//   - lb.go 把它写进提交给 ListenBrainz 的 `additional_info.cover_url`。既是彻头彻尾的
//     无用数据,又把本机用户名和目录结构发到了公开的第三方服务上。
//
// 撞上的规模不小:实测本机 90 条曲目的封面是这种形态(占有封面条目的 3.5%),而且**每播
// 一首新歌就多一条** —— 最近在听的那批基本全中,体感就是"网页封面没了"。
//
// ## 为什么是"把图传上去",不是"退回远程封面"
//
// 退回网易云/QQ 那张远程封面看着更省事,但办不到:`resolveTrackEnrichment` 和
// `applyDeviceCoverUpgrade` 都是**直接覆盖** `CoverURL`,而 `coverSwapAllowed` 又规定
// `old.CoverSource == "device"` 一律不再换源 —— 旧的远程封面 URL 已经被永久覆盖掉了
// (核过那 90 条,剩下的 http 链接全是歌曲**页面**链接,一个封面图 URL 都没留)。
//
// 而且就算留着也不该退:设备直送这张才是对版的那张,退回去等于让网页显示一张可能挂错的
// 封面(deviceartwork.go 头注记着 QQ 那次挂错封面的例子)。所以走"托管原图":网页和
// App 看到的是同一张,且一定对。
//
// ## 省 KV 写额度是这套设计的硬约束
//
// 中继是 Cloudflare Worker + KV,**免费版 1000 写/天**,而 /push 播放中每几秒就写一次,
// 这份额度本来就紧张(见 state-worker/src/index.js 头注)。所以:
//   - 键是**内容寻址**的(sha = 图内容 sha256 前 8 字节,落盘时就是按它命名的),同一张
//     专辑封面被多首曲目共用只存一份(实测 90 条曲目只对应 31 张图);
//   - 上传前先 HEAD 问一句"传过没有",命中就一个字节都不写(读额度 100k/天,便宜得多);
//   - Worker 侧再兜一层:已存在就直接返回 existed,不写。
//
// 内容寻址还顺带让 GET 可以发 immutable 长缓存,边缘缓存吃掉几乎所有读。

const (
	// artworkRelayPath 跟 state-worker 的路由前缀逐字一致,改一边必须改另一边。
	artworkRelayPath = "/artwork/"
	// artworkMaxUploadBytes 跟 Worker 侧的 ART_MAX_BYTES 对齐。本机实测 31 张图平均
	// 111 KB、最大 238 KB,1 MB 是"明显传错了东西"的量级,不是正常封面会碰到的线。
	artworkMaxUploadBytes = 1024 * 1024
	// artworkUploadRetryAfter:传失败之后多久才准再试。没有这道闸的话,lbMeta 每次轮询
	// (播放中每几秒一次)都会重新排一次上传 —— 中继挂了或者写额度爆了的时候,就成了
	// 每几秒一次的无效重试。
	artworkUploadRetryAfter = 5 * time.Minute
	// artworkSweepGap:启动补传时每张之间的间隔,避免刚起来就对中继来一串并发请求。
	artworkSweepGap = 300 * time.Millisecond
)

// 中继地址/令牌,空串 = 这条功能整体关闭。main.go 启动时经 setStateRelay 设好,常驻进程里随
// config.json 热切换(switchStateRelay)。读一律经 artworkRelayTarget / artworkRelayConfigured,
// 别直接碰这两个变量:上传跑在别的 goroutine 里。
var (
	artworkRelayURL   string
	artworkRelayToken string
	// artworkRelayGen:中继地址的代次,地址每换一次加一。在飞的上传带着排队那一刻的代次,完成时代次变了
	// 就作废结果 —— 不然发往旧中继的那次成功会被记成「新中继上已经有这张图」,网页拿着新中继的地址去取、404。
	artworkRelayGen uint64
	// stateRelayMu 护着 artworkRelayURL / artworkRelayToken / webRelayURL / artworkRelayGen。只在读写这几个
	// 变量的那一瞬间持有,持有期间不拿别的锁。
	stateRelayMu sync.RWMutex
)

// artworkRelayTargetGen 同 artworkRelayTarget,另带这份地址的代次。
func artworkRelayTargetGen() (url, token string, gen uint64) {
	stateRelayMu.RLock()
	defer stateRelayMu.RUnlock()
	return artworkRelayURL, artworkRelayToken, artworkRelayGen
}

func artworkRelayGenNow() uint64 {
	stateRelayMu.RLock()
	defer stateRelayMu.RUnlock()
	return artworkRelayGen
}

// artworkUploads:scheduleArtworkUpload 起的上传 goroutine。从起之前到「确认记录也写完」才算结束,
// 测试据此等它们收尾(原来那个「在途集合空了」的信号在 goroutine 读完全局量之前就亮了)。
var artworkUploads sync.WaitGroup

// artworkUploadCtx:上传 goroutine 的 ctx,换中继时取消,在飞的那几个不再往旧中继发。受 artworkMu 保护。
var (
	artworkUploadCtx, artworkUploadCancel = context.WithCancel(context.Background())
)

// artworkRelayTarget 取这一刻的中继地址与令牌(同一次读出,不会一个新一个旧)。
func artworkRelayTarget() (url, token string) {
	stateRelayMu.RLock()
	defer stateRelayMu.RUnlock()
	return artworkRelayURL, artworkRelayToken
}

func artworkRelayConfigured() bool {
	u, _ := artworkRelayTarget()
	return u != ""
}

// setStateRelay 一次设好三个中继变量。设备封面上传和网页取色用的是同一个中继地址。地址或令牌变了代次加一:
// 在飞的上传带着旧代次,回来时不记账(拿旧令牌被拒的不进冷却)。
func setStateRelay(url, token string) {
	stateRelayMu.Lock()
	defer stateRelayMu.Unlock()
	if strings.TrimRight(artworkRelayURL, "/") != strings.TrimRight(url, "/") || artworkRelayToken != token {
		artworkRelayGen++
	}
	artworkRelayURL, artworkRelayToken, webRelayURL = url, token, url
}

var (
	artworkMu sync.Mutex
	// artworkUploaded 是"这个 sha 在中继上已经确认存在"。进程内存;启动时由
	// loadArtworkConfirmed 用落盘记录预热(加,见 artworkconfirmed.go 头注)。
	// 这里原来写的是"不靠落盘的标记文件(那玩意会跟中继真实状态漂开)"—— 漂开这条顾虑
	// 仍然成立,所以落盘那份给每条确认记了时间戳、过期就重新 HEAD、换中继整份作废,
	// 把漂移关在有界窗口里;不是无条件信任磁盘。
	artworkUploaded = map[string]bool{}
	artworkInflight = map[string]bool{}
	// artworkNextRetry 是失败后的冷却期,见 artworkUploadRetryAfter。
	artworkNextRetry = map[string]time.Time{}
)

// deviceArtworkRef 认出"这是本机设备直送封面的 file:// URL",并拆出内容 sha 和本地路径。
//
// 判据刻意收得很紧(前缀 + 文件名必须是 16 位十六进制 + 后缀必须是 .jpg/.png),因为
// 认错的代价是不对称的:认不出只是这一张封面在网页上退回 iTunes 兜底,而**误把别的
// file:// 当成设备封面**会把本机路径当 sha 发出去。
func deviceArtworkRef(coverURL string) (sha, path string, ok bool) {
	if !strings.HasPrefix(coverURL, deviceArtworkURLPrefix) {
		return "", "", false
	}
	path = strings.TrimPrefix(coverURL, deviceArtworkURLPrefix)
	ext := strings.ToLower(filepath.Ext(path))
	if ext != ".jpg" && ext != ".png" {
		return "", "", false
	}
	stem := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	if !isHex16(stem) {
		return "", "", false
	}
	return stem, path, true
}

// isHex16 —— saveDeviceArtwork 用 sha256 前 8 字节命名,十六进制正好 16 位。
func isHex16(s string) bool {
	if len(s) != 16 {
		return false
	}
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func artworkContentType(path string) string {
	if strings.EqualFold(filepath.Ext(path), ".png") {
		return "image/png"
	}
	return "image/jpeg"
}

// artworkPublicURL 是这张图在中继上的对外地址。带后缀纯粹是为了让 URL 看起来像张图
// (有些 unfurler 会看扩展名);Worker 侧解析时会把后缀去掉,真正的类型存在 KV metadata 里。
func artworkPublicURL(sha, path string) string {
	base, _ := artworkRelayTarget()
	return artworkPublicURLOn(base, sha, path)
}

func artworkPublicURLOn(base, sha, path string) string {
	return strings.TrimRight(base, "/") + artworkRelayPath + sha + strings.ToLower(filepath.Ext(path))
}

// webSafeCoverURL 把一个要**离开这台机器**的 cover_url 换成外面真能加载的形态。
//
// 三条出口,都是刻意的:
//   - 不是 file:// → 原样返回(网易云/Apple/QQ 的远程封面本来就能加载)。
//   - 设备封面且已确认传上去了 → 换成中继上的 https 地址。
//   - 其余一切情况 → **返回空串**。包括"还没传上去"和"认不出的 file://"。
//
// 最后这条是这次修复的核心:宁可让网页暂时没有封面(它自己会退回 iTunes 兜底,
// 见 web/index.html 的 artworkFor),也**绝不能把 file:// 原样透传出去** —— 那正是
// 这个 bug 本身,而且它还会绕过网页那条 `if (!art)` 的兜底闸。
//
// "还没传上去"这一档会顺手把上传排上;下一次推送(播放中每几秒一次)就带上真 URL 了。
func webSafeCoverURL(coverURL string) string {
	if coverURL == "" || !strings.HasPrefix(coverURL, deviceArtworkURLPrefix) {
		return coverURL
	}
	sha, path, ok := deviceArtworkRef(coverURL)
	if !ok || !artworkRelayConfigured() {
		return ""
	}
	artworkMu.Lock()
	uploaded := artworkUploaded[sha]
	artworkMu.Unlock()
	if uploaded {
		return artworkPublicURL(sha, path)
	}
	scheduleArtworkUpload(sha, path)
	return ""
}

// scheduleArtworkUpload 起一个后台上传。调用方是 lbMeta(每次轮询都会走到),所以这里
// 必须廉价且幂等:同一个 sha 同时只有一个在飞,失败的进冷却期。
func scheduleArtworkUpload(sha, path string) {
	if relayQuotaPaused(time.Now()) {
		return
	}
	artworkMu.Lock()
	if artworkInflight[sha] || time.Now().Before(artworkNextRetry[sha]) {
		artworkMu.Unlock()
		return
	}
	artworkInflight[sha] = true
	ctx := artworkUploadCtx
	artworkMu.Unlock()
	// 地址、令牌、代次在排队这一刻一次取定,整个上传都对着这一份。
	base, token, gen := artworkRelayTargetGen()

	artworkUploads.Add(1)
	go func() {
		defer artworkUploads.Done()
		err := ensureArtworkUploadedTo(ctx, base, token, sha, path)
		artworkMu.Lock()
		delete(artworkInflight, sha)
		current := artworkRelayGenNow() == gen
		switch {
		case !current:
			// 传的是旧中继:结果不属于现在这个中继,什么都不记(新中继那边由它自己的补传 / 懒加载去传)。
		case err == nil:
			artworkUploaded[sha] = true
		default:
			wait := artworkUploadRetryAfter
			if errors.Is(err, errArtworkTooLarge) {
				wait = artworkTooLargeRetryAfter
			}
			artworkNextRetry[sha] = time.Now().Add(wait)
		}
		artworkMu.Unlock()
		// 必须在 artworkMu 之外调:markArtworkConfirmedGen 要拿 artworkConfirmMu,而
		// loadArtworkConfirmed 是先 artworkConfirmMu 再 artworkMu —— 两处反着拿就是死锁。
		// 现在靠"load 在 run() 之前跑完、那时还没有上传 goroutine"侥幸不撞上,但那是调用
		// 顺序撑着的,不是锁本身保证的。统一成"这两把锁不嵌套"。
		if err == nil && current {
			markArtworkConfirmedGen(sha, gen)
		}
		if err != nil && current {
			slog.Warn("artwork relay: upload failed, will retry later", "sha", sha, "err", err)
		}
	}()
}

// errArtworkTooLarge:图超过中继的上限。换一次不会变小,不值得每 5 分钟重试一次。
var errArtworkTooLarge = errors.New("artwork too large for the relay")

// artworkTooLargeRetryAfter:超限的图多久再看一次(文件被换成小图的话会自然恢复)。
const artworkTooLargeRetryAfter = 24 * time.Hour

// ensureArtworkUploadedTo 确保这张图在调用方给的那一份中继(地址与令牌)上存在。先 HEAD 后 POST。
//
// HEAD 这一步不是可有可无的优化:artworkUploaded 只活在内存里,重启后是空的,没有
// 这一问的话每次引擎重启都会把整个 artwork/ 目录重传一遍 —— 而 KV 免费版只有
// 1000 写/天,读却有 100k/天。
func ensureArtworkUploadedTo(ctx context.Context, base, token, sha, path string) error {
	return ensureArtworkUploadedWith(ctx, base, token, sha, path, func() ([]byte, error) { return os.ReadFile(path) })
}

// ensureArtworkUploadedWith 同 ensureArtworkUploadedTo,图的字节由 load 给(HEAD 没命中才调);path 只用来定地址后缀和类型。
func ensureArtworkUploadedWith(ctx context.Context, base, token, sha, path string, load func() ([]byte, error)) error {
	if base == "" {
		return fmt.Errorf("artwork relay: 未配置中继地址")
	}
	url := artworkPublicURLOn(base, sha, path)
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()

	if req, err := http.NewRequestWithContext(ctx, http.MethodHead, url, nil); err == nil {
		if resp, err := doHTTPTracked(relayHTTPClient, req); err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return nil
			}
		}
		// HEAD 本身失败(网络/中继没这个路由)不算错:往下走照样试一次 POST,
		// 真不行会在那边报出来。
	}

	data, err := load()
	if err != nil {
		return err
	}
	if len(data) == 0 {
		return fmt.Errorf("artwork %s: 空文件", sha)
	}
	if len(data) > artworkMaxUploadBytes {
		return fmt.Errorf("artwork %s: %d 字节,超过中继上限: %w", sha, len(data), errArtworkTooLarge)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(data))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", artworkContentType(path))
	req.Header.Set("x-token", token)
	resp, err := doHTTPTracked(relayHTTPClient, req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	io.Copy(io.Discard, io.LimitReader(resp.Body, 1024))
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("artwork upload %s: status %d", sha, resp.StatusCode)
	}
	return nil
}

// referencedDeviceArtwork:歌词缓存里此刻还有条目拿它当封面的设备封面 sha。
func referencedDeviceArtwork() map[string]bool {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	out := map[string]bool{}
	for _, e := range enrichCache.brief() {
		if sha, _, ok := deviceArtworkRef(e.CoverURL); ok {
			out[sha] = true
		}
	}
	return out
}

// sweepDeviceArtwork 启动时把 artwork/ 目录里已有的图补传一遍。
//
// 为什么需要它:webSafeCoverURL 那条懒加载只覆盖"接下来又播到的歌"。存量那 90 条曲目
// (31 张图)如果不补,网页上的历史/最近播放会一直缺封面,直到那首歌恰好又被播一次。
//
// 顺序执行 + 每张之间留个间隔:这是启动路径,不该刚起来就对中继来一串并发请求;而且
// 绝大多数轮次里每一张都会在 HEAD 那步命中,整个扫描就是几十次廉价的读。
func sweepDeviceArtwork(ctx context.Context) {
	if !artworkRelayConfigured() || deviceArtworkDir == "" {
		return
	}
	// 收尾落盘。用 defer 而不是写在函数末尾:扫一遍 700 张 × artworkSweepGap ≈ 3.5 分钟,
	// 而引擎重启很频繁(实测 17 次/天),下面那两条 ctx 取消的 return 才是
	// 最常走到的出口 —— 只在末尾 flush 的话,已经确认过的那批最容易一条都存不下来。
	// markArtworkConfirmedGen 每 artworkConfirmFlushEvery 张已经落一次盘,这里兜住尾巴上不足一批的。
	defer flushArtworkConfirmed()
	entries, err := os.ReadDir(deviceArtworkDir)
	if err != nil {
		return // 目录不存在 = 还没有任何设备封面,不是错误
	}
	// 只补传缓存里还有条目在用的那些:目录里还躺着已经不被引用的图(被高清版换掉的旧设备图、清掉引用的播放器
	// 占位图),把它们也传上去只是白烧中继每天 1000 次的写额度。
	referenced := referencedDeviceArtwork()
	uploaded, failed, skipped := 0, 0, 0
	for _, ent := range entries {
		if !waitLowPowerOff(ctx) {
			return
		}
		if ent.IsDir() {
			continue
		}
		path := filepath.Join(deviceArtworkDir, ent.Name())
		sha, _, ok := deviceArtworkRef(deviceArtworkURLPrefix + path)
		if !ok || !referenced[sha] {
			skipped++
			continue
		}
		// 正在放的歌用的就是这张、懒上传已经排上了的,不再传一遍(两边都 HEAD 不到就各 POST 一次)。
		artworkMu.Lock()
		skip := artworkUploaded[sha] || artworkInflight[sha]
		if !skip {
			artworkInflight[sha] = true
		}
		artworkMu.Unlock()
		if skip {
			continue
		}
		base, token, gen := artworkRelayTargetGen()
		err := ensureArtworkUploadedTo(ctx, base, token, sha, path)
		artworkMu.Lock()
		delete(artworkInflight, sha)
		artworkMu.Unlock()
		if err != nil {
			failed++
			slog.Warn("artwork relay: backfill upload failed", "sha", sha, "err", err)
		} else {
			artworkMu.Lock()
			current := artworkRelayGenNow() == gen
			if current {
				artworkUploaded[sha] = true
			}
			artworkMu.Unlock()
			if !current {
				return // 中继换了:这一轮作废,switchStateRelay 会对新中继重起一轮
			}
			markArtworkConfirmedGen(sha, gen)
			uploaded++
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(artworkSweepGap):
		}
	}
	if uploaded > 0 || failed > 0 {
		log.Printf("artwork relay: startup backfill done confirmed=%d failed=%d skipped=%d", uploaded, failed, skipped)
	}
}
