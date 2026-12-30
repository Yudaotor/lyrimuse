package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/spawn"
)

// Bergamot(Firefox 的本机翻译引擎):机翻链里的一级,默认顺序在 Google 之后、MyMemory 之前,先后由翻译来源列表定。默认关。
// 模型由 App 按语言方向下载到 bergamotModelsDir,引擎只读;翻译在 helper 子进程里做,翻完就退。见 10 章决策 95。

const (
	bergamotHelperName = "lyrics-translate-bergamot"
	// bergamotModelsDirName:数据目录下放模型的文件夹,每个方向一个子目录(「ja-en」)。跟 App 侧 BergamotModelInstaller.directoryName 同一个字面量。
	bergamotModelsDirName = "translation-models"
)

// bergamotTranslateTimeout 一组最多等多久,两跳合计。后台优先级下整首歌常规几秒,给的余量是留给 Intel 机器和系统繁忙时的。
var bergamotTranslateTimeout = 40 * time.Second

// bergamotSlot:同一时刻只跑一个 helper。一个模型建图要 0.6～0.8 GB 内存,几首歌同时补译时叠起来会把小内存的机器拖进换页。
var bergamotSlot = make(chan struct{}, 1)

// bergamotSkips 记着哪几组「源语言 → 目标语言」暂时走不通(缺模型、超时、helper 崩了)。目标那一格带着模型目录的修改时间,
// 装了或删了模型就不再作数。
var bergamotSkips = &onDeviceSkipTable{until: map[onDeviceSkipKey]time.Time{}}

// errBergamotModelMissing:这个方向(或两跳里的一跳)没下载模型。也算 errOnDeviceUnavailable。
var errBergamotModelMissing = fmt.Errorf("%w: translation model not downloaded", errOnDeviceUnavailable)

// errBergamotNotNeeded:helper 认出来本来就是目标语言,或者认不出语种。算回了话:再问一遍还是这样。也算 errOnDeviceUnavailable。
var errBergamotNotNeeded = fmt.Errorf("%w: same or undetected language", errOnDeviceUnavailable)

// errLocalTranslationUnavailable:翻译来源列表里只开着本机的几级,而它们没有一级接得住这首歌(语言包、模型没下载,或 helper 没回话)。
// 跟断网一样只节流、不记一次尝试:用户随后下载了模型还要能翻。
var errLocalTranslationUnavailable = errors.New("no local translation available")

// bergamotModelsDir 是模型根目录;测试换成临时目录。
var bergamotModelsDir = func() string {
	dir := configDir()
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, bergamotModelsDirName)
}

// bergamotModelsStamp:模型目录最后一次增删方向的时间(UnixNano),没有这个目录返回 0。App 下载好一个方向后整个子目录改名进来、
// 删除时整个移走,目录的修改时间跟着变。
func bergamotModelsStamp() int64 {
	fi, err := os.Stat(bergamotModelsDir())
	if err != nil {
		return 0
	}
	return fi.ModTime().UnixNano()
}

// bergamotModelsChangedSince:开着 Bergamot,而且 ts(秒)之后增删过模型。上一次没翻成的歌这时值得再试一次。
func bergamotModelsChangedSince(ts int64) bool {
	return features().translationEngineOn(translationEngineBergamot) && bergamotModelsStamp()/int64(time.Second) > ts
}

// memoryPressureCritical:系统内存压力到了「严重」。这时不起 helper,免得它把别的 App 挤掉。
var memoryPressureCritical = func() bool {
	level, err := syscall.SysctlUint32("kern.memorystatus_vm_pressure_level")
	return err == nil && level >= 4
}

// bergamotTranslator 是实际调用的翻译;测试换成假的。
var bergamotTranslator = bergamotTranslate

// translateWithBergamot 把 texts 里 idx 那几行(升序)交给 Bergamot,返回值同 translateIndexesLocally。关着、没装模型、内存吃紧时
// 整个 idx 都算没回话。
func translateWithBergamot(ctx context.Context, target string, texts []string, idx []int, out []string, sources translationSources) (pending, unanswered []int) {
	stamp := bergamotModelsStamp()
	if len(idx) == 0 || !features().translationEngineOn(translationEngineBergamot) || stamp == 0 {
		return idx, idx
	}
	if memoryPressureCritical() {
		log.Printf("translate: memory pressure is critical, skipping bergamot")
		return idx, idx
	}
	select {
	case bergamotSlot <- struct{}{}:
		defer func() { <-bergamotSlot }()
	case <-ctx.Done():
		return idx, idx
	}
	return translateIndexesLocally(ctx, localTranslationStage{
		name:          "bergamot",
		translate:     bergamotTranslator,
		timeout:       bergamotTranslateTimeout,
		skips:         bergamotSkips,
		skipTag:       fmt.Sprintf("@%d", stamp),
		skipOnFailure: true,
	}, target, texts, idx, out, sources)
}

// bergamotTranslate 起 helper 翻一批,source 为空时由 helper 认。源和目标都不是英语时 helper 一次只翻到英语(见它的头注),
// 这里再起一个进程翻第二跳。
func bergamotTranslate(ctx context.Context, source, target string, lines []string) ([]string, error) {
	if target == "" || len(lines) == 0 {
		return nil, errOnDeviceUnavailable
	}
	first, err := runBergamotHelper(ctx, appleLangCode(source), target, lines)
	if err != nil {
		return nil, err
	}
	got := first.Lines
	if first.Target != target {
		for i := range got {
			got[i] = cleanBergamotLine(lines[i], got[i], first.Target)
		}
		second, err := runBergamotHelper(ctx, first.Target, target, got)
		if err != nil {
			// 第二跳的源是中转的英语;跳过表要的是这一组原本的源语言。
			if errors.Is(err, errBergamotModelMissing) {
				return nil, withMissingSource(errBergamotModelMissing, first.Source)
			}
			return nil, err
		}
		if second.Target != target {
			return nil, fmt.Errorf("%s stopped at %q on the way to %q", bergamotHelperName, second.Target, target)
		}
		got = second.Lines
	}
	for i := range got {
		got[i] = cleanBergamotLine(lines[i], got[i], target)
	}
	return got, nil
}

// bergamotReply 是 helper 出参,字段跟 lyrics-translate-bergamot.mm 头注是同一份跨进程契约。
type bergamotReply struct {
	OK      bool     `json:"ok"`
	Source  string   `json:"source"`
	Target  string   `json:"target"` // 这一跳翻到了哪种语言
	Lines   []string `json:"lines"`
	Reason  string   `json:"reason"`
	Missing []string `json:"missing"`
}

// bergamotHelperPath 是 helper 的位置,跟引擎同在 .app 的 Resources 里;测试换成假脚本。
var bergamotHelperPath = func() string {
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	return filepath.Join(filepath.Dir(exe), bergamotHelperName)
}

func runBergamotHelper(ctx context.Context, source, target string, lines []string) (bergamotReply, error) {
	bin := bergamotHelperPath()
	if _, err := os.Stat(bin); err != nil {
		return bergamotReply{}, errOnDeviceUnavailable
	}
	payload, err := json.Marshal(struct {
		Source string   `json:"source,omitempty"`
		Target string   `json:"target"`
		Models string   `json:"models"`
		Lines  []string `json:"lines"`
	}{Source: source, Target: target, Models: bergamotModelsDir(), Lines: lines})
	if err != nil {
		return bergamotReply{}, fmt.Errorf("marshal translate request: %w", err)
	}
	cmd := spawn.CommandContext(ctx, bin)
	cmd.Stdin = bytes.NewReader(payload)
	out, runErr := cmd.Output()
	return parseBergamotReply(out, runErr, len(lines))
}

// parseBergamotReply 解析 helper 的输出:没翻成时退出码非 0,原因在 stdout 的 JSON 里,所以先解析再看 runErr。
func parseBergamotReply(out []byte, runErr error, n int) (bergamotReply, error) {
	var res bergamotReply
	if err := json.Unmarshal(out, &res); err != nil {
		if runErr != nil {
			return bergamotReply{}, fmt.Errorf("run %s: %w", bergamotHelperName, runErr)
		}
		return bergamotReply{}, fmt.Errorf("parse %s output: %w", bergamotHelperName, err)
	}
	if !res.OK {
		switch res.Reason {
		case "same-language", "undetected-source":
			return bergamotReply{}, errBergamotNotNeeded
		case "model-missing":
			log.Printf("translate: bergamot model not downloaded (%s)", strings.Join(res.Missing, ", "))
			return bergamotReply{}, withMissingSource(errBergamotModelMissing, res.Source)
		}
		return bergamotReply{}, fmt.Errorf("%s: %s", bergamotHelperName, res.Reason)
	}
	if len(res.Lines) != n {
		return bergamotReply{}, fmt.Errorf("%s returned %d lines for %d", bergamotHelperName, len(res.Lines), n)
	}
	return res, nil
}

// cleanBergamotLine 收拾这批模型的标点习惯:原文行末没有句号时去掉补上的句号(cleanYTMusicTranslation);中日文目标把挨着汉字、
// 假名的半角标点换成全角,原文没有间隔号时去掉译文汉字之间的(拟声词被当成人名,「拉拉·拉拉」);弯引号按目标语言归一。
func cleanBergamotLine(orig, tr, target string) string {
	tr = cleanYTMusicTranslation(orig, tr)
	base := translationLangBase(target)
	if base != "zh" && base != "ja" {
		if base == "en" {
			tr = straightQuotes.Replace(tr)
		}
		return tr
	}
	keepDots := strings.ContainsAny(orig, "·・")
	in := []rune(tr)
	out := make([]rune, 0, len(in))
	for i := 0; i < len(in); i++ {
		r := in[i]
		prevCJK := i > 0 && isCJKTextRune(in[i-1])
		next := i + 1
		for next < len(in) && in[next] == ' ' {
			next++
		}
		nextCJK := next < len(in) && isCJKTextRune(in[next])
		if r == '·' && !keepDots && prevCJK && nextCJK {
			continue
		}
		if full, ok := fullWidthPunct[r]; ok && prevCJK && (nextCJK || next == len(in)) {
			out = append(out, full)
			i = next - 1 // 全角标点后面不留空格
			continue
		}
		out = append(out, r)
	}
	return string(out)
}

var straightQuotes = strings.NewReplacer("’", "'", "‘", "'", "“", `"`, "”", `"`)

var fullWidthPunct = map[rune]rune{',': '，', '?': '？', '!': '！', ':': '：', ';': '；'}

// isCJKTextRune:汉字、假名、中文标点和全角符号。
func isCJKTextRune(r rune) bool {
	switch {
	case r >= 0x3000 && r <= 0x30FF, r >= 0x3400 && r <= 0x9FFF, r >= 0xF900 && r <= 0xFAFF, r >= 0xFF00 && r <= 0xFFEF:
		return true
	}
	return r == '“' || r == '”' || r == '‘' || r == '’'
}
