package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf16"

	"github.com/klauspost/compress/zstd"
)

// Spotify 播客单集的同步文字稿:客户端放到有同步文字稿的单集时,自己把整集逐词的那一份下载进它内嵌网页的 HTTP 缓存
// (目录与条目格式同 spotifylyrics.go)。这里只读缓存里已经有的,不向 Spotify 要,不写它的任何文件。
//
// 条目按 key 里的请求地址认:`…/transcript-read-along/v2/episode/<22 位单集 ID>?…`,单集 ID 只在 key 里,正文里没有。首页预览的那几十秒
// 走的是另一个地址(timesynced-text-distribution),不认。正文是 zstd 压缩的 JSON,`section[]` 里混着四样东西:带时间的句子(`text.sentence`)、
// 说话人标题(`title`)、音乐提示(`musicClosedCaption`)和它的替代文字(`fallback`),只取第一样。
//
// 网页版(open.spotify.com)的那份由 App 从页面里读出来写成 spotifyPageTranscriptPath,句子的写法同上,最外层多一个单集 ID。先看它。
//
// 跟「播客」那一份走同一条请求 / 回复(applepodcaststranscript.go),按单集 ID 的写法分:纯数字是「播客」的,22 位的是 Spotify 的。
// 见 02 章决策 379、383。

const (
	// spotifyTranscriptMaxFileBytes:条目文件的读取上限。实测两小时四十分钟的英文单集 339 KB。
	spotifyTranscriptMaxFileBytes = 16 << 20
	// spotifyTranscriptMaxJSONBytes:解压后的上限,同一集解压后 2.6 MB。超过的不要。
	spotifyTranscriptMaxJSONBytes = 64 << 20
	// spotifyTranscriptWindowBytes:zstd 帧声明的窗口超过它就不解,坏文件不能让引擎按它报的大小要内存。
	spotifyTranscriptWindowBytes = 32 << 20
	// spotifyTranscriptLineWidth:一行最多这么宽,超过就拆。汉字、假名、谚文、全角标点算 2,别的算 1。
	spotifyTranscriptLineWidth = 64
	// spotifyTranscriptLastWordMax:句末那个词最多唱这么久。文字稿只给每个词的起点,句末那个词的终点只能拿下一句的起点估。
	spotifyTranscriptLastWordMax = 800
)

var (
	spotifyEpisodeIDPattern = regexp.MustCompile(`^[0-9A-Za-z]{22}$`)
	spotifyTranscriptKeyRe  = regexp.MustCompile(`https://spclient\.wg\.spotify\.com/transcript-read-along/v2/episode/([0-9A-Za-z]{22})(?:[?/]|$)`)
)

// spotifyPageTranscriptPath:App 写的那份网页版文字稿,只有最近一集;setPodcastTranscriptPaths 设好,空 = 不看。
var spotifyPageTranscriptPath string

// resolveSpotifyPageTranscript 读 App 写的那份,是这一集、解析得出才算。
func resolveSpotifyPageTranscript(episode string) (podcastTranscriptReply, bool) {
	if spotifyPageTranscriptPath == "" {
		return podcastTranscriptReply{}, false
	}
	// App 先写单集 ID,别的单集的文件只读个头。
	mark := []byte(`{"episode":"` + episode + `"`)
	head, err := readFileHead(spotifyPageTranscriptPath, len(mark))
	if err != nil || !bytes.Equal(head, mark) {
		return podcastTranscriptReply{}, false
	}
	body, err := readFileHead(spotifyPageTranscriptPath, spotifyTranscriptMaxFileBytes)
	if err != nil {
		noteFileErr("read", spotifyPageTranscriptPath, err)
		return podcastTranscriptReply{}, false
	}
	reply, ok := spotifyTranscriptReply(episode, "spotify-page", body)
	if !ok || !bytes.HasPrefix(body, mark) {
		return podcastTranscriptReply{}, false
	}
	return reply, true
}

// spotifyTranscriptIndex 记住缓存目录里看过哪些文件、哪些是文字稿:没有文字稿的单集会一直重找,每次只读新出现的文件的头。
type spotifyTranscriptIndex struct {
	mu   sync.Mutex
	dir  string
	seen map[string]bool
	// episodes:单集 ID → 文件名 → 修改时间。同一集可能有几份(请求参数不同),新的先试。
	episodes map[string]map[string]time.Time
}

var spotifyTranscripts spotifyTranscriptIndex

// files 返回这一集在缓存里的条目文件,新的在前。
func (x *spotifyTranscriptIndex) files(dir, episode string) []string {
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.dir != dir || x.seen == nil {
		x.dir, x.seen, x.episodes = dir, map[string]bool{}, map[string]map[string]time.Time{}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		noteFileErr("read", dir, err)
		return nil
	}
	present := make(map[string]bool, len(entries))
	for _, de := range entries {
		name := de.Name()
		if de.IsDir() || !strings.HasSuffix(name, "_0") {
			continue
		}
		present[name] = true
		if x.seen[name] {
			continue
		}
		head, err := readFileHead(filepath.Join(dir, name), spotifyLyricsHeadBytes)
		if err != nil {
			continue
		}
		key, ok := spotifySimpleCacheKey(head)
		if !ok {
			continue // 头还没写全的新条目,下一轮再读
		}
		x.seen[name] = true
		m := spotifyTranscriptKeyRe.FindStringSubmatch(key)
		if m == nil {
			continue
		}
		if x.episodes[m[1]] == nil {
			x.episodes[m[1]] = map[string]time.Time{}
		}
		x.episodes[m[1]][name] = time.Time{}
	}
	for name := range x.seen {
		if !present[name] {
			delete(x.seen, name)
		}
	}
	var found []string
	for name := range x.episodes[episode] {
		info, err := os.Stat(filepath.Join(dir, name))
		if err != nil {
			delete(x.episodes[episode], name)
			continue
		}
		x.episodes[episode][name] = info.ModTime()
		found = append(found, name)
	}
	sort.Slice(found, func(i, j int) bool {
		a, b := x.episodes[episode][found[i]], x.episodes[episode][found[j]]
		if !a.Equal(b) {
			return a.After(b)
		}
		return found[i] < found[j]
	})
	for i, name := range found {
		found[i] = filepath.Join(dir, name)
	}
	return found
}

// resolveSpotifyTranscript 按单集 ID 找文字稿:先看 App 从网页版读来的那份,再找 Spotify 客户端的缓存。条目正在写、还不完整时解不出来,回 unparsable,调用方接着重试。
func resolveSpotifyTranscript(episode string) podcastTranscriptReply {
	if page, ok := resolveSpotifyPageTranscript(episode); ok {
		return page
	}
	reply := podcastTranscriptReply{Schema: podcastTranscriptSchema, Episode: episode, Reason: podcastTranscriptNotCached}
	dir := spotifyLyricsCacheDir()
	if dir == "" {
		return reply
	}
	for _, path := range spotifyTranscripts.files(dir, episode) {
		file, err := readFileHead(path, spotifyTranscriptMaxFileBytes)
		if err != nil {
			noteFileErr("read", path, err)
			continue
		}
		reply.Reason = podcastTranscriptUnparsable
		body, ok := spotifyTranscriptBody(file, episode)
		if !ok {
			continue
		}
		if found, ok := spotifyTranscriptReply(episode, "spotify-cache", body); ok {
			return found
		}
	}
	return reply
}

// spotifyTranscriptReply 把一份正文解成回复,带上这一集原来的长度;没有时间轴或解析不了返回 ok=false。
func spotifyTranscriptReply(episode, source string, body []byte) (podcastTranscriptReply, bool) {
	doc, ok := decodeSpotifyTranscript(body)
	if !ok {
		return podcastTranscriptReply{}, false
	}
	lrc, yrc, lines := doc.lyrics()
	if lines == 0 {
		return podcastTranscriptReply{}, false
	}
	original, end := spotifyLocalEpisodeMs(episode), doc.endMs()
	if end > original+spotifyEpisodeOverrunMs {
		original = 0
	}
	return podcastTranscriptReply{Schema: podcastTranscriptSchema, Episode: episode, Found: true, Source: source, Lines: lines, LRC: lrc, YRC: yrc,
		OriginalMs: original, EndMs: end}, true
}

// spotifyEpisodeOverrunMs:文字稿比元数据里的原长还长出这么多,元数据就是换音频之前的,不能拿来算插了多少广告。
const spotifyEpisodeOverrunMs = 2000

// spotifyEpisodeReread 是元数据没读到时隔多久再读一次。文字稿找到以后 App 不再来问,客户端正在合并文件的那一下读不到,
// 这一集就一直没有原长。
var spotifyEpisodeReread = []time.Duration{200 * time.Millisecond, 800 * time.Millisecond}

// spotifyLocalEpisodeMs 从 Spotify 的本机元数据缓存(取法同 spotifyisrc.go)里读这一集原来的长度(毫秒),不含插播广告;没有为 0。
// 放起来以后脚本和系统会话报的时长都连广告一起算,App 在一集放到一半时才启动就只剩这里说得出原长。见 02 章决策 425。
func spotifyLocalEpisodeMs(episode string) int {
	root := spotifyISRCUsersDir()
	if root == "" {
		return 0
	}
	dirs := spotifyISRCLedgerDirs(root)
	if len(dirs) == 0 {
		return 0
	}
	// 登录过几个账号时,先看客户端最近在写的那一份。
	written := map[string]time.Time{}
	for _, dir := range dirs {
		written[dir] = spotifyPrimaryDBModTime(filepath.Dir(dir))
	}
	sort.SliceStable(dirs, func(i, j int) bool { return written[dirs[i]].After(written[dirs[j]]) })
	ms := spotifyEpisodeMsIn(dirs, episode)
	for _, wait := range spotifyEpisodeReread {
		if ms > 0 {
			break
		}
		time.Sleep(wait)
		ms = spotifyEpisodeMsIn(dirs, episode)
	}
	return ms
}

func spotifyEpisodeMsIn(dirs []string, episode string) int {
	key := spotifyXmetaKeyURI(spotifyEpisodeKind, "spotify:episode:"+episode)
	for _, dir := range dirs {
		if ms := spotifyMetadataDurationMs(ldbGet(dir, [][]byte{key})[string(key)], "spotify.metadata.Episode"); ms > 0 {
			return ms
		}
	}
	return 0
}

// spotifyTranscriptBody 取条目里 key 之后的正文并解压;key 不是这一集的文字稿、解压后超过上限都返回 ok=false。正文后面还跟着缓存自己的
// 尾部数据,解压读到那里报错是正常的,完不完整由 JSON 判。
func spotifyTranscriptBody(file []byte, episode string) ([]byte, bool) {
	key, ok := spotifySimpleCacheKey(file)
	if !ok {
		return nil, false
	}
	if m := spotifyTranscriptKeyRe.FindStringSubmatch(key); m == nil || m[1] != episode {
		return nil, false
	}
	rest := file[24+len(key):]
	if !bytes.HasPrefix(rest, []byte{0x28, 0xb5, 0x2f, 0xfd}) {
		return spotifyLyricsBody(file)
	}
	return zstdPrefix(rest, spotifyTranscriptMaxJSONBytes)
}

// zstdPrefix 解开 b 开头的 zstd 数据,解压后超过 limit 字节返回 ok=false。
func zstdPrefix(b []byte, limit int64) ([]byte, bool) {
	zr, err := zstd.NewReader(bytes.NewReader(b), zstd.WithDecoderConcurrency(1), zstd.WithDecoderLowmem(true),
		zstd.WithDecoderMaxWindow(spotifyTranscriptWindowBytes))
	if err != nil {
		return nil, false
	}
	defer zr.Close()
	out, _ := io.ReadAll(io.LimitReader(zr, limit+1))
	if len(out) == 0 || int64(len(out)) > limit {
		return nil, false
	}
	return out, true
}

type spotifyTranscriptSentence struct {
	StartMs   int    `json:"startMs"`
	Text      string `json:"text"`
	Highlight []struct {
		StartMs  int `json:"startMs"`
		NumChars int `json:"numChars"`
	} `json:"highlight"`
}

type spotifyTranscriptDoc struct {
	TimeSyncedStatus string `json:"timeSyncedStatus"`
	Section          []struct {
		StartMs int `json:"startMs"`
		Text    *struct {
			Sentence *spotifyTranscriptSentence `json:"sentence"`
		} `json:"text"`
		Music *struct {
			EndMs int `json:"endMs"`
		} `json:"musicClosedCaption"`
	} `json:"section"`
}

// transcriptWord 是一个词和它的起止时刻(毫秒),词尾的空格留在词里。
type transcriptWord struct {
	start, end int
	text       string
}

// decodeSpotifyTranscript 解出正文;解析不了、没有同步的返回 ok=false。
func decodeSpotifyTranscript(raw []byte) (*spotifyTranscriptDoc, bool) {
	var doc spotifyTranscriptDoc
	if json.NewDecoder(bytes.NewReader(raw)).Decode(&doc) != nil || doc.TimeSyncedStatus == "UNSYNCED" {
		return nil, false
	}
	return &doc, true
}

// endMs 是最后一个词的起点、最后一段音乐的终点里靠后的那个。
func (doc *spotifyTranscriptDoc) endMs() int {
	end := 0
	for _, sec := range doc.Section {
		if sec.Music != nil {
			end = max(end, sec.Music.EndMs)
		}
		if sec.Text == nil || sec.Text.Sentence == nil {
			continue
		}
		end = max(end, sec.Text.Sentence.StartMs)
		for _, h := range sec.Text.Sentence.Highlight {
			end = max(end, h.StartMs)
		}
	}
	return end
}

// lyrics 把文字稿拼成 LRC + 逐字,一句一行,太长的句子拆成几行。返回行数,0 = 没有时间轴。
func (doc *spotifyTranscriptDoc) lyrics() (lrc, yrc string, lines int) {
	sort.SliceStable(doc.Section, func(i, j int) bool { return doc.Section[i].StartMs < doc.Section[j].StartMs })
	// nextStart:往后第一段起点更晚的那个时刻,-1 = 没有。
	nextStart := make([]int, len(doc.Section))
	for i := len(doc.Section) - 1; i >= 0; i-- {
		switch {
		case i == len(doc.Section)-1:
			nextStart[i] = -1
		case doc.Section[i+1].StartMs > doc.Section[i].StartMs:
			nextStart[i] = doc.Section[i+1].StartMs
		default:
			nextStart[i] = nextStart[i+1]
		}
	}
	var lb, yb strings.Builder
	first, last := -1, -1
	emit := func(start int, text string) {
		lb.WriteString(formatLRCTime(start) + text + "\n")
		lines++
		last = start
		if first < 0 {
			first = start
		}
	}
	for i, sec := range doc.Section {
		if sec.Text == nil || sec.Text.Sentence == nil || strings.TrimSpace(sec.Text.Sentence.Text) == "" {
			continue
		}
		words := spotifySentenceWords(*sec.Text.Sentence, nextStart[i])
		if len(words) == 0 {
			emit(max(sec.Text.Sentence.StartMs, 0), strings.Join(strings.Fields(sec.Text.Sentence.Text), " "))
			continue
		}
		for _, line := range splitTranscriptLine(words) {
			text, words := transcriptLineText(line)
			emit(line[0].start, text)
			yb.WriteString(words + "\n")
		}
	}
	// 每一句都在同一刻:没有时间轴。
	if lines > 1 && first == last {
		return "", "", 0
	}
	return lb.String(), yb.String(), lines
}

// spotifySentenceWords 按 highlight 把一句切成词。numChars 按 UTF-16 单元数,跟整句长度对不上时返回空,这一句只按整句显示。
// next 是下一段的起点(-1 = 没有),拿来估句末那个词唱到哪。
func spotifySentenceWords(s spotifyTranscriptSentence, next int) []transcriptWord {
	units := utf16.Encode([]rune(s.Text))
	total := 0
	for _, h := range s.Highlight {
		if h.NumChars < 0 || h.NumChars > len(units) {
			return nil
		}
		total += h.NumChars
	}
	if total != len(units) || total == 0 {
		return nil
	}
	var words []transcriptWord
	at, prev := 0, 0
	for _, h := range s.Highlight {
		text := string(utf16.Decode(units[at : at+h.NumChars]))
		at += h.NumChars
		if text == "" {
			continue
		}
		start := max(h.StartMs, prev, 0)
		prev = start
		if strings.TrimSpace(text) == "" {
			if len(words) > 0 {
				words[len(words)-1].text += " "
			}
			continue
		}
		words = append(words, transcriptWord{start: start, text: text})
	}
	for i := range words {
		if i+1 < len(words) {
			words[i].end = words[i+1].start
			continue
		}
		words[i].end = words[i].start + spotifyTranscriptLastWordMax
		if next >= words[i].start && next < words[i].end {
			words[i].end = next
		}
	}
	return dropCJKSpaces(words)
}

// dropCJKSpaces 去掉中文、日文字与字之间的空格:这两种语言的文字稿每个字后面都跟着一个。跟拉丁字母、数字相邻的留着。
// 韩文的空格是分词,不动。
func dropCJKSpaces(words []transcriptWord) []transcriptWord {
	spaced, tight := 0, 0
	eachCJKPair(words, func(gap bool) {
		if gap {
			spaced++
		} else {
			tight++
		}
	})
	if spaced <= tight {
		return words
	}
	for i := range words {
		var b strings.Builder
		rs := []rune(words[i].text)
		for j, r := range rs {
			if !unicode.IsSpace(r) {
				b.WriteRune(r)
				continue
			}
			before, after := lastNonSpace(rs[:j]), firstNonSpace(rs[j+1:])
			if after == 0 && i+1 < len(words) {
				after = firstNonSpace([]rune(words[i+1].text))
			}
			if !(isUnspacedCJK(before) && (isUnspacedCJK(after) || isFullwidthPunct(before)) || isFullwidthPunct(after)) {
				b.WriteRune(r)
			}
		}
		words[i].text = b.String()
	}
	return words
}

// eachCJKPair 对整句里每一对相邻的中日文字报一次,gap = 中间隔着空格。
func eachCJKPair(words []transcriptWord, visit func(gap bool)) {
	var prev rune
	gap := false
	for _, w := range words {
		for _, r := range w.text {
			if unicode.IsSpace(r) {
				gap = true
				continue
			}
			if isUnspacedCJK(prev) && isUnspacedCJK(r) {
				visit(gap)
			}
			prev, gap = r, false
		}
	}
}

func isFullwidthPunct(r rune) bool {
	return r >= 0x3001 && r <= 0x303f || r >= 0xff01 && r <= 0xff65 && !unicode.IsLetter(r) && !unicode.IsDigit(r)
}

func isUnspacedCJK(r rune) bool {
	return unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana) || r == 'ー' || isFullwidthPunct(r)
}

func lastNonSpace(rs []rune) rune {
	for i := len(rs) - 1; i >= 0; i-- {
		if !unicode.IsSpace(rs[i]) {
			return rs[i]
		}
	}
	return 0
}

func firstNonSpace(rs []rune) rune {
	for _, r := range rs {
		if !unicode.IsSpace(r) {
			return r
		}
	}
	return 0
}

func transcriptWidth(words []transcriptWord) int {
	n := 0
	for _, w := range words {
		for _, r := range w.text {
			if isUnspacedCJK(r) || unicode.Is(unicode.Hangul, r) {
				n++
			}
			n++
		}
	}
	return n
}

// splitTranscriptLine 把超过 spotifyTranscriptLineWidth 的一句对半拆,直到每行都不超。优先在中间那一段的标点后面断,没有就在最靠中间、
// 能断的地方断(拉丁字母的词中间不断)。
func splitTranscriptLine(words []transcriptWord) [][]transcriptWord {
	total := transcriptWidth(words)
	if total <= spotifyTranscriptLineWidth || len(words) < 2 {
		return [][]transcriptWord{words}
	}
	best, bestScore, at := 0, 0, 0
	for i := 1; i < len(words); i++ {
		at += transcriptWidth(words[i-1 : i])
		before := lastNonSpace([]rune(words[i-1].text))
		after := firstNonSpace([]rune(words[i].text))
		spaced := strings.HasSuffix(words[i-1].text, " ") || strings.HasPrefix(words[i].text, " ")
		if !spaced && !isUnspacedCJK(before) && !isUnspacedCJK(after) || isFullwidthPunct(after) {
			continue
		}
		off := at*2 - total
		if off < 0 {
			off = -off
		}
		score := total*4 - off
		if strings.ContainsRune(",.;:!?，。、；：！？…", before) && off <= total/2 {
			score += total * 4
		}
		if score > bestScore {
			best, bestScore = i, score
		}
	}
	if best == 0 {
		return [][]transcriptWord{words}
	}
	return append(splitTranscriptLine(words[:best]), splitTranscriptLine(words[best:])...)
}

// transcriptLineText 给出一行的整句文字和逐词那一行(同 buildYRCLine 的写法),行尾空格去掉。
func transcriptLineText(words []transcriptWord) (text, yrc string) {
	start, end := words[0].start, words[len(words)-1].end
	var tb, yb strings.Builder
	fmt.Fprintf(&yb, "[%d,%d]", start, end-start)
	for i, w := range words {
		if i == len(words)-1 {
			w.text = strings.TrimRight(w.text, " ")
		}
		tb.WriteString(w.text)
		fmt.Fprintf(&yb, "(%d,%d,0)%s", w.start, w.end-w.start, w.text)
	}
	return tb.String(), yb.String()
}
