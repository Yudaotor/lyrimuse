package main

import (
	"context"
	"encoding/json"
	"log"
	neturl "net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// any-listen(跨平台私人音乐播放服务,桌面版是 Electron 壳)自己的歌词库,只读,读不动当没有:
//
//   - `AnyListenDatas/anylisten.data.db` 的 `lyric` 表:放过的歌各一行,UNIQUE(id, type),
//     `type` 恒为 `raw`。`id` 是**来源平台**的曲目 id(`kg_` 酷狗 / `wy_` 网易;本机 69 行里
//     kg 19、wy 50),不是系统会话报的 `contentItemIdentifier`(那是个 UUID),所以认这一首
//     只能比歌名和歌手。
//   - `name` / `singer` 就是系统会话里报的歌名、歌手;`interval` 是 `04:17` 这样的曲长。
//   - `lyric` 一格里按**真实换行**分段,每段是 JSON 引号包着、内含字面 `\n` 的一份歌词,
//     段前缀标这一轨是什么:
//       段 0 无前缀  → 纯 LRC 原文
//       `tlyric|`    → 译文(国内平台的译文固定中文)
//       `rlyric|`    → 音译(有的平台给日文、韩文歌的罗马音)
//       `awlyric|`   → 逐字版:行时间戳 + `<相对行首毫秒,时长>` 字标记
//     本机 69 行:纯文本 69、译文 48、逐字 59。分段见 anyListenSplitLyric。
//
// 它**不是歌词源**(同 KKBOX 本地歌词、洛雪本地歌词):不能按歌名搜,只有 any-listen 放过的歌
// 才有,不进源清单、没有开关。players.json 里它的 nativeLyricSource 填这个源名,用它放歌时
// 享受同源加权。SQLite 走 /usr/bin/sqlite3(理由见 qqlocal.go),只读 URI 见 anyListenSQL。
//
// 系统会话里报的歌名、歌手就是表里这一条的 name、singer。

// anyListenLocalLyricsSource:any-listen 本地歌词那份候选的来源名。见文件头注:不是歌词源,
// 只有它放过的歌才有,players.json 的 nativeLyricSource 填它。
const anyListenLocalLyricsSource = "anylisten"

// anyListenDataDirOverride 让单测把 AnyListenDatas 指到临时目录。空 = 用真实路径。
var anyListenDataDirOverride string

func anyListenDataDir() string {
	if anyListenDataDirOverride != "" {
		return anyListenDataDirOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, "Library", "Application Support", "any-listen", "AnyListenDatas")
}

func anyListenDBPath() string {
	dir := anyListenDataDir()
	if dir == "" {
		return ""
	}
	return filepath.Join(dir, "anylisten.data.db")
}

// anyListenSQLString:SQL 字符串字面量的转义,同 lxMusicSQLString / kuwoSQLString。
func anyListenSQLString(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }

// anyListenSQL 只读跑一条查询,结果解进 out。空结果算成功(解不出东西由调用方判)。
//
// 库是 WAL 模式:先按 mode=ro 打开,读得到还没并回主库的改动;它退出时并完、删了 -wal / -shm 的话只读连接建不了它们、
// 打不开,这时改用 mode=ro&immutable=1。别退回读写连接,immutable 一定跟 mode=ro 一起带(见 02 章决策 300)。
func anyListenSQL(ctx context.Context, query string, out any) error {
	db := anyListenDBPath()
	if db == "" {
		return os.ErrNotExist
	}
	if _, err := os.Stat(db); err != nil {
		return err
	}
	// net/url 组 URI:路径里的 #、?、%、空格要转义,不然 sqlite 按 URI 拆开,打开的是别的文件(同 lxMusicSQL)。
	run := func(mode string) ([]byte, error) {
		uri := (&neturl.URL{Scheme: "file", Path: db, RawQuery: mode}).String()
		return exec.CommandContext(ctx, "/usr/bin/sqlite3", "-json", uri, query).Output()
	}
	raw, err := run("mode=ro")
	if err != nil {
		if _, walErr := os.Stat(db + "-wal"); walErr != nil {
			raw, err = run("mode=ro&immutable=1")
		}
	}
	if err != nil {
		if sqliteSchemaMismatch(err) {
			noteParserUnrecognized("any-listen-library", sqliteErrorDetail(err))
		}
		return err
	}
	if strings.TrimSpace(string(raw)) == "" {
		return nil
	}
	return json.Unmarshal(raw, out)
}

// anyListenSplitLyric 把 lyric 一格拆成四轨:纯 LRC、译文、音译(`rlyric|`)、逐字版。分段规则见文件头注。
// 段认不出前缀或 JSON 解不开就跳过 —— 几轨里至少有一轨可用就够,不必整格报废。
func anyListenSplitLyric(raw string) (plain, trans, roma, word string) {
	for _, seg := range strings.Split(raw, "\n") {
		if strings.TrimSpace(seg) == "" {
			continue
		}
		prefix := ""
		if !strings.HasPrefix(seg, `"`) {
			// 带前缀的段:`tlyric|"<正文>"`。竖线只可能在前缀位置 —— 正文被 JSON 引号包着,
			// 而前缀恒在引号之前,所以取第一个竖线是安全的。
			i := strings.Index(seg, "|")
			if i < 0 {
				continue
			}
			prefix, seg = seg[:i], seg[i+1:]
		}
		var text string
		if err := json.Unmarshal([]byte(seg), &text); err != nil {
			continue
		}
		switch prefix {
		case "":
			plain = text
		case "tlyric":
			trans = text
		case "rlyric":
			roma = text
		case "awlyric":
			word = text
		}
	}
	return plain, trans, roma, word
}

var (
	anyListenWordLineRe = regexp.MustCompile(`^\[(\d+):(\d+)(?:\.(\d{1,3}))?\](.*)$`)
	anyListenWordMarkRe = regexp.MustCompile(`<(\d+),(\d+)>`)
)

// anyListenWordsToYRC 把 any-listen 逐字版(`[mm:ss.xxx]<相对行首的毫秒,时长>字…`)转成 YRC:
// `[行始,行长](词始,词长,0)词…`,词始为绝对毫秒。
//
// 格式与洛雪的逐字版**逐字相同**(行时间戳 + 同样的字标记),转换也相同 —— 但按仓库的房规
// 各源各写一份(本仓已有 krcToYRC / kuwoLrcxToYRC / lxMusicWordsToYRC / miguMRCToYRC /
// qrcToYRC / enhancedLRCToYRC 六份,互相在注释里交叉引用),不抽公共:抽了就得连着改六处
// 的测试,而它们各自的边界(元数据行、空白合并、行首截断)并不一样。语义见 lxMusicWordsToYRC。
func anyListenWordsToYRC(text string) string {
	text = strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n")
	type word struct {
		start, end int
		text       string
	}
	var out []string
	for _, line := range strings.Split(text, "\n") {
		m := anyListenWordLineRe.FindStringSubmatch(strings.TrimSpace(line))
		if m == nil {
			continue
		}
		mm, _ := strconv.Atoi(m[1])
		ss, _ := strconv.Atoi(m[2])
		frac, _ := strconv.Atoi(m[3])
		switch len(m[3]) {
		case 1:
			frac *= 100
		case 2:
			frac *= 10
		}
		lineStart := (mm*60+ss)*1000 + frac
		body := m[4]
		locs := anyListenWordMarkRe.FindAllStringSubmatchIndex(body, -1)
		if len(locs) == 0 {
			continue
		}
		var words []word
		for i, loc := range locs {
			off, _ := strconv.Atoi(body[loc[2]:loc[3]])
			dur, _ := strconv.Atoi(body[loc[4]:loc[5]])
			end := len(body)
			if i+1 < len(locs) {
				end = locs[i+1][0]
			}
			start := lineStart + off
			if n := len(words); n > 0 && start < words[n-1].end {
				words[n-1].end = max(start, words[n-1].start)
			}
			words = append(words, word{start: start, end: start + dur, text: body[loc[1]:end]})
		}
		hasText, lineEnd := false, lineStart
		for _, w := range words {
			hasText = hasText || strings.TrimSpace(w.text) != ""
			lineEnd = max(lineEnd, w.end)
		}
		if !hasText {
			continue
		}
		var b strings.Builder
		b.WriteString(strconv.Itoa(lineStart))
		b.WriteString(",")
		b.WriteString(strconv.Itoa(lineEnd - lineStart))
		line := "[" + b.String() + "]"
		var lb strings.Builder
		lb.WriteString(line)
		for _, w := range words {
			lb.WriteString("(")
			lb.WriteString(strconv.Itoa(w.start))
			lb.WriteString(",")
			lb.WriteString(strconv.Itoa(w.end - w.start))
			lb.WriteString(",0)")
			lb.WriteString(w.text)
		}
		out = append(out, lb.String())
	}
	if len(out) == 0 {
		return ""
	}
	merged, _ := yrcMergeWhitespaceTokens(strings.Join(out, "\n"))
	return merged
}

// anyListenLocalProvider 把 any-listen 存下的歌词接到统一接口上:正在用它放这首时按歌名、歌手在它的歌词库里认
// (anyListenLocalLyricsFor,最多等 3 秒);不是在用它放、库里没有时交空结果。
type anyListenLocalProvider struct{ desc *ProviderDescriptor }

func (p anyListenLocalProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p anyListenLocalProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	artist, title, _ := env.IdentityFields()
	r, _ := anyListenLocalLyricsFor(ctx, artist, title, q.DurationSecs)
	return r
}

// anyListenIntervalSeconds 把 "04:17" 这样的曲长换成秒。认不出返回 0(= 没给)。
func anyListenIntervalSeconds(s string) float64 {
	parts := strings.Split(strings.TrimSpace(s), ":")
	if len(parts) != 2 {
		return 0
	}
	m, err1 := strconv.Atoi(strings.TrimSpace(parts[0]))
	sec, err2 := strconv.Atoi(strings.TrimSpace(parts[1]))
	if err1 != nil || err2 != nil || m < 0 || sec < 0 || sec > 59 {
		return 0
	}
	return float64(m*60 + sec)
}

// anyListenNormalizeTitle 比歌名用的归一:trim、折叠大小写、去掉尾部的 "(Explicit)" /
// "(Remastered)" 这类版本尾巴。any-listen 库里同一首常同时存着带尾巴和不带的两条(本机
// "Rolling in the Deep" 与 "Rolling in the Deep (Explicit)" 各有好几条),而系统会话报的是
// 不带的那份,不归一就一条都配不上。只剥**最后一层**括号,避免把 "Song (Live) (Remastered)"
// 剥成不像歌名的东西。
func anyListenNormalizeTitle(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.LastIndex(s, " ("); i > 0 && strings.HasSuffix(s, ")") {
		s = strings.TrimSpace(s[:i])
	}
	return strings.ToLower(s)
}

// anyListenLyricRow 是 lyric 表的一行。
type anyListenLyricRow struct {
	Name     string `json:"name"`
	Singer   string `json:"singer"`
	Interval string `json:"interval"`
	Lyric    string `json:"lyric"`
}

// anyListenLocalLyricsFor 给歌词检索用:正在用 any-listen 放在线歌曲时才读,换成一份跟各歌词源同形
// 的原始应答。身份是表里这一条的 name/singer(平台 id 系统会话不报),歌词是它自己存下的那份,
// 置 identityFromLocalClient。
//
// 同一首歌表里常有好几条(不同平台、不同版本):先要求归一后的歌名相等,再按时长接近挑,
// 同分里带逐字的优先 —— 逐字那份才是这个源的价值所在(纯 LRC 各歌词源都能给)。
// 按歌手认不出(歌手报空,或表里那条的 singer 跟会话报的对不上)时按队列里认出的这一条的 id 查(anyListenLyricsByQueueID)。
func anyListenLocalLyricsFor(ctx context.Context, artist, title string, durationSecs float64) (lyricSourceResult, bool) {
	if !isNativeLyricSource(anyListenLocalLyricsSource) {
		return lyricSourceResult{}, false
	}
	artist, title = strings.TrimSpace(artist), strings.TrimSpace(title)
	if title == "" {
		return lyricSourceResult{}, false
	}
	// 放的是本机文件:它自己用的是文件旁的 .lrc、文件里的歌词(localfile 那份),这张表只存在线歌曲,同名同歌手的在线歌那条不是这首的。
	if localFilePathFor(ctx, artist, title) != "" {
		return lyricSourceResult{}, false
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	if artist != "" {
		if r, ok := anyListenLyricsBySinger(ctx, artist, title, durationSecs); ok {
			return r, true
		}
	}
	return anyListenLyricsByQueueID(ctx, artist, title)
}

// anyListenLyricsBySinger 按会话报的歌手、歌名在 lyric 表里挑一条(规则见 anyListenLocalLyricsFor)。
func anyListenLyricsBySinger(ctx context.Context, artist, title string, durationSecs float64) (lyricSourceResult, bool) {
	var rows []anyListenLyricRow
	// 用户在它里面改过的那份(type 'edited')排在它取来的原版('raw')前面,同分时用改过的,同它自己显示的一样。
	query := `SELECT name, singer, interval, lyric FROM lyric WHERE singer = ` + anyListenSQLString(artist) +
		` ORDER BY type = 'edited' DESC`
	if err := anyListenSQL(ctx, query, &rows); err != nil {
		return lyricSourceResult{}, false
	}
	want := anyListenNormalizeTitle(title)
	var best *anyListenLyricRow
	bestScore := 0
	for i := range rows {
		if anyListenNormalizeTitle(rows[i].Name) != want {
			continue
		}
		plain, _, _, word := anyListenSplitLyric(rows[i].Lyric)
		if strings.TrimSpace(plain) == "" {
			continue
		}
		score := 1
		if dur := anyListenIntervalSeconds(rows[i].Interval); dur > 0 && durationSecs > 0 {
			// 时长差在 durationMismatch 那道 12% 以内算对上;对不上的排后面,不直接丢 ——
			// 库里存的常是另一个版本的曲长(单曲版 vs 专辑版),丢了就连只剩纯 LRC 的那条也找不着。
			if !durationMismatch(dur, durationSecs) {
				score += 2
			}
		}
		if strings.TrimSpace(word) != "" {
			score++
		}
		if score > bestScore {
			bestScore, best = score, &rows[i]
		}
	}
	if best == nil {
		return lyricSourceResult{}, false
	}
	return anyListenLyricResult(*best, best.Name, best.Singer)
}

// anyListenLyricsByQueueID:在它的队列里认出这首(歌名、歌手,见 anyListenCurrentIndex),按那一条的 id 查 lyric 表。
// WebDAV 这类远程来源的歌,它存歌词那一刻还没解析标签、singer 存的是空串,按歌手查不到;id 就是队列那一条的 id。
// 本机文件那条不查(它用的是文件旁的 .lrc、文件里的歌词)。身份按表里那条,表里空着的按会话报的补。
func anyListenLyricsByQueueID(ctx context.Context, artist, title string) (lyricSourceResult, bool) {
	rows, info, ok := anyListenReadQueue(ctx)
	if !ok {
		return lyricSourceResult{}, false
	}
	pos := anyListenCurrentIndex(rows, info, artist, title)
	if pos < 0 || rows[pos].IsLocal == 1 || strings.TrimSpace(rows[pos].ID) == "" {
		return lyricSourceResult{}, false
	}
	var found []anyListenLyricRow
	query := `SELECT name, singer, interval, lyric FROM lyric WHERE id = ` + anyListenSQLString(rows[pos].ID) +
		` ORDER BY type = 'edited' DESC`
	if err := anyListenSQL(ctx, query, &found); err != nil {
		return lyricSourceResult{}, false
	}
	for _, row := range found {
		plain, _, _, _ := anyListenSplitLyric(row.Lyric)
		if strings.TrimSpace(plain) == "" {
			continue
		}
		name, singer := strings.TrimSpace(row.Name), strings.TrimSpace(row.Singer)
		if name == "" {
			name = title
		}
		if singer == "" {
			singer = artist
		}
		log.Printf("any-listen lyrics: %s - %s found by its queue entry id", artist, title)
		return anyListenLyricResult(row, name, singer)
	}
	return lyricSourceResult{}, false
}

// anyListenLyricResult 把 lyric 表一行换成歌词源应答,身份用传进来的歌名歌手。
func anyListenLyricResult(row anyListenLyricRow, name, singer string) (lyricSourceResult, bool) {
	plain, trans, roma, word := anyListenSplitLyric(row.Lyric)
	if strings.TrimSpace(plain) == "" {
		return lyricSourceResult{}, false
	}
	return lyricSourceResult{
		source:                  anyListenLocalLyricsSource,
		lyr:                     plain,
		yrc:                     anyListenWordsToYRC(word),
		tr:                      trans,
		roma:                    roma,
		matchTitle:              name,
		matchArtist:             singer,
		srcDur:                  anyListenIntervalSeconds(row.Interval),
		identityFromLocalClient: true,
	}, true
}
