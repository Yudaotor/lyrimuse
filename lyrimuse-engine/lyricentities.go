package main

import (
	"fmt"
	"html"
	"log"
	"regexp"
	"strconv"
	"strings"
)

// 歌词正文里的 HTML / XML 字符实体(现象是 Prince《Free》的灵动岛歌词里满屏
// `they&apos;re` 这种"乱码")。
//
// 这是歌词源自己数据库里的脏数据,不是我们转义链路的 bug(json 解码早就正常完成了)。全库
// 核实(4145 条缓存,按 lyrics_source 分组数实体):酷狗 1695 条里 11 条命中——`&apos;` 382 处、
// `&quot;` 6、`&amp;` 4,全是英文老歌 + 少数国语歌,整行歌词与逐字(KRC)两轨**同样**带着;网易云
// 1203 条里 1 条 `&nbsp;`(Chaka Khan《Fool's Paradise》"Whoa&nbsp;?");QQ 842 /
// LRCLIB 74 / AMLL 16 零命中。`&apos;` 连 HTML4 都不认(它是 XML 预定义实体),说明是上传端某个
// XML 工具链把整份词转义了一遍就这么入库了。
//
// 决策 #34(网易云 `\'`)那次刻意只做定点替换、不做通用清洗器,理由是"命中面就一种组合,做通用
// 反而可能误吃真实歌词"。这次不同:①第二个源、四种实体、还带 XML 味的 `&apos;`,再定点替换等于
// 每出一种加一行;②字符实体本身是有精确语法的编码(`&名字;` / `&#十进制;` / `&#x十六进制;`),
// 按语法认、只解标准库认识的实体名,不存在"误吃真实歌词"的开放性——下面三条边界把它收得比
// 裸 html.UnescapeString 严得多。
//
// 三条边界(单测 lyricentities_test.go 逐条钉着):
//   - **只认带分号收尾的实体**。html.UnescapeString 按 HTML5 规范会把 `&amp` `&lt` `&not` `&copy`
//     这些**不带分号的遗留实体**也解掉——歌词里 "Q&A" "R&B" "rock&roll" 后面紧跟字母的写法
//     不少,"&notice" 会被它咬成 "¬ice"。所以先用正则圈出 `&…;` 整段,再只对这一段调标准库。
//   - **不认识的实体名原样保留**(标准库解不动就是原样,比如 "R&B;")。
//   - **解出来是控制字符的不换**(`&#10;` 之类会把 LRC 一行拆成两行、把行结构打乱);`&nbsp;`
//     (以及 `&#160;` 等一切解成 U+00A0 的)换成**普通空格**而不是 NBSP——它在源里就是编辑器塞的
//     一个空格,留 NBSP 只会让换行 / 跑马灯 / 指纹归一化多一种空白要认。
//
// **解到不再变为止**:`&amp;apos;` 先解成 `&apos;`、再解成 `'`。这样同一段文本解几遍结果都一样(幂等),
// 不靠调用方保证只解一次:恢复备份、切换歌词目录会作废迁移水位、让 migrateLyricEntities 全库重跑,而从 lyrics/
// 文件导回来的正文分不出解没解过(有的导出时已经解过,更老的没解过),只解一层的话每重跑一次就多解一层。
// 代价:正文里本来就写着实体文字的(歌词里写 `&lt;3`)也会被解成字符,歌词里几乎碰不到。源头多重转义的
// (`&amp;apos;`)解到底正是想要的 `'`。
var lyricEntityRe = regexp.MustCompile(`&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});`)

// decodeLyricEntities 把一段歌词文本里的字符实体还原成字符。没有 `&` 的文本零分配直接返回
// (全库 99.7% 的歌词走这条早退)。
func decodeLyricEntities(s string) string {
	// 每一轮至少把一个实体换成更短的字符,轮数有上限只是保险。
	for range lyricEntityMaxRounds {
		if !strings.Contains(s, "&") {
			return s
		}
		next := decodeLyricEntitiesOnce(s)
		if next == s {
			return s
		}
		s = next
	}
	return s
}

// lyricEntityMaxRounds:decodeLyricEntities 最多解几轮。真实数据里最多见过两层。
const lyricEntityMaxRounds = 8

// decodeLyricEntitiesOnce:把每个实体解一层(正则匹配完 `&amp;` 之后从它后面继续扫,不回头)。
func decodeLyricEntitiesOnce(s string) string {
	return lyricEntityRe.ReplaceAllStringFunc(s, func(m string) string {
		u := html.UnescapeString(m)
		if u == m {
			return m // 标准库不认识的实体名(歌词里的 "R&B;" 之类),原样留下
		}
		if u == "\u00a0" {
			return " "
		}
		// 解出替换字符的(`&#0;`、`&#xD800;` 这类非法码位,标准库按 HTML5 换成 U+FFFD):原样留着,不把一个
		// 看得懂的实体换成一个看不懂的问号框。
		if strings.ContainsRune(u, '\ufffd') {
			return m
		}
		for _, r := range u {
			if r < 0x20 || r == 0x7f {
				return m // 控制字符不该出现在歌词里,宁可原样留着也不要把行结构打乱
			}
		}
		return u
	})
}

// decodeYRCEntities 是逐字轨(YRC 语法)的 decodeLyricEntities:逐字词按字切的源会把一个实体拆进几个词
// (`(…)&(…)apos(…);`),中间隔着计时标记,整份文本上认不出来。先把拼起来恰好是一个认得的实体的那几个词并成一个
// (起点取第一个词的,终点取最后一个词的),再整份解。见 09 章决策 399。
func decodeYRCEntities(yrc string) string {
	return decodeLyricEntities(joinYRCSplitEntities(yrc))
}

// joinYRCSplitEntities:逐行处理计时行(`[` 开头、带词条的),没有 `&` 的行原样不动。
func joinYRCSplitEntities(yrc string) string {
	if !strings.Contains(yrc, "&") {
		return yrc
	}
	lines := strings.Split(yrc, "\n")
	changed := false
	for i, line := range lines {
		if !strings.HasPrefix(line, "[") || !strings.Contains(line, "&") {
			continue
		}
		if fixed, ok := joinYRCLineEntities(line); ok {
			lines[i] = fixed
			changed = true
		}
	}
	if !changed {
		return yrc
	}
	return strings.Join(lines, "\n")
}

type yrcEntityToken struct {
	start, end int64
	flag, text string
	decoded    bool // 文本被解过实体
}

// joinYRCLineEntities:一行里跨词的实体并成一个词并解开。每轮先把词里的实体各自解开,再并一处跨词的,直到不再变
// (`&amp;` 解开后才跟后面的 `apos;` 拼成新的实体)。解出来只剩空白的词(`&nbsp;`)照 yrcMergeWhitespaceTokens
// 的规矩并进前一个词。
func joinYRCLineEntities(line string) (string, bool) {
	locs := yrcWordTokenRe.FindAllStringSubmatchIndex(line, -1)
	if len(locs) < 2 {
		return line, false
	}
	head := line[:locs[0][0]]
	toks := make([]yrcEntityToken, 0, len(locs))
	for i, m := range locs {
		start, _ := strconv.ParseInt(line[m[2]:m[3]], 10, 64)
		dur, _ := strconv.ParseInt(line[m[4]:m[5]], 10, 64)
		textEnd := len(line)
		if i+1 < len(locs) {
			textEnd = locs[i+1][0]
		}
		toks = append(toks, yrcEntityToken{start: start, end: start + dur, flag: line[m[6]:m[7]], text: line[m[1]:textEnd]})
	}
	joined := false
	for { // 每并一次词数少一个,一定停得下来
		for i := range toks {
			if d := decodeLyricEntities(toks[i].text); d != toks[i].text {
				toks[i].text, toks[i].decoded = d, true
			}
		}
		next, ok := joinSpanningEntity(toks)
		if !ok {
			break
		}
		toks, joined = next, true
	}
	if !joined {
		return line, false
	}
	out := make([]yrcEntityToken, 0, len(toks))
	prefix := ""
	for _, t := range toks {
		if t.decoded && t.text != "" && strings.TrimSpace(t.text) == "" {
			if n := len(out); n > 0 {
				out[n-1].text += t.text
				out[n-1].end = max(out[n-1].end, t.end)
			} else {
				prefix += t.text
			}
			continue
		}
		t.text = prefix + t.text
		prefix = ""
		out = append(out, t)
	}
	if len(out) == 0 {
		return line, false
	}
	var b strings.Builder
	b.WriteString(head)
	for _, t := range out {
		fmt.Fprintf(&b, "(%d,%d,%s)%s", t.start, t.end-t.start, t.flag, t.text)
	}
	return b.String(), true
}

// joinSpanningEntity 找出第一处跨词、解得开的实体,把那几个词并成一个(文本解开);没有时 ok=false。
func joinSpanningEntity(toks []yrcEntityToken) (next []yrcEntityToken, ok bool) {
	var all strings.Builder
	owner := make([]int, 0, 64) // 拼起来的文本里每个字节属于第几个词
	for i, t := range toks {
		all.WriteString(t.text)
		for range len(t.text) {
			owner = append(owner, i)
		}
	}
	text := all.String()
	for _, m := range lyricEntityRe.FindAllStringIndex(text, -1) {
		first, last := owner[m[0]], owner[m[1]-1]
		if first == last || decodeLyricEntitiesOnce(text[m[0]:m[1]]) == text[m[0]:m[1]] {
			continue
		}
		merged := yrcEntityToken{start: toks[first].start, end: toks[first].end, flag: toks[first].flag, decoded: true}
		var body strings.Builder
		for _, t := range toks[first : last+1] {
			body.WriteString(t.text)
			merged.end = max(merged.end, t.end)
		}
		merged.text = decodeLyricEntities(body.String())
		next = make([]yrcEntityToken, 0, len(toks)-(last-first))
		next = append(next, toks[:first]...)
		next = append(next, merged)
		next = append(next, toks[last+1:]...)
		return next, true
	}
	return nil, false
}

// decodeLyricSourceResultEntities 对一路源应答里**所有**歌词文本字段过一遍 decodeLyricEntities,
// 返回副本(lyricSourceResult 是值类型,改的是拷贝)。各源一视同仁:实体是编码层面的东西,
// 哪个源的 JSON / XML / KRC 里带着都一样该解;今天没命中的源不代表明天不会。
//
// 不动 matchTitle / matchArtist / matchAlbum:那是各源搜索接口给的曲目元信息,全库决策存档
// (lyrics_decision 里每条候选的 title / artist / album)零命中,而且它们参与标题 / 歌手比对,
// 不该在这里顺手改。
//
// 同一个门口顺带还原 UTF-8 被当 Windows-1252 解出来的乱码(repairLyricMojibake,见 lyricmojibake.go)。
//
// 整份是唱名谱的当成没有歌词(dropSolfegeNotation)。只在这道门口判,存量不迁移:用户手选过的不动。
//
// 也顺带统一换行和开头的 BOM(normalizeLyricText):酷狗的歌词几乎全是 CRLF、三分之一开头带 BOM,QQ 偶有
// CRLF。存量由 migrateLyricLineEndings 统一成同一个样子,两头一致,重评才不会把「只差换行」当成正文变了。
func decodeLyricSourceResultEntities(r lyricSourceResult) lyricSourceResult {
	clean := func(s string) string {
		return dropSolfegeNotation(repairLyricMojibake(decodeLyricEntities(normalizeLyricText(s))))
	}
	cleanYRC := func(s string) string {
		return dropSolfegeNotation(repairLyricMojibake(decodeYRCEntities(normalizeLyricText(s))))
	}
	r.lyr = clean(r.lyr)
	r.yrc = cleanYRC(r.yrc)
	r.tr = clean(r.tr)
	r.roma = clean(r.roma)
	r.bg = cleanYRC(r.bg)
	r.ne.Lyrics = clean(r.ne.Lyrics)
	r.ne.PlainLyrics = clean(r.ne.PlainLyrics)
	r.ne.Trans = clean(r.ne.Trans)
	r.ne.Roma = clean(r.ne.Roma)
	r.ne.YRC = cleanYRC(r.ne.YRC)
	r.amll.lrc = clean(r.amll.lrc)
	r.amll.yrc = cleanYRC(r.amll.yrc)
	r.amll.tr = clean(r.amll.tr)
	r.amll.roma = clean(r.amll.roma)
	r.amll.bg = cleanYRC(r.amll.bg)
	return r
}

// decodeLyricSourceEntities 是 rankLyricSourceResults 的第一步:把这一轮各源原始应答里的歌词
// 文本全部解一遍,返回**新** map、不改调用方那份。两个理由:
//   - fetchScoredLyricCandidatesStreaming 每来一个源就拿**同一份** raw 全量重跑一次 rank,原地
//     改的话每一轮都在改调用方手里那份;
//   - 回归金标集(lyricSourceResultTap → testdata/lyricsgolden)固化的是各源**原始**应答,回放
//     时同样走 rank、在这里解——跟生产同一条路,而不是把解过的文本当原始应答存进样本。
//
// 放在 rank 这一个门口而不是各源自己的适配器里:候选、决策存档、「搜索候选歌词」弹窗的预览、
// 手动采纳写进缓存的正文,全部从 rank 的产物里来,一处解完下游全干净。
func decodeLyricSourceEntities(raw map[string]lyricSourceResult) map[string]lyricSourceResult {
	out := make(map[string]lyricSourceResult, len(raw))
	for k, r := range raw {
		out[k] = decodeLyricSourceResultEntities(r)
	}
	return out
}

// migrateLyricEntities 对**存量** enrich 缓存跑一遍 decodeLyricEntities(五个歌词文本字段:
// lyrics / lyrics_tr / lyrics_roma / lyrics_yrc / plain_lyrics)。rank 那道门只管新抓取的;
// 已经落盘的那 12 条(见文件头)不靠它就要等下次重新解析才自愈——而这些歌多半早就锁定 /
// 有 pin,根本不会再解析。
//
// 调用时机(main.go):importLyricsFromFiles 之后(lyrics/ 文件夹赢完,改的才是权威内容)、
// exportLyricsFiles 之前(修完由 export 把干净的正文写回导出文件);也必须在
// migrateManualPickMarks 之前(那一步按最终正文算指纹)。形态照抄 migrateYRCWhitespaceTokens。
// 带水位闸(见 migrationLyricEntities):解码是幂等的,水位只是省掉每次启动全库扫一遍;水位被作废后全库重跑,
// 解过的正文不会再变。
//
// 不跳过 manual_lyrics:跟 migrateYRCWhitespaceTokens 同一口径——这是无损的格式规范化(词一个
// 不变,只是把编码还原),不是自愈路径换内容;用户锁住的正是那份词,`they&apos;re` 显示成
// `they're` 是他要的。手动选定留痕 manual_pick_sha 同理:改前跟正文对得上的,改后按新正文重算,
// 否则这一步会把「选过、还是他选的那份」的歌无声改判成「已被换掉」(ManualPickLock.state)。
//
// 已知代价(接受,08 章早有结论):App 侧单曲时间轴校正值的 key 含 lyrics+yrc 的内容指纹,正文
// 一变旧值就查不到——跟 rescore / 重挂时间轴 / 空白词条清洗改正文时一样,受影响的歌要重调一次。
func migrateLyricEntities() {
	scope := migrationScopeOf(migrationLyricEntities, migrationLyricEntitiesVersion)
	if scope.skip() {
		return
	}
	enrichMu.Lock()
	fixed := 0
	for k, e := range scope.entries() {
		lyrics := decodeLyricEntities(e.Lyrics.String())
		tr := decodeLyricEntities(e.LyricsTr.String())
		roma := decodeLyricEntities(e.LyricsRoma.String())
		yrc := decodeYRCEntities(e.LyricsYRC.String())
		plain := decodeLyricEntities(e.PlainLyrics.String())
		bg := decodeYRCEntities(e.LyricsBG.String())
		if e.Lyrics.EqualString(lyrics) && e.LyricsTr.EqualString(tr) && e.LyricsRoma.EqualString(roma) && e.LyricsYRC.EqualString(yrc) && e.PlainLyrics.EqualString(plain) &&
			e.LyricsBG.EqualString(bg) {
			continue
		}
		e.rebindLyricsConfirmation(lyrics)
		if e.ManualPickSHA != "" && e.ManualPickSHA == manualPickFingerprint(e.Lyrics.String()) {
			e.ManualPickSHA = manualPickFingerprint(lyrics)
		}
		e.Lyrics, e.LyricsTr, e.LyricsRoma, e.LyricsYRC, e.PlainLyrics, e.LyricsBG = bt(lyrics), bt(tr), bt(roma), bt(yrc), bt(plain), bt(bg)
		dropDanglingPlainLyricsSource(&e)
		enrichCache[k] = e
		fixed++
	}
	if fixed > 0 {
		// 必须显式置脏,否则 saveEnrichCache 是空操作——同 migrateLyricTimelines 里那条
		// 一样的坑。
		enrichDirty = true
	}
	enrichMu.Unlock()
	if fixed > 0 {
		log.Printf("lyric entity migration: decoded HTML entities in %d entries", fixed)
		saveEnrichCache()
	}
	markMigrationDone(migrationLyricEntities, migrationLyricEntitiesVersion)
}
