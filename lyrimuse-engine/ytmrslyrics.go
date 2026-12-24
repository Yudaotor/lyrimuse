package main

import (
	"context"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ytm-rs 给下载过的歌存的歌词,只读,读不动当没有:
//
//   - `<数据目录>/lyrics/<videoId>.json`(ytm-rs `src/downloads.rs` 的 `lyrics_file` / `save_lyrics`):它取到的各家歌词
//     整份存下(`LyricsSet`,`{"sources":[…]}`,每份带 `provider`、`sync`、`lines`),放这首时先显示存下的、后台再取一次
//     重存。只给下载了的歌存:`downloads.json` 里没有这个 videoId 的,它自己也不读(`saved_lyrics` 先看 `path`)。
//   - 每行 `start` / `dur` 是毫秒;逐字的 `parts` 时间是从歌开头算的毫秒,词之间的空格是一段 `dur` 为 0 的空白;
//     `bg` 的段是背景人声,行的 `text` 里也带着它们。`translations` 是 `[语言, 译文]` 对,`romanization` 是整行音译。
//
// 它**不是歌词源**(同洛雪、any-listen 本机歌词):不能按歌名搜,只有 ytm-rs 下载过的歌才有,不进源清单、没有开关;
// players.json 里 ytm-rs 的 nativeLyricSource 填这个来源名。Lyrimuse 只读这个本机文件,不按里面的来源去问任何接口。
// 认这一首只靠 videoId(ytmRsNotedVideoID,02 章决策 354 的两条来路),认不出就不读。见 09 章决策 517。

// ytmRsLocalLyricsSource:ytm-rs 本机歌词那份候选的来源名。
const ytmRsLocalLyricsSource = "ytmrs"

// ytmRsLyricsFile:videoId 那首存下的歌词文件。id 不是 videoId 的形状为空。
func ytmRsLyricsFile(videoID string) string {
	dir := ytmRsDataDir()
	if dir == "" || youtubeMusicWatchURL(videoID) == "" {
		return ""
	}
	return filepath.Join(dir, "lyrics", videoID+".json")
}

type ytmRsLyricsSet struct {
	Sources []json.RawMessage `json:"sources"`
}

type ytmRsLyrics struct {
	Provider string           `json:"provider"`
	Sync     string           `json:"sync"`
	Lines    []ytmRsLyricLine `json:"lines"`
}

type ytmRsLyricLine struct {
	Start        int              `json:"start"`
	Dur          int              `json:"dur"`
	Text         string           `json:"text"`
	Parts        []ytmRsLyricPart `json:"parts"`
	Instrumental bool             `json:"instrumental"`
	Translations [][]string       `json:"translations"`
	Romanization *string          `json:"romanization"`
}

type ytmRsLyricPart struct {
	Start int    `json:"start"`
	Dur   int    `json:"dur"`
	Text  string `json:"text"`
	BG    bool   `json:"bg"`
}

// ytmRsProviderKeys:ytm-rs 存的来源名(`Provider` 的变体名)→ 它设置里 `lyric_providers` / `lyric_pins` 用的键,按它的默认先后
// (`Provider::ALL`)。Musixmatch 存下的那份不在这里:不进它的顺序,总排在最后(ytmRsSavedMusixmatch)。
var ytmRsProviderKeys = []struct{ variant, key string }{
	{"BLyricsRich", "bLyrics-richsynced"},
	{"UnisonRich", "unison-richsynced"},
	{"BinimumRich", "binimum-richsynced"},
	{"UnisonWord", "unison-wordsynced"},
	{"PortatoRich", "portato-richsynced"},
	{"NeteaseWord", "netease-wordsynced"},
	{"BLyricsSynced", "bLyrics-synced"},
	{"UnisonSynced", "unison-synced"},
	{"BinimumSynced", "binimum-synced"},
	{"LrclibSynced", "lrclib-synced"},
	{"LegatoSynced", "legato-synced"},
	{"NeteaseSynced", "netease-synced"},
	{"OriginalRetimed", "original-retimed"},
	{"UnisonPlain", "unison-plain"},
	{"LrclibPlain", "lrclib-plain"},
	{"NeteasePlain", "netease-plain"},
	{"YoutubePlain", "yt-lyrics"},
}

// ytmRsSavedKey:Musixmatch 存下的那份的设置键(钉选、单曲偏移用它)。
const ytmRsSavedKey = "musixmatch-saved"

// ytmRsSavedMusixmatch:Musixmatch 存下的那份的变体名(旧文件里另两个写法同它,ytm-rs 的 serde alias)。
func ytmRsSavedMusixmatch(variant string) bool {
	return variant == "MusixmatchSaved" || variant == "MusixmatchRich" || variant == "MusixmatchSynced"
}

func ytmRsProviderKey(variant string) string {
	for _, p := range ytmRsProviderKeys {
		if p.variant == variant {
			return p.key
		}
	}
	return ""
}

// ytmRsLyricOrder:它设置里的来源先后,每项是键和开没开(`lyric_providers`:逗号分隔,`d_` 开头是关着的)。设置里没列的
// 来源按默认先后接在后面,网易云那三份默认关(ytm-rs `Prefs::load`)。
func ytmRsLyricOrder(setting string) []ytmRsOrderItem {
	var order []ytmRsOrderItem
	listed := map[string]bool{}
	for _, raw := range strings.Split(setting, ",") {
		k, on := strings.TrimSpace(raw), true
		if rest, ok := strings.CutPrefix(k, "d_"); ok {
			k, on = rest, false
		}
		if !ytmRsKnownKey(k) || listed[k] {
			continue
		}
		listed[k] = true
		order = append(order, ytmRsOrderItem{key: k, on: on})
	}
	for _, p := range ytmRsProviderKeys {
		if !listed[p.key] {
			order = append(order, ytmRsOrderItem{key: p.key, on: !strings.HasPrefix(p.key, "netease-")})
		}
	}
	return order
}

type ytmRsOrderItem struct {
	key string
	on  bool
}

func ytmRsKnownKey(k string) bool {
	return slices.ContainsFunc(ytmRsProviderKeys, func(p struct{ variant, key string }) bool { return p.key == k })
}

// ytmRsPinIsSaved:`lyric_pins` 里指 Musixmatch 存下那份的几个键(ytm-rs `Provider::saved_key`)。
func ytmRsPinIsSaved(k string) bool {
	return k == "musixmatch-saved" || k == "musixmatch-richsync" || k == "musixmatch-synced"
}

// ytmRsUsable:有一行不是间奏、有字(ytm-rs `usable`)。
func ytmRsUsable(l ytmRsLyrics) bool {
	return slices.ContainsFunc(l.Lines, func(x ytmRsLyricLine) bool { return !x.Instrumental && strings.TrimSpace(x.Text) != "" })
}

// ytmRsChooseLyrics:存下的几份里挑 ytm-rs 自己会显示的那一份(`choose`):这首钉过的来源有词就用它,否则按设置里的先后
// 取第一份开着、有词的,Musixmatch 存下的那份垫底。同一来源存了几份时只看第一份(它 `LyricsSet::get` 同样);认不出的来源、
// 解不开的那一份跳过。返回挑中的那份和它的设置键(单曲偏移按它查)。纯函数,单测覆盖。
func ytmRsChooseLyrics(set ytmRsLyricsSet, order []ytmRsOrderItem, pin string) (ytmRsLyrics, string, bool) {
	byKey := map[string]ytmRsLyrics{}
	for _, raw := range set.Sources {
		var l ytmRsLyrics
		if json.Unmarshal(raw, &l) != nil {
			continue
		}
		k := ytmRsProviderKey(l.Provider)
		if ytmRsSavedMusixmatch(l.Provider) {
			k = ytmRsSavedKey
		}
		if _, dup := byKey[k]; k != "" && !dup {
			byKey[k] = l
		}
	}
	type pick struct {
		l   ytmRsLyrics
		key string
	}
	var available []pick
	pinned := -1
	for _, it := range order {
		l, has := byKey[it.key]
		if !it.on || !has || !ytmRsUsable(l) {
			continue
		}
		if it.key == pin {
			pinned = len(available)
		}
		available = append(available, pick{l, it.key})
	}
	if l, has := byKey[ytmRsSavedKey]; has && ytmRsUsable(l) {
		if ytmRsPinIsSaved(pin) {
			pinned = len(available)
		}
		available = append(available, pick{l, ytmRsSavedKey})
	}
	if len(available) == 0 {
		return ytmRsLyrics{}, "", false
	}
	if pinned < 0 {
		pinned = 0
	}
	return available[pinned].l, available[pinned].key, true
}

// ytmRsShifted:整份歌词的时间往后挪 ms 毫秒(负数往前,挪到 0 为止),同 ytm-rs `to_lrc` 的 shift_ms。
func ytmRsShifted(l ytmRsLyrics, ms int) ytmRsLyrics {
	if ms == 0 || l.Sync == "None" {
		return l
	}
	lines := make([]ytmRsLyricLine, len(l.Lines))
	for i, line := range l.Lines {
		line.Start = max(line.Start+ms, 0)
		parts := make([]ytmRsLyricPart, len(line.Parts))
		for j, p := range line.Parts {
			p.Start = max(p.Start+ms, 0)
			parts[j] = p
		}
		line.Parts = parts
		lines[i] = line
	}
	l.Lines = lines
	return l
}

// ytmRsDownload:downloads.json 里一首的几项。`track` 是下载时列出来的那首,`song` 是 MV 配对的歌曲版。
type ytmRsDownload struct {
	DurationMs int64       `json:"duration_ms"`
	Track      *ytmRsTrack `json:"track"`
	Song       *ytmRsTrack `json:"song"`
}

// ytmRsDownloadFor:downloads.json 里 videoId 那一条。读不动、没有这一条 ok=false。
func ytmRsDownloadFor(videoID string) (ytmRsDownload, bool) {
	dir := ytmRsDataDir()
	if dir == "" {
		return ytmRsDownload{}, false
	}
	path := filepath.Join(dir, "downloads.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return ytmRsDownload{}, false
	}
	var index map[string]ytmRsDownload
	if json.Unmarshal(raw, &index) != nil {
		return ytmRsDownload{}, false
	}
	d, ok := index[videoID]
	return d, ok
}

// ytmRsDownloadIsSong:downloads.json 那一条记的歌(下载时那首,或 MV 配对的歌曲版)跟播放器报的是同一首;两样都没记时
// 只凭 videoId 认。记了却都对不上的不认。
func ytmRsDownloadIsSong(d ytmRsDownload, artist, title string) bool {
	if d.Track == nil && d.Song == nil {
		return true
	}
	return d.Track != nil && ytmRsSameSong(*d.Track, artist, title) || d.Song != nil && ytmRsSameSong(*d.Song, artist, title)
}

// ytmRsLyricPrefs:app.ron 里跟挑哪份、怎么对时有关的几项。
type ytmRsLyricPrefs struct {
	order []ytmRsOrderItem
	// pin:这首钉的来源键(`lyric_pins`)。
	pin string
	// offsets:单曲偏移,秒,键是 `<videoId>|<来源键>`(`lyric_song_offsets`;Musixmatch 存下那份的旧键并成 ytmRsSavedKey)。
	offsets map[string]float64
}

// ytmRsReadLyricPrefs:读不动时用默认先后、不钉、不偏移。
func ytmRsReadLyricPrefs(videoID string) ytmRsLyricPrefs {
	dir := ytmRsDataDir()
	if dir == "" {
		return ytmRsLyricPrefs{order: ytmRsLyricOrder("")}
	}
	path := filepath.Join(dir, "app.ron")
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return ytmRsLyricPrefs{order: ytmRsLyricOrder("")}
	}
	m, _ := ronStringMap(string(raw))
	return ytmRsParseLyricPrefs(m, videoID)
}

// ytmRsParseLyricPrefs:app.ron 那几项的字符串值 → 设置(ytm-rs `Prefs::load`)。纯函数,单测覆盖。
func ytmRsParseLyricPrefs(m map[string]string, videoID string) ytmRsLyricPrefs {
	p := ytmRsLyricPrefs{order: ytmRsLyricOrder(m["lyric_providers"])}
	var pins map[string]string
	if json.Unmarshal([]byte(m["lyric_pins"]), &pins) == nil {
		p.pin = pins[videoID]
	}
	var offsets map[string]float64
	if json.Unmarshal([]byte(m["lyric_song_offsets"]), &offsets) == nil {
		p.offsets = map[string]float64{}
		for k, v := range offsets {
			if song, src, ok := strings.Cut(k, "|"); ok && ytmRsPinIsSaved(src) {
				k = song + "|" + ytmRsSavedKey
			}
			p.offsets[k] = v
		}
	}
	return p
}

// shiftMs:videoId 这首、key 那个来源的单曲偏移,毫秒。
func (p ytmRsLyricPrefs) shiftMs(videoID, key string) int {
	v := p.offsets[videoID+"|"+key]
	if v != v || v > 3600 || v < -3600 {
		return 0
	}
	return int(math.Round(v * 1000))
}

// ytmRsStoredLyrics:videoId 那首存下的歌词换成一份跟各歌词源同形的应答。文件不在、解不开、没有能用的一份,downloads.json
// 里没有这首或记的不是播放器报的这首,都交不出(ok=false),这一轮照常靠别的源。身份用播放器报的歌名歌手(认的是 videoId)。
func ytmRsStoredLyrics(videoID, artist, title string) (lyricSourceResult, bool) {
	path := ytmRsLyricsFile(videoID)
	if path == "" || strings.TrimSpace(title) == "" {
		return lyricSourceResult{}, false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return lyricSourceResult{}, false
	}
	var set ytmRsLyricsSet
	if json.Unmarshal(raw, &set) != nil {
		return lyricSourceResult{}, false
	}
	d, ok := ytmRsDownloadFor(videoID)
	if !ok || !ytmRsDownloadIsSong(d, artist, title) {
		return lyricSourceResult{}, false
	}
	prefs := ytmRsReadLyricPrefs(videoID)
	l, key, ok := ytmRsChooseLyrics(set, prefs.order, prefs.pin)
	if !ok {
		return lyricSourceResult{}, false
	}
	r, ok := ytmRsLyricsResult(ytmRsShifted(l, prefs.shiftMs(videoID, key)), features().LyricsTranslationLanguage)
	if !ok {
		return lyricSourceResult{}, false
	}
	if strings.HasPrefix(l.Provider, "Unison") {
		// ytm-rs 按视频编号向 Unison 要的词,编号就是歌词页的编号;提交者它没存。
		if page := unisonSongPage(videoID); page != "" {
			r.sourceURL, r.credit = page, lyricsCreditRecord{By: lyricsCreditUnison, Page: page}
		}
	}
	r.matchTitle, r.matchArtist = strings.TrimSpace(title), strings.TrimSpace(artist)
	if d.DurationMs > 0 {
		r.srcDur = float64(d.DurationMs) / 1000
	}
	return r, true
}

// ytmRsLyricsResult:挑出的那一份换成应答。逐字的出 YRC(词间空格并进前一个词)和背景人声轨(行头同主句),逐行的出 LRC,
// 不带时间的出纯文本;译文挑跟设置里译文语言最贴的那种,音译逐行。间奏行、句后的长空白在 LRC 里是一条空行,免得上一句
// 一直挂着(ytm-rs `to_lrc` 同样做)。纯函数,单测覆盖。
func ytmRsLyricsResult(l ytmRsLyrics, target string) (lyricSourceResult, bool) {
	r := lyricSourceResult{source: ytmRsLocalLyricsSource, identityFromLocalClient: true}
	if l.Sync == "None" {
		var out []string
		for _, line := range l.Lines {
			if t := strings.TrimSpace(line.Text); t != "" && !line.Instrumental {
				out = append(out, t)
			}
		}
		if len(out) == 0 {
			return lyricSourceResult{}, false
		}
		r.lyr, r.plainOnly = strings.Join(out, "\n"), true
		return r, true
	}
	trLang := ytmRsPickTranslationLang(l.Lines, target)
	var lrc, yrc, bg, tr, roma strings.Builder
	sung := 0
	for i, line := range l.Lines {
		if line.Instrumental {
			lrc.WriteString(formatLRCTime(line.Start) + "\n")
			continue
		}
		text := ytmRsMainText(line)
		if text == "" {
			lrc.WriteString(formatLRCTime(line.Start) + "\n")
			continue
		}
		lrc.WriteString(formatLRCTime(line.Start) + text + "\n")
		sung++
		if ytmRsQuietAfter(l.Lines, i) {
			lrc.WriteString(formatLRCTime(line.Start+line.Dur) + "\n")
		}
		if l.Sync == "Word" {
			if w := ytmRsYRCLine(line, false); w != "" {
				yrc.WriteString(w + "\n")
			}
			if w := ytmRsYRCLine(line, true); w != "" {
				bg.WriteString(w + "\n")
			}
		}
		if t := ytmRsTranslation(line, trLang); t != "" {
			tr.WriteString(formatLRCTime(line.Start) + t + "\n")
		}
		if line.Romanization != nil && strings.TrimSpace(*line.Romanization) != "" {
			roma.WriteString(formatLRCTime(line.Start) + strings.TrimSpace(*line.Romanization) + "\n")
		}
	}
	if sung == 0 {
		return lyricSourceResult{}, false
	}
	r.lyr, r.bg, r.tr, r.roma = lrc.String(), bg.String(), tr.String(), roma.String()
	r.yrc = strings.TrimSuffix(yrc.String(), "\n")
	if r.tr != "" {
		r.trLang = amllTrLangTag(trLang)
	}
	return r, true
}

// ytmRsQuietAfter:第 i 句唱完之后有一段没标成间奏的长空白(超过 5 秒,或者是最后一句),句尾清屏(同 ytm-rs `to_lrc`)。
func ytmRsQuietAfter(lines []ytmRsLyricLine, i int) bool {
	line := lines[i]
	if line.Dur <= 0 {
		return false
	}
	if i+1 == len(lines) {
		return true
	}
	next := lines[i+1]
	return !next.Instrumental && next.Start-(line.Start+line.Dur) > 5000
}

// ytmRsMainText:一行的主唱文字。有逐字段时只拼不是背景人声的段(行的 text 里也带着背景人声),没有时用 text。
func ytmRsMainText(line ytmRsLyricLine) string {
	if len(line.Parts) == 0 {
		return strings.TrimSpace(line.Text)
	}
	var b strings.Builder
	for _, p := range line.Parts {
		if !p.BG {
			b.WriteString(p.Text)
		}
	}
	return strings.TrimSpace(b.String())
}

// ytmRsYRCLine:一行的主唱(bg=false)或背景人声(bg=true)那几段拼成一行 YRC,行头是这一行的起止;没有字的为空。
// 空白段不单出一个词,并成前一个词末尾的空格;行首、行尾的空白去掉。
func ytmRsYRCLine(line ytmRsLyricLine, bg bool) string {
	type word struct {
		start, dur int
		text       string
	}
	var words []word
	for _, p := range line.Parts {
		if p.BG != bg || p.Text == "" || p.Start < 0 || p.Dur < 0 {
			continue
		}
		if strings.TrimSpace(p.Text) == "" {
			if n := len(words); n > 0 && !strings.HasSuffix(words[n-1].text, " ") {
				words[n-1].text += " "
			}
			continue
		}
		words = append(words, word{p.Start, p.Dur, p.Text})
	}
	if len(words) == 0 {
		return ""
	}
	words[len(words)-1].text = strings.TrimRight(words[len(words)-1].text, " ")
	var b strings.Builder
	b.WriteString("[" + strconv.Itoa(line.Start) + "," + strconv.Itoa(max(line.Dur, 0)) + "]")
	for _, w := range words {
		b.WriteString("(" + strconv.Itoa(w.start) + "," + strconv.Itoa(w.dur) + ",0)" + w.text)
	}
	return b.String()
}

// ytmRsPickTranslationLang:各行带的译文里跟 target 最贴的语言(amllTranslationLangRank),一样贴时取先出现的;没有译文为空。
func ytmRsPickTranslationLang(lines []ytmRsLyricLine, target string) string {
	best, bestRank := "", -1
	for _, line := range lines {
		for _, t := range line.Translations {
			if len(t) != 2 || strings.TrimSpace(t[0]) == "" || strings.TrimSpace(t[1]) == "" {
				continue
			}
			if r := amllTranslationLangRank(t[0], target); r > bestRank {
				best, bestRank = t[0], r
			}
		}
	}
	return best
}

func ytmRsTranslation(line ytmRsLyricLine, lang string) string {
	if lang == "" {
		return ""
	}
	for _, t := range line.Translations {
		if len(t) == 2 && t[0] == lang {
			return strings.TrimSpace(t[1])
		}
	}
	return ""
}

// ytmRsLocalLyricsFor 给歌词检索用:正在用 ytm-rs 放、认得出这一首的 videoId 时读它存下的歌词(ytmRsStoredLyrics)。
func ytmRsLocalLyricsFor(artist, title string) (lyricSourceResult, bool) {
	if !isNativeLyricSource(ytmRsLocalLyricsSource) {
		return lyricSourceResult{}, false
	}
	id := ytmRsNotedVideoID(artist, title)
	if id == "" {
		return lyricSourceResult{}, false
	}
	return ytmRsStoredLyrics(id, artist, title)
}

// ytmRsLocalProvider 把 ytm-rs 存下的歌词接到统一接口上:按播放器原样标签认这一首,不是在用它放、认不出 videoId、
// 没存时交空结果。
type ytmRsLocalProvider struct{ desc *ProviderDescriptor }

func (p ytmRsLocalProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p ytmRsLocalProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	artist, title, _ := env.IdentityFields()
	r, _ := ytmRsLocalLyricsFor(artist, title)
	return r
}

var (
	ytmRsLyricsAvailMu sync.Mutex
	// ytmRsLyricsAvailMemo:上一次查的是哪首、歌词文件和下载索引各是哪一版(修改时间、大小)和结论。都没变就不再读。
	ytmRsLyricsAvailMemo struct {
		key string
		ok  bool
	}
)

// ytmRsLyricsAvailable:正用 ytm-rs 放的这首,认得出 videoId、存下的歌词现在能用(见 ytmRsLyricsWorthRecheck)。歌曲版的
// videoId 多半要等它下一次存会话快照(约 30 秒)才认得出,首次解析早跑完了,靠这里补查。
func ytmRsLyricsAvailable(bundleID, artist, title string) bool {
	if bundleID != ytmRsBundleID {
		return false
	}
	id := ytmRsNotedVideoID(artist, title)
	path := ytmRsLyricsFile(id)
	if path == "" {
		return false
	}
	info, err := os.Stat(path)
	if err != nil {
		return false
	}
	key := path + "\x00" + artist + "\x00" + title + "\x00" + ytmRsFileStamp(info)
	if d, err := os.Stat(filepath.Join(filepath.Dir(filepath.Dir(path)), "downloads.json")); err == nil {
		key += "\x00" + ytmRsFileStamp(d)
	}
	ytmRsLyricsAvailMu.Lock()
	if ytmRsLyricsAvailMemo.key == key {
		ok := ytmRsLyricsAvailMemo.ok
		ytmRsLyricsAvailMu.Unlock()
		return ok
	}
	ytmRsLyricsAvailMu.Unlock()
	_, ok := ytmRsStoredLyrics(id, artist, title)
	ytmRsLyricsAvailMu.Lock()
	ytmRsLyricsAvailMemo.key, ytmRsLyricsAvailMemo.ok = key, ok
	ytmRsLyricsAvailMu.Unlock()
	return ok
}

func ytmRsFileStamp(info os.FileInfo) string {
	return info.ModTime().Format(time.RFC3339Nano) + "/" + strconv.FormatInt(info.Size(), 10)
}

// ytmRsLyricsRechecked:这次进程里已经为 ytm-rs 存下的歌词重来过的条目。只在 enrichMu 里读写。
var ytmRsLyricsRechecked = map[string]bool{}

// ytmRsLyricsRecheckOnce:同 kkboxLyricsRecheckOnce。调用方持有 enrichMu。
func ytmRsLyricsRecheckOnce(key string) bool {
	if ytmRsLyricsRechecked[key] {
		return false
	}
	ytmRsLyricsRechecked[key] = true
	return true
}

// ytmRsLyricsWorthRecheck:条目当初没见过 ytm-rs 存下的那份(videoId 那时还没认出来、当初不是用它放的、那时还没下载),
// 现在正用它放、存下的能用 → 值得重来一次(retryLyricsUpgrade,分数严格更高才替换)。同 kasetLyricsWorthRecheck 不看重试
// 次数:下载多半在听过之后,次数用完的存量条目也给这一次,同一条只来一次(ytmRsLyricsRecheckOnce)。
func ytmRsLyricsWorthRecheck(e enrichEntry, bundleID string, pinned, autoUpgrade, available bool) bool {
	if bundleID != ytmRsBundleID || !autoUpgrade || pinned || e.ManualLyrics || e.Instrumental || !available {
		return false
	}
	if slices.Contains(e.LyricsSourcesSeen, ytmRsLocalLyricsSource) || slices.Contains(e.LyricsSourcesResponded, ytmRsLocalLyricsSource) {
		return false
	}
	return e.LyricsDecision == nil || !slices.Contains(e.LyricsDecision.SourcesResponded, ytmRsLocalLyricsSource)
}
