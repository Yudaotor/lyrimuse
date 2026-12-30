package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// 罗马音预生成。
//
// 在此之前罗马音只有两条路:歌词源自带(`lyrics_roma`),或者 App 在播放时现算
// (LyricsSyncEngine 的客户端兜底)。现算那条有两个实打实的缺陷:
//   ① **导不出去**。lyrics_roma 会被 exportLyricsFiles 写成 `.roma.lrc` 文件,现算的不会
//      —— 用户把歌词文件夹拷到别处、或用别的播放器读,罗马音就丢了。这是唯一真正值得为
//      它动手的理由(省 CPU 不是:App 侧 20Hz 热路径本来就有按行记忆化)。
//   ② 统计口径对不上:实测某台机器 3566 条里只有 114 条带 lyrics_roma(3.2%),而实际
//      显示罗马音的远多于此。
//
// 为什么必须起子进程,而粤拼不用:**差异从来不是"要不要缓存",是"谁算得出来"**。
// 粤拼是纯查表(rime-cantonese 词典 go:embed 进本二进制,见 jyutping.go),Go 自己就算得出。
// 而日文读音**必须**走 CFStringTokenizer 形态分析(不能用 ICU 通用音译:汉字是中日共用的,
// Any-Latin 会一律按普通话读,「火曜日の朝は」→"huǒ yào rìno cháoha"),中文走 ICU
// `.toLatin` 加系统中文分词器(MandarinReading)—— 这两样是 Apple 的系统能力,Go 里没有对应物;韩文按读音规则
// (KoreanRomanization),跟 App 现算共用同一份 Swift 实现,不在这里另写一份。所以拆成
// lyrics-romanize 这个 Swift 子进程,跟 lyrics-translate 同一个形态。
//
// helper 内部走的是 `Romanizer.lineReading`,跟 App 播放时的客户端兜底**是同一个函数**。
// 这一点是这条特性能不能成立的前提:预生成的产物必须跟现算逐字一致,否则同一首歌"装了
// 缓存"和"现算"读音不一样 —— 那种不一致不报错,只表现成用户偶尔觉得"某句罗马音怎么变了"。

// 一次调用的上限。本机实测一首 40 行日文歌(最慢的那一档,要走形态分析)在毫秒量级,
// 20 秒是给"歌词特别长 + 机器正忙"留的余量,不是常态预期。超时就当这首没有罗马音,
// 下一轮解析会自然再试一次。
const romanizeHelperTimeout = 20 * time.Second

// romanizeRequest 是 lyrics-romanize 的入参。LegacyKoreanRoma、StaleRoma 只在启动迁移里带(见 koreanroma.go、staleroma.go)。
// KanaDonor 是条目借来的假名标注(LyricsKana,见 kanadonor.go),正文自己不带 `[kana:]` 时读音按它标。
type romanizeRequest struct {
	Lyrics           string `json:"lyrics"`
	KanaDonor        string `json:"kana_donor,omitempty"`
	LegacyKoreanRoma string `json:"legacy_korean_roma,omitempty"`
	StaleRoma        string `json:"stale_roma,omitempty"`
}

// romanizeReply 是 lyrics-romanize 的回包。ok:false 时原因在 Reason(no-romanization / empty-input / not-legacy
// 都是正常结论,不是故障);LegacyChecked 只在带了 legacy_korean_roma、判过是旧版时为真,StaleChecked 同理对 stale_roma;
// StaleCleared:判过是过时的预生成、而现在整首不该有读音(Roma 为空)。
// WorldReadings:helper 会出读音的那套日 / 韩 / 中以外文字的版本(每个回包都带,跟 migrationWorldRomaVersion 是同一个数),
// 补存量那道靠它认旧 helper(worldroma.go)。
type romanizeReply struct {
	OK            bool   `json:"ok"`
	Roma          string `json:"roma"`
	Reason        string `json:"reason"`
	LegacyChecked bool   `json:"legacy_checked"`
	StaleChecked  bool   `json:"stale_checked"`
	StaleCleared  bool   `json:"stale_cleared"`
	WorldReadings int    `json:"world_readings"`
}

// errRomanizeHelperMissing:没走 build.sh 打包(直接 go build 跑引擎)时找不到 helper。
var errRomanizeHelperMissing = errors.New("lyrics-romanize helper not found")

// onDeviceRomanize 调 lyrics-romanize 把整份逐行 LRC 转成罗马音 LRC。
// 返回空串 = 这首歌本来就没什么可注音的(纯拉丁歌词等),不是错误。
func onDeviceRomanize(lyrics, kanaDonor string) (string, error) {
	if lyrics == "" {
		return "", nil
	}
	reply, err := runLyricsRomanize(romanizeRequest{Lyrics: lyrics, KanaDonor: kanaDonor})
	if errors.Is(err, errRomanizeHelperMissing) {
		// 静默降级成"这首没有预生成罗马音",App 侧的客户端兜底照常工作,不该因此报错刷日志。
		return "", nil
	}
	if err != nil || !reply.OK {
		return "", err
	}
	return reply.Roma, nil
}

// lyricsRomanizeBin:lyrics-romanize 的路径,跟引擎在同一个目录。单测换成假的 helper。
var lyricsRomanizeBin = func() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.Join(filepath.Dir(exe), "lyrics-romanize"), nil
}

// runLyricsRomanizeRaw 起一次 lyrics-romanize,交回它写在 stdout 上的原样。退出码非 0 时 stdout 照样交回,连同错误。
func runLyricsRomanizeRaw(req any, timeout time.Duration) ([]byte, error) {
	bin, err := lyricsRomanizeBin()
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(bin); err != nil {
		return nil, errRomanizeHelperMissing
	}
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal romanize request: %w", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := spawn.CommandContext(ctx, bin)
	cmd.Stdin = bytes.NewReader(payload)
	return cmd.Output()
}

// runLyricsRomanize 起一次 lyrics-romanize,交回解出来的回包。
func runLyricsRomanize(req romanizeRequest) (romanizeReply, error) {
	out, err := runLyricsRomanizeRaw(req, romanizeHelperTimeout)
	if err != nil && len(out) == 0 {
		if errors.Is(err, errRomanizeHelperMissing) {
			return romanizeReply{}, err
		}
		return romanizeReply{}, fmt.Errorf("run lyrics-romanize: %w", err)
	}
	// helper 用退出码非 0 表示"没产出",但原因写在 stdout 的 JSON 里 —— 先解析再判错,
	// 别把"这首本来就是拉丁字母"报成执行失败。同 onDeviceTranslate 的处理。
	var reply romanizeReply
	if jsonErr := json.Unmarshal(out, &reply); jsonErr != nil {
		if err != nil {
			return romanizeReply{}, fmt.Errorf("run lyrics-romanize: %w", err)
		}
		return romanizeReply{}, fmt.Errorf("parse lyrics-romanize output: %w", jsonErr)
	}
	return reply, nil
}

// onDeviceRomanizer 是 maybeGenerateHelperRoma 实际调用的 helper;测试换成计数的假实现。
var onDeviceRomanizer = onDeviceRomanize

// maybeGenerateHelperRoma:这一轮没有任何源给出罗马音、粤拼也没接手时,交给 helper 生成
// 一份(日文/韩文/中文,以及 worldroma.go 那几种文字)。
//
// 只在 LyricsRoma **原本为空**时补 —— 跟 maybeGenerateJyutpingRoma 同一条规矩:绝不
// 覆盖任何源自己给出的罗马音,哪怕语种判断这次翻车,也不会把已经可用的内容换掉。
//
// **不看用户的语言开关**(RomanizationScripts:日/韩/拼音/粤拼)。那是纯展示层开关
// (App 侧 romanizationAllowed 那道闸在读取 lyrics_roma **之前**),生成不看它 —— 跟粤拼
// 同一个口径。理由:开关是可以随时改的,而生成是一次性的;按开关生成的话,用户打开中文
// 拼音那一刻,存量的几千首中文歌全都得回补一遍,又是一套重扫逻辑。
//
// 文字系统闸(dominantScript)不是可有可无的优化:没有它,每一首纯英文歌都要白起一次子进程。
func (e *enrichEntry) maybeGenerateHelperRoma() {
	if !e.shouldGenerateHelperRoma() {
		return
	}
	roma, err := onDeviceRomanizer(e.Lyrics.String(), e.LyricsKana)
	if err != nil {
		// 这一条先空着,missingroma.go 的定期补算会再试。
		warnf("romanize: helper failed lyrics_bytes=%d: %v", e.Lyrics.Len(), err)
		return
	}
	if roma == "" {
		return
	}
	e.LyricsRoma = bt(roma)
}

// shouldGenerateHelperRoma:该不该为这一条起 helper。
//
// 单独抽出来是为了**能被测到**。判据本身(尤其"已有罗马音就不动"和"粤语该让粤拼先手")
// 是这个功能唯一会造成破坏的地方,而 maybeGenerateHelperRoma 要起子进程 —— 测试二进制旁边
// 没有 lyrics-romanize,直接测那个函数会因为"helper 找不到 → 静默返回"而**恒真通过**,
// 那是一条证明不了任何东西的测试。判据是纯函数,测它才有意义。
func (e *enrichEntry) shouldGenerateHelperRoma() bool {
	// 台语歌不标普通话拼音,见 hokkien.go;粤语歌的读音只认粤拼,粤拼转不出来时 helper 给的也是普通话拼音。
	if e.Lyrics.IsZero() || !e.LyricsRoma.IsZero() || e.SongLanguage == songLanguageHokkien || e.SongLanguage == songLanguageCantonese {
		return false
	}
	switch dominantScript(e.Lyrics.String()) {
	case scriptHan, scriptKana, scriptHangul:
		return true
	}
	// 英文行占多数的韩文歌:主体文字判成拉丁(有假名的 dominantScript 已经判成日文),带谚文的那几行照样要读音
	// (导出的 .roma.lrc)。汉字要满 helperRomaMinHan 个:英文歌里一行中文署名不值得起子进程,而中文歌配了一长串
	// 英文署名(「Strings Arrangement」「Mastering Studio」)时字母数会超过正文的汉字数,不能因此不生成(10 章决策 64)。
	lyrics := e.Lyrics.String()
	if strings.ContainsFunc(lyrics, func(r rune) bool { return unicode.Is(unicode.Hangul, r) }) {
		return true
	}
	return hasHelperRomaHan(lyrics) || hasWorldReadingScript(lyrics)
}

// helperRomaMinHan:主体文字判成拉丁的歌,汉字至少要有这么多才值得起 helper(跟 worldReadingMinLetters 同一个量级)。
const helperRomaMinHan = 20

func hasHelperRomaHan(lyrics string) bool {
	n := 0
	for _, r := range lyrics {
		if unicode.Is(unicode.Han, r) {
			n++
			if n >= helperRomaMinHan {
				return true
			}
		}
	}
	return false
}

// maybeGenerateRoma 是罗马音兜底的**唯一入口**,顺序固定:
//
//	① 粤拼、台罗(纯查表,本进程算得出,只认粤语、台语,maybeGenerateLookupRoma);
//	② helper(日/韩/中和 worldroma.go 那几种文字,要 Apple 系统能力)。
//
// 顺序不能反。粤拼带数字声调、是专门为粤语做的词典查表,质量高于 helper 那条通用
// ICU 音译(粤语汉字走 .toLatin 会出普通话拼音,完全不对)。两个函数都只在 LyricsRoma
// 为空时才动手,所以①先跑就等于"粤语优先用粤拼"。
//
// ②要起子进程,**不能在持 enrichMu 时调**:首次解析(resolveTrackEnrichment)本来就不持锁,直接调它;
// 升级重试 / 重评分改动条目时持着锁,走 generatedRomaFor(锁外先算)+ applyPregeneratedRoma(锁里填)。
// 别在各处单独调①,第二步会被静默漏掉。
func (e *enrichEntry) maybeGenerateRoma() {
	e.maybeGenerateLookupRoma()
	e.maybeGenerateHelperRoma()
}

// maybeGenerateLookupRoma:纯查表的两种读音,粤语歌的粤拼、台语歌的台罗。持锁调也便宜。
func (e *enrichEntry) maybeGenerateLookupRoma() {
	e.maybeGenerateJyutpingRoma()
	e.maybeGenerateTailoRoma()
}

// generatedRomaFor 按 maybeGenerateRoma 的规则给这份正文算一份罗马音(sourceRoma 非空就原样返回)。kanaDonor 是条目
// 写完这一轮会带的借来假名标注(nextLyricsKana)。可能起 lyrics-romanize 子进程(平均几十毫秒,超时 20 秒),调用方别持 enrichMu。
func generatedRomaFor(lyrics, sourceRoma, songLanguage, kanaDonor string) string {
	e := enrichEntry{Lyrics: bt(lyrics), LyricsRoma: bt(sourceRoma), SongLanguage: songLanguage, LyricsKana: kanaDonor}
	e.maybeGenerateRoma()
	return e.LyricsRoma.String()
}

// applyPregeneratedRoma 把锁外用 generatedRomaFor 算好的罗马音填进来(本字段为空时才填)。prepared 为空
// (锁外判断这一轮不会换正文、没算)就只补粤拼、台罗:纯查表,持锁也便宜;helper 那一步留给下一次解析。
func (e *enrichEntry) applyPregeneratedRoma(prepared string) {
	if !e.LyricsRoma.IsZero() {
		return
	}
	if prepared != "" {
		e.LyricsRoma = bt(prepared)
		return
	}
	e.maybeGenerateLookupRoma()
}
