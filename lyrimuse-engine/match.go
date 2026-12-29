package main

import (
	"context"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"maps"
	"math"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"unicode"
	"unicode/utf8"
)

// 小数部分可选:`[mm:ss]` 也是合法的 LRC 时间戳,App 的 LRCParser 同样认。要求小数的话只用这种写法的歌词
// 整份被判成「没有时间戳」,重挂、平移、曲长端点也都看不到这些行。分钟到三位:播客、听书、长混音过了 99:59 照样是时间戳。
var lrcTimestampRe = lazyRE(`\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]`)
var lrcTimestampCaptureRe = lazyRE(`\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]`)

// isTimedLRC reports whether s is genuinely逐行加了时间戳的 LRC 歌词，而不是网易云/
// QQ 音乐偶尔返回的"纯文本歌词"——后者可能带 [Verse 1]/[Chorus] 这类段落标签,或者只有
// 开头一行作词/作曲 credit 信息被打了个孤立时间戳,其余全是无时间戳纯文本,单看"字符串
// 里有没有方括号"区分不出这两者。要求至少 3 行、且过半的行真的带 [mm:ss.xx] 格式时间戳,
// 才认为是可用的逐行 LRC。
//
// 空行不进分母:「每句之间空一行」的 LRC 一半是空行,算进去就判成没有时间戳。时间戳还要至少有三个
// 不同的值:整份都挂同一个时间戳(QQ 偶尔回一份全 `[00:00.00]` 的歌词)实际上是纯文本,当成逐行
// 歌词会一句都对不上,却照样拿行数、专辑、标题的分跟真歌词竞争。
//
// 不按长度设上限:应答体读取时已经封顶,这里再截会把长曲目、长篇口播的逐行歌词判成没有时间戳(见 09 章决策 421)。
func isTimedLRC(s string) bool {
	if s == "" {
		return false
	}
	nonEmpty, timedLines := 0, 0
	distinct := map[int]bool{}
	for _, l := range strings.Split(s, "\n") {
		if strings.TrimSpace(l) == "" {
			continue
		}
		nonEmpty++
		m := lrcTimestampCaptureRe.FindStringSubmatch(l)
		if m == nil {
			continue
		}
		timedLines++
		if len(distinct) < 3 {
			distinct[lrcCaptureMs(m)] = true
		}
	}
	return timedLines >= 3 && timedLines*2 >= nonEmpty && len(distinct) >= 3
}

// lrcCaptureMs 把 lrcTimestampCaptureRe 的一个匹配换算成毫秒。
func lrcCaptureMs(m []string) int {
	mm, _ := strconv.Atoi(m[1])
	ss, _ := strconv.Atoi(m[2])
	return (mm*60+ss)*1000 + lrcFracMs(m[3])
}

// cjkRatio 是去掉时间戳标签后,歌词正文里中日韩表意文字(\p{Han})占非空白字符的比例。
func cjkRatio(s string) float64 {
	stripped := replaceLRCTimestamps(s, "")
	total, cjk := 0, 0
	for _, r := range stripped {
		if unicode.IsSpace(r) {
			continue
		}
		total++
		if unicode.Is(unicode.Han, r) {
			cjk++
		}
	}
	if total == 0 {
		return 0
	}
	return float64(cjk) / float64(total)
}

// isProbablyWrongLanguageLyrics 判断"本地标签明明是非中文(歌手名+歌名都不含中文),
// 但解析出来的'原文'歌词却大半是中文"这种明显文不对题的情况——通常是上传者把翻译当
// 原文传错了。本地标签本身就是中文时不适用这条判断(中文歌配中文"原文"歌词完全正常，
// 不该被当成异常拦下来)。
//
// 两道豁免对症的信号不一样。举例:方大同《南音》的正确候选曾被判成"语言跟这首歌
// 对不上"——Apple Music 本地标签罗马化写成 artist="Khalil Fong" / title="Nanyin",两者都不含汉字。
// 这首歌本来就是中文歌,只是标签用了罗马化/英文转写,localArtist/localTitle 天生测不出
// "这首歌是不是中文歌",只能测出"标签写法用的是什么字符集"。
//
//   - candidateArtist:候选源自己确认匹配到的那位歌手的名字(qq/kugou/lrclib 等报的是
//     各源曲库里的写法,候选进打分之前已经过了各源自己的歌手身份闸,见第 09 章"歌手闸
//     三档")。它本身含汉字,说明候选源认得这位歌手的中文名,这条候选大概率是"这位歌手
//
// 的中文歌"而不是"传错语言的翻译"。 这道豁免对上面《南音》这个例子本身**没有**
//
//	  生效——LRCLIB 索引这首歌的元数据同样是罗马化写法("Khalil Fong"/"Nanyin"),它没有
//	  中文数据可给,candidateArtist 也是拉丁字母。留着这道豁免是因为它能覆盖另一类更
//	  常见的场景:候选来自 qq/kugou/netease 这类天然用中文曲库索引的源,即使本地标签是
//	  罗马化写法,它们报出来的歌手名往往就是中文。
//	- knownArtistAlias(localArtist):手工登记表(下面 artistAliasTable)里如果恰好
//
// 登记了这个罗马化写法对应哪个中文名,就不该让语言闸凭字符集猜错语言。提醒 "Khalil
//
//	  Fong"到"方大同" 这条已经从表里删掉了(下面 resolvedArtistCJKHint 这道通用豁免
//	  已经能查到,不需要手工登记),表现在只剩两条通用机制都覆盖不了的残留案例(见
//	  artistAliasTable 头注)——这道豁免的存在意义没变,只是覆盖面从"手工登记过的
//	  几十个"缩到了"这两个"。
//	- resolvedArtistCJKHint(localArtist):通用替代,处理手工表没登记的情况——举例
//	  (那英《微笑着离去》):本地标签罗马化成"Na Ying",LRCLIB 报的 candidateArtist 同样是罗马化
//	  写法,手工表也没登记(不是每个知名歌手都恰好被人工录入过),真实的中文歌词被误判
//	  拒收。手工表不该靠"一个个补"来堵这类缺口——canonicalArtistViaMusicBrainz/
//	  musicBrainzArtistAliases 这两条 resolve 流程里本来就在跑的通用 MusicBrainz 查询,
//	  只要为了别的目的(CanonicalArtist 解析/retryArtistIdentities 别名重试)查过这位
//	  歌手一次,答案就已经缓存在 artistAliasCache/mbPrimaryNameCache 里,这里直接
//	  只读窥探(不主动发起新请求,不把这个纯函数变成隐性网络调用),命中就跟手工表
//	  同等对待。覆盖面从"手工登记过的几十个"变成"MusicBrainz 认识、且本次 resolve
//	  链路里其它步骤已经查过的所有歌手"。
//
// 三道豁免任一成立即可,都基于 cjkRatio 恒等式:空字符串(旧调用点/测试没传
// candidateArtist,或者 localArtist 不在表里/缓存里)的 cjkRatio 恒为 0,不触发豁免,
// 行为跟改动前逐字节一致。
func isProbablyWrongLanguageLyrics(localArtist, localTitle, candidateArtist, lyrics string) bool {
	if cjkRatio(localArtist) > 0 || cjkRatio(localTitle) > 0 {
		return false
	}
	if cjkRatio(candidateArtist) > 0 || cjkRatio(knownArtistAlias(localArtist)) > 0 ||
		cjkRatio(resolvedArtistCJKHint(localArtist)) > 0 {
		return false
	}
	return cjkRatio(lyrics) > 0.5
}

// creditLineRe 匹配"作词/作曲/编曲/制作人/演唱/混音/录音: xxx"或英文对应写法开头的行——
// 要求出现在行首(去掉时间戳、trim 空白之后),不匹配"作词"这类词恰好出现在正文歌词句子
// 中间的情况(那种情况极罕见,但宁可放过也不误杀真歌词)。
var creditLineRe = lazyRE(`(?i)^(作词|作曲|编曲|制作人|演唱|混音|录音|lyrics by|composed by|written by|produced by|arranged by)\s*[:：]`)

// genericHanCreditLineRe 是 creditLineRe 的结构化补充:网易云对
// 纯音乐/配乐类曲目偶尔会把完整制作人员名单当"歌词"返回,每行都带真实时间戳(能通过
// isTimedLRC),但角色名(指挥/混音师/贝斯/中提琴/吉他/大提琴/母带工程师……)远超
// creditLineRe 手工枚举的那几个词,枚举法天然堵不完。改成认"短中文标签+冒号+人名"这个
// 结构本身——不管标签具体是什么词,只要是 1~8 个汉字紧跟冒号,大概率就是"角色: 姓名"这种
// 职员表格式,不是真正在唱的歌词正文(真歌词句子极少长这个形状)。故意只匹配汉字标签(不
// 含数字/字母),避免误伤"1、2、3："这类真歌词里可能出现的编号或场景标签。
var genericHanCreditLineRe = lazyRE(`^\p{Han}{1,8}[:：]`)

// isCreditLine 判断去掉时间戳/trim 过的一行文本是不是"角色: 人名"这种职员表格式——
// creditLineRe(手工枚举的中英文关键词)和 genericHanCreditLineRe(结构化兜底)两条规则
// 任一命中即算,理由分别见各自的注释。同形异码字(「制作⼈」)先换回标准字再比(hancompat.go)。
func isCreditLine(text string) bool {
	if !hasLabelColon(text) {
		return false
	}
	text = normalizeHanCompat(text)
	return creditLineRe.MatchString(text) || genericHanCreditLineRe.MatchString(text)
}

// 「标签 空白 冒号」跟 `OP：xxx` 这两种排版,是 isCreditLine 两条正则都够不着的署名行:
// genericHanCreditLineRe 要求汉字**紧跟**冒号,`人声 : 甲`、`母带 : 乙`、`鼓 : 丙` 全部漏过;
// creditLineRe 的词表是中英文角色名,认不得拉丁字母的版权方标签。两种都会以"整行拉丁字母
// 比汉字多"的形态被 dominantScript 判成外语行,也都会被 lastLRCTimestampSecs 当成曲末。
var spacedHanCreditLineRe = lazyRE(`^\p{Han}{1,8}[\s\x{3000}]+[:：]`)

// 版权方标签只枚举这四个缩写,别放开成"任意短拉丁串 + 冒号":真歌词里 `Oh :` `I :` 这种
// 形状出得来,枚举法在这里比结构判定安全。
var copyrightLabelRe = lazyRE(`(?i)^(OP|SP|OA|SA)[\s\x{3000}]*[:：]`)

// 中文职务后面紧跟英文职务再冒号:`作曲Composer : 甲`、`母带工程师 Mastering Engineer : 乙`、
// `编曲 & 制作Arrangers & Producers：丙`(网易云纯音乐占位前面的职员表常这么写)。上面两条都要求汉字之后直接是冒号或空白加冒号,
// 认不出。英文那段只认字母、空白和 & / . ' ( ) -,冒号前最多 60 个字符,至少两个字母(`A&R` 算):只有一个字母的是
// 句中插进来的演唱者标签(`一句歌词 G：下一句`),别放宽成一个。只进宽松版,见 09 章决策 235。
var bilingualCreditLabelRe = lazyRE(`^\p{Han}{1,8}(?:[\s\x{3000}]*[&/、][\s\x{3000}]*\p{Han}{1,8})*[\s\x{3000}]*[A-Za-z][\s&/.'()\-]*[A-Za-z][A-Za-z\s&/.'()\-]{0,60}[:：]`)

// 下面几种排版只在判「整份只有署名」时认(isCreditTableLine),不进 isRelaxedCreditLine:打分里「哪几行算正文」的口径不动。
//
// 几个中文职务用 / & 、 连写再冒号:`作曲/编曲 : 甲`、`立体声/杜比全景声混音工程师：乙`。单个职务最长 10 个字。
var joinedHanCreditLabelRe = lazyRE(`^\p{Han}{1,10}(?:[\s\x{3000}]*[&/、][\s\x{3000}]*\p{Han}{1,10})+[\s\x{3000}]*[:：]`)

// 中文职务加英文职务、用竖线隔开人名:`作曲 Music｜甲`、`錄音工程師 Recording Engineer｜乙`。英文那段必须有,
// 只有中文加竖线的不认。
var barCreditLabelRe = lazyRE(`^\p{Han}{1,10}[\s\x{3000}]*[A-Za-z][A-Za-z\s&/.'()\-]{0,60}[A-Za-z][\s\x{3000}]*[｜|]`)

// 中文职务最长到 10 个字,可带英文职务,冒号前可有空格:`母带后期处理工程师Mastering Engineer：甲`、`母带后期处理录音室：乙`。
// 宽松版那几条只认到 8 个字。
var longHanCreditLabelRe = lazyRE(`^\p{Han}{1,10}(?:[\s\x{3000}]*[A-Za-z][A-Za-z\s&/.'()\-]{0,60}[A-Za-z])?[\s\x{3000}]*[:：]`)

// 英文职务加冒号:`Keyboard：甲`、`Recording Engineers：乙`、`Sitar : 丙`。真歌词里也长得出这个形状(`Oh : …`),
// 所以只在同一份里已有至少 creditTableAnchorLines 行别的署名时才算(isCreditOnlyLRC)。
var latinCreditLabelRe = lazyRE(`^[A-Za-z][A-Za-z\s&/.'()\-]{0,40}[\s\x{3000}]*[:：][\s\x{3000}]*\S`)

// creditTableAnchorLines:英文职务行要算署名,同一份里先得有这么多行别的署名。
const creditTableAnchorLines = 3

// isCreditTableLine:判「整份只有署名」(isCreditOnlyLRC、isInstrumentalPlaceholderLyric)时算署名的行 —— 宽松版
// 加上面三种中文排版;演唱者标签(`男：…`、`男/女：…`)不算,同宽松版。见 09 章决策 442、445。
func isCreditTableLine(text string, speakers map[string]bool) bool {
	if isRelaxedCreditLine(text, speakers) {
		return true
	}
	if !hasLabelColon(text) && strings.IndexByte(text, '|') < 0 && !strings.Contains(text, "｜") {
		return false
	}
	text = normalizeHanCompat(text)
	if len(speakers) > 0 {
		if label, _, ok := lyricSplitLabel(text); ok && speakers[label] {
			return false
		}
	}
	return joinedHanCreditLabelRe.MatchString(text) || barCreditLabelRe.MatchString(text) || longHanCreditLabelRe.MatchString(text)
}

// isRelaxedCreditLine 是 isCreditLineWithSpeakers 多认上面两种排版的版本。
//
// 两套判据是**故意**分开的,别合并成一套:
//   - 严格版(isCreditLine / isCreditLineWithSpeakers)喂着内嵌译文对齐 —— 误判的代价是对错行,宁可漏也不能多杀。
//     只剩署名的判废(isCreditOnlyLRC)用的是比宽松版还宽的 isCreditTableLine:它要整份去掉署名后正文不到 3 行才判,
//     一首真歌的正文行不会都长成署名的样子。
//   - 宽松版喂打分里所有「哪几行算正文」的口径:曲长端点(lastLRCTimestampSecs)、整首显示轴(timelineLines /
//     displayedTimeline)、正文共识与行数(lyricConsensusBody / eachContentLyricLine),外加**翻译选行**和**纯音乐占位判定**。
//     这几处多认一行署名只是少算一行正文,同一首歌各家署名排版不同,用严格版会让带这类排版的那家正文里多出几行、
//     共识相似度、行数、时间轴分组都被拖偏。见 09 章决策 354。
//
// 演唱者标签(男：/女：)的豁免两套都走,理由见 lyricspeaker.go;正文那几处先按标签剥出正文,剩下的才判署名。
func isRelaxedCreditLine(text string, speakers map[string]bool) bool {
	if !hasLabelColon(text) {
		return false
	}
	text = normalizeHanCompat(text)
	if isCreditLineWithSpeakers(text, speakers) {
		return true
	}
	if len(speakers) > 0 {
		if label, _, ok := lyricSplitLabel(text); ok && speakers[label] {
			return false
		}
	}
	return spacedHanCreditLineRe.MatchString(text) || copyrightLabelRe.MatchString(text) ||
		bilingualCreditLabelRe.MatchString(text)
}

// neteaseInstrumentalPlaceholderMarker 是网易云对纯音乐曲目自己给出的固定占位文案(常
// 跟在完整制作人员名单里、同样带着时间戳)——命中即可高置信度判定"这整份不是真歌词",
// 不需要再逐行数 credit 行,比 isCreditLine 的结构化判断更直接、误判空间更小。
const neteaseInstrumentalPlaceholderMarker = "纯音乐"

// isCreditOnlyLRC 判断这份"通过了 isTimedLRC"的歌词是不是只有作词/作曲等 credit 信息、
// 没有真正的歌词正文——网易云有时把整首歌的"歌词"就只填了几行 credit,每行都单独带
// 时间戳(能通过 isTimedLRC 那条"过半行数带时间戳"的检测),但去掉 credit 行之后剩不下
// 几行真正在唱的词。去掉时间戳和 credit 行之后,剩余非空行少于 3 行就判定为"只有
// credit,没有正文"。署名行按 isCreditTableLine 认;英文职务行(latinCreditLabelRe)在已有
// creditTableAnchorLines 行别的署名时也算。见 09 章决策 442。
func isCreditOnlyLRC(lrc string) bool {
	// 按行判占位文案(除了署名行只剩「纯音乐」占位),不在整份文本里找这三个字:真歌词的某一句、或者
	// `[al:…纯音乐…]` 这种元数据行里出现它们,整份候选就会被判废。
	if isInstrumentalPlaceholderLyric(lrc) {
		return true
	}
	// 演唱者标签行不算 credit(见 lyricspeaker.go):一首每句都带「男：/女：」
	// 行内前缀的对唱歌,逐行看每一行都命中结构正则,不豁免就会被整份判废。
	speakers := lyricSpeakerLabels(lrc)
	credit, latin, nonCredit := 0, 0, 0
	for _, l := range splitLyricLines(lrc) {
		text := strings.TrimSpace(replaceLRCTimestamps(l, ""))
		// 元信息标签行(`[ti:]` `[offset:0]`)也不算正文:源常把它们留在正文开头。见 09 章决策 206。
		switch {
		case text == "" || lrcMetaTagPrefixRe.MatchString(text):
		case isCreditTableLine(text, speakers):
			credit++
		case latinCreditLabelRe.MatchString(text):
			latin++
		default:
			nonCredit++
		}
	}
	if credit < creditTableAnchorLines {
		nonCredit += latin
	}
	return nonCredit < 3
}

// lyricsAreCreditsOnly:这份歌词其实是一张职员表(或纯音乐占位),不是一首很短的歌。isCreditOnlyLRC 对「两行真歌词、
// 一行署名都没有」也判 true(它只管打分时整份拒收);重评决定护不护着当前这份时用这个,另要署名行至少有一行、且不少于
// 剩下的行。见 09 章决策 209。
func lyricsAreCreditsOnly(lrc string) bool {
	if isInstrumentalPlaceholderLyric(lrc) {
		return true
	}
	if !isCreditOnlyLRC(lrc) {
		return false
	}
	speakers := lyricSpeakerLabels(lrc)
	credit, other := 0, 0
	for _, l := range splitLyricLines(lrc) {
		text := strings.TrimSpace(replaceLRCTimestamps(l, ""))
		if text == "" || lrcMetaTagPrefixRe.MatchString(text) {
			continue
		}
		if isCreditTableLine(text, speakers) || latinCreditLabelRe.MatchString(text) {
			credit++
		} else {
			other++
		}
	}
	return credit > 0 && credit >= other
}

// lastLRCTimestampSecs 取 LRC 里最后一个"真的带歌词正文"的 [mm:ss.xx] 时间戳、换算成
// 秒——不能简单取整份文本里最后一个时间戳:有些 LRC 会在真正唱完之后再补一行空白时间戳
// 单独标记"这首歌到这里才算完"(常见于给尾奏占位),这种行没有对应的歌词正文,选它当
// "最后一句歌词的时间"纯属巧合对上时长,不能算数(有候选正是靠着
// 这样一行空白尾行,巧合命中时长评分的最高档,反而反超了末尾真的有歌词、但差了几个百分
// 点的候选)。逐行从后往前找,跳过"去掉时间戳后剩余文本为空"的行。frac 部分可能是两位
// (百分之几秒)或三位(毫秒),按其实际代表的小数位数换算,不假设固定是哪一种。
//
// v15起**尾部署名行同样跳过**(宽松版 isRelaxedCreditLine,跟 lyricConsensusBody 等正文口径
// 同一条判据):网易云习惯在真正的末句之后再补一行「监制：xxx」之类的
// 职员表,时间戳往往是末句 +20s 这种人工凑出来的数(陈奕迅《K歌之王》案:末句 [03:19.53],
// 署名行 [03:39.53],曲长 222.35s——署名行把 duration 项从 217 抬到 289,+72 分凭空多出来)。
// 它跟上面那种空白占位尾行是同一形态——"没有对应歌词正文的时间戳",只是行里有字;
// simevaltimeline_test.go 头注早就记着《Purple Rain》「[08:36.866] 人声 : Prince」同款。
// 正文共识(lyricConsensusBody)剔署名行、时长端点不剔,两处口径本就该一致。演唱者标签
// (男：/女：)不算署名,理由见 lyricspeaker.go。
//
// 源塞进正文的声明行(「版权所有翻版必究」「未经权利人授权不得使用」,isBodyNoticeLine)同样跳过:它们常挂在末句之后
// 几秒,跟上面的署名行是同一形态。见 09 章决策 353。
//
// 段落标记行(「[Outro]」「(Instrumental)」「【间奏】」)和只有符号的行(「♪」「…」)同样跳过(isLyricMarkerLine):
// 也是没有歌词正文的时间戳,却能把一份早早唱完的歌词撑进「时长吻合」,批内别的候选随之丢掉印证和共识分。
// 见 09 章决策 198。
//
// 取的是**所有**够格行里**所有**时间戳的最大值,不是最后一行的最后一个:网易云有「一行挂多个时间戳」的
// 压缩 LRC(重复的副歌只写一次),行内时间戳还可能是倒序的(`[02:40.82][01:15.68]`),最后一个物理行
// 也不一定是最晚唱的那句。只看最后一行会把曲末算早几十秒,时长项白吃一大截。
func lastLRCTimestampSecs(lrc string) (float64, bool) {
	speakers := lyricSpeakerLabels(lrc)
	best, found := 0.0, false
	for _, line := range strings.Split(lrc, "\n") {
		matches := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		if len(matches) == 0 {
			continue
		}
		text := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if text == "" || isRelaxedCreditLine(text, speakers) || isLyricMarkerLine(text) || isBodyNoticeLine(text) {
			continue
		}
		for _, m := range matches {
			mm, _ := strconv.Atoi(m[1])
			ss, _ := strconv.Atoi(m[2])
			frac, _ := strconv.Atoi(m[3])
			secs := float64(mm*60+ss) + float64(frac)/math.Pow(10, float64(len(m[3])))
			if !found || secs > best {
				best, found = secs, true
			}
		}
	}
	return best, found
}

// lyricCandidate 是某个歌词源解析出的一份候选结果,连同来源标记。
type lyricCandidate struct {
	source        string // "netease" | "qq" | "kugou" | "lrclib" | "amll" | "lyricfind" | "kuwo" | "migu"
	lyrics        string
	wordTimingYRC string // 该候选归一化成 YRCParser 语法后的逐字数据,没有则空串(netease/qq/kugou 都可能有,lrclib 恒无)
	hasWordTiming bool   // = wordTimingYRC != "",构造候选时直接算好,见 enrich.go
	// timelineRemap:行级时间轴被重挂到逐字轴上时留下的"旧毫秒→新毫秒"映射(见
	// lyricstimeline.go)。译文/罗马音的时间戳是照原文 LRC 抄的,附着到冠军上时要用
	// 这份映射一起搬过去,否则相对正文错位。没重挂过就是 nil。
	timelineRemap map[int]int
	// parenBG / parenBGStamps:从括号里拆出来的背景人声轨与拆过的行的时间戳(见 bgparen.go)。parenBG 在合并轮从打好分的
	// 结果还原时也带上已有的背景人声,拆分据此跳过。
	parenBG       string
	parenBGStamps map[int]bool
	// hasUsableTranslation/hasUsableRomanization:这份候选自带**可用的**增值内容(社区
	// 译文语言与目标语言一致且时间轴/覆盖率过闸、罗马音配日文形态歌词)。在候选构造时由
	// usableValueAdd 算好(那里能拿到 features 里的目标语言),打分函数保持纯函数。v3 起
	// 参与打分(译文+50/罗马音+30):同质候选间带可用增值内容者优先——这不是来源先验
	// (那个被消融实验删掉了),是关于这份候选本身的内容事实。
	hasUsableTranslation  bool
	hasUsableRomanization bool
	// sourceReportedDurationSecs:源自己声明的这首歌时长(秒),0=该源没给。
	// 透传(qq interval/kugou duration/lrclib duration/netease duration);
	// **参与打分**——它是"源报版本同一性"的干净信号(不被长尾奏带偏),消融评测的结论见
	// sourceDurationMismatchPenalty 的注释。
	sourceReportedDurationSecs float64
	// isrc:源报的这条录音的 ISRC,没有时为空。只透传,不参与打分,见 isrcretry.go。
	isrc string
	// sourceURL:这份歌词在源网站上的页面,没有时为空。只透传,不参与打分;megalobiz、amll、unison 和自定义歌词来源给。
	sourceURL string
	// canonicalArtist:对方曲库里这位歌手的规范写法,没有时为空。只透传,不参与打分;只有自定义歌词来源给,怎么用见
	// candidateCanonicalArtist。
	canonicalArtist string
	// refetch:这份歌词是哪个自定义来源的哪一条取回来的,没有时是零值。只透传,不参与打分。
	refetch lyricsRefetchRecord
	// credit:这份歌词要跟着显示的出处(lyricsCreditRecord),没有时是零值。只透传,不参与打分。
	credit lyricsCreditRecord
	// lowConfidence:源自己标的可信度是低,见 applyLowConfidenceYield。
	lowConfidence bool
	// title/artist/album/cover 是这个源实际匹配到的歌名/歌手/专辑/封面,给"搜索候选歌词"
	// 弹窗展示("这个候选到底对应哪首歌/哪个版本")。不同源可能匹配到同一首歌的不同版本
	// (不同专辑/live/合集),各自如实展示,不做跨源统一。
	//
	// title **参与打分**:只用来判"版本限定词对不对得上"(见
	// versionTagsMismatch)。scoreLyricCandidate 的其余信号(时长吻合度/有无逐字/来源/
	// 行数)对"同一首歌的两个不同录音"几乎无区分力——同一首歌的 demo/original
	// version/live 版时长接近、歌词字面还一样,若不看标题,自报标题明明写着
	// "(Original Version)" 的候选也能压过标题完全吻合的候选(如 Michael Jackson
	// 的 "Blue Gangsta" 被匹配成酷狗的 "Blue Gangsta (Original Version)",播放时展示的
	// 第一句就是 "Michael Jackson - Blue Gangsta(Original Version)",时间轴也是原始版
	// 那一套)。
	title, artist, album, cover string
	// language:这个候选自己源上报的语种,目前只解决"这是不是粤语"这一个问题——
	// songLanguageCantonese("yue")/songLanguageMandarin("cmn")之一,源没给或给了
	// 无法识别的值一律留空。跟 sourceReportedDurationSecs 同一个模式:纯透传、由
	// 各源的解析代码在构造候选时算好(QQ 用 fcg_play_single_song.fcg 的 language
	// 数字字段,酷狗用 api/v3/search/song 的 trans_param.language 字符串字段),
	// netease/lrclib/amll/lyricfind 都没有这个信号,恒为空。
	// (v15)之前不参与打分、只作为 enrichEntry.SongLanguage 的来源给粤拼罗马音
	// 生成用;v15 起经 applyLanguageVersionVerdicts 折算成下面两个批级判决参与打分。
	language string
	// languageVersionMismatch / languageVersionAgrees:**批级**语种版本判决,由
	// applyLanguageVersionVerdicts 在整批候选上统一算好写进来(跟 hasWordTiming 一样是
	// 构造期算好的事实,打分函数保持纯函数;直接构造 lyricCandidate 的老调用点/测试两个都是
	// false,行为跟 v14 逐字节一致)。语义见 inferLocalLanguageVersion:
	//   - mismatch:本地曲目的语种版本能推断出来、这条候选自己也声明了语种、两者不同——
	//     「国语版歌词配粤语音轨」这一类,吃 versionTags 同档的 -600,且**不走**
	//     sameRecordingDespiteVersionTags 豁免(两版同伴奏、时长常逐位相同,时长证明不了同一录音);
	//   - agrees:两者相同——候选标题/专辑里的「(粤语)」「(国语)」这类语种标签只是平台在
	//     消歧,不是另一个版本,版本限定词比对与标题吻合梯度都把它当不存在。
	// 两者都 false = 至少一边不知道语种,退回 v14 的纯标签比对(保守:该罚的照罚)。
	languageVersionMismatch bool
	languageVersionAgrees   bool
	// verifiedTitleVersionAgrees:**批级**,候选的版本限定词跟 Apple 原产地商店坐实的正式歌名一致(applyVerifiedTitleVersion)。
	verifiedTitleVersionAgrees bool
	// plainTextOnly:加,见 lrclibResult.plainOnly 头注——true 时 lyrics 装的是
	// **没有时间戳**的纯文本,不是能拿 isTimedLRC 正常判定的东西。scoreLyricCandidateDetailed
	// 看到这个标记会跳过"不是带时间戳的歌词就判废"那条通用闸,改判一个专门写明"仅纯文本"
	// 的理由——但分数依旧钉死在 -1,不会被 pickLyricCandidate/自动路径当成可用候选。
	plainTextOnly bool
	// machineGenerated:正文是机器生成的(lyricMachineGenerated,或源从原件里认出的 lyricSourceResult.machineGenerated)。
	// 没有别家正文互证、也没有人工词作证(machineWitness)时打分判 scoreRejectMachineGenerated。
	machineGenerated bool
	// machineWitness:替这份机器转写作证的那份人工词是谁(vouchMachineTranscripts 批级算好,或 LRCLIB 同名词核对过的那一条),
	// 没有时为空。有它就不判 scoreRejectMachineGenerated;不加分。
	machineWitness string
	// machineUnvouched:没有任何印证、按 releaseUnvouchedTranscripts 的条件放行的机器转写。别的打分项一项都没扣时不判
	// scoreRejectMachineGenerated,分数压到 lyricScoreFloor。
	machineUnvouched bool
	// saidNoVocals:这份是机器转写,而那一轮有源说这首没有人声(markSaidNoVocals)。不许有人工词替它作证。
	saidNoVocals bool
	// ownPlain:这个源另有一份本录音的纯文本(lyricSourceResult.ownPlain)。不参与打分。
	ownPlain recordingPlainText
	// identityFromLocalClient:这条候选的**身份**(是哪首歌)由播放器客户端自己的本地数据
	// 给定,不是拿歌名去搜索猜出来的。这几条路径置位,各自给的东西不同:
	//   - kugou / applemusic:歌词正文就在本地(KRC / TTML),零网络;applemusic 另有一条:Music.app 报的目录 id
	//     (校验过的)直取的那一条,正文联网取;
	//   - qq / netease / soda:本地只给权威曲目 id(songmid / songID / track id),正文照旧
	//     联网取 —— 但"是哪首歌"这一步已经不经搜索、没有挑错版本的余地;
	//   - lyricfind:Kaset 报的 videoId(或它待播队列里给这首配的音轨版本),直接取那一版的歌词页
	//     (ytmusicVideoLyric)。
	// 唯一的用途是同源加权的准入(见 scoreLyricCandidateDetailed 里那一段):v21 起
	// "跟当前播放器同源"不再单独成立,必须同时是本地给定身份的那一份。
	//
	// 各源的进程内结果缓存(kugouCache / qqURLCache / sodaCache …)按
	// (artist,title,album) 存,标记**跟着首次解析那一次**:先用别的播放器听过、走网络存了
	// 缓存,之后改用同源播放器听同一首,这一轮会漏标记、少拿 250 分。方向是保守的
	// (漏加,不会多加),且条目过期(lyricResultCacheTTL)或引擎重启后会重新走本地,故不为它再加一层旁路。
	identityFromLocalClient bool
	// onDevice:正文读自本机(lyricSourceResult.onDevice,或本机类源交的)。不参与打分,选中后写进 enrichEntry.LyricsOrigin。
	onDevice bool
	// inheritedAlbumPoints / inheritedTitlePoints:正文互证的伙伴补给它的这两项(条件见 inheritIdentityTerms,
	// 批级算好)。打分时这两项取自己的和继承的里较大的那个。
	inheritedAlbumPoints int
	inheritedTitlePoints int
	// outroOnlyShort:末句比曲长早一大截,但别家只在它末句之后多写了尾声(markOutroOnlyShort 批级算好)。不扣 durationOff,
	// 共识分照领。
	outroOnlyShort bool
	// lineWordsRef:这一批候选每行正文的词数中位(applyLineScoreReference 批级算好),行数项拿正文词数除以它折成行数。
	// 没算过(0)时行数项按实际行数。
	lineWordsRef float64
}

// songLanguageCantonese/songLanguageMandarin:lyricCandidate.language 与
// enrichEntry.SongLanguage 共用的取值,只覆盖"是不是粤语"这一个问题,不是通用语种
// 字段(通用语种判断是 Romanizer.LyricScript 已经在管的事)。
const (
	songLanguageCantonese = "yue"
	songLanguageMandarin  = "cmn"
)

// lyricEndingCorroborationToleranceSecs 是判定"多个独立源的歌词末尾时间戳互相印证"的
// 容差。真正同一份内容的末尾时间戳跨源转写通常只差 1~2s,内容被串了的候选往往差出
// 一个数量级(十几秒以上),5s 足够宽容跨源转写的细微差异,又足够严格不会让内容对不上
// 的候选蒙混过关。
const lyricEndingCorroborationToleranceSecs = 5.0

// durationFitTolerance:歌词末句时间戳跟曲目时长差多少以内算"吻合"。
//
// 卡得比较紧:内容被污染/串错版本的候选,跟真实但前奏/尾奏较长的正确候选,时长偏差有时
// 只差几个百分点——阈值定太松会放过污染候选,定太紧会错杀真实但尾奏长的候选。
const durationFitTolerance = 0.25

// sourceReportsAnotherRecording:源自报的曲长跟本地差出 sourceDurationMismatchTolerance —— 这份候选挂在另一次录音上。
// 打分的 scoreTermSourceDurationOff 和 corroboratedEndings 的「有没有候选吻合」共用它。任一方不知道时长时为 false:
// 没有证据不等于反面证据。
func sourceReportsAnotherRecording(sourceSecs, durationSecs float64) bool {
	if durationSecs <= 0 || sourceSecs <= 0 {
		return false
	}
	return math.Abs(sourceSecs-durationSecs)/math.Max(sourceSecs, durationSecs) > sourceDurationMismatchTolerance
}

// durationFits 是"这份歌词的长度跟这首歌对得上吗"的**唯一**判据。
//
// corroboratedEndings 和 scoreLyricCandidateDetailed 必须共用它:前者靠"有没有任何一条
// 候选吻合"决定要不要发印证豁免,后者靠它决定走哪一档。两边一旦各写一份、日后漂移,就会
// 出现"因为有人吻合所以不发豁免、但那个人自己又没走吻合档"这种两头落空。
func durationFits(lastSecs, durationSecs float64) bool {
	if durationSecs <= 0 {
		return false
	}
	// 歌词末尾**超过**曲目时长,是标错而不是"吻合得好":那几句在实际播放中根本到不了。
	// 留 lyricOvershootToleranceSecs 秒容差给收尾渐弱/取整这类正常误差。
	if lastSecs > durationSecs+lyricOvershootToleranceSecs {
		return false
	}
	return math.Abs(lastSecs-durationSecs)/durationSecs <= durationFitTolerance
}

// corroboratedEndings 返回"末尾时间戳被至少一个别的源印证"的来源集合。多个互相独立的
// 歌词源末尾落在几乎同一个时间点,是"这些内容描述的是同一份真实歌词"的强证据——比单纯
// "跟完整曲目时长差多少"更可靠:有些歌曲本身带很长的纯音乐尾奏,没有任何源把它转写进
// 歌词也完全正常,若只按时长差距判断会被误杀;而内容确实被串到别的曲目/版本的候选,
// 不会凑巧跟别的源落在同一个时间点上。
//
// 但"互相独立"这个前提是有条件的,实测抓到它翻车:
// "Valentina (feat. Rick Ross) [Bonus]"(237s)——QQ 和酷狗都抓到了**普通版**(都停在
// 2:23),于是互相"印证"成功、各拿 +100 豁免掉时长惩罚,而真正抓到 bonus 版、末句 3:46
// 几乎正好压着曲长的 LRCLIB 反倒分数低一截,冠军判给了 QQ。根子在于:各源拿的是同一个
// 搜索词,搜歪的时候会被**一起**带到同一个错版本上,这时候"两个源一致"根本不是独立证据。
//
// 判别办法:真·长尾奏的歌,**所有**源都会提前结束(没人转写那段纯音乐);而抓错版本的
// 局面里,总有某个源的末句是跟得上曲长的 —— 它的存在直接证伪了"这首歌的歌词本来就早
// 早结束"。所以只要**batch 里有任何一条候选的时长是吻合的**,就不再给任何人发豁免:
// 那条吻合的候选本身走 ratio<=durationFitTolerance 那一档,不需要豁免;剩下那些差一大截
// 的,该扣就扣。
//
// 源自报曲长跟本地差出 sourceDurationMismatchTolerance 的候选不算「吻合」:它自己说了挂在另一次录音上,
// 末句贴近本地曲长只是巧合,证伪不了「这一版的歌词本来就早早结束」。不排除它的话,一份别的录音就能
// 让一整批长尾奏的正确候选全吃 durationOff,自己反而胜出。见 09 章决策 367。
//
// 不算一整家的来源(wholeSource)不进这一步:它的末句印证不了别人、证伪不了别人,也没有人印证它。
func corroboratedEndings(reg *lyricProviderRegistry, candidates []lyricCandidate, durationSecs float64) map[string]bool {
	type ending struct {
		source           string
		secs             float64
		anotherRecording bool
	}
	var endings []ending
	for _, c := range candidates {
		if !reg.wholeSource(c.source) {
			continue
		}
		if secs, ok := lastLRCTimestampSecs(c.lyrics); ok {
			endings = append(endings, ending{c.source, secs, sourceReportsAnotherRecording(c.sourceReportedDurationSecs, durationSecs)})
		}
	}
	if durationSecs > 0 {
		for _, e := range endings {
			if durationFits(e.secs, durationSecs) && !e.anotherRecording {
				return map[string]bool{}
			}
		}
	}
	corroborated := map[string]bool{}
	for i := range endings {
		for j := range endings {
			if i == j || endings[i].source == endings[j].source {
				continue
			}
			if math.Abs(endings[i].secs-endings[j].secs) <= lyricEndingCorroborationToleranceSecs {
				corroborated[endings[i].source] = true
			}
		}
	}
	return corroborated
}

// sourceDurationFits:候选自报曲长跟本地曲长是不是"同一次录音"能接受的差距——口径与打分层的
// sourceDurationOff 完全一致(偏差 >12% 就是另一次录音,分母取较大者),任一边不知道时长时不下结论
// (返回 true)。
//
// 提出来给**检索层挑选**用:酷狗(kugouOriginalGate)、汽水、酷我、Deezer、Apple Music 和各家本机曲库拿它当闸,对不上的
// 不收(09 章决策 441、446、448);QQ 的挑选(qqPickCandidate*)拿它当第一排序键,挑中的那条对不上时 qqProvider.Resolve
// 不交词、身份照旧(qqLyricDurationFits,09 章决策 451)。打分层既然已经把 >12% 判成另一次录音,检索层还把这样的候选挑回来,到打分层吃 sourceDurationOff −400,
// 有逐字、互证时照样当冠军。
func sourceDurationFits(localSecs, sourceSecs float64) bool {
	if localSecs <= 0 || sourceSecs <= 0 {
		return true
	}
	larger := math.Max(localSecs, sourceSecs)
	return math.Abs(localSecs-sourceSecs)/larger <= sourceDurationMismatchTolerance
}

// durationsWithin:两边时长都已知,且差值占较长那个的比例在 tol 以内。跟 sourceDurationFits 不同,哪边未知都不算。
func durationsWithin(a, b, tol float64) bool {
	if a <= 0 || b <= 0 {
		return false
	}
	return math.Abs(a-b)/math.Max(a, b) <= tol
}

// lyricOvershootToleranceSecs:歌词末尾时间戳允许比曲目时长多出多少秒仍算"没超"。
// 收尾渐弱、时长取整这类正常误差通常在两三秒内,5 秒足够宽松;再多就是标错了。
const lyricOvershootToleranceSecs = 5.0

// lyricsScoringVersion 是下面这套打分规则的主版本号,lyricsScoringRevision 是两个正式版之间的开发修订号,
// 合起来显示成「v29.1」(lyricsScoringStamp)。
//
// **改动 scoreLyricCandidate 的任何一档权重/判定:上一个正式版(最近的 vX.Y.Z tag)之后主版本号还没动过的,
// 开发版只把修订号 +1;发正式版时主版本号比上一个正式版大 1、修订号归零。** 修订号让本机缓存按新规则重选,
// 用户手上只会出现整数版本。缓存是"解析一次永久保留",每条记着自己是按哪一版规则选出来的
// (enrichEntry.LyricsScoringVersion / LyricsScoringRevision);版本落后的条目会在这首歌下次被播放时后台重搜一轮、
// 按新规则重选(见 needsLyricsRescore)。发版时主版本号没比上一个正式版大的后果不是报错而是静默失效:新规则只对
// 以后从没听过的歌生效,已经听过的那批永远停在旧选择上。见 09 章决策 207、219。
//
// 当前维度、权重与每一版改动的真实案例/全库回放证据,记在
// docs/features/09-lyrics-resolution.md 的打分维度表与「设计决策与已知坑」决策日志
// (按版本号可查,如决策 31/33/36/43/44/49/50/58/64/69/82)——这里不重复。
const lyricsScoringVersion = 35

const lyricsScoringRevision = 1

// lyricsScoringStamp 是一条歌词按哪一版打分规则选出来的:主版本号 + 开发修订号。存成两个整数、按这两段比大小,
// 不存小数:小数比大小时 29.10 会排在 29.9 前面。
type lyricsScoringStamp struct{ version, revision int }

var currentLyricsScoring = lyricsScoringStamp{lyricsScoringVersion, lyricsScoringRevision}

// before:s 比 o 早。
func (s lyricsScoringStamp) before(o lyricsScoringStamp) bool {
	return s.version < o.version || s.version == o.version && s.revision < o.revision
}

// String:「29」或「29.1」,给日志看。
func (s lyricsScoringStamp) String() string {
	if s.revision == 0 {
		return strconv.Itoa(s.version)
	}
	return strconv.Itoa(s.version) + "." + strconv.Itoa(s.revision)
}

// lyricsScoring:这条歌词是按哪一版打分规则选出来的。
func (e enrichEntry) lyricsScoring() lyricsScoringStamp {
	return lyricsScoringStamp{e.LyricsScoringVersion, e.LyricsScoringRevision}
}

// stampLyricsScoring:记成按当前打分规则选的。
func (e *enrichEntry) stampLyricsScoring() {
	e.LyricsScoringVersion, e.LyricsScoringRevision = lyricsScoringVersion, lyricsScoringRevision
}

// lyricsRescoreScoring:LyricsRescoreCount 那几次重选尝试是针对哪一版打分规则做的。
func (e enrichEntry) lyricsRescoreScoring() lyricsScoringStamp {
	return lyricsScoringStamp{e.LyricsRescoreVersion, e.LyricsRescoreRevision}
}

// stampLyricsRescore:重选尝试改记到当前打分规则名下。
func (e *enrichEntry) stampLyricsRescore() {
	e.LyricsRescoreVersion, e.LyricsRescoreRevision = lyricsScoringVersion, lyricsScoringRevision
}

// scoreTerm 是打分里的一项。只带**机器可读的类型**和分值,文案交给界面本地化 ——
// App 有中英两套界面,从这里吐中文字符串会让英文用户看到一串中文。
//
// 加它是为了让"搜索候选歌词"弹窗能把分数摊开给人看:一个 742 或者一个 -1 单独摆着,
// 没人知道它是怎么来的、更不知道 -1 到底是"被排除了"还是"分数很低"。
type scoreTerm struct {
	Kind   string `json:"kind"`
	Points int    `json:"points"`
}

// 加分项。
const (
	scoreTermDuration     = "duration"     // 末尾时间戳跟曲长吻合的程度
	scoreTermCorroborated = "corroborated" // 时长对不上,但别的源印证了同一个结束点
	scoreTermWordTiming   = "wordTiming"   // 带逐字时间轴
	scoreTermNativeSource = "nativeSource" // 跟当前播放器同源
	scoreTermSource       = "source"       // 来源本身的可靠度
	scoreTermLines        = "lines"        // 行数(封顶 200)
	scoreTermVersionTags  = "versionTags"  // 版本限定词对不上,重扣
	scoreTermDurationOff  = "durationOff"  // 时长明显对不上,重扣
	// v3 新增:
	scoreTermDurationOvershoot = "durationOvershoot" // 歌词末句超过曲长 5s(物理矛盾),重扣
	scoreTermAlbum             = "album"             // 候选自报专辑与本地专辑的亲和(只加不减)
	scoreTermTitleMatch        = "titleMatch"        // 标题吻合梯度(精确/仅括号差/双语)
	scoreTermConsensus         = "consensus"         // 跨源正文共识(与其它源的歌词内容互证)
	scoreTermTranslation       = "translation"       // 自带可用的目标语言译文
	scoreTermRoma              = "romanization"      // 日文形态歌词自带罗马音
	// v4 新增:
	scoreTermSourceDurationOff = "sourceDurationOff" // 源自报曲长与本地明显不符 = 另一次录音
	// v5 新增:
	scoreTermWordTimingOverride = "wordTimingOverride" // 标题吻合度更高的候选存在时,撤销逐字加分
	// v7 新增:
	scoreTermLiveAlbumConflict = "liveAlbumConflict" // 本地和候选是两场不同命名的演出(现场专辑身份词矛盾),重扣
	// v23 新增:
	scoreTermTimelineOffset = "timelineOffset" // 时间轴相对时长对得上的几家整体平移,挂在另一个母带上,重扣(lyrictimelineoffset.go)
	// v24 新增:
	scoreTermTimelineIntrusion = "timelineIntrusion" // 时长对得上的几家都空着的间奏里多出一段复制来的歌词,重扣(lyrictimelineintrusion.go)
	// v30.1 新增:
	scoreTermSourceDurationNearMiss = "sourceDurationNearMiss" // 别的源报出了本地曲长时,自报曲长差 5% 以上,重扣(sourcedurationanchor.go)
	// v32.1 新增:
	scoreTermGarbledText = "garbledText" // 正文有还原不了的乱码、别家有干净的,重扣(lyricmojibake.go)
	// v32.3 新增:
	scoreTermNativeSourceYield = "nativeSourceYield" // 同源那份只有逐行、别家有对得上的逐字版,撤销同源加分(lyricnativewordyield.go)
	// 只给自己标了可信度低的候选(unison),不改别的候选的分,不换版本号:
	scoreTermLowConfidence = "lowConfidence" // 源标的可信度低,让到别家后面(lyriclowconfidence.go)
	// 只给导入库里的那份(importstore.go),不改别的候选的分,不换版本号:
	scoreTermImported = "imported" // 用户导入的歌词
	// 只给没有任何印证也放行的机器转写(machineUnvouched),把它压到底分,不改别的候选的分,不换版本号:
	scoreTermMachineUnvouched = "machineUnvouched"
)

// lyricScoreTermKinds 是**会出现在 score_terms 里**的全部 kind。存在的唯一理由是给
// scoretermlabel_test.go 那个「Swift 侧必须有中文译名」的守卫测试当清单用 ——
// 跟 lyricsDecisionPaths 是同一个路子、同一个教训:加 manual-rematch 时
// Go 这边新写了一条 path、忘了补 Swift 译名,界面上直接印了个英文串给用户看;
// 加 sourceDurationOff 时**照样又漏了一次**(那边 default 是 `return kind`),
// 所以这一类也得钉死。新增打分项时把常量加进这个清单,忘了补译名就直接红。
func lyricScoreTermKinds() []string {
	return []string{
		scoreTermDuration, scoreTermCorroborated, scoreTermWordTiming,
		scoreTermNativeSource, scoreTermLines, scoreTermVersionTags,
		scoreTermDurationOff, scoreTermDurationOvershoot, scoreTermAlbum,
		scoreTermTitleMatch, scoreTermConsensus, scoreTermTranslation,
		scoreTermRoma, scoreTermSourceDurationOff, scoreTermWordTimingOverride,
		scoreTermLiveAlbumConflict, scoreTermTimelineOffset, scoreTermTimelineIntrusion,
		scoreTermSourceDurationNearMiss, scoreTermGarbledText, scoreTermImported, scoreTermNativeSourceYield,
		scoreTermLowConfidence, scoreTermMachineUnvouched,
	}
}

// wordTimingPoints:带逐字时间轴加多少分,跟"一档时长差距"同量级,让带逐字时间轴的候选能逆转。
// translationPoints:自带可用译文加多少分。当前歌词在这一轮的分(currentLyricsRoundScore)按这两个数补算,改分值不用另改那边。
const (
	wordTimingPoints  = 400
	translationPoints = 50
)

// durationMismatchPenalty:时长明显对不上时扣多少。
//
// 别判 -1(一票否决):被一票否决的候选里 83%(5/6)
// 内容其实跟多数派完全一致 —— 它们是对的词,只是尾奏长、或者版本时长标注有出入。同一批
// 样本里还有 4 首歌是「有候选但全被判 -1」,最后一条歌词都没有。
//
// 重扣的语义是「比没有强,但比任何时长对得上的都差」:500 分足以让它输给任何一条
// 正常候选(时长吻合那一项本身就值 100~300,再加逐字/行数),但在它是唯一一条、或者它就是
// 共识内容时仍能胜出。
//
// 代价说清楚:真正串错版本的候选(这道闸门当初就是为它设的)现在会在「只有它一条」时被
// 选中,也就是「宁可显示错的,不要没有」。数据支持这个取舍 —— 误杀是 5:1,但它确实是个取舍。
const durationMismatchPenalty = 500

// sourceDurationMismatchPenalty / sourceDurationMismatchTolerance:候选**自报的曲目时长**
// 跟本地明显对不上时扣多少。
//
// 跟上面那一项量的**不是同一样东西**,别混为一谈:
//   - durationMismatchPenalty 量的是「LRC 末句时间戳 vs 曲长」,是个**代理**指标,被前奏/
//     尾奏系统性带偏(尾奏越长,越是完整正确的歌词越"不吻合");
//   - 这一项量的是两个**曲目时长**的直接比对,回答的是「这份歌词挂在哪一次录音上」。
//
// 落地依据:代理指标(LRC 末句时间戳)会被前奏/尾奏系统性带偏——本地是 414.32s 的
// 俱乐部混音,错误候选自报 **344s**(偏 17%,元数据已写明是另一次录音),但它的 LRC 末句
// 落在 25% 容差内反而拿到 +147;真正对版的候选末句偏 26.4%,刚好越线吃 -500。错的那份
// 在时长项上赢了对的那份,纯粹因为代理
// 在带长尾奏的混音/加长版上就是噪声,而直接测量一直躺在同一条决策记录里没人用
// (sourceReportedDurationSecs 自就在透传,注释写着"先攒评测数据")。
//
// **只扣分、不加分**,这是消融实验选出来的:对 202 条真实缓存条目里 34 条可评样本
// (有 ≥2 个候选 + 至少一个源自报了时长)跑参数网格 ——
//
//	只扣 -400 @>12% → 冠军变化 **1** 处;只扣 -400 @>15%/>20% → 0 处;
//	只加 +300 @<=2% → 2 处;加分+扣分 → 2 处。
//
// 唯一那处变化是同专辑的「Earth Song」(本地 475.55s 的 Hani's Club Experience 混音),
// 老冠军是 405s 的正常版、新冠军是对版专辑那条 475s 的混音版 —— **改对了**,是同一个 bug
// 的兄弟案例。加分档多出来的那处(Morphine)则是中性偏坏:专辑名逐字对上的那条候选
// 只因为没自报时长就被有自报时长的 qq/kugou 挤掉,还可能连带丢掉译文。所以不加分。
//
// 阈值 12% 复用 enrich.go:wrongDuration 那条既有口径(「差超 12% 就当作给另一个版本选的」),
// 分母同样取两者中较大的那个,不新造一个数。
//
// 用陈奕迅《活着多好 (Live)》案复查过一遍"收窄阈值是不是就安全了"——
// 结论是**收窄阈值不是变安全,是变更危险**。诊断脚本(反事实回放全部 3198 条真实
// 缓存条目、其中 2261 条带 duration_secs)对比几档"只加分"方案的冠军改变数:
//
//	<=2% +300(那次原方案,当时 34 个可评样本只测出 2 处):现在的库上是 70 处
//	<=0.5% +300:141 处;<=0.5% +80:77 处;<=0.1% +80:318 处;<=0.02% +80:358 处
//
// 阈值越紧、翻盘越多,不是越少——原因是阈值一放宽,同一轮里往往好几个候选都够得着,
// 加分对排序不构成额外区分度;阈值一收紧,反而变成"这一轮里唯一凑巧报出一个逼近值的
// 候选"独得一份加分,基本等于按运气抽奖决定冠军。也就是说这条"只扣不加"的设计决策
// 不是当年样本量太小侥幸躲过的问题,收窄阈值这个方向本身就是死路,不用再试第二次。
const (
	sourceDurationMismatchPenalty   = 400
	sourceDurationMismatchTolerance = 0.12
)

// 直接判定为"不可用"(分数 -1)的原因。这几种不是"分低",是压根不能用。
const (
	scoreRejectNotTimed        = "rejectNotTimed"        // 不是带时间戳的逐行歌词
	scoreRejectWrongLanguage   = "rejectWrongLanguage"   // 语言明显对不上
	scoreRejectCreditOnly      = "rejectCreditOnly"      // 整份只有署名行,没有正文
	scoreRejectNoLastTimestamp = "rejectNoLastTimestamp" // 提不出最后一个时间戳
	// 不再产生:时长不符改成重扣(scoreTermDurationOff),不再一票否决。
	// 常量留着是因为缓存/界面可能还遇得到老数据。
	scoreRejectDurationMismatch = "rejectDurationMismatch"
	// scoreRejectPlainTextOnly:加——跟 scoreRejectNotTimed 是**同一类症状
	// (没有时间戳)、不同的原因**:那个是"这份数据本该带时间戳、只是解析失败/源本身残缺",
	// 这个是"这个源明确说了这首歌就只有纯文本,压根不存在带时间戳的版本"(见
	// lyricCandidate.plainTextOnly 头注)。分开一个专门的理由,是为了让"搜索候选歌词"
	// 弹窗能给出不一样的提示文案("仅纯文本,不能同步显示"而不是含糊的"没有时间戳")——
	// 分数依旧是 -1,跟 scoreRejectNotTimed 一样绝不会被自动路径选中。
	scoreRejectPlainTextOnly = "rejectPlainTextOnly"
	// scoreRejectSourceDurationOff:手动搜索按播放器报的时长一个能用的候选都没有,换个时长补搜一轮搜到的
	// (searchcli.go 的 durationOffRound)。可能是另一个版本,也可能是播放器报的时长不准,只给用户手动选,
	// 自动路径不产生它。
	scoreRejectSourceDurationOff = "rejectSourceDurationOff"
	// scoreRejectContinuousMix:加。本地在放的是**连续混音**里的一段
	// (Apple Music「DJ Mix」专辑:曲名后缀「[Mixed]」、专辑名带「(DJ Mix)」),而这条候选
	// 不是 —— 判"不能用"而不是像别的版本不符那样重扣,是因为这一类跟 live/remix 有个
	// 决定性的差别:**不存在**能用的时间轴。
	//
	// live/demo/remix 错配时,候选至少是一份完整覆盖整首歌的词,轴错了还能当静态文字看,
	// 所以既有设计选择"重扣但仍可用"(见打分函数末尾把负分夹到 1 的那段)。连续混音不同:
	// 每条曲目是从整场 set 里剪出来的一段,前后带上下首的过渡,长度跟原版对不上(用户案例
	// 本地 410s、原版词末句 231s,只铺满前 56%),而且**没有任何歌词源存有 mix 版的轴**——
	// 换哪一条候选都是同一份原版词。让它落到"分数 1 照样被选中"就是保证展示错位歌词。
	//
	// 只在**本地是混音版、候选不是**时触发(单向):将来真有源收录了 mix 版,那条候选自己
	// 带同样的标记,两边都认出 continuousMixVersionTag,这道闸对它静默。
	scoreRejectContinuousMix = "rejectContinuousMix"
	// scoreRejectInstrumentalTrack:本地是伴奏版(localIsInstrumentalVersion),这条候选却带着整份歌词。伴奏没有人声,
	// 人声版的词不配,整首按纯音乐处理。见 09 章决策 209。
	scoreRejectInstrumentalTrack = "rejectInstrumentalTrack"
	// scoreRejectMachineGenerated:机器生成的歌词(lyricCandidate.machineGenerated),这一轮又没有别家正文跟它一致。语音识别
	// 转写只在有人声、又有别家同一份词佐证时才信得过;独家的常是纯音乐、伴奏被配上别的歌的词。见 09 章决策 430。
	scoreRejectMachineGenerated = "rejectMachineGenerated"
	// scoreRejectPeersSayNoLyrics:描述符带 YieldsToPeerNoLyrics 的源交的候选,这一轮别家明说这首是纯音乐或没有歌词,它又没有别家
	// 正文互证(applyPeerNoLyricsYield)。见 09 章决策 481。
	scoreRejectPeersSayNoLyrics = "rejectPeersSayNoLyrics"
	// scoreRejectNoPeerConsensus:描述符带 RequiresPeerConsensus 的源交的候选,这一轮没有别家正文跟它一致
	// (applyPeerConsensusRequirement)。见 09 章决策 487。
	scoreRejectNoPeerConsensus = "rejectNoPeerConsensus"
)

// nativeLyricSources 是「**这一刻正在播的那个播放器**自家的歌词源」("qq"/"netease"/
// "kugou"/"applemusic"/"soda")。正在播的播放器没有原生歌词源(Spotify)或者认不出来时是
// 空集,谁都不加分。
//
// 它只是同源加权的**两个条件之一**,v21 起单独成立已经不够了:候选还必须
// identityFromLocalClient(身份由那个播放器自己的本地数据给定)。这里回答的是"哪个源跟
// 当前播放器同源",那里回答的是"这一份是不是真的来自它"——搜出来的同源候选过不了第二关。
//
// 集合形状是历史遗留(单选年代是单个字符串,多选时改成集合),实际最多只有
// 一个成员 —— 一次只可能有一个播放器在放。留着集合形状是为了不动 scoreLyricCandidate
// 和 nativeMissedOut 两处的读法。
//
// **修的真实 bug:输入从「用户勾选了哪些播放器」换成「现在在放的是哪个」。**
// 此前它是 `resolveNativeLyricSources(features().Players)`,也就是**设置里勾了哪些播放器**。
// 加多选时那个函数的注释写着「选了多个播放器时,同源加权理应对它们各自的原生源
// 都生效,不能只挑其中一个」—— 这句话对**别的**按播放器分叉的功能成立,对这一项不成立:
// 它的立论是「时间轴对着同一份音频母版」(见下面 scoreLyricCandidateDetailed 里那段),
// 那是**正在播的那个播放器**的属性,跟"我允许哪些播放器"没有关系。
//
// 多选播放器时的错配形状:六个播放器全勾(apple_music/auto/kugou/netease/qq/spotify),
// nativeLyricSources = {kugou, netease, qq} 会**三个源同时拿 +250**——而实际在用的
// 只是其中一个播放器,按定义只有那一个该给,其余不该给。
// 后果有两层:①「解析决策」面板上「这个源就是你正在用的播放器」对三个源都是假话;
// ② 这一项的**区分力被自己抵消**——三个中文源都 +250,它没法在三者之间区分,只剩
// "系统性地把它们抬到 LRCLIB 这类海外源之上"这一个效果。
//
// 跟 features 同款的包级变量而不是打分函数的参数:打分函数已经有 7 个参数,再加一个
// 会让每个调用点都得关心一件跟它无关的事。 但它现在是**运行期按曲目变的**(换播放器
// 就变),不再是启动时设一次的常量,所以读写都要过下面那把锁;测试里直接赋值仍然可以
// (单 goroutine)。
var (
	nativeLyricSourcesMu sync.RWMutex
	nativeLyricSources   map[string]bool
	// playingPlayerID:正在播的播放器常量(playerForBundleID 的结果),跟 nativeLyricSources 一起设、同一把锁。
	playingPlayerID string
)

// setNativeLyricSourcesForPlayer 按**正在播的** bundle id 设置同源加权的目标。
// 常驻端每首歌进 trackEnrichment 时调一次;search-lyrics 子命令按 -player 参数调一次。
func setNativeLyricSourcesForPlayer(bundleID string) {
	player := playerForBundleID(bundleID)
	src := playerNativeLyricSource(player)
	nativeLyricSourcesMu.Lock()
	defer nativeLyricSourcesMu.Unlock()
	playingPlayerID = player
	want := map[string]bool{}
	if src != "" {
		want[src] = true
	}
	if playsLocalFilesBesidesStreaming(player) {
		// 放本地文件时文件旁的 .lrc、文件标签里的歌词就是它自己的那份(localfilelyrics.go);放流媒体时没有这一份候选,
		// 不影响别的源。没有自家歌词源的播放器(Spotify)同样算。
		for _, s := range lyricProviders().priorityFileNames {
			want[s] = true
		}
	}
	if player == playerSeratoDJ && seratoAppleStream.Load() {
		// Serato 放的是 Apple Music 的音频,Apple Music 的歌词对着同一份母版;加分仍要候选按这首的目录 id 取到
		// (identityFromLocalClient),搜出来的不算。见 02 章决策 310。
		want[playerNativeLyricSource(playerAppleMusic)] = true
	}
	if len(want) == 0 {
		nativeLyricSources = nil
		return
	}
	if maps.Equal(nativeLyricSources, want) {
		return // 没变,不重建 map
	}
	nativeLyricSources = want
}

// seratoAppleStream:Serato DJ 这一拍放的是 Apple Music 流媒体曲目、目录锚点核对通过(appPlaybackTick.seratoAppleStream)。
// 每拍按 App 的播放状态改写,setNativeLyricSourcesForPlayer 读。
var seratoAppleStream atomic.Bool

// noteSeratoAppleStream 记下这一拍 Serato 放的是不是核对过目录锚点的 Apple Music 流媒体曲目。
func noteSeratoAppleStream(on bool) {
	seratoAppleStream.Store(on)
}

// isNativeLyricSource / hasNativeLyricSource 是读侧的唯一入口 —— 直接索引那个 map 会跟
// setNativeLyricSourcesForPlayer 抢(换歌和上一首的兜底轮可能同时在跑)。
func isNativeLyricSource(src string) bool {
	nativeLyricSourcesMu.RLock()
	defer nativeLyricSourcesMu.RUnlock()
	return nativeLyricSources[src]
}

func hasNativeLyricSource() bool {
	nativeLyricSourcesMu.RLock()
	defer nativeLyricSourcesMu.RUnlock()
	return len(nativeLyricSources) > 0
}

// playingPlayer:正在播的播放器常量(见 setNativeLyricSourcesForPlayer),认不出是空串。
func playingPlayer() string {
	nativeLyricSourcesMu.RLock()
	defer nativeLyricSourcesMu.RUnlock()
	return playingPlayerID
}

// playerForBundleID 把播放器上报的 bundle id 映射回播放器常量(反查 playerBundleIDs),认不出就返回空串:
// 认不出必须是"不知道",别兜底成 Apple Music。
func playerForBundleID(bundleID string) string {
	// 反查生成表(players_generated.go,生成自 shared/players.json),不手写 switch。
	// 这里原本是一份**平行维护的 case 清单**,汽水音乐内置化时漏了它 —— 那之前没有
	// soda 歌词源,漏了也看不出来;接上之后表现为"用汽水听歌却永远拿不到同源加权",
	// 一个字都不报错。反查表就不可能再漏,代价是六个元素的遍历。
	if bundleID == "" {
		return ""
	}
	for player, id := range playerBundleIDs {
		if id == bundleID {
			return player
		}
	}
	return ""
}

// playerNativeLyricSource 把播放器映射成它自家的歌词源。
//
// auto 不在此列:识别不出用户在用哪个播放器,就不该瞎猜。Apple Music 对的是 applemusic 源(Music.app 本地 TTML /
// amp-api),汽水音乐对的是 soda 源(seo_track);后者尤其贴这条加权的立论 —— 它的曲目 id
// 就取自汽水客户端正在播的那一条,时间轴天然对着用户耳朵里的那个母版。
func playerNativeLyricSource(player string) string {
	// 表在 players_generated.go(生成自 shared/players.json 的 nativeLyricSource 字段)。
	// 一个播放器只要本身也是这个项目的歌词源(酷狗就是这么白捡到的),在那份 JSON 里填上
	// 这个字段,同源加权就一起接上了:用它听歌时优先选它自己的歌词,时间轴跟音频母版对得上。
	return playerNativeLyricSources[player]
}

// scoreLyricCandidate 给一份候选歌词打分,越高越可信;返回负数表示直接判定无效——不管
// 别的候选分数多低,都不能选一份未通过基本校验的候选。三层基本校验(时间戳密度/语言/
// 是否只有credit)都通过后,依次看:
//  1. 歌词末尾时间戳跟真实曲目时长是否吻合——最能识破同名曲被误关联成另一版本/另一首
//     歌。差超过 25% 且没有别的源印证,直接判定无效,不是扣分——时长对不上通常就是串了
//     别的曲目/版本，留着只会增加"矮子里拔将军选中一个不确定对不对的候选"的风险。但如果
//     corroborated 为真(见 corroboratedEndings),说明别的独立源也在同一时间点结束,这是
//     比"跟完整时长差多少"更直接的正确性证据,不再判定无效。
//  2. 是否带逐字(yrc)时间轴:没有逐字时间轴的话,悬浮窗/网页只能整行高亮,观感明显不如
//     逐字扫过,故权重较高(400)。这一档**高于**时长匹配的封顶(300):逐字
//     是歌词质量的直接证据,时长吻合只是间接代理,后者还会被前奏/尾奏系统性带偏,不该
//     压过前者(理由和实测例子见下面时长那段注释)。
//  3. **来源本身不加分**。同一份歌词换任何一个源,分数完全一样 —— 守卫测试
//     `TestScoringAfter20260809Review/来源不再加分` 钉着这条,别再往回加。
//     `scoreTermSource` 这个常量留着只为给那条断言当标的,生产代码一处都不调用
//     (全库 4.2 万条候选打分记录里 `source` 这个 kind 出现 0 次)。
//     网易云这类源的优势由**候选自己实际带了什么**直接体现:带译文进 scoreTermTranslation、
//     带罗马音进 scoreTermRoma、跟别家正文互证进 scoreTermConsensus。判据是"这份候选
//     带了增值内容",不是"它出自哪一家"——后者会让一份**没带**译文的网易云结果白拿加分。
//  4. 内容行数只做非常次要的参考(封顶,避免行数虚高的候选靠行数堆分反超时长/来源都更
//     可信的候选)。
func scoreLyricCandidate(
	localArtist, localTitle, localAlbum string, durationSecs float64,
	c lyricCandidate, corroborated bool, consensusPeers int,
) int {
	score, _ := scoreLyricCandidateDetailed(localArtist, localTitle, localAlbum, durationSecs, c, corroborated, consensusPeers)
	return score
}

// scoreLyricCandidateDetailed 跟 scoreLyricCandidate 是同一套逻辑,只是额外把每一项摊出来。
// 分数被判 -1 时返回的那一项就是原因(Points 为 0),调用方据此告诉"为什么这条不能用"。
func scoreLyricCandidateDetailed(
	localArtist, localTitle, localAlbum string, durationSecs float64,
	c lyricCandidate, corroborated bool, consensusPeers int,
) (int, []scoreTerm) {
	reject := func(kind string) (int, []scoreTerm) {
		return -1, []scoreTerm{{Kind: kind}}
	}
	// plainTextOnly 先判:这份 lyrics 本来就没有时间戳(源明确说了只有纯文本),不该走
	// isTimedLRC 那条"疑似解析失败"的判定——理由不同,给用户看的解释也该不同(见
	// scoreRejectPlainTextOnly 头注)。两条路都在这一步截停、分数都是 -1,后面的
	// isCreditOnlyLRC/语言判定等都不会再跑到——纯文本一样可能整份只是署名信息,但那属于
	// "搜索候选歌词"弹窗自己判断要不要展示的事,不需要靠这里的打分再筛一遍。
	if c.plainTextOnly {
		return reject(scoreRejectPlainTextOnly)
	}
	if !isTimedLRC(c.lyrics) {
		return reject(scoreRejectNotTimed)
	}
	// consensusPeers>=1 兜底:光靠前两道豁免仍会全部漏判(如 Gareth.T《before you》= 网易云/QQ/酷狗/
	// LRCLIB 一致收录的《遇上你之前的我》,四个源全被语言闸判废)。isProbablyWrongLanguageLyrics
	// 现有的两道豁免(candidateArtist 含汉字 / knownArtistAlias 手工表)都基于"能不能确认
	// 这位歌手是中文歌手"——但 Gareth.T 是真实存在、只是从没起过中文艺名的粤语歌手,
	// MusicBrainz 上也查不到中文别名(artist-alias-cache.json 里"Gareth.T"就是查过、确认
	// 没有的空字符串),两道豁免都吃不到,表也没法手工登记(这类冷门/独立歌手数量上不封顶)。
	// 这里补第三道更通用的豁免:contentConsensusPeers 在这一步之前就已经统一算好了(不受
	// 这个语言闸影响),如果**至少一个独立源**的正文跟这条候选高度一致(3-gram 内容比对,
	// 不是同一次抓取、不会互相"抄"出假一致),那就是比"标签用什么字符集"直接得多的证据——
	// 四个互不相干的平台不可能一起搜到同一份内容却全是"传错语言的翻译"。跟别的豁免同一个
	// 精神:能不能确认"这条候选就是这首歌"比"歌手名写的是什么文字"更本质。
	if consensusPeers < 1 && isProbablyWrongLanguageLyrics(localArtist, localTitle, c.artist, c.lyrics) {
		return reject(scoreRejectWrongLanguage)
	}
	if isCreditOnlyLRC(c.lyrics) {
		return reject(scoreRejectCreditOnly)
	}
	unvouched := c.machineGenerated && consensusPeers < 1 && c.machineWitness == ""
	if unvouched && !c.machineUnvouched {
		return reject(scoreRejectMachineGenerated)
	}
	if localIsInstrumentalVersion(localTitle, localAlbum) {
		return reject(scoreRejectInstrumentalTrack)
	}
	// 放在所有**内容级**闸(没时间戳/语言不符/只有署名)之后:那几种更根本,一份既没时间戳
	// 又版本不对的候选该先告诉"没有时间戳"。见 scoreRejectContinuousMix 头注。
	if recordingVersionTags(localTitle, localAlbum)[continuousMixVersionTag] &&
		!recordingVersionTags(c.title, c.album)[continuousMixVersionTag] {
		return reject(scoreRejectContinuousMix)
	}
	score := 0
	var terms []scoreTerm
	add := func(kind string, points int) {
		if points == 0 {
			return
		}
		score += points
		terms = append(terms, scoreTerm{Kind: kind, Points: points})
	}
	if durationSecs > 0 {
		last, ok := lastLRCTimestampSecs(c.lyrics)
		if !ok {
			return reject(scoreRejectNoLastTimestamp) // 通过了 isTimedLRC 却提不出时间戳,理论上不该发生
		}
		ratio := math.Abs(last-durationSecs) / durationSecs
		switch {
		case durationFits(last, durationSecs):
			// 连续衰减,而不是硬分档——原来 3%/8%/25% 三级硬边界会让"差一点点"的候选
			// 骤然掉一整档。 把封顶从 1000 压到 300:时长吻合只是正确性的
			// **间接代理**,而且被前奏/尾奏系统性带偏(尾奏越长,越是完整正确的歌词越
			// "不吻合");逐字时间轴则是歌词质量的**直接**证据。
			add(scoreTermDuration, 100+int(200*(1-ratio/durationFitTolerance)))
		case last > durationSecs+lyricOvershootToleranceSecs:
			// v3:overshoot 独立档。歌词末句比歌曲结束还晚 5s 以上是**物理矛盾**(那几句
			// 在实际播放中根本到不了)——欠覆盖有"长尾奏没人转写"这个合法成因,超长没有,
			// 它几乎总是"完整版歌词配了精简版曲目"。所以罚得比 durationOff 更重,且**不给**
			// 跨源印证豁免:两个源一起抓到同一个错版本恰恰是印证的已知翻车形态(Valentina)。
			add(scoreTermDurationOvershoot, -700)
		case c.outroOnlyShort:
			// 末句早是因为别家多写了尾声,不扣也不加,见 markOutroOnlyShort。
		case corroborated:
			// 时长差超阈值,但有别的独立源印证末尾时间点。 只有在**没有任何一条候选
			// 时长吻合**时才可能走到这里,见 corroboratedEndings 里那段注释。
			//
			// 试过在这里加一道"欠覆盖比例上限"(印证只能证明这几份歌词
			// **彼此**是同一份真实歌词,证明不了它对得上**本地这次录音**;本地是连播/
			// 加长/混音版时全世界只存在原版那一份词,于是"没有任何候选吻合"这个前提必然
			// 成立、豁免必然发放)——**被真实数据否掉了,别再试**:
			//   方大同《好不容易》(金标 corroborated-haoburongyi,长尾奏,该豁免):
			//     曲长 380s、末句 222.94s,欠覆盖 41.3%
			//   Fred again..《Winnie (end of me) [Mixed]》(DJ Mix,该拒绝):
			//     曲长 410s、末句 231s,欠覆盖 43.7%
			// 两者只差 2.4 个百分点,欠覆盖这个维度**根本分不开**它们;阈值卡在 30% 会让
			// 前者五个源一起从 +100 翻成 -500。连播混音版要靠**曲名/专辑名的版本声明**
			// 这个确定信号认(见 continuousMixVersionTag / scoreRejectContinuousMix),
			// 不能靠时长比例猜。
			add(scoreTermCorroborated, 100)
		default:
			// 不再一票否决,见 durationMismatchPenalty 的注释。
			add(scoreTermDurationOff, -durationMismatchPenalty)
		}
	}
	// 源自报曲长这一项**独立于**上面那一档:上面判的是"这份歌词的时间轴铺得够不够长"
	// (代理),这里判的是"这份歌词挂在哪一次录音上"(直接测量)。两者都成立时会叠加扣分,
	// 这是有意的 —— 那种候选既没铺满又自报是别的录音,证据是相互印证的,不是重复计罚。
	// 源没自报时长(0)一律不扣:没有证据不等于反面证据。
	if sourceReportsAnotherRecording(c.sourceReportedDurationSecs, durationSecs) {
		add(scoreTermSourceDurationOff, -sourceDurationMismatchPenalty)
	}
	if c.hasWordTiming {
		add(scoreTermWordTiming, wordTimingPoints)
	}
	if c.source == importLyricsSource {
		add(scoreTermImported, importedLyricsPoints)
	}
	if isNativeLyricSource(c.source) && c.identityFromLocalClient {
		// 跟当前播放器同源、**且身份由那个播放器的本地数据给定**的歌词加分。
		//
		// v21 收窄了准入:在此之前只要"源 == 当前播放器的原生源"就加,搜索出来的那条
		// 一样拿满分。收窄的理由是这一项的立论只对"同一版录音"成立 —— 搜索给出的是
		// "名字对得上的某一条",同名的 live / 重录 / 翻唱版轴根本不是一回事,给它 +250
		// 等于拿一个关于**平台**的事实去担保一件关于**这一版录音**的事。本地路径没有这个
		// 缺口:曲目 id 是客户端为用户正在听的这一条记下的,不经任何挑选。
		// (影响面的实测数字见 lyricsScoringVersion v21 那段。)
		//
		// 理由是**时间轴**,不是内容质量:同一个平台的歌词是对着同一个音频母版对的轴,
		// 时间戳天然吻合;跨平台的版本差异(前奏长短、母带版本)正是"整句慢半个字"的来源。
		// 实测:用户放着 QQ 音乐听周杰伦《太阳之子》,这套打分给他配了酷狗那份
		// (酷狗有逐字 +400 直接压过 QQ),整行比 QQ 自己的歌词界面慢半个字左右。
		//
		// 这**不是**在把删掉的那个"按来源加 10~50 分"改头换面加回来。
		// 那一个是**静态**来源偏好(网易云一律加分),跟用户在放什么无关;这一个是**动态**的
		// (放 QQ 音乐才偏向 QQ)。更要紧的是两者衡量的维度不同:那次消融实验的判据是
		// 「跨源内容一致性」,测的是歌词**文本**对不对,而这一项修的是**时间轴对不对齐音频**
		// —— 那次实验根本没测过这个维度,它的结论(0 次变对/6 次变错)管不到这里。
		//
		// 权重取 250 而不是 400:压不过逐字时间轴那一档是**故意的**。同源只说明"轴大概率
		// 更准",不说明歌词本身完整正确 —— 给到 400 就会让一份行数残缺的同源歌词赢过完整
		// 的跨源歌词,那正是 08-09 那次翻车的形态。250 的作用是在质量接近时扭转结果,
		// 不是碾压质量差距。
		add(scoreTermNativeSource, 250)
	}
	// 这里曾经按来源加 10~50 分。实测把它删掉了 —— 250 首抽样、751 条候选、
	// 以「跨源内容一致性」为准的消融实验结论:
	//
	//   它改变了 69/206 首歌的冠军,其中 0 次让结果变对、6 次让结果变错。
	//   去掉之后准确率 93% → 96%。
	//
	// 而且它并不是「平手时的决胜项」——冠亚军分差中位只有 22 分、74% 的歌 ≤40 分,正好落在
	// 它的跨度里,也就是说它在大多数歌里都是决定性的。它排的是我们对来源的先入之见,不是
	// 关于这一份歌词的任何证据(引入它的那次提交连一行理由都没写,排序只是照抄了改造前的
	// 顺序回退次序)。
	//
	// 完全同分时的先后交给**稳定排序 + 候选构造顺序**(见 scoredLyricCandidates 里
	// candidates 的追加次序),不再用分数假装那是质量判断。
	// 行数只数真的在唱的行,按正文量折算(contentLineEquivalent),封顶 200。见 09 章决策 49、207、341。
	add(scoreTermLines, min(contentLineEquivalent(c), 200))
	// 版本限定词对不上 → 重扣。理由见 versionMismatchPenalty。判定同时看歌名和**专辑名**,
	// 理由见 versionTagsMismatch。v8 加一道窄豁免:时长逐位吻合+专辑亲和+多出的限定词
	// 只是演奏方式(acoustic 家族)时,是同一次录音的命名差异,不是版本差异 —— 见
	// sameRecordingDespiteVersionTags(全库回放:现存 433 个吃 -600 的候选 0 个被豁免,
	// 0 翻盘;它只对"源平台标注了演奏方式、本地曲名没标"这一类新召回的候选生效)。
	//
	// v15:语种版本先于标签比对判决(见 lyricCandidate.languageVersionMismatch 注释)。
	// mismatch 直接 -600、不给 sameRecording 豁免(粤/国两版同伴奏、时长证明不了同一录音);
	// agrees 时把语种标签从两边集合里拿掉再比(它只是平台消歧用的标注,不是另一个版本);
	// 两者都不成立退回 v14 原样。v27 再加一条:歌词自己的 [ti:] 带出本地没有的版本限定词(见
	// lyricHeaderClaimsOtherVersion)。几条路只可能落一次 -600,不叠加。
	// DJ 自己发的歌只多一个 DJ 版名(djOwnVersionNaming)的不扣;[ti:] 那一条这时拿候选的歌名、专辑名比,同一个版名不算多出来的。
	versionsDiffer := versionTagsMismatchIgnoringLanguage(localTitle, localAlbum, c.title, c.album, c.languageVersionAgrees) &&
		!sameRecordingDespiteVersionTagsIgnoringLanguage(localTitle, localAlbum, durationSecs,
			c.title, c.album, c.sourceReportedDurationSecs, c.languageVersionAgrees)
	headerTitle, headerAlbum := localTitle, localAlbum
	if versionsDiffer && djOwnVersionNaming(localArtist, localTitle, localAlbum, durationSecs, c.artist, c.title, c.album, c.sourceReportedDurationSecs) {
		versionsDiffer = false
		headerTitle, headerAlbum = c.title, c.album
	}
	switch {
	case c.languageVersionMismatch:
		add(scoreTermVersionTags, -versionMismatchPenalty)
	// 标题和歌词头的版本限定词都跟反查坐实的正式歌名对得上(applyVerifiedTitleVersion):本地标签只是没写,下面两条都不扣。
	case c.verifiedTitleVersionAgrees:
	case versionsDiffer:
		add(scoreTermVersionTags, -versionMismatchPenalty)
	case lyricHeaderClaimsOtherVersion(headerTitle, headerAlbum, durationSecs, c.lyrics, c.album, c.sourceReportedDurationSecs):
		add(scoreTermVersionTags, -versionMismatchPenalty)
	}
	// v7:两场不同命名的演出 → 同级重扣。versionTagsMismatch 在「两边都是 Live」时限定词
	// 集合相等、必然静默,这一档接住它够不到的那半边。判据和四道防误伤的门见
	// liveAlbumIdentityConflict 的注释。
	if liveAlbumIdentityConflict(localArtist, localTitle, localAlbum, c.title, c.album) &&
		!sameLiveShowNamedInOtherLanguage(localAlbum, durationSecs, c) {
		add(scoreTermLiveAlbumConflict, -liveAlbumConflictPenalty)
	}
	// ---- v3 新维度(分值全部来自 201 首反事实消融,见 lyricsScoringVersion 注释) ----
	// 专辑亲和、标题吻合两项见 identityTermPoints。v26:两项各取自己的和正文互证伙伴里最高的那一档
	// (inheritIdentityTerms)。
	albumPts, titlePts := identityTermPoints(localTitle, localAlbum, c)
	if albumPts = max(albumPts, c.inheritedAlbumPoints); albumPts > 0 {
		add(scoreTermAlbum, albumPts)
	}
	if titlePts = max(titlePts, c.inheritedTitlePoints); titlePts > 0 {
		add(scoreTermTitleMatch, titlePts)
	}
	// 跨源正文共识:与其它源的歌词**内容**互证(3-gram Jaccard),比 corroboratedEndings
	// 只比末尾时间戳一个标量强得多——串到别的歌/版本的候选不会凑巧和别的源正文一致。
	// peers 由 contentConsensusPeers 在整批候选上统一算好传入(带防搜歪共伴的时长闸)。
	switch {
	case consensusPeers >= 2:
		add(scoreTermConsensus, 250)
	case consensusPeers == 1:
		add(scoreTermConsensus, 150)
	}
	// 增值内容决胜:见 lyricCandidate.hasUsableTranslation 的注释。
	if c.hasUsableTranslation {
		add(scoreTermTranslation, translationPoints)
	}
	if c.hasUsableRomanization {
		add(scoreTermRoma, 30)
	}
	// 扣完统一夹到 1:负分会被 pickLyricCandidate 当成「不可用」直接丢弃,而这两种重扣
	// 表达的是「差」,不是「不能用」。夹到同一个 1 意味着几条都被重扣的候选会同分,先后
	// 由稳定排序按构造顺序决定 —— 可接受:走到这一步说明它们没有一条是像样的。
	if score < 1 {
		score = 1
	}
	if unvouched {
		// 没人印证的转写扣到任何一项(末句离曲终太远、版本不对……)就不放行。
		if slices.ContainsFunc(terms, func(t scoreTerm) bool { return t.Points < 0 }) {
			return reject(scoreRejectMachineGenerated)
		}
		add(scoreTermMachineUnvouched, lyricScoreFloor-score)
	}
	return score, terms
}

// scoreTermPoints 从一份候选的 score_terms 里取某一项的分值,没有就是 0。给
// applyWordTimingTitleOverride 这类"打完分之后再看一眼某一项give了多少"的后处理用。
func scoreTermPoints(terms []scoreTerm, kind string) int {
	for _, t := range terms {
		if t.Kind == kind {
			return t.Points
		}
	}
	return 0
}

// applyWordTimingTitleOverride 是收尾一步:全部候选打完分、
// **排序之前**,检查"逐字时间轴的 +400 是不是唯一让这个候选赢的理由,而另一个候选的
// 标题明显更吻合"。
//
// 举例(方大同《公园 (Live版)》,收在专辑「大事发声·录音棚现场:
// 方大同专场」):酷狗那份歌词标题是「公园 (Live)」、专辑是「Timeless演唱会」——是**另一场
// 演出**的逐字版本,时间轴是按那场演出对的轴,套在这次实际播放的录音上大概率跟不上字;
// 网易云那份标题「公园 (Live版)」跟查询词逐字相同、专辑也部分对得上,但没有逐字数据,
// 单靠 674 分打不过酷狗的 944 分,而两者的分差几乎全部来自 wordTiming 那 400 分
// (170+64+60+250=544 vs 169+60+75+120+250=674,酷狗只靠 +400 才反超)。
//
// 400 分本身**不该**下调:拿真实曲库(1818 首,861 条完整解析记录)做过反事实消融,
// wordTiming 是决定性因素(去掉它冠军就换人)的案例有 240 个,占全部决策的 27.9%——
// 权重很重,broad 调低会牵连其中绝大多数本来选对的案例(al 那 118 个"专辑分反而支持
// 亚军"的案例,抽查后基本是"(Explicit)" 这类标签差异的噪音,不是真的选错版本)。但
// **标题吻合分也站在亚军那边**的只有 2 个(0.83%),而且两个都是货真价实的版本误配
// (这首歌,以及一首迈克尔·杰克逊单曲版 vs 原声带完整版混进来的案例),titleMatch 在
// 这两例里 0 误报——所以窄口子开在 titleMatch 上,不碰 wordTiming 权重本身,也不影响
// 另外 238 个案例。
//
// 判据三条同时成立才触发,缺一不可:①当前冠军(排除一票否决/纯音乐标记)带 wordTiming
// 加分;②去掉这份 +400 之后,会有另一个真实候选反超;③那个候选的 titleMatch 分严格
// 高于冠军。命中就把冠军的 wordTiming 加分**整段撤销**(不是打折、不是直接判它无效)——
// 跟 overshoot 那档「物理矛盾不吃跨源印证豁免」是同一个道理:标题都对不上号,逐字时间轴
// 转写得再细也不能证明这是同一次录音,继续拿它压过标题更吻合的候选说不通。
func applyWordTimingTitleOverride(results []scoredLyricCandidateResult) {
	winnerIdx := -1
	for i := range results {
		if results[i].Score < 0 {
			continue
		}
		if winnerIdx == -1 || results[i].Score > results[winnerIdx].Score {
			winnerIdx = i
		}
	}
	if winnerIdx == -1 {
		return
	}
	winner := &results[winnerIdx]
	wtPoints := scoreTermPoints(winner.ScoreTerms, scoreTermWordTiming)
	if wtPoints <= 0 {
		return
	}
	scoreWithoutWT := winner.Score - wtPoints

	runnerUpIdx := -1
	for i := range results {
		if i == winnerIdx || results[i].Score < 0 || results[i].Score <= scoreWithoutWT {
			continue
		}
		if runnerUpIdx == -1 || results[i].Score > results[runnerUpIdx].Score {
			runnerUpIdx = i
		}
	}
	if runnerUpIdx == -1 {
		return // 去掉 wordTiming 冠军仍然是冠军,不需要动它
	}
	runnerUp := &results[runnerUpIdx]
	if scoreTermPoints(runnerUp.ScoreTerms, scoreTermTitleMatch) <= scoreTermPoints(winner.ScoreTerms, scoreTermTitleMatch) {
		return // 标题吻合度没有站在亚军那边,不该由这条规则接管
	}

	winner.Score -= wtPoints
	if winner.Score < 1 {
		winner.Score = 1 // 跟 scoreLyricCandidateDetailed 末尾同一条夹底纪律
	}
	winner.ScoreTerms = append(winner.ScoreTerms, scoreTerm{Kind: scoreTermWordTimingOverride, Points: -wtPoints})
}

// normLoose lowercases and drops everything but letters/digits (keeps CJK, and the
// combining marks looseMark keeps), so
// "BLOOD ON THE DANCE FLOOR/ HIStory In The Mix" and "Blood On the Dance Floor:
// HIStory In the Mix" compare equal when matching albums across services.
// 顺带先过一遍 toSimplified——候选的标题/专辑字段有时是简体、本地 Apple Music 标签是
// 繁体,逐字符比较会误判成两首不相关的歌。直接下沉到 normLoose 本身,而不是在每个调用点
// (titleMatches/albumScore 等)各自补一遍,统一受益。toSimplified 认不出的字符原样
// 保留,不会让不相关的名字被错误判定成相关,也不影响下游防仿冒号判定(那部分靠歌手名/
// 专辑名核实,繁简转换只影响字符形式)。
//
// 按输入记住结果(繁简词典、变音和全角折叠都是常量):AMLL 按歌名查索引、同专辑封面比对这类循环会对同一批字符串
// 反复算,一次查找上万次。条目数超过 normLooseMemoMax 整张清掉重来。见 15 章决策 53。只给歌名、歌手、专辑这类短字段用,
// 逐行处理歌词正文走 normLooseUncached。
func normLoose(s string) string {
	normLooseMemoMu.RLock()
	v, ok := normLooseMemo[s]
	normLooseMemoMu.RUnlock()
	if ok {
		return v
	}
	v = normLooseUncached(s)
	normLooseMemoMu.Lock()
	if len(normLooseMemo) >= normLooseMemoMax {
		normLooseMemo = map[string]string{}
	}
	normLooseMemo[s] = v
	normLooseMemoMu.Unlock()
	return v
}

const normLooseMemoMax = 64 << 10

var (
	normLooseMemoMu sync.RWMutex
	normLooseMemo   = map[string]string{}
)

func normLooseUncached(s string) string {
	var b strings.Builder
	// 变音折叠、全角字母数字折成半角(foldFullwidthAlnum)跟 toSimplified 同一个下沉位置、同一个理由:在这里做一次,全部源的匹配
	// 同时受益,而不是让每个调用点各自记得处理(见 fold.go)。
	for _, r := range foldDiacritics(strings.ToLower(toSimplified(foldFullwidthAlnum(s)))) {
		if k, ok := looseKeyRune(r); ok {
			b.WriteRune(k)
		}
	}
	return b.String()
}

// looseKeyPart:名字在按归一化拼的缓存键、比对里的那一段。一般就是 normLoose;名字的主体只有符号(symbolOnlyName,专辑「?」
// 「÷ (Deluxe)」「? - Single」)时 normLoose 是空串或只剩后缀词,不同的名字会撞成同一个键,改用原文去掉空白、小写。
// 全角 ASCII(「？」「！」)折成半角。只有空白时是空串。见 09 章决策 520。
func looseKeyPart(s string) string {
	if k := normLoose(s); k != "" && !symbolOnlyName(s) {
		return k
	}
	return strings.ToLower(strings.Join(strings.Fields(foldFullwidthASCII(s)), ""))
}

// foldFullwidthASCII 把全角 ASCII(U+FF01–U+FF5E)和全角空格折成半角。纯函数。
func foldFullwidthASCII(s string) string {
	return strings.Map(func(r rune) rune {
		switch {
		case r == '\u3000':
			return ' '
		case r >= 0xFF01 && r <= 0xFF5E:
			return r - 0xFEE0
		}
		return r
	}, s)
}

// symbolOnlyName:去掉「 - Single」「 - EP」后缀和括号段之后还有字符,但 normLoose 之后是空串(「?」「÷ (Deluxe)」「... - EP」)。
// 整个名字都在括号里(「(Untitled)」)不算。纯函数。
func symbolOnlyName(s string) bool {
	base := stripParens(trimSingleOrEPSuffix(s))
	return strings.TrimSpace(base) != "" && normLoose(base) == ""
}

// looseContains reports whether two names refer to the same title/album after
// normalization (equal, or one contains the other — handles "(Radio Edit)",
// ":" vs "/", case, spacing). Used to disambiguate same-song-many-albums.
func looseContains(a, b string) bool {
	na, nb := normLoose(a), normLoose(b)
	if na == "" || nb == "" {
		return false
	}
	return na == nb || strings.Contains(na, nb) || strings.Contains(nb, na)
}

// looseArtistContains:两个歌手名按 normLoose 归一后相等,或者较短的那个至少 2 个字、被较长的包含。各源歌手闸的宽松档用它,
// 不直接用 looseContains:归一后只剩一个字的名字(单字母的乐队名、符号写成的别名)哪个歌手名里都找得到。见 09 章决策 450。
func looseArtistContains(a, b string) bool {
	short, long := normLoose(a), normLoose(b)
	if short == "" || long == "" {
		return false
	}
	if utf8.RuneCountInString(short) > utf8.RuneCountInString(long) {
		short, long = long, short
	}
	return short == long || (utf8.RuneCountInString(short) >= 2 && strings.Contains(long, short))
}

// artistCreditParts splits a "多人合credit"字符串(如"Prince & The Revolution"、
// "陶喆、卢广仲")按 逗号/斜杠/顿号/& 拆成各自的人名,裁剪空白后丢弃空段。只有真正切出
// ≥2 段(说明分隔符确实在分隔两个人名)才算数——像"周杰伦、"这种切完只剩 1 段的,分隔符
// 本身就是可疑的仿冒特征(网易云出现过艺人字段就是独立一条"周杰伦、"的仿冒条目),
// 调用方按"len<2 就当成单一人名"处理,不能被这种情况悄悄吃掉。
// 顺带先过一遍 toSimplified,理由跟 normLoose 完全一样——候选的艺人字段有时是简体、
// 有的源(如 YouTube Music/LyricFind)给的是繁体,不折算就会把同一个人判成两个人
// (比如"周杰伦"查不到候选,因为召回的正确结果署名"周杰倫")。下沉到
// 这个函数本身而不是在每个调用点各自补,是因为 artistCreditParts 本来就已经在这里做了
// 一次 ToLower——同一个理由、同一个下沉位置。只转字符形式,不做 normLoose 那样的标点
// 剥离,不影响下面的防仿冒判定(尾随分隔符等仍然原样保留)。
// 「々」同样先展开(foldIterationMark),跟 artistMatches 同一个口径。
func artistCreditParts(s string) []string {
	var parts []string
	for _, p := range strings.FieldsFunc(strings.TrimSpace(strings.ToLower(toSimplified(normalizeArtistCreditHanAnd(foldIterationMark(foldFullwidthAlnum(s)))))), isArtistCreditMatchSep) {
		if p = strings.TrimSpace(p); p != "" {
			parts = append(parts, p)
		}
	}
	return parts
}

// normalizeArtistCreditHanAnd 把"Khalil Fong和Fiona Sit"这类写法里,夹在两个拉丁字母
// 之间的中文"和"换成"&"，换算之后复用现成的 isArtistCreditSep/isArtistCreditPrimarySep,
// 不需要把"和"直接加进那两个分隔符字符集。
//
// 举例(方大同 & Fiona Sit《Four Tour》,「搜索候选歌词」弹窗"七个源都
// 没找到"):同一首歌在库里有两份标签——"Khalil Fong & Fiona Sit"(能拆开,首歌手变体轮
// 正常触发,已经解析成功)和"Khalil Fong和Fiona Sit"(拆不开,变体轮从未触发,一直没
// 解析出来)。原因是"和"压根不在 isArtistCreditSep/isArtistCreditPrimarySep 认的分隔符
// 集合里(只有 `/、&,，` 这几个标点),整串被当成一个谁都不认识的艺人名。
//
// 不能直接把 '和' 塞进那两个分隔符字符集:那两个字符集里的成员全是纯标点,几乎不可能
// 出现在真实人名/乐队名内部;"和"是常见汉字,真实存在"李和平"这类名字本身就含"和"的情况,
// 不加限制地把它当分隔符会把这类名字切碎——这正是 isArtistCreditSep 头注记录的那次真实
// 教训(分隔符加错,播放记录写去了无关歌手名下,Last.fm 上删不掉)想要避免重演的那类错误。
// 最初收紧成"仅当两侧都紧邻 ASCII 字母时才算连接词",精确对应"中文'和'
// 连接两个拉丁书写艺人名"这一种写法。
//
// 补第二档——两侧都是中文时也可能是连接词。举例:陶喆《再見你好嗎》专辑
// 第8首"那個女孩(feat. 盧廣仲)",本地标签联合署名成"陶喆和盧廣仲",没有一个歌词源是
// 按这个联合写法索引的(各自写的是"陶喆、卢广仲"或单独"陶喆")——「搜索候选歌词」弹窗
// 八个源全部搜不到,而单独查"陶喆"四个源立刻找到、分数都在800+。ASCII 那道判据在这里
// 用不上("陶喆"/"盧廣仲"都是中文),但同样不能像最初那版一样对中文"和"不加区分——
// "李和平"仍然是真实存在的人名。判据是:"和"两侧各自紧邻的**连续中文字符段**长度都
// ≥2(遇到分隔符/另一个"和"/非中文字符就停,不跨段计数)——复用 slashHeadPlausible 判
// "这段够不够格当一个名字"的同一条阈值(中文 ≥2 字),"陶喆"(2字)、"盧廣仲"(3字)双双
// 达标,"李和平"拆成"李"/"平"各 1 字,双双不达标,原样保留。跟 ASCII 那档一样是启发式,
// 不保证零误判(理论上存在"XX和YY"恰好是同一个人名字的情况),但比"两侧是中文就一律切"
// 安全得多,而且用的是这个仓库里已经在用、已经有测试的同一条"像不像名字"判据,不是新发明
// 一条没验证过的规则。
//
// 按 rune 逐个独立判断(不是用正则整串替换):正则整串替换会在连续多个"和"时漏掉一半
// (替换会"消耗"掉共享的那个字母,导致"A和B和C"只切出"A&B和C")；逐 rune 判断时每个
// "和"只看它自己左右紧邻的字符/字符段,不受相邻替换影响,"A和B和C"三段都能正确切开。
func normalizeArtistCreditHanAnd(s string) string {
	runes := []rune(s)
	hasHanAnd := false
	for _, r := range runes {
		if r == '和' {
			hasHanAnd = true
			break
		}
	}
	if !hasHanAnd {
		return s // 绝大多数调用不含"和",不值得为此分配一次 []rune + Builder。
	}
	var b strings.Builder
	b.Grow(len(s))
	for i, r := range runes {
		if r == '和' && i > 0 && i < len(runes)-1 &&
			(isLatinLetter(runes[i-1]) || hanRunLenBefore(runes, i) >= 2) &&
			(isLatinLetter(runes[i+1]) || hanRunLenAfter(runes, i) >= 2) {
			b.WriteByte('&')
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// hanRunLenBefore/hanRunLenAfter 数"和"紧邻的那一侧,连续中文字符段有多长——遇到
// "和"自己、isArtistCreditSep 认的分隔符、或者任何非中文字符,立刻停止计数(不跨段、
// 不跨字符集混排,宁可少数也不多数)。跟 slashHeadPlausible 判"够不够格当一个名字"用
// 同一条阈值(见 normalizeArtistCreditHanAnd 头注),这里直接数长度而不是切出子串再调用
// 那个函数——数出来的本来就是纯中文段,不需要再判一次 hasHan。
func hanRunLenBefore(runes []rune, i int) int {
	n := 0
	for j := i - 1; j >= 0; j-- {
		r := runes[j]
		if r == '和' || isArtistCreditSep(r) || !unicode.Is(unicode.Han, r) {
			break
		}
		n++
	}
	return n
}

func hanRunLenAfter(runes []rune, i int) int {
	n := 0
	for j := i + 1; j < len(runes); j++ {
		r := runes[j]
		if r == '和' || isArtistCreditSep(r) || !unicode.Is(unicode.Han, r) {
			break
		}
		n++
	}
	return n
}

func isASCIILetter(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
}

// isLatinLetter:拉丁字母,含带附加符号的(É、ñ、ø):基本拉丁、拉丁-1 增补、拉丁扩展 A/B、拉丁扩展附加这几段里的字母。
// normalizeArtistCreditHanAnd 判「和」两侧用:两侧各自是拉丁字母或连续 ≥2 个汉字才算连接词(`ROSÉ和Bruno Mars`、
// `DAYOUNG和朴载范` 也切),见 09 章决策 248。跟 Swift 侧 ArtistCredit.isLatinLetter 同一份范围,改一边必须改另一边。
func isLatinLetter(r rune) bool {
	return unicode.IsLetter(r) && (r < 0x250 || (r >= 0x1E00 && r <= 0x1EFF))
}

// isArtistCreditSep 是"多人合credit"字符串的分隔符集合。
//
// **只有 artistCreditParts 用它**。原注释写的是"artistCreditParts/firstCreditedArtist
// 共用同一份,避免以后加分隔符漏改一处"—— 那是错的:取第一位艺人的
// firstCreditedArtist 走的是下面的 isArtistCreditPrimarySep + firstSlashCredit,从不调
// 本函数,两处需求相反、早已分家(理由见下一个函数的注释)。
//
// 这条错注释的危害恰好是它声称要防的那件事:**加分隔符时必须两处都改**,而照原文会以为
// 改一处就自动跟进。那次"只修一半"——无害的显示侧修了、不可逆的写侧没修——
// 把 4 次播放写到了无关歌手 `K` 名下,而 scrobble 落进 Last.fm 基本删不掉。中文"和"这次
// 没有直接加进这个字符集,见 normalizeArtistCreditHanAnd 头注——那条注释里"两处都要改"
// 的教训在这里换了个形式适用:两个分隔符函数都调用点都必须先过 normalizeArtistCreditHanAnd
// 预处理,漏了哪一个都会导致同一首歌在"拆得开"和"拆不开"之间行为不一致。
//
// `×`(U+00D7)是日文、中文合作署名的常用写法(`A×B`);` x `、`+`、`with` 不收,它们出现在乐队本名里
// (`TOMORROW X TOGETHER`、`Florence + The Machine`)。见 09 章决策 248。
//
// 这一份还被宽松缓存键(loosenEnrichKeyUncached)复用,而那个键跟 App 侧逐码点对拍(keyparitysweep_test.go):往这里加字符
// 等于改缓存键,要两边一起改。只为比对「是不是同一个人」多认的分隔符放 isArtistCreditMatchSep。
func isArtistCreditSep(r rune) bool {
	return r == '/' || r == '、' || r == '&' || r == ',' || r == '，' || r == '×'
}

// isArtistCreditMatchSep:比对署名时拆人名用的分隔符 = isArtistCreditSep,外加全角的 `＆` `／` 和分号 `;` `；`
// (`DAOKO＆米津玄師`、`Kanye West; Jay-Z`)。只给 artistCreditParts、parenAliasNames 这类比对用,不进缓存键;
// 取第一位艺人(写进 scrobble 的署名)的 isArtistCreditPrimarySep 也不认它们。
func isArtistCreditMatchSep(r rune) bool {
	return isArtistCreditSep(r) || r == '＆' || r == '／' || r == ';' || r == '；'
}

// isArtistCreditPrimarySep 是"取第一位艺人"时的**主分隔符档**。刻意**不含 `/`** ——
// 理由见 slashHeadPlausible。跟 isArtistCreditSep 分成两个函数而不是共用一份:那一份是
// 给 artistCreditParts(判断"是否同一个人")用的,它把 K/DA 切开是**有意的**,靠
// artistCreditRunMatches 再把连续段拼回去(见 artistcreditrun_test.go)。两处需求相反,
// 硬共用一份才是坑的来源。
func isArtistCreditPrimarySep(r rune) bool {
	return r == '、' || r == '&' || r == ',' || r == '，' || r == '×'
}

// firstCreditedField 按 sep 切,只有真切出 ≥2 段才算"这是个合credit 串"。
func firstCreditedField(s string, sep func(rune) bool) (string, bool) {
	var parts []string
	for _, p := range strings.FieldsFunc(s, sep) {
		if p = strings.TrimSpace(p); p != "" {
			parts = append(parts, p)
		}
	}
	if len(parts) >= 2 {
		return parts[0], true
	}
	return "", false
}

// slashHeadPlausible 判断"只有 `/` 一个分隔符时,切出来的头部像不像一个真的艺人名"。
//
// `/` 是双面刃:网易云式合 credit 常写成 `陶喆/卢广仲`(该切),而 `K/DA`、`AC/DC` 里的
// 斜杠是名字自带的(切了就把一个人劈成「K」「AC」)。判据用长度,按书写系统分档:含汉字的
// 两个字就是完整名字,纯拉丁两个字母几乎只可能是缩写的前半截,要求 ≥3。判不准时**不切**
// —— 少归并一次只是维持现状,切错是往 Last.fm 写错数据、不可逆。
//
// 与 Swift 侧 LyrimuseCore/Models/ArtistCredit.swift 的 slashHeadIsPlausible
// **必须逐字同规则**,两边一起改。修的正是"只修了一半"造成的事故:那道守卫
// 只加在 Swift 侧(只管显示),而 Go 侧这条路径才是真正改写
// scrobble 歌手名的写侧 —— 实测把 `K/DA/Madison Beer/i-dle/Jaira Burns` 折成了 `K`,
// 4 次播放记到了 Last.fm 上一个**真实存在的无关歌手**「K」(10.8 万听众)名下,而 K/DA
// 名下 0 次。Last.fm 的纠错库已冻结,这种写错全局补不回来。
func slashHeadPlausible(head string) bool {
	if head == "" {
		return false
	}
	hasHan := false
	for _, r := range head {
		if r >= 0x4E00 && r <= 0x9FFF {
			hasHan = true
			break
		}
	}
	min := 3
	if hasHan {
		min = 2
	}
	return utf8.RuneCountInString(head) >= min
}

// firstCreditedArtist 把"多人合credit"字符串(如"Prince & The Revolution"、
// "陶喆、卢广仲")拆开取第一位——歌手统计类场景(见 topartists.go 的 mergeAliasedArtists)
// 要求这类合唱/feat.credit 全部算到"第一个人"头上,不单独占一个歌手名额。只有真正切出
// ≥2 段才当作合唱处理(防止"周杰伦、"这种只有一个人、结尾恰好带分隔符的写法被误判成合唱)。
// 返回原始大小写/原始文字(不像 artistCreditParts 那样统一转小写——那是给"判断是否同一个
// 人"这一步比较用的,这里要的是展示用的原始名字)。
//
// 分两档切,顺序本身就是守卫:`K/DA, Madison Beer & i-dle` 先撞上逗号,切出来的是完整的
// 「K/DA」;只有全串一个逗号/顿号/& 都没有时才退到 `/` 档,且要过 slashHeadPlausible。
func firstCreditedArtist(s string) string {
	trimmed := strings.TrimSpace(s)
	// normalizeArtistCreditHanAnd 头注里"两处都要改"的第二处。喂给 firstCreditedField/
	// firstSlashCredit 的是替换过"和"的版本,但不影响"返回原始大小写/原始文字"这条既有
	// 约定:被替换的"和"字符本身就是分隔符、不会出现在切出来的头部段落里,头部段落的其余
	// 字符跟 trimmed 逐字相同。
	normalized := normalizeArtistCreditHanAnd(trimmed)
	if head, ok := firstCreditedField(normalized, isArtistCreditPrimarySep); ok {
		return head
	}
	if head, ok := firstSlashCredit(normalized); ok {
		return head
	}
	return trimmed
}

// firstSlashCredit 处理"全串只有 `/` 一种分隔符"的情况。
//
// 光靠"头部判不准就整串不切"是**不够**的:`K/DA/Madison Beer/i-dle/Jaira Burns` 确实
// 是个合credit 串,第一位是 `K/DA` —— 整串不切会让它跟榜上的 `K/DA` 条目合不到一起
// (topartistsdisplay_test 那两条正是这个期望:30 + 12 要并成 42、显示 `K/DA`)。
// 所以头部判不准时**往后再吃一段**再判:`K` 不对,`K/DA` 才对。
//
// 吃到整串仍不成立 = 整串大概本来就是一个名字(`AC/DC`),返回不切。
//
// 已知取舍:全是单字母段的名字(`M/A/R/R/S` 这种)会被切成 `M/A`。这类写法极罕见(真名
// 通常用竖线),而反过来"一律不切"会牺牲掉 K/DA 这类主流情况;判据本来就是启发式,宁可
// 在罕见形态上退化,也不要在常见形态上劈错。
func firstSlashCredit(s string) (string, bool) {
	var parts []string
	for _, p := range strings.FieldsFunc(s, func(r rune) bool { return r == '/' }) {
		if p = strings.TrimSpace(p); p != "" {
			parts = append(parts, p)
		}
	}
	if len(parts) < 2 {
		return "", false
	}
	head := parts[0]
	for i := 1; i < len(parts); i++ {
		if slashHeadPlausible(head) {
			return head, true
		}
		head += "/" + parts[i]
	}
	return "", false
}

// artistCreditPrimary 是认 feat. 的「第一位」:先在 feat 类分隔处截断,再交给 firstCreditedArtist。截断点在开头时
// 不截(挡 `FT Island` 这类以 FT 开头的名字)。口径同 App 侧 ArtistCredit.primary,那边也认 feat.。
// 只给读侧的「是不是同一个人」「是不是合唱串」用;往 Last.fm 写的歌手名仍走 firstCreditedArtist(resolveScrobbleTags),
// 别换成这个。
func artistCreditPrimary(s string) string {
	base := strings.TrimSpace(s)
	if loc := featCreditSepRe.FindStringIndex(base); loc != nil && loc[0] > 0 {
		base = strings.TrimSpace(base[:loc[0]])
	}
	return firstCreditedArtist(base)
}

// isMultiArtistCredit:原始歌手串是不是多人合唱 / feat. credit。
func isMultiArtistCredit(s string) bool {
	return artistCreditPrimary(s) != strings.TrimSpace(s)
}

// expectsCanonicalArtist:这个歌手串该不该有 canonical_artist。只有单一歌手才给,合唱串为空是正常的。
// artistCreditParts 那一档连 `/` 一起切(K/DA 也算合唱,维持原判),isMultiArtistCredit 补上 feat.。
func expectsCanonicalArtist(artist string) bool {
	return len(artistCreditParts(artist)) <= 1 && !isMultiArtistCredit(artist)
}

// artistMatches reports whether two artist names refer to the same person/act.
// Unlike looseContains (fine for titles/albums, where stripping punctuation and
// loose containment is desirable), artist IDENTITY must not be checked with
// normLoose+Contains: normLoose strips all punctuation, so an impersonator
// account like "周杰伦-" or "周杰伦." normalizes identical to "周杰伦" and would
// wrongly pass as the genuine artist — and even without normLoose, plain
// substring containment still lets "周杰伦" match as a prefix of "周杰伦-".
// This requires each comma/slash/顿号/&-separated part of either name to be
// byte-for-byte equal (case-folded, trimmed) to the other — good enough for
// legitimate cross-service formatting noise (spacing, multi-artist credit
// order) without accepting a name that merely starts with/contains the real one.
//
// na/nb 先过一遍 toSimplified 再小写——跟 normLoose 同一个理由、同一个函数复用
// (比如 YouTube Music/LyricFind 给的艺人字段是繁体"周杰倫",本地查询是
// 简体"周杰伦",不折算就判成两个不同的人,一条确认有效的候选被整条拒收)。只转字符形式,
// 不做 normLoose 那样的标点剥离,防仿冒精度不受影响——"周杰伦-"折算后仍是"周杰伦-",
// 跟"周杰伦"依旧不相等。
//
// 变音也折叠(foldDiacritics,同 normLoose):「Beyoncé」对「Beyonce」、「Elley Duhé」对「Elley Duhe」是同一个人。
// 折完仍然逐字节比,不碰标点,防仿冒的精度不变。「々」按前一个字展开(foldIterationMark):中文曲库把「水樹奈々」写成「水树奈奈」。
// 挨着汉字、假名、谚文的空白和「&」两边的空白不算(artistSpacingKey),最后一档去掉再比。
func artistMatches(a, b string) bool {
	na, nb := artistMatchKey(a), artistMatchKey(b)
	if na == "" || nb == "" {
		return false
	}
	if na == nb {
		return true
	}
	// 两边都是「角色(CV:声优)」署名时只看 cvCreditsShareSinger:同一位声优唱的另一个角色、同一个角色换了声优、
	// 同一团体的另几位成员都不算同一组演唱者,下面去括号只比角色名那一档会把后两种对上。见 09 章决策 173。
	if ca, ok := parseCVCredit(na); ok {
		if cb, ok := parseCVCredit(nb); ok {
			return cvCreditsShareSinger(ca, cb)
		}
	}
	if pa := artistCreditParts(na); len(pa) >= 2 {
		for _, part := range pa {
			if part == nb {
				return true
			}
		}
		// 逐段相等之外再放一档:连续若干段拼回去也算(人名自身含分隔符的情况),
		// 见 artistCreditRunMatches。
		if artistCreditRunMatches(na, nb) {
			return true
		}
	}
	if pb := artistCreditParts(nb); len(pb) >= 2 {
		for _, part := range pb {
			if part == na {
				return true
			}
		}
		if artistCreditRunMatches(nb, na) {
			return true
		}
	}
	// 去括号别名兜底(举例「聪明不聪明」):YouTube Music 给的艺人字段是
	// "丁世光(Dean Ting)"——主名字后面括号里跟一个外文别名/罗马字/艺名,本地标签只有
	// "丁世光",逐段比较(上面两档)永远对不上,因为这整串根本没有 artistCreditParts 认的
	// 分隔符、切不开。lyricTitleAccepted 早就对标题做同样的事(stripParens 再比),这里补
	// 上艺人这边对应的同一条规则。
	//
	// 只在去括号后**确实变了**且**非空**才递归比一次,防止无括号输入原地死循环(stripParens
	// 对无括号串是恒等函数)。不会重新打开防仿冒的老洞:仿冒特征是"尾随分隔符切不出第二段"
	// (如"周杰伦-"/"周杰伦、"),跟括号别名是两种形状——括号内容是同一个人的补充说明(外文名/
	// 罗马字),不是伪装成另一个人的诱饵;这正是括号在 lyricTitleAccepted 里已经被同等信任的
	// 理由,这里只是把同一份信任延伸到艺人名。
	//
	// 这一处只认半角括号(stripHalfWidthParens),不跟 stripParens 一起扩到全角:QQ 给韩国艺人的
	// 署名常写成「Jennie（제니）」,放它进严格档之后,时长未知时专辑名更像的另一版本会顶掉正确的那条
	// (金标 ko-fallen-angel-qq)。全角括号那次修的是歌名里的版本限定词,艺人这边的口径没动。
	if sa := stripHalfWidthParens(na); sa != na && sa != "" && artistMatches(sa, nb) {
		return true
	}
	if sb := stripHalfWidthParens(nb); sb != nb && sb != "" && artistMatches(na, sb) {
		return true
	}
	// 「角色(CV:声优)」写明了谁在唱:拆出来的每一位声优、每一个角色再各比一次(全角括号也认),见 cvCreditNames。
	for _, n := range cvCreditNames(na) {
		if artistMatches(n, nb) {
			return true
		}
	}
	for _, n := range cvCreditNames(nb) {
		if artistMatches(na, n) {
			return true
		}
	}
	// 「译名 (原名)」「角色 (声优)」:括号里的名字也各比一次,见 parenAliasNames。
	if ia := parenAliasNames(na); ia != "" && artistMatches(ia, nb) {
		return true
	}
	if ib := parenAliasNames(nb); ib != "" && artistMatches(na, ib) {
		return true
	}
	// 只差挨着汉字、假名、谚文的空白或「&」两边的空白:去掉再整套比一次,见 artistSpacingKey。
	if sa, sb := artistSpacingKey(na), artistSpacingKey(nb); sa != na || sb != nb {
		return artistMatches(sa, sb)
	}
	return false
}

// artistCreditRunMatches reports whether needle 作为**分隔符界定的连续片段**出现在 hay
// 里。两个参数都要求调用方已经归一化(小写、去首尾空白)。
//
// 为什么需要它:artistCreditParts 按分隔符把合credit 串切段,而 `/` 既是常见分隔符、
// 又可能是**人名自身的一部分**(K/DA、AC/DC)。"K/DA/Madison Beer/(G)I-DLE/Jaira Burns"
// 切出来是 ["k" "da" "madison beer" "(g)i-dle" "jaira burns"] —— `"k/da"` 永远不是其中
// 任何一段,于是 artistMatches("K/DA", 那一串) 是 false:**真正的歌手过不了闸,而一个
// 根本不存在的"K"反而能过**。
//
// 实际后果:「联网搜索候选歌词」用播放器给的完整歌手串只搜到两条候选,手工截短成
// "K/DA" 之后变成三条——采纳条件里有 artistMatches 的源,返回的 artist_name 正是
// "K/DA" 时,哪怕 API 把正确那条返回了也会被原地拒掉;而且 netease/lrclib 两条本来
// 就找得到的候选也因为歌手项没拿到分、各低了整 100 分,导致 app 退而用了没有逐字
// 时间轴的那份。
//
// 把"连续若干段拼回去"也算一种匹配就补上了这个洞:`k/da` 正是 [k, da] 这两段按原分隔符
// 拼回去的结果,也就是 hay 里一个分隔符界定的片段。
//
// 判据**不能**退化成任意子串匹配:那样 "an" 会命中 "anna"、"da" 会命中 "dave"。
// 要求命中处两侧要么是字符串边界、要么(跳过空白之后)紧邻一个分隔符 —— 这正是
// "整段或整几段"的含义。
//
// 调用方必须保留 `len(parts) >= 2` 那道守卫,不能把这个函数单独拿出来用:
// artistMatches("周杰伦", "周杰伦、") 现在是 false,而那是**故意的** —— 网易云出现过
// 艺人字段就是 "周杰伦、" 的仿冒条目,尾随分隔符本身就是仿冒特征(见 artistCreditParts
// 和 neteaseImpersonatorRiddenArtists 的注释)。少了那道守卫,这条防线会被顺手拆掉。
func artistCreditRunMatches(hay, needle string) bool {
	if hay == "" || needle == "" || len(needle) > len(hay) {
		return false
	}
	for off := 0; off+len(needle) <= len(hay); {
		i := strings.Index(hay[off:], needle)
		if i < 0 {
			return false
		}
		i += off
		if artistCreditBoundaryBefore(hay[:i]) && artistCreditBoundaryAfter(hay[i+len(needle):]) {
			return true
		}
		off = i + 1
	}
	return false
}

// artistCreditBoundaryBefore:命中处左侧要么只剩空白(等于字符串开头),要么最后一个
// 非空白字符是分隔符。空白本身**不算**边界 —— 否则 "the" 会命中 "the revolution"。
func artistCreditBoundaryBefore(s string) bool {
	s = strings.TrimRight(s, " \t")
	if s == "" {
		return true
	}
	r, _ := utf8.DecodeLastRuneInString(s)
	return isArtistCreditSep(r)
}

// artistCreditBoundaryAfter:同上,方向相反。
func artistCreditBoundaryAfter(s string) bool {
	s = strings.TrimLeft(s, " \t")
	if s == "" {
		return true
	}
	r, _ := utf8.DecodeRuneInString(s)
	return isArtistCreditSep(r)
}

// lyricArtistWithoutThe 去掉歌手名开头的冠词「The 」,只在剩下的至少两个词时去(「The Jackson 5」→「Jackson 5」);
// 剩一个词的不去:单个常见词去掉变音符号之后,容易跟别的歌手撞成同一个名字。别的原样返回。见 09 章决策 146。
func lyricArtistWithoutThe(s string) string {
	t := strings.TrimSpace(s)
	if len(t) <= len("the ") || !strings.EqualFold(t[:len("the ")], "the ") {
		return s
	}
	if rest := strings.TrimSpace(t[len("the "):]); len(strings.Fields(rest)) >= 2 {
		return rest
	}
	return s
}

// lyricSourceArtistMatches 是**歌词源候选采纳闸**专用的歌手匹配:在 artistMatches 之上
// 多放一档"两侧都是多人合credit 时,拆段后有任意一段相等即通过"。
//
// 为什么需要它——举例(「wherever u r」):本地标签 "UMI & 金泰亨" 查酷狗,
// 服务端召回其实是成功的——正主排第 1、署名 "UMI、V"——却被 artistMatches 原地拒掉:
// 它只做"一方的段 == 另一方整串"和连续段拼回,两侧**各自**拆段后的交集(umi 明明两边
// 都有)永远不被比较;连纯英文 "UMI & V" 对 "UMI、V" 都过不了(分隔符不同,整串不等、
// 段对整串也不等)。跨服务的合唱署名本来就会换分隔符、换合作者的语言写法(V 与 金泰亨),
// 要求整串对上等于要求两边曲库用同一套署名习惯。
//
// 只用在歌词候选的采纳闸(kugou/qq strict 档/lrclib search),**不替换**
// artistMatches 本身——后者还服务于身份判定/防仿冒(nameOnlyMatch、canonical 统一
// 拼写),那些场景放宽会扩大仿冒面。防仿冒守卫在这里同样保留:交集档要求**两侧都**
// 真正切出 ≥2 段(artistCreditParts 的 len<2 约定),"周杰伦、"这种尾随分隔符的仿冒
// 写法只切出 1 段,永远进不了交集档;段与段之间仍是字节相等(小写/去空白/toSimplified
// 折算繁简后),不做 normLoose 那样的标点剥离/子串,"周杰伦-" 冒充 "周杰伦" 的老洞不会
// 被重新打开。
func lyricSourceArtistMatches(candidate, query string) bool {
	if artistMatches(candidate, query) {
		return true
	}
	// 两边都是 CV 署名时 artistMatches 的判决就是结论,下面按段求交集会让同一团体的另几位成员对上。
	if isCVCredit(candidate) && isCVCredit(query) {
		return false
	}
	// 冠词「The」一侧有、一侧没有(本地「Jackson 5」对源里「The Jackson 5」),见 lyricArtistWithoutThe。
	if c, q := lyricArtistWithoutThe(candidate), lyricArtistWithoutThe(query); (c != candidate || q != query) && artistMatches(c, q) {
		return true
	}
	pc, pq := artistCreditParts(foldDiacritics(candidate)), artistCreditParts(foldDiacritics(query))
	if len(pc) < 2 || len(pq) < 2 {
		return false
	}
	for _, c := range pc {
		for _, q := range pq {
			if artistSpacingKey(c) == artistSpacingKey(q) {
				return true
			}
		}
	}
	return false
}

const (
	// lyricRecordingTriangleDurationTolerance:三角验证对时长吻合度的要求(1%)。
	// 比打分层的 durationFitTolerance(25%)严 25 倍,因为量的根本不是同一样东西:
	// 打分层量"LRC 末句时间戳 vs 曲长"(被前奏/尾奏/返场系统性带偏,必须宽松),这里量
	// 两边**各自自报的曲目时长**——同一次录音跨平台只会差在取整。实测本案例
	// 119.213(Apple) vs 119.21(网易云/酷狗),ratio 0.0000252。
	lyricRecordingTriangleDurationTolerance = 0.01
	// lyricRecordingTriangleAlbumWidthRatio:专辑名只是"宽松包含"(albumScore=100)而非
	// 逐字相等时,额外要求候选专辑名归一后的长度不低于本地专辑名的这个比例。
	// 为什么需要:albumScore 的包含档对**短通用串**几乎免检——实测同一批酷狗搜索结果里
	// 「炸小肉丸 / album="周杰伦" / 62s」也拿到 100 分(「周杰伦」正好是「周杰伦地表最强
	// 世界巡回演唱会live」的子串),真正挡住它的只有时长那一条。加这道长度可比性要求,
	// 把"抄一个短热词当专辑名"排除掉,别让整条防线单靠时长撑着。
	lyricRecordingTriangleAlbumWidthRatio = 0.6
)

// lyricRecordingTriangleMatches 是歌手闸之外的**第二条歌词候选采纳依据**:歌手名跨平台
// 对不上,但"标题逐字同名 + 专辑对得上 + 时长紧密吻合"三者同时成立时,判定为同一次录音。
//
// 为什么需要它:歌手署名的跨平台分歧不止"换分隔符 / 换合作者语言
// 写法"那两类(它们已由 lyricSourceArtistMatches 的段集交集档吃掉),还有一类是**同一个人
// 的不同称呼**——艺名与本名、乐队名与成员名,而且中文署名经常连分隔符都没有。案例:Apple
// Music 把《周杰伦地表最强世界巡回演唱会 (Live)》第 14 首「枫+退后+搁浅 (Live)」署名成
// 「南拳妈妈弹头」(乐队名和成员名直接粘在一起),而网易云/QQ/酷狗三家都署名「宋健彰」
// (弹头的本名)。artistCreditParts 对这两串都只切出 1 段(isArtistCreditSep 只认
// / 、 & , ，五个字符,这里一个都没有),段集交集档的 len>=2 前置条件不成立;
// artistAliasTable 没这条;MusicBrainz 那两条路(中文别名 / 主名)实测都返回空。
// 于是三个**明明有这首歌**的源全部在闸门原地把正主拒掉,整首歌零候选——酷狗那条更是
// 已经排在搜索结果第 1 位、时长 119 与本地逐位吻合、还带 YRC 逐字。
//
// 为什么这不是把 netease pick() 当年刻意删掉的 byAlbum 兜底装回来:那条被删的理由是
// "专辑名字段能被仿冒号无成本抄成任意值"(见 netease.go:resolveNeteaseInfo 里 pick 的
// 注释)。这里多要两样仿冒号抄不动的东西——
//   - **时长**必须落在 1% 以内。专辑名是一个可以随手填的字符串,时长是音频本身的属性;
//   - 标题必须**逐字同名**,不接受 lyricTitleAccepted 的剥括号档/双语档(那两档本身就是
//     放宽,跟"歌手名不可信"叠加就是双重放宽)。
//
// 并且这条档位**只放行歌词候选,绝不放行身份/封面** —— 沿用
// withholdImpersonatorRiddenIdentity 那次确立的分层:歌词按曲目挂在各家的歌词库上,跟
// "这条曲目记录是谁传的"是两回事;而歌词候选另有一整套跟来源无关的防线(标题闸 +
// 版本限定词 -600 + 时长 -700/-500 + 语言闸 + creditOnly 闸 + 跨源共识),错版本在打分层
// 就会掉下去。
//
// 绝不可用于 netease 的 pick() / nameOnlyMatch / qqCoverFallback —— 那三处判的是
// **身份**(封面给谁、canonical_artist 写谁、链接指向谁),在那里放宽等于直接采信仿冒号的
// 署名,正是当年删掉 byAlbum 兜底要防的东西。
//
// 也不参与打分:artist 从来不是 scoreLyricCandidateDetailed 的输入项(14 个 scoreTerm
// 里没有歌手项),所以放宽歌手闸不需要 lyricsScoringVersion +1。
func lyricRecordingTriangleMatches(candTitle, candAlbum string, candDurationSecs float64,
	localTitle, localAlbum string, localDurationSecs float64) bool {
	// ① 标题:逐字同名(本地歌名带编号时见 lyricTitleSameName)。
	if normLoose(candTitle) == "" || normLoose(localTitle) == "" || !lyricTitleSameName(candTitle, localTitle) {
		return false
	}
	// ② 时长:两边都得有,且差在容差内。这是仿冒号抄不动的那一样,整条防线的主力。
	if candDurationSecs <= 0 || localDurationSecs <= 0 {
		return false
	}
	if math.Abs(candDurationSecs-localDurationSecs)/localDurationSecs > lyricRecordingTriangleDurationTolerance {
		return false
	}
	// ③ 专辑:本地没有专辑标签就无从判断"对不对版",一律不给这条档位(跟
	// preferAppleCoverOverNetease 里"本地没有专辑标签时这条例外一律不生效"同一个理由)。
	if strings.TrimSpace(candAlbum) == "" || strings.TrimSpace(localAlbum) == "" {
		return false
	}
	switch sc := albumScore(candAlbum, localAlbum); {
	case sc >= 200: // 归一后逐字相等,最强证据
	case sc >= 100: // 宽松包含 → 追加长度可比性要求
		// 必须**双向**比(对抗性复核订正)。原来写的是
		// `nca < ratio*nla`,只约束了「本地 ⊇ 候选」那半边;一旦是「候选 ⊇ 本地」
		// (nca ≥ nla),判据恒真、一件东西都拦不掉 —— 而那半边恰恰是巡演/合辑/精选/Live
		// 专辑那一整类。实测:本地专辑 "Editorial"(9 rune)对候选
		// "one-man tour 2021-2022 -Editorial-@さいたまスーパーアリーナ"(62 rune)宽度比 6.9,
		// 老写法照过,于是三角档拒掉了对版的单曲行、选中了巡演 Live 专辑那一行。
		// 改成 min/max 之后两个方向同一把尺子。
		nca, nla := utf8.RuneCountInString(normLoose(candAlbum)), utf8.RuneCountInString(normLoose(localAlbum))
		lo, hi := min(nca, nla), max(nca, nla)
		if hi == 0 || float64(lo) < lyricRecordingTriangleAlbumWidthRatio*float64(hi) {
			return false
		}
	default: // 只有 albumTokens 重叠(<100)不够格
		return false
	}
	// ④ 版本限定词冲突(live/demo/remix 等)一律否决:这条档位专治"同一次录音、署名写法
	// 不同",不是拿来跨版本认亲的。
	return !versionTagsMismatch(localTitle, localAlbum, candTitle, candAlbum)
}

// lyricRecordingTriangleMatchesGuarded 是 lyricRecordingTriangleMatches 外加一道:候选的专辑名就是歌名
// (单曲;去掉单曲 / EP 标记后比,标记见 trimSingleOrEPMarker)时,专辑对得上证明不了是同一张发行,同名翻唱单曲时长碰巧在
// 1% 以内就会混进来;这时还要两边歌手名归一后一个包含另一个(「A B」对「AB」、「前缀A」对「A」)。
// 网易云、汽水、Apple Music、酷狗的歌手闸兜底都用它。见 09 章决策 141、184、452。
func lyricRecordingTriangleMatchesGuarded(candTitle, candAlbum, candArtist string, candDurationSecs float64,
	localTitle, localAlbum, localArtist string, localDurationSecs float64) bool {
	if !lyricRecordingTriangleMatches(candTitle, candAlbum, candDurationSecs, localTitle, localAlbum, localDurationSecs) {
		return false
	}
	if normLoose(trimSingleOrEPMarker(candAlbum)) != normLoose(candTitle) {
		return true
	}
	short, long := normLoose(candArtist), normLoose(localArtist)
	if utf8.RuneCountInString(short) > utf8.RuneCountInString(long) {
		short, long = long, short
	}
	return utf8.RuneCountInString(short) >= 2 && strings.Contains(long, short)
}

// featCreditSepRe 匹配歌手串里词级的 feat 类分隔("feat."/"feat"/"ft."/"ft"/
// "featuring",大小写不敏感,可带一个左括号)。只收这几个词:它们作为艺名成分几乎
// 不存在,而 "with"/"x" 都是真实艺名的常见组成部分(Sleeping With Sirens、Charli xcx),
// 收进来会把单一乐队名错砍成半截。 这套词级切分**只用于生成检索变体**
// (lyricPrimaryQueryArtist),不并入 isArtistCreditSep——那份 rune 级分隔符集被
// artistMatches/防仿冒判定共用,动它会改变身份判定语义。
var featCreditSepRe = lazyRE(`(?i)\s*[(（]?\s*\b(?:feat\.|feat\b|ft\.|ft\b|featuring\b)`)

// isCJKScriptRune 判断一个字符属不属于 CJK 书写系统(汉字 / 平假名 / 片假名 / 谚文)。
// applecatalog.go 的 containsCJKScript 复用它,两处判据必须是同一份。
func isCJKScriptRune(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) ||
		unicode.Is(unicode.Katakana, r) || unicode.Is(unicode.Hangul, r)
}

// cjkSpaceStripped 把**两侧都是 CJK 字符**的空白去掉,别处的空白原样保留;整串没有这种
// 空白时返回空串(= 没有变体可言,跟 lyricPrimaryQueryArtist 的既有口径一致)。
//
// 举例:伊藤美奈子《雨のメヌエット》(专辑 TENDERLY),带空格时**九个源零候选**;
// 把歌手名的空格去掉成「伊藤美奈子」再搜,网易云立刻给出完整候选 —— 日文原词 + 中文译文
// + 逐行罗马音,score 379(行数 29 + 专辑精确 150 + 标题精确 120 + 译文 50 + 罗马音 30),
// 自报时长 208.027 对本地 207。**Apple Music 对日文人名普遍写「姓 名」(带空格),而中文
// 平台曲库写「姓名」(无空格)** —— 跟「中文平台的现场专辑普遍叫 XX演唱会 而不加括号」
// (albumHasCJKLiveMarker)是同一类系统性命名形态差异,不是版本差异、也不是身份差异。
//
// **只去 CJK与CJK 之间的空白,不动别处**:拉丁名的词间空格是分词必需的("The Beatles"
// 去掉空格就没人认了),而 CJK 本来没有词间空格 —— 依据跟 segmentVersionTags 头注里那句
// 「中文词本来就没有词间空格可去」是同一条。首尾空白也不动(prev/next 取不到字符时是
// 零值 rune,不是 CJK),那是 TrimSpace 的活。
//
// **为什么不复用 hanOnlyPortion**:那条第一道闸是「整串必须**同时**含拉丁字母和汉字」
// (它治的是 "Gary 曹格" 这种英文名+中文名拼接),「伊藤 美奈子」没有拉丁字母、当场返回空;
// 而且它取「最长连续汉字段」,对这个形态会返回「美奈子」(3 字 > 伊藤的 2 字)、**把姓丢掉**。
//
// **为什么不能挂进 retryArtistIdentities**:那条路的去重是 `normLoose` 口径,而
// normLoose 只保留字母和数字、**空格本来就被它丢掉**(实测 `normLoose("伊藤 美奈子")` 与
// `normLoose("伊藤美奈子")` 逐字节相同),所以去空格变体在那套去重里跟原名完全同形、会被
// seen 直接吞掉;dedupeArtistIdentities 同一个口径,吞第二遍。这个变体只能落在**构造检索
// 词**那一层,不能落在「换个身份再搜」那一层 —— 它不是另一个身份,是同一个身份对外查询时
// 该用的写法。
func cjkSpaceStripped(s string) string {
	runes := []rune(s)
	out := make([]rune, 0, len(runes))
	dropped := false
	for i, r := range runes {
		if !unicode.IsSpace(r) {
			out = append(out, r)
			continue
		}
		// 往两侧找最近的非空白字符,两边都是 CJK 才丢掉这一段空白。
		var prev, next rune
		for j := i - 1; j >= 0; j-- {
			if !unicode.IsSpace(runes[j]) {
				prev = runes[j]
				break
			}
		}
		for j := i + 1; j < len(runes); j++ {
			if !unicode.IsSpace(runes[j]) {
				next = runes[j]
				break
			}
		}
		if isCJKScriptRune(prev) && isCJKScriptRune(next) {
			dropped = true
			continue
		}
		out = append(out, r)
	}
	if !dropped {
		return ""
	}
	return strings.TrimSpace(string(out))
}

// lyricPrimaryQueryArtist 从多人合credit 的歌手串里取出首歌手,作为歌词检索的**查询
// 变体**(不是身份改写)。不是多人合credit(切不出第二段、也没有 feat 类分隔)时返回
// 空串,表示没有变体可言。返回值只该用来发检索请求和过各源的采纳闸,**绝不能**回写
// canonical_artist / 展示字段——把 "A & B" 缩窄成 "A" 正是那次回归
// (project_nowplaying_canonical_artist_multi_credit_regression)的形态。
//
// 为什么值得存在:LRCLIB 的 artist_name 是服务端结构化匹配,
// "UMI & 金泰亨" 直接 404,"UMI" 就能回 20 条;网易云对不同歌手串会选中不同版本的
// 条目。闸门层的坑由 lyricSourceArtistMatches 补,召回层的坑只能换检索词。
func lyricPrimaryQueryArtist(artist string) string {
	trimmed := strings.TrimSpace(artist)
	if trimmed == "" {
		return ""
	}
	base := trimmed
	if loc := featCreditSepRe.FindStringIndex(base); loc != nil {
		base = strings.TrimSpace(base[:loc[0]])
	}
	primary := strings.TrimSpace(firstCreditedArtist(base))
	// primary 为空(整串就是 "FT Island" 这类被 feat 词误伤的名字被砍空)或跟原串
	// 规整后没差别(本来就是单人)都算"合credit 拆不出变体" —— 但还有一种变体是
	// normLoose **看不见**的:CJK 姓名之间的空格(见 cjkSpaceStripped 头注)。
	// 退回去试它,仍然没有就照旧返回空串。
	if primary == "" || normLoose(primary) == normLoose(trimmed) {
		return cjkSpaceStripped(trimmed)
	}
	// 合credit 切出了首歌手,顺带也把它的 CJK 姓名空格去掉(「伊藤 美奈子 & 某某」
	// 切出的仍是带空格的「伊藤 美奈子」)。空格是召回杀手,优先试无空格那个写法;
	// 带空格的原写法由 retryArtistIdentities 那一轮的别名继续兜。
	if stripped := cjkSpaceStripped(primary); stripped != "" {
		return stripped
	}
	return primary
}

// artistAliasTable 是"已知英文/罗马化艺名 → 本库常用中文名"的手工对照表。
//
// 只保留通用机制(canonicalArtistViaMusicBrainz/cachedQQArtistCanonicalName,见
// resolveGenericArtistCanonicalName 头注)覆盖不了、或会给出错误答案的六条残留案例——
// 能靠通用机制查到且结果正确的都已删表交给通用机制处理。这两条通用机制(MusicBrainz +
// QQ)对这六条有的查不到/帮不上,有的更危险——会**直接给出错误答案**(david tao 在
// MusicBrainz 上会排到一个无关的德国音乐人头上,不过那条本身返回空、QQ 能正常接手;真正会让
// resolveGenericArtistCanonicalName 提前止步于错误答案的是 lexie liu 和 wanting,见各自
// 条目注释)——只能继续手工登记,而且这张表必须排在通用机制**前面**查,不能只当兜底:
var artistAliasTable = map[string]string{
	// 洪佩瑜是相对小众的歌手,MusicBrainz 搜不到、QQ 歌手搜索建议对"Pei-yu Hung"/
	// "Pei Yu Hung"这几种写法也都是空结果——不是查错,是两边索引都没有这个人。
	"pei-yu hung": "洪佩瑜",
	// 这条不是"罗马化→中文"问题,是同一个日本歌手两种**都合法**的汉字/片假名写法要折成
	// 项目里统一用的那个:QQ 的歌手搜索建议原样把"宇多田光"这四个字弹回来,不会主动
	// 帮忙换成"宇多田ヒカル"(项目里唱片/曲目标签实际用的写法)——这本来就不是"查一个
	// 不认识的名字",通用查询天然不适用。
	"宇多田光": "宇多田ヒカル",
	// 危险案例,不是"查不到"这么简单:QQ 歌手搜索建议对"Wanting"给出的第一条是
	// "婉婷"——查证过是**另一个人**(QQ 上一位跟"婉婷/杨炆"合唱的无关歌手),真正的
	// 曲婉婷反而是第二条。qqArtistCanonicalName 只信第一条建议(理由见其头注,躲另一个
	// 更危险的反例),所以这条必须靠手工表**在通用机制之前**拦下来,否则会把错误答案
	// 当成确定结果。
	"wanting": "曲婉婷",
	// "utada"/"hikaru utada" 这两种写法 MusicBrainz 的 canonicalArtistViaMusicBrainz 都
	// 查不到——country=JP,不在 chineseSpeakingCountries 白名单里(这道门槛不能为了
	// 这一个人放松,否则会重新放行 Michael Jackson 那个误判,见
	// pickChineseAlias 头注)。musicBrainzArtistAliases(retryArtistIdentities 用的那条
	// 更宽松的查询)倒是查得到完整别名列表,但那份返回值没有 country/locale 信息,不能
	// 直接拿来当展示名用(会重新引入 Michael Jackson 那个误判,见
	// resolveGenericArtistCanonicalName 头注)。QQ 音乐这边,"Hikaru Utada"第一条建议是
	// "Utada"本身(不含汉字,查不到),"utada"独立查也是同样结果。两种写法都要手工登记。
	"utada":        "宇多田ヒカル",
	"hikaru utada": "宇多田ヒカル",
	// 危险案例,跟"wanting"同一类问题但**发生在更前面的一步**:
	// canonicalArtistViaMusicBrainz("Lexie Liu") 直接返回非空的"刘昱妤"——跟刘柏辛完全
	// 是两个人(MB 对这个查询词的身份识别本身查错了,不是置信度不够查不到)。
	// resolveGenericArtistCanonicalName 一旦 MusicBrainz 给出非空结果就直接采纳、不会
	// 再往下试 QQ(QQ 那边其实查得到正确的"刘柏辛Lexie"),所以这条也必须靠手工表在
	// MusicBrainz 之前拦下来。
	"lexie liu": "刘柏辛",
}

// hanOnlyPortion 从"英文名+中文名"拼接的混合标签(如"Gary 曹格")里,抽出连续汉字段里
// 最长的一段,当作这个人真正的中文名来试。
//
// 只在整串**同时含有拉丁字母和汉字**时才生效——纯中文的合唱串(比如"陶喆和盧廣仲")不
// 归这条管,那是"和/、/&这类连接词"问题,已经由 normalizeArtistCreditHanAnd 处理;这里
// 处理的是不同的问题:同一个人的名字被英文昵称/艺名和中文本名拼在一起,不是两个人被
// 连接词接在一起。取最长连续汉字段而不是"第一段"或"整串汉字"——万一将来遇到"英文A 中文B
// 英文C 中文D"这种更复杂的拼法,最长的那一段通常就是真正的本名(短的更可能是修饰词,
// 比如英文名本身音译出来的零星汉字)。长度需要 ≥2(复用 slashHeadPlausible 同一条
// "像不像名字"阈值)才认为是一个名字,单字(比如英文名恰好音译出一个汉字)不算数。
func hanOnlyPortion(s string) string {
	hasASCII, hasHan := false, false
	for _, r := range s {
		if isASCIILetter(r) {
			hasASCII = true
		}
		if unicode.Is(unicode.Han, r) {
			hasHan = true
		}
	}
	if !hasASCII || !hasHan {
		return ""
	}
	runes := []rune(s)
	bestStart, bestLen := -1, 0
	curStart, curLen := -1, 0
	flush := func() {
		if curLen > bestLen {
			bestStart, bestLen = curStart, curLen
		}
		curLen = 0
	}
	for i, r := range runes {
		if unicode.Is(unicode.Han, r) {
			if curLen == 0 {
				curStart = i
			}
			curLen++
		} else {
			flush()
		}
	}
	flush()
	if bestLen < 2 {
		return ""
	}
	return string(runes[bestStart : bestStart+bestLen])
}

// retryArtistIdentities 给出"第一轮没查到可用候选时,还值得换个名字再搜一遍"的歌手名,
// 按可信度排序、去重、不含原名。
//
// 在此之前重试只认 artistAliasTable 那 5 条手工登记 —— 而
// canonicalArtistViaMusicBrainz 早就在为每个非中文歌手查 MusicBrainz 的中文名了,查到的
// 结果却只写进 CanonicalArtist 这个展示字段,**从不回喂检索**(全仓唯一调用点是
// enrich.go 里那一处赋值)。也就是说:我们手上明明有"这位歌手在中文曲库里叫什么",却还是
// 拿英文名去网易云/QQ 搜,搜不到就算了。
//
// 不再额外查 knownArtistAlias(artistAliasTable 那张手工表)。退休
// 理由:它在这里只是"方大同 与 Khalil Fong"这类问题的**单向**(英文 → 常用名)手工
// 补丁,而 musicBrainzArtistAliases(下面这条)双向通用、对任何歌手都生效(实测验证
// 过,不是推断),这张表在这条路径上纯属冗余。
//
// 补充第三条(cachedQQArtistCanonicalName):MusicBrainz 两条路径合起来仍有
// 真实缺口——查不到(李荣浩/窦靖童等十余位)或者查错成另一个同名艺人(david tao 被排到
// 一个无关的德国音乐人头上、lexie liu 被认成"刘昱妤")。QQ 音乐自己的歌手搜索建议对
// "罗马化名字→中文艺人"这个场景本来就是量身做的,实测同一批人绝大多数都能查对,包括
// 上面两个 MusicBrainz 查错人的案例——加上它之后,artistAliasTable 这张手工表在
// canonical_artist 展示名解析链路(resolveTrackEnrichment)和 Top 歌手榜身份归并两处
// 也不再需要,已经改成统一走 resolveGenericArtistCanonicalName(musicbrainz.go),表
// 本身缩到只剩两条通用机制都覆盖不了的真实残留案例,见 artistAliasTable 头注。
//
// 退休/改用通用机制的代价:对这批歌手,重试第一次会比查表多打几次真实网络请求。
// musicBrainzArtistAliases/cachedQQArtistCanonicalName 各自按歌手持久化
// 缓存(mbPrimaryNameCache/qqArtistNameCache,查到即落盘、跨进程重启依然命中),所以
// 这个代价只在**每台机器第一次**真正撞上这位歌手时付一次,此后是零网络请求——包括
// "歌词管理"手动搜索这种每次都是全新进程的场景。
func retryArtistIdentities(ctx context.Context, artist string) []string {
	return identityNames(retryArtistIdentitiesWithOrigin(ctx, artist))
}

// retryArtistIdentitiesWithOrigin 跟 retryArtistIdentities 给出同样的名字、同样的顺序,每个名字另带出处
// (lyricQueryOrigin*):别名轮把它记进查询记录,「解析决策」里能看出这个名字是 CV 解析、MusicBrainz 还是别的
// 哪一路给的。
func retryArtistIdentitiesWithOrigin(ctx context.Context, artist string) []artistIdentity {
	seen := map[string]bool{normLoose(artist): true} // 原名不必再搜一遍
	var out []artistIdentity
	add := func(s, origin string) {
		s = strings.TrimSpace(s)
		if s == "" {
			return
		}
		k := normLoose(s)
		if seen[k] {
			return
		}
		seen[k] = true
		out = append(out, artistIdentity{name: s, origin: origin})
	}
	// 第零条(纯本地字符串操作、不发网络请求,排最前面):"英文名+中文名"
	// 拼接的混合标签(如 Apple Music 常见的"Gary 曹格")——举例:曹格《Superman》专辑
	// "妳是我的寶貝",本地标签"Gary 曹格"八个源全部搜不到;单独查"曹格"四个源立刻命中,
	// 分数都在 1100+。这类标签是"一个人的英文名+中文名拼在一起",不是"和/、/&这类合唱
	// 连接词"(那些已经由 normalizeArtistCreditHanAnd 处理),歌词源通常只按纯中文名或
	// 纯英文艺名索引,两种都不认这种拼接写法。见 hanOnlyPortion 头注。
	if cv := cvRetryIdentities(artist); len(cv) > 0 {
		// CV 署名(「角色(CV:声优)」)换成写明的声优、一起署名的团体,不跑 hanOnlyPortion:「CV」两个拉丁字母会让它
		// 当成「英文名+中文名」,取出来的是半截角色名或姓氏。见 cvRetryIdentities。
		for _, id := range cv {
			add(id.name, id.origin)
		}
	} else {
		add(hanOnlyPortion(artist), lyricQueryOriginHanPortion)
	}
	// 第零点五条(同样是纯本地、零请求,所以跟上一条一起排在所有网络
	// 查询前面):这台机器上同一个歌手的**别的**歌成功解析时,源那边把他署成什么名——
	// 覆盖"这位歌手在线上全部落空,但本机缓存里同一个人的另一首歌已经采纳过候选"的场景
	// (如王子(=Prince)《1999 (Edit)》,答案就躺在同一个「王子」另外两首歌的候选署名
	// "Prince" 里)。判据从严、结果定序,完整理由见 learnedSourceArtistAlias 头注;正在重搜的那一条不给自己作证
	// (withLearnedAliasSelf)。
	add(learnedSourceArtistAlias(artist, learnedAliasSelfFrom(ctx)), lyricQueryOriginLearned)
	// YouTube Music 登记的原名(ctx 上挂着这首的 videoId 时,Kaset 放的歌):界面是中文时一部分西方歌手报成本地化
	// 译名(「菲尔·科林斯」),各源都按原名收录。署名里有非拉丁文字才问,见 ytmusiccredit.go。
	if id := youTubeMusicVideoIDFrom(ctx); id != "" && hasNonLatinLetter(artist) {
		add(ytmusicEnglishCredit(ctx, kasetAudioVideoIDFor(id)).artist, lyricQueryOriginYTMusic)
	}
	add(canonicalArtistViaMusicBrainz(ctx, artist), lyricQueryOriginMBChinese)
	// 第二条:MB 上这位歌手的其它已登记写法(不只给一个主名)。第一条是"中文名"取向
	// —— 只在中文圈艺人身上出结果 —— 而"本名 与 艺名"(Abel Tesfaye 与 The Weeknd)、
	// "国际艺名 与 中文常用名反过来查"(方大同 与 Khalil Fong)跟中文与否无关,靠这条
	// 通用查询兜底,不需要事先手工登记——见 musicBrainzArtistAliases 头注,里面详细
	// 写了方大同这一例踩过的坑(搜到的"主名"字面上跟本地标签相同不代表没有别的候选)。
	//
	// 顺序与取舍见 orderMBAliasesForRetry:主名打头,换了文字的写法在前、同文字的变体拼法在后,
	// 歌词源认不得的文字系统不收。
	for _, alt := range orderMBAliasesForRetry(musicBrainzArtistAliases(ctx, artist), artist) {
		add(alt, lyricQueryOriginMBAlias)
	}
	// 第三条:QQ 音乐自己的歌手搜索建议(cachedQQArtistCanonicalName,
	// 见其头注)——覆盖前两条 MusicBrainz 路径查不到、或者查错成另一个同名艺人的场景
	// (david tao/lexie liu 实测案例)。
	add(cachedQQArtistCanonicalName(ctx, artist), lyricQueryOriginQQArtist)
	return out
}

// artistIdentity:换名重查用的一个名字和它的出处(lyricQueryOrigin*)。
type artistIdentity struct {
	name, origin string
}

// String 给日志用:「名字(出处)」,没有出处时只有名字。
func (id artistIdentity) String() string {
	if id.origin == "" {
		return id.name
	}
	return id.name + "(" + id.origin + ")"
}

// identitiesFrom:一组同一个出处的名字。
func identitiesFrom(names []string, origin string) []artistIdentity {
	out := make([]artistIdentity, 0, len(names))
	for _, n := range names {
		out = append(out, artistIdentity{name: n, origin: origin})
	}
	return out
}

// identityNames:只要名字;没有名字时为 nil。
func identityNames(ids []artistIdentity) []string {
	if len(ids) == 0 {
		return nil
	}
	out := make([]string, len(ids))
	for i, id := range ids {
		out[i] = id.name
	}
	return out
}

// knownArtistAlias 只在 NetEase/QQ 都没能给出 canonical_artist 时,由
// resolveTrackEnrichment 作最后一道兜底调用——优先级低于跨服务实时核实的结果。
func knownArtistAlias(artist string) string {
	return artistAliasTable[strings.ToLower(strings.TrimSpace(artist))]
}

// neteaseImpersonatorRiddenArtists 是版权已从网易云整体下架、曲库里只剩仿冒号的艺人
// 名单：这类艺人任何"标题+专辑名精确匹配"的候选，先天就该是仿冒号——真人官方版本根本
// 不在库里，不存在"两者都对上但恰好不是官方"的中间地带。nameOnlyMatch()"歌手名字面
// 对不上也认"这条规则的前提是"信任跨服务强匹配大概率可信"，对这类艺人不成立,会直接
// 把仿冒号的署名当成核实过的官方名。只需要极少数确凿知名的名字,新的按实际踩坑追加即可。
var neteaseImpersonatorRiddenArtists = map[string]bool{
	"周杰伦": true,
	"周杰倫": true,
}

// isNeteaseImpersonatorRidden reports whether artist is a known "copyright
// pulled from NetEase entirely, catalog is 100% impersonators" case — see
// neteaseImpersonatorRiddenArtists 注释。
//
// 「中文名 英文名」连写的署名按汉字那段查(「周杰倫 Jay Chou」):neteaseArtistMatches 认它跟「周杰伦」是同一个人。
func isNeteaseImpersonatorRidden(artist string) bool {
	if neteaseImpersonatorRiddenArtists[strings.TrimSpace(artist)] {
		return true
	}
	h := bilingualHanPart(artist)
	return h != "" && neteaseImpersonatorRiddenArtists[h]
}

// toSimplified 把繁体字/词转成简体——用于统一搜索关键词/本地比较字符串的书写形式,不是
// 唯一权威判定(繁简本身不影响身份判定,查不到就原样返回,是安全默认)。
//
// 用 OpenCC 官方词库(单字+多字词组两级,见 t2s.go)而不是手工维护的单字对照表,是因为
// 后者覆盖面依赖"撞见一个字才补一个字"的被动积累,容易漏转导致搜索关键词转换等于没转换、
// 五个源全部搜不到候选。实现细节(词典解析/最长前缀匹配算法)见 t2s.go 顶部注释——那里
// 曾经是通过 github.com/liuzl/gocc 引入的,因为它间接依赖的 cedar-go 是 GPL-2.0-only、
// 跟本项目 GPLv3 许可证不兼容,换成了自带同一份 OpenCC 词典数据的零依赖实现。
//
// 先转 NFC:搜索词和比对都从这里进,分解形式的标签(见 nfc.go)不转就一条候选都对不上。
func toSimplified(s string) string {
	return toSimplifiedT2S(composeNFC(s))
}

// albumStop are filler words ignored when comparing album names by shared tokens.
var albumStop = map[string]bool{
	"the": true, "a": true, "an": true, "and": true, "of": true, "in": true, "on": true,
	"at": true, "to": true, "for": true, "with": true, "book": true, "vol": true,
	"volume": true, "disc": true, "cd": true, "edition": true, "deluxe": true,
	"remastered": true, "part": true, "pt": true, "feat": true, "ft": true,
	"i": true, "ii": true, "iii": true, "iv": true,
}

// albumTokens 除了在非字母数字处断词,还在"数字与字母"和"拉丁字母与CJK"的交界处断词——
// 中文演唱会专辑名常见"2011Live"/"2020巡演"这种年份和后缀之间不留空格的写法,原来整段被
// strings.FieldsFunc 当成一个词,导致跟本地(通常是英文、年份和单词之间有空格)标签的
// "2011"+"live"两个独立词对不上、白白丢掉本该有的匹配分,容易在多个候选打平时选错。
// 拆开后能对上"2011"+"live"这两个独立词,分数明显领先,不再靠运气打平。
//
// 拉丁与CJK 交界断词是 v9 加的(周杰伦《The One 周杰伦演唱会》案):QQ 音乐把
// 这张专辑写成"The One演唱会"——One 和 演唱会 之间不留空格,unicode.IsLetter 对汉字为真,
// 原来整段粘成一个词元"one演唱会",跟本地标签的"one"+"周杰伦演唱会"零共享词、
// albumScore=0,同一张专辑被判成"毫无亲和"。中文平台的专辑名里拉丁词与中文后缀粘连是
// 常态,这个交界跟"2011Live"的数字与字母交界是同一性质。 CJK **内部**仍不分词
// (汉字之间没有词边界信号,"周杰伦演唱会"照旧是一个词元),所以 cjkLiveAlbumMarkers
// 的子串匹配仍然必要,见那边注释。
func albumTokens(s string) map[string]bool {
	out := map[string]bool{}
	// 繁简、变音先折叠,跟 albumScore 前两档用的 normLoose 同一个口径:不折的话「低等動物」对「低等动物」
	// 在前两档算一回事、到词元档又一个共享词都没有。
	s = strings.ToLower(foldDiacritics(toSimplified(s)))
	var cur []rune
	const (
		kindNone = iota
		kindDigit
		kindLatin
		kindCJK
	)
	prevKind := kindNone
	flush := func() {
		if len(cur) > 1 {
			t := string(cur)
			if !albumStop[t] {
				out[t] = true
			}
		}
		cur = cur[:0]
	}
	for _, r := range s {
		if unicode.Is(unicode.M, r) {
			// 组合符号跟着前一个字,不断词;留不留同 normLoose(looseMark)。
			if m, ok := looseMark(r); ok && prevKind != kindNone {
				cur = append(cur, m)
			}
			continue
		}
		k := kindNone
		switch {
		case unicode.IsDigit(r):
			k = kindDigit
		case unicode.IsLetter(r):
			if isCJKRune(r) {
				k = kindCJK
			} else {
				k = kindLatin
			}
		}
		if k == kindNone {
			flush()
			prevKind = kindNone
			continue
		}
		if prevKind != kindNone && prevKind != k {
			flush()
		}
		cur = append(cur, r)
		prevKind = k
	}
	flush()
	return out
}

// isCJKRune:albumTokens 分词用的"这是不是 CJK 字符"。只收汉字和日文假名/韩文谚文这几个
// 明确"跟拉丁词粘连时必然是两个词"的文字系统,不试图穷举所有非拉丁文字——西里尔/希腊等
// 字母系统跟拉丁粘连的专辑名没实测见过,不做没有依据的推广。
func isCJKRune(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) ||
		unicode.Is(unicode.Katakana, r) || unicode.Is(unicode.Hangul, r)
}

// albumScore rates how well candidate matches the target album. 100 = substring
// match; otherwise the count of shared significant tokens. Bridges cross-platform
// naming (e.g. "HIStory Continues" vs "HIStory: Past, Present and Future, Book I"
// share "history"). 0 = unrelated (compilations like "The Indispensable Collection").
func albumScore(candidate, target string) int {
	if candidate == "" || target == "" {
		return 0
	}
	// 完全相等(200)必须严格高于宽松包含(100):对短专辑名(如"1999")尤其关键——几乎
	// 任何同名重发/纪念版("1999 (Super Deluxe Edition)"等)都会被 looseContains 判定
	// 为"包含"、拿到 100 分,若跟真正的原版专辑同分,谁先出现在候选里就赢,原版反而可能
	// 被更晚出现的重发版顶替。
	nc, nt := normLoose(candidate), normLoose(target)
	// 只有符号的专辑名 normLoose 之后是空串或只剩后缀词:空串被任何串包含,下面的包含档对哪张专辑都会给分,两边不同的符号
	// 还会判成相等。
	if nc == "" || nt == "" || symbolOnlyName(candidate) || symbolOnlyName(target) {
		return symbolAlbumScore(candidate, target)
	}
	if nc == nt {
		return 200
	}
	// 「 - Single」「 - EP」是 Apple 标的发行形式,不是名字:只靠它撑起来的包含不算,词元档也不数「single」「ep」。
	// 去掉后缀才相等或才包含的不往上升档:Apple 的结果里同名单曲和专辑靠这一档分先后。见 09 章决策 421。
	bc, bt := trimSingleOrEPSuffix(candidate), trimSingleOrEPSuffix(target)
	if strings.Contains(nc, nt) || strings.Contains(nt, nc) {
		if nbc, nbt := normLoose(bc), normLoose(bt); strings.Contains(nbc, nbt) || strings.Contains(nbt, nbc) {
			return 100
		}
	}
	ct, tt := albumTokens(bc), albumTokens(bt)
	n := 0
	for t := range tt {
		if ct[t] {
			n++
		}
	}
	return n
}

// symbolAlbumScore:albumScore 里至少一边只有符号(symbolOnlyName)时的打分,按 looseKeyPart 比原文:相等 200;去掉「 - Single」
// 「 - EP」后缀和括号段后相等 100(「÷ (Deluxe)」对「÷」);否则 0,不走包含和词元档。见 09 章决策 520。
func symbolAlbumScore(candidate, target string) int {
	kc, kt := looseKeyPart(candidate), looseKeyPart(target)
	if kc == "" || kt == "" {
		return 0
	}
	if kc == kt {
		return 200
	}
	bc, bt := looseKeyPart(stripParens(trimSingleOrEPSuffix(candidate))), looseKeyPart(stripParens(trimSingleOrEPSuffix(target)))
	if bc != "" && bc == bt {
		return 100
	}
	return 0
}

// stripParens removes (...) / [...] groups (and collapses spaces). Track titles
// carry noisy suffixes like "(with Akon)", "[feat. X]", "(Radio Edit)" that hurt
// NetEase search recall and exact-name matching; the bare title matches better.
func stripParens(s string) string {
	return stripBrackets(s, isOpenBracket, isCloseBracket)
}

// stripHalfWidthParens 同 stripParens,只认半角括号。用在哪、为什么见 artistMatches 末尾那段。
func stripHalfWidthParens(s string) string {
	return stripBrackets(s,
		func(r rune) bool { return r == '(' || r == '[' || r == '{' },
		func(r rune) bool { return r == ')' || r == ']' || r == '}' })
}

func stripBrackets(s string, open, closing func(rune) bool) string {
	var b strings.Builder
	depth := 0
	for _, r := range s {
		switch {
		case open(r):
			depth++
		case closing(r):
			if depth > 0 {
				depth--
			}
		default:
			if depth == 0 {
				b.WriteRune(r)
			}
		}
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

// searchTitleVariants 返回「拿哪些曲名去各歌词源搜」的尝试序列。调用方按顺序试,先命中
// 先返回;标题本来就没括号(或整串都在括号里、剥完是空)时只有一条,不做无谓的重复请求。
//
// 顺序取决于**括号里装的是什么**,这是一整轮实测定下来的:
//
//	① 括号里是"另一次录音"的限定词(live/demo/original version/single version…,
//	   titleVersionTags 认的就是这些)→ **原样标题优先**。这类括号不是噪音、是身份的
//	   一部分:去掉它搜回来的是另一版录音,歌词字面可能一模一样,时间轴却是另一套。
//	   实测把裸标题无条件提前之后,"Billie Jean (Single Version)" 的酷狗候选从 806 分
//	   掉到 207(拿回普通版,被 versionMismatchPenalty 那 600 分打下去),
//	   "Blue Gangsta (Original Version)" 从 611 掉到 10。
//	② 其余(remaster/deluxe/feat./bonus/Taylor's Version… —— 同一次录音的不同发行,
//	   **故意不在** distinctRecordingVersionTags 里,见那边注释)→ **裸标题优先**。
//	   这一档才是收益来源,见下面两条实测。
//	③ 括号里是明说第几个的编号(#6、Part 2、第3集、某年重录,见 hasStrongTitleIdentifier)→ **原样标题优先**:
//	   系列曲各家几乎都连编号登记,先拿裸标题去搜,回来的常是同系列别的号。
//
// 另一种写法始终保留作**兜底**,只在前一条一无所获时才发第二次请求,所以两个方向的
// 收益都拿得到:
//   - 裸标题的必要性(四首歌逐源探测):QQ 音乐 smartbox 的 key 里只要带括号就**返回
//     0 条**,一条不回 —— 凡是本地标题带 "(Remastered 2014)"/"(Single Version)" 后缀
//     的歌,QQ 这一源整个失效,而且返回空跟"QQ 没收录"长得一模一样;酷狗则**返回 10 条
//     但全是该歌手的热门歌**、目标曲根本不在里面(搜 "宇多田ヒカル Automatic
//     (Remastered 2014)" 回的是 Come Back To Me / One Last Kiss / Beautiful World),
//     它不返回空,所以从外面完全看不出来搜砸了。
//   - 原样标题的必要性:LRCLIB 搜 "Automatic (Remastered 2014)" 直接回两条同名重制版,
//     搜 "Automatic" 回的 20 条全是普通版。
//
// 搜回来的候选照旧要过 lyricTitleAccepted 那一关,判定用的始终是**本地原样标题**。
// 放宽的只是"拿什么去搜",不是"什么算匹配" —— 换了搜索词不会让另一个版本混进来。
// 去装饰有**两种**形态(去括号 + 去结构性前缀,见
// stripStructuralTitlePrefix),不再只有去括号一种。两者都只是"拿什么去搜",判定照旧
// 走 lyricTitleAccepted。刻意**不**把两种去装饰叠起来再多加一个变体:那是没有实测依据的
// 推测,而每多一个变体就是每个源在"一无所获"那条路上多打一次请求 —— 按这个仓库一贯的
// 做法,等真踩到 "Medley: X (Remastered)" 这种形状再加。
func searchTitleVariants(title string) []string {
	// 去装饰的形态,去重、丢掉跟原样标题相同的。
	var stripped []string
	seen := map[string]bool{title: true}
	add := func(s string) {
		if s == "" || seen[s] {
			return
		}
		seen[s] = true
		stripped = append(stripped, s)
	}
	add(stripStructuralTitlePrefix(title))
	add(stripParens(title))
	add(stripParens(dashVersionTailAsBracket(title)))

	if len(stripped) == 0 {
		return []string{title}
	}
	if len(titleVersionTags(title)) > 0 || hasStrongTitleIdentifier(title) {
		return append([]string{title}, stripped...)
	}
	return append(stripped, title)
}

// titleFeatGuestCovered:候选歌名括号外带合作署名、本地不带,去掉署名之后跟本地歌名相等,而且署名里的每一位都在本地署名里
// (artistCreditParts 逐段比,artistMatches / artistNameFormMatches)——本地这首就是有这几位参与的那次录音。lyricTitleAccepted 只在本地
// 带署名时去掉两边的(候选多出来的客串段落可能是另一次录音,见 09 章决策 187),这里用本地署名补上那个方向。见 09 章决策 280。
func titleFeatGuestCovered(candidateTitle, localTitle, localArtist string) bool {
	c := stripParens(candidateTitle)
	loc := titleFeatCreditRe.FindStringIndex(c)
	if loc == nil || strings.TrimSpace(c[:loc[0]]) == "" {
		return false
	}
	if a, b := normLoose(c[:loc[0]]), normLoose(stripParens(localTitle)); a == "" || a != b {
		return false
	}
	guests := artistCreditParts(titleFeatWordRe.ReplaceAllString(c[loc[0]:], ""))
	parts := artistCreditParts(localArtist)
	if len(guests) == 0 || len(parts) < 2 {
		return false
	}
	for _, g := range guests {
		found := false
		for _, p := range parts {
			if artistMatches(g, p) || artistNameFormMatches(g, p) {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// titleFeatWordRe:合作署名开头那个词(titleFeatCreditRe 认到的起点),去掉它剩下的是名字。
var titleFeatWordRe = lazyRE(`(?i)^\s*(?:featuring|feat\.|feat\b|ft\.|ft\b)\s*`)

// titleFeatCreditRe 认歌名里合作署名的起点:featuring / feat. / feat / ft. / ft(大小写不敏感),前面是词边界,
// 后面跟着名字(字母、数字或汉字打头;feat. 、ft. 后面可以不空格)。feat / ft 不带点时后面不能紧跟字母,「Feather」「Lift」不算。
var titleFeatCreditRe = lazyRE(`(?i)\b(?:featuring|feat\.|feat\b|ft\.|ft\b)\s*[\p{L}\p{N}]`)

// stripTitleFeatCredit 去掉歌名里合作署名起点之后的整段,返回前面那一截;找不到署名、或署名前面什么都没有
// (歌名本身以这几个词开头)时 ok 为 false、原样返回。调用方先 stripParens:括号里的署名由它处理。
func stripTitleFeatCredit(title string) (string, bool) {
	loc := titleFeatCreditRe.FindStringIndex(title)
	if loc == nil || strings.TrimSpace(title[:loc[0]]) == "" {
		return title, false
	}
	return title[:loc[0]], true
}

// structuralTitlePrefixes 是曲目名前面那种**结构性标签**:Apple Music 这类平台会给串烧/
// 间奏曲加上 "Medley: " / "Interlude: " 前缀,而歌词源的曲库里通常只有裸曲名。
//
// 平台加的这类前缀,歌词源曲库通常没有:带前缀去搜容易全部 0 命中,去掉前缀
// (歌手和专辑一个字不动)命中率大幅回升。
//
// 白名单而不是"冒号前面一律砍掉":后者会把 "Foo: Bar" 这种本来就带冒号的正常曲名切掉半截,
// 跟另一首叫 "Bar" 的歌混为一谈。跟这个仓库里 distinctRecordingVersionTags /
// neteaseImpersonatorRiddenArtists 一个路子 —— 只收歧义极小的,新的按实际踩坑追加。
// 补中文写法「组曲」:Apple Music 中文区把这类标签写成「组曲: A / B / C」,词表原来
// 只有拉丁词,带前缀整串去搜就会全 0 命中,跟上面同一种形状,只是换了语言。
//
// 召回落空还会往下踩一脚:首轮空触发标题反查,Apple 原产地商店那条路在同一张 31 首的现场
// 专辑里按时长挑,挑中了另一首歌(见 appleStorefrontPickTrack 头注),把 Run Away 的词当成这首
// 落了盘。两处各自都是真 bug、分开修 —— 这里是治本的那处:前缀剥掉就能首轮命中,压根走不到反查。
//
// 只认**整段**等于「组曲」的标签,所以「胡桃夹子组曲: 花之圆舞曲」这类 "X组曲: Y" 的古典乐
// 写法砍不掉(label 是「胡桃夹子组曲」、不等于「组曲」),跟 "Medleys: X" 被挡在门外是同一条判据。
var structuralTitlePrefixes = []string{"medley", "interlude", "组曲"}

// stripStructuralTitlePrefix 去掉 "Medley: " 这类结构性前缀,不认识的前缀原样返回。
// 要求冒号前面的那一段**整体**等于白名单里的词(所以 "Medleys: X" 不算),避免把正常
// 曲名切掉。
//
// 标签比对前过一遍 toSimplified,理由跟 normLoose / artistCreditParts 里同一句一样:繁体区
// 的写法是「組曲」(本机缓存里就有「組曲: 望春風/ 夜來香 - Live」这一条),不折算就得在词表里
// 给每个词各登记一遍繁简两形。ASCII 标签过 toSimplified 是恒等,拉丁词一字不变。
//
// 冒号认半角 ':' 和全角 '：' 两种:中文标签用全角冒号是常态,而这个函数原来只扫 ASCII
// 冒号 —— 收了中文前缀却不认中文冒号,等于白收。
func stripStructuralTitlePrefix(title string) string {
	i, w := structuralTitlePrefixColon(title)
	if i <= 0 {
		return title
	}
	label := toSimplified(strings.ToLower(strings.TrimSpace(title[:i])))
	for _, p := range structuralTitlePrefixes {
		if label == p {
			return strings.TrimSpace(title[i+w:])
		}
	}
	return title
}

// structuralTitlePrefixColon 返回第一个冒号(半角或全角)的字节下标和它的字节宽度;
// 一个都没有时返回 (-1, 0)。调用方用 i <= 0 同时接住"没冒号"和"冒号在最前面
// (前面没标签)"两种情况。
func structuralTitlePrefixColon(title string) (int, int) {
	for i, r := range title {
		if r == ':' || r == '：' {
			return i, utf8.RuneLen(r)
		}
	}
	return -1, 0
}

// distinctRecordingVersionTags 是"意味着这是另一次录音"的版本限定词——命中它们的候选,
// 歌词字面可能跟正式版一模一样,但时间轴是另一套,拿来对齐播放位置必然错。
//
// 故意**不**收 remaster/remastered/deluxe/bonus/explicit/clean/mono/stereo/anniversary
// 这一类:它们指的是同一次录音的不同发行/母带,时间轴基本一致,拿来用没问题,收进来只会
// 制造大量假不匹配(本地标签和各源标签在这类后缀上本来就经常不一致)。
//
// **"album version" 同理移出**(v17):它命名的是**默认那一版**("专辑上那一版",
// 相对于电台剪辑/单曲版而言),一侧写了、另一侧沉默时,沉默的那一侧多半就是同一版 —— 这跟
// live/demo 相反(那些词沉默=录音室默认版=另一次录音,所以不对称本身就是证据)。全库自报时长
// 当地面真相:这个键"一侧独有"的 49 条罚分候选里,时长差 ≤3% 的 44 条、**>12% 的 0 条**
// (唯一一条 15% 的是 New Edition《Cool It Now (M & M Dub Version)》对酷狗「(Album Version)」,
// 129 分、离夺冠很远,且时长项本来就在罚它);对照组「edit」12 条里 ≤1% 的 0 条、>12% 的 10 条
// —— 那个词是真在区分录音,留着。真的剪短了的版本由时长项(sourceDurationOff/durationOvershoot)
// 兜住,不需要这个键代劳。移出后 60 条误罚取消、11 首冠军变化,逐条核过每一条新冠军都是
// "时长吻合 + 同专辑 + 有逐字 + 跨源正文共识"(共识项证明它的正文跟别的源一致,不可能是另一次
// 录音的词),换过去等于把整行歌词换成逐字卡拉OK版。见 docs/features/09 第 51 条。
//
// 也故意只收多词短语或歧义极小的单词:单独一个 "edit"/"mix"/"version"/"dub"/"club" 太
// 容易命中正常曲目名,所以只认 "radio edit"/"extended"/"club mix" 这类完整说法。
//
// **别跟 Swift 侧 HanScript.swift 的 versionMarkerWords / cjkVersionWords /
// ambiguousConcertMarkers 对齐**(反向排查时确认):那三张表回答的是**另一个问题**
// ——"这两条 Last.fm 记录该不该算同一首歌"(PlayCountFold 的分隔符归一),所以它们**故意收**
// remaster / version / mix / dub / session 这些词(播放次数合并里"有版本标记"就该谨慎),
// 而这张表**故意不收**同一批词(它们不代表另一次录音,收了只会制造假不匹配)。两张表的收词标准
// 方向相反,谁把它们"顺手统一"都会弄坏一边。Go/Swift 真正有 parity 守卫的是源清单、失败原因、
// 搜索面板那几组(lyricsourceregistry_test.go / lyricsourcefailure_test.go 的 TestSwift*),
// 不含这张词表。
//
// 「club」这个裸词有一个**实测过的**反例,别手滑加进来:同一张专辑上的「Earth Song」,
// 本地标题就叫 "Earth Song"(Apple 没给它任何混音标记)、抽不出限定词,而正确候选是
// "Earth Song (Hani's club experience)"。收了裸「club」的话,正确的那条反而会被判成
// 「本地没标记 / 候选有标记」的版本不符,吃 -600 —— 把唯一对的答案打下去。
var distinctRecordingVersionTags = []string{
	"demo", "original version", "single version",
	"live", "unplugged", "acoustic", "instrumental", "karaoke",
	"remix", "extended", "radio edit", "alternate", "alternative version",
	"rehearsal", "reprise", "a cappella", "acapella",
	// 补的「…mix」家族。这些是舞曲混音的标准叫法,跟 remix 是一回事、只是不带 re-。
	// 词表漏掉它们的后果是**两处**、不是一处:titleVersionTags 抽不出限定词,于是
	// ①searchTitleVariants 走「裸标题优先」,混音版原样条目可能从没被看到;
	// ②versionTagsMismatch 判两边都是空集、-600 不触发,正常版稳稳留在榜首。
	"club mix", "radio mix", "house mix", "dub mix", "dance mix", "vocal mix", "club edit",
	// 补中文版本限定词——不然本地标签用中文标注"另一次录音"的场景对全部七个源一视同仁
	// 地失效(词表只认英文时,该扣的 -600 不会触发,伴奏版会被当成正常版收了)。只收歧义
	// 低、在标题括号/破折号位置里基本只作版本限定词讲的词(跟上面拉丁词一样的收词标准),
	// 不收"翻唱"/"改编版"这类含义太宽、容易连累正常标题的词。
	// 这些中文词进限定词集合时会经 canonicalVersionTag 折成对应的英文键(现场→live、
	// 不插电→unplugged……见 versionTagAliases),集合比对才不会把「(Live)」和「(现场)」
	// 当成两个版本。
	"现场", "不插电", "伴奏", "纯音乐", "清唱", "混音", "加长版", "阿卡贝拉", "排练",
	// 粤语/国语/cantonese/mandarin **不在这张表里**(收进来、v15 移出):
	// 同名"(粵語)"/"(國語)"两版确是两次不同录音(跟 HanScript.swift 里 PlayCountVariants 对
	// "(國)"/"(粵)"刻意不合并播放次数的判断同一个理由),但它们跟 live/demo 不同——是**语种**
	// 声明,一边没写不等于一边是另一个版本(Apple 的粤语原版曲名从不写「(粤语)」,QQ 却一律
	// 写),所以改由 languageVersionTagOfSegment 折成两个规范键、经 titleVersionTags /
	// segmentVersionTags 并进同一个集合(v14 的纯标签比对形态原样保留),再由批级语种判决
	// (applyLanguageVersionVerdicts)决定要不要把它当版本差异——见那边头注。
	//
	// 补 "day version"/"night version":AIR Studios 管弦重录专辑常见的"昼夜双生"命名
	// (Day Version=粤语 / Night Version=国语这类)。裸 "version" 仍然刻意不收(见上),
	// 这两个是完整短语。"AIR" 本身在括号外、titleVersionTags 扫不到,收进词表也没用,不收。
	"day version", "night version",
	// 补裸 "edit":词表原来只有 "radio edit"/"club edit" 两个带前缀的写法,
	// "(Edit)"/"(2003 Edit)"/"(Single Edit)" 这种最常见的剪辑版标法一条都不认——它跟
	// remaster 不同:remaster 是同一次录音的另一次母带(刻意不收),edit 是剪短了的
	// 另一个版本,时间轴对不上。全库 2652 条决策扫过:受影响的另 20 条候选方向一致
	// (本地是 edit 时非 edit 候选该扣、反之亦然),没有一条反向。
	//
	// 这个词**只按词元匹配、不按子串**(见 wordOnlyVersionTags):子串匹配会把 "(Deluxe Edition)"
	// "(Expanded Edition)" 里的 edition 当成 edit,整个 Deluxe 系专辑跟原版之间凭空多出 -600。
	"edit",
	// 补 Apple Music「DJ Mix」专辑那一套命名。这类专辑是**一场演出的连续混音**:每条
	// 曲目都是从上一首淡入淡出里剪出来的一段,前后带过渡、长度跟原版对不上,原版时间轴
	// 永远套不准,而且没有任何歌词源存有这个版本的轴——正确结果是不配词,不是换一条候选。
	//
	// 词表原来只有 "club mix"/"radio mix"/"house mix"/"dub mix"/"dance mix"/"vocal mix"
	// 这些**带前缀**的写法,Apple 用的裸 "(DJ Mix)" 一条都不认;曲名后缀「[Mixed]」另走
	// isContinuousMixSegment(整段精确),见那边头注。
	"dj mix", "continuous mix",
	// 伴奏版的缩写:QQ 常写的「(Inst.)」「(inst)」,日系的「(Off Vocal)」「(オフボーカル)」,都折成 instrumental
	// (versionTagAliases)。inst 按词元认,「Instant」「Instinct」不算。见 09 章决策 260。
	"inst", "off vocal", "offvocal", "オフボーカル",
	// 西语 / 葡语的现场(折成 live)、土耳其语 / 德语和西葡语的原声(折成 acoustic,acustico 按去掉重音的词元认「Acústico」)。
	// 「Medley」「演唱版」不收:组曲常就是专辑里那一轨本身的名字,只有一边写了不等于另一次录音。见 09 章决策 469。
	"en vivo", "ao vivo", "akustik", "acustico",
}

// versionTagWordForms:拉丁限定词除了原形还认哪几种词形。titleVersionTags 原来对拉丁词用子串匹配,
// "remixes"/"remixed" 自然命中 remix;改成按词匹配(见 titleVersionTags)之后在这里显式列出。
// 别的派生词(Lively、Demolition、Liverpool、Edition)一律不认。
var versionTagWordForms = map[string][]string{
	"remix": {"remixes", "remixed"},
	"demo":  {"demos"},
}

// versionTagAliases:同一种版本声明的不同写法 → 规范键。
//
// 起因:陶喆《今天没回家 (Live)》,本地专辑「Soul Power (现场原音专辑)」,酷狗候选「今天没回家
// (Live)」/ 专辑「Soul Power (Live Concert)」—— 两边写的明明是同一件事(一场演唱会的现场版),
// 却吃了 -600:本地集合是 {live, 现场}(曲名括号给 live、专辑括号给 现场),候选是 {live},
// versionTagsMismatch 按键做集合相等比对,大小 2≠1 就判成版本不符。补中文限定词时
// 把它们当成独立的键塞进了同一个集合,而它们跟拉丁词是**同义词**、不是新版本:中文平台把
// Live 写成「现场」、Unplugged 写成「不插电」纯属语言习惯,「(Live)」对「(现场)」也一样白吃
// -600(v9 只给"专辑名带演唱会/现场/音乐会且没括号"那一形态补了 live,括号里的「现场」
// 走的仍是词表、仍是自己那个键)。同理 acapella / a cappella 是同一个词的两种拼法。
//
// 折键只影响集合里的**键名**,不影响"认不认得出"——各词的匹配规则(拉丁子串 / 中文子串 /
// 整词)原样不变;下游所有比对(versionTagsMismatch、sameRecordingDespiteVersionTags、
// liveAlbumIdentityConflict、titleMatchTierPoints 的括号档)都只看集合大小与成员,不认字面。
// 全库决策回放见 docs/features/09 第 50 条。
var versionTagAliases = map[string]string{
	"现场":        "live",
	"不插电":       "unplugged",
	"伴奏":        "instrumental",
	"纯音乐":       "instrumental",
	"inst":      "instrumental",
	"off vocal": "instrumental",
	"offvocal":  "instrumental",
	"オフボーカル":    "instrumental",
	"清唱":        "a cappella",
	"阿卡贝拉":      "a cappella",
	"acapella":  "a cappella",
	"混音":        "remix",
	"加长版":       "extended",
	"排练":        "rehearsal",
	// DJ Mix / Continuous Mix /「[Mixed]」说的是同一件事(一场连续混音里的一段),折成同一个键。
	// 刻意**不**跟 djRemixVersionTag("dj混音")合并:那个是单曲被某位 DJ 重新混音上传,
	// 跟"整场演出连播剪出一段"不是同一种录音差异。
	"continuous mix": continuousMixVersionTag,
	"en vivo":        "live",
	"ao vivo":        "live",
	"akustik":        "acoustic",
	"acustico":       "acoustic",
}

// canonicalVersionTag 把词表里的一个限定词折成集合用的规范键;不在别名表里的原样返回。
func canonicalVersionTag(tag string) string {
	if c, ok := versionTagAliases[tag]; ok {
		return c
	}
	return tag
}

// djRemixTagPattern 认"DJ+任意名字+版"这个模式(阿若/阿树/阿罗/阿喜/糖糖/小阿龙/胧驿/
// 王小龙/凯西……这些都是不同 DJ 各自的艺名,列不完,不能像上面那样按固定字符串收进
// distinctRecordingVersionTags,只能按模式认)。
//
// 全库扫描发现:酷我上有多个 DJ 把周杰伦/王力宏/林俊杰/方大同/
// 孙燕姿等一大批歌手的热门曲目重新混音上传成"歌名 (DJ 阿若版)"这类命名,candidateArtist
// 字段仍然写的是原唱歌手名——扫描出的 125 首"命中"里有 94 首(75%)其实是靠这个漏洞才
// 顶着原唱名义混进候选列表,不是真的搜到了原版。
//
// DJ 名字不能只认中文:用 [\p{Han}0-9.]* 会漏掉"稻香 (完整版|DJ Ray版)"
// ——"Ray"是拉丁字母,不在那个字符类里,导致这条候选完全没被认出带 DJ 标记,原样通过。
// 改用 \p{L}(任意 Unicode 字母,中文/拉丁/其它文字都算)才能不管 DJ 艺名用什么文字都认得出。
var djRemixTagPattern = lazyRE(`(?i)dj[\p{L}0-9.]*版`)

// djRemixVersionTag 是 titleVersionTags/segmentVersionTags 命中 djRemixTagPattern 时
// 写进版本限定词集合的规范化 key——双方各自认出同一个 key,versionTagsMismatch 的集合
// 比较才能生效(本地没有 DJ 标记、候选有,两边集合大小不等,判定不匹配)。
const djRemixVersionTag = "dj混音"

// continuousMixVersionTag:连续混音版(DJ Mix / Continuous Mix / Apple 的「[Mixed]」后缀)
// 的规范键。词表里的 "dj mix"/"continuous mix" 和 isContinuousMixSegment 认出的「[Mixed]」
// 都折到这一个键上——本地与候选各自认出同一个 key,versionTagsMismatch 的集合比较才生效。
const continuousMixVersionTag = "dj mix"

// localIsInstrumentalVersion:本地歌名或专辑带伴奏 / 纯音乐 / Instrumental 限定词(规范键 instrumental,见
// versionTagAliases)。这种曲目没有人声:候选的整份歌词不用,没有候选时按纯音乐标。karaoke 不算在内。见 09 章决策 209。
func localIsInstrumentalVersion(title, album string) bool {
	return recordingVersionTags(title, album)["instrumental"]
}

// isContinuousMixSegment:这一段限定词是不是 Apple Music 的 DJ Mix 专辑给每条曲目加的
// 「[Mixed]」后缀。
//
// 只认**整段精确等于** mixed,不进 distinctRecordingVersionTags 走子串或词元匹配:
//   - 子串会命中 "remixed"(remix 本来就在词表里,再多出一个键反而让两边都写 remix 的
//     正常场景集合大小不等、凭空冲突);
//   - 词元会命中「(Mixed by Someone)」「(Mixed and Mastered)」这类**署名**括号,那说的是
//     谁混的音,不是另一次录音。
//
// 入参是 normLoose / segmentVersionTags 归一化之后的串(小写、只剩字母数字)。
func isContinuousMixSegment(normalized string) bool {
	return normalized == "mixed"
}

// versionTagTokens 把一段限定词切成词元:先按 normLoose 的口径折叠(繁简、变音、小写),非字母数字处断开,
// 数字与字母交界、拉丁与中日韩交界也断开 —— 候选里真有「2011Live」这种粘连写法(同 albumTokens)。
func versionTagTokens(seg string) []string {
	const (
		kindNone = iota
		kindDigit
		kindLatin
		kindCJK
	)
	var toks []string
	var cur []rune
	prev := kindNone
	flush := func() {
		if len(cur) > 0 {
			toks = append(toks, string(cur))
			cur = cur[:0]
		}
	}
	for _, r := range foldDiacritics(strings.ToLower(toSimplified(seg))) {
		if unicode.Is(unicode.M, r) {
			// 组合符号跟着前一个字,不断词;留不留同 normLoose(looseMark)。
			if m, ok := looseMark(r); ok && prev != kindNone {
				cur = append(cur, m)
			}
			continue
		}
		k := kindNone
		switch {
		case unicode.IsDigit(r):
			k = kindDigit
		case unicode.IsLetter(r):
			if isCJKRune(r) {
				k = kindCJK
			} else {
				k = kindLatin
			}
		}
		if k == kindNone {
			flush()
			prev = kindNone
			continue
		}
		if prev != kindNone && k != prev {
			flush()
		}
		cur = append(cur, r)
		prev = k
	}
	flush()
	return toks
}

// tokensContainVersionTag:词元序列里有没有连续几个词正好拼成这个拉丁限定词(最后一个词可以是
// versionTagWordForms 里列的词形)。
func tokensContainVersionTag(toks []string, tag string) bool {
	tagToks := strings.Fields(tag)
	last := len(tagToks) - 1
	for i := 0; i+len(tagToks) <= len(toks); i++ {
		match := true
		for j, tt := range tagToks {
			w := toks[i+j]
			if w == tt || (j == last && slices.Contains(versionTagWordForms[tt], w)) {
				continue
			}
			match = false
			break
		}
		if match {
			return true
		}
	}
	return false
}

// titleVersionTags 抽出歌名里的版本限定词。**只在"限定词该出现的位置"里找**——括号/方括号
// 里的段落,以及最后一个 " - " 之后的段落。不能对整个歌名做子串匹配:那样 "Live and Let
// Die" 会被当成 live 版、"Demolition" 会命中 demo,全是假阳性。
func titleVersionTags(title string) map[string]bool {
	out := map[string]bool{}
	for _, seg := range titleQualifierSegments(title) {
		n := normLoose(seg)
		if n == "" {
			continue
		}
		// 拉丁限定词按**词**匹配:normLoose 把空格标点全挤掉之后再找子串,"(Come Alive)"、"(feat. Clive)"
		// 里凭空冒出 live,"(feat. Demons)" 冒出 demo,"(Deluxe Edition)" 冒出 edit —— 这里是扣 -600 的
		// 那道闸,误判的代价最大。中文限定词没有词间空格,照旧在 normLoose 之后找子串(同 segmentVersionTags)。
		toks := versionTagTokens(seg)
		for _, tag := range distinctRecordingVersionTags {
			// 集合里放规范键(canonicalVersionTag),不放词表原文:「现场」和 live 是同一个版本声明。
			if isASCIITag(tag) {
				if tokensContainVersionTag(toks, tag) {
					out[canonicalVersionTag(tag)] = true
				}
				continue
			}
			if strings.Contains(n, normLoose(tag)) {
				out[canonicalVersionTag(tag)] = true
			}
		}
		if djRemixTagPattern.MatchString(n) {
			out[djRemixVersionTag] = true
		}
		if isContinuousMixSegment(n) {
			out[continuousMixVersionTag] = true
		}
		if segmentNamesConcertRecording(n) {
			out["live"] = true
		}
		if lang := languageVersionTagOfSegment(seg); lang != "" {
			out[lang] = true
		}
	}
	return out
}

// segmentNamesConcertRecording:括号段(已繁转简)写的是某场演唱会上的录音(「(無與倫比演唱會對唱版)」
// 「(2014魔天伦世界巡回演唱会上海站)」),算 live。「演唱会主题曲」说的是为演唱会写的歌、录音室录的,不算。
// 「演唱会」不进 distinctRecordingVersionTags:那张表没有排除词。见 09 章决策 359。
func segmentNamesConcertRecording(simplified string) bool {
	return strings.Contains(simplified, "演唱会") && !strings.Contains(simplified, "主题曲")
}

// isOpenBracket / isCloseBracket:歌名里算括号的字符。全角的 （）【】［］｛｝ 也算 —— 中文平台和 Apple 的
// 中文曲名大量用全角括号写限定词(「憂愁（Live in summer）」),只认半角的话版本限定词、语种声明、标题闸
// 对它们全部失效:本地全角、候选半角时正确的现场版被判版本不符,反过来现场版冒充录音室版也不扣分。
// 跟 enrichKeyTrailingBracket 认的是同一批括号。
func isOpenBracket(r rune) bool {
	switch r {
	case '(', '[', '{', '（', '【', '［', '｛':
		return true
	}
	return false
}

func isCloseBracket(r rune) bool {
	switch r {
	case ')', ']', '}', '）', '】', '］', '｝':
		return true
	}
	return false
}

// titleQualifierSegments 是歌名里「限定词该出现的位置」:每一段括号内容,加上最后一个 " - "
// 之后的尾段("Song - Live at Wembley" 这种把限定词写在破折号后面的写法也认;用最后一个 " - ",
// 因为歌名本身含破折号时限定词总在最右边那一段)。titleVersionTags(版本限定词)和
// liveIdentityTokens(演出身份词)共用这一份口径 —— 两边对"哪里算限定段"必须一致,否则会出现
// "认得出它是 live、却不去它那一段里找场次"这种半截判定。
func titleQualifierSegments(title string) []string {
	segs := parentheticalSegments(title)
	if i := strings.LastIndex(title, " - "); i >= 0 {
		segs = append(segs, title[i+3:])
	}
	return segs
}

// parentheticalSegments 返回歌名里每一段括号内的内容(圆括号/方括号/花括号,支持嵌套时
// 取最外层整段)。跟 stripParens 是一对:那个丢掉括号内容,这个只要括号内容。
func parentheticalSegments(s string) []string {
	var out []string
	var cur strings.Builder
	depth := 0
	for _, r := range s {
		switch {
		case isOpenBracket(r):
			depth++
			if depth == 1 {
				cur.Reset()
				continue
			}
		case isCloseBracket(r):
			if depth > 0 {
				depth--
				if depth == 0 {
					out = append(out, cur.String())
					continue
				}
			}
		}
		if depth > 0 {
			cur.WriteRune(r)
		}
	}
	// 括号没闭合(标签写得不规范)时把已经攒下的那段也算上,不白丢
	if depth > 0 && cur.Len() > 0 {
		out = append(out, cur.String())
	}
	return out
}

// versionTagsMismatch 判断候选跟本地正在播的这首在版本限定词上是否对不上。
// 双向判定:本地是正式版而候选是 demo/live(会展示错版本的时间轴),以及本地是 demo 而候选
// 是正式版(同理),都算不匹配。
//
// **歌名和专辑名一起看**,举例说明为什么非做不可:PRINCE 的 "1999"
// (本地专辑 The Hits/The B-Sides)匹配到了某个源的一条现场版,而那条候选的
// **歌名就是干净的 "1999"**,"Live" 藏在它的专辑名里
// ("Nude Tour, 1990 (Remastered, Live On Broadcasting)")——只看歌名的话这道闸门
// 一点反应都没有,那条现场版拿着 768 分(逐字 +400、时长 +283、行数 +85)稳居第一,
// 把专辑真正对得上的 LRCLIB 那条(368 分)压在下面。
//
// 两边都是"歌名 ∪ 专辑名"取并集再比,而不是歌名对歌名、专辑对专辑:限定词写在哪个字段
// 里各源习惯不同(本地写 "1999 (Live)"、某源写在专辑上),按字段分别比会把这种纯粹的
// 位置差异误判成版本不符。
//
// 候选的歌名和专辑名都为空(某些源不回报元数据)时一律判不匹配为 false —— 没有证据就
// 不扣分,不能因为源的元数据缺失就把它的歌词判死。
//
// v9 起限定词集合来自 recordingVersionTags(不再直接用 versionTagsIn):专辑名带中文
// 现场标记(演唱会/现场/音乐会)视同声明了 "live",双向对称——见 recordingVersionTags 注释。
//
// 一边标明不删减(Explicit)、另一边标明删减版(Edited / Clean)也算不匹配,只有一边标的不算(explicitnessConflict)。
func versionTagsMismatch(localTitle, localAlbum, candidateTitle, candidateAlbum string) bool {
	return versionTagsMismatchIgnoringLanguage(localTitle, localAlbum, candidateTitle, candidateAlbum, false)
}

// versionTagsMismatchIgnoringLanguage 是 versionTagsMismatch 的 v15 实体:ignoreLanguage 为 true
// (批级语种判决说两边是同一语种版本)时,先把 粤语/国语 两个规范键从两边集合里拿掉再比——
// 「K歌之王 (粤语)」对本地「K歌之王」于是两边都是空集,不再算版本不符。false 时逐字节等于
// v14 的 versionTagsMismatch(语种键留在集合里照常参与比对)。打分层用这个,检索层的闸
// (lrclib.go / kuwo.go)拿不到批级判决、继续走 false 那条。
func versionTagsMismatchIgnoringLanguage(localTitle, localAlbum, candidateTitle, candidateAlbum string, ignoreLanguage bool) bool {
	if strings.TrimSpace(candidateTitle) == "" && strings.TrimSpace(candidateAlbum) == "" {
		return false
	}
	local, cand := recordingVersionTags(localTitle, localAlbum), recordingVersionTags(candidateTitle, candidateAlbum)
	if ignoreLanguage {
		local, cand = withoutLanguageVersionTags(local), withoutLanguageVersionTags(cand)
	}
	if len(local) != len(cand) {
		return true
	}
	for tag := range local {
		if !cand[tag] {
			return true
		}
	}
	return explicitnessConflict(localTitle, localAlbum, candidateTitle, candidateAlbum)
}

// lyricHeaderClaimsOtherVersion:候选歌词自己写的歌名([ti:],见 lyricHeaderTags)带着本地歌名、专辑名都没有的
// 版本限定词 —— 这份歌词是给另一个版本做的,挂到了这条曲目上(见 09 章决策 194)。
//
// 只认它**多出来的**限定词,它没写的不算:做歌词的人常只写干净的歌名,现场版的歌词头也只写歌名,拿它的沉默去比
// 会把对的版本误扣。语种限定词不看,语种版本由批级判决管(applyLanguageVersionVerdicts);演奏方式那一类照
// sameRecordingDespiteVersionTags 的口径豁免。
func lyricHeaderClaimsOtherVersion(localTitle, localAlbum string, localDurationSecs float64,
	candidateLyrics, candidateAlbum string, candidateDurationSecs float64) bool {
	headerTitle, _ := lyricHeaderTags(candidateLyrics)
	if headerTitle == "" {
		return false
	}
	local := withoutLanguageVersionTags(recordingVersionTags(localTitle, localAlbum))
	extra := false
	for tag := range withoutLanguageVersionTags(versionTagsIn(headerTitle)) {
		if !local[tag] {
			extra = true
			break
		}
	}
	return extra && !sameRecordingDespiteVersionTagsIgnoringLanguage(localTitle, localAlbum, localDurationSecs,
		headerTitle, candidateAlbum, candidateDurationSecs, true)
}

// versionTagsIn 把若干个字段(歌名/专辑名)里的版本限定词并成一个集合。
// 每个字段各自走 titleVersionTags 的"只在限定词该出现的位置里找"规则(括号段、最后一个
// " - " 之后),所以专辑名里不带括号的普通词不会被误当成限定词。
func versionTagsIn(fields ...string) map[string]bool {
	out := map[string]bool{}
	for _, f := range fields {
		for tag := range titleVersionTags(f) {
			out[tag] = true
		}
	}
	return out
}

// recordingVersionTags 是 versionTagsMismatch / sameRecordingDespiteVersionTags 两道闸
// 实际使用的"这一边声明了哪些版本限定词"集合:versionTagsIn(歌名+专辑名的括号段) 之外,
// v9 起再认一种形态——**专辑名带中文现场标记**(演唱会/现场/音乐会,子串匹配,见
// albumHasCJKLiveMarker)时补一个 "live"。
//
// v16在同一位置补第二种形态:**限定段(括号段/破折号尾段)的中心词**是中文现场
// 标记时也补 "live"(qualifierDeclaresCJKLive)—— 词表里只有「现场」没有「演唱会」,导致同一
// 形态只差用词就待遇不同,见那个函数的头注。
//
// 起因(周杰伦《龙拳 (Live)》案):QQ 音乐给 The One 演唱会里的曲目起名就叫
// "龙拳"(不带任何括号),live 身份**只写在专辑名"The One演唱会"上**——而 titleVersionTags
// 只在括号段/" - "尾段里找限定词,这张专辑名没有括号,于是这条候选的限定词集合是空、
// 本地("龙拳 (Live)")是 {live},被判 -600。中文平台的现场专辑普遍用"XX演唱会"命名而
// 不加括号,这是系统性的命名形态差异,不是版本差异。
//
// **只认中文标记、刻意不认拉丁 "live" 词元**:albumHasLiveMarker 那张表里的拉丁词
// (live/concert/tour)在正常专辑名里就会出现(《Live and Let Die》《In Concert》是
// 录音室发行的合法名字),按词元认会把这类本地专辑打成 {live}、反过来对一切录音室候选
// 扣 -600;而"演唱会/现场/音乐会"在专辑名里几乎不做别的用途。跟 cjkLiveAlbumMarkers
// 选择只收无歧义词是同一个原则。
//
// **推导只看 stripParens 之后的专辑名**:括号里的中文常是描述性长文本而不是专辑身份——
// 全库回放抓到的真实误伤:韦礼安《女孩》的 lrclib 候选专辑名
// "女孩 (2015 韦礼安 《放开那女孩》 小巨蛋演唱会求爱主题曲/电视剧…) - single" 是张录音室
// single,"演唱会"只出现在括号里的介绍文案里。括号里若真写了版本声明(如 "(Live)"),
// versionTagsIn 的限定词表本来就管,不需要这层推导。
func recordingVersionTags(title, album string) map[string]bool {
	out := recordingVersionTagsIn(title, album)
	if !out["live"] && albumHasCJKLiveMarker(stripParens(album)) {
		out["live"] = true
	}
	if !out["live"] && (qualifierDeclaresCJKLive(title) || qualifierDeclaresCJKLive(album)) {
		out["live"] = true
	}
	if !out["live"] && albumNamesLatinLiveRecording(stripParens(album)) {
		out["live"] = true
	}
	return out
}

// albumNamesLatinLiveRecording:不带括号的专辑名中间写明这是一场现场录音 ——「concert live」相邻,或「live」后面紧跟年份
// (「Eason Third Encounter Concert Live 2003」)。单个 live / concert 词元不算:「Live and Let Die」「In Concert」是录音室发行
// 的名字(见 recordingVersionTags 头注)。见 09 章决策 431。
func albumNamesLatinLiveRecording(album string) bool {
	words := strings.FieldsFunc(strings.ToLower(album), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
	for i := 1; i < len(words); i++ {
		if words[i-1] == "concert" && words[i] == "live" {
			return true
		}
		if words[i-1] == "live" && len(words[i]) == 4 && (strings.HasPrefix(words[i], "19") || strings.HasPrefix(words[i], "20")) {
			if _, err := strconv.Atoi(words[i]); err == nil {
				return true
			}
		}
	}
	return false
}

// qualifierDeclaresCJKLive:限定段(括号段 / 破折号尾段,口径同 titleQualifierSegments)的
// **中心词**是不是中文现场标记 —— 是就等于这一段声明了"这是现场录音"。
//
// 起因(跟中英同义词折键同一批):词表里只有「现场」,**没有**「演唱会」「音乐会」。
// 于是同一种形态、只差一个用词就待遇不同:酷狗「稻香 (2018 CCTV-15音乐频道精彩音乐汇现场)」
// 认得出是 live,酷我「Will You Be There (1992罗马尼亚布加勒斯特危险之旅演唱会)」认不出;
// 反过来同一场演出的候选写成「稻香 (地表最强世界巡回演唱会)」时,对本地「稻香 (Live)」还会
// 白吃 -600。中文平台把场次连同「演唱会」三个字塞进曲名括号是常态,这个不对称纯粹是词表
// 收词的历史遗留。这是 v9 那条"专辑名带中文现场标记视同声明 live"(见 recordingVersionTags
// 头注)推广到**限定段位置**,不是新判据。
//
// **为什么不是把「演唱会」直接加进 distinctRecordingVersionTags**:那张表按子串匹配,
// 「(演唱会主题曲)」「(2015 …小巨蛋演唱会求爱主题曲/电视剧…)」这类**录音室**曲目的描述性
// 括号会被打成 live —— 后者是 v9 当年为此刻意"专辑推导只看 stripParens 之后"的那条真实
// 误伤(韦礼安《女孩》,见头注)。中文名词短语的**中心词在末尾**,所以判据是"这一段以现场
// 标记结尾":「2004无与伦比演唱会」是,「演唱会主题曲」不是。宁可漏(退回原状)不可错报。
//
// 只认中文标记,拉丁 live/concert/tour 不在此列:「Live and Let Die」「In Concert」是录音室
// 发行的合法名字,按词尾认同样会误伤 —— 拉丁 "live" 本来就在词表里按子串认(见
// distinctRecordingVersionTags),不需要这条兜。
func qualifierDeclaresCJKLive(s string) bool {
	for _, seg := range titleQualifierSegments(s) {
		n := normLoose(seg)
		if n == "" {
			continue
		}
		for _, m := range cjkLiveAlbumMarkers {
			if strings.HasSuffix(n, m) {
				return true
			}
		}
	}
	return false
}

// recordingVersionTagsIn 是 versionTagsIn(title, album) 的 v15 变体:**专辑名括号里的语种键不算**
// (曲名里的照算,专辑名里 live/remix 这类限定词照算)。理由跟 declaredLanguageVersion 刻意不看专辑名
// 一样:合辑的专辑名对"这一轨是哪个语种"没有发言权——网易云把《七》写成「七(国语新歌+精选)」,
// 这张国语精选辑里同时收着粤语的 Shall We Talk 和国语的 K歌之王;v14 把括号里的「国语」当限定词,
// 对 Shall We Talk 是误罚(全库回放里仅有的 2 处专辑级语种罚分都是它,均无影响),对《七》上真正的
// 国语 K歌之王 候选(本地就是国语音轨)则是**把唯一对的候选罚下去**——存量那两条错语种冠军
// (K歌之王/低等动物|七)靠 rescore 自愈的前提就是这一步。liveAlbumIdentityConflict 仍用
// versionTagsIn(它只看 live,语种键无关)。
func recordingVersionTagsIn(title, album string) map[string]bool {
	out := titleVersionTags(title)
	for tag := range withoutLanguageVersionTags(titleVersionTags(album)) {
		out[tag] = true
	}
	return out
}

// ---- 语种版本(粤语/国语),v15 ----
//
// 同名的粤语版/国语版是两次不同的录音(时间轴各一套),但它的**标注形态**跟 live/demo 这类
// 限定词根本不同:live 版一定会被标出来(不标就是录音室版),而语种标签只在平台**需要消歧**时
// 才出现——Apple 的粤语原版曲名从不写「(粤语)」(那是默认),QQ 库里两版并存于是一律写
// 「(粤语)」「(国语)」,酷狗把语种放在 language 字段、标题裸写。把它当普通限定词做集合比对,
// 后果是**不分对错一律 -600**:本地无标签 vs 候选「(粤语)」,粤语音轨(该收)和国语音轨(该罚)
// 得到同一个判决;反过来裸标题的另一语种候选(酷狗)则完全漏网。所以要单独回答两个问题:
// 这条候选声明的是哪种语种版本、本地在放的是哪种——两个都知道才下判决。
//
// 规范键:两个,繁简/中英/单字形态全部折进来,让"(國)"对"(国语)"、"(Cantonese)"对"(粤语)"
// 这类同一声明的不同拼法不再被判成不同的限定词(张继聪《Mau U So(国)》对酷狗「Mau U So (国语)」
// 就是这样白吃了 -600)。
const (
	languageVersionTagCantonese = "粤语"
	languageVersionTagMandarin  = "国语"
	// 补的三个跨语言键:这套只认粤语/国语,是按中文圈双版本的形状做的;而
	// 「英文版/日文版/韩文版」同样是**另一次录音**,判据完全一样,只是原来没进表——
	// 于是「(English ver.)」压根没被认成限定词,两边集合都是
	// 空集、不算版本不符,那 600 分一分没扣。两版时长还常常几乎相同(如 285.6s 对 285.7s,
	// 差 0.1 秒),时长判据救不了,只能靠这里认出来。
	languageVersionTagEnglish  = "英语"
	languageVersionTagJapanese = "日语"
	languageVersionTagKorean   = "韩语"
)

// languageVersionTagSet:上面那几个键的集合。declaredLanguageVersion / withoutLanguageVersionTags
// 都要按"是不是语种键"分支,逐个列举漏一个就是静默不一致(加键时只改一处的那种漏)。
var languageVersionTagSet = map[string]bool{
	languageVersionTagCantonese: true,
	languageVersionTagMandarin:  true,
	languageVersionTagEnglish:   true,
	languageVersionTagJapanese:  true,
	languageVersionTagKorean:    true,
}

// languageVersionTagOfSegment 判一段括号/破折号尾段声明的语种版本,返回规范键或空串。
// "(國)"/"(粵)" 这种 Apple 用的单字缩写只认**整段就是这一个字**——按子串认会把「(国际版)」
// 「(中国之星现场)」全打成国语。整词形态(粤语/国语/cantonese/mandarin,含"粤语版"这类带尾巴的)
// 按子串认,normLoose 已折繁简、折大小写。拉丁字母的缩写(「JPN Ver.」「KR Ver.」)按整词认,见 languageVersionAbbrevTag。
func languageVersionTagOfSegment(seg string) string {
	n := normLoose(seg)
	switch n {
	case "粤":
		return languageVersionTagCantonese
	case "国":
		return languageVersionTagMandarin
	}
	switch {
	case strings.Contains(n, "粤语") || strings.Contains(n, "cantonese"):
		return languageVersionTagCantonese
	// 提醒「中文版 / chinese / 华语」**归到国语这同一个键**,不另开一个。它们说的是同一件事,
	// 分成两个键的后果是:本地标「国语」、候选标「中文版」会被判成两个不同的版本,凭空造出
	// 一批新的错配 —— 比现在漏判更糟。
	case strings.Contains(n, "国语") || strings.Contains(n, "mandarin") ||
		strings.Contains(n, "中文") || strings.Contains(n, "chinese") || strings.Contains(n, "华语"):
		return languageVersionTagMandarin
	case strings.Contains(n, "英语") || strings.Contains(n, "英文") || strings.Contains(n, "english"):
		return languageVersionTagEnglish
	// 「日本语」是 normLoose 折过繁简之后的「日本語」。
	case strings.Contains(n, "日语") || strings.Contains(n, "日文") ||
		strings.Contains(n, "日本语") || strings.Contains(n, "japanese"):
		return languageVersionTagJapanese
	case strings.Contains(n, "韩语") || strings.Contains(n, "韩文") || strings.Contains(n, "korean"):
		return languageVersionTagKorean
	}
	return languageVersionAbbrevTag(versionTagTokens(seg))
}

// languageVersionAbbrevs:单独一个词就算语种声明的缩写。languageVersionVerAbbrevs:后面紧跟 ver / version 才算的缩写 ——
// 它们太短、在别处另有意思(「feat. JP Cooper」、匈牙利语的 kor、英文缩写 eng)。都不按子串认。见 09 章决策 477。
var (
	languageVersionAbbrevs    = map[string]string{"jpn": languageVersionTagJapanese, "chn": languageVersionTagMandarin}
	languageVersionVerAbbrevs = map[string]string{
		"jp": languageVersionTagJapanese, "kr": languageVersionTagKorean, "kor": languageVersionTagKorean,
		"cn": languageVersionTagMandarin, "eng": languageVersionTagEnglish,
	}
)

// languageVersionAbbrevTag:一段的词(versionTagTokens)里写的语种缩写,返回规范键或空串。
func languageVersionAbbrevTag(toks []string) string {
	for i, tok := range toks {
		if lang, ok := languageVersionAbbrevs[tok]; ok {
			return lang
		}
		if lang, ok := languageVersionVerAbbrevs[tok]; ok && i+1 < len(toks) && (toks[i+1] == "ver" || toks[i+1] == "version") {
			return lang
		}
	}
	return ""
}

// withoutLanguageVersionTags 返回去掉**全部**语种规范键之后的限定词集合副本(不改原 map)。
func withoutLanguageVersionTags(tags map[string]bool) map[string]bool {
	out := make(map[string]bool, len(tags))
	for tag := range tags {
		if languageVersionTagSet[tag] {
			continue
		}
		out[tag] = true
	}
	return out
}

// declaredLanguageVersion 从**歌名**读出明确写出来的语种版本:括号段/破折号尾段里的语种标签
// (经 titleVersionTags,跟版本限定词同一套抽取位置)。没写返回空串;两个键同时出现(理论上
// 不该有)按"说不清"返回空串。
//
// **刻意不看专辑名**——不看专辑括号段,也不看「国语精选」这类不带括号的专辑名子串。两个都看的话,
// 金标集当场抓到反例:陈奕迅《Shall We Talk》是粤语歌,本地却收在《陈奕迅 国语精选》
// 合辑里(酷狗/QQ 自报 yue),按专辑名推成国语就把两条正确的粤语候选各罚了 -600、反把 LRCLIB
// 那条(专辑「七(国语新歌+精选)」)抬成冠军;同一张《七》里 K歌之王 是国语版而 Shall We Talk 是
// 粤语版——合辑的专辑名对"这一轨是哪个语种"没有发言权,候选侧同理。专辑括号里的语种词在
// versionTagsIn 的**限定词集合**里仍照 v14 参与相等比对(那是另一件事、行为不变),只是不算
// "声明"。
func declaredLanguageVersion(title string) string {
	found := map[string]bool{}
	for tag := range titleVersionTags(title) {
		if languageVersionTagSet[tag] {
			found[tag] = true
		}
	}
	if len(found) != 1 {
		return ""
	}
	for tag := range found {
		return tag
	}
	return ""
}

// candidateLanguageVersion 是"这条候选声明自己是哪种语种版本":先看源自报的 language 字段
// (QQ 的 fcg_play_single_song language / 酷狗的 trans_param.language,各源解析时已折成
// songLanguageCantonese/songLanguageMandarin,是平台对这条曲目的结构化标注,比标题里的括号
// 更直接),没有再看歌名/专辑名里写出来的。
func candidateLanguageVersion(c lyricCandidate) string {
	switch c.language {
	case songLanguageCantonese:
		return languageVersionTagCantonese
	case songLanguageMandarin:
		return languageVersionTagMandarin
	}
	return declaredLanguageVersion(c.title)
}

// localLanguageInferenceExactAlbumScore:第②步只认专辑**精确同名**(albumScore 的 200 档)的候选——
// 子串/词元亲和(精选辑、再版)对"这一张收的是哪个语种版本"没有发言权。
const localLanguageInferenceExactAlbumScore = 200

// localLanguageInferenceFitTolerance / localLanguageInferenceGapTolerance:第③步用自报时长区分两版
// 时,"对得上"的语种要在 0.5% 以内(源自报整数秒对本地毫秒,同一次录音的取整误差 ≤0.5s/220s≈0.23%,
// 0.5% 留一倍余量;比 sameRecordingDespiteVersionTags 第①门的 1% 严一半——那边是豁免、这边是要
// 据此**罚**另一边),而**另一种**语种最接近的候选也得至少差 1.5%。两档之间留出余量:全库回放里
// 同一次录音跨发行的自报时长漂移见过 1.7~2%(尾部静音不同),所以"对得上"必须钉得很紧,免得错
// 版本凑巧落进来;两版时长几乎一样(同一伴奏、只换人声,正是这类歌的常态)时两个条件不可能
// 同时成立,推断放弃、退回 v14。K歌之王两版 222.351 vs 218.667 差 1.7%,QQ 粤语自报 222(0.16%)、
// 酷狗国语自报 218(1.96%),刚好是能分开的一例。
const (
	localLanguageInferenceFitTolerance = 0.005
	localLanguageInferenceGapTolerance = 0.015
)

// inferLocalLanguageVersion 推断**本地正在放的这首**是哪种语种版本。本地标签自己不会说
// (Apple 的粤语原版不标),只能从三处证据里推,按可靠度排序、命中即止:
//
//	①本地歌名明确写了(「K歌之王 (國)」「Mau U So(国)」)——用户库里的元数据,最直接;专辑名不算,
//	  理由见 declaredLanguageVersion;
//	②候选里有专辑**精确同名**、自报时长与本地 ≤0.5% 吻合、且声明了语种的:那一张专辑收的就是这个版本
//	  (QQ 的「K歌之王 (粤语)」挂在《打得火热》上、自报 222s 对本地 222.351s,本地专辑也是《打得火热》
//	  → 粤语)。时长门是防"同一张专辑收了两个语种版本"(张继聪《To Be Or Not To Be》案,见函数体
//	  注释);多条合格候选声明不一致 → 说不清;
//	③候选自报时长能把两个语种版本分开:两种语种都有候选自报了时长,其中一种最接近的差 ≤0.5%、另一种
//	  最接近的也 ≥1.5%(阈值理由见常量注释)→ 本地是接近的那种。只有一种语种在场时**不推**——
//	  "它的时长对得上"对两版同时长的歌毫无区分力,推错的代价正是这套机制要防的那种错配。也**不做**
//	  反向推断("声明了粤语的都对不上时长、某条没声明的对得上 → 本地是国语"):同一次录音跨发行的
//	  自报时长就见过 1.7~2% 的漂移,会把同语种的再版候选误判成另一语种。代价是《七 (新歌+精選)》
//	  那两条(国语音轨、候选池里唯一的国语候选没有任何语种声明)这一轮仍救不回来,如实记在 09 章。
//
// 三处都拿不到返回空串,打分层退回 v14 的纯标签比对。**故意不做**的:按正文共识多数派推
// (少数派可能才是对的:K歌之王《七》案里三条粤语候选全是错的,唯一对的国语候选是少数);
// 按正文字面判粤/国(书面粤语歌词几乎不含口语字,判不出来)。
func inferLocalLanguageVersion(localTitle, localAlbum string, durationSecs float64, candidates []lyricCandidate) string {
	if lang := declaredLanguageVersion(localTitle); lang != "" {
		return lang
	}
	if durationSecs <= 0 {
		return ""
	}
	relDiff := func(c lyricCandidate) float64 {
		return math.Abs(c.sourceReportedDurationSecs-durationSecs) / math.Max(c.sourceReportedDurationSecs, durationSecs)
	}
	// ②专辑精确同名 **且自报时长与本地 ≤0.5% 吻合** 的声明候选。时长这道门不能省:全库回放抓到
	// 张继聪《To Be Or Not To Be》——同一张专辑同时收了粤语原版和「To Be Or Not To Be (国语)」
	// bonus 曲目,本地在放的是粤语版(网易云自报 188s 对本地 188.23s),酷狗那条「(国语)」专辑也精确
	// 同名、自报 186s(差 1.2%);只看专辑就会把本地推成国语、给酷狗免罚,国语词配粤语音轨。
	// 声明候选自己都对不上本地时长,它声明的语种就不能代表本地。没自报时长的声明候选同样不采信。
	exact := map[string]bool{}
	for _, c := range candidates {
		if albumScore(c.album, localAlbum) < localLanguageInferenceExactAlbumScore || c.sourceReportedDurationSecs <= 0 {
			continue
		}
		if relDiff(c) > localLanguageInferenceFitTolerance {
			continue
		}
		if lang := candidateLanguageVersion(c); lang != "" {
			exact[lang] = true
		}
	}
	if len(exact) == 1 {
		for lang := range exact {
			return lang
		}
	}
	if len(exact) > 1 {
		return ""
	}
	closest := map[string]float64{}
	for _, c := range candidates {
		if c.sourceReportedDurationSecs <= 0 {
			continue
		}
		lang := candidateLanguageVersion(c)
		if lang == "" {
			continue
		}
		diff := relDiff(c)
		if cur, ok := closest[lang]; !ok || diff < cur {
			closest[lang] = diff
		}
	}
	if len(closest) < 2 {
		return ""
	}
	best, bestDiff := "", math.Inf(1)
	for lang, diff := range closest {
		if diff < bestDiff {
			best, bestDiff = lang, diff
		}
	}
	if bestDiff > localLanguageInferenceFitTolerance {
		return ""
	}
	for lang, diff := range closest {
		if lang != best && diff < localLanguageInferenceGapTolerance {
			return ""
		}
	}
	return best
}

// applyLanguageVersionVerdicts 在**整批**候选上算一次本地语种(inferLocalLanguageVersion),把每条
// 候选的 languageVersionMismatch / languageVersionAgrees 写好。跟 corroboratedEndings /
// contentConsensusPeers 一样是批级步骤,必须在 scoreLyricCandidateDetailed 之前跑(两条打分
// 流水线各调一次,见 enrich.go);直接构造 lyricCandidate 的调用点不调它,两个字段保持 false,
// 行为等于 v14。两边任一不知道语种 → 两个字段都 false。
//
// 本地语种只拿算一整家的来源(wholeSource)的候选来推;推出来的判决整批候选都吃。
func applyLanguageVersionVerdicts(reg *lyricProviderRegistry, localTitle, localAlbum string, durationSecs float64, candidates []lyricCandidate) {
	witnesses := candidates
	if slices.ContainsFunc(candidates, func(c lyricCandidate) bool { return !reg.wholeSource(c.source) }) {
		witnesses = slices.DeleteFunc(slices.Clone(candidates), func(c lyricCandidate) bool { return !reg.wholeSource(c.source) })
	}
	local := inferLocalLanguageVersion(localTitle, localAlbum, durationSecs, witnesses)
	for i := range candidates {
		candidates[i].languageVersionMismatch, candidates[i].languageVersionAgrees = false, false
		if local == "" {
			continue
		}
		lang := candidateLanguageVersion(candidates[i])
		if lang == "" {
			continue
		}
		if lang == local {
			candidates[i].languageVersionAgrees = true
		} else {
			candidates[i].languageVersionMismatch = true
		}
	}
}

// versionMismatchPenalty 要足够大到"永远压不过标题吻合的候选":时长项最高 1000、逐字项
// 400,600 分足以让原本领先几十分的错版本候选彻底掉到最后。扣完不让它变成负分(负分会被
// pickLyricCandidate 直接丢弃),而是留 1 分—— 实在只有这一个候选时,有总比没有好。
const versionMismatchPenalty = 600

// sameRecordingExtraTagWhitelist:候选比本地**多出**的版本限定词里,哪些描述的是
// "同一场演出怎么演的"而不是"另一次录音"。只收 acoustic 家族:一场演唱会的钢琴/不插电
// 演绎,源平台可能标注"(Acoustic Piano)"而 Apple 曲名不标,这是**命名差异**;而
// 伴奏/instrumental/demo/remix 这些词,即便时长逐位吻合也是**另一次录音**(伴奏版时长常与
// 原曲完全相同),永不豁免。粤语/国语同理也不在这张表里——两版同一伴奏、时长几乎一样,
// 时长证明不了同一录音;v15 起它们由批级语种判决单独处置(languageVersionAgrees 时在比对前
// 就被摘掉,根本走不到这张表;判决不了时保持"永不豁免"),见 applyLanguageVersionVerdicts。
var sameRecordingExtraTagWhitelist = map[string]bool{
	// 「不插电」经 canonicalVersionTag 折成 unplugged 进集合,不必再单列。
	"acoustic": true, "unplugged": true,
}

// sameRecordingNamingOnlyTags:**双向**都算"纯命名不对称"的限定词 —— 上面那张表只管候选
// **多出**的词(第④门),这张表第③④门都认,即"本地写了候选没写"也不算差异。
//
// 目前只有 "single version"(v17)。它跟 album version 不同,不能直接移出词表:
// 全库自报时长当地面真相,这个键"一侧独有"的 59 条罚分候选里 ≤3% 的 34 条、**>12% 的 12 条**
// —— 单曲版确实常是剪短过的另一次混音,一律不罚会放错。但它跟 live/demo 也不同:沉默的一侧
// 不等于"另一个版本",只等于"这个源没做区分"。所以留在词表里、只在**时长逐位吻合(≤1%)+
// 专辑亲和**这两道硬证据坐实同一次录音时豁免 —— 那 12 条真不同的过不了时长门,照罚。
// 实测:11 条误罚因此取消(Jackson 5《Never Can Say Goodbye (Single Version)》对 QQ 裸标题
// 同专辑 180s vs 180.8s、逐字、共识 250 那一类),3 首冠军换成带逐字的同一录音。
//
// acoustic 家族**刻意不进**这张表(只留在第④门):本地标了 acoustic 而候选没标时,候选
// 可能就是普通录音室版,而不插电版跟原版时长常常差不多 —— 时长吻合替它作保不住。方向不对称
// 是有意的,见 sameRecordingDespiteVersionTags 第③门的注释。
var sameRecordingNamingOnlyTags = map[string]bool{
	"single version": true,
}

// sameRecordingDespiteVersionTags 判定"版本限定词对不上,但其余证据坐实这就是同一次
// 录音"。第 14 条三角判据(标题+专辑+时长 ≤1%)的推广:那次只挂在 kugou 的歌手闸上,
// 这里回答的是它的姊妹问题 —— 限定词的**命名不对称**(源平台标了演奏方式、本地曲名没标)
// 该不该当版本差异罚 -600。
//
// 起因:限定词的**命名不对称**(源平台标了演奏方式、本地曲名没标)该不该当版本差异罚
// -600——比如候选自报时长与本地逐位吻合、显然是同一次录音,却因为多写了一节
// "(Acoustic Piano)"这类描述性词被判限定词集合不等,即便召回也打不过错场次的候选。
//
// 四道门全过才豁免:①双方都自报了时长且相差 ≤1%(与第 14 条同一档 —— 比打分层那个
// 25% 严 25 倍,同一次录音跨平台只差在取整);②专辑有亲和(albumScore ≥1,两边都非空);
// ③候选**不缺**本地已有的任何限定词(本地标 Live 候选没标 → 时长再吻合也可能是录音室版,
// 不豁免);④候选**多出**的限定词全部在 sameRecordingExtraTagWhitelist 里(见上)。
func sameRecordingDespiteVersionTags(
	localTitle, localAlbum string, localDurationSecs float64,
	candTitle, candAlbum string, candDurationSecs float64,
) bool {
	return sameRecordingDespiteVersionTagsIgnoringLanguage(localTitle, localAlbum, localDurationSecs,
		candTitle, candAlbum, candDurationSecs, false)
}

// versionTagsRejected 是检索层的版本闸:版本限定词对不上(versionTagsMismatch),而且 sameRecordingDespiteVersionTags 的四道门
// 证明不了是同一次录音,才把这条候选扔掉。跟打分层 versionTags 那道 -600 同一对组合,不然打分层会豁免的同一录音在检索层就被
// 扔掉、进不了打分。DJ 自己发的歌只多一个 DJ 版名的(djOwnVersionNaming)同样放行。拿得到候选时长的检索闸都用它;拿不到时长或专辑的照旧直接调 versionTagsMismatch,名单和理由在
// TestRetrievalVersionGatesUseSameRecordingExemption 里。见 09 章决策 458。
func versionTagsRejected(
	localArtist, localTitle, localAlbum string, localDurationSecs float64,
	candArtist, candTitle, candAlbum string, candDurationSecs float64,
) bool {
	return versionTagsMismatch(localTitle, localAlbum, candTitle, candAlbum) &&
		!sameRecordingDespiteVersionTags(localTitle, localAlbum, localDurationSecs, candTitle, candAlbum, candDurationSecs) &&
		!djOwnVersionNaming(localArtist, localTitle, localAlbum, localDurationSecs, candArtist, candTitle, candAlbum, candDurationSecs)
}

// sameRecordingDespiteVersionTagsIgnoringLanguage 是 sameRecordingDespiteVersionTags 的 v15 实体,
// ignoreLanguage 的语义同 versionTagsMismatchIgnoringLanguage:判决一致时语种键不参与第③④门。
// false 时逐字节等于 v14。
func sameRecordingDespiteVersionTagsIgnoringLanguage(
	localTitle, localAlbum string, localDurationSecs float64,
	candTitle, candAlbum string, candDurationSecs float64,
	ignoreLanguage bool,
) bool {
	// 删减版和不删减版伴奏、时长都一样,时长证明不了是同一个版本。
	if explicitnessConflict(localTitle, localAlbum, candTitle, candAlbum) {
		return false
	}
	if localDurationSecs <= 0 || candDurationSecs <= 0 {
		return false
	}
	larger := math.Max(localDurationSecs, candDurationSecs)
	if math.Abs(localDurationSecs-candDurationSecs)/larger > 0.01 {
		return false
	}
	if albumScore(candAlbum, localAlbum) < 1 {
		return false
	}
	// 第③门的 local 侧刻意用**括号级**集合(versionTagsIn),不含 v9 的专辑推导 live:
	// 真正写在本地曲名/专辑括号里的声明,候选必须有;而本地靠专辑名"演唱会"字样推导出的
	// live,候选的**截短拼法**推导不出来是拼法问题不是版本声明——全库回放的真实误伤:
	// 蔡健雅《依赖》本地专辑《My Space 演唱會紀念盤》,kugou/QQ 把同一张写成"My Space"
	// (自报时长 179 vs 本地 179.52 逐位吻合、专辑 substring 亲和),若苛求候选也推导出
	// live,这批同场对版全数吃 -600。第①②门(时长≤1% + 专辑亲和)已经把"这就是同一张"
	// 钉住了。第④门的两侧仍用完整集合(recordingVersionTags):候选**多出**的 live 推导
	// (录音室本地 vs "XX演唱会"合集候选)不在白名单里,照样不豁免——那一类里混着真现场版,
	// 时长吻合不足以为它作保(见 docs/features/09 第 34 条周大侠案的记录)。
	localParen := recordingVersionTagsIn(localTitle, localAlbum)
	local := recordingVersionTags(localTitle, localAlbum)
	cand := recordingVersionTags(candTitle, candAlbum)
	if ignoreLanguage {
		localParen, local, cand = withoutLanguageVersionTags(localParen), withoutLanguageVersionTags(local), withoutLanguageVersionTags(cand)
	}
	for tag := range localParen {
		if !cand[tag] && !sameRecordingNamingOnlyTags[tag] {
			return false
		}
	}
	for tag := range cand {
		if !local[tag] && !sameRecordingExtraTagWhitelist[tag] && !sameRecordingNamingOnlyTags[tag] {
			return false
		}
	}
	return true
}

// liveAlbumConflictPenalty:liveAlbumIdentityConflict 命中时扣多少。取跟 versionTags
// 同一档的 600——它们是同一性质的证据(「这份歌词挂在另一次录音上」),只是抓的形态不同:
// versionTagsMismatch 抓「一边 Live 一边录音室」,这条抓「两边都是 Live、但是两场不同的
// 演出」。600 也是实测出的必要量级:陈奕迅《Shall We Dance (Live)》案冠亚分差 419
// (逐字 +400 是大头)、《活着多好 (Live)》案 53(时长吻合差),要一档能同时压过这两种
// 组合的扣分,和 versionTags 对齐是最不引入新数字的选择。
const liveAlbumConflictPenalty = 600

// liveAlbumMarkerTokens / cjkLiveAlbumMarkers:专辑名里「说明这是现场录音」的通用词。
// 它们只描述录音形态,不携带「是哪场演出」的身份信息,所以在 liveAlbumIdentityConflict
// 里两用:①判定一张专辑是不是现场专辑(gate);②从身份词集合里剔除(两张现场专辑共享一个
// "live"/"演唱会"不构成任何同一性证据——陈奕迅《Get A Life (Live)》跟《The Easy Ride
// 演唱会 (Live)》唯一的共享词元就是"live")。
var liveAlbumMarkerTokens = map[string]bool{
	"live": true, "concert": true, "tour": true,
	"现场": true, "演唱会": true, "音乐会": true, "演出": true, "巡演": true, "巡回": true,
}

// cjkLiveAlbumMarkers 是上面那张表里需要按**子串**匹配的中文词:albumTokens 对 CJK
// **内部**不分词(汉字之间没有词边界信号,"录音棚现场"/"周杰伦演唱会"整段是一个词元),
// 粘连词元里的标记词只能靠子串认。(v9 起拉丁与CJK 交界会分词,"Timeless演唱会"这类
// 混排粘连已经能拆出独立的"演唱会"词元,但纯中文粘连仍然只有子串一条路。)拉丁词
// **不做**子串匹配——"Alive"/"Deliver" 含 "live",子串判会把录音室专辑误判成现场专辑。
var cjkLiveAlbumMarkers = []string{"现场", "演唱会", "音乐会"}

// albumHasLiveMarker:这个专辑名自己是否声明了「我是现场录音」。
func albumHasLiveMarker(album string) bool {
	for t := range albumTokens(toSimplified(album)) {
		if liveAlbumMarkerTokens[t] {
			return true
		}
	}
	return albumHasCJKLiveMarker(album)
}

// albumHasCJKLiveMarker:专辑名是否带**中文**现场标记(演唱会/现场/音乐会,子串匹配)。
// 从 albumHasLiveMarker 里拆出来单独成名,是因为 recordingVersionTags 只认这一半——
// 拉丁 live/concert/tour 词元对"这是现场录音"的把握不够(见 recordingVersionTags 注释),
// 而 liveAlbumIdentityConflict 的 gate 用整个 albumHasLiveMarker(那边有另外三道门兜着,
// 宽一点安全)。
func albumHasCJKLiveMarker(album string) bool {
	for t := range albumTokens(toSimplified(album)) {
		for _, m := range cjkLiveAlbumMarkers {
			if strings.Contains(t, m) {
				return true
			}
		}
	}
	return false
}

// albumIdentityTokens:专辑名的**身份词**集合——剥掉歌手名(防「周杰伦地表最强世界巡回
// 演唱会」vs「地表最强世界巡回演唱会」这种同一场演出只差歌手名前缀粘连的假冲突;歌手名
// 出现在自己任何一张专辑名里都不携带区分信息)、再剔除 live/演唱会类通用词之后剩下的词元。
func albumIdentityTokens(artist, album string) map[string]bool {
	a := strings.ToLower(toSimplified(album))
	if ar := strings.ToLower(strings.TrimSpace(toSimplified(artist))); ar != "" {
		a = strings.ReplaceAll(a, ar, " ")
	}
	out := map[string]bool{}
	for t := range albumTokens(a) {
		if !liveAlbumMarkerTokens[t] {
			out[t] = true
		}
	}
	return out
}

// liveIdentityTokens:一侧对「这是哪一场演出」做出的**身份声明** = 专辑名的身份词
// (albumIdentityTokens)∪ 曲名里**自带现场标记的限定段**(括号段 / 破折号尾段,口径同
// titleVersionTags)各自的身份词。v16前只看专辑名,候选专辑为空直接放行 ——
// 周杰伦《稻香 (Live)》(本地专辑「地表最强世界巡回演唱会 (Live)」)对酷狗「稻香 (2018 CCTV-15
// 音乐频道精彩音乐汇现场)」/专辑空:场次写得明明白白却拦不住(此前它是靠「现场≠live」那个
// bug 误打误撞吃的 versionTags -600,bug 修掉后才暴露)。酷狗给现场版候选经常不带专辑、
// 把场次塞进曲名括号,是系统性的形态,不是个例。
//
// 只看**带现场标记**的段:「(Live)」剔掉通用词后是空集、不贡献词元;feat. 名单、Remastered、
// 双语别名这类不带现场标记的段说的不是"哪场演出",不看 —— 否则「(feat. 周杰伦)」的
// "周杰伦"/「(Acoustic Piano)」的 "piano" 会被当成场次身份词去参与"完全不相交"判定。
// 两侧同一口径:本地曲名若写了「(Live in Hong Kong 2011)」,其中的场馆/年份同样算进本地
// 身份词,跟候选共享任何一个词元就放过(只会**减少**冲突,不会新增)。
func liveIdentityTokens(artist, title, album string) map[string]bool {
	out := albumIdentityTokens(artist, album)
	for _, seg := range titleQualifierSegments(title) {
		if !albumHasLiveMarker(seg) {
			continue
		}
		for t := range albumIdentityTokens(artist, seg) {
			out[t] = true
		}
	}
	return out
}

// liveAlbumIdentityConflict 判定「本地和候选是两场**不同命名的演出**」——versionTagsMismatch
// 够不到的一类:两边都带 live 标记时限定词集合相等,那道闸静默,而同一个艺人的多场演唱会
// 都收录同一首歌的现场版是华语歌手的常态(陈奕迅《Shall We Dance》至少上过 The Easy Ride
// 和 Get A Life 两场的专辑),错配的后果和错配录音室版一样:时间轴是另一场演出的。
//
// 这**不违反**「专辑对不上是零证据」的既有原则(albumScore 只加不减、v3 起就写明中英互译
// 专辑名/single 发行/精选集都是合法的"对不上")——那条原则针对的是「字符串没对上=没有信息」,
// 而这里要求的是**双方都做出了明确的身份声明且声明互相矛盾**,四道门缺一不可:
//
//	① 本地**专辑名自己**带 live 标记(不能只靠歌名括号里的 Live):录音室专辑的专辑名对
//	   「是哪场演出」没有发言权——Queen《The Game (Deluxe Edition)》的 bonus 现场曲配上
//	   《Queen Rock Montreal》是**同一场**蒙特利尔演出,全库回放坐实这一档必须挡(3 条
//	   Queen 假阳性全靠这道门排除);
//	② 候选也是现场录音(歌名/专辑名带 live/现场,或专辑名带标记词元):候选是录音室版时
//	   归 versionTagsMismatch 管,两道闸恰好互补、不重叠;
//	③ 两边剥掉歌手名和 live 类通用词后**各自还有身份词**(全是通用词的一边等于没有做身份
//	   声明,构不成矛盾)。身份词的来源 v16 起是 `liveIdentityTokens`:专辑名 ∪ 曲名里自带
//	   现场标记的限定段 —— 候选专辑为空、场次只写在曲名括号里(酷狗常态)也算做了声明;
//	   本地侧同一口径,曲名括号里的场馆/年份也算进本地身份词(只会让"共享词元→放过"更容易)。
//	   v16 之前只看专辑名、候选专辑为空直接放行,见 liveIdentityTokens 注释里的稻香案;
//	④ 两个身份词集合**完全不相交**(共享哪怕一个词元——年份、场馆、巡演名——都当同一场
//	   演出的不同写法放过:方大同《15 (Live in Hong Kong 2011)》vs 网易云《15 香港演唱会
//	   (2011Live)》共享 "15"/"2011",是同一场的中英命名,全库回放里这类真实配对全部安全)。
//
// 全库 2339 条真实决策回放:命中 29 个候选、涉及 24 首歌,逐条人工核对
// 全部是真的另一场演出,0 误伤;冠军改变 8 首全部改对。判据对事不对源——网易云自己
// 匹配错场次时(《孤独探戈》它给的也是 Get A Life)同样被扣。v16 扩到曲名限定段后的全库
// 回放见 docs/features/09 第 50 条。
func liveAlbumIdentityConflict(localArtist, localTitle, localAlbum, candTitle, candAlbum string) bool {
	// 第①门要的是**专辑名**的声明,本地专辑为空就没有这道门可过;候选专辑为空则不再直接
	// 放行 —— 它的身份声明可能写在曲名括号里(第③门统一去 liveIdentityTokens 里找)。
	if strings.TrimSpace(localAlbum) == "" {
		return false
	}
	if !albumHasLiveMarker(localAlbum) {
		return false
	}
	candTags := versionTagsIn(candTitle, candAlbum)
	// 括号里的「现场」经 canonicalVersionTag 已折成 live,只看 live 一个键。
	if !candTags["live"] && !albumHasLiveMarker(candAlbum) {
		return false
	}
	lt := liveIdentityTokens(localArtist, localTitle, localAlbum)
	ct := liveIdentityTokens(localArtist, candTitle, candAlbum)
	if len(lt) == 0 || len(ct) == 0 {
		return false
	}
	for t := range ct {
		if lt[t] {
			return false
		}
	}
	return true
}

// lyricTitleAccepted 是**全部源共用**的唯一一条「这条候选的曲名算不算这首歌」判定。
// 只认下面几种(④ 结构性前缀写在函数体里):
//
//	① 归一化后完全相等;
//	② 双方各自去掉括号段之后相等 —— 歌词源的曲名常常没有本地那串 "(Remastered 2014)"/
//	   "(feat. X)" 后缀,不给这条退路的话很多歌一条候选都匹配不到;
//	③ 双语标题:一边是另一边的前缀,共同前缀含汉字、多出的尾巴全是拉丁字母 ——
//	   QQ/酷狗给中文歌普遍缀英文别名("起源" vs "起源 Origin",实测这首歌
//	   两个源都因此被拦,五源只剩两条候选)。见 bilingualTitleEqual。
//	⑤ 本地歌名在括号外带合作署名(「X featuring Y」「X feat. Y」「X - ft. Y」):两边各自去掉括号段、
//	   再去掉括号外那一段署名之后相等。只看本地歌名带不带:本地没带、候选带的照旧不认。见 stripTitleFeatCredit。
//
// 例外:两边带着同一类编号、值不同(「#6」对「#11」、「Part 1」对「Part 2」)时上面哪条都不认,见 titleIdentifiersConflict。
//
// **绝不认任意的双向子串包含**。那是之前 kugou/QQ/netease 的
// 做法,是个定时炸弹:"Real Love" 本来就是 "Real Love Baby" 的子串,查 "love" 能命中
// 同歌手的 "Real Love",时长又常在容差内,于是把另一首歌的歌词当成这一首。lrclib 早就
// 因为这个单独收紧过(见 lrclib.go 里那段注释),现在统一到这里。
//
// 收紧的代价实测为**零**:250 首全量候选数据里,「旧规则(子串)认、新规则不认」的候选
// 一条都没有 —— 那个分支从来没有真正起过作用,只是在攒风险。
//
// 这只管"接不接受这个候选",不管"拿什么去搜"(那是 searchTitleVariants 的事)。
// 判定对象**始终是本地原样标题**,跟这条候选是用哪个搜索词搜到的无关。
//
// 真正的"版本差异"(live/demo/original version 这类另一次录音)不在这里拦,由
// versionTagsMismatch + versionMismatchPenalty 单独负责 —— 那一层按"是不是另一次录音"
// 判,比"括号里的字对不对得上"准得多。
//
// 历史:这里曾经有一个「歌名匹配:忽略括号/严格」的用户设置。实测后删除
//
//	——严格档让 18% 的歌完全拿不到歌词、可用源数从 3.78 腰斩到 1.98,而用独立于打分的
//	时长吻合度做代理,29 首胜出者不同的歌里"忽略档更贴 7 / 严格档更贴 4 / 打平 18",
//	噪声级别、测不出质量收益。它承诺的保护本来就由上面说的版本限定词那一层提供。
func lyricTitleAccepted(candidateTitle, localTitle string) bool {
	nc, nl := normLoose(candidateTitle), normLoose(localTitle)
	if nc == "" || nl == "" {
		return false
	}
	if nc == nl {
		return true
	}
	if titleIdentifiersConflict(localTitle, candidateTitle) || versionLabelsConflict(localTitle, candidateTitle) {
		return false
	}
	sc, sl := normLoose(stripParens(candidateTitle)), normLoose(stripParens(localTitle))
	if sc != "" && sl != "" && sc == sl {
		return true
	}
	// 本地歌名的「X - 版本限定词」跟「X (版本限定词)」同一档:尾段当括号去掉再比,限定词本身照旧归上面的版本闸和
	// versionTagsMismatch。候选一侧的尾段不在这里认:酷狗、QQ、汽水各自改写,并带着各自的时长约束。见 09 章决策 323。
	if dl := dashVersionTailAsBracket(localTitle); dl != localTitle && sc != "" && sc == normLoose(stripParens(dl)) {
		return true
	}
	// ④ 结构性前缀:本地标签给串烧/间奏曲加了 "Medley: " 这类前缀,歌词源曲库里是裸曲名
	// (见 stripStructuralTitlePrefix 的实测记录)。
	//
	// 这一条**没有**违反上面那句"绝不认任意的双向子串包含":去掉一个白名单里的结构性
	// 前缀之后做的仍然是**相等**判定,不是包含。"Real Love" 依旧不会命中 "Real Love Baby"
	// —— 那两个串谁都没有这种前缀,砍不掉任何东西,相等判定照旧不成立。
	fc := normLoose(stripStructuralTitlePrefix(stripParens(candidateTitle)))
	fl := normLoose(stripStructuralTitlePrefix(stripParens(localTitle)))
	if fc != "" && fl != "" && fc == fl {
		return true
	}
	// ⑤ 本地歌名括号外的合作署名。只在本地带着这一段时才去掉两边的:本地是「X」、候选是「X feat. Y」时可能是
	// 加了客串段落的另一次录音,别放宽成两边都去。去掉之后照旧是相等判定,版本差异照旧归 versionTagsMismatch。
	// 见 09 章决策 187。
	if xl, ok := stripTitleFeatCredit(stripParens(localTitle)); ok {
		xc, _ := stripTitleFeatCredit(stripParens(candidateTitle))
		if a, b := normLoose(xc), normLoose(xl); a != "" && b != "" && a == b {
			return true
		}
	}
	// ⑥ 歌名里的汉字数字:两边都换成阿拉伯数字之后相等(「爱情三十六计」对「爱情36计」),见 foldHanNumerals。
	if hc, hl := normLoose(foldHanNumerals(stripParens(candidateTitle))), normLoose(foldHanNumerals(stripParens(localTitle))); hc != "" && hc == hl {
		return true
	}
	// ③ 双语标题(去括号后的形态上比,让「起源 Origin (Live)」这类叠加形态也能走到这里;
	// live 之类的版本差异照旧由 versionTagsMismatch 那一层单独处理)
	return bilingualTitleEqual(sc, sl) || bilingualTitleEqual(nc, nl)
}

// ---- v3 打分维度的支撑 helper ----

// lrcMetaTagPrefixRe 认 `[ti:`/`[ar:`/`[al:`/`[by:`/`[offset:`/`[kana:` 这类字母键的 LRC 标签
// 行开头;时间戳 `[00:01.00]` 是数字开头,不会命中。
var lrcMetaTagPrefixRe = lazyRE(`^\[[A-Za-z_]+:`)

// isLRCMetaTagLine 判一行是不是整行都是 LRC 元数据标签(`[键:值]`,无时间戳)。只在整行以
// `]` 收尾时才算,避免把"[kana:…]"之外任何带正文的行误判掉。
func isLRCMetaTagLine(line string) bool {
	trimmed := strings.TrimSpace(line)
	return strings.HasSuffix(trimmed, "]") && lrcMetaTagPrefixRe.MatchString(trimmed)
}

// lyricConsensusBody 把一份 LRC 归一成"可跨源比对的正文":逐行去时间戳、丢署名行(宽松版)、源塞进来的声明行(isBodyNoticeLine)、
// 元数据标签行与空行,每行 normLoose 后拼接。给 contentConsensusPeers 的 3-gram 比对用。歌词行几乎不重复,
// 走 normLooseUncached,别灌进 normLoose 的备忘表把歌名、歌手的条目挤掉。
func lyricConsensusBody(lyrics string) string {
	// 演唱者标签行留下(见 lyricspeaker.go),但只留**冒号后的正文** ——
	// 跨源比对要的是"唱了什么",标签本身是这一份的格式细节,别的源没有它。
	// 不这么做的话:《好好说再见》53 行里 40 行「男：/女：」被整行摘掉,剩 13 行去跟
	// 网易云那份完整的 53 行比 3-gram,相似度垫底、拿不到 150~250 分的共识分,而冠亚军
	// 分差中位只有 22 分 —— 于是带对唱标注的那一版在选源时被系统性淘汰。
	speakers := lyricSpeakerLabels(lyrics)
	var b strings.Builder
	for _, line := range splitLyricLines(lyrics) {
		// v11:`[kana:…]`/`[ti:…]`/`[offset:…]` 这类无时间戳的元数据标签行不是"唱了什么",
		// 跳过。起因见 lyricsScoringVersion 的 v11 注释:QQ 的假名标注行(1700+ 字符的假名)
		// 一进整行歌词就把《Lemon》QQ 候选的 3-gram 相似度拖到阈值以下、丢了 250 分共识。
		if isLRCMetaTagLine(line) {
			continue
		}
		text := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if text == "" {
			continue
		}
		if label, rest, ok := lyricSplitLabel(text); ok && speakers[label] {
			// 独占一行的标记(rest 为空)对正文没有贡献,跳过。
			if rest != "" {
				b.WriteString(normLooseUncached(rest))
			}
			continue
		}
		if isRelaxedCreditLine(text, speakers) || isBodyNoticeLine(text) {
			continue
		}
		b.WriteString(normLooseUncached(text))
	}
	return b.String()
}

// eachContentLyricLine 逐行交出"真的在唱的"正文(去掉时间戳,演唱者标记行只交标记后面那段):元信息标签行、空行、
// 只有演唱者标记的行、职员表行(宽松版)、声明行都跳过。口径跟 lyricConsensusBody 逐条对齐,两边要一起改。
func eachContentLyricLine(lyrics string, fn func(text string)) {
	speakers := lyricSpeakerLabels(lyrics)
	for _, line := range splitLyricLines(lyrics) {
		if isLRCMetaTagLine(line) {
			continue
		}
		text := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if text == "" {
			continue
		}
		if label, rest, ok := lyricSplitLabel(text); ok && speakers[label] {
			if rest != "" {
				fn(rest)
			}
			continue
		}
		if isRelaxedCreditLine(text, speakers) || isBodyNoticeLine(text) {
			continue
		}
		fn(text)
	}
}

// contentLineCount 数"真的在唱的行"(eachContentLyricLine 交出的行)。
func contentLineCount(lyrics string) int {
	n := 0
	eachContentLyricLine(lyrics, func(string) { n++ })
	return n
}

// contentWordCount 数正文有多少词:汉字、假名、谚文一个字算一个,其余字母数字连成的一段算一个。跟断行无关,
// 也不随拼写长短变(「2」和「to」都是一个)。
func contentWordCount(lyrics string) int {
	n := 0
	eachContentLyricLine(lyrics, func(text string) {
		inWord := false
		for _, r := range text {
			switch {
			case unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul):
				n++
				inWord = false
			case unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.Is(unicode.M, r):
				if !inWord {
					n++
				}
				inWord = true
			case r == '\'' || r == '’':
				// 词中的撇号(don't、rock'n'roll)不断词
			default:
				inWord = false
			}
		}
	})
	return n
}

// applyLineScoreReference 给整批候选填上 lineWordsRef:正文够 lineScoreRefMinLines 行的候选里,每行词数的中位。
// 一条候选也照算,折出来就是它自己的行数。
//
// 中位只在算一整家的来源(wholeSource)里取,整批候选都用它;这一批没有够格的一整家来源时,不算一整家的来源改用全部
// 候选的中位,算一整家的来源照旧没有参照。
func applyLineScoreReference(reg *lyricProviderRegistry, candidates []lyricCandidate) {
	var whole, all []float64
	for _, c := range candidates {
		if c.plainTextOnly || !isTimedLRC(c.lyrics) {
			continue
		}
		if lines := contentLineCount(c.lyrics); lines >= lineScoreRefMinLines {
			perLine := float64(contentWordCount(c.lyrics)) / float64(lines)
			all = append(all, perLine)
			if reg.wholeSource(c.source) {
				whole = append(whole, perLine)
			}
		}
	}
	ref, fallback := lineWordsMedian(whole), lineWordsMedian(all)
	for i := range candidates {
		candidates[i].lineWordsRef = ref
		if len(whole) == 0 && !reg.wholeSource(candidates[i].source) {
			candidates[i].lineWordsRef = fallback
		}
	}
}

// lineWordsMedian:几个每行词数的中位;一个都没有是 0。会把 perLine 排序。
func lineWordsMedian(perLine []float64) float64 {
	if len(perLine) == 0 {
		return 0
	}
	slices.Sort(perLine)
	mid := len(perLine) / 2
	if len(perLine)%2 == 0 {
		return (perLine[mid-1] + perLine[mid]) / 2
	}
	return perLine[mid]
}

const lineScoreRefMinLines = 5

// contentLineEquivalent 是行数项数的"行":正文词数按这一批每行词数的中位折成行数。同一句拆成两三行的那份不多拿分,
// 真少了段落的照样少拿(见 09 章决策 341)。批级参照没算过时按实际行数。
func contentLineEquivalent(c lyricCandidate) int {
	if c.lineWordsRef <= 0 {
		return contentLineCount(c.lyrics)
	}
	return int(math.Round(float64(contentWordCount(c.lyrics)) / c.lineWordsRef))
}

// lyricGram3Set 返回字符 3-gram 集合。用 3-gram 而不是行集合:对各源的行切分差异鲁棒
// (同一句被切成一行还是两行不影响字符层面的重叠)。
func lyricGram3Set(s string) map[string]struct{} {
	rs := []rune(s)
	out := make(map[string]struct{}, len(rs))
	for i := 0; i+3 <= len(rs); i++ {
		out[string(rs[i:i+3])] = struct{}{}
	}
	return out
}

func gramJaccard(a, b map[string]struct{}) float64 {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	small, big := a, b
	if len(small) > len(big) {
		small, big = big, small
	}
	inter := 0
	for g := range small {
		if _, ok := big[g]; ok {
			inter++
		}
	}
	union := len(a) + len(b) - inter
	if union == 0 {
		return 0
	}
	return float64(inter) / float64(union)
}

// 跨源正文共识的参数。0.55:同一份真实歌词跨源转写(标点/空行/繁简差异)的相似度
// 通常 >0.7,串了版本/曲目的通常 <0.3,0.55 居中带余量。30 字符下限挡"正文短到
// 什么都能撞上"的退化比对。
const (
	lyricConsensusSimThreshold = 0.55
	lyricConsensusMinBodyRunes = 30
)

// contentConsensusPeers 对整批候选统一计算"每个源的正文被**哪些其它源**印证"。
// 打分侧看名单折成几家(consensusPeerCount,全是内置来源时就是 len(peers)):>=2 → +250 / ==1 → +150。
//
// 返回**名单**而不是计数:两两 Jaccard 本来就在下面这个双重
// 循环里算过了,只是原来当场折成一个 int 扔掉了配对关系。而"跟谁一致"恰恰是事后复盘
// 唯一缺的那一环:全库 4110 场真实竞争里 55.9% 是"冠亚军分差<=40 且双方都拿到共识分",
// 这时决策存档答不出"这两份到底是不是同一份词"——是"同一份词的两个副本、选谁都行"
// (决策 49 的消融实测:行数项翻盘 57/57 都是 right→right、60% 的翻盘对 Jaccard>=0.90),
// 还是"两份不同的词、被 23 分的分差抛硬币选中了一份"。名单一存,这个问题就地可答。
// 名单只进决策留痕(只写不读),**不参与任何判据** —— 所以不 bump lyricsScoringVersion。
//
// 名单**不去重**:len(名单) 必须与改动前的计数逐字节相等。同一个源在 members 里至多一条
// (两个调用点的 cands 都按源去重:mergeLyricCandidateRounds 按 ordered 构建、
// rankLyricSourceResults 从 map[string]lyricSourceResult 构建),所以实际不会出现重复项;
// 内层那句 members[j].source == members[i].source 是冗余防御,保留原样。
//
// 防搜歪共伴闸(与 corroboratedEndings 同一课题、同一哲学):durationSecs>0 且批内
// 存在时长吻合的候选时,自身时长不吻合的候选**领不到**共识分(它可以继续为别人作证,
// 但自己不领)——QQ 和酷狗一起被同一个搜索词带到同一个错版本上时,它们的正文当然一致,
// "一致"在这种局面下不是独立证据;而那条时长吻合的候选的存在,直接证伪了"这首歌的
// 歌词本来就长这样"。
//
// 参与比对的候选先过与打分同款的基本校验(时间戳密度/语言/纯署名),正文归一后不足
// lyricConsensusMinBodyRunes 字符的不参与(既不领分也不为别人作证)。
//
// 第二个返回值 familyPeers 是给 inheritIdentityTerms 的名单:每个源的互证伙伴所在家族里、跟它正文一致的全部成员
// (不按家族去重,不含它自己那一家,不含不算一整家的来源),跟 peers 过同一道时长闸。
// sourceFamily 回答"这两条候选算不算**两个独立信源**"——跨源共识
// (contentConsensusPeers)按它归组,而不是按源名。默认每个源自成一家。
//
// 目前只有一组例外:**deezer 与 lyricfind 同属 LyricFind**。两者的歌词正文都由 LyricFind
// 供,只是管道不同(Deezer 的网页客户端 / YouTube Music),正文高度相似却不是两次独立印证。
// 这条纪律 ytmusic.go 顶部早就写下了("按来源数算独立印证……是虚假加分"),当时靠的是
// "只接受 sourceMessage 标 LyricFind 的候选"把别家供应商的数据挡在 lyricfind 之外;
// 接 deezer 时从**另一个方向**踩进同一个坑——不是"一个源里混进别家数据",而是"两个源来自
// 同一家",而共识那段只比 source 字符串,拦不住。两处后果都要堵:① 它俩互相不算 peer;
// ② 第三方(比如 lrclib)不能因为"deezer 和 lyricfind 都跟我一致"就拿到 2 家的 +250 ——
// 那只有 1 家独立印证。所以 agree 列表按家族去重,一项就是一家独立信源,
// 数名单的那两个消费点(enrich.go 里的 consensusPeerCount)不用各自再去重一遍。
//
// 留痕里因此只会看到同家族的**一个**代表(名单进 lyricsDecision 的 consensus_peers):ConsensusWeight 最大的那一员,
// 一样大取第一个。
// 这是有意的:那个字段回答的是"有几家独立信源跟它一致、分别是谁",不是"哪些源的正文长得像"。
//
// Deezer 的**时间轴**其实是它自己做的(LyricFind 只供词),所以严格说两条管道只有正文同源;
// 但共识比的恰恰是剥掉时间戳之后的正文(lyricConsensusBody),撞的正是同源那部分。
//
// 哪几个源同出一家登记在描述符的 ConsensusFamily 上(空 = 自成一家);没登记的名字自成一家。
func (r *lyricProviderRegistry) sourceFamily(source string) string {
	if d := r.descriptor(source); d != nil && d.ConsensusFamily != "" {
		return d.ConsensusFamily
	}
	return source
}

// consensusHalves:source 的 ConsensusWeight 折成几个半家;没登记的名字是一整家。
func (r *lyricProviderRegistry) consensusHalves(source string) int {
	if d := r.descriptor(source); d != nil {
		return d.ConsensusWeight.halves()
	}
	return consensusWeightFull.halves()
}

// wholeSource:source 算不算一整家(ConsensusWeight 是一整家;没登记的名字也算)。批级步骤里拿「别家也这么说」当旁证的几处
// (末句互证、正文共识的时长闸、行数参照、时间轴锚点、近似同分的声部、纯音乐附议)只认算一整家的来源:不算一整家的来源
// 当不了别的候选的旁证,它在不在场,算一整家的来源的候选分数都一样。见 09 章决策 459、465。
func (r *lyricProviderRegistry) wholeSource(source string) bool {
	return r.consensusHalves(source) == consensusWeightFull.halves()
}

// consensusPeerCount:source 这条候选的正文被几家独立信源印证。peers 是 contentConsensusPeers 给它的名单(每个信源家族
// 一个代表)。一次互证算多少家是两边的 ConsensusWeight 相乘:两边都是一整家的算一家,有一边不算的是零,有一边是半家的
// 算半家,两边都是半家的算四分之一家;加起来不足一家的零头舍掉。名单里、连同 source 自己全是一整家的来源时就是
// len(peers)。打分里看「有几家互证」的几处(共识加分的两档、语言闸和机器生成歌词的豁免)都读它,别直接数名单。
// 见 09 章决策 459。
func (r *lyricProviderRegistry) consensusPeerCount(source string, peers []string) int {
	own, quarters := r.consensusHalves(source), 0
	for _, p := range peers {
		quarters += own * r.consensusHalves(p)
	}
	return quarters / 4
}

// identityTermPoints:这条候选**自己**在专辑亲和、标题吻合两项上该拿多少(不含继承)。
//
// 专辑亲和:只加不减——专辑名缺失/对不上是"零证据",不是负证据(中英互译专辑名、
// single 发行 vs 专辑收录都是合法的"对不上");各源内部挑歌时算过的专辑锁定,在这里
// 终于反映到跨源排序上。复用 albumScore 的档位(normLoose 相等=200/词元子集=100/…)。
//
// 标题吻合梯度:②层的 lyricTitleAccepted 是道布尔门,过了门"精确同名"与"剥括号后
// 才相等"在打分层完全平权——18 词版本表之外的限定词(sped up/TV size)全靠它区分。
// v15:语种判决一致时,「(粤语)」这类标签不再把精确同名压到括号档。
func identityTermPoints(localTitle, localAlbum string, c lyricCandidate) (album, title int) {
	if strings.TrimSpace(localAlbum) != "" && strings.TrimSpace(c.album) != "" {
		switch s := albumScore(c.album, localAlbum); {
		case s >= 200:
			album = 150
		case s >= 100:
			album = 75
		case s >= 1:
			album = 40
		}
	}
	title = max(titleMatchTierPointsIgnoringLanguage(c.title, localTitle, c.languageVersionAgrees), 0)
	return album, title
}

// inheritIdentityTerms 给每条候选填上 inheritedAlbumPoints / inheritedTitlePoints,取自它的正文互证伙伴
// 里这一项最高的那一档。只在这条候选**歌名一个字都对不上**时补:
// 歌名 0 分就补歌名;歌名 0 分、专辑也报了却 0 分,专辑一起补。
//
// 正文互证、时长吻合,歌名却完全对不上,是平台把整首歌的元数据换成了另一种语言(中文平台的中文歌名、专辑名
// 对播放器报的英文元数据):不补的话排序比的就成了元数据用哪种文字,不是歌词本身 —— 逐字的中文平台候选会输给
// 同一份逐行歌词。其余情况一律不补:
//   - 部分吻合是平台写法里带着的版本信息(另一场 Live、另一个专辑版本:正文一样、时间轴不一样),
//     抹平它会选错录音;
//   - 歌名对得上、只有专辑对不上,多半就是另一张专辑(精选集、演唱会实录),不是另一种写法;
//   - 源没报专辑名是没有说法,补了等于在整组候选里抹掉专辑这一项。
//
// 伙伴按 contentConsensusPeers 第二个返回值给的名单算(已过时长闸):互证伙伴所在家族里跟它正文一致的每一员,
// 不是去重后的家族代表。同一家族的几员歌名写法可以不一样(LyricFind 那份按原名补搜回来、Deezer 那份是播放器报的
// 译名),只看代表会在代表恰好 0 分时整家都继承不到;取全家最高那档,继承的结果才不随源顺序变。见 09 章决策 379。
// 继承只看伙伴**自己**那一档,不传递。各条取舍的金标依据见 09 章决策。
// 两个调用点(rankLyricSourceResults / mergeLyricCandidateRounds)必须在 contentConsensusPeers 之后、
// 打分之前调它。
func inheritIdentityTerms(localTitle, localAlbum string, candidates []lyricCandidate, peers map[string][]string) {
	own := make(map[string][2]int, len(candidates))
	for _, c := range candidates {
		a, t := identityTermPoints(localTitle, localAlbum, c)
		own[c.source] = [2]int{a, t}
	}
	for i := range candidates {
		c := &candidates[i]
		c.inheritedAlbumPoints, c.inheritedTitlePoints = 0, 0
		self := own[c.source]
		if self[1] != 0 || strings.TrimSpace(c.title) == "" {
			continue
		}
		albumToo := self[0] == 0 && strings.TrimSpace(c.album) != ""
		for _, p := range peers[c.source] {
			if pts, ok := own[p]; ok {
				c.inheritedTitlePoints = max(c.inheritedTitlePoints, pts[1])
				if albumToo {
					c.inheritedAlbumPoints = max(c.inheritedAlbumPoints, pts[0])
				}
			}
		}
	}
}

func contentConsensusPeers(reg *lyricProviderRegistry, localArtist, localTitle string, candidates []lyricCandidate, durationSecs float64) (peers, familyPeers map[string][]string) {
	if len(candidates) < 2 {
		return map[string][]string{}, map[string][]string{} // 一条候选无从互证,省掉整批 3-gram 构建
	}
	type member struct {
		source   string
		grams    map[string]struct{}
		last     float64
		hasLast  bool
		timeline []timelineLine
		outroOK  bool
	}
	members := make([]member, 0, len(candidates))
	// anyFits 在**全量**候选上统计,跟 corroboratedEndings 保持同一口径:一条"时长吻合
	// 但会被打分 reject"的候选,照样证伪了"这首歌的歌词本来就早早结束",两套互证机制
	// 不该对同一批输入一个开闸一个关闸(审阅)。同样只看算一整家的来源。
	anyFits := false
	for _, c := range candidates {
		if durationSecs > 0 && reg.wholeSource(c.source) {
			if last, ok := lastLRCTimestampSecs(c.lyrics); ok && durationFits(last, durationSecs) {
				anyFits = true
			}
		}
	}
	for _, c := range candidates {
		// 这里**不再**把 isProbablyWrongLanguageLyrics
		// 也算进排除条件——那样会跟 scoreLyricCandidateDetailed 新增的
		// "consensusPeers>=1 时豁免语言闸"互相咬死:如果判定语言不对就先被排除出统计,
		// 永远不可能有 consensusPeers>=1,豁免条件永远打不开(见那边的头注,Gareth.T
		// 《before you》= 网易云/QQ/酷狗/LRCLIB 一致收录的《遇上你之前的我》案)。这里要
		// 回答的问题是"内容跟别的源像不像",跟"歌手标签用什么文字"是两件事——继续保留
		// isTimedLRC/isCreditOnlyLRC 这两条(没时间戳/只有职员表的内容本来就没法参与
		// 有意义的 3-gram 比对,这两条不构成循环依赖)。
		if !isTimedLRC(c.lyrics) || isCreditOnlyLRC(c.lyrics) {
			continue
		}
		last, hasLast := lastLRCTimestampSecs(c.lyrics)
		var grams map[string]struct{}
		if body := lyricConsensusBody(c.lyrics); len([]rune(body)) >= lyricConsensusMinBodyRunes {
			grams = lyricGram3Set(body)
		}
		members = append(members, member{c.source, grams, last, hasLast, displayedTimeline(c.lyrics, c.wordTimingYRC), c.outroOnlyShort})
	}
	// 两两是否一致只算一次。一致、而且显示轴是同一份的副本(timelinesIdentical)的两条并成一家:同一份歌词被几个源
	// 原样收录(QQ / 酷我九成是这样),互相印证不是独立证据。见 09 章决策 227。
	//
	// 不算一整家的来源(partial)只挂进别人家里,不把两家连成一家:它跟谁是同一份副本先记在 copies 里,等一整家的
	// 来源之间并完再挂(见下面「挂靠」)。直接并的话,它跟两家各差一点时会把那两家连成一家,那两家就不再互相印证。
	agrees := make([][]bool, len(members))
	family := make([]int, len(members))
	partial := make([]bool, len(members))
	var copies [][2]int
	for i := range members {
		agrees[i] = make([]bool, len(members))
		family[i] = i
		partial[i] = !reg.wholeSource(members[i].source)
	}
	root := func(i int) int {
		for family[i] != i {
			i = family[i]
		}
		return i
	}
	for i := range members {
		for j := i + 1; j < len(members); j++ {
			if members[i].grams == nil || members[j].grams == nil {
				continue
			}
			if gramJaccard(members[i].grams, members[j].grams) < lyricConsensusSimThreshold {
				continue
			}
			agrees[i][j], agrees[j][i] = true, true
			if reg.sourceFamily(members[i].source) != reg.sourceFamily(members[j].source) &&
				!timelinesIdentical(members[i].timeline, members[j].timeline) {
				continue
			}
			if partial[i] || partial[j] {
				copies = append(copies, [2]int{i, j})
				continue
			}
			family[root(j)] = root(i)
		}
	}
	// 挂靠:不算一整家的来源挂进跟它是同一份副本的第一个一整家的来源那一家;还没挂上的(这时它是自己那一组的根),跟它
	// 互为副本的另一个不算一整家的来源在哪家就进哪家,都没挂上的并成一家。两边各挂了一家的不动:根是一整家的来源的
	// 家不往别处并。
	for _, pair := range copies {
		for side, i := range pair {
			if host := pair[1-side]; partial[i] && !partial[host] && family[i] == i {
				family[i] = root(host)
			}
		}
	}
	for _, pair := range copies {
		switch a, b := root(pair[0]), root(pair[1]); {
		case a == b:
		case partial[b]:
			family[b] = a
		case partial[a]:
			family[a] = b
		}
	}
	peers, familyPeers = map[string][]string{}, map[string][]string{}
	for i := range members {
		if members[i].grams == nil {
			continue
		}
		var agree, agreeAll []string
		// 按**信源家族**去重,不是按源名 —— 见 sourceFamily 的头注;时间轴是同一份副本的几条也算一家。一家的代表取
		// ConsensusWeight 最大的那一员(一样大取先出现的):consensusPeerCount 按代表的权重算这一家。
		representative := map[int]int{}
		for j := range members {
			fam := root(j)
			if i == j || !agrees[i][j] || fam == root(i) {
				continue
			}
			if !partial[j] {
				agreeAll = append(agreeAll, members[j].source)
			}
			at, seen := representative[fam]
			switch {
			case !seen:
				representative[fam] = len(agree)
				agree = append(agree, members[j].source)
			case reg.consensusHalves(members[j].source) > reg.consensusHalves(agree[at]):
				agree[at] = members[j].source
			}
		}
		peers[members[i].source] = agree
		familyPeers[members[i].source] = agreeAll
	}
	if durationSecs > 0 {
		for i := range members {
			if !members[i].hasLast {
				continue
			}
			fits := durationFits(members[i].last, durationSecs)
			// ① 批内有人时长吻合时,自身不吻合的候选领不到共识分(防搜歪共伴,见上面注释);别家只多写了尾声的
			//    (outroOnlyShort)照领。
			// ② overshoot 的候选**任何情况下**都领不到:v3 认定"歌词比歌曲还长"是物理
			//    矛盾,那一档刻意不吃跨源印证豁免(见 scoreTermDurationOvershoot 处的注释);
			//    而两个源被同一个搜索词一起带到同一个错的完整版时,恰恰是全员 overshoot、
			//    没人 fits、①闸不触发的局面——正是印证机制该收手的地方(审阅)。
			if (anyFits && !fits && !members[i].outroOK) || members[i].last > durationSecs+lyricOvershootToleranceSecs {
				peers[members[i].source] = nil
				familyPeers[members[i].source] = nil
			}
		}
	}
	return peers, familyPeers
}

// titleMatchTierPoints 把标题吻合从布尔门升级成梯度分:精确同名 +120 > 仅括号差异 +60
// > 中英双语同名 +30 > 对不上 0(0 不是惩罚——"验的标题≠取的歌词"的标的漂移形态未在
// 样本坐实前,负档是死代码兼潜在误伤源,见评测目录的裁剪记录)。
// 括号里没有版本词(纯噪音括号,如 feat. 名单)时升回精确档——只看**括号段**,不能用
// titleVersionTags(它连 dash 尾段一起抽,两侧 dash 尾段带相同版本词时会把本该精确的
// 压在括号档)。
func titleMatchTierPoints(candidateTitle, localTitle string) int {
	return titleMatchTierPointsIgnoringLanguage(candidateTitle, localTitle, false)
}

// titleMatchTierPointsIgnoringLanguage 是 titleMatchTierPoints 的 v15 实体:ignoreLanguage 为 true
// (批级语种判决说两边同一语种版本)时,括号里只有语种标签的候选按"纯噪音括号"升回精确档——
// 「K歌之王 (粤语)」对本地「K歌之王」拿 120 而不是 60。没有这一步,光免掉 versionTags -600 也
// 救不回带逐字时间轴的正确候选:applyWordTimingTitleOverride 会因为亚军标题档更高(120>60)把
// 它的 +400 撤掉(K歌之王案实测:免罚后 1123→723,仍输给 867 的网易云)。false 时等于 v14。
func titleMatchTierPointsIgnoringLanguage(candidateTitle, localTitle string, ignoreLanguage bool) int {
	nct, nlt := normLoose(candidateTitle), normLoose(localTitle)
	if nct == "" || nlt == "" {
		return 0
	}
	if nct == nlt {
		return 120
	}
	// 本地歌名的「X - 尾段」按「X (尾段)」算,必须跟 lyricTitleAccepted 用同一个改写:闸放行了、这里判 0 的候选会被
	// inheritIdentityTerms 当成换了语种的歌名,补上互证伙伴的专辑分。见 09 章决策 537。
	localTitle = dashVersionTailAsBracket(localTitle)
	sc, sl := normLoose(stripParens(candidateTitle)), normLoose(stripParens(localTitle))
	if sc != "" && sl != "" && sc == sl {
		ct, lt := parenOnlyVersionTags(candidateTitle), parenOnlyVersionTags(localTitle)
		if ignoreLanguage {
			ct, lt = withoutLanguageVersionTags(ct), withoutLanguageVersionTags(lt)
		}
		if len(ct) == 0 && len(lt) == 0 {
			return 120
		}
		return 60
	}
	if bilingualTitleEqual(sc, sl) || bilingualTitleEqual(nct, nlt) {
		return 30
	}
	return 0
}

// parenOnlyVersionTags 只从括号段抽版本限定词(不含 titleVersionTags 的 dash 尾段扩展),
// 语义区别见 titleMatchTierPoints 注释。
func parenOnlyVersionTags(title string) map[string]bool {
	out := map[string]bool{}
	for _, seg := range parentheticalSegments(title) {
		for tag := range segmentVersionTags(seg) {
			out[tag] = true
		}
	}
	return out
}

// segmentVersionTags 在一个段落里找版本限定词,按**词**匹配而不是子串匹配。
//
// 子串匹配在这里是实打实的坑:normLoose 会把空格标点全挤掉,"feat. Oliver Tree" 变成
// "featolivertree" —— 里面凭空出现 "live";"feat. Demons" → "featdemons" 命中 "demo"
// (审阅实测)。而 feat. 名单恰恰是 titleMatchTierPoints 最该判成"纯噪音括号、
// 升回精确档"的形态,子串匹配把这个升档逻辑对着它自己的主场用例关掉了。
// distinctRecordingVersionTags 里的拉丁词按非字母数字切词后比对连续词序列即可。
//
// 加中文限定词后,上面这套"切词比对"对它们不成立——中文没有空格分词,
// "伴奏版"整段会被切成**一个**词元(伴/奏/版都是 unicode.IsLetter),永远不会等于
// 词表里裸的"伴奏",词序列比对对中文限定词恒假阴性。中文场景不存在"feat. Oliver Tree"
// 那类去空格后偶然拼出别的词的坑(那是拉丁词专属——中文词本来就没有词间空格可去),
// 所以中文限定词退回子串匹配是安全的,做法上跟 titleVersionTags 完全一致。按 tag 是否
// 含非 ASCII 字符分流,拉丁词的词序列算法原样不动。
func segmentVersionTags(seg string) map[string]bool {
	toks := strings.FieldsFunc(strings.ToLower(seg), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	})
	joined := strings.Join(toks, "")
	// 中文限定词的子串匹配先繁简折叠:词表是简体,「(現場)」不折的话认不出,跟 titleVersionTags
	// (走 normLoose,带繁简)判断不一致。
	simplifiedJoined := toSimplified(joined)
	out := map[string]bool{}
	for _, tag := range distinctRecordingVersionTags {
		// 同 titleVersionTags:集合里放规范键。
		if !isASCIITag(tag) {
			if strings.Contains(simplifiedJoined, tag) {
				out[canonicalVersionTag(tag)] = true
			}
			continue
		}
		tagToks := strings.Fields(tag)
		for i := 0; i+len(tagToks) <= len(toks); i++ {
			match := true
			for j, tt := range tagToks {
				if toks[i+j] != tt {
					match = false
					break
				}
			}
			if match {
				out[canonicalVersionTag(tag)] = true
				break
			}
		}
	}
	if djRemixTagPattern.MatchString(joined) {
		out[djRemixVersionTag] = true
	}
	if isContinuousMixSegment(joined) {
		out[continuousMixVersionTag] = true
	}
	if segmentNamesConcertRecording(simplifiedJoined) {
		out["live"] = true
	}
	// 语种标签走专门的规范化(繁简/中英/单字形态折成同一个键),不走上面两套匹配——
	// 上面的中文子串路径不做 toSimplified,"(粵語)" 会漏;见 languageVersionTagOfSegment。
	if lang := languageVersionTagOfSegment(seg); lang != "" {
		out[lang] = true
	}
	return out
}

// isASCIITag 判断一个版本限定词是不是纯 ASCII(拉丁词表 vs 加的中文词表,
// segmentVersionTags 两套算法的分流依据)。
func isASCIITag(tag string) bool {
	for _, r := range tag {
		if r > unicode.MaxASCII {
			return false
		}
	}
	return true
}

// timedNonEmptyLRCLines:带时间戳且去戳后非空的行数(译文覆盖率判定用)。
func timedNonEmptyLRCLines(lrc string) int {
	n := 0
	for _, line := range strings.Split(lrc, "\n") {
		if !lrcTimestampRe.MatchString(line) {
			continue
		}
		if strings.TrimSpace(replaceLRCTimestamps(line, "")) != "" {
			n++
		}
	}
	return n
}

// kanaRatio:去戳正文中平/片假名字符占非空白字符的比例。判"这首歌是日文形态"用
// (罗马音只对日文歌词有增值)。
func kanaRatio(s string) float64 {
	stripped := replaceLRCTimestamps(s, "")
	total, kana := 0, 0
	for _, r := range stripped {
		if unicode.IsSpace(r) {
			continue
		}
		total++
		if (r >= 0x3041 && r <= 0x309F) || (r >= 0x30A0 && r <= 0x30FF) {
			kana++
		}
	}
	if total == 0 {
		return 0
	}
	return float64(kana) / float64(total)
}

// usableValueAdd 判一份候选的增值内容是否**可用**(可用才配 +50/+30,防"有就加分"变成
// 来源先验借尸还魂):
//   - 译文:语言前缀匹配目标语言(zh 匹配 zh-hans)、本身是带时间戳的逐行 LRC、行数
//     覆盖原文过半(机翻兜底/残缺译文不算);目标语言是中文时,原文本身就是中文的歌
//     不需要中文译文(cjkRatio>0.5 不给分)。
//   - 罗马音:本身带时间轴,且原文歌词是日文形态(kanaRatio>0.05)——给英文歌配的
//     "罗马音"没有增值。只管打分;写进结果的判定更宽,见 usableRomaForResult。
func usableValueAdd(lyrics, tr, trLang, roma, targetLang string) (usableTr, usableRoma bool) {
	// 语言比对只看主语言子标签(zh-hans / zh-Hant / zh 视为同一种):网易云的社区译文
	// 固定记 "zh",用户的目标语言却可能配成 "zh-hans",单向 HasPrefix 会把它判成语言
	// 不符、白白丢掉这条决胜分(审阅)。
	baseLang := func(s string) string {
		if i := strings.IndexAny(s, "-_"); i >= 0 {
			s = s[:i]
		}
		return strings.ToLower(strings.TrimSpace(s))
	}
	// "原文已经是中文,不需要中文译文" 这道闸要排除日文:cjkRatio 只数汉字,而日文汉字
	// 同属 Han,汉字密集的日文歌(文语/演歌)会被误判成中文原文,恰恰丢掉这个维度最有
	// 价值的场景(日文歌 + 网易云中文对照)。用假名占比把日文形态摘出来(审阅)。
	looksChineseOriginal := cjkRatio(lyrics) > 0.5 && kanaRatio(lyrics) <= 0.05
	if tr != "" && targetLang != "" &&
		baseLang(trLang) != "" && baseLang(trLang) == baseLang(targetLang) &&
		isTimedLRC(tr) &&
		2*timedNonEmptyLRCLines(tr) >= timedNonEmptyLRCLines(lyrics) &&
		!(baseLang(targetLang) == "zh" && looksChineseOriginal) {
		usableTr = true
	}
	if roma != "" && isTimedLRC(roma) && kanaRatio(lyrics) > 0.05 {
		usableRoma = true
	}
	return
}

// usableRomaForResult:胜出候选自带的罗马音能不能写进结果。比打分那道宽:日文 / 韩文 / 中文原文都收
// (中文拼音在界面上默认关,由用户的语言开关决定显不显示),但罗马音本身的主要文字必须是拉丁字母 ——
// 挡掉把谐音字或原文当罗马音的轨。打分仍只认日文(usableValueAdd),别把这里放宽进打分:中文歌的
// 源大多带拼音,那样会给一个默认看不见的东西加分、改掉大批中文歌的选源。
func usableRomaForResult(lyrics, roma string) bool {
	return roma != "" && isTimedLRC(roma) && romaWorthyLyrics(lyrics) &&
		dominantScript(replaceLRCTimestamps(roma, "")) == scriptLatin
}

// romaWorthyLyrics:这份原文值得配罗马音 —— 日文 / 韩文 / 中文(romaScriptOf 判得出来)。
func romaWorthyLyrics(lyrics string) bool {
	return romaScriptOf(lyrics) != scriptNone
}

// romaScriptLineShare:含谚文 / 汉字的行占到这个比例,就算这首歌要罗马音。按行算、不按字数算:
// 韩文歌常夹大段英文,一个谚文音节是一个字、一个英文词是好几个字母,按字数会把韩文压下去。
const romaScriptLineShare = 0.2

// romaScriptOf:这首歌该配哪种罗马音 —— scriptKana(日文,假名占比过 0.05)、scriptHangul、scriptHan,
// 都不是时 scriptNone。
func romaScriptOf(lyrics string) lyricScript {
	if kanaRatio(lyrics) > 0.05 {
		return scriptKana
	}
	lines, hangul, han := 0, 0, 0
	for _, line := range strings.Split(replaceLRCTimestamps(lyrics, ""), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		lines++
		hasHangul, hasHan := false, false
		for _, r := range line {
			switch {
			case unicode.Is(unicode.Hangul, r):
				hasHangul = true
			case unicode.Is(unicode.Han, r):
				hasHan = true
			}
		}
		if hasHangul {
			hangul++
		} else if hasHan {
			han++
		}
	}
	if lines == 0 {
		return scriptNone
	}
	switch {
	case float64(hangul) >= float64(lines)*romaScriptLineShare:
		return scriptHangul
	case float64(han) >= float64(lines)*romaScriptLineShare:
		return scriptHan
	}
	return scriptNone
}

// bilingualTitleEqual 判两个 normLoose 之后的标题是不是「同名的中英双语写法」:
// 短的是长的前缀,短的含汉字,长的多出的尾巴**全是拉丁字母**;外文原名在前、中文名缀在后
// (「Bengawan Solo (美丽的梭罗河)」)同样认,短的是长的后缀、多出的头**全是拉丁字母**。见 09 章决策 365。
//
// 三个约束各挡一类误伤:
//   - 「前缀含汉字」:纯英文歌不适用 —— "Love" vs "Love Song" 是两首歌,不能因为
//     后者以前者开头就算同一首(这正是删掉的"双向子串包含"的定时炸弹,
//     这条规则只对中文标题+英文别名这个特定形态开口子);
//   - 「尾巴全是字母」:数字不算 —— "起源" vs "起源2" 是两首歌;
//   - 「前缀关系」而不是子串:英文别名只会缀在后面,不会插在中间。
func bilingualTitleEqual(a, b string) bool {
	short, long := a, b
	if len(short) > len(long) {
		short, long = long, short
	}
	if short == "" || len(short) == len(long) || !containsHan(short) {
		return false
	}
	switch {
	case strings.HasPrefix(long, short):
		return latinAliasPart(long[len(short):])
	case strings.HasSuffix(long, short):
		return latinAliasPart(long[:len(long)-len(short)])
	}
	return false
}

// latinAliasPart:双语标题里多出来的那一段能不能当外文别名 —— 全是拉丁字母,而且不正好是一个版本限定词
// (「稻香 Live」「Remix 稻香」这种不带括号的写法是另一个版本,不是别名)。
func latinAliasPart(part string) bool {
	for _, r := range part {
		if r < 'a' || r > 'z' {
			return false
		}
	}
	for _, tag := range distinctRecordingVersionTags {
		if isASCIITag(tag) && part == normLoose(tag) {
			return false
		}
	}
	return true
}

// wordTimingCoverageFloor 是"这份逐字数据算不算数"的下限:YRC 覆盖到的最后时刻,至少要
// 达到整行歌词最后时刻的这个比例。
//
// 为什么需要这道闸:修 QQ 的 QRC 截断 bug 时发现,**残缺的逐字数据在系统里
// 长得跟完整的一模一样** —— 只要 YRC 非空,hasWordTiming 就是真、打分照拿逐字加权
// (scoreLyricCandidate 给 +400),而且 enrich 里"已经有逐字就不再重试"那条也会认它。
// 于是一份只覆盖前 19% 的残片,既挤掉了别的源、又不会被自愈,用户看到的是"标着有逐字,
// 前半段有效果后面突然没了"。
//
// 阈值 0.5 是照实测数据定的:扫过本机 136 条有逐字的缓存条目,被截断那条覆盖 19.1%,
// 而**正常**条目最低的一条是 85.4%(netease,差在 LRC 末尾的空行/署名行上),中间隔着
// 一大段空白,取 0.5 两边都不擦边。
const wordTimingCoverageFloor = 0.5

// usableWordTiming 判断一份逐字数据是不是完整到可以拿来用。
//
// 拿不准就放行(返回 true):任一侧缺时间戳时无从比较,而误杀一份好的逐字比放过一份残片
// 更亏 —— 逐字是这套打分里最值钱的东西。
func usableWordTiming(lyrics, yrc string) bool {
	if yrc == "" {
		return false
	}
	lrcEnd := lastLRCTimestampMs(lyrics)
	yrcEnd := lastYRCTimestampMs(yrc)
	if lrcEnd <= 0 || yrcEnd <= 0 {
		return true
	}
	return float64(yrcEnd) >= float64(lrcEnd)*wordTimingCoverageFloor
}

// usableYRC 是 usableWordTiming 的取值版:残缺就当没有,别把残片带进候选。
// 留着残片的话它照样会被写进缓存、导出成 .yrc 文件,渲染时前半段有逐字后半段没有。
func usableYRC(lyrics, yrc string) string {
	if !usableWordTiming(lyrics, yrc) {
		return ""
	}
	return yrc
}

// lastLRCTimestampMs 返回整行歌词里最晚的时间戳(毫秒)。行首连着的几个时间戳都看(压缩 LRC 一行挂好几个,
// 顺序不保证),见 lastLRCTimestampSecs。
func lastLRCTimestampMs(lyrics string) int {
	best := 0
	for _, line := range strings.Split(lyrics, "\n") {
		head := lrcLeadingTimeTagsRegex.FindString(line)
		for _, m := range lrcTimestampCaptureRe.FindAllStringSubmatch(head, -1) {
			if ms := lrcCaptureMs(m); ms > best {
				best = ms
			}
		}
	}
	return best
}

// lastYRCTimestampMs 返回逐字数据里最后一行的结束时刻(行首 [起始,时长])。
func lastYRCTimestampMs(yrc string) int {
	best := 0
	for _, line := range strings.Split(yrc, "\n") {
		m := yrcLineTimeRegex.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		start, _ := strconv.Atoi(m[1])
		dur, _ := strconv.Atoi(m[2])
		if start+dur > best {
			best = start + dur
		}
	}
	return best
}

var (
	// lrcLeadingTimeTagsRegex:行首连着的那一串时间戳(中间可以有空白)。
	lrcLeadingTimeTagsRegex = lazyRE(`^(?:\s*\[\d+:\d+(?:[.:]\d+)?\])+`)
	yrcLineTimeRegex        = lazyRE(`^\[(\d+),(\d+)\]`)
)
