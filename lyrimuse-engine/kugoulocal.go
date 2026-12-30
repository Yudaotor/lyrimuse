package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"math"
	neturl "net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 酷狗客户端自己下载在本地的逐字歌词 —— 酷狗源的快速路径。
//
// 酷狗 Mac 客户端播放时会把这首歌的 KRC 逐字歌词落进自己容器的 Caches/kgLyric,
// 文件头就是 `krc1`、跟 lyrics.kugou.com 下载接口 fmt=krc 返回的**同一种加密格式**,
// 所以 decryptKRC 那套算法原样可用,不需要第二个解析器(本机实测 60 个文件 60 个解得开)。
//
// 为什么值得专门走一条:
//   - **零网络**。网络那条是"搜索 → KRC 库查候选 → 下载两次"四次往返,这条是读一个几 KB
//     的本地文件。
//   - **是客户端为用户正在听的那一版音频下的那一份**,不是搜索打分猜出来的最像的那个。
//     这个仓库为"匹配到错版本"付出的一整套代价(候选打分、版本限定词比对、时长吻合度)
//     在这条路径上天然不成立 —— 它就是对的那一份。
//   - 顺带拿到 [al:] 专辑名与 [offset:],以及 [language:] 里的译文 / 罗马音两轨(跟网络
//     那条走同一个 krcLanguageTracks)。
//
// 定位是**快速路径,不是替代**:只覆盖"用酷狗听过、且客户端下过歌词"的那些歌,命中不了
// 照常回落 resolveKugouLyric。
//
// 实测的形态(一份真实缓存的快照,数量会随听歌一直涨 —— 实测酷狗**每播一首就当场落盘**,
// 半小时内新增 27 个文件):目录里约七成是 .krc、其余是 `artistsInfo-` 歌手资料 plist;
// .krc **全部**能用现有算法解开;其中约三分之二带得出 [ar:]+[ti:],**剩下那些两个标签都
// 空的是酷狗 AI 语音识别生成的字幕**(有声书 / 没有官方歌词的曲目,正文首行就写着"本字幕
// 由酷狗AI语音识别技术生成")—— 跳过它们不是遗憾,是**正确的**:那不是这首歌的歌词。
// 带标签的那些去重后大约又少一半:同一首歌客户端会同时写好几份(一份
// `歌手 - 歌名_hash.krc`、一份 `<数字>.krc`),pickKugouLocalEntry 就是为这个存在的。拿到的候选仍然照常进 scoreLyricCandidate 打分,不搞
// "命中即采纳" —— 万一同名歌配错了,打分还有机会把它比下去。
//
// 全程 fail-soft:目录不在 / 读不动 / 格式变了 / 解不开,一律当作没命中。它读的是**另一个
// App 的缓存目录**,那个 App 升级随时可能改路径或换格式,不能让它拖垮歌词主流程。
//
// 目录在酷狗的私有容器里,经 `otherAppContainer` 取:没有「完全磁盘访问」时不读,不然 macOS 会以 Lyrimuse 的名义弹
// 「想访问其他 App 的数据」。见 02 章决策 238。

// kugouLocalDirOverride 让单测把目录指到临时路径。空 = 用真实路径。
var kugouLocalDirOverride string

// kugouLocalLyricDir 是酷狗客户端的歌词缓存目录。 这是**外部 App** 的路径,不是这个项目
// 自己的数据位置,所以不走 paths.go 那套身份口径。
func kugouLocalLyricDir() string {
	if kugouLocalDirOverride != "" {
		return kugouLocalDirOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.mac.Music/Data/Library",
		"Application Support/com.kugou.mac.Music/Caches/kgLyric"))
}

// kugouIPadLocalDirOverride 让单测把 iPad 版的目录指到临时路径。空 = 用真实路径。
var kugouIPadLocalDirOverride string

// kugouIPadLocalLyricDir 是 iPad 版酷狗(iOS 应用跑在 Apple 芯片 Mac 上,bundle id com.kugou.kugou1002)的歌词缓存目录,
// 跟 Mac 版同一种 KRC、同样按「歌手 - 歌名_hash.krc」或数字起名。App 把它按 Mac 版认,引擎拿到的都是 Mac 版的 bundle id,
// 两个目录合进同一份索引。读它的成败不记进 "kugou" 的访问状态(见 kugouipad.go 头注)。见 02 章决策 292。
func kugouIPadLocalLyricDir() string {
	if kugouIPadLocalDirOverride != "" {
		return kugouIPadLocalDirOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.kugou1002/Data/Library",
		"Application Support/com.kugou.kugou1002/Caches/kgLyric"))
}

// kugouLiteLocalDirOverride 让单测把酷狗概念版的目录指到临时路径。空 = 用真实路径。
var kugouLiteLocalDirOverride string

// kugouLiteLocalLyricDir 是酷狗概念版(iOS 应用跑在 Apple 芯片 Mac 上,bundle id com.kugou.kgyouth)的歌词缓存目录,
// 同一种 KRC、同样的起名,跟 iPad 版一样合进 Mac 版那份索引,成败不记进 "kugou" 的访问状态。见 02 章决策 361。
func kugouLiteLocalLyricDir() string {
	if kugouLiteLocalDirOverride != "" {
		return kugouLiteLocalDirOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.kgyouth/Data/Library",
		"Application Support/com.kugou.kgyouth/Caches/kgLyric"))
}

// kugouLocalMaxFileBytes:单个 KRC 的大小上限。实测本机最大 12KB 量级;设 1MB 是防"目录里
// 混进一个异常大的文件"时白读白解压,不是格式约束。
const kugouLocalMaxFileBytes = 1 << 20

// kugouLocalRescanMin:两次重扫之间的最小间隔。目录 mtime 变了才重扫,这个节流只防同一拍里的
// 重复调用。设大了会输掉要赢的那场竞速(同 applemusiclocal.go):酷狗是播放时才落盘,
// 引擎换歌那一拍抢先扫过一次,窗口内新写进来的那份 KRC 就整轮查不到。重扫只解密新增 /
// 变过的文件(kugouLocalFiles),没变的沿用上一轮的解析结果,所以这里不必省。
const kugouLocalRescanMin = 2 * time.Second

type kugouLocalEntry struct {
	path   string
	artist string
	title  string
	album  string
	// hash:KRC 的 [hash:],这一版录音的文件 hash;补封面时拿它认搜索结果,见 kugouLocalCoverURL。
	hash string
}

// kugouLocalFile 是单个 .krc 上一轮的解析结果,按 mtime+size 判断要不要重新解密。
// ok=false 表示解不开或没有 [ar:]/[ti:](AI 字幕那类),同样记下,免得每轮重解一遍。
// named 是按文件名记的那一份(见 kugouLocalNamedIdentity),拆不出或 AI 生成时 hasNamed=false。
type kugouLocalFile struct {
	mod      time.Time
	size     int64
	entry    kugouLocalEntry
	ok       bool
	named    kugouLocalEntry
	hasNamed bool
}

// kugouLocalNamedFile 认客户端按「歌手 - 歌名_文件hash.krc」落盘的那种文件名。
var kugouLocalNamedFile = lazyRE(`^(.+?) - (.+)_[0-9A-Fa-f]{32}\.krc$`)

// kugouLocalNamedIdentity 从文件名拆出歌手与歌名。这个文件名是客户端按它自己的曲目信息起的,写法跟它报给
// 系统的歌手、歌名一致;KRC 里的 [ar:] [ti:] 常跟它不同(多出或少了副标题、歌手分隔符不同、占位文字、错字),
// 只按标签认时这些歌要么只能宽松命中、拿不到同源加权,要么完全命中不了。见 09 章决策 233。
func kugouLocalNamedIdentity(fileName string) (artist, title string, ok bool) {
	m := kugouLocalNamedFile.FindStringSubmatch(fileName)
	if m == nil {
		return "", "", false
	}
	artist, title = strings.TrimSpace(m[1]), strings.TrimSpace(m[2])
	return artist, title, artist != "" && title != ""
}

var (
	kugouLocalMu    sync.Mutex
	kugouLocalIndex map[string][]kugouLocalEntry
	kugouLocalFiles map[string]kugouLocalFile
	// kugouLocalDirSig:上次列成功的各目录 mtime 拼起来的签名,没变就不重扫。
	kugouLocalDirSig  string
	kugouLocalScanned time.Time
	kugouLocalReady   bool
)

// kugouLocalKey 是索引键 —— 歌手与歌名各自 normLoose(繁简/大小写/标点/变音都折掉),
// 跟这个仓库其它跨源匹配用的是同一把尺子。
func kugouLocalKey(artist, title string) string {
	na, nt := normLoose(artist), normLoose(title)
	if na == "" || nt == "" {
		return ""
	}
	return na + "|" + nt
}

// refreshKugouLocalIndexLocked 在目录 mtime 变过、且距上次扫描超过节流间隔时重建索引。Mac 版、iPad 版两个目录合进同一份索引。
// 调用方必须持有 kugouLocalMu。
func refreshKugouLocalIndexLocked() {
	type lyricDir struct {
		path string
		mod  time.Time
		mac  bool
	}
	var dirs []lyricDir
	if dir := kugouLocalLyricDir(); dir != "" {
		st, err := os.Stat(dir)
		if err != nil || !st.IsDir() {
			// 没装酷狗 / 没开过 / 路径变了 —— 都是正常情况,静默退回网络解析。
			// 被 TCC 拒了**不是**常态,那一种由 noteLocalCacheDenied 记一行,理由见它的头注。
			noteLocalCacheDenied("kugou", dir, err)
		} else {
			dirs = append(dirs, lyricDir{dir, st.ModTime(), true})
		}
	}
	for _, dir := range []string{kugouIPadLocalLyricDir(), kugouLiteLocalLyricDir()} {
		if dir == "" {
			continue
		}
		if st, err := os.Stat(dir); err == nil && st.IsDir() {
			dirs = append(dirs, lyricDir{dir, st.ModTime(), false})
		}
	}
	if len(dirs) == 0 {
		kugouLocalIndex, kugouLocalReady = nil, true
		return
	}
	sig := ""
	for _, d := range dirs {
		sig += d.path + "@" + d.mod.Format(time.RFC3339Nano) + "\n"
	}
	now := time.Now()
	if kugouLocalReady && sig == kugouLocalDirSig {
		return
	}
	if kugouLocalReady && now.Sub(kugouLocalScanned) < kugouLocalRescanMin {
		return
	}
	kugouLocalScanned, kugouLocalReady = now, true

	idx := map[string][]kugouLocalEntry{}
	files := map[string]kugouLocalFile{}
	listed := 0
	for _, d := range dirs {
		ents, err := os.ReadDir(d.path)
		if err != nil {
			// stat 过了不代表这一步也过:TCC 允许 stat 一个目录却拒绝列它的内容。
			if d.mac {
				noteLocalCacheDenied("kugou", d.path, err)
			}
			continue
		}
		listed++
		if d.mac {
			// 读到了就撤掉「被拒」—— 授权之后设置页那个提示要能自己消失。
			noteLocalCacheReadable("kugou")
		}
		indexKugouLocalDir(d.path, ents, idx, files)
	}
	if listed < len(dirs) {
		// 有目录没列成功:签名不记,下一次照样重试。
		kugouLocalIndex, kugouLocalFiles = idx, files
		return
	}
	// 目录版本列成功才记:先记的话,一次偶发失败之后直到目录再变都不会重试。
	kugouLocalDirSig = sig
	kugouLocalIndex, kugouLocalFiles = idx, files
	if len(idx) > 0 {
		log.Printf("kugou local: indexed %d tracks from client cache", len(idx))
	}
}

// indexKugouLocalDir 把一个目录里的 .krc 收进索引;没变过的文件沿用上一轮(kugouLocalFiles)的解析结果。
func indexKugouLocalDir(dir string, ents []os.DirEntry, idx map[string][]kugouLocalEntry, files map[string]kugouLocalFile) {
	for _, e := range ents {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".krc") {
			// 同目录下还有 `artistsInfo-…` 那批 plist(歌手资料),不是歌词。
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		path := filepath.Join(dir, e.Name())
		f, seen := kugouLocalFiles[path]
		if !seen || !f.mod.Equal(info.ModTime()) || f.size != info.Size() {
			f = kugouLocalFile{mod: info.ModTime(), size: info.Size()}
			if krc := decryptKRCFile(path); krc != "" {
				_, body := splitKRCLanguageLine(krc)
				artist, title := krcTag(body, "ar"), krcTag(body, "ti")
				album, hash := krcTag(body, "al"), krcTag(body, "hash")
				if kugouLocalKey(artist, title) != "" {
					f.entry = kugouLocalEntry{path: path, artist: artist, title: title, album: album, hash: hash}
					f.ok = true
				}
				if na, nt, named := kugouLocalNamedIdentity(e.Name()); named && !lyricMachineGenerated(body) {
					f.named = kugouLocalEntry{path: path, artist: na, title: nt, album: album, hash: hash}
					f.hasNamed = kugouLocalKey(na, nt) != ""
				}
			}
		}
		files[path] = f
		tagKey := ""
		if f.ok {
			tagKey = kugouLocalKey(f.entry.artist, f.entry.title)
			idx[tagKey] = append(idx[tagKey], f.entry)
		}
		if f.hasNamed {
			if key := kugouLocalKey(f.named.artist, f.named.title); key != tagKey {
				idx[key] = append(idx[key], f.named)
			}
		}
	}
}

// kugouLocalLyric 在酷狗客户端的本地缓存里找这首歌。第二个返回值 false = 没命中,
// 调用方照常走网络那条。durationSecs 是播放器报的时长(0 = 不知道),只用来挡「歌词比歌还长」
// 的另一个版本,见 kugouLocalLyricFitsDuration。
func kugouLocalLyric(artist, title, album string, durationSecs float64) (kugouResult, bool) {
	key := kugouLocalKey(artist, title)
	if key == "" {
		return kugouResult{}, false
	}
	kugouLocalMu.Lock()
	refreshKugouLocalIndexLocked()
	entries := append([]kugouLocalEntry(nil), kugouLocalIndex[key]...)
	loose := false
	if len(entries) == 0 {
		// 精确键对不上就退到宽松匹配 —— 缺了这一步,本地明明有这首歌也命中不了:酷狗
		// 的 [ti:] 常常**带着一长串副标题**(「我知道(电视剧《比赛开始》片尾曲 / LG冰淇淋
		// 手机代言曲)」「大梦(《归兰香故》电视剧主题曲)」),而播放器报的是干净歌名,
		// normLoose 之后两串仍然不相等。实测:干净歌名一首都命中不了,拿 KRC 里那串完整
		// 标题才命中。跟网易云 pick() 那次"打不平手就放弃、漏判候选"是同一个形态。
		entries = looseKugouLocalMatchesLocked(artist, title)
		loose = true
	}
	kugouLocalMu.Unlock()
	if len(entries) == 0 {
		return kugouResult{}, false
	}
	hit := pickKugouLocalEntry(entries, album)
	krc := decryptKRCFile(hit.path)
	if krc == "" {
		// 索引建好之后文件被删了 / 换了内容 —— 当作没命中,网络那条照样能救回来。
		return kugouResult{}, false
	}
	lang, body := splitKRCLanguageLine(krc)
	lrc := krcToLRC(body)
	if lrc == "" {
		return kugouResult{}, false
	}
	if !kugouLocalLyricFitsDuration(lrc, durationSecs) {
		return kugouResult{}, false
	}
	tr, roma := krcLanguageTracks(lang, body)
	// 每首歌最多一行:上游 kugouLyric 对同一个 (artist,title,album) 有缓存,不会重复问。
	// 这行是"这份歌词是从客户端缓存来的、没走网络"的唯一凭据 —— 决策面板只记得到源名。
	log.Printf("kugou local: hit %q - %q (album %q)", artist, title, hit.album)
	return kugouResult{
		lrc: lrc, yrc: krcToYRC(body), tr: tr, roma: roma,
		title: hit.title, artist: hit.artist, album: hit.album, localHash: hit.hash,
		// 身份来自客户端为这一版录音下的那份 KRC,不经搜索 —— 同源加权的准入条件。
		// 宽松命中不算:那是按歌名前缀猜出来的,跟搜索打分一样可能认错版本,不配拿这份加权。
		fromLocalClient: !loose,
		onDevice:        true,
		// durationSecs 留 0:KRC 的 [total:] 实测恒为 0,没有可信时长。打分那边把 0 当
		// "该源没给"处理(见 sourceReportedDurationSecs),不会因此扣分。
	}, true
}

// kugouLocalTitleMatches:宽松标题判据 —— **只认"多出来的是副标题"这一种差异**,不是裸的
// 互相包含。
//
// 用 looseContains 会误配,实测撞上:拿「周深 - 大梦」去查,命中的是缓存里的
// 「大梦归 (《兰香如故》电视剧主题曲)」—— 那是另一首歌,只是名字前两个字一样。判据因此改成
// "长的那个以短的那个开头,**而且紧接着必须是分隔符**":「我知道(电视剧…)」多出来的是
// `(`,是副标题;「大梦归」多出来的是`归`,是另一个词。
//
// 这同时顺手挡住了 Live / Remix 那类:「Song Name Live」多出来的是字母,不算副标题 ——
// 那本来就是另一个录音,不该拿它的歌词顶上。
//
// 这一层的误配比别处更难被下游发现:本地候选的 sourceReportedDurationSecs 是 0
// (KRC 的 [total:] 实测恒为 0),打分里最硬的那个"源报时长对不对得上"信号缺席,所以判据
// 必须在这里就收紧,不能指望打分兜底。
func kugouLocalTitleMatches(cached, want string) bool {
	fold := func(s string) string { return strings.ToLower(toSimplified(strings.TrimSpace(s))) }
	a, b := fold(cached), fold(want)
	if a == "" || b == "" {
		return false
	}
	if normLoose(a) == normLoose(b) {
		return true
	}
	long, short := a, b
	if len(long) < len(short) {
		long, short = short, long
	}
	if !strings.HasPrefix(long, short) {
		return false
	}
	rest := strings.TrimSpace(long[len(short):])
	if rest == "" {
		return true
	}
	if !strings.ContainsRune("([{（【《<-–—/|·:：~", []rune(rest)[0]) {
		return false
	}
	// 多出来的副标题要是版本限定词(「大梦 (Live)」「大梦(伴奏)」「大梦 - Remix」「(DJ版)」),那是
	// **另一次录音**,不是副标题。两个方向都要挡:放 Live 版时拿录音室那份同样错。
	// 集合比较跟打分层扣 -600 的那道闸是同一把尺子(versionTagsMismatch)。
	return !versionTagsMismatch(cached, "", want, "")
}

// kugouLocalLyricFitsDuration:歌词最后一句的时间戳明显超过歌曲时长,就是另一个(更长的)版本。
//
// 本地 KRC 没有可信的时长([total:] 恒为 0,见 kugouLocalLyric),打分层最硬的「源报时长」信号
// 缺席,只能拿歌词自己的最后一句兜一道上限。只挡「比歌长」这一侧:歌词在曲终前就唱完(长尾奏)
// 是常态,不能拿来判短。余量取 12% 与 5 秒里大的那个,同 sourceDurationFits 的口径。
func kugouLocalLyricFitsDuration(lrc string, durationSecs float64) bool {
	if durationSecs <= 0 {
		return true
	}
	last, ok := lastLRCTimestampSecs(lrc)
	if !ok {
		return true
	}
	return last <= durationSecs+math.Max(5, durationSecs*0.12)
}

// looseKugouLocalMatchesLocked:精确键落空时的兜底 —— **歌手仍然要精确相等**(normLoose 后),
// 只放宽歌名:两边互相包含就算数(looseContains,跟这个仓库跨源比标题用的是同一把尺子)。
//
// 只放宽歌名、不放宽歌手,是刻意的:歌名带副标题是酷狗的常态,而歌手名放宽会让
// 「周杰伦」匹配到「周杰伦、杨瑞代」这类合唱条目,那是**另一个录音**。
//
// 多个候选时挑 normLoose 长度跟查询最接近的那个 —— 查「我知道」时,「我知道(电视剧…)」
// 比「我知道你很难过」更可能是同一首。挑完照样进 scoreLyricCandidate,不在这里定生死。
//
// 调用方必须持有 kugouLocalMu。
func looseKugouLocalMatchesLocked(artist, title string) []kugouLocalEntry {
	na, nt := normLoose(artist), normLoose(title)
	if na == "" || nt == "" {
		return nil
	}
	best := []kugouLocalEntry(nil)
	bestGap := -1
	for _, entries := range kugouLocalIndex {
		for _, e := range entries {
			if normLoose(e.artist) != na || !kugouLocalTitleMatches(e.title, title) {
				continue
			}
			gap := len(normLoose(e.title)) - len(nt)
			if gap < 0 {
				gap = -gap
			}
			if bestGap < 0 || gap < bestGap {
				best, bestGap = []kugouLocalEntry{e}, gap
			} else if gap == bestGap {
				best = append(best, e)
			}
		}
	}
	return best
}

// pickKugouLocalEntry:同一个 (歌手,歌名) 在缓存里有多份时(同名不同专辑/不同版本),
// 优先挑专辑名也对得上的那一份;都对不上就取第一份 —— 交给下游打分去比,不在这里武断。
func pickKugouLocalEntry(entries []kugouLocalEntry, album string) kugouLocalEntry {
	if album != "" {
		for _, e := range entries {
			if e.album != "" && looseContains(e.album, album) {
				return e
			}
		}
	}
	return entries[0]
}

// decryptKRCFile 读一个本地 .krc 并解密成 KRC 正文。加密方式跟下载接口完全一样,只差
// 外面那层 base64(接口给的是 base64 字符串,本地文件直接就是字节),所以这里复用
// decryptKRCBytes、跟 decryptKRC 共享同一段异或+解压。任何一步失败都返回空串。
func decryptKRCFile(path string) string {
	st, err := os.Stat(path)
	if err != nil || st.Size() > kugouLocalMaxFileBytes {
		return ""
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return ""
	}
	return decryptKRCBytes(raw)
}

var krcTagRegex = map[string]*regexp.Regexp{}
var krcTagRegexMu sync.Mutex

// krcTag 读 KRC 头部的 `[ar:…]` / `[ti:…]` / `[al:…]` 这类标签。找不到返回空串。
func krcTag(krc, name string) string {
	krcTagRegexMu.Lock()
	re, ok := krcTagRegex[name]
	if !ok {
		re = regexp.MustCompile(`(?m)^\[` + regexp.QuoteMeta(name) + `:(.*?)\]\s*$`)
		krcTagRegex[name] = re
	}
	krcTagRegexMu.Unlock()
	m := re.FindStringSubmatch(krc)
	if m == nil {
		return ""
	}
	return strings.TrimSpace(m[1])
}

// krcLRCKeptTags:转成 LRC 时保留的标准元标签。KRC 头部另外那些(`[id:]` / `[hash:]` /
// `[sign:]` / `[qq:]` / `[total:]`)不是 LRC 的东西,留着只会变成下游眼里的垃圾行。
var krcLRCKeptTags = map[string]bool{"ti": true, "ar": true, "al": true, "by": true, "offset": true}

var krcMetaTagRegex = lazyRE(`^\[([a-zA-Z]+):(.*)\]$`)

// krcToLRC 把解密后的 KRC 正文压成逐行 LRC —— 丢掉行内的 `<相对ms,时长ms,flag>` 标记、
// 行始时间戳换成 `[mm:ss.xx]`。
//
// 网络那条路的 lrc 是 fmt=lrc 接口单独给的一份;本地只有 KRC 一份,整行歌词就从它压出来。
// 逐字数据仍然由 krcToYRC 单独产出,两者同源,行文字天然一致(网络那条反而要靠 700ms
// 最近邻把两份对起来)。
func krcToLRC(krc string) string {
	if krc == "" {
		return ""
	}
	normalized := strings.ReplaceAll(strings.ReplaceAll(krc, "\r\n", "\n"), "\r", "\n")
	var out []string
	timed := 0
	for _, line := range strings.Split(normalized, "\n") {
		if m := krcLineRegex.FindStringSubmatch(line); m != nil {
			start, err := strconv.Atoi(m[2])
			if err != nil {
				continue
			}
			text := strings.TrimSpace(krcWordRegex.ReplaceAllString(m[3], ""))
			out = append(out, lrcTimestamp(start)+text)
			timed++
			continue
		}
		if m := krcMetaTagRegex.FindStringSubmatch(strings.TrimSpace(line)); m != nil {
			if krcLRCKeptTags[strings.ToLower(m[1])] {
				out = append(out, strings.TrimSpace(line))
			}
			continue
		}
	}
	// 判据是"有没有计时行",不是"输出非空" —— 一份只剩头部标签、正文全丢了的 KRC
	// 照样能产出几行 `[ti:]`/`[ar:]`,那是一个**看着非空、其实一句歌词都没有**的壳,
	// 会被上游当成拿到候选而不再回落网络。
	if timed == 0 {
		return ""
	}
	return strings.Join(out, "\n")
}

// lrcTimestamp 把毫秒格成 LRC 的 `[mm:ss.xx]`。超过 99 分钟的曲目分钟位自然变三位,
// LRC 解析器都按数字读,不截断。
func lrcTimestamp(ms int) string {
	if ms < 0 {
		ms = 0
	}
	return fmt.Sprintf("[%02d:%02d.%02d]", ms/60000, ms/1000%60, ms%1000/10)
}

// ---- 播放队列:接下来会播的几首(见 upcoming.go)----

// kugouUpcomingOverride 让单测把队列库指到临时路径。空 = 用真实路径。
var kugouUpcomingOverride string

// kugouUpcomingSQL 只取拼 enrich key 用得上的那几个字段。
//
// 在 SQL 里 json_extract 而不是把整份 songInfo 拉回来:那个 BLOB 每行 91 个字段几 KB
// (音质档位、商业化权益、一堆 hash),100 行就是几百 KB,而这里只要 4 个值。
// songInfo 是 BLOB,不 cast 成 text 的话 json_extract 拿不到东西。
const kugouUpcomingSQL = `SELECT songIndex AS i,
  json_extract(cast(songInfo as text),'$.musicName') AS n,
  json_extract(cast(songInfo as text),'$.albumName') AS al,
  json_extract(cast(songInfo as text),'$.musicTime') AS d,
  json_extract(cast(songInfo as text),'$.singerInfo') AS s,
  json_extract(cast(songInfo as text),'$.showName') AS sn
FROM CurrentSongList ORDER BY songIndex LIMIT 2000`

// kugouUpcomingQueryTimeout:单次查询的墙钟上限,防"库被锁住 / 盘卡住"拖住主流程。
const kugouUpcomingQueryTimeout = 4 * time.Second

// kugouUpcomingPath 是另一份播放队列库,在读不到 userCurrentPlayList.plist 的队列
// (kugouQueuePlistPath)时兜底。三种情形会走到这里:
//
//   - 3.3.2 之前的客户端:队列只存在这份库里。
//   - 3.3.2 起播「首页 → 推荐」这类推荐流:plist 被清成 userLastNormalPlayList / userPreNormalPlayList
//     两个空列表,队列改写在这份库里,每换一首重写一次(实测 15 首的推荐队列,mtime 跟着换歌走)。
//   - 20.x 的客户端:普通歌单也写在这份库里,plist 不带队列(见 kugouPlistWithoutQueue)。
//
// 播普通歌单时 3.3.2 那一支**不写**这份库,它停在上一次推荐流 / 升级前的内容上(实测一个 50 首歌单播了
// 一整天,这份库一直是上一个歌单的 100 首)。那时 plist 读得到,走不到这里;万一走到,当前这首也
// 不在库里,反查不到就退回同专辑预取。
//
// 跟 kgLyric 那条快速路径是两份东西:那个是歌词正文缓存,这个是播放队列。
func kugouUpcomingPath() string {
	if kugouUpcomingOverride != "" {
		return kugouUpcomingOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return otherAppContainer(filepath.Join(home, "Library/Containers/com.kugou.mac.Music/Data/Library",
		"Preferences/currentPlayList.sqlite"))
}

// kugouUpcomingRow 是 kugouUpcomingSQL 查出来的一行。
type kugouUpcomingRow struct {
	Index int64   `json:"i"`
	Name  string  `json:"n"` // "歌手 - 歌名"
	Album string  `json:"al"`
	Dur   float64 `json:"d"` // 秒
	// Singer 是**再一层 JSON 字符串**(不是嵌套对象),要二次解析才拿得到 name。
	Singer string `json:"s"`
	// ShowName 是播放器显示、也是报给系统的那个歌名。多数跟 musicName 后半截一样,带版本说明的歌
	// 只在这里有:实测 15 首的推荐队列里 3 首不同 —— musicName「aespa - UP」、showName「UP (KARINA Solo)」,
	// 播放器报的是后者。拿 musicName 那半截去预解析,真播到时 key 对不上,等于白解析。
	ShowName string `json:"sn"`
}

// kugouUpcomingArtist 从 singerInfo 那串 JSON 里取全部署名。
//
// 拼全部的理由同 sodaUpcomingArtist / qqUpcomingArtist。解不开就返回空串,由调用方
// 退回用 musicName 的前缀那一半。
func kugouUpcomingArtist(raw string) string {
	if raw == "" {
		return ""
	}
	var singers []struct {
		Name string `json:"name"`
	}
	if err := json.Unmarshal([]byte(raw), &singers); err != nil {
		return ""
	}
	names := make([]string, 0, len(singers))
	for _, s := range singers {
		if s.Name != "" {
			names = append(names, s.Name)
		}
	}
	return strings.Join(names, "/")
}

// kugouUpcomingSplit 把 "歌手 - 歌名" 拆成两半。
//
// 只切**第一个** " - ":歌名本身可能还带破折号(实测 "冬妍DYan - No photo of you left to
// survey (one day when I was twenty)"),多切一刀就把歌名截断了。没有分隔符时整串当歌名 ——
// 那一行的歌手交给 singerInfo 出。
func kugouUpcomingSplit(musicName string) (artist, title string) {
	if i := strings.Index(musicName, " - "); i >= 0 {
		return musicName[:i], musicName[i+len(" - "):]
	}
	return "", musicName
}

// kugouUpcoming 取酷狗接下来会播的几首。
//
// 先读 userCurrentPlayList.plist(当前队列 + 当前位置,见 kugouUpcomingFromPlist);那份文件
// **读不到队列**(没有这个文件 / plutil 解不开 / 结构不认识 —— 更老的客户端,或者正在播推荐流)
// 才退回 currentPlayList.sqlite(几种情形见 kugouUpcomingPath)。plist 读到了、只是当前这首不在里面时**不**退回 sqlite:plist 是
// 当前队列,它说不在就是不在,拿那份过期库去反查只会预取一批不会播的歌。
//
// iPad 版酷狗(App 按 Mac 版认,引擎拿到的是 Mac 版的 bundle id)的队列在它自己容器的库里(kugouIPadQueuePath):Mac 版那份
// plist 没认出当前这首时先看它,当前这首在里面才用,不在就照旧走 Mac 版的路。酷狗概念版的队列(kugouUpcomingFromLite)排在 iPad 版之后,
// 用法相同。
func kugouUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	// 两份队列只要有一份在就行:旧版客户端和推荐流只写 sqlite 那份。
	noteClientQueueFiles("kugou", []string{kugouQueuePlistPath(), kugouUpcomingPath()}, []string{kugouConfigPlistPath(), kugouLibraryDBPath()})
	res, ok, handled := kugouUpcomingFromPlist(artist, title, n)
	if handled && ok {
		return res, ok
	}
	if ipad, found := kugouUpcomingFromDB(kugouIPadQueuePath(), kugouIPadQueueSQL(kugouUpcomingSQL), false, artist, title, n); found {
		return ipad, true
	}
	if lite, found := kugouUpcomingFromLite(artist, title, n); found {
		return lite, true
	}
	if handled {
		return res, ok
	}
	return kugouUpcomingFromSQLite(artist, title, n)
}

// kugouUpcomingFromSQLite 从旧的播放队列库里取接下来会播的几首(兜底,见 kugouUpcoming)。
//
// 这份表**没有"当前播到第几首"的指针**:`currentProgress` 看着像,其实每一行都有值
// (实测 59.7 / 180.6 / 59.6 / 120.7 …),不是当前进度 —— 别拿它定位。所以位置只能靠
// 正在播的那首歌反查 `musicName`,查不到就退回同专辑预取(这份库停在上一个歌单是常态)。
func kugouUpcomingFromSQLite(artist, title string, n int) ([]upcomingTrack, bool) {
	return kugouUpcomingFromDB(kugouUpcomingPath(), kugouUpcomingSQL, true, artist, title, n)
}

// kugouUpcomingFromDB:按 query 读一份队列库(Mac 版的 currentPlayList.sqlite 或 iPad 版的),当前这首在里面就取之后的几首。
// mac:读的是 Mac 版那份,访问状态记进 "kugou";iPad 版那份不记(见 kugouIPadQueuePath)。
func kugouUpcomingFromDB(path, query string, mac bool, artist, title string, n int) ([]upcomingTrack, bool) {
	if path == "" {
		return nil, false
	}
	if _, err := os.Stat(path); err != nil {
		// 没装酷狗 / 没播过是常态,静默;被 TCC 拒了不是,那一种要留痕(见 localcachefs.go)。
		if mac {
			noteLocalCacheDenied("kugou", path, err)
		}
		return nil, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), kugouUpcomingQueryTimeout)
	defer cancel()
	// mode=ro + net/url 组 URI 的理由同 queryQQLocalSongs:路径里带空格要转义,
	// 只读快照撞上客户端写锁就直接失败、fail-soft 退回。
	uri := (&neturl.URL{Scheme: "file", Path: path, RawQuery: "mode=ro"}).String()
	out, err := spawn.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, query).Output()
	if err != nil {
		if mac {
			noteLocalCacheReadFailure("kugou", path)
			if sqliteSchemaMismatch(err) {
				noteParserUnrecognized("kugou-local-library", sqliteErrorDetail(err))
			}
		}
		return nil, false
	}
	if mac {
		noteLocalCacheReadable("kugou")
	}
	trimmed := bytes.TrimSpace(out)
	if len(trimmed) == 0 {
		return nil, false // 零行时 sqlite3 -json 输出空串,不是 "[]"
	}
	var rows []kugouUpcomingRow
	if err := json.Unmarshal(trimmed, &rows); err != nil {
		return nil, false
	}
	m := newQueueCurrentMatcher(artist, title)
	levels := make([]queueMatch, len(rows))
	tracks := make([]upcomingTrack, len(rows))
	for i, r := range rows {
		a, ti := kugouUpcomingSplit(r.Name)
		if s := kugouUpcomingArtist(r.Singer); s != "" {
			a = s
		}
		levels[i] = m.match(a, ti)
		if r.ShowName != "" {
			levels[i] = max(levels[i], m.match(a, r.ShowName))
		}
		if r.ShowName != "" {
			ti = r.ShowName
		}
		if ti == "" {
			continue
		}
		// musicTime 本来就是秒(实测 210),别当毫秒。
		tracks[i] = upcomingTrack{artist: a, title: ti, album: r.Album, duration: r.Dur}
	}
	pos := queueCurrentIndex(len(rows), -1, func(i int) queueMatch { return levels[i] })
	if pos < 0 {
		return nil, false
	}
	return kugouPickUpcoming("sqlite", tracks, pos, n)
}
