package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"log"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// 本地收听日志 —— 把"算数的收听"里**还没进 Last.fm 的那些**追加到磁盘,供之后回填。
//
// 当前的写入条件(两条,满足其一才写,别照标题想当然):
//
//  1. 没连 Last.fm(`p.lfm == nil`)—— 常规路径,见下面那段收窄。
//  2. 连了 Last.fm 但**这一条确定没写进去**(镜像失败,见 poller.go 的
//     recordFailedMirror)。
//
// 换句话说:一个一直连着账号、且网络一直正常的用户,这份日志会是**空的**,那是对的。
//
// 为什么需要:之前,一次完成的收听只会流向三个地方(applySubmitOutcome):
// 镜像到 Last.fm、提交到 ListenBrainz、推给网页中继 —— 三个**全都需要先配好账号**。
// 外加一个 recordRecentMacListen,但那只是内存里的 24 小时去重缓冲(poller.go 那边有
// 说明),进程重启即清空、磁盘上没有任何痕迹。
//
// 后果:一个先用了一周、之后才连 Last.fm 的用户,那一周的收听**从来没落过盘**,连不上
// 也补不回来 —— 不是"存了没发",是压根没存。这个文件就是补上这一环:把没提交出去的
// 记下来,等账号连上之后再决定要不要补提交(见 §回填,那部分单独实现)。
//
// 它记不回**本功能上线之前**的收听。那些数据不存在,任何"补回来"的说法都是假的。
//
// ## 格式:JSON Lines,只追加,永不改已写下的字节
//
// 一行一条,`t` 区分行类型。选 append-only 而不是"一个大 JSON 整体重写"(仓库里
// enrich cache / persistedTTLSet 都是后者)的理由:这份日志按播放次数增长、而且每首歌
// 播完都要写一次,整体重写会随历史变长越来越贵;而追加一行永远是常数开销。代价是读的
// 时候要自己折叠(同一 uts 的收听行 + 回执行),那是读侧一次性的成本。
//
// 字段名刻意压到两三个字母:这文件会长到上万行,`artist`/`timestamp` 这种拼法纯属浪费。
type listenLogLine struct {
	// 行类型:"l" = 一次收听;"s" = 一条 Last.fm 提交回执(回填功能写,见下);"q" = 隔离(发出去了但不知道结果,
	// markQuarantined);"r" = 解除隔离(核对过 Last.fm 上没有,markReleasedChecked);"b" = ListenBrainz 已有这一条
	// (backfill-listenbrainz 交成功、或交之前查到 ListenBrainz 上已经有);"bx" = ListenBrainz 拒收这一条(400),补交不再交;
	// "bn" = 这次收听没到 ListenBrainz 自己的提交时点(noteLBNotDue),补交不交;"bnc" = 撤销之前的 "bn"(会话续接回来了,
	// revokeLBNotDue);"sd" / "bd" = 用户在 Last.fm / ListenBrainz 的待补
	// 清单里删掉了这一条(dismiss-listen),只有那一边的补交、重发不再交,收听行留着。折叠见 foldListenLog。
	T string `json:"t"`
	// 行级 schema 版本。以后加字段时老行仍能读 —— 不做整文件版本头,那需要读-改-写。
	V int `json:"v"`
	// 收听开始的 Unix 秒(UTC)。**主键** —— Last.fm 的 track.scrobble 用它当
	// timestamp[i],ListenBrainz 那边也是用同一个值,三方对得上。
	UTS int64 `json:"uts"`
	// 艺人名:存**播放器报的原始标签**。
	//
	// 这条更简单了 —— 上送本身就是原样发原始标签(见 lb.go 的 lbMeta),
	// 所以日志里存的跟发出去的是同一个东西。唯一可能的差异是合唱串开关
	// (resolveScrobbleArtist,纯静态判断),回填走同一个函数,结果必然一致。
	// 原注释提到的 lastfmCollapse.resolve 那套联网折叠已随同一次改动删除。
	AR string `json:"ar"`
	TI string `json:"ti"`
	AL string `json:"al,omitempty"`
	// 曲长(秒)。Last.fm 的 duration[i] 是选填但能显著提升编目匹配;更重要的用途是回填
	// 时能**本地复核**一遍 listenThreshold/minTrackSecs 规则,不必信任日志一定干净。
	DUR float64 `json:"dur,omitempty"`
	// 写盘时刻(不是收听时刻)。纯审计用:能认出"曲长 291 秒、uts 在三天前、日志却是刚写的"
	// 这类时钟异常或补写。
	AT int64 `json:"at"`
	// M=1 表示**这条在记录的那一刻就已经通过正常路径镜像给 Last.fm 了**,回填必须跳过它。
	//
	// 靠 dry-run 抓到:少了这个字段,一个**已经连着** Last.fm 的用户,日志里每
	// 一条都会被判成"待回填"—— 点一次回填就把自己刚听的歌全部重复提交一遍,而 scrobble
	// 落进 Last.fm 基本删不掉。正常路径走的是 mirrorScrobbleTracked,它压根不碰这份日志,
	// 所以"日志里有没有回执行"完全无法反映这个事实,必须在写入时就记下来。
	//
	// 现在只有一个写点:ListenBrainz 那一路没交出去(暂停、没令牌)时记的那一行(appendLBOnlyListen)。那一行只给
	// ListenBrainz 补交用,Last.fm 那一路由正常路径管;同一次收听之后又记了不带 M 的行(没连 Last.fm 时的兜底行、
	// 镜像失败留痕),以不带 M 的为准(foldListenLog)。
	//
	// 凭据判死那个窗口现在由 recordFailedMirror 兜住了:判死时照样留痕,
	// 用户重新授权后能靠回填补回来,不必再接受「漏补一条」这个代价。
	M int `json:"m,omitempty"`
	// U:发出那次提交的 Last.fm 账号(lastfmScrobbler.user),写在 "q" 行和镜像失败留痕的 "l" 行(recordFailedMirror)上。
	// 隔离核对只拿同一个账号去查、去重交(reconcileQuarantined);没有这个字段的老隔离行不知道属于哪个账号,不核对。
	// 补提交跳过账号不是当前这个的 "l" 行(pendingBackfillListens);没连账号时写的 "l" 没有 U,谁连上都能补。
	U string `json:"u,omitempty"`
	// P:这次收听的播放器 bundle id(只有 "l" 行带,常驻进程记的才有;镜像失败留痕的那几行没有)。backfill-listenbrainz
	// 按补交那一刻的「提交收听的播放器」名单判要不要交(lbExcluded),没有这个字段的行一律交。
	P string `json:"p,omitempty"`
	// B=1:写这一行时 ListenBrainz 已经收下了这次收听(实时提交成功),补交跳过。只在 "l" 行上。
	B int `json:"b,omitempty"`
}

const listenLogSchemaVersion = 1

var (
	listenLogPath string
	listenLogMu   sync.Mutex
)

// 体量控制:超过 listenLogMaxLines 就压缩到 listenLogKeepLines(丢掉最旧的)。
//
// 数量级参考:一个每天听 40 首的重度用户一年约 1.5 万行,一行 ~110 字节 → 1.6 MB。
// 上限定在 4 万行(约 4.4 MB、两年半)——远超"先用一阵再连账号"这个场景需要的跨度,
// 而回填本身只关心最近这段没提交的部分。
//
// 压缩是整文件重写(读全部 → 留后 N 行 → tmp+rename),所以刻意只在**启动时**做一次,
// 不在每次追加时检查:那会把"追加是常数开销"这个前提毁掉。
const (
	listenLogMaxLines  = 40000
	listenLogKeepLines = 30000
)

// initListenLog 记下路径并做一次体量压缩。启动时调用一次。
func initListenLog(path string) {
	listenLogMu.Lock()
	listenLogPath = path
	listenLogMu.Unlock()
	compactListenLog()
}

// appendListen 追加一条收听 —— 只记"**没能进 Last.fm 的**"那些,供之后回填。
//
// 失败只记日志、不影响调用方:这条记录是为了将来能补提交,写不进去顶多是少补一首,
// 不该让它影响当下这次播放的其它处理。
//
// 调用方只有两种情况该调它:
//
//  1. **当前没有在往 Last.fm 提交**(p.lfm == nil)—— 常规路径,见下面那段。
//  2. **提交了但确定没写进去**(recordFailedMirror)—— 镜像失败时补一条,
//     否则这次收听三处都不留痕、永久消失(理由见 recordFailedMirror 的注释)。这一条
//     不破坏下面"不写死数据"的初衷:只有真失败才写,成功路径依旧一行不写。
//
// 并发:第 2 种情况是从 mirrorAsync 的 goroutine 调进来的,所以这个函数(经
// appendListenLogLine 的 listenLogMu)必须保持自带锁、且**不碰任何 poller 状态**。
//
// 只在没连账号时写,理由有两条:
//
//   - 这份日志的**唯一**用途就是"补上没提交的那段"。一直连着账号的用户写进去的每一行
//     都是注定不会被用到的死数据,却要一直占盘、一直参与折叠计算。
//   - 少一个需要两处保持一致的状态位。M 那条路径正是靠 dry-run 才发现算错的
//     (已连账号的人日志里每条都被判成待补),从源头不写反而更难错。
//
// M=1 行另由 appendLBOnlyListen 写(ListenBrainz 那一路没收下、Last.fm 不用补的收听),折叠见 foldListenLog。
//
// user:镜像失败留痕时是发那次提交的账号,没连账号时为空。
func appendListen(user, artist, title, album string, uts int64, durationSecs float64) {
	appendListenFrom(user, "", artist, title, album, uts, durationSecs, false)
}

// appendListenFrom 同 appendListen,另记播放器(bundle)和 ListenBrainz 是否已经收下(lbAccepted),见 listenLogLine.P / B。
func appendListenFrom(user, bundle, artist, title, album string, uts int64, durationSecs float64, lbAccepted bool) {
	if uts <= 0 || title == "" {
		return
	}
	line := listenLogLine{
		T: "l", V: listenLogSchemaVersion, UTS: uts,
		AR: artist, TI: title, AL: album, U: user, P: bundle,
		DUR: durationSecs, AT: time.Now().Unix(),
	}
	if lbAccepted {
		line.B = 1
	}
	appendListenLogLine(line)
}

// appendLBOnlyListen 记一行只给 ListenBrainz 补交用的收听(M=1,Last.fm 回填跳过),见 poller 侧 logListenForLB。
func appendLBOnlyListen(bundle, artist, title, album string, uts int64, durationSecs float64) {
	if uts <= 0 || title == "" {
		return
	}
	appendListenLogLine(listenLogLine{
		T: "l", V: listenLogSchemaVersion, UTS: uts,
		AR: artist, TI: title, AL: album, P: bundle,
		DUR: durationSecs, AT: time.Now().Unix(), M: 1,
	})
}

// appendListenLogLine 追加一行;写不进去时记日志并交回错误(补提交靠它决定要不要停手,见 markBackfilledChecked)。
func appendListenLogLine(line listenLogLine) error {
	_, err := appendListenLogLineIf(line, nil)
	return err
}

// appendListenLogLineIf 同 appendListenLogLine,但先在 listenLogMu 与跨进程文件锁里读出全文交给 decide,它交回 true 才追加;
// 交回追加了没有。读和写之间别的进程插不进来,「看一眼还是不是这样、是才写」在两个进程之间也只成立一次
// (releaseQuarantined)。decide 为 nil 时不读、直接追加。decide 在锁里跑,不能再碰收听日志。
func appendListenLogLineIf(line listenLogLine, decide func([]listenLogLine) bool) (bool, error) {
	var pick func([]listenLogLine) []listenLogLine
	if decide != nil {
		pick = func(all []listenLogLine) []listenLogLine {
			if decide(all) {
				return []listenLogLine{line}
			}
			return nil
		}
	}
	written, err := appendListenLogLines([]listenLogLine{line}, pick)
	return err == nil && len(written) > 0, err
}

// appendListenLogLinesIf 一次加锁、一次读全文交给 pick,把它交回的那几行拼成一次写入追加;交回追加了哪几行。
// 写不进时交回本来要写的那几行和错误:一次写入写进了几行说不准,调用方按「都可能写进了」处理。pick 在锁里跑,不能再碰收听日志。
func appendListenLogLinesIf(pick func([]listenLogLine) []listenLogLine) ([]listenLogLine, error) {
	return appendListenLogLines(nil, pick)
}

// appendListenLogLines:pick 为 nil 时不读、直接追加 lines;否则追加 pick 交回的那几行(lines 不用)。
func appendListenLogLines(lines []listenLogLine, pick func([]listenLogLine) []listenLogLine) ([]listenLogLine, error) {
	listenLogMu.Lock()
	defer listenLogMu.Unlock()
	if listenLogPath == "" {
		return nil, nil
	}
	// 引擎全仓库只有 lyricsexport.go 建过目录,而 loadConfig 容忍 config.json
	// 不存在 —— 也就是说这个目录不一定已经在了,自己建一次。
	if err := os.MkdirAll(filepath.Dir(listenLogPath), 0o755); err != nil {
		slog.Error("listen log: mkdir failed", "err", err)
		return nil, err
	}
	unlock := lockListenLogFile(listenLogPath)
	defer unlock()
	if pick != nil {
		lines = pick(readListenLogAt(listenLogPath))
	}
	if len(lines) == 0 {
		return nil, nil
	}
	var buf []byte
	for _, line := range lines {
		data, err := json.Marshal(line)
		if err != nil {
			warnf("listen log: marshal failed: %v", err)
			return nil, err
		}
		buf = append(append(buf, data...), '\n')
	}
	// 0600:里面没有凭据,但一整份听歌历史本身就是隐私。
	f, err := os.OpenFile(listenLogPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		slog.Error("listen log: open failed", "err", err)
		return lines, err
	}
	defer f.Close()
	if _, err := f.Write(buf); err != nil {
		slog.Error("listen log: write failed", "err", err)
		return lines, err
	}
	return lines, nil
}

// readListenLog 读出全部行。调用方自己折叠(见 listenLogLine 的注释)。
//
// 解析不了的行**跳过而不是报错**:这是 append-only 文件,断电/磁盘满可能留下一行截断的
// JSON,为了那一行放弃整份历史是最坏的选择。
func readListenLog() []listenLogLine {
	listenLogMu.Lock()
	path := listenLogPath
	listenLogMu.Unlock()
	return readListenLogAt(path)
}

// listenLogReceiptTimestamps:收听日志里带 Last.fm 提交回执("s")的时间戳 —— 本机(回填、重发队列)确实写进了
// Last.fm 的那些。日志没配置时返回空表。
func listenLogReceiptTimestamps() map[int64]bool {
	out := map[int64]bool{}
	for _, l := range readListenLog() {
		if l.T == "s" && l.UTS > 0 {
			out[l.UTS] = true
		}
	}
	return out
}

// readListenLogAt 同 readListenLog,但不碰 listenLogMu:给已经持有 listenLogMu 与文件锁的整份重写用。
func readListenLogAt(path string) []listenLogLine {
	raws := readListenLogRawAt(path)
	out := make([]listenLogLine, 0, len(raws))
	bad := 0
	for _, r := range raws {
		if !r.parsed {
			bad++
			continue
		}
		out = append(out, r.line)
	}
	if bad > 0 {
		log.Printf("listen log: skipped %d unparseable line(s)", bad)
	}
	return out
}

// listenLogRawLine:收听日志里的一行,连同它在磁盘上的原始字节。
type listenLogRawLine struct {
	raw    []byte
	line   listenLogLine
	parsed bool
}

// readListenLogRawAt 按行读出原始字节(空行跳过),每行顺手解一次。给整份重写(压缩、delete-listen)用:
// 重写只挑行、不改行 —— 原样写回原始字节,解不开的行(断电留下的半截)和新版本多出来的字段都不会在重写时
// 悄悄丢掉,守住文件头「永不改已写下的字节」那条约定。
func readListenLogRawAt(path string) []listenLogRawLine {
	if path == "" {
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil // 文件还不存在是正常情况(从没听过歌)
	}
	defer f.Close()

	var out []listenLogRawLine
	sc := bufio.NewScanner(f)
	// 默认 64KB 上限对单行 JSON 绰绰有余,但显式给足,免得某天有超长专辑名把整份日志读断。
	sc.Buffer(make([]byte, 0, 64*1024), 1024*1024)
	for sc.Scan() {
		b := sc.Bytes()
		if len(b) == 0 {
			continue
		}
		r := listenLogRawLine{raw: append([]byte(nil), b...)}
		r.parsed = json.Unmarshal(b, &r.line) == nil
		out = append(out, r)
	}
	return out
}

// rewriteListenLogAt 用这些行整份替换收听日志(临时文件 + 改名,中途失败不动原文件)。调用方持有 listenLogMu
// 与跨进程文件锁(lockListenLogFile)。
func rewriteListenLogAt(path string, lines []listenLogRawLine) error {
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return fmt.Errorf("open temp file: %w", err)
	}
	w := bufio.NewWriter(f)
	for _, l := range lines {
		if _, err := w.Write(append(l.raw, '\n')); err != nil {
			f.Close()
			os.Remove(tmp)
			return fmt.Errorf("write temp file: %w", err)
		}
	}
	if err := w.Flush(); err != nil {
		f.Close()
		os.Remove(tmp)
		return fmt.Errorf("flush temp file: %w", err)
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("close temp file: %w", err)
	}
	// tmp+rename:跟 persistedTTLSet.save 同一个套路,中途崩溃不会留下半份日志。
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return fmt.Errorf("replace log: %w", err)
	}
	return nil
}

// compactListenLog 行数超上限时丢掉最旧的那批。启动时调一次,见常量注释。
func compactListenLog() {
	listenLogMu.Lock()
	defer listenLogMu.Unlock()
	if listenLogPath == "" {
		return
	}
	unlock := lockListenLogFile(listenLogPath)
	defer unlock()
	lines := readListenLogRawAt(listenLogPath)
	if len(lines) <= listenLogMaxLines {
		return
	}
	keep := lines[len(lines)-listenLogKeepLines:]
	if err := rewriteListenLogAt(listenLogPath, keep); err != nil {
		slog.Error("listen log: compact failed", "err", err)
		return
	}
	log.Printf("listen log: compacted %d lines -> %d", len(lines), len(keep))
}

// lockListenLogFile 在收听日志旁的锁文件上拿跨进程排他锁,返回解锁函数。常驻进程的追加 / 压缩与 delete-listen
// 子命令的整份重写必须串行:重写是「读全文 → 写临时文件 → 改名替换」,期间另一个进程追加的那一行落在旧文件上,
// 随改名一起丢掉 —— 进程内的 listenLogMu 管不到另一个进程。整份重写要在锁内读全文。锁文件打不开时退回不加锁
// (解锁函数是空操作),不让收听日志因此写不进去。调用方先拿 listenLogMu 再拿它,顺序各处一致。
func lockListenLogFile(logPath string) func() {
	f, err := os.OpenFile(logPath+".lock", os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		slog.Warn("listen log: lock file unavailable, continuing without it", "err", err)
		return func() {}
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		f.Close()
		slog.Warn("listen log: flock failed, continuing without it", "err", err)
		return func() {}
	}
	return func() {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		f.Close()
	}
}
